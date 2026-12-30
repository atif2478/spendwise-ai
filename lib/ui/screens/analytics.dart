import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../../services/analytics_service.dart';
import '../../services/report_service.dart';
import '../theme.dart';
import '../widgets/charts.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import '../widgets/tx_tile.dart';
import 'budgets.dart';
import 'categories.dart';
import 'home.dart';
import 'transactions.dart';

/// Creates the PDF for [span] and opens the share sheet.
Future<void> exportPdf(BuildContext context, WidgetRef ref, Span span, PeriodUnit unit) => attempt(context, () async {
      final s = ref.read(servicesProvider);
      final report = ReportService(
          regular: await rootBundle.load('assets/fonts/Inter-400.ttf'), bold: await rootBundle.load('assets/fonts/Inter-700.ttf'), arabic: await rootBundle.load('assets/fonts/NotoNaskhArabic-400.ttf'));
      final bytes = await report.build(
        summary: await s.analytics.summary(span), spending: await s.analytics.byCategory(span), steps: await s.analytics.breakdown(span, unit),
        transactions: await s.transactions.find(TxFilter(span: span, sort: TxSort.oldest), limit: 5000),
        categories: ref.read(categoryMapProvider), accounts: ref.read(accountMapProvider), now: ref.read(clockProvider)(),
      );
      await ref.read(platformProvider).files.share('spendwise-report-${toDay(span.start)}.pdf', bytes, 'application/pdf');
    });

