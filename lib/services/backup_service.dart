import 'dart:convert';

import '../core/dates.dart';
import '../core/money.dart';
import '../data/database.dart';
import '../data/repositories.dart';
import '../domain/models.dart';

/// Reads and writes the complete JSON backup. API keys and the app PIN live in
/// the phone's secure storage and are deliberately never part of it.
class BackupService {
  BackupService(this._db);
  final AppDatabase _db;

  static const format = 'spendwise-backup';

  Future<String> export(DateTime now, {Map<String, String> receiptsBase64 = const {}}) async {
    final tables = <String, Object?>{};
    for (final t in kBackupTables) {
      tables[t] = await _db.read.query('SELECT * FROM $t');
    }
    return jsonEncode({
      'format': format,
      'version': kSchemaVersion,
      'created_at': toStamp(now),
      'tables': tables,
      'receipts': receiptsBase64,
    });
  }

  /// Checks a file and describes it, without changing anything.
  ({String createdAt, int transactions, int accounts, int receipts}) inspect(String json) {
    final data = _parse(json);
    int n(String t) => ((data['tables'] as Map)[t] as List?)?.length ?? 0;
    return (
      createdAt: data['created_at'] as String? ?? '',
      transactions: n('transactions'),
      accounts: n('accounts'),
      receipts: (data['receipts'] as Map?)?.length ?? 0,
    );
  }

  /// Replaces all data with the backup's. All-or-nothing: a damaged file leaves
  /// the current data untouched. Returns the receipt images to write to disk.
  Future<Map<String, String>> restore(String json) async {
    final data = _parse(json);
    final tables = data['tables'] as Map<String, dynamic>;
    try {
      await _db.write((tx) async {
        for (final t in kBackupTables.reversed) {
          // Subcategories point at their parents, so they go first.
          if (t == 'categories') await tx.update('DELETE FROM categories WHERE parent_id IS NOT NULL');
          await tx.update('DELETE FROM $t');
        }
        for (final t in kBackupTables) {
          final columns = (await tx.query('PRAGMA table_info($t)')).map((r) => r['name'] as String).toSet();
          final rows = [...(tables[t] as List? ?? const [])];
          if (t == 'categories') {
            rows.sort((a, b) => ((a as Map)['parent_id'] == null ? 0 : 1) - ((b as Map)['parent_id'] == null ? 0 : 1));
          }
          for (final r in rows) {
            // Only known columns: names from a file never reach the SQL text.
            final row = {
              for (final e in (r as Map<String, dynamic>).entries)
                if (columns.contains(e.key)) e.key: e.value as Object?,
            };
            await tx.insertRow(t, row);
          }
        }
        if ((data['version'] as num? ?? 1) < 2) await addMissingCategories(tx);
        if (await tx.scalar('SELECT COUNT(*) FROM accounts') == 0) {
          throw const ValidationException('This backup has no accounts in it.');
        }
      });
    } on ValidationException {
      rethrow;
    } catch (_) {
      throw const ValidationException('This backup is damaged, so nothing was changed.');
    }
    final names = RegExp(r'^[\w-]+\.(webp|jpg|jpeg|png)$');
    return {
      for (final e in ((data['receipts'] as Map?) ?? const {}).entries)
        if (names.hasMatch(e.key as String)) e.key as String: e.value as String,
    };
  }

  Map<String, dynamic> _parse(String json) {
    final Object? data;
    try {
      data = jsonDecode(json);
    } on FormatException {
      throw const ValidationException('This file is not a SpendWise backup.');
    }
    if (data is! Map<String, dynamic> || data['format'] != format || data['tables'] is! Map<String, dynamic>) {
      throw const ValidationException('This file is not a SpendWise backup.');
    }
    if ((data['version'] as num? ?? 0) > kSchemaVersion) {
      throw const ValidationException('This backup was made by a newer version of SpendWise. Update the app first.');
    }
    return data;
  }

  /// Erases everything and starts again with the default categories.
  Future<void> reset() => restore(jsonEncode({
        'format': format,
        'version': kSchemaVersion,
        'tables': {
          'accounts': [
            const Account(name: 'Cash', icon: 'cash', color: 0xFF1BAF7A).toRow(),
            const Account(name: 'Bank Account', type: AccountType.bank, icon: 'bank', color: 0xFF3987E5).toRow(),
          ],
          'categories': defaultCategoryRows(),
        },
      }));

  static String csv(List<Tx> list, Map<int, Category> categories, Map<int, Account> accounts) {
    // Spreadsheets run cells that start with these characters as formulas.
    String cell(Object? v) {
      var s = '${v ?? ''}';
      if (RegExp(r'^[=+\-@\t\r]').hasMatch(s) && num.tryParse(s) == null) s = "'$s";
      return RegExp('[",\n\r]').hasMatch(s) ? '"${s.replaceAll('"', '""')}"' : s;
    }

    final b = StringBuffer('\uFEFF')
      ..writeln('Date,Time,Type,Description,Category,Subcategory,Amount,Currency,Account,To account,'
          'Payment method,Tags,Notes,Location,Amount in PKR');
    for (final t in list) {
      final a = accounts[t.accountId];
      final stamp = toStamp(t.at);
      b.writeln([
        stamp.substring(0, 10), stamp.substring(11), t.type.label, t.description,
        categories[t.categoryId]?.name, categories[t.subcategoryId]?.name,
        toMajor(t.amountMinor).toStringAsFixed(2), a?.currency, a?.name, accounts[t.toAccountId]?.name,
        t.paymentMethod, t.tags.join('; '), t.notes, t.location, toMajor(t.baseMinor).toStringAsFixed(2),
      ].map(cell).join(','));
    }
    return b.toString();
  }
}
