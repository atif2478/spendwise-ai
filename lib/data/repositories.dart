import 'dart:convert';

import '../core/dates.dart';
import '../core/money.dart';
import '../domain/models.dart';
import 'database.dart';

/// Thrown when input breaks a rule; the message is written for the user.
class ValidationException implements Exception {
  const ValidationException(this.message);
  final String message;
  @override
  String toString() => message;
}

class AccountRepository {
  AccountRepository(this._db);
  final AppDatabase _db;

  static const _balance = '''
    a.opening_minor + COALESCE((SELECT SUM(CASE t.type
        WHEN 'income' THEN t.amount_minor WHEN 'refund' THEN t.amount_minor ELSE -t.amount_minor END)
      FROM transactions t WHERE t.account_id = a.id), 0)
    + COALESCE((SELECT SUM(COALESCE(t.to_amount_minor, t.amount_minor))
      FROM transactions t WHERE t.to_account_id = a.id AND t.type = 'transfer'), 0) AS balance''';

  Future<List<Account>> all({bool includeArchived = false}) async {
    final rows = await _db.read
        .query('SELECT a.*, $_balance FROM accounts a ${includeArchived ? '' : 'WHERE a.archived = 0'} ORDER BY a.id');
    return rows.map(Account.fromRow).toList();
  }

  Future<int> save(Account a) async {
    final name = a.name.trim();
    if (name.isEmpty) throw const ValidationException('Give the account a name.');
    if (a.rate <= 0) throw const ValidationException('The exchange rate must be more than zero.');
    return _db.write((tx) async {
      final clash = await tx.scalar(
          'SELECT COUNT(*) FROM accounts WHERE LOWER(name) = LOWER(?) AND id <> ? AND archived = 0', [name, a.id]);
      if (clash > 0) throw ValidationException('You already have an account called "$name".');
      final row = a.toRow()..['name'] = name;
      if (a.id == 0) return tx.insertRow('accounts', row);
      final old = (await tx.query('SELECT currency FROM accounts WHERE id = ?', [a.id])).first;
      if (old['currency'] != a.currency) {
        final used = await tx.scalar(
            'SELECT COUNT(*) FROM transactions WHERE account_id = ? OR to_account_id = ?', [a.id, a.id]);
        if (used > 0) {
          throw const ValidationException(
              'This account already has transactions, so its currency is fixed. Create a new account instead.');
        }
      }
      await tx.updateRow('accounts', a.id, row);
      return a.id;
    });
  }

  Future<void> setArchived(int id, bool archived) => _db.write((tx) async {
        if (archived) {
          final left = await tx.scalar('SELECT COUNT(*) FROM accounts WHERE archived = 0 AND id <> ?', [id]);
          if (left == 0) throw const ValidationException('Keep at least one active account.');
        }
        await tx.updateRow('accounts', id, {'archived': archived ? 1 : 0});
      });
}

class CategoryRepository {
  CategoryRepository(this._db);
  final AppDatabase _db;

  Future<List<Category>> all({bool includeArchived = false}) async {
    final rows = await _db.read
        .query('SELECT * FROM categories ${includeArchived ? '' : 'WHERE archived = 0'} ORDER BY id');
    return rows.map(Category.fromRow).toList();
  }

  Future<int> save(Category c) async {
    final name = c.name.trim();
    if (name.isEmpty) throw const ValidationException('Give the category a name.');
    return _db.write((tx) async {
      final clash = await tx.scalar(
          'SELECT COUNT(*) FROM categories WHERE LOWER(name) = LOWER(?) AND kind = ? AND id <> ? '
          'AND archived = 0 AND COALESCE(parent_id, 0) = ?',
          [name, c.kind.name, c.id, c.parentId ?? 0]);
      if (clash > 0) throw ValidationException('"$name" already exists.');
      final row = c.toRow()..['name'] = name;
      if (c.id == 0) return tx.insertRow('categories', row);
      await tx.updateRow('categories', c.id, row);
      return c.id;
    });
  }

