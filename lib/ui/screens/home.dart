import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../../services/analytics_service.dart';
import '../../services/insight_service.dart';
import '../theme.dart';
import '../widgets/charts.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import '../widgets/tx_tile.dart';
import 'accounts.dart';
import 'budgets.dart';
import 'calendar.dart';
import 'categories.dart';
import 'goals.dart';
import 'insights.dart';
import 'recurring.dart';
import 'settings_screen.dart';

List<DonutSlice> categorySlices(List<CategoryTotal> list, Map<int, Category> cats, Color rest) => foldSlices(
    [for (final c in list) DonutSlice(c.categoryId, cats[c.categoryId]?.name ?? 'Uncategorised', Color(cats[c.categoryId]?.color ?? 0xFF8B98B0), c.totalMinor)], rest);

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  PeriodUnit _unit = PeriodUnit.month;
  bool _hidden = false;

  @override
  Widget build(BuildContext context) {
    final now = ref.watch(clockProvider)();
    final settings = ref.watch(settingsProvider);
    final month = periodSpan(PeriodUnit.month, now);
    final prev = periodSpan(PeriodUnit.month, now, offset: -1);
    final span = periodSpan(_unit, now, weekStart: settings.weekStart);
    final sum = ref.watch(summaryProvider(month)).value;
    // Same number of days last month, so the comparison is fair mid-month.
    final before = ref.watch(summaryProvider(Span(prev.start, addDays(prev.start, month.elapsedDays(now).clamp(1, prev.days))))).value;
    final cats = ref.watch(categoryMapProvider);
    final colors = context.colors;
    final hour = now.hour;
    final hello = hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening';
    final change = sum == null || before == null ? null : changePercent(sum.expenseMinor, before.expenseMinor);
    final upcoming = (ref.watch(upcomingProvider).value ?? const []);

    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(settings.name.isEmpty ? hello : '$hello, ${settings.name}', style: context.text.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(DateFormat('EEEE, d MMMM').format(now), style: context.text.bodySmall),
        ]),
        toolbarHeight: 66,
        actions: [
          IconButton(tooltip: 'Profile and settings', icon: const Icon(Icons.account_circle_outlined, size: 28), onPressed: () => push(context, const SettingsScreen())),
          const SizedBox(width: 6),
        ],
      ),
      body: PageBody(bottom: 104, children: [
        _BalanceCard(sum, hidden: _hidden, onToggle: () => setState(() => _hidden = !_hidden)),
        const SizedBox(height: 14),
        const _Shortcuts(),
        const SizedBox(height: 14),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: AppCard(padding: const EdgeInsets.all(14), child: Stat('Daily average', formatMoney((sum?.dailyAverage(now) ?? 0) ~/ 100 * 100), caption: 'this month'))),
          const SizedBox(width: 12),
          Expanded(child: AppCard(padding: const EdgeInsets.all(14), child: Stat(
                'Against last month', change == null ? '—' : '${change > 0 ? '+' : ''}${formatPercent(change)}',
                color: change == null ? null : change > 0 ? colors.expense : colors.income, caption: change == null ? 'nothing to compare' : 'spending, same days'))),
        ]),
        const _BudgetStrip(),
        for (final i in (ref.watch(insightsProvider).value ?? const []).where((i) => i.tone.index >= InsightTone.warning.index).take(2))
          Padding(padding: const EdgeInsets.only(top: 12), child: InsightTile(i)),
        const SizedBox(height: 22),
        SegmentedButton<PeriodUnit>(
          showSelectedIcon: false, selected: {_unit}, onSelectionChanged: (s) => setState(() => _unit = s.first),
          segments: [for (final u in PeriodUnit.values) ButtonSegment(value: u, label: FittedBox(child: Text('${u.noun[0].toUpperCase()}${u.noun.substring(1)}')))],
        ),
        SectionHeader('Income and expenses'),
        AppCard(child: Live(trendProvider((_unit, _unit == PeriodUnit.year ? 4 : 6, null)), loadingHeight: 230, builder: (p) => TrendChart(
              labels: [for (final x in p) x.label], pointLabel: (i) => p[i].span.label,
              series: [ChartSeries('Income', colors.income, [for (final x in p) x.incomeMinor]), ChartSeries('Expenses', colors.expense, [for (final x in p) x.expenseMinor])],
            ))),
        SectionHeader('Where it went', action: 'Categories', onAction: () => push(context, const CategoriesScreen())),
        AppCard(child: Live(byCategoryProvider((span, CategoryKind.expense)), loadingHeight: 170, builder: (l) => DonutChart(
              slices: categorySlices(l, cats, colors.muted), caption: 'Spent', onOpen: (s) => s.id == null ? null : push(context, CategoryDetailScreen(s.id!))))),
        SectionHeader(_unit == PeriodUnit.week || _unit == PeriodUnit.month ? 'Day by day' : 'Month by month', action: 'Calendar', onAction: () => push(context, const CalendarScreen())),
        AppCard(child: Live(breakdownProvider((span, _unit)), loadingHeight: 200, builder: (p) => TrendChart(
              height: 140, labels: [for (final x in p) x.label], pointLabel: (i) => x(p[i]),
              series: [ChartSeries('Spent in ${span.label}', colors.expense, [for (final x in p) x.expenseMinor])],
            ))),
        const SectionHeader('Savings'),
        AppCard(child: Live(trendProvider((_unit, _unit == PeriodUnit.year ? 4 : 6, null)), loadingHeight: 200, builder: (p) => TrendChart(
              height: 140, style: ChartStyle.line, labels: [for (final x in p) x.label], pointLabel: (i) => p[i].span.label,
              series: [ChartSeries('Saved', colors.info, [for (final x in p) x.netMinor])],
            ))),
        if (upcoming.isNotEmpty) ...[
          SectionHeader('Coming up', action: 'See all', onAction: () => push(context, const RecurringScreen())),
          AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [
            for (final i in upcoming.take(4))
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 9, 12, 9),
                child: Row(children: [
                  IconBadge(i.rule.type == TxType.transfer ? Icons.swap_horiz_rounded : iconFor(cats[i.rule.categoryId]?.icon), Color(cats[i.rule.categoryId]?.color ?? 0xFF5B9BF0), size: 38),
                  const SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(i.rule.name, style: context.text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text('${i.date.isAfter(now) ? 'Scheduled' : 'Due'} ${friendlyDay(i.date, now)}', style: context.text.bodySmall),
                  ])),
                  if (i.date.isAfter(now))
                    Text(formatMoney(i.rule.amountMinor, currency: ref.watch(accountMapProvider)[i.rule.accountId]?.currency ?? kDefaultCurrency), style: context.text.titleSmall!.copyWith(color: colors.muted, fontFeatures: tabular))
                  else
                    DueActions(i),
                ]),
              ),
          ])),
        ],
        SectionHeader('Recent transactions', action: 'See all', onAction: () => ref.read(tabProvider.notifier).go(1)),
        Live(recentProvider, builder: (l) => l.isEmpty
            ? AppCard(child: Text('Tap + to add your first transaction. Your charts will build themselves from there.', style: context.text.bodyMedium!.copyWith(color: colors.muted)))
            : AppCard(padding: EdgeInsets.zero, child: Column(children: [for (final t in l) TxTile(t, key: ValueKey(t.id), showDate: true)]))),
      ]),
    );
  }

  static String x(SeriesPoint p) => p.span.days == 1 ? DateFormat('d MMM').format(p.span.start) : p.span.label;
}

