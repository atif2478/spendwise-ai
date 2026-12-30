import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as sq;

import '../domain/models.dart';
import 'database.dart';

/// Phone implementation, backed by a SQLite file in the app's private storage.
class SqfliteDatabase implements SqlDatabase {
  SqfliteDatabase._(this._db);
  final sq.Database _db;

  static Future<SqfliteDatabase> open() async {
    final path = p.join(await sq.getDatabasesPath(), 'spendwise.db');
    return SqfliteDatabase._(await sq.openDatabase(path));
  }

  @override
  Future<T> transaction<T>(Future<T> Function(SqlExecutor tx) body) => _db.transaction((t) => body(_Executor(t)));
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

class _Executor implements SqlExecutor {
  _Executor(this._t);
  final sq.DatabaseExecutor _t;
  @override
  Future<List<DbRow>> query(String sql, [List<Object?> args = const []]) => _t.rawQuery(sql, args);
  @override
  Future<int> insert(String sql, [List<Object?> args = const []]) => _t.rawInsert(sql, args);
  @override
  Future<int> update(String sql, [List<Object?> args = const []]) => _t.rawUpdate(sql, args);
  @override
  Future<void> execute(String sql) => _t.execute(sql);
}
