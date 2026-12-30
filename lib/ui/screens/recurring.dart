import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../../services/recurring_service.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import 'transactions.dart';

class RecurringForm extends ConsumerStatefulWidget {
  const RecurringForm({super.key, this.existing});
  final RecurringRule? existing;
  @override
  ConsumerState<RecurringForm> createState() => _RecurringFormState();
}

class _RecurringFormState extends ConsumerState<RecurringForm> {
  late final e = widget.existing;
  late final _name = TextEditingController(text: e?.name);
  late final _amount = TextEditingController(text: e == null ? '' : editableAmount(e!.amountMinor));
  late final _every = TextEditingController(text: '${e?.interval ?? 1}');
  late TxType _type = e?.type ?? TxType.expense;
  late int? _account = e?.accountId ?? ref.read(activeAccountsProvider).firstOrNull?.id;
  late int? _to = e?.toAccountId, _category = e?.categoryId;
  late Frequency _freq = e?.frequency ?? Frequency.monthly;
  late DateTime _start = e?.nextDate ?? ref.read(clockProvider)();
  late DateTime? _end = e?.end;
  late bool _auto = e?.autoPost ?? true, _sub = e?.isSubscription ?? false;
  late int _remind = e?.remindDays ?? 1;

  @override
  void dispose() {
    for (final c in [_name, _amount, _every]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final every = int.tryParse(_every.text) ?? 0;
    final rescheduled = e != null && (_start != e!.nextDate || every != e!.interval || _freq != e!.frequency);
    if (_account == null) return toast(context, 'Choose an account.');
    final ok = await attempt(context, () async {
      final s = ref.read(servicesProvider);
      final rule = RecurringRule(
        id: e?.id ?? 0, name: _name.text.trim(), type: _type, amountMinor: parseAmount(_amount.text) ?? 0, accountId: _account!,
        toAccountId: _type == TxType.transfer ? _to : null, categoryId: _type == TxType.transfer ? null : _category, frequency: _freq, interval: every,
        start: e != null && !rescheduled ? e!.start : _start, end: _end, nextIndex: rescheduled ? 0 : e?.nextIndex ?? 0, paused: e?.paused ?? false,
        autoPost: _auto, isSubscription: _sub, remindDays: _remind,
      );
      rescheduled ? await s.recurringRules.reschedule(rule) : await s.recurringRules.save(rule);
      await s.recurring.postDue(ref.read(clockProvider)());
    });
    if (ok && mounted) Navigator.pop(context);
  }

  Future<void> _delete() async {
    if (!await confirm(context, 'Delete this schedule?', 'Payments already recorded stay in your history.')) return;
    if (mounted && await attempt(context, () => ref.read(servicesProvider).recurringRules.delete(e!.id)) && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final cats = ref.watch(categoryMapProvider);
    final accounts = ref.watch(accountMapProvider);
    final kind = _type == TxType.income ? CategoryKind.income : CategoryKind.expense;
    Future<void> pickAccount(bool to) async {
      final a = await choose<Account>(context, 'Account', ref.read(activeAccountsProvider), label: (a) => a.name, leading: (a) => IconBadge(iconFor(a.icon), Color(a.color), size: 36));
      if (a != null) setState(() => to ? _to = a.id : _account = a.id);
    }

    return FormSheet(
      title: e == null ? 'New recurring payment' : 'Edit schedule', onSave: _save, onDelete: e == null ? null : _delete,
      children: [
        SegmentedButton<TxType>(
          showSelectedIcon: false, selected: {_type}, onSelectionChanged: (s) => setState(() { _type = s.first; _category = null; }),
          segments: [for (final t in [TxType.expense, TxType.income, TxType.transfer]) ButtonSegment(value: t, label: Text(t.label))],
        ),
        TextField(controller: _name, maxLength: 40, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Name, e.g. Internet bill', counterText: '')),
        AmountField(controller: _amount, currency: accounts[_account]?.currency ?? kDefaultCurrency),
        if (_type != TxType.transfer)
          PickerField(label: 'Category', value: cats[_category]?.name, onTap: () async {
            final c = await choose<Category>(context, 'Category', cats.values.where((c) => c.kind == kind && c.parentId == null && !c.archived).toList(), label: (c) => c.name, leading: (c) => IconBadge(iconFor(c.icon), Color(c.color), size: 36));
            if (c != null) setState(() { _category = c.id; if (c.name == 'Subscriptions') _sub = true; });
          }),
        PickerField(label: _type == TxType.transfer ? 'From' : 'Account', value: accounts[_account]?.name, onTap: () => pickAccount(false)),
        if (_type == TxType.transfer) PickerField(label: 'To', value: accounts[_to]?.name, onTap: () => pickAccount(true)),
        Row(children: [
          SizedBox(width: 92, child: TextField(controller: _every, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Every'))),
          const SizedBox(width: 12),
          Expanded(child: PickerField(
            label: 'Repeats', value: switch (_freq) { Frequency.daily => 'Day(s)', Frequency.weekly => 'Week(s)', Frequency.monthly => 'Month(s)', Frequency.yearly => 'Year(s)' },
            onTap: () async {
              final f = await choose<Frequency>(context, 'Repeats', Frequency.values, label: (f) => f.label, selected: _freq);
              if (f != null) setState(() => _freq = f);
            },
          )),
        ]),
        PickerField(label: e == null ? 'First date' : 'Next date', value: DateFormat('d MMMM yyyy').format(_start), onTap: () async {
          final d = await showDatePicker(context: context, initialDate: _start, firstDate: DateTime(2000), lastDate: DateTime(2100));
          if (d != null) setState(() => _start = DateTime(d.year, d.month, d.day, 9));
        }),
        PickerField(label: 'Ends (optional)', value: _end == null ? null : DateFormat('d MMMM yyyy').format(_end!), onClear: () => setState(() => _end = null), onTap: () async {
          final d = await showDatePicker(context: context, initialDate: _end ?? addMonths(_start, 12), firstDate: DateTime(2000), lastDate: DateTime(2100));
          if (d != null) setState(() => _end = d);
        }),
        PickerField(label: 'Remind me', value: _remindLabel(_remind), onTap: () async {
          final d = await choose<int>(context, 'Remind me', const [0, 1, 2, 3, 7], label: _remindLabel, selected: _remind);
          if (d != null) setState(() => _remind = d);
        }),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _auto, onChanged: (v) => setState(() => _auto = v), title: const Text('Record automatically'), subtitle: const Text('When off, it waits for you to mark it as paid')),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _sub, onChanged: (v) => setState(() => _sub = v), title: const Text('This is a subscription')),
      ],
    );
  }

  static String _remindLabel(int d) => d == 0 ? 'On the day' : d == 1 ? '1 day before' : '$d days before';
}

/// "yesterday" inside a sentence, but "Mon, 5 Jan" keeps its capitals.
String _day(DateTime d, DateTime now) {
  final s = friendlyDay(d, now);
  return s.contains(',') ? s : s.toLowerCase();
}

/// Pay or skip a waiting item.
class DueActions extends ConsumerWidget {
  const DueActions(this.item, {super.key});
  final ScheduledItem item;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Row(mainAxisSize: MainAxisSize.min, children: [
        TextButton(onPressed: () => attempt(context, () => ref.read(servicesProvider).recurring.skip(item)), child: const Text('Skip')),
        const SizedBox(width: 4),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(60, 40), padding: const EdgeInsets.symmetric(horizontal: 14)),
          onPressed: () async {
            if (await attempt(context, () => ref.read(servicesProvider).recurring.confirm(item, paidAt: ref.read(clockProvider)())) && context.mounted) toast(context, '${item.rule.name} recorded');
          },
          child: Text(item.rule.type == TxType.income ? 'Received' : 'Paid'),
        ),
      ]);
}

class RecurringScreen extends ConsumerWidget {
  const RecurringScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(clockProvider)();
    final cats = ref.watch(categoryMapProvider);
    final accounts = ref.watch(accountMapProvider);
    final due = (ref.watch(upcomingProvider).value ?? const []).where((i) => !i.date.isAfter(now)).toList();
    String money(RecurringRule r) => formatMoney(r.amountMinor, currency: accounts[r.accountId]?.currency ?? kDefaultCurrency);
    IconBadge badge(RecurringRule r) => IconBadge(r.type == TxType.transfer ? Icons.swap_horiz_rounded : iconFor(cats[r.categoryId]?.icon), Color(cats[r.categoryId]?.color ?? 0xFF5B9BF0));

