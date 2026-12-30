import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';

class GoalForm extends ConsumerStatefulWidget {
  const GoalForm({super.key, this.existing});
  final Goal? existing;
  @override
  ConsumerState<GoalForm> createState() => _GoalFormState();
}

class _GoalFormState extends ConsumerState<GoalForm> {
  late final e = widget.existing;
  late final _name = TextEditingController(text: e?.name);
  late final _target = TextEditingController(text: e == null ? '' : editableAmount(e!.targetMinor));
  late final _about = TextEditingController(text: e?.description);
  final _saved = TextEditingController();
  late DateTime? _date = e?.targetDate;
  late String _icon = e?.icon ?? 'goal';
  late int _color = e?.color ?? kPalette[0];
  static const _ideas = [('New Laptop', 'freelance'), ('Emergency Fund', 'shield'), ('New Phone', 'phone'), ('Vacation', 'beach'), ('Education', 'education')];

  @override
  void dispose() {
    for (final c in [_name, _target, _about, _saved]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final ok = await attempt(context, () => ref.read(servicesProvider).goals.save(
          Goal(id: e?.id ?? 0, name: _name.text.trim(), targetMinor: parseAmount(_target.text) ?? 0, targetDate: _date, description: _about.text.trim(), icon: _icon, color: _color),
          initialMinor: parseAmount(_saved.text) ?? 0, now: ref.read(clockProvider)()));
    if (ok && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final now = ref.watch(clockProvider)();
    return FormSheet(title: e == null ? 'New goal' : 'Edit goal', onSave: _save, children: [
      if (e == null)
        Wrap(spacing: 8, runSpacing: 6, children: [
          for (final (name, icon) in _ideas) ActionChip(avatar: Icon(iconFor(icon), size: 16), label: Text(name), onPressed: () => setState(() { _name.text = name; _icon = icon; })),
        ]),
      TextField(controller: _name, maxLength: 40, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'What are you saving for?', counterText: '')),
      AmountField(controller: _target, label: 'Target'),
      if (e == null) AmountField(controller: _saved, label: 'Already saved (optional)'),
      PickerField(label: 'Target date (optional)', value: _date == null ? null : DateFormat('d MMMM yyyy').format(_date!), onClear: () => setState(() => _date = null), onTap: () async {
        final d = await showDatePicker(context: context, initialDate: _date != null && _date!.isAfter(now) ? _date! : addDays(now, 90), firstDate: now, lastDate: DateTime(now.year + 40));
        if (d != null) setState(() => _date = d);
      }),
      TextField(controller: _about, maxLines: 2, decoration: const InputDecoration(labelText: 'Description (optional)')),
      LookPicker(icon: _icon, color: _color, onIcon: (v) => setState(() => _icon = v), onColor: (v) => setState(() => _color = v)),
    ]);
  }
}

class _MoveForm extends ConsumerStatefulWidget {
  const _MoveForm(this.goal, {required this.add});
  final Goal goal;
  final bool add;
  @override
  ConsumerState<_MoveForm> createState() => _MoveFormState();
}

class _MoveFormState extends ConsumerState<_MoveForm> {
  final _amount = TextEditingController(), _note = TextEditingController();
  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final v = parseAmount(_amount.text) ?? 0;
    final ok = await attempt(context, () => ref.read(servicesProvider).goals.move(widget.goal.id, widget.add ? v : -v, ref.read(clockProvider)(), note: _note.text.trim()));
    if (!ok || !mounted) return;
    HapticFeedback.mediumImpact();
    final reached = widget.add && widget.goal.remainingMinor > 0 && v >= widget.goal.remainingMinor;
    toast(context, reached ? 'You reached your ${widget.goal.name} goal!' : widget.add ? 'Money set aside' : 'Money released');
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => FormSheet(
        title: widget.add ? 'Add to ${widget.goal.name}' : 'Withdraw from ${widget.goal.name}', saveLabel: widget.add ? 'Set aside' : 'Withdraw', onSave: _save,
        children: [
          AmountField(controller: _amount, autofocus: true),
          TextField(controller: _note, decoration: const InputDecoration(labelText: 'Note (optional)')),
          Text(widget.add ? 'This earmarks money you already have. Your balance stays the same and it isn\'t counted as spending.' : '${formatMoney(widget.goal.savedMinor)} is set aside for this goal.', style: context.text.bodySmall),
        ],
      );
}

class GoalsScreen extends ConsumerWidget {
  const GoalsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(clockProvider)();
    return Scaffold(
      appBar: AppBar(title: const Text('Savings goals')),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => showSheet<void>(context, const GoalForm()), icon: const Icon(Icons.add_rounded), label: const Text('Goal')),
      body: AsyncBuilder(ref.watch(goalsProvider), loadingHeight: 300, builder: (goals) => goals.isEmpty
          ? const EmptyState(icon: Icons.flag_rounded, title: 'Save for something', body: 'Name a goal, set a target, and put money aside as you go.')
          : PageBody(bottom: 96, children: [
              for (final g in goals)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: AppCard(
                    onTap: () => push(context, GoalDetailScreen(g.id)),
                    child: Row(children: [
                      AnimatedRing(g.progress, Color(g.color), size: 68, stroke: 7, child: Icon(g.remainingMinor == 0 ? Icons.check_rounded : iconFor(g.icon), color: Color(g.color))),
                      const SizedBox(width: 16),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [Expanded(child: Text(g.name, style: context.text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)), Text(formatPercent(g.progress * 100), style: context.text.titleSmall!.copyWith(fontFeatures: tabular))]),
                        const SizedBox(height: 4),
                        Text('${formatMoney(g.savedMinor)} of ${formatMoney(g.targetMinor)}', style: context.text.bodySmall),
                        Text(_pace(g, now), style: context.text.bodySmall),
                      ])),
                    ]),
                  ),
                ),
            ])),
    );
  }
}

