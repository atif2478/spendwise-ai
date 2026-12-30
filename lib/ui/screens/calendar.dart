import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'transactions.dart';
import 'tx_editor.dart';

class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key});
  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends ConsumerState<CalendarScreen> {
  late DateTime _month = periodSpan(PeriodUnit.month, ref.read(clockProvider)()).start;
  void _go(int n) => setState(() => _month = DateTime(_month.year, _month.month + n));

  @override
  Widget build(BuildContext context) {
    final span = periodSpan(PeriodUnit.month, _month);
    final now = ref.watch(clockProvider)();
    final weekStart = ref.watch(settingsProvider).weekStart;
    final days = ref.watch(dayTotalsProvider(span)).value ?? const {};
    final sum = ref.watch(summaryProvider(span)).value;
    final most = days.values.fold<int>(1, (a, d) => d.expenseMinor > a ? d.expenseMinor : a);
    final lead = (span.start.weekday - weekStart + 7) % 7;
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

    Widget cell(int day) {
      final date = DateTime(_month.year, _month.month, day);
      final t = days[toDay(date)];
      final today = dayOf(now) == date;
      final heat = t == null || t.expenseMinor <= 0 ? 0.0 : 0.10 + 0.34 * t.expenseMinor / most;
      return Semantics(
        button: true,
        label: '${DateFormat('d MMMM').format(date)}, ${t == null ? 'nothing recorded' : 'spent ${formatMoney(t.expenseMinor)}, received ${formatMoney(t.incomeMinor)}, ${t.count} transactions'}',
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(12), onTap: () => push(context, DayScreen(date)),
          child: Container(
            margin: const EdgeInsets.all(2), padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
            decoration: BoxDecoration(
              color: context.colors.expense.withValues(alpha: heat), borderRadius: BorderRadius.circular(12),
              border: today ? Border.all(color: context.scheme.primary, width: 1.8) : null,
            ),
            child: Column(children: [
              Text('$day', style: context.text.titleSmall!.copyWith(fontSize: 13, color: date.isAfter(now) ? context.colors.muted : null)),
              const Spacer(),
              if (t != null) ...[
                if (t.incomeMinor > 0) FittedBox(child: Text('+${formatCompact(t.incomeMinor)}', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: context.colors.income))),
                if (t.expenseMinor != 0) FittedBox(child: Text('${t.expenseMinor < 0 ? '+' : ''}${formatCompact(-t.expenseMinor)}', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: context.scheme.onSurface))),
                if (t.count > 1) Text('${t.count} items', style: context.text.labelSmall!.copyWith(fontSize: 9)),
              ],
            ]),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Calendar')),
      body: PageBody(children: [
        Row(children: [
          IconButton(tooltip: 'Previous month', onPressed: () => _go(-1), icon: const Icon(Icons.chevron_left_rounded)),
          Expanded(
            child: TextButton(
              onPressed: () async {
                final d = await showDatePicker(context: context, initialDate: _month.isAfter(now) ? now : _month, firstDate: DateTime(2000), lastDate: DateTime(now.year + 5), initialDatePickerMode: DatePickerMode.year);
                if (d != null) setState(() => _month = DateTime(d.year, d.month));
              },
              child: Text(DateFormat('MMMM yyyy').format(_month), style: context.text.titleMedium),
            ),
          ),
          IconButton(tooltip: 'Next month', onPressed: () => _go(1), icon: const Icon(Icons.chevron_right_rounded)),
        ]),
        const SizedBox(height: 6),
        AppCard(child: Row(children: [
          Expanded(child: Stat('Income', formatMoney(sum?.incomeMinor ?? 0), color: context.colors.income)),
          const SizedBox(width: 10),
          Expanded(child: Stat('Expenses', formatMoney(sum?.expenseMinor ?? 0), color: context.colors.expense)),
          const SizedBox(width: 10),
          Expanded(child: Stat('Transactions', '${sum?.count ?? 0}')),
        ])),
        const SizedBox(height: 14),
        AppCard(
          padding: const EdgeInsets.all(8),
          child: GestureDetector(
            onHorizontalDragEnd: (d) => (d.primaryVelocity ?? 0).abs() > 200 ? _go(d.primaryVelocity! < 0 ? 1 : -1) : null,
            child: Column(children: [
              Row(children: [for (var i = 0; i < 7; i++) Expanded(child: Center(child: Text(names[(weekStart - 1 + i) % 7], style: context.text.labelSmall)))]),
              const SizedBox(height: 6),
              GridView.count(
                crossAxisCount: 7, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), childAspectRatio: 0.66,
                children: [for (var i = 0; i < lead; i++) const SizedBox(), for (var d = 1; d <= span.days; d++) cell(d)],
              ),
            ]),
          ),
        ),
        Padding(padding: const EdgeInsets.fromLTRB(4, 10, 4, 0), child: Text('Stronger colour means more spending that day. Tap a day to see it.', style: context.text.bodySmall)),
      ]),
    );
  }
}

class DayScreen extends StatelessWidget {
  const DayScreen(this.day, {super.key});
  final DateTime day;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(DateFormat('EEE, d MMM yyyy').format(day))),
        floatingActionButton: day.isAfter(DateTime.now()) ? null : FloatingActionButton(tooltip: 'Add on this day', onPressed: () => push(context, TxEditor(date: day)), child: const Icon(Icons.add_rounded)),
        body: TxList(
          filter: TxFilter(span: Span(day, addDays(day, 1))), bottom: 96,
          empty: const EmptyState(icon: Icons.event_available_rounded, title: 'Nothing on this day', body: 'No transactions are recorded for this date.'),
        ),
      );
}
