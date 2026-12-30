import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../../services/budget_service.dart';
import '../theme.dart';
import '../widgets/charts.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import 'transactions.dart';

/// Status is always shown as an icon and words too, never by colour alone.
(Color, IconData, String) budgetLook(BuildContext c, BudgetStatus b) => !b.active
    ? (c.colors.muted, Icons.event_busy_rounded, 'Ended')
    : switch (b.level) {
        BudgetLevel.onTrack => (c.colors.income, Icons.check_circle_rounded, 'On track'),
        BudgetLevel.warning => (c.colors.warning, Icons.warning_rounded, 'Nearly used'),
        BudgetLevel.exceeded => (c.colors.expense, Icons.error_rounded, 'Over budget'),
      };

class BudgetForm extends ConsumerStatefulWidget {
  const BudgetForm({super.key, this.existing});
  final Budget? existing;
  @override
  ConsumerState<BudgetForm> createState() => _BudgetFormState();
}

class _BudgetFormState extends ConsumerState<BudgetForm> {
  late final e = widget.existing;
  late final _limit = TextEditingController(text: e == null ? '' : editableAmount(e!.limitMinor));
  late final _name = TextEditingController(text: e?.name);
  late int? _category = e?.categoryId;
  late BudgetPeriod _period = e?.period ?? BudgetPeriod.monthly;
  late DateTime? _start = e?.start, _end = e?.end;
  late final _levels = {...?e?.thresholds, if (e == null) ...[50, 75, 90, 100]};

  @override
  void dispose() {
    _limit.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final auto = _category == null ? 'Overall spending' : ref.read(categoryMapProvider)[_category]?.name ?? 'Budget';
    final ok = await attempt(context, () => ref.read(servicesProvider).budgets.save(Budget(
          id: e?.id ?? 0, name: _name.text.trim().isEmpty ? auto : _name.text.trim(), categoryId: _category, period: _period,
          limitMinor: parseAmount(_limit.text) ?? 0, start: _start, end: _end, thresholds: _levels.toList()..sort())));
    if (ok && mounted) Navigator.pop(context);
  }

  Future<void> _delete() async {
    if (!await confirm(context, 'Delete this budget?', 'Your transactions are not affected.')) return;
    if (!mounted) return;
    if (await attempt(context, () => ref.read(servicesProvider).budgets.delete(e!.id)) && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final cats = ref.watch(categoryMapProvider);
    final options = cats.values.where((c) => c.kind == CategoryKind.expense && !c.archived).toList();
    return FormSheet(
      title: e == null ? 'New budget' : 'Edit budget', onSave: _save, onDelete: e == null ? null : _delete,
      children: [
        AmountField(controller: _limit, label: 'Spending limit', autofocus: e == null),
        PickerField(
          label: 'Covers', value: _category == null ? 'All spending' : cats[_category]?.name,
          onTap: () async {
            final c = await choose<Category?>(context, 'Covers', [const Category(id: -1, name: 'All spending', icon: 'wallet'), ...options],
                label: (c) => c!.parentId == null ? c.name : '${cats[c.parentId]?.name} / ${c.name}', leading: (c) => IconBadge(iconFor(c!.icon), Color(c.color), size: 36));
            if (c != null) setState(() => _category = c.id == -1 ? null : c.id);
          },
        ),
        Wrap(spacing: 8, children: [
          for (final p in BudgetPeriod.values) ChoiceChip(label: Text(p.label), selected: p == _period, onSelected: (_) => setState(() => _period = p)),
        ]),
        if (_period == BudgetPeriod.custom)
          PickerField(
            label: 'Dates', value: _start == null || _end == null ? null : Span(_start!, addDays(_end!, 1)).label,
            onTap: () async {
              final r = await showDateRangePicker(context: context, firstDate: DateTime(2000), lastDate: DateTime(2100), initialDateRange: _start == null || _end == null ? null : DateTimeRange(start: _start!, end: _end!));
              if (r != null) setState(() { _start = r.start; _end = r.end; });
            },
          ),
        TextField(controller: _name, maxLength: 40, decoration: const InputDecoration(labelText: 'Name (optional)', counterText: '')),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Alert me at', style: context.text.bodySmall),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final t in ({50, 75, 80, 90, 100, 110, ..._levels}.toList()..sort()))
              FilterChip(label: Text('$t%'), selected: _levels.contains(t), onSelected: (on) => setState(() => on ? _levels.add(t) : _levels.remove(t))),
          ]),
        ]),
      ],
    );
  }
}