class _BalanceCard extends ConsumerWidget {
  const _BalanceCard(this.sum, {required this.hidden, required this.onToggle});
  final PeriodSummary? sum;
  final bool hidden;
  final VoidCallback onToggle;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const soft = Color(0xBFFFFFFF);
    final rate = sum?.savingsRate;
    Widget part(IconData icon, String label, int v) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [Icon(icon, size: 15, color: soft), const SizedBox(width: 4), Flexible(child: Text(label, style: const TextStyle(color: soft, fontSize: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis))]),
            const SizedBox(height: 4),
            if (hidden) const Text('••••', style: TextStyle(color: Colors.white)) else AnimatedMoney(v, style: context.text.titleSmall!.copyWith(color: Colors.white, fontSize: 14.5)),
          ]),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 12, 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24), border: Border.all(color: Colors.white.withValues(alpha: context.isDark ? 0.07 : 0)),
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [context.colors.heroStart, context.colors.heroEnd]),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(child: Text('Available balance', style: TextStyle(color: soft, fontSize: 13.5, fontWeight: FontWeight.w500))),
          IconButton(tooltip: hidden ? 'Show amounts' : 'Hide amounts', onPressed: onToggle, icon: Icon(hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded, color: soft, size: 20)),
        ]),
        if (hidden) Text('PKR ••••••', style: context.text.headlineMedium!.copyWith(color: Colors.white, fontSize: 32)) else AnimatedMoney(ref.watch(balanceProvider), style: context.text.headlineMedium!.copyWith(color: Colors.white, fontSize: 34)),
        const SizedBox(height: 20),
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            part(Icons.south_west_rounded, 'Income', sum?.incomeMinor ?? 0),
            const SizedBox(width: 10),
            part(Icons.north_east_rounded, 'Expenses', sum?.expenseMinor ?? 0),
            const SizedBox(width: 10),
            part(Icons.savings_outlined, rate == null ? 'Saved' : 'Saved, ${formatPercent(rate)}', sum?.netMinor ?? 0),
          ]),
        ),
      ]),
    );
  }
}

