import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/dates.dart';
import '../core/money.dart';
import '../domain/models.dart';
import '../platform/platform_services.dart';
import '../services/backup_service.dart';
import '../services/budget_service.dart';
import '../services/recurring_service.dart';
import 'providers.dart';

/// Background housekeeping: posts due payments, raises budget alerts, keeps
/// scheduled notifications current and makes automatic backups.
class Coordinator {
  Coordinator(this._ref);
  final Ref _ref;
  Timer? _debounce;
  bool _running = false;
  final _alerts = StreamController<BudgetAlert>.broadcast();

  /// Budget alerts for an in-app message, whether or not notifications are on.
  Stream<BudgetAlert> get alerts => _alerts.stream;

  void start() {
    final sub = _ref.read(servicesProvider).db.changes.listen((_) => _schedule());
    _ref.onDispose(() {
      sub.cancel();
      _debounce?.cancel();
      _alerts.close();
    });
    // After the first frame: providers must not change while widgets are being built.
    Timer.run(() => unawaited(_chores()));
  }

  /// Whenever the app comes back to the foreground: the date may have moved on.
  Future<void> resumed() async {
    _ref.read(revisionProvider.notifier).bump();
    await _chores();
  }

  Future<void> _chores() async {
    await _guard('recurring', () => _ref.read(servicesProvider).recurring.postDue(_now));
    await _guard('backup', _autoBackup);
    await _guard('receipts', () async =>
        _ref.read(platformProvider).receipts.sweep(await _ref.read(servicesProvider).transactions.receiptNames()));
    _schedule();
  }

  DateTime get _now => _ref.read(clockProvider)();

  void _schedule() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), _refresh);
  }

  Future<void> _refresh() async {
    if (_running) return _schedule();
    _running = true;
    await _guard('alerts', _budgetAlerts);
    await _guard('notifications', syncNotifications);
    _running = false;
  }

  /// One failing chore must not stop the others, or the app.
  static Future<void> _guard(String what, Future<Object?> Function() task) async {
    try {
      await task();
    } catch (e, st) {
      debugPrint('Housekeeping "$what" failed: $e\n$st');
    }
  }

  Future<void> _budgetAlerts() async {
    final settings = _ref.read(settingsProvider);
    final found =
        await _ref.read(servicesProvider).budgetStatus.collectAlerts(_now, weekStart: settings.weekStart);
    if (found.isEmpty) return;
    // One message in the app, for the most serious; each still gets a notification.
    _alerts.add(found.reduce((a, b) => b.status.percent > a.status.percent ? b : a));
    for (final a in found) {
      if (!settings.notifyBudgets) continue;
      final b = a.status;
      await _ref.read(platformProvider).notifier.show(
            1000 + b.budget.id,
            a.threshold >= 100 ? '${b.budget.name} budget exceeded' : '${b.budget.name}: ${a.threshold}% used',
            b.remainingMinor >= 0
                ? '${formatMoney(b.remainingMinor)} left for ${b.daysLeft} day${b.daysLeft == 1 ? '' : 's'}.'
                : 'You are ${formatMoney(-b.remainingMinor)} over the limit.',
          );
    }
  }

  String? _scheduled;

  /// Keeps scheduled notifications in line with current data. Phones cap how
  /// many an app may queue (64 on iOS), so only the nearest payments are queued.
  /// Queuing is slow, so it is skipped when nothing about them has changed.
  Future<void> syncNotifications() async {
    final s = _ref.read(servicesProvider);
    final settings = _ref.read(settingsProvider);
    final n = _ref.read(platformProvider).notifier;
    final now = _now;
    final plan = <(int, String, String, DateTime, NoticeRepeat)>[];
    if (settings.dailyReminder) {
      final m = settings.dailyReminderAt;
      plan.add((1, 'Anything to record today?', 'Add today\'s spending while you remember it.',
          DateTime(now.year, now.month, now.day, m ~/ 60, m % 60), NoticeRepeat.daily));
    }
    for (final r in await s.reminders.all()) {
      if (r.enabled) {
        plan.add((10000 + r.id, 'Reminder', r.title, r.at, NoticeRepeat.values.byName(r.repeat)));
      }
    }
    var id = 100000;
    final accounts = {for (final a in await s.accounts.all(includeArchived: true)) a.id: a};
    for (final item in (settings.notifyPayments || settings.notifySubscriptions ? await s.recurring.upcoming(now, addDays(now, 45)) : const <ScheduledItem>[]).take(40)) {
      final r = item.rule;
      if (r.type == TxType.income || !(r.isSubscription ? settings.notifySubscriptions : settings.notifyPayments)) continue;
      final day = addDays(item.date, -r.remindDays);
      final amount = formatMoney(r.amountMinor, currency: accounts[r.accountId]?.currency ?? kDefaultCurrency);
      plan.add((id++, '${r.name} is due ${r.remindDays == 0 ? 'today' : r.remindDays == 1 ? 'tomorrow' : 'in ${r.remindDays} days'}',
          '$amount${r.autoPost ? ' will be recorded automatically.' : '. Mark it as paid in the app.'}',
          DateTime(day.year, day.month, day.day, 9), NoticeRepeat.none));
    }
    if (_scheduled == '$plan') return;
    // Forgotten first: if queuing fails halfway, the next change tries again.
    _scheduled = null;
    await n.cancelScheduled();
    for (final (id, title, body, at, repeat) in plan) {
      await n.schedule(id, title, body, at, repeat: repeat);
    }
    _scheduled = '$plan';
  }

  static const _keepBackups = 5;

  Future<void> _autoBackup() async {
    final settings = _ref.read(settingsProvider);
    final gap = switch (settings.backupEvery) { 'daily' => 1, 'weekly' => 7, 'monthly' => 30, _ => 0 };
    if (gap == 0) return;
    final last = settings.lastBackup;
    if (last != null && daysBetween(fromStamp(last), _now) < gap) return;
    await saveBackup();
  }

  Future<String> saveBackup() async {
    final files = _ref.read(platformProvider).files;
    final name = 'spendwise-backup-${toStamp(_now).replaceAll(RegExp('[T:]'), '-')}.json';
    await files.saveLocal(name, await buildBackup());
    for (final old in (await files.listLocal()).skip(_keepBackups)) {
      await files.deleteLocal(old.name);
    }
    await _ref.read(settingsProvider.notifier).set('last_backup', toStamp(_now));
    return name;
  }

  Future<String> buildBackup() async {
    final s = _ref.read(servicesProvider);
    final store = _ref.read(platformProvider).receipts;
    final photos = <String, String>{};
    for (final name in await s.transactions.receiptNames()) {
      final bytes = await store.read(name);
      if (bytes != null) photos[name] = base64Encode(bytes);
    }
    return BackupService(s.db).export(_now, receiptsBase64: photos);
  }

  Future<void> restoreBackup(String json) async {
    final photos = await BackupService(_ref.read(servicesProvider).db).restore(json);
    final store = _ref.read(platformProvider).receipts;
    for (final e in photos.entries) {
      await store.write(e.key, base64Decode(e.value));
    }
    await _ref.read(settingsProvider.notifier).reload();
    await _ref.read(settingsProvider.notifier).set('onboarded', true);
  }

  Future<void> eraseEverything() async {
    await BackupService(_ref.read(servicesProvider).db).reset();
    await _ref.read(platformProvider).secrets.delete(kApiKeySecret);
    await _ref.read(settingsProvider.notifier).reload();
    _ref.invalidate(apiKeyProvider);
  }
}

final coordinatorProvider = Provider<Coordinator>(Coordinator.new);