class BudgetsScreen extends ConsumerWidget {
  const BudgetsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(title: const Text('Budgets'), actions: [
        IconButton(tooltip: 'New budget', icon: const Icon(Icons.add_rounded), onPressed: () => showSheet<void>(context, const BudgetForm())),
      ]),
      body: AsyncBuilder(ref.watch(budgetsProvider), loadingHeight: 300, builder: (list) {
        if (list.isEmpty) {
          return EmptyState(icon: Icons.donut_large_rounded, title: 'Set your first budget', body: 'Choose a limit for everything or for one category. You\'ll be told before you reach it, and never blocked from recording.',
              action: 'Create budget', onAction: () => showSheet<void>(context, const BudgetForm()));
        }
        // An overall monthly limit already contains the category limits, so they are not added together.
        final monthly = list.where((b) => b.active && b.budget.period == BudgetPeriod.monthly).toList();
        final overall = monthly.where((b) => b.budget.categoryId == null).toList();
        final counted = overall.isNotEmpty ? [overall.first] : monthly;
        final limit = counted.fold(0, (a, b) => a + b.budget.limitMinor), spent = counted.fold(0, (a, b) => a + b.spentMinor);
        final left = limit - spent, days = counted.firstOrNull?.daysLeft ?? 0;
        final pct = limit == 0 ? 0.0 : spent / limit * 100;
        final color = pct >= 100 ? context.colors.expense : pct >= 75 ? context.colors.warning : context.colors.income;
        return PageBody(bottom: 96, children: [
          if (counted.isNotEmpty)
            AppCard(
              padding: const EdgeInsets.all(18),
              child: Column(children: [
                Row(children: [
                  AnimatedRing(pct / 100, color, size: 104, stroke: 11, child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(formatPercent(pct), style: context.text.titleLarge!.copyWith(fontFeatures: tabular)),
                    Text('used', style: context.text.labelSmall),
                  ])),
                  const SizedBox(width: 20),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(left >= 0 ? 'Left this month' : 'Over this month', style: context.text.bodySmall),
                    AnimatedMoney(left.abs(), style: context.text.headlineSmall!.copyWith(color: left < 0 ? context.colors.expense : null)),
                    const SizedBox(height: 4),
                    Text(left > 0 && days > 0 ? '${formatMoney(left ~/ days ~/ 100 * 100)} a day for $days day${days == 1 ? '' : 's'}' : '$days day${days == 1 ? '' : 's'} to go', style: context.text.bodySmall),
                  ])),
                ]),
                const SizedBox(height: 16),
                const Divider(),
                const SizedBox(height: 14),
                Row(children: [Expanded(child: Stat('Budgeted', formatMoney(limit))), Expanded(child: Stat('Spent', formatMoney(spent)))]),
              ]),
            ),
          const SectionHeader('Your budgets'),
          for (final b in list) Padding(padding: const EdgeInsets.only(bottom: 12), child: BudgetCard(b)),
        ]);
      }),
    );
  }
}