class _Shortcuts extends StatelessWidget {
  const _Shortcuts();
  @override
  Widget build(BuildContext context) => Row(children: [
        for (final (label, icon, page) in <(String, IconData, Widget)>[
          ('Accounts', Icons.account_balance_wallet_rounded, const AccountsScreen()),
          ('Goals', Icons.flag_rounded, const GoalsScreen()),
          ('Recurring', Icons.autorenew_rounded, const RecurringScreen()),
          ('Insights', Icons.lightbulb_rounded, const InsightsScreen()),
        ])
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(16), onTap: () => push(context, page),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(children: [
                  IconBadge(icon, context.scheme.primary, size: 46),
                  const SizedBox(height: 6),
                  Text(label, style: context.text.labelMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                ]),
              ),
            ),
          ),
      ]);
}

class _BudgetStrip extends ConsumerWidget {
  const _BudgetStrip();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = (ref.watch(budgetsProvider).value ?? const []).where((b) => b.active).toList();
    if (list.isEmpty) return const SizedBox();
    list.sort((a, b) => a.budget.categoryId == null ? -1 : b.budget.categoryId == null ? 1 : b.percent.compareTo(a.percent));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionHeader('Budgets', action: 'See all', onAction: () => ref.read(tabProvider.notifier).go(2)),
      AppCard(child: Column(children: [
        for (final (n, b) in list.take(3).indexed) ...[
          if (n > 0) const SizedBox(height: 16),
          Row(children: [
            Expanded(child: Text(b.budget.name, style: context.text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis)),
            Icon(budgetLook(context, b).$2, size: 14, color: budgetLook(context, b).$1),
            const SizedBox(width: 5),
            Text(b.remainingMinor >= 0 ? '${formatMoney(b.remainingMinor)} left' : '${formatMoney(-b.remainingMinor)} over', style: context.text.bodySmall!.copyWith(fontFeatures: tabular)),
          ]),
          const SizedBox(height: 8),
          AnimatedBar(b.percent / 100, budgetLook(context, b).$1),
        ],
      ])),
    ]);
  }
}
