import '../core/dates.dart';
import '../data/database.dart';
import '../domain/models.dart';

/// Headline figures for a period, in the base currency. Transfers are never
/// counted; refunds reduce expenses.
class PeriodSummary {
  const PeriodSummary(this.span, this.incomeMinor, this.expenseMinor, this.count);
  final Span span;
  final int incomeMinor;
  final int expenseMinor;
  final int count;

  int get netMinor => incomeMinor - expenseMinor;

  /// Null when there is no income: a rate would be meaningless.
  double? get savingsRate => incomeMinor <= 0 ? null : netMinor / incomeMinor * 100;
  double? get incomeToExpense => expenseMinor <= 0 ? null : incomeMinor / expenseMinor;

  /// Averaged over days that have happened, so a new month is not understated.
  int dailyAverage(DateTime now) {
    final d = span.elapsedDays(now);
    return d == 0 ? 0 : (expenseMinor / d).round();
  }
}

class CategoryTotal {
  const CategoryTotal(this.categoryId, this.totalMinor, this.count);
  final int? categoryId;
  final int totalMinor;
  final int count;
}

class SeriesPoint {
  const SeriesPoint(this.span, this.label, this.incomeMinor, this.expenseMinor);
  final Span span;
  final String label;
  final int incomeMinor;
  final int expenseMinor;
  int get netMinor => incomeMinor - expenseMinor;
}

class DayTotal {
  const DayTotal(this.incomeMinor, this.expenseMinor, this.count);
  final int incomeMinor;
  final int expenseMinor;
  final int count;
}

const _kExpense = "CASE t.type WHEN 'expense' THEN t.base_minor WHEN 'refund' THEN -t.base_minor ELSE 0 END";
const _kIncome = "CASE t.type WHEN 'income' THEN t.base_minor ELSE 0 END";

/// Percentage change, or null when there is nothing to compare against.
double? changePercent(int now, int before) => before <= 0 ? null : (now - before) / before * 100;

class AnalyticsService {
  AnalyticsService(this._db);
  final AppDatabase _db;

  Future<PeriodSummary> summary(Span span, {int? accountId}) async {
    final r = (await _db.read.query(
      'SELECT SUM($_kIncome) AS i, SUM($_kExpense) AS e, COUNT(*) AS n FROM transactions t '
      'WHERE t.at >= ? AND t.at < ? ${accountId == null ? '' : 'AND t.account_id = ?'}',
      [toDay(span.start), toDay(span.end), ?accountId],
    ))
        .first;
    return PeriodSummary(span, _i(r['i']), _i(r['e']), _i(r['n']));
  }

  /// Totals per top-level category, largest first.
  Future<List<CategoryTotal>> byCategory(Span span, {CategoryKind kind = CategoryKind.expense}) async {
    final types = kind == CategoryKind.expense ? "('expense','refund')" : "('income')";
    final value = kind == CategoryKind.expense ? _kExpense : _kIncome;
    final rows = await _db.read.query(
      'SELECT t.category_id AS c, SUM($value) AS total, COUNT(*) AS n FROM transactions t '
      'WHERE t.type IN $types AND t.at >= ? AND t.at < ? GROUP BY t.category_id ORDER BY total DESC',
      [toDay(span.start), toDay(span.end)],
    );
    return rows.map((r) => CategoryTotal(r['c'] as int?, _i(r['total']), _i(r['n']))).toList();
  }

  /// Net spending; [categoryId] may be a category or a subcategory.
  Future<int> spent(Span span, {int? categoryId}) => _db.read.scalar(
        'SELECT SUM($_kExpense) FROM transactions t WHERE t.at >= ? AND t.at < ? '
        '${categoryId == null ? '' : 'AND (t.category_id = ? OR t.subcategory_id = ?)'}',
        [toDay(span.start), toDay(span.end), ?categoryId, ?categoryId],
      );

