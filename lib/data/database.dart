import 'dart:async';

import '../core/dates.dart';
import '../domain/models.dart';

/// The small slice of SQL the app needs. The phone build implements it with
/// sqflite; tests use an in-memory engine. Nothing above this line knows which.
abstract interface class SqlExecutor {
  Future<List<DbRow>> query(String sql, [List<Object?> args = const []]);
  Future<int> insert(String sql, [List<Object?> args = const []]);

  /// Runs an update or delete and returns the number of affected rows.
  Future<int> update(String sql, [List<Object?> args = const []]);
  Future<void> execute(String sql);
}

abstract interface class SqlDatabase implements SqlExecutor {
  Future<T> transaction<T>(Future<T> Function(SqlExecutor tx) body);
  Future<void> close();
}

extension SqlHelpers on SqlExecutor {
  Future<int> insertRow(String table, DbRow row, {bool ignoreConflict = false}) {
    final keys = row.keys.toList();
    return insert(
      'INSERT ${ignoreConflict ? 'OR IGNORE ' : ''}INTO $table (${keys.join(', ')}) '
      'VALUES (${List.filled(keys.length, '?').join(', ')})',
      row.values.toList(),
    );
  }

  Future<int> updateRow(String table, int id, DbRow row) =>
      update('UPDATE $table SET ${row.keys.map((k) => '$k = ?').join(', ')} WHERE id = ?', [...row.values, id]);

  Future<int> scalar(String sql, [List<Object?> args = const []]) async {
    final rows = await query(sql, args);
    return rows.isEmpty ? 0 : (rows.first.values.first as num?)?.toInt() ?? 0;
  }
}

/// Owns the connection and announces every committed change, which is what
/// keeps the dashboard, budgets and charts current without manual refreshes.
class AppDatabase {
  AppDatabase._(this._db);
  final SqlDatabase _db;
  final _changes = StreamController<void>.broadcast();

  Stream<void> get changes => _changes.stream;
  SqlExecutor get read => _db;

  static Future<AppDatabase> open(SqlDatabase db) async {
    final app = AppDatabase._(db);
    await migrate(db);
    return app;
  }

  /// Runs [body] atomically; if anything throws, nothing is saved.
  Future<T> write<T>(Future<T> Function(SqlExecutor tx) body) async {
    final result = await _db.transaction(body);
    _changes.add(null);
    return result;
  }

  Future<void> close() async {
    await _changes.close();
    await _db.close();
  }
}

const int kSchemaVersion = 2;

/// Every table that belongs in a backup, parents before children.
const List<String> kBackupTables = [
  'accounts', 'categories', 'recurring', 'transactions', 'budgets', 'budget_alerts',
  'goals', 'goal_entries', 'reminders', 'conversations', 'messages', 'settings',
];

Future<void> migrate(SqlDatabase db) async {
  await db.execute('PRAGMA foreign_keys = ON');
  final version = await db.scalar('PRAGMA user_version');
  if (version >= kSchemaVersion) return;
  await db.transaction((tx) async {
    if (version < 1) {
      for (final sql in _schemaV1) {
        await tx.execute(sql);
      }
      await _seed(tx);
    }
    if (version < 2) await addMissingCategories(tx);
    await tx.execute('PRAGMA user_version = $kSchemaVersion');
  });
}