    return Scaffold(
      appBar: AppBar(title: const Text('Recurring and subscriptions')),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => showSheet<void>(context, const RecurringForm()), icon: const Icon(Icons.add_rounded), label: const Text('Schedule')),
      body: AsyncBuilder(ref.watch(rulesProvider), loadingHeight: 300, builder: (rules) {
        if (rules.isEmpty) return const EmptyState(icon: Icons.autorenew_rounded, title: 'Nothing scheduled', body: 'Add your salary, rent, bills or subscriptions once, and they\'ll take care of themselves.');
        final subs = rules.where((r) => r.isSubscription && !r.paused && !r.finished).toList();
        Widget tile(RecurringRule r) => Opacity(
              opacity: r.paused || r.finished ? 0.6 : 1,
              child: ListTile(
                leading: badge(r),
                title: Text(r.name, style: context.text.titleSmall),
                subtitle: Text('${r.scheduleLabel} · ${r.finished ? 'finished' : r.paused ? 'paused' : r.nextDate.isAfter(now) ? 'next ${friendlyDay(r.nextDate, now)}' : 'due now'}', style: context.text.bodySmall),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(money(r), style: context.text.titleSmall!.copyWith(fontFeatures: tabular)),
                  PopupMenuButton<String>(
                    tooltip: 'More options',
                    onSelected: (v) => switch (v) {
                      'edit' => showSheet<void>(context, RecurringForm(existing: r)),
                      'history' => push(context, Scaffold(appBar: AppBar(title: Text(r.name)), body: TxList(filter: TxFilter(recurringId: r.id), empty: const EmptyState(icon: Icons.history_rounded, title: 'No payments yet', body: 'Recorded payments will appear here.')))),
                      _ => attempt(context, () => ref.read(servicesProvider).recurringRules.setPaused(r, !r.paused, now)),
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'edit', child: Text('Edit')),
                      if (!r.finished) PopupMenuItem(value: 'pause', child: Text(r.paused ? 'Resume' : 'Pause')),
                      const PopupMenuItem(value: 'history', child: Text('Payment history')),
                    ],
                  ),
                ]),
                contentPadding: const EdgeInsets.only(left: 14, right: 2),
                onTap: () => showSheet<void>(context, RecurringForm(existing: r)),
              ),
            );
        Widget group(String title, Iterable<RecurringRule> list) => list.isEmpty
            ? const SizedBox()
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [SectionHeader(title), AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [for (final r in list) tile(r)]))]);
        return PageBody(bottom: 96, children: [
          if (subs.isNotEmpty)
            AppCard(child: Row(children: [
              Expanded(child: Stat('Subscriptions a month', formatMoney((subs.fold(0, (a, r) => a + r.monthlyMinor) / 100).round() * 100))),
              Expanded(child: Stat('A year', formatMoney((subs.fold(0, (a, r) => a + r.monthlyMinor) * 12 / 100).round() * 100))),
            ])),
          if (due.isNotEmpty) ...[
            const SectionHeader('Waiting for you'),
            AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [
              for (final i in due)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
                  child: Row(children: [
                    badge(i.rule), const SizedBox(width: 12),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(i.rule.name, style: context.text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                      Text('${money(i.rule)} · due ${_day(i.date, now)}', style: context.text.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ])),
                    DueActions(i),
                  ]),
                ),
            ])),
          ],
          group('Subscriptions', rules.where((r) => r.isSubscription)),
          group('Bills and payments', rules.where((r) => !r.isSubscription && r.type == TxType.expense)),
          group('Income', rules.where((r) => !r.isSubscription && r.type == TxType.income)),
          group('Transfers', rules.where((r) => !r.isSubscription && r.type == TxType.transfer)),
        ]);
      }),
    );
  }
}