String _pace(Goal g, DateTime now) {
  if (g.remainingMinor == 0) return 'Goal reached';
  final d = g.dailyNeeded(now);
  if (d != null) return 'Save ${formatMoney((d / 100).ceil() * 100)} a day until ${DateFormat('d MMM yyyy').format(g.targetDate!)}';
  return g.targetDate == null ? '${formatMoney(g.remainingMinor)} to go' : 'Target date has passed';
}

final _entriesProvider = FutureProvider.autoDispose.family<List<GoalEntry>, int>((ref, id) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).goals.entries(id);
});

class GoalDetailScreen extends ConsumerWidget {
  const GoalDetailScreen(this.id, {super.key});
  final int id;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = (ref.watch(goalsProvider).value ?? const []).where((g) => g.id == id).firstOrNull;
    if (g == null) return const Scaffold(body: SizedBox());
    final now = ref.watch(clockProvider)();
    return Scaffold(
      appBar: AppBar(title: Text(g.name), actions: [
        IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_rounded), onPressed: () => showSheet<void>(context, GoalForm(existing: g))),
        IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline_rounded), onPressed: () async {
          if (!await confirm(context, 'Delete ${g.name}?', 'The ${formatMoney(g.savedMinor)} set aside becomes ordinary balance again.')) return;
          if (context.mounted && await attempt(context, () => ref.read(servicesProvider).goals.delete(id)) && context.mounted) Navigator.pop(context);
        }),
      ]),
      body: PageBody(children: [
        const SizedBox(height: 8),
        Center(child: AnimatedRing(g.progress, Color(g.color), size: 190, stroke: 15, child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(iconFor(g.icon), color: Color(g.color), size: 30),
          Text(formatPercent(g.progress * 100), style: context.text.headlineMedium),
        ]))),
        const SizedBox(height: 18),
        Center(child: AnimatedMoney(g.savedMinor, style: context.text.headlineSmall)),
        Center(child: Text('of ${formatMoney(g.targetMinor)}', style: context.text.bodyMedium!.copyWith(color: context.colors.muted))),
        const SizedBox(height: 4),
        Center(child: Text(_pace(g, now), style: context.text.bodySmall)),
        if (g.description.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(g.description, textAlign: TextAlign.center)),
        const SizedBox(height: 20),
        Row(children: [
          Expanded(child: OutlinedButton(onPressed: g.savedMinor == 0 ? null : () => showSheet<void>(context, _MoveForm(g, add: false)), child: const Text('Withdraw'))),
          const SizedBox(width: 12),
          Expanded(child: FilledButton(onPressed: () => showSheet<void>(context, _MoveForm(g, add: true)), child: const Text('Add money'))),
        ]),
        const SectionHeader('History'),
        AsyncBuilder(ref.watch(_entriesProvider(id)), builder: (list) => list.isEmpty
            ? Text('Nothing set aside yet.', style: context.text.bodySmall)
            : AppCard(padding: const EdgeInsets.symmetric(vertical: 4), child: Column(children: [
                for (final x in list)
                  ListTile(
                    dense: true,
                    title: Text(x.note.isEmpty ? (x.amountMinor > 0 ? 'Added' : 'Withdrawn') : x.note, style: context.text.titleSmall),
                    subtitle: Text(DateFormat('d MMM yyyy').format(x.at), style: context.text.bodySmall),
                    trailing: Text(formatMoney(x.amountMinor, plus: true), style: context.text.titleSmall!.copyWith(fontFeatures: tabular)),
                  ),
              ]))),
      ]),
    );
  }
}