  /// Categories with history are hidden, not erased, so past transactions and
  /// reports keep their labels. Unused ones are removed outright.
  Future<void> delete(int id) => _db.write((tx) async {
        final ids = [
          id,
          ...(await tx.query('SELECT id FROM categories WHERE parent_id = ?', [id])).map((r) => r['id'] as int),
        ];
        final marks = List.filled(ids.length, '?').join(',');
        final used = await tx.scalar(
                'SELECT COUNT(*) FROM transactions WHERE category_id IN ($marks) OR subcategory_id IN ($marks)',
                [...ids, ...ids]) +
            await tx.scalar('SELECT COUNT(*) FROM recurring WHERE category_id IN ($marks)', ids) +
            await tx.scalar('SELECT COUNT(*) FROM budgets WHERE category_id IN ($marks)', ids);
        if (used > 0) {
          await tx.update('UPDATE categories SET archived = 1 WHERE id IN ($marks)', ids);
        } else {
          await tx.update('DELETE FROM categories WHERE parent_id = ?', [id]);
          await tx.update('DELETE FROM categories WHERE id = ?', [id]);
        }
      });
}

class TransactionRepository {
  TransactionRepository(this._db);
  final AppDatabase _db;

  Future<Tx?> byId(int id) async {
    final rows = await _db.read.query('SELECT * FROM transactions WHERE id = ?', [id]);
    return rows.isEmpty ? null : Tx.fromRow(rows.first);
  }