const List<String> _schemaV1 = [
  '''CREATE TABLE accounts (
    id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL,
    currency TEXT NOT NULL, rate REAL NOT NULL DEFAULT 1 CHECK (rate > 0),
    opening_minor INTEGER NOT NULL DEFAULT 0, icon TEXT NOT NULL, color INTEGER NOT NULL,
    archived INTEGER NOT NULL DEFAULT 0)''',
  '''CREATE TABLE categories (
    id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, kind TEXT NOT NULL,
    parent_id INTEGER REFERENCES categories(id), icon TEXT NOT NULL, color INTEGER NOT NULL,
    archived INTEGER NOT NULL DEFAULT 0)''',
  '''CREATE TABLE recurring (
    id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL,
    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
    account_id INTEGER NOT NULL REFERENCES accounts(id), to_account_id INTEGER REFERENCES accounts(id),
    category_id INTEGER REFERENCES categories(id), frequency TEXT NOT NULL,
    every INTEGER NOT NULL DEFAULT 1 CHECK (every > 0), start_at TEXT NOT NULL, end_day TEXT,
    next_index INTEGER NOT NULL DEFAULT 0, paused INTEGER NOT NULL DEFAULT 0,
    auto_post INTEGER NOT NULL DEFAULT 1, is_subscription INTEGER NOT NULL DEFAULT 0,
    remind_days INTEGER NOT NULL DEFAULT 1)''',
  '''CREATE TABLE transactions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    type TEXT NOT NULL CHECK (type IN ('expense','income','transfer','refund')),
    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0), base_minor INTEGER NOT NULL,
    to_amount_minor INTEGER, account_id INTEGER NOT NULL REFERENCES accounts(id),
    to_account_id INTEGER REFERENCES accounts(id), category_id INTEGER REFERENCES categories(id),
    subcategory_id INTEGER REFERENCES categories(id), at TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '', notes TEXT NOT NULL DEFAULT '', payment_method TEXT,
    tags TEXT NOT NULL DEFAULT '', receipt TEXT, location TEXT,
    recurring_id INTEGER REFERENCES recurring(id) ON DELETE SET NULL, occurrence INTEGER,
    CHECK (type <> 'transfer' OR (to_account_id IS NOT NULL AND to_account_id <> account_id)))''',
  // The database itself refuses to post the same scheduled payment twice.
  'CREATE UNIQUE INDEX tx_occurrence ON transactions (recurring_id, occurrence) WHERE recurring_id IS NOT NULL',
  'CREATE INDEX tx_at ON transactions (at)',
  'CREATE INDEX tx_category ON transactions (category_id, at)',
  'CREATE INDEX tx_account ON transactions (account_id, at)',
  'CREATE INDEX tx_to_account ON transactions (to_account_id)',
  '''CREATE TABLE budgets (
    id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, category_id INTEGER REFERENCES categories(id),
    period TEXT NOT NULL, limit_minor INTEGER NOT NULL CHECK (limit_minor > 0),
    start_day TEXT, end_day TEXT, thresholds TEXT NOT NULL DEFAULT '50,75,90,100')''',
  '''CREATE TABLE budget_alerts (
    budget_id INTEGER NOT NULL REFERENCES budgets(id) ON DELETE CASCADE,
    period_start TEXT NOT NULL, threshold INTEGER NOT NULL,
    PRIMARY KEY (budget_id, period_start, threshold))''',
  '''CREATE TABLE goals (
    id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
    target_minor INTEGER NOT NULL CHECK (target_minor > 0), target_day TEXT,
    description TEXT NOT NULL DEFAULT '', icon TEXT NOT NULL, color INTEGER NOT NULL)''',
  '''CREATE TABLE goal_entries (
    id INTEGER PRIMARY KEY AUTOINCREMENT, goal_id INTEGER NOT NULL REFERENCES goals(id) ON DELETE CASCADE,
    amount_minor INTEGER NOT NULL, at TEXT NOT NULL, note TEXT NOT NULL DEFAULT '')''',
  '''CREATE TABLE reminders (
    id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, at TEXT NOT NULL,
    repeat TEXT NOT NULL DEFAULT 'none', enabled INTEGER NOT NULL DEFAULT 1)''',
  '''CREATE TABLE conversations (
    id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, updated_at TEXT NOT NULL)''',
  '''CREATE TABLE messages (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    conversation_id INTEGER NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
    role TEXT NOT NULL, text TEXT NOT NULL, payload TEXT NOT NULL DEFAULT '{}')''',
  'CREATE INDEX msg_conversation ON messages (conversation_id, id)',
  'CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
];

