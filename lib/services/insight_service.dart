import 'dart:math' as math;

import '../core/dates.dart';
import '../core/money.dart';
import '../data/database.dart';
import '../domain/models.dart';
import 'analytics_service.dart';
import 'budget_service.dart';
import 'recurring_service.dart';

/// A statistical estimate of how the current month will end.
class Forecast {
  const Forecast({
    required this.spentMinor,
    required this.projectedExpenseMinor,
    required this.projectedIncomeMinor,
    required this.projectedBalanceMinor,
    required this.scheduledExpenseMinor,
    required this.variableDailyMinor,
    required this.nextMonthMinor,
    required this.monthsOfHistory,
  });
  final int spentMinor;
  final int projectedExpenseMinor;
  final int projectedIncomeMinor;
  final int projectedBalanceMinor;
  final int scheduledExpenseMinor;
  final int variableDailyMinor;
  final int nextMonthMinor;
  final int monthsOfHistory;

  int get projectedSavingsMinor => projectedIncomeMinor - projectedExpenseMinor;
  String get confidence => monthsOfHistory >= 3 ? 'good' : monthsOfHistory >= 1 ? 'fair' : 'low';
}

enum InsightTone { good, info, warning, critical }

class Insight {
  const Insight(this.id, this.tone, this.icon, this.title, this.body, {this.txIds = const []});
  final String id;
  final InsightTone tone;
  final String icon;
  final String title;
  final String body;
  final List<int> txIds;
}

class HealthPart {
  const HealthPart(this.name, this.score, this.max, this.detail);
  final String name;
  final int score;
  final int max;
  final String detail;
}

class HealthReport {
  const HealthReport(this.parts, {required this.hasData});
  final List<HealthPart> parts;
  final bool hasData;
  int get score {
    final max = parts.fold(0, (a, p) => a + p.max);
    return max == 0 ? 0 : (parts.fold(0, (a, p) => a + p.score) / max * 100).round();
  }

  String get label => switch (score) { >= 80 => 'Excellent', >= 60 => 'Good', >= 40 => 'Fair', _ => 'Needs attention' };
}

/// Local, rule-based intelligence. Everything here works with no connection.
class InsightService {
  InsightService(this._db, this._analytics, this._budgets, this._recurring);
  final AppDatabase _db;
  final AnalyticsService _analytics;
  final BudgetService _budgets;
  final RecurringService _recurring;

  /// Spending = spent so far + everyday spending for the days left + scheduled
  /// payments still due. The everyday rate blends this month's pace with the
  /// previous three months, trusting this month more as it goes on.
  Future<Forecast> forecast(DateTime now, int balanceMinor) async {
    final month = periodSpan(PeriodUnit.month, now);
    final sum = await _analytics.summary(month);
    final first = await _analytics.firstDay();
    Future<int> variable(Span s) => _db.read.scalar(
          "SELECT SUM(CASE type WHEN 'expense' THEN base_minor WHEN 'refund' THEN -base_minor ELSE 0 END) "
          'FROM transactions WHERE recurring_id IS NULL AND at >= ? AND at < ?',
          [toDay(s.start), toDay(s.end)],
        );

    final elapsed = month.elapsedDays(now);
    final left = month.days - elapsed;
    final current = await variable(month) / elapsed;
    var histStart = DateTime(month.start.year, month.start.month - 3);
    if (first != null && first.isAfter(histStart)) histStart = first;
    final histDays = histStart.isBefore(month.start) ? daysBetween(histStart, month.start) : 0;
    final double daily;
    if (histDays < 14) {
      daily = current;
    } else {
      final past = await variable(Span(histStart, month.start)) / histDays;
      final w = elapsed / month.days;
      daily = current * w + past * (1 - w);
    }
    final variableDaily = math.max(0, daily.round());

    var dueOut = 0, dueIn = 0;
    final rates = {
      for (final r in await _db.read.query('SELECT id, rate FROM accounts')) r['id']: (r['rate'] as num).toDouble(),
    };
    for (final item in await _recurring.upcoming(now, month.end)) {
      final base = (item.rule.amountMinor * (rates[item.rule.accountId] ?? 1)).round();
      if (item.rule.type == TxType.expense) dueOut += base;
      if (item.rule.type == TxType.income) dueIn += base;
    }
    final more = variableDaily * left + dueOut;

    // Next month: straight-line fit through up to six complete months.
    final series = (await _analytics.trend(PeriodUnit.month, 7, now)).sublist(0, 6);
    final full = series.where((p) => first != null && !p.span.start.isBefore(DateTime(first.year, first.month))).toList();
    final values = full.map((p) => p.expenseMinor.toDouble()).toList();
    final next = values.length >= 3
        ? math.max(0, _fit(values, values.length + 1)).round()
        : sum.expenseMinor + more;
    return Forecast(
      spentMinor: sum.expenseMinor,
      projectedExpenseMinor: sum.expenseMinor + more,
      projectedIncomeMinor: sum.incomeMinor + dueIn,
      projectedBalanceMinor: balanceMinor + dueIn - more,
      scheduledExpenseMinor: dueOut,
      variableDailyMinor: variableDaily,
      nextMonthMinor: next,
      monthsOfHistory: full.length,
    );
  }

