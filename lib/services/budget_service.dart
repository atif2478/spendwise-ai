import '../core/dates.dart';
import '../data/database.dart';
import '../data/repositories.dart';
import '../domain/models.dart';
import 'analytics_service.dart';

enum BudgetLevel { onTrack, warning, exceeded }

class BudgetStatus {
  const BudgetStatus(this.budget, this.span, this.spentMinor, this.daysLeft, {this.active = true});
  final Budget budget;
  final Span span;
  final int spentMinor;

  /// Counts today; 0 once a custom budget has ended.
  final int daysLeft;
  final bool active;

  int get remainingMinor => budget.limitMinor - spentMinor;
  double get percent => spentMinor / budget.limitMinor * 100;
  int get perDayMinor => daysLeft <= 0 || remainingMinor <= 0 ? 0 : remainingMinor ~/ daysLeft;
  BudgetLevel get level => percent >= 100
      ? BudgetLevel.exceeded
      : percent >= 75
          ? BudgetLevel.warning
          : BudgetLevel.onTrack;
}

class BudgetAlert {
  const BudgetAlert(this.status, this.threshold);
  final BudgetStatus status;
  final int threshold;
}

class BudgetService {
  BudgetService(this._db, this._budgets, this._analytics);
  final AppDatabase _db;
  final BudgetRepository _budgets;
  final AnalyticsService _analytics;

  Future<List<BudgetStatus>> statuses(DateTime now, {int weekStart = DateTime.monday}) async {
    final out = <BudgetStatus>[];
    for (final b in await _budgets.all()) {
      final span = b.spanAt(now, weekStart: weekStart);
      final spent = await _analytics.spent(span, categoryId: b.categoryId);
      final active = span.contains(now);
      out.add(BudgetStatus(b, span, spent, active ? daysBetween(now, span.end) : 0, active: active));
    }
    return out;
  }

  /// Alert levels newly crossed. Each fires once per period; if spending later
  /// falls back under a level (a refund, a deletion), that level is re-armed.
  Future<List<BudgetAlert>> collectAlerts(DateTime now, {int weekStart = DateTime.monday}) async {
    final alerts = <BudgetAlert>[];
    for (final s in await statuses(now, weekStart: weekStart)) {
      if (!s.active) continue;
      final key = toDay(s.span.start);
      final sent = (await _db.read.query(
              'SELECT threshold FROM budget_alerts WHERE budget_id = ? AND period_start = ?', [s.budget.id, key]))
          .map((r) => r['threshold'] as int)
          .toSet();
      final crossed = s.budget.thresholds.where((t) => s.percent >= t).toSet();
      final fresh = crossed.difference(sent);
      final stale = sent.difference(crossed);
      if (fresh.isEmpty && stale.isEmpty) continue;
      await _db.write((tx) async {
        for (final t in fresh) {
          await tx.insertRow(
              'budget_alerts', {'budget_id': s.budget.id, 'period_start': key, 'threshold': t},
              ignoreConflict: true);
        }
        for (final t in stale) {
          await tx.update('DELETE FROM budget_alerts WHERE budget_id = ? AND period_start = ? AND threshold = ?',
              [s.budget.id, key, t]);
        }
      });
      // Jumping from 40% to 95% is one event, so announce only the highest level.
      if (fresh.isNotEmpty) alerts.add(BudgetAlert(s, fresh.reduce((a, b) => a > b ? a : b)));
    }
    return alerts;
  }
}