  static (String, List<Object?>) _where(TxFilter f) {
    final w = <String>[];
    final a = <Object?>[];
    void inSet(String column, Iterable<Object?> values) {
      if (values.isEmpty) return;
      w.add('$column IN (${List.filled(values.length, '?').join(',')})');
      a.addAll(values);
    }

    for (final word in f.query.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty)) {
      final like = '%${word.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
      w.add("(t.description LIKE ? ESCAPE '\\' OR t.notes LIKE ? ESCAPE '\\' OR t.tags LIKE ? ESCAPE '\\' "
          "OR c.name LIKE ? ESCAPE '\\' OR s.name LIKE ? ESCAPE '\\' OR a.name LIKE ? ESCAPE '\\' "
          "OR CAST(t.amount_minor / 100 AS TEXT) LIKE ? ESCAPE '\\')");
      a.addAll([like, like, like, like, like, like, like.replaceAll(',', '')]);
    }
    if (f.span != null) {
      w.add('t.at >= ? AND t.at < ?');
      a.addAll([toDay(f.span!.start), toDay(f.span!.end)]);
    }
    if (f.minMinor != null) {
      w.add('t.base_minor >= ?');
      a.add(f.minMinor);
    }
    if (f.maxMinor != null) {
      w.add('t.base_minor <= ?');
      a.add(f.maxMinor);
    }
    inSet('t.type', f.types.map((t) => t.name));
    if (f.categoryIds.isNotEmpty) {
      final m = List.filled(f.categoryIds.length, '?').join(',');
      w.add('(t.category_id IN ($m) OR t.subcategory_id IN ($m))');
      a.addAll([...f.categoryIds, ...f.categoryIds]);
    }
    if (f.accountIds.isNotEmpty) {
      final m = List.filled(f.accountIds.length, '?').join(',');
      w.add('(t.account_id IN ($m) OR t.to_account_id IN ($m))');
      a.addAll([...f.accountIds, ...f.accountIds]);
    }
    inSet('t.payment_method', f.methods);
    if (f.tags.isNotEmpty) {
      w.add('(${f.tags.map((_) => 't.tags LIKE ?').join(' OR ')})');
      a.addAll(f.tags.map((t) => '%,$t,%'));
    }
    if (f.recurringId != null) {
      w.add('t.recurring_id = ?');
      a.add(f.recurringId);
    }
    return (w.isEmpty ? '' : 'WHERE ${w.join(' AND ')}', a);
  }

  Future<List<Tx>> find(TxFilter f, {int limit = 100, int offset = 0}) async {
    final (where, args) = _where(f);
    final rows = await _db.read.query(
      'SELECT t.* FROM transactions t LEFT JOIN categories c ON c.id = t.category_id '
      'LEFT JOIN categories s ON s.id = t.subcategory_id JOIN accounts a ON a.id = t.account_id '
      '$where ORDER BY ${f.sort.sql} LIMIT ? OFFSET ?',
      [...args, limit, offset],
    );
    return rows.map(Tx.fromRow).toList();
  }

  /// Count, income and net expense across every match, not just the loaded page.
  Future<({int count, int income, int expense})> totals(TxFilter f) async {
    final (where, args) = _where(f);
    final r = (await _db.read.query(
      "SELECT COUNT(*) AS n, SUM(CASE t.type WHEN 'income' THEN t.base_minor ELSE 0 END) AS i, "
      "SUM(CASE t.type WHEN 'expense' THEN t.base_minor WHEN 'refund' THEN -t.base_minor ELSE 0 END) AS e "
      'FROM transactions t LEFT JOIN categories c ON c.id = t.category_id '
      'LEFT JOIN categories s ON s.id = t.subcategory_id JOIN accounts a ON a.id = t.account_id $where',
      args,
    ))
        .first;
    return (count: r['n'] as int, income: (r['i'] as num?)?.toInt() ?? 0, expense: (r['e'] as num?)?.toInt() ?? 0);
  }

  Future<List<String>> allTags() async {
    final rows = await _db.read.query("SELECT DISTINCT tags FROM transactions WHERE tags <> ''");
    return rows.expand((r) => (r['tags'] as String).split(',')).where((t) => t.isNotEmpty).toSet().toList()..sort();
  }

  Future<int> save(Tx t) => _db.write((tx) => saveIn(tx, t));

  /// Validates and stores one transaction inside an existing database transaction.
  static Future<int> saveIn(SqlExecutor tx, Tx t, {bool ignoreConflict = false}) async {
    if (t.amountMinor <= 0) throw const ValidationException('Enter an amount greater than zero.');
    Future<Account> account(int id) async {
      final rows = await tx.query('SELECT * FROM accounts WHERE id = ?', [id]);
      if (rows.isEmpty) throw const ValidationException('That account no longer exists.');
      return Account.fromRow(rows.first);
    }

    final from = await account(t.accountId);
    final row = t.toRow();
    row['base_minor'] = (t.amountMinor * from.rate).round();
    if (t.type == TxType.transfer) {
      if (t.toAccountId == null) throw const ValidationException('Choose the account to transfer to.');
      if (t.toAccountId == t.accountId) throw const ValidationException('Choose two different accounts.');
      final to = await account(t.toAccountId!);
      row['category_id'] = null;
      row['subcategory_id'] = null;
      row['to_amount_minor'] = to.currency == from.currency
          ? t.amountMinor
          : (t.toAmountMinor ?? (t.amountMinor * from.rate / to.rate).round());
    } else {
      row['to_account_id'] = null;
      row['to_amount_minor'] = null;
      if (t.categoryId == null) throw const ValidationException('Choose a category.');
    }
    if (t.id == 0) return tx.insertRow('transactions', row, ignoreConflict: ignoreConflict);
    final changed = await tx.updateRow('transactions', t.id, row);
    if (changed == 0) throw const ValidationException('That transaction no longer exists.');
    return t.id;
  }

  /// Returns the deleted rows so the caller can offer Undo.
  Future<List<DbRow>> delete(Iterable<int> ids) => _db.write((tx) async {
        final list = ids.toList();
        final marks = List.filled(list.length, '?').join(',');
        final rows = await tx.query('SELECT * FROM transactions WHERE id IN ($marks)', list);
        await tx.update('DELETE FROM transactions WHERE id IN ($marks)', list);
        return rows.map((r) => DbRow.of(r)).toList();
      });

  Future<void> restore(List<DbRow> rows) => _db.write((tx) async {
        for (final r in rows) {
          await tx.insertRow('transactions', r, ignoreConflict: true);
        }
      });

  /// Entries that look like the same payment recorded twice.
  Future<List<Tx>> likelyDuplicates(Tx t) async {
    final rows = await _db.read.query(
      'SELECT * FROM transactions WHERE id <> ? AND type = ? AND amount_minor = ? AND account_id = ? '
      'AND COALESCE(category_id, 0) = ? AND substr(at, 1, 10) = ? AND recurring_id IS NULL',
      [t.id, t.type.name, t.amountMinor, t.accountId, t.categoryId ?? 0, toDay(t.at)],
    );
    return rows.map(Tx.fromRow).toList();
  }

  Future<Set<String>> receiptNames() async =>
      (await _db.read.query('SELECT receipt FROM transactions WHERE receipt IS NOT NULL'))
          .map((r) => r['receipt'] as String)
          .toSet();
}

class BudgetRepository {
  BudgetRepository(this._db);
  final AppDatabase _db;

  Future<List<Budget>> all() async =>
      (await _db.read.query('SELECT * FROM budgets ORDER BY category_id IS NOT NULL, id')).map(Budget.fromRow).toList();