class AnalyticsScreen extends ConsumerStatefulWidget {
  const AnalyticsScreen({super.key});
  @override
  ConsumerState<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends ConsumerState<AnalyticsScreen> {
  PeriodUnit _unit = PeriodUnit.month;
  int _offset = 0;
  bool _lines = false;

  /// Null compares with the period just before.
  int? _against;

  @override
  Widget build(BuildContext context) {
    final now = ref.watch(clockProvider)();
    final week = ref.watch(settingsProvider).weekStart;
    final colors = context.colors;
    final cats = ref.watch(categoryMapProvider);
    final span = periodSpan(_unit, now, offset: _offset, weekStart: week);
    final other = periodSpan(_unit, now, offset: _against ?? _offset - 1, weekStart: week);
    final a = ref.watch(summaryProvider(span)).value, b = ref.watch(summaryProvider(other)).value;
    final history = _unit == PeriodUnit.year ? 5 : _unit == PeriodUnit.quarter ? 8 : 12;
    final trend = trendProvider((_unit, history, null));
    final spending = ref.watch(byCategoryProvider((span, CategoryKind.expense)));
    final frequent = [...?spending.value]..sort((x, y) => y.count.compareTo(x.count));
    void shift(int n) => setState(() { _offset += n; _against = null; });

    return Scaffold(
      appBar: AppBar(title: const Text('Analytics'), actions: [
        PopupMenuButton<String>(
          tooltip: 'Export', icon: const Icon(Icons.ios_share_rounded),
          onSelected: (v) => v == 'pdf' ? exportPdf(context, ref, span, _unit) : exportCsv(context, ref, TxFilter(span: span)),
          itemBuilder: (_) => const [PopupMenuItem(value: 'pdf', child: Text('PDF report')), PopupMenuItem(value: 'csv', child: Text('CSV of transactions'))],
        ),
      ]),
      body: PageBody(bottom: 104, children: [
        SegmentedButton<PeriodUnit>(
          showSelectedIcon: false, selected: {_unit}, onSelectionChanged: (s) => setState(() { _unit = s.first; _offset = 0; _against = null; }),
          segments: [for (final u in PeriodUnit.values) ButtonSegment(value: u, label: FittedBox(child: Text('${u.noun[0].toUpperCase()}${u.noun.substring(1)}')))],
        ),
        const SizedBox(height: 6),
        Row(children: [
          IconButton(tooltip: 'Previous ${_unit.noun}', onPressed: () => shift(-1), icon: const Icon(Icons.chevron_left_rounded)),
          Expanded(child: TextButton(
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: span.start.isAfter(now) ? now : span.start, firstDate: DateTime(2000), lastDate: now);
              if (d == null) return;
              var o = 0;
              while (o > -1500 && d.isBefore(periodSpan(_unit, now, offset: o, weekStart: week).start)) {
                o--;
              }
              setState(() { _offset = o; _against = null; });
            },
            child: Text(span.label, style: context.text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
          )),
          IconButton(tooltip: 'Next ${_unit.noun}', onPressed: _offset >= 0 ? null : () => shift(1), icon: const Icon(Icons.chevron_right_rounded)),
        ]),
        const SizedBox(height: 6),
        AppCard(child: Column(children: [
          Row(children: [
            Expanded(child: Stat('Income', formatMoney(a?.incomeMinor ?? 0), dot: colors.income)),
            Expanded(child: Stat('Expenses', formatMoney(a?.expenseMinor ?? 0), dot: colors.expense)),
          ]),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: Stat('Net savings', formatMoney(a?.netMinor ?? 0))),
            Expanded(child: Stat('Savings rate', formatPercent(a?.savingsRate, digits: 1))),
          ]),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: Stat('Daily average', formatMoney((a?.dailyAverage(now) ?? 0) ~/ 100 * 100))),
            Expanded(child: Stat('Income to expenses', a?.incomeToExpense == null ? '—' : '${a!.incomeToExpense!.toStringAsFixed(2)} to 1')),
          ]),
        ])),
        const SectionHeader('Compare'),
        _Comparison(a, b, span, other, now, onPick: () async {
          final i = await choose<int>(context, 'Compare ${span.label} with', [for (var k = 1; k <= 24; k++) _offset - k], label: (o) => periodSpan(_unit, now, offset: o, weekStart: week).label, selected: _against ?? _offset - 1);
          if (i != null) setState(() => _against = i);
        }),
        Row(children: [
          const Expanded(child: SectionHeader('Income and expenses over time')),
          Padding(padding: const EdgeInsets.only(top: 16), child: IconButton(tooltip: _lines ? 'Show bars' : 'Show lines', onPressed: () => setState(() => _lines = !_lines), icon: Icon(_lines ? Icons.bar_chart_rounded : Icons.show_chart_rounded, color: colors.muted))),
        ]),
        AppCard(child: Live(trend, loadingHeight: 250, builder: (p) => TrendChart(
              height: 200, style: _lines ? ChartStyle.line : ChartStyle.bars, labels: [for (final x in p) x.label], pointLabel: (i) => p[i].span.label,
              series: [ChartSeries('Income', colors.income, [for (final x in p) x.incomeMinor]), ChartSeries('Expenses', colors.expense, [for (final x in p) x.expenseMinor])],
            ))),
        const SectionHeader('Savings history'),
        AppCard(child: Live(trend, loadingHeight: 200, builder: (p) => TrendChart(
              height: 150, labels: [for (final x in p) x.label], pointLabel: (i) => p[i].span.label, series: [ChartSeries('Saved', colors.info, [for (final x in p) x.netMinor])]))),
        const SectionHeader('Spending by category'),
        AppCard(child: AsyncBuilder(spending, loadingHeight: 170, builder: (l) => Column(children: [
              DonutChart(slices: categorySlices(l, cats, colors.muted), caption: 'Spent', onOpen: (s) => s.id == null ? null : push(context, CategoryDetailScreen(s.id!))),
              if (l.isNotEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Divider()),
              for (final c in l.take(8))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(children: [
                    Icon(iconFor(cats[c.categoryId]?.icon), size: 18, color: Color(cats[c.categoryId]?.color ?? 0xFF8B98B0)),
                    const SizedBox(width: 10),
                    Expanded(child: Text(cats[c.categoryId]?.name ?? 'Uncategorised', style: context.text.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
                    Text(formatMoney(c.totalMinor), style: context.text.titleSmall!.copyWith(fontFeatures: tabular)),
                  ]),
                ),
            ]))),
        const SectionHeader('Most frequent'),
        AppCard(child: frequent.isEmpty
            ? Text('Nothing recorded for this period', style: context.text.bodySmall)
            : Column(children: [
                for (final (i, c) in frequent.take(4).indexed) ...[
                  if (i > 0) const SizedBox(height: 12),
                  Row(children: [Expanded(child: Text(cats[c.categoryId]?.name ?? 'Uncategorised', style: context.text.bodyMedium)), Text('${c.count} time${c.count == 1 ? '' : 's'}', style: context.text.bodySmall)]),
                  const SizedBox(height: 6),
                  AnimatedBar(c.count / frequent.first.count, colors.info, height: 6),
                ],
              ])),
        const SectionHeader('Largest expenses'),
        Live(largestProvider(span), builder: (l) => l.isEmpty
            ? AppCard(child: Text('Nothing recorded for this period', style: context.text.bodySmall))
            : AppCard(padding: EdgeInsets.zero, child: Column(children: [for (final t in l) TxTile(t, key: ValueKey(t.id), showDate: true, swipe: false)]))),
        if ((ref.watch(budgetsProvider).value ?? const []).isNotEmpty) ...[
          SectionHeader('Budget performance', action: 'Budgets', onAction: () => ref.read(tabProvider.notifier).go(2)),
          AppCard(child: Column(children: [
            for (final (i, x) in ref.watch(budgetsProvider).value!.indexed) ...[
              if (i > 0) const SizedBox(height: 14),
              Row(children: [
                Icon(budgetLook(context, x).$2, size: 15, color: budgetLook(context, x).$1), const SizedBox(width: 8),
                Expanded(child: Text(x.budget.name, style: context.text.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
                Text('${formatPercent(x.percent)} used', style: context.text.bodySmall),
              ]),
              const SizedBox(height: 6),
              AnimatedBar(x.percent / 100, budgetLook(context, x).$1, height: 6),
            ],
          ])),
        ],
      ]),
    );
  }
}