  /// Least-squares line through (0..n-1, y), evaluated at [x].
  static double _fit(List<double> y, int x) {
    final n = y.length;
    final mx = (n - 1) / 2;
    final my = y.reduce((a, b) => a + b) / n;
    var num = 0.0, den = 0.0;
    for (var i = 0; i < n; i++) {
      num += (i - mx) * (y[i] - my);
      den += (i - mx) * (i - mx);
    }
    return my + (den == 0 ? 0 : num / den) * (x - mx);
  }

  Future<HealthReport> health(DateTime now, int balanceMinor, {int weekStart = DateTime.monday}) async {
    // The last three complete months, or this month for a new user.
    final past = Span(DateTime(now.year, now.month - 3), DateTime(now.year, now.month));
    var sum = await _analytics.summary(past);
    final first = await _analytics.firstDay();
    if (first == null) return const HealthReport([], hasData: false);
    var months = 3.0;
    if (sum.count == 0) {
      sum = await _analytics.summary(periodSpan(PeriodUnit.month, now));
      months = 1;
    } else if (first.isAfter(past.start)) {
      months = math.max(daysBetween(first, past.end) / 30.4, 0.5);
    }
    int scaled(double v, int max) => (v.clamp(0, 1) * max).round();
    final rate = sum.savingsRate;
    final parts = <HealthPart>[
      HealthPart('Savings rate', rate == null ? 0 : scaled(rate / 20, 40), 40,
          rate == null ? 'No income recorded yet' : '${formatPercent(rate)} of income kept; 20% earns full marks'),
    ];
    final budgets = (await _budgets.statuses(now, weekStart: weekStart)).where((b) => b.active).toList();
    if (budgets.isNotEmpty) {
      final ok = budgets.where((b) => b.level != BudgetLevel.exceeded).length;
      parts.add(HealthPart('Budgets', scaled(ok / budgets.length, 30), 30, '$ok of ${budgets.length} within limit'));
    }
    final monthly = sum.expenseMinor / months;
    final cover = monthly <= 0 ? 0.0 : balanceMinor / monthly;
    parts.add(HealthPart('Cash cushion', monthly <= 0 ? 0 : scaled(cover / 3, 30), 30,
        monthly <= 0 ? 'No spending recorded yet' : 'Balance covers ${math.max(0, cover).toStringAsFixed(1)} months; 3 earns full marks'));
    return HealthReport(parts, hasData: true);
  }