  Future<int> save(Budget b) async {
    if (b.name.trim().isEmpty) throw const ValidationException('Give the budget a name.');
    if (b.limitMinor <= 0) throw const ValidationException('Enter a limit greater than zero.');
    if (b.period == BudgetPeriod.custom) {
      if (b.start == null || b.end == null) throw const ValidationException('Choose a start and end date.');
      if (b.end!.isBefore(b.start!)) throw const ValidationException('The end date is before the start date.');
    }
    if (b.thresholds.any((t) => t < 1 || t > 200)) {
      throw const ValidationException('Alert levels must be between 1% and 200%.');
    }
    return _db.write((tx) async {
      if (b.id == 0) return tx.insertRow('budgets', b.toRow());
      await tx.updateRow('budgets', b.id, b.toRow());
      return b.id;
    });
  }

  Future<void> delete(int id) => _db.write((tx) => tx.update('DELETE FROM budgets WHERE id = ?', [id]));
}

class RecurringRepository {
  RecurringRepository(this._db);
  final AppDatabase _db;

  Future<List<RecurringRule>> all() async =>
      (await _db.read.query('SELECT * FROM recurring ORDER BY paused, id')).map(RecurringRule.fromRow).toList();

  Future<int> save(RecurringRule r) async {
    if (r.name.trim().isEmpty) throw const ValidationException('Give it a name.');
    if (r.amountMinor <= 0) throw const ValidationException('Enter an amount greater than zero.');
    if (r.interval < 1) throw const ValidationException('The interval must be at least 1.');
    if (r.type == TxType.transfer) {
      if (r.toAccountId == null || r.toAccountId == r.accountId) {
        throw const ValidationException('Choose two different accounts.');
      }
    } else if (r.categoryId == null) {
      throw const ValidationException('Choose a category.');
    }
    return _db.write((tx) async {
      if (r.id == 0) return tx.insertRow('recurring', r.toRow());
      await tx.updateRow('recurring', r.id, r.toRow());
      return r.id;
    });
  }

  /// Saves new timing, which restarts the occurrence count at zero. Payments
  /// already posted get negative numbers first, so they keep their link to this
  /// schedule without blocking the new occurrences.
  Future<void> reschedule(RecurringRule r) async {
    await _db.write((tx) =>
        tx.update('UPDATE transactions SET occurrence = -id WHERE recurring_id = ? AND occurrence >= 0', [r.id]));
    await save(r);
  }

  Future<void> setPaused(RecurringRule r, bool paused, DateTime now) => _db.write((tx) async {
        final row = <String, Object?>{'paused': paused ? 1 : 0};
        if (!paused) {
          // Resuming starts from the next date; it does not back-fill the pause.
          var i = r.nextIndex;
          while (dayOf(r.occurrenceDate(i)).isBefore(dayOf(now))) {
            i++;
          }
          row['next_index'] = i;
        }
        await tx.updateRow('recurring', r.id, row);
      });

  /// Past transactions stay; only the schedule goes.
  Future<void> delete(int id) => _db.write((tx) async {
        await tx.update('UPDATE transactions SET recurring_id = NULL, occurrence = NULL WHERE recurring_id = ?', [id]);
        await tx.update('DELETE FROM recurring WHERE id = ?', [id]);
      });
}

class GoalRepository {
  GoalRepository(this._db);
  final AppDatabase _db;

  Future<List<Goal>> all() async => (await _db.read.query(
          'SELECT g.*, (SELECT COALESCE(SUM(e.amount_minor), 0) FROM goal_entries e WHERE e.goal_id = g.id) AS saved '
          'FROM goals g ORDER BY g.id'))
      .map(Goal.fromRow)
      .toList();

  Future<List<GoalEntry>> entries(int goalId) async =>
      (await _db.read.query('SELECT * FROM goal_entries WHERE goal_id = ? ORDER BY at DESC, id DESC', [goalId]))
          .map(GoalEntry.fromRow)
          .toList();

  Future<int> save(Goal g, {int initialMinor = 0, DateTime? now}) async {
    if (g.name.trim().isEmpty) throw const ValidationException('Give the goal a name.');
    if (g.targetMinor <= 0) throw const ValidationException('Enter a target greater than zero.');
    return _db.write((tx) async {
      if (g.id != 0) {
        await tx.updateRow('goals', g.id, g.toRow());
        return g.id;
      }
      final id = await tx.insertRow('goals', g.toRow());
      if (initialMinor > 0) {
        await tx.insertRow('goal_entries', {
          'goal_id': id, 'amount_minor': initialMinor, 'at': toStamp(now ?? DateTime.now()), 'note': 'Starting amount',
        });
      }
      return id;
    });
  }