class _Comparison extends StatelessWidget {
  const _Comparison(this.a, this.b, this.span, this.other, this.now, {required this.onPick});
  final PeriodSummary? a, b;
  final Span span, other;
  final DateTime now;
  final VoidCallback onPick;
  @override
  Widget build(BuildContext context) {
    final small = context.text.bodySmall!;
    Widget row(String name, int x, int y, {required bool moreIsGood}) {
      final d = x - y;
      final pct = changePercent(x, y);
      final color = d == 0 ? context.colors.muted : (d > 0) == moreIsGood ? context.colors.income : context.colors.expense;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(children: [
          Expanded(flex: 4, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, style: context.text.bodyMedium),
            Row(children: [
              if (d != 0) Icon(d > 0 ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 12, color: color),
              Flexible(child: Text(d == 0 ? 'No change' : pct == null ? formatMoney(d.abs()) : formatPercent(pct.abs()), style: small.copyWith(color: color, fontWeight: FontWeight.w600), maxLines: 1)),
            ]),
          ])),
          for (final (v, strong) in [(x, true), (y, false)]) ...[
            if (!strong) const SizedBox(width: 10),
            Expanded(flex: 4, child: FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerEnd, child: Text(formatMoney(v), style: strong ? context.text.titleSmall!.copyWith(fontFeatures: tabular) : small.copyWith(fontFeatures: tabular)))),
          ],
        ]),
      );
    }

    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: Column(children: [
        Row(children: [
          const Expanded(flex: 4, child: SizedBox()),
          Expanded(flex: 4, child: Text(span.label, style: small, textAlign: TextAlign.end, maxLines: 2)),
          const SizedBox(width: 10),
          Expanded(flex: 4, child: Align(alignment: AlignmentDirectional.centerEnd, child: InkWell(
            onTap: onPick, borderRadius: BorderRadius.circular(8),
            child: Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text(other.label, style: small.copyWith(color: context.scheme.primary, fontWeight: FontWeight.w600), textAlign: TextAlign.end, maxLines: 2)),
              Icon(Icons.arrow_drop_down_rounded, size: 18, color: context.scheme.primary),
            ])),
          ))),
        ]),
        row('Income', a?.incomeMinor ?? 0, b?.incomeMinor ?? 0, moreIsGood: true),
        row('Expenses', a?.expenseMinor ?? 0, b?.expenseMinor ?? 0, moreIsGood: false),
        row('Savings', a?.netMinor ?? 0, b?.netMinor ?? 0, moreIsGood: true),
        if (span.contains(now) && span.elapsedDays(now) < span.days)
          Padding(padding: const EdgeInsets.only(top: 6), child: Text('${span.label} isn\'t over: this is day ${span.elapsedDays(now)} of ${span.days}.', style: small)),
      ]),
    );
  }
}
