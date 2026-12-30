import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ai/agent.dart';
import '../ai/ai_config.dart';
import '../ai/ai_provider.dart';
import '../ai/gemini_provider.dart';
import '../ai/local_assistant.dart';
import '../ai/tools.dart';
import '../core/dates.dart';
import '../domain/models.dart';
import '../platform/platform_services.dart';
import '../services/analytics_service.dart';
import '../services/budget_service.dart';
import '../services/insight_service.dart';
import '../services/recurring_service.dart';
import 'settings.dart';

final servicesProvider = Provider<FinanceServices>((ref) => throw UnimplementedError('Set in main()'));
final platformProvider = Provider<PlatformServices>((ref) => throw UnimplementedError('Set in main()'));
final initialSettingsProvider = Provider<AppSettings>((ref) => const AppSettings({}));
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Goes up after every saved change. Everything that reads data watches it, so
/// one new transaction refreshes the dashboard, budgets and charts together.
class Revision extends Notifier<int> {
  @override
  int build() {
    final sub = ref.watch(servicesProvider).db.changes.listen((_) => state++);
    ref.onDispose(sub.cancel);
    return 0;
  }

  /// Also called when the app returns to the foreground: the date may have moved on.
  void bump() => state++;
}

final revisionProvider = NotifierProvider<Revision, int>(Revision.new);

class SettingsNotifier extends Notifier<AppSettings> {
  Map<String, String> _values = {};
  @override
  AppSettings build() => ref.watch(initialSettingsProvider);

  Future<void> set(String key, Object value) async {
    final text = switch (value) { true => '1', false => '0', _ => '$value' };
    final s = ref.read(servicesProvider).settings;
    await s.set(key, text);
    await reload();
  }

  Future<void> reload() async {
    _values = await ref.read(servicesProvider).settings.all();
    state = AppSettings(_values);
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

/// The selected tab, so any screen can send the user to another one.
class TabIndex extends Notifier<int> {
  @override
  int build() => 0;
  void go(int i) => state = i;
}

final tabProvider = NotifierProvider<TabIndex, int>(TabIndex.new);

class TxFilterNotifier extends Notifier<TxFilter> {
  @override
  TxFilter build() => TxFilter();
  void set(TxFilter f) => state = f;
}

final txFilterProvider = NotifierProvider<TxFilterNotifier, TxFilter>(TxFilterNotifier.new);

// ---- data

final accountsProvider = FutureProvider<List<Account>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).accounts.all(includeArchived: true);
});
final categoriesProvider = FutureProvider<List<Category>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).categories.all(includeArchived: true);
});
final accountMapProvider =
    Provider<Map<int, Account>>((ref) => {for (final a in ref.watch(accountsProvider).value ?? const <Account>[]) a.id: a});
final categoryMapProvider =
    Provider<Map<int, Category>>((ref) => {for (final c in ref.watch(categoriesProvider).value ?? const <Category>[]) c.id: c});
final activeAccountsProvider = Provider<List<Account>>(
    (ref) => (ref.watch(accountsProvider).value ?? const []).where((a) => !a.archived).toList());
final balanceProvider =
    Provider<int>((ref) => ref.watch(activeAccountsProvider).fold(0, (sum, a) => sum + a.baseBalanceMinor));

final summaryProvider = FutureProvider.family<PeriodSummary, Span>((ref, span) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).analytics.summary(span);
});
final byCategoryProvider = FutureProvider.family<List<CategoryTotal>, (Span, CategoryKind)>((ref, a) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).analytics.byCategory(a.$1, kind: a.$2);
});
final breakdownProvider = FutureProvider.family<List<SeriesPoint>, (Span, PeriodUnit)>((ref, a) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).analytics.breakdown(a.$1, a.$2);
});