  /// Positive adds, negative withdraws. This only earmarks money you already
  /// hold, so it never appears as spending. Returns the new entry's id.
  Future<int> move(int goalId, int amountMinor, DateTime at, {String note = ''}) => _db.write((tx) async {
        if (amountMinor == 0) throw const ValidationException('Enter an amount greater than zero.');
        final saved =
            await tx.scalar('SELECT COALESCE(SUM(amount_minor), 0) FROM goal_entries WHERE goal_id = ?', [goalId]);
        if (saved + amountMinor < 0) {
          throw ValidationException('Only ${formatMoney(saved)} is set aside for this goal.');
        }
        return tx.insertRow(
            'goal_entries', {'goal_id': goalId, 'amount_minor': amountMinor, 'at': toStamp(at), 'note': note});
      });

  Future<void> deleteEntry(int id) => _db.write((tx) => tx.update('DELETE FROM goal_entries WHERE id = ?', [id]));
  Future<void> delete(int id) => _db.write((tx) => tx.update('DELETE FROM goals WHERE id = ?', [id]));
}

class ReminderRepository {
  ReminderRepository(this._db);
  final AppDatabase _db;
  Future<List<Reminder>> all() async =>
      (await _db.read.query('SELECT * FROM reminders ORDER BY at')).map(Reminder.fromRow).toList();
  Future<int> save(Reminder r) async {
    if (r.title.trim().isEmpty) throw const ValidationException('Say what to remind you about.');
    return _db.write((tx) async {
      if (r.id == 0) return tx.insertRow('reminders', r.toRow());
      await tx.updateRow('reminders', r.id, r.toRow());
      return r.id;
    });
  }

  Future<void> delete(int id) => _db.write((tx) => tx.update('DELETE FROM reminders WHERE id = ?', [id]));
}

class ChatRepository {
  ChatRepository(this._db);
  final AppDatabase _db;

  Future<List<Conversation>> conversations() async =>
      (await _db.read.query('SELECT * FROM conversations ORDER BY updated_at DESC, id DESC'))
          .map(Conversation.fromRow)
          .toList();

  Future<int> create(String title, DateTime now) => _db.write((tx) => tx.insertRow('conversations',
      {'title': title.length > 60 ? '${title.substring(0, 57)}...' : title, 'updated_at': toStamp(now)}));

  Future<List<ChatMessage>> messages(int conversationId, {int? last}) async {
    final rows = await _db.read.query(
        'SELECT * FROM (SELECT * FROM messages WHERE conversation_id = ? ORDER BY id DESC LIMIT ?) ORDER BY id',
        [conversationId, last ?? 500]);
    return rows.map(ChatMessage.fromRow).toList();
  }

  Future<int> add(int conversationId, ChatMessage m, DateTime now) => _db.write((tx) async {
        await tx.updateRow('conversations', conversationId, {'updated_at': toStamp(now)});
        return tx.insertRow('messages', {
          'conversation_id': conversationId,
          'role': m.fromUser ? 'user' : 'assistant',
          'text': m.text,
          'payload': jsonEncode(m.payload),
        });
      });

  Future<ChatMessage?> message(int id) async {
    final rows = await _db.read.query('SELECT * FROM messages WHERE id = ?', [id]);
    return rows.isEmpty ? null : ChatMessage.fromRow(rows.first);
  }

  Future<void> setPayload(int id, Map<String, dynamic> payload) =>
      _db.write((tx) => tx.updateRow('messages', id, {'payload': jsonEncode(payload)}));

  Future<void> deleteMessage(int id) => _db.write((tx) => tx.update('DELETE FROM messages WHERE id = ?', [id]));
  Future<void> clearMessages(int conversationId) =>
      _db.write((tx) => tx.update('DELETE FROM messages WHERE conversation_id = ?', [conversationId]));
  Future<void> delete(int id) => _db.write((tx) => tx.update('DELETE FROM conversations WHERE id = ?', [id]));
  Future<void> deleteAll() => _db.write((tx) => tx.update('DELETE FROM conversations'));
}

class SettingsRepository {
  SettingsRepository(this._db);
  final AppDatabase _db;
  Future<Map<String, String>> all() async =>
      {for (final r in await _db.read.query('SELECT * FROM settings')) r['key'] as String: r['value'] as String};
  Future<void> set(String key, String value) => _db.write((tx) => tx.insert(
      // OR REPLACE rather than an upsert: Android 10 and older ship a SQLite without upsert.
      'INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)',
      [key, value]));
}