  Future<Map<String, DayTotal>> byDay(Span span) async {
    final rows = await _db.read.query(
      'SELECT substr(t.at, 1, 10) AS d, SUM($_kIncome) AS i, SUM($_kExpense) AS e, COUNT(*) AS n '
      'FROM transactions t WHERE t.at >= ? AND t.at < ? GROUP BY d',
      [toDay(span.start), toDay(span.end)],
    );
    return {for (final r in rows) r['d'] as String: DayTotal(_i(r['i']), _i(r['e']), _i(r['n']))};
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  /// The last [count] periods ending with the one that contains [now].
  Future<List<SeriesPoint>> trend(PeriodUnit unit, int count, DateTime now,
      {int weekStart = DateTime.monday, int? categoryId}) async {
    final spans = [
      for (var i = count - 1; i >= 0; i--) periodSpan(unit, now, offset: -i, weekStart: weekStart),
    ];
    final rows = await _db.read.query(
      'SELECT substr(t.at, 1, 10) AS d, SUM($_kIncome) AS i, SUM($_kExpense) AS e FROM transactions t '
      'WHERE t.at >= ? AND t.at < ? ${categoryId == null ? '' : 'AND (t.category_id = ? OR t.subcategory_id = ?)'} '
      'GROUP BY d',
      [toDay(spans.first.start), toDay(spans.last.end), ?categoryId, ?categoryId],
    );
    final income = List.filled(count, 0);
    final expense = List.filled(count, 0);
    for (final r in rows) {
      final day = DateTime.parse(r['d'] as String);
      final at = spans.indexWhere((s) => s.contains(day));
      if (at < 0) continue;
      income[at] += _i(r['i']);
      expense[at] += _i(r['e']);
    }
    return [
      for (var i = 0; i < count; i++)
        SeriesPoint(
          spans[i],
          switch (unit) {
            PeriodUnit.week => '${spans[i].start.day} ${_months[spans[i].start.month - 1]}',
            PeriodUnit.month => _months[spans[i].start.month - 1],
            PeriodUnit.quarter => 'Q${(spans[i].start.month + 2) ~/ 3}',
            PeriodUnit.year => '${spans[i].start.year}',
          },
          income[i],
          expense[i],
        ),
    ];
  }

  /// Splits one period into its natural smaller steps for a detail chart.
  Future<List<SeriesPoint>> breakdown(Span span, PeriodUnit unit) async {
    final days = await byDay(span);
    final out = <SeriesPoint>[];
    if (unit == PeriodUnit.week || unit == PeriodUnit.month) {
      for (var d = span.start; d.isBefore(span.end); d = addDays(d, 1)) {
        final t = days[toDay(d)];
        out.add(SeriesPoint(Span(d, addDays(d, 1)), unit == PeriodUnit.week ? _days[d.weekday - 1] : '${d.day}',
            t?.incomeMinor ?? 0, t?.expenseMinor ?? 0));
      }
      return out;
    }
    for (var m = span.start; m.isBefore(span.end); m = DateTime(m.year, m.month + 1)) {
      var i = 0, e = 0;
      final prefix = toDay(m).substring(0, 7);
      days.forEach((k, v) {
        if (k.startsWith(prefix)) {
          i += v.incomeMinor;
          e += v.expenseMinor;
        }
      });
      out.add(SeriesPoint(periodSpan(PeriodUnit.month, m), _months[m.month - 1], i, e));
    }
    return out;
  }

  Future<List<Tx>> largest(Span span, {int limit = 5, TxType type = TxType.expense}) async => (await _db.read.query(
        'SELECT * FROM transactions t WHERE t.type = ? AND t.at >= ? AND t.at < ? '
        'ORDER BY t.base_minor DESC, t.at DESC LIMIT ?',
        [type.name, toDay(span.start), toDay(span.end), limit],
      ))
          .map(Tx.fromRow)
          .toList();

  /// First day with any record, or null for an empty ledger.
  Future<DateTime?> firstDay() async {
    final r = await _db.read.query('SELECT MIN(at) AS m FROM transactions');
    final v = r.first['m'] as String?;
    return v == null ? null : dayOf(fromStamp(v));
  }

  static int _i(Object? v) => (v as num?)?.toInt() ?? 0;
}
