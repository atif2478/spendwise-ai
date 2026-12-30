import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../../services/backup_service.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/tx_tile.dart';
import 'calendar.dart';
import 'filter_sheet.dart';

typedef TxPage = ({List<Tx> items, int count, int income, int expense});

final txPageProvider = FutureProvider.autoDispose.family<TxPage, (TxFilter, int)>((ref, a) async {
  ref.watch(revisionProvider);
  final repo = ref.watch(servicesProvider).transactions;
  final totals = await repo.totals(a.$1);
  return (items: await repo.find(a.$1, limit: a.$2), count: totals.count, income: totals.income, expense: totals.expense);
});

/// Exports exactly what a filter matches.
Future<void> exportCsv(BuildContext context, WidgetRef ref, TxFilter filter) => attempt(context, () async {
      final list = await ref.read(servicesProvider).transactions.find(filter, limit: 1000000);
      if (list.isEmpty) {
        if (context.mounted) toast(context, 'There is nothing to export.');
        return;
      }
      final csv = BackupService.csv(list, ref.read(categoryMapProvider), ref.read(accountMapProvider));
      await ref.read(platformProvider).files.share('spendwise-transactions.csv', utf8.encode(csv), 'text/csv');
    });

class TransactionsScreen extends ConsumerStatefulWidget {
  const TransactionsScreen({super.key});
  @override
  ConsumerState<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends ConsumerState<TransactionsScreen> {
  final _search = TextEditingController();
  final _selected = <int>{};
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _search.text = ref.read(txFilterProvider).query;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _query(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), () {
      ref.read(txFilterProvider.notifier).set(ref.read(txFilterProvider).copyWith(query: q));
    });
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(txFilterProvider);
    final n = filter.activeCount;
    final selecting = _selected.isNotEmpty;
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (did, _) {
        if (!did) setState(_selected.clear);
      },
      child: Scaffold(
        appBar: selecting
            ? AppBar(
                leading: IconButton(tooltip: 'Clear selection', icon: const Icon(Icons.close_rounded), onPressed: () => setState(_selected.clear)),
                title: Text('${_selected.length} selected'),
                actions: [
                  IconButton(
                    tooltip: 'Delete selected', icon: Icon(Icons.delete_outline_rounded, color: context.scheme.error),
                    onPressed: () async {
                      final ids = _selected.toList();
                      if (ids.length > 1 && !await confirm(context, 'Delete ${ids.length} transactions?', 'Your balances and budgets will be updated. You can undo this right afterwards.')) return;
                      if (!context.mounted) return;
                      await deleteWithUndo(context, ref, ids);
                      setState(_selected.clear);
                    },
                  ),
                ],
              )
            : AppBar(title: const Text('Transactions'), actions: [
                IconButton(tooltip: 'Calendar', icon: const Icon(Icons.calendar_month_rounded), onPressed: () => push(context, const CalendarScreen())),
                PopupMenuButton<Object>(
                  tooltip: 'Sort and export', icon: const Icon(Icons.more_vert_rounded),
                  onSelected: (v) => v is TxSort ? ref.read(txFilterProvider.notifier).set(filter.copyWith(sort: v)) : exportCsv(context, ref, filter),
                  itemBuilder: (_) => [
                    for (final s in TxSort.values) CheckedPopupMenuItem(value: s, checked: s == filter.sort, child: Text(s.label)),
                    const PopupMenuDivider(),
                    const PopupMenuItem(value: 'csv', child: ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.ios_share_rounded), title: Text('Export this list as CSV'))),
                  ],
                ),
              ]),
        body: Column(children: [
          Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Row(children: [
                  Expanded(
                    child: ListenableBuilder(listenable: _search, builder: (context, _) => TextField(
                      controller: _search, onChanged: _query, textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: 'Search description, tag, amount', prefixIcon: const Icon(Icons.search_rounded), isDense: true,
                        suffixIcon: _search.text.isEmpty ? null : IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close_rounded, size: 19), onPressed: () { _search.clear(); _query(''); }),
                      ),
                    )),
                  ),
                  const SizedBox(width: 10),
                  Badge(
                    isLabelVisible: n > 0, label: Text('$n'), backgroundColor: context.scheme.primary, textColor: context.scheme.onPrimary,
                    child: IconButton.filledTonal(
                      tooltip: 'Filters', icon: const Icon(Icons.tune_rounded), constraints: const BoxConstraints.tightFor(width: 48, height: 48),
                      onPressed: () async {
                        final f = await showSheet<TxFilter>(context, FilterSheet(filter));
                        if (f != null) ref.read(txFilterProvider.notifier).set(f);
                      },
                    ),
                  ),
                ]),
              ),
            ),
          ),
          Expanded(
            child: TxList(
              filter: filter, selected: _selected, bottom: 96,
              onSelect: (id) => setState(() => _selected.contains(id) ? _selected.remove(id) : _selected.add(id)),
              empty: filter.query.isEmpty && n == 0
                  ? const EmptyState(icon: Icons.receipt_long_rounded, title: 'No transactions yet', body: 'Tap + to add your first expense or income.')
                  : EmptyState(
                      icon: Icons.search_off_rounded, title: 'Nothing matches', body: 'Try different words or fewer filters.', action: 'Clear search and filters',
                      onAction: () { _search.clear(); ref.read(txFilterProvider.notifier).set(TxFilter(sort: filter.sort)); setState(() {}); },
                    ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Transactions grouped by day, loaded in pages as the user scrolls.
class TxList extends ConsumerStatefulWidget {
  const TxList({super.key, required this.filter, this.selected = const {}, this.onSelect, required this.empty, this.header, this.bottom = 32, this.viewedFrom});
  final TxFilter filter;
  final Set<int> selected;
  final ValueChanged<int>? onSelect;
  final Widget empty;
  final Widget? header;
  final double bottom;
  final int? viewedFrom;
  @override
  ConsumerState<TxList> createState() => _TxListState();
}

class _TxListState extends ConsumerState<TxList> {
  static const _pageSize = 60;
  int _limit = _pageSize;
  TxPage? _last;

  @override
  void didUpdateWidget(TxList old) {
    super.didUpdateWidget(old);
    if (old.filter != widget.filter) _limit = _pageSize;
  }

  /// Today, Yesterday, This week, Last week, then month by month.
  String _section(DateTime d, DateTime now, int weekStart) {
    final age = daysBetween(d, now);
    if (age <= 0) return age == 0 ? 'Today' : 'Later';
    if (age == 1) return 'Yesterday';
    if (periodSpan(PeriodUnit.week, now, weekStart: weekStart).contains(d)) return 'This week';
    if (periodSpan(PeriodUnit.week, now, offset: -1, weekStart: weekStart).contains(d)) return 'Last week';
    return DateFormat('MMMM yyyy').format(d);
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(txPageProvider((widget.filter, _limit)));
    final page = _last = value.value ?? _last;
    if (page == null) {
      return ListView(padding: const EdgeInsets.all(16), children: [for (var i = 0; i < 6; i++) const Padding(padding: EdgeInsets.only(bottom: 12), child: Skeleton(height: 64))]);
    }
    if (page.items.isEmpty) return widget.header == null ? widget.empty : ListView(padding: kPagePadding, children: [widget.header!, widget.empty]);
    final now = ref.watch(clockProvider)();
    final weekStart = ref.watch(settingsProvider.select((s) => s.weekStart));
    final byDate = widget.filter.sort == TxSort.newest || widget.filter.sort == TxSort.oldest;

    // One entry per day card, with section titles in between.
    final rows = <Widget>[?widget.header, _Totals(page)];
    if (byDate) {
      String? section;
      for (var i = 0; i < page.items.length;) {
        final day = dayOf(page.items[i].at);
        var j = i;
        while (j < page.items.length && dayOf(page.items[j].at) == day) {
          j++;
        }
        final s = _section(day, now, weekStart);
        if (s != section) rows.add(Padding(padding: const EdgeInsets.fromLTRB(4, 18, 4, 8), child: Text(section = s, style: context.text.titleMedium)));
        rows.add(_DayCard(day, page.items.sublist(i, j), this, showDay: s != 'Today' && s != 'Yesterday'));
        i = j;
      }
    } else {
      rows.add(const SizedBox(height: 14));
      rows.add(AppCard(padding: EdgeInsets.zero, child: Column(children: [for (final t in page.items) _tile(t, date: true)])));
    }
    if (page.items.length < page.count) rows.add(const Padding(padding: EdgeInsets.all(20), child: Center(child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2)))));

    return NotificationListener<ScrollNotification>(
      onNotification: (s) {
        if (s.metrics.axis == Axis.vertical && s.metrics.extentAfter < 600 && _limit <= page.items.length && page.items.length < page.count) {
          setState(() => _limit += _pageSize);
        }
        return false;
      },
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView.builder(padding: EdgeInsets.fromLTRB(16, 0, 16, widget.bottom), itemCount: rows.length, itemBuilder: (_, i) => rows[i]),
        ),
      ),
    );
  }

  Widget _tile(Tx t, {bool date = false}) => TxTile(t,
      key: ValueKey(t.id), showDate: date, selected: widget.selected.contains(t.id), selecting: widget.selected.isNotEmpty,
      onSelect: widget.onSelect == null ? null : () => widget.onSelect!(t.id), viewedFrom: widget.viewedFrom);
}