class BudgetCard extends ConsumerWidget {
  const BudgetCard(this.b, {super.key});
  final BudgetStatus b;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cat = ref.watch(categoryMapProvider)[b.budget.categoryId];
    final (color, icon, label) = budgetLook(context, b);
    return AppCard(
      onTap: () => push(context, BudgetDetailScreen(b.budget.id)),
      child: Column(children: [
        Row(children: [
          IconBadge(cat == null ? Icons.account_balance_wallet_rounded : iconFor(cat.icon), Color(cat?.color ?? 0xFF12A588)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(b.budget.name, style: context.text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(b.budget.period == BudgetPeriod.custom ? b.span.label : b.budget.period.label, style: context.text.bodySmall),
          ])),
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 5),
          Text(label, style: context.text.bodySmall!.copyWith(color: color, fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 14),
        AnimatedBar(b.percent / 100, color),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: Text('${formatMoney(b.spentMinor)} of ${formatMoney(b.budget.limitMinor)}', style: context.text.bodySmall!.copyWith(fontFeatures: tabular))),
          const SizedBox(width: 8),
          Text(b.remainingMinor >= 0 ? '${formatMoney(b.remainingMinor)} left' : '${formatMoney(-b.remainingMinor)} over', style: context.text.titleSmall!.copyWith(fontSize: 13, fontFeatures: tabular)),
        ]),
      ]),
    );
  }
}

class BudgetDetailScreen extends ConsumerWidget {
  const BudgetDetailScreen(this.id, {super.key});
  final int id;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = (ref.watch(budgetsProvider).value ?? const []).where((x) => x.budget.id == id).firstOrNull;
    if (b == null) return Scaffold(appBar: AppBar(), body: const EmptyState(icon: Icons.donut_large_rounded, title: 'Budget deleted', body: 'This budget no longer exists.'));
    final (color, icon, label) = budgetLook(context, b);
    final unit = b.budget.period.unit;
    return Scaffold(
      appBar: AppBar(title: Text(b.budget.name), actions: [
        IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_rounded), onPressed: () async {
          final deleted = await showSheet<bool>(context, BudgetForm(existing: b.budget));
          if (deleted == true && context.mounted) Navigator.pop(context);
        }),
      ]),
      body: PageBody(children: [
        AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Icon(icon, size: 18, color: color), const SizedBox(width: 6), Text('$label · ${b.span.label}', style: context.text.bodySmall)]),
          const SizedBox(height: 8),
          AnimatedMoney(b.remainingMinor, style: context.text.headlineMedium),
          Text(b.remainingMinor >= 0 ? 'left to spend' : 'over the limit', style: context.text.bodySmall),
          const SizedBox(height: 14),
          AnimatedBar(b.percent / 100, color, height: 10),
          const SizedBox(height: 16),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Stat('Spent', formatMoney(b.spentMinor), caption: formatPercent(b.percent))),
            Expanded(child: Stat('Limit', formatMoney(b.budget.limitMinor))),
            Expanded(child: Stat('Per day', formatMoney(b.perDayMinor ~/ 100 * 100), caption: '${b.daysLeft} day${b.daysLeft == 1 ? '' : 's'} left')),
          ]),
        ])),
        if (unit != null) ...[
          const SectionHeader('How you\'ve done before'),
          AppCard(child: AsyncBuilder(ref.watch(trendProvider((unit, 6, b.budget.categoryId))), loadingHeight: 230, builder: (points) => TrendChart(
                labels: [for (final p in points) p.label], pointLabel: (i) => points[i].span.label, limit: b.budget.limitMinor, limitLabel: 'Limit ${formatCompact(b.budget.limitMinor)}',
                series: [ChartSeries('Spent, last 6 ${unit.noun}s', context.colors.info, [for (final p in points) p.expenseMinor])],
              ))),
        ],
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: () => push(context, Scaffold(
            appBar: AppBar(title: Text(b.budget.name)),
            body: TxList(
              filter: TxFilter(span: b.span, types: const {TxType.expense, TxType.refund}, categoryIds: {?b.budget.categoryId}),
              empty: const EmptyState(icon: Icons.receipt_long_rounded, title: 'Nothing spent yet', body: 'Spending that counts towards this budget will appear here.'),
            ),
          )),
          icon: const Icon(Icons.receipt_long_rounded, size: 20), label: const Text('See what was spent'),
        ),
      ]),
    );
  }
}