  Future<List<Insight>> insights(DateTime now, int balanceMinor, Map<int, Category> categories,
      {int weekStart = DateTime.monday}) async {
    final out = <Insight>[];
    final month = periodSpan(PeriodUnit.month, now);
    final sum = await _analytics.summary(month);
    if (sum.count == 0 && await _analytics.firstDay() == null) return out;
    String name(int? id) => categories[id]?.name ?? 'Uncategorised';

    // Budget risk.
    final fc = await forecast(now, balanceMinor);
    final statuses = await _budgets.statuses(now, weekStart: weekStart);
    for (final b in statuses) {
      if (!b.active) continue;
      if (b.level == BudgetLevel.exceeded) {
        out.add(Insight('budget-over-${b.budget.id}', InsightTone.critical, 'alert', '${b.budget.name} budget exceeded',
            'You are ${formatMoney(-b.remainingMinor)} over the ${formatMoney(b.budget.limitMinor)} limit.'));
        continue;
      }
      final elapsed = b.span.elapsedDays(now);
      if (elapsed < 3 || b.spentMinor <= 0) continue;
      final projected = b.budget.categoryId == null && b.budget.period == BudgetPeriod.monthly
          ? fc.projectedExpenseMinor
          : (b.spentMinor / elapsed * b.span.days).round();
      if (projected > b.budget.limitMinor * 1.05) {
        out.add(Insight('budget-risk-${b.budget.id}', InsightTone.warning, 'trend', '${b.budget.name} may go over budget',
            'At this pace you would reach about ${formatMoney(_round(projected))} of ${formatMoney(b.budget.limitMinor)}. '
            'Keeping to ${formatMoney(b.perDayMinor)} a day avoids that.'));
      }
    }

    // Same days of last month, so a part-month is never judged against a full one.
    final elapsed = month.elapsedDays(now);
    final prev = periodSpan(PeriodUnit.month, now, offset: -1);
    final prevCut = addDays(prev.start, math.min(elapsed, prev.days));
    final before = Span(prev.start, prevCut);
    final nowCats = await _analytics.byCategory(month);
    final oldCats = {for (final c in await _analytics.byCategory(before)) c.categoryId: c.totalMinor};
    var listed = 0;
    for (final c in nowCats) {
      final old = oldCats[c.categoryId] ?? 0;
      final pct = changePercent(c.totalMinor, old);
      if (pct == null || (c.totalMinor - old).abs() < 50000 || listed >= 3) continue;
      if (pct >= 15) {
        listed++;
        out.add(Insight('cat-up-${c.categoryId}', pct >= 40 ? InsightTone.warning : InsightTone.info,
            'up', '${name(c.categoryId)} is up ${formatPercent(pct)}',
            '${formatMoney(c.totalMinor)} so far, against ${formatMoney(old)} by this day last month.'
            '${pct >= 40 && !statuses.any((b) => b.budget.categoryId == c.categoryId) ? ' Setting a budget for it would help.' : ''}'));
      } else if (pct <= -20) {
        listed++;
        out.add(Insight('cat-down-${c.categoryId}', InsightTone.good, 'down',
            '${name(c.categoryId)} is down ${formatPercent(-pct)}',
            '${formatMoney(c.totalMinor)} so far, against ${formatMoney(old)} by this day last month.'));
      }
    }

    out.addAll(await _unusual(now, name));
    out.addAll(await _duplicates(now, name));

    // Savings rate movement between complete months.
    final last = await _analytics.summary(prev);
    final older = await _analytics.summary(periodSpan(PeriodUnit.month, now, offset: -2));
    final r1 = last.savingsRate, r0 = older.savingsRate;
    if (r1 != null && r0 != null && (r1 - r0).abs() >= 3) {
      out.add(Insight('rate', r1 > r0 ? InsightTone.good : InsightTone.info, 'savings',
          r1 > r0 ? 'Your savings rate improved last month' : 'Your savings rate slipped last month',
          'It went from ${formatPercent(r0)} to ${formatPercent(r1)}.'));
    }
    if (r1 != null && r1 < 20 && last.incomeMinor > 0) {
      final extra = _round((last.incomeMinor * (math.min(20, math.max(0, r1) + 5) - r1) / 100).round());
      if (extra > 0) {
        out.add(Insight('save-more', InsightTone.info, 'goal', 'Room to save more',
            'You kept ${formatPercent(r1)} of last month\'s income. Setting aside another ${formatMoney(extra)} '
            'would lift that to about ${formatPercent(math.min(20, math.max(0.0, r1) + 5).toDouble())}.'));
      }
    }

    final subs = (await _db.read.query('SELECT * FROM recurring WHERE is_subscription = 1 AND paused = 0'))
        .map(RecurringRule.fromRow)
        .where((r) => !r.finished)
        .toList();
    if (subs.isNotEmpty) {
      final total = subs.fold(0, (a, r) => a + r.monthlyMinor);
      out.add(Insight('subs', InsightTone.info, 'subscription',
          '${subs.length} active subscription${subs.length == 1 ? '' : 's'}',
          'Together they cost about ${formatMoney(_round(total))} a month, or ${formatMoney(_round(total * 12))} a year.'));
    }

    out.addAll(await _weekdayPattern(now));
    if (nowCats.length >= 2 && nowCats[1].totalMinor > 0) {
      out.add(Insight('top', InsightTone.info, 'chart', '${name(nowCats.first.categoryId)} leads this month',
          'It accounts for ${formatMoney(nowCats.first.totalMinor)}. ${name(nowCats[1].categoryId)} is second at '
          '${formatMoney(nowCats[1].totalMinor)}. Your daily average is ${formatMoney(_round(sum.dailyAverage(now)))}.'));
    }
    out.sort((a, b) => b.tone.index.compareTo(a.tone.index));
    return out;
  }