class _Totals extends StatelessWidget {
  const _Totals(this.page);
  final TxPage page;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
        child: Row(children: [
          Expanded(child: Stat('Income', formatMoney(page.income), color: context.colors.income)),
          const SizedBox(width: 12),
          Expanded(child: Stat('Expenses', formatMoney(page.expense), color: context.colors.expense)),
          const SizedBox(width: 12),
          Expanded(child: Stat('Transactions', NumberFormat('#,##0').format(page.count))),
        ]),
      );
}

class _DayCard extends StatelessWidget {
  const _DayCard(this.day, this.items, this.list, {required this.showDay});
  final DateTime day;
  final List<Tx> items;
  final _TxListState list;
  final bool showDay;
  @override
  Widget build(BuildContext context) {
    var spent = 0, got = 0;
    for (final t in items) {
      if (t.type == TxType.expense) spent += t.baseMinor;
      if (t.type == TxType.refund) spent -= t.baseMinor;
      if (t.type == TxType.income) got += t.baseMinor;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: EdgeInsets.zero,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 11, 16, 5),
            child: Row(children: [
              Expanded(child: Text(showDay ? DateFormat('EEEE, d MMM').format(day) : DateFormat('d MMMM').format(day), style: context.text.bodySmall)),
              if (got > 0) Text(formatMoney(got, plus: true), style: context.text.bodySmall!.copyWith(color: context.colors.income, fontWeight: FontWeight.w600)),
              if (got > 0 && spent != 0) const SizedBox(width: 10),
              if (spent != 0) Text(formatMoney(-spent, plus: true), style: context.text.bodySmall!.copyWith(fontWeight: FontWeight.w600)),
            ]),
          ),
          for (final t in items) list._tile(t),
        ]),
      ),
    );
  }
}
