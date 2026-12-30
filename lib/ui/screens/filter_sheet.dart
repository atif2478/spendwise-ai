import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';

final _tagsProvider = FutureProvider.autoDispose((ref) => ref.watch(servicesProvider).transactions.allTags());

class FilterSheet extends ConsumerStatefulWidget {
  const FilterSheet(this.initial, {super.key});
  final TxFilter initial;
  @override
  ConsumerState<FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends ConsumerState<FilterSheet> {
  late Span? _span = widget.initial.span;
  late final _types = {...widget.initial.types};
  late final _cats = {...widget.initial.categoryIds};
  late final _accounts = {...widget.initial.accountIds};
  late final _methods = {...widget.initial.methods};
  late final _tags = {...widget.initial.tags};
  late final _min = TextEditingController(text: widget.initial.minMinor == null ? '' : editableAmount(widget.initial.minMinor!));
  late final _max = TextEditingController(text: widget.initial.maxMinor == null ? '' : editableAmount(widget.initial.maxMinor!));

  @override
  void dispose() {
    _min.dispose();
    _max.dispose();
    super.dispose();
  }

  void _apply() {
    var lo = parseAmount(_min.text), hi = parseAmount(_max.text);
    if (lo != null && hi != null && lo > hi) (lo, hi) = (hi, lo);
    Navigator.pop(context, TxFilter(
      query: widget.initial.query, sort: widget.initial.sort, span: _span, minMinor: lo, maxMinor: hi,
      types: _types, categoryIds: _cats, accountIds: _accounts, methods: _methods, tags: _tags,
    ));
  }

  Widget _chips<T>(String title, Iterable<T> all, Set<T> chosen, String Function(T) label, {Widget Function(T)? avatar}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: context.text.titleSmall),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final x in all)
              FilterChip(label: Text(label(x)), avatar: avatar?.call(x), selected: chosen.contains(x), onSelected: (on) => setState(() => on ? chosen.add(x) : chosen.remove(x))),
          ]),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final now = ref.watch(clockProvider)();
    final week = ref.watch(settingsProvider).weekStart;
    final cats = ref.watch(categoryMapProvider);
    final accounts = ref.watch(accountMapProvider);
    final presets = {
      'This week': periodSpan(PeriodUnit.week, now, weekStart: week),
      'This month': periodSpan(PeriodUnit.month, now),
      'Last month': periodSpan(PeriodUnit.month, now, offset: -1),
      'This year': periodSpan(PeriodUnit.year, now),
    };
    final custom = _span != null && !presets.containsValue(_span);
    return FormSheet(
      title: 'Filters', saveLabel: 'Show results', onSave: _apply,
      children: [
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Dates', style: context.text.titleSmall),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final e in presets.entries)
              ChoiceChip(label: Text(e.key), selected: _span == e.value, onSelected: (on) => setState(() => _span = on ? e.value : null)),
            ChoiceChip(
              label: Text(custom ? _span!.label : 'Choose dates'), selected: custom,
              onSelected: (_) async {
                final r = await showDateRangePicker(context: context, firstDate: DateTime(2000), lastDate: addDays(now, 1),
                    initialDateRange: _span == null ? null : DateTimeRange(start: _span!.start, end: _span!.lastDay.isAfter(now) ? dayOf(now) : _span!.lastDay));
                if (r != null) setState(() => _span = Span(r.start, addDays(r.end, 1)));
              },
            ),
          ]),
        ]),
        Row(children: [
          Expanded(child: AmountField(controller: _min, label: 'From amount')),
          const SizedBox(width: 12),
          Expanded(child: AmountField(controller: _max, label: 'To amount')),
        ]),
        _chips('Type', TxType.values, _types, (t) => t.label),
        _chips('Account', accounts.keys, _accounts, (id) => accounts[id]!.name),
        _chips('Category', cats.values.where((c) => c.parentId == null && (!c.archived || _cats.contains(c.id))).map((c) => c.id), _cats,
            (id) => cats[id]!.kind == CategoryKind.income ? '${cats[id]!.name} (income)' : cats[id]!.name,
            avatar: (id) => Icon(iconFor(cats[id]!.icon), size: 16, color: Color(cats[id]!.color))),
        _chips('Payment method', kPaymentMethods, _methods, (m) => m),
        if ((ref.watch(_tagsProvider).value ?? const []).isNotEmpty) _chips('Tags', ref.watch(_tagsProvider).value!, _tags, (t) => '#$t'),
        OutlinedButton(onPressed: () => Navigator.pop(context, TxFilter(query: widget.initial.query, sort: widget.initial.sort)), child: const Text('Clear all filters')),
      ],
    );
  }
}