  /// Rounds estimates to whole rupees.
  static int _round(int minor) => (minor / 100).round() * 100;

  /// Flags a recent expense far above what is normal for its category, using the
  /// median and median absolute deviation so one past splurge does not hide the next.
  Future<List<Insight>> _unusual(DateTime now, String Function(int?) name) async {
    final rows = await _db.read.query(
      "SELECT id, category_id, base_minor, at, description FROM transactions WHERE type = 'expense' "
      'AND recurring_id IS NULL AND at >= ?',
      [toDay(addDays(now, -120))],
    );
    final groups = <int?, List<DbRow>>{};
    for (final r in rows) {
      groups.putIfAbsent(r['category_id'] as int?, () => []).add(r);
    }
    final since = toDay(addDays(now, -14));
    final out = <Insight>[];
    groups.forEach((cat, list) {
      if (list.length < 6) return;
      final values = list.map((r) => r['base_minor'] as int).toList()..sort();
      final med = _median(values);
      final mad = _median(values.map((v) => (v - med).abs()).toList()..sort());
      final limit = med + 5 * math.max(mad * 1.4826, med * 0.25);
      for (final r in list) {
        final v = r['base_minor'] as int;
        if ((r['at'] as String).compareTo(since) < 0 || v <= limit || v < 100000) continue;
        final d = (r['description'] as String).trim();
        out.add(Insight('unusual-${r['id']}', InsightTone.warning, 'alert', 'Unusually large ${name(cat)} expense',
            '${formatMoney(v)}${d.isEmpty ? '' : ' for "$d"'} is about ${(v / med).toStringAsFixed(1)} times your typical '
            '${formatMoney(_round(med.round()))}.',
            txIds: [r['id'] as int]));
      }
    });
    return out.take(3).toList();
  }

  static double _median(List<num> sorted) {
    final n = sorted.length;
    return n.isOdd ? sorted[n ~/ 2].toDouble() : (sorted[n ~/ 2 - 1] + sorted[n ~/ 2]) / 2;
  }

  Future<List<Insight>> _duplicates(DateTime now, String Function(int?) name) async {
    final rows = await _db.read.query(
      "SELECT category_id, amount_minor, substr(at, 1, 10) AS d, GROUP_CONCAT(id) AS ids, COUNT(*) AS n "
      "FROM transactions WHERE type = 'expense' AND recurring_id IS NULL AND at >= ? "
      'GROUP BY category_id, amount_minor, account_id, d, LOWER(description) HAVING n > 1 ORDER BY d DESC LIMIT 3',
      [toDay(addDays(now, -30))],
    );
    return [
      for (final r in rows)
        Insight('dup-${r['ids']}', InsightTone.warning, 'duplicate', 'Possible duplicate',
            '${formatMoney(r['amount_minor'] as int)} in ${name(r['category_id'] as int?)} was recorded ${r['n']} times on '
            '${friendlyDay(DateTime.parse(r['d'] as String), now)}. Check that both are real.',
            txIds: (r['ids'] as String).split(',').map(int.parse).toList()),
    ];
  }

  Future<List<Insight>> _weekdayPattern(DateTime now) async {
    // Rent and other scheduled payments would drown out everyday habits.
    final rows = await _db.read.query(
      "SELECT substr(at, 1, 10) AS d, SUM(base_minor) AS v FROM transactions WHERE type = 'expense' "
      'AND recurring_id IS NULL AND at >= ? AND at < ? GROUP BY d',
      [toDay(addDays(now, -56)), toDay(now)],
    );
    if (rows.length < 20) return const [];
    final total = List.filled(7, 0);
    for (final r in rows) {
      total[DateTime.parse(r['d'] as String).weekday - 1] += (r['v'] as num).toInt();
    }
    final sum = total.reduce((a, b) => a + b);
    final top = total.indexOf(total.reduce(math.max));
    final share = total[top] / sum * 100;
    if (share < 22) return const [];
    const names = ['Mondays', 'Tuesdays', 'Wednesdays', 'Thursdays', 'Fridays', 'Saturdays', 'Sundays'];
    return [
      Insight('weekday', InsightTone.info, 'calendar', 'You spend most on ${names[top]}',
          'Over the last 8 weeks, ${formatPercent(share)} of your everyday spending fell on that day.'),
    ];
  }
}