const _expense = [
  ('Food & Dining', 'food', 0xFFEB6834), ('Groceries', 'groceries', 0xFF1BAF7A),
  ('Transportation', 'transport', 0xFF3987E5), ('Fuel', 'fuel', 0xFFEDA100),
  ('Shopping', 'shopping', 0xFFE87BA4), ('Entertainment', 'entertainment', 0xFF7A6FE0),
  ('Education', 'education', 0xFF2F9FB5), ('Healthcare', 'health', 0xFFE34948),
  ('Bills & Utilities', 'bills', 0xFF9A7B2E), ('Rent', 'rent', 0xFF5B7FA6),
  ('Travel', 'travel', 0xFF20A4C4), ('Personal Care', 'care', 0xFFC26BC9),
  ('Subscriptions', 'subscription', 0xFF5C6BD6), ('Gifts', 'gift', 0xFFD1618F),
  ('Other', 'other', 0xFF8B98B0),
  ..._expenseV2,
];
const _income = [
  ('Salary', 'salary', 0xFF1BAF7A), ('Freelancing', 'freelance', 0xFF3987E5),
  ('Business', 'business', 0xFFEDA100), ('Investments', 'investment', 0xFF7A6FE0),
  ('Gifts', 'gift', 0xFFD1618F), ('Bonuses', 'bonus', 0xFFEB6834), ('Other', 'other', 0xFF8B98B0),
  ..._incomeV2,
];

// Added in version 2 of the database.
const _expenseV2 = [
  ('Debt & Loans', 'bank', 0xFFB5574B), ('Family', 'family', 0xFFE87BA4), ('Charity', 'charity', 0xFF1BAF7A),
  ('Committee', 'group', 0xFF7A6FE0), ('Home & Repairs', 'tools', 0xFF9A7B2E), ('Vehicle Care', 'car', 0xFF5B7FA6),
  ('Fitness', 'gym', 0xFF6B9E3F),
];
const _incomeV2 = [
  ('Pocket Money', 'savings', 0xFFEDA100), ('Family Support', 'family', 0xFFE87BA4), ('Rental Income', 'rent', 0xFF5B7FA6),
  ('Sold Items', 'shopping', 0xFF2F9FB5), ('Loan Received', 'bank', 0xFFB5574B),
];
const _subcategories = {
  'Food & Dining': ['Restaurants', 'Tea & Coffee', 'Delivery'],
  'Transportation': ['Ride-hailing', 'Bus & Metro', 'Rickshaw'],
  'Bills & Utilities': ['Electricity', 'Gas', 'Water', 'Internet', 'Mobile'],
  'Shopping': ['Clothing', 'Electronics', 'Household'],
};

/// Default categories with fixed ids, subcategories after their parents.
List<DbRow> defaultCategoryRows() {
  final parents = <DbRow>[];
  final children = <DbRow>[];
  var id = 0;
  for (final (kind, list) in [('expense', _expense), ('income', _income)]) {
    for (final (name, icon, color) in list) {
      parents.add({'id': ++id, 'name': name, 'kind': kind, 'parent_id': null, 'icon': icon, 'color': color});
    }
  }
  for (final p in parents.where((p) => p['kind'] == 'expense')) {
    for (final sub in _subcategories[p['name']] ?? const <String>[]) {
      children.add({...p, 'id': ++id, 'name': sub, 'parent_id': p['id']});
    }
  }
  return [...parents, ...children];
}

/// Gives existing users the newer default categories. One they already made
/// with the same name is left alone.
Future<void> addMissingCategories(SqlExecutor tx) async {
  for (final (kind, list) in [('expense', _expenseV2), ('income', _incomeV2)]) {
    for (final (name, icon, color) in list) {
      final found = await tx.scalar(
          'SELECT COUNT(*) FROM categories WHERE LOWER(name) = LOWER(?) AND kind = ? AND parent_id IS NULL', [name, kind]);
      if (found == 0) await tx.insertRow('categories', {'name': name, 'kind': kind, 'icon': icon, 'color': color});
    }
  }
}

Future<void> _seed(SqlExecutor tx) async {
  for (final row in defaultCategoryRows()) {
    await tx.insertRow('categories', row);
  }
  for (final (name, type, icon, color) in const [
    ('Cash', 'cash', 'cash', 0xFF1BAF7A),
    ('Bank Account', 'bank', 'bank', 0xFF3987E5),
  ]) {
    await tx.insertRow('accounts', {
      'name': name, 'type': type, 'currency': 'PKR', 'icon': icon, 'color': color,
    });
  }
  await tx.insertRow('settings', {'key': 'installed_on', 'value': toDay(DateTime.now())});
}
