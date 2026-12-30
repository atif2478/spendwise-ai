import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/charts.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import '../widgets/tx_tile.dart';

class CategoryForm extends ConsumerStatefulWidget {
  const CategoryForm({super.key, this.existing, this.kind = CategoryKind.expense, this.parent});
  final Category? existing;
  final CategoryKind kind;
  final Category? parent;
  @override
  ConsumerState<CategoryForm> createState() => _CategoryFormState();
}

class _CategoryFormState extends ConsumerState<CategoryForm> {
  late final _name = TextEditingController(text: widget.existing?.name);
  late String _icon = widget.existing?.icon ?? widget.parent?.icon ?? 'other';
  late int _color = widget.existing?.color ?? widget.parent?.color ?? kPalette[1];
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    int? id;
    final e = widget.existing;
    final ok = await attempt(context, () async {
      id = await ref.read(servicesProvider).categories.save(Category(
            id: e?.id ?? 0, name: _name.text, kind: e?.kind ?? widget.parent?.kind ?? widget.kind, parentId: e?.parentId ?? widget.parent?.id,
            icon: _icon, color: _color, archived: e?.archived ?? false));
    });
    if (ok && mounted) Navigator.pop(context, id);
  }

  @override
  Widget build(BuildContext context) => FormSheet(
        title: widget.existing != null ? 'Edit category' : widget.parent != null ? 'New subcategory of ${widget.parent!.name}' : 'New ${widget.kind.name} category',
        onSave: _save,
        children: [
          TextField(controller: _name, autofocus: widget.existing == null, maxLength: 30, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Name', counterText: '')),
          LookPicker(icon: _icon, color: _color, onIcon: (v) => setState(() => _icon = v), onColor: (v) => setState(() => _color = v)),
        ],
      );
}

class CategoriesScreen extends ConsumerStatefulWidget {
  const CategoriesScreen({super.key});
  @override
  ConsumerState<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends ConsumerState<CategoriesScreen> {
  CategoryKind _kind = CategoryKind.expense;
  @override
  Widget build(BuildContext context) {
    final span = periodSpan(PeriodUnit.month, ref.watch(clockProvider)());
    final totals = {for (final t in ref.watch(byCategoryProvider((span, _kind))).value ?? const []) t.categoryId: t.totalMinor};
    final all = (ref.watch(categoriesProvider).value ?? const []).where((c) => c.kind == _kind && !c.archived).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Categories')),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => showSheet<int>(context, CategoryForm(kind: _kind)), icon: const Icon(Icons.add_rounded), label: const Text('Category')),
      body: PageBody(bottom: 96, children: [
        SegmentedButton<CategoryKind>(
          showSelectedIcon: false, selected: {_kind}, onSelectionChanged: (s) => setState(() => _kind = s.first),
          segments: const [ButtonSegment(value: CategoryKind.expense, label: Text('Expense')), ButtonSegment(value: CategoryKind.income, label: Text('Income'))],
        ),
        const SizedBox(height: 14),
        AppCard(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(children: [
            for (final c in all.where((c) => c.parentId == null))
              ListTile(
                leading: IconBadge(iconFor(c.icon), Color(c.color)),
                title: Text(c.name, style: context.text.titleSmall),
                subtitle: all.any((s) => s.parentId == c.id) ? Text(all.where((s) => s.parentId == c.id).map((s) => s.name).join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.bodySmall) : null,
                trailing: Text((totals[c.id] ?? 0) == 0 ? '' : formatMoney(totals[c.id]!), style: context.text.bodySmall!.copyWith(fontFeatures: tabular)),
                onTap: () => push(context, CategoryDetailScreen(c.id)),
              ),
          ]),
        ),
        Padding(padding: const EdgeInsets.fromLTRB(4, 10, 4, 0), child: Text('Amounts are for this month.', style: context.text.bodySmall)),
      ]),
    );
  }
}

final _categoryTxProvider = FutureProvider.autoDispose.family<List<Tx>, int>((ref, id) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).transactions.find(TxFilter(categoryIds: {id}), limit: 30);
});

class CategoryDetailScreen extends ConsumerWidget {
  const CategoryDetailScreen(this.id, {super.key});
  final int id;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final map = ref.watch(categoryMapProvider);
    final c = map[id];
    if (c == null) return const Scaffold(body: SizedBox());
    final subs = map.values.where((s) => s.parentId == id && !s.archived).toList();
    final income = c.kind == CategoryKind.income;
    return Scaffold(
      appBar: AppBar(title: Text(c.name), actions: [
        IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_rounded), onPressed: () => showSheet<int>(context, CategoryForm(existing: c))),
        if (!c.archived)
          IconButton(
            tooltip: 'Delete', icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () async {
              if (!await confirm(context, 'Delete ${c.name}?', 'Past transactions keep this category. It just won\'t be offered for new ones.')) return;
              if (context.mounted && await attempt(context, () => ref.read(servicesProvider).categories.delete(id)) && context.mounted) Navigator.pop(context);
            },
          ),
      ]),
      body: PageBody(children: [
        AppCard(
          child: AsyncBuilder(ref.watch(trendProvider((PeriodUnit.month, 6, id))), loadingHeight: 230, builder: (points) => TrendChart(
                labels: [for (final p in points) p.label], pointLabel: (i) => points[i].span.label,
                series: [ChartSeries(income ? 'Received in 6 months' : 'Spent in 6 months', Color(c.color), [for (final p in points) income ? p.incomeMinor : p.expenseMinor])],
              )),
        ),
        SectionHeader('Subcategories', action: 'Add', onAction: () => showSheet<int>(context, CategoryForm(parent: c))),
        if (subs.isEmpty)
          Padding(padding: const EdgeInsets.only(left: 4), child: Text('None yet. Add some to split this category further.', style: context.text.bodySmall))
        else
          Wrap(spacing: 8, runSpacing: 8, children: [for (final s in subs) ActionChip(label: Text(s.name), onPressed: () => push(context, CategoryDetailScreen(s.id)))]),
        const SectionHeader('Latest transactions'),
        AsyncBuilder(ref.watch(_categoryTxProvider(id)), builder: (list) => list.isEmpty
            ? Padding(padding: const EdgeInsets.only(left: 4), child: Text('Nothing recorded here yet.', style: context.text.bodySmall))
            : AppCard(padding: EdgeInsets.zero, child: Column(children: [for (final t in list) TxTile(t, key: ValueKey(t.id), showDate: true)]))),
      ]),
    );
  }
}