/// (unit, how many periods, optional category)
final trendProvider = FutureProvider.family<List<SeriesPoint>, (PeriodUnit, int, int?)>((ref, a) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).analytics.trend(a.$1, a.$2, ref.watch(clockProvider)(),
      weekStart: ref.watch(settingsProvider.select((s) => s.weekStart)), categoryId: a.$3);
});
final largestProvider = FutureProvider.family<List<Tx>, Span>((ref, span) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).analytics.largest(span);
});
final dayTotalsProvider = FutureProvider.family<Map<String, DayTotal>, Span>((ref, span) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).analytics.byDay(span);
});
final recentProvider = FutureProvider<List<Tx>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).transactions.find(TxFilter(), limit: 6);
});
final budgetsProvider = FutureProvider<List<BudgetStatus>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).budgetStatus.statuses(ref.watch(clockProvider)(),
      weekStart: ref.watch(settingsProvider.select((s) => s.weekStart)));
});
final goalsProvider = FutureProvider<List<Goal>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).goals.all();
});
final rulesProvider = FutureProvider<List<RecurringRule>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).recurringRules.all();
});

/// Scheduled items for the next 30 days, plus anything overdue.
final upcomingProvider = FutureProvider<List<ScheduledItem>>((ref) {
  ref.watch(revisionProvider);
  final now = ref.watch(clockProvider)();
  return ref.watch(servicesProvider).recurring.upcoming(now, addDays(dayOf(now), 31));
});
final remindersProvider = FutureProvider<List<Reminder>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).reminders.all();
});
final forecastProvider = FutureProvider<Forecast>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).insights.forecast(ref.watch(clockProvider)(), ref.watch(balanceProvider));
});
final healthProvider = FutureProvider<HealthReport>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).insights.health(ref.watch(clockProvider)(), ref.watch(balanceProvider),
      weekStart: ref.watch(settingsProvider.select((s) => s.weekStart)));
});
final insightsProvider = FutureProvider<List<Insight>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).insights.insights(
      ref.watch(clockProvider)(), ref.watch(balanceProvider), ref.watch(categoryMapProvider),
      weekStart: ref.watch(settingsProvider.select((s) => s.weekStart)));
});
final receiptProvider =
    FutureProvider.autoDispose.family((ref, String name) => ref.watch(platformProvider).receipts.read(name));

// ---- assistant

const kApiKeySecret = 'gemini_api_key';

/// The key saved on this phone, or an empty string.
final apiKeyProvider = FutureProvider<String>((ref) async => await ref.watch(platformProvider).secrets.read(kApiKeySecret) ?? '');

/// Env values, overridden by the user's own key and model choice.
final aiConfigProvider = Provider<AiConfig>((ref) {
  final saved = ref.watch(apiKeyProvider).value ?? '';
  final model = ref.watch(settingsProvider.select((s) => s.aiModel));
  return AiConfig.environment.copyWith(apiKey: saved.isEmpty ? null : saved, model: model.isEmpty ? null : model);
});

final localAssistantProvider = Provider<LocalAssistant>((ref) {
  final s = ref.watch(servicesProvider);
  return LocalAssistant(() async {
    final cats = await s.categories.all();
    return AssistantVocabulary(
      expenseCategories: [for (final c in cats) if (c.kind == CategoryKind.expense) c.name],
      incomeCategories: [for (final c in cats) if (c.kind == CategoryKind.income) c.name],
      accounts: [for (final a in await s.accounts.all()) a.name],
      goals: [for (final g in await s.goals.all()) g.name],
    );
  }, ref.watch(clockProvider), wordDelay: const Duration(milliseconds: 18));
});

/// To add another AI vendor, implement [AiProvider] and choose it here.
final aiProviderProvider = Provider<AiProvider>((ref) {
  final (mode, consent) = ref.watch(settingsProvider.select((s) => (s.aiMode, s.aiConsent)));
  final config = ref.watch(aiConfigProvider);
  return mode == AiMode.online && consent && config.isReady ? GeminiProvider(config) : ref.watch(localAssistantProvider);
});

final agentProvider = Provider<FinanceAgent>((ref) {
  final s = ref.watch(servicesProvider);
  final settings = ref.watch(settingsProvider);
  final clock = ref.watch(clockProvider);
  return FinanceAgent(
    primary: ref.watch(aiProviderProvider),
    fallback: ref.watch(localAssistantProvider),
    tools: ToolRegistry(s, clock,
        weekStart: settings.weekStart,
        defaultAccountId: settings.defaultAccountId,
        shareDescriptions: settings.shareDescriptions || !ref.watch(aiProviderProvider).isRemote),
    chat: s.chat,
    now: clock,
  );
});

final conversationsProvider = FutureProvider<List<Conversation>>((ref) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).chat.conversations();
});
