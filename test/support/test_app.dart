import 'package:spendwise_ai/ai/agent.dart';
import 'package:spendwise_ai/ai/ai_provider.dart';
import 'package:spendwise_ai/ai/local_assistant.dart';
import 'package:spendwise_ai/ai/tools.dart';
import 'package:spendwise_ai/data/database.dart';
import 'package:spendwise_ai/domain/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

/// The real schema and services on an in-memory SQLite database.
class TestDatabase implements SqlDatabase {
  TestDatabase(this._db);
  final ffi.Database _db;
  static Future<TestDatabase> open() async {
    ffi.sqfliteFfiInit();
    return TestDatabase(await ffi.databaseFactoryFfiNoIsolate.openDatabase(ffi.inMemoryDatabasePath,
        options: ffi.OpenDatabaseOptions(singleInstance: false)));
  }

  @override
  Future<T> transaction<T>(Future<T> Function(SqlExecutor tx) body) => _db.transaction((t) => body(_Tx(t)));
  @override
  Future<void> close() => _db.close();
  @override
  Future<List<DbRow>> query(String sql, [List<Object?> args = const []]) => _db.rawQuery(sql, args);
  @override
  Future<int> insert(String sql, [List<Object?> args = const []]) => _db.rawInsert(sql, args);
  @override
  Future<int> update(String sql, [List<Object?> args = const []]) => _db.rawUpdate(sql, args);
  @override
  Future<void> execute(String sql) => _db.execute(sql);
}

class _Tx implements SqlExecutor {
  _Tx(this._t);
  final ffi.DatabaseExecutor _t;
  @override
  Future<List<DbRow>> query(String sql, [List<Object?> args = const []]) => _t.rawQuery(sql, args);
  @override
  Future<int> insert(String sql, [List<Object?> args = const []]) => _t.rawInsert(sql, args);
  @override
  Future<int> update(String sql, [List<Object?> args = const []]) => _t.rawUpdate(sql, args);
  @override
  Future<void> execute(String sql) => _t.execute(sql);
}

class TestApp {
  TestApp._(this.s, this.cash, this.bank, this.cats);
  final FinanceServices s;
  final int cash;
  final int bank;
  final Map<String, int> cats;

  /// Thursday 19 March 2026, 14:00.
  DateTime now = DateTime(2026, 3, 19, 14);

  static Future<TestApp> create() async {
    final s = FinanceServices(await AppDatabase.open(await TestDatabase.open()));
    final accounts = await s.accounts.all();
    final cats = {for (final c in await s.categories.all()) '${c.kind == CategoryKind.income ? '+' : ''}${c.name}': c.id};
    return TestApp._(s, accounts[0].id, accounts[1].id, cats);
  }

  Future<int> add(String category, int rupees, DateTime at,
          {TxType type = TxType.expense, int? account, int? to, String text = ''}) =>
      s.transactions.save(Tx(
        type: type,
        amountMinor: rupees * 100,
        accountId: account ?? cash,
        toAccountId: to,
        categoryId: type == TxType.transfer ? null : cats[category]!,
        at: at,
        description: text,
      ));

  ToolRegistry get tools => ToolRegistry(s, () => now);

  LocalAssistant get local => LocalAssistant(() async {
        final c = await s.categories.all();
        return AssistantVocabulary(
          expenseCategories: [for (final x in c) if (x.kind == CategoryKind.expense) x.name],
          incomeCategories: [for (final x in c) if (x.kind == CategoryKind.income) x.name],
          accounts: [for (final a in await s.accounts.all()) a.name],
          goals: [for (final g in await s.goals.all()) g.name],
        );
      }, () => now);

  FinanceAgent agent([AiProvider? primary]) => FinanceAgent(
      primary: primary ?? local, fallback: local, tools: tools, chat: s.chat, now: () => now);
}
