import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../screens/tx_detail.dart';
import '../screens/tx_editor.dart';
import '../theme.dart';
import 'common.dart';
import 'icons.dart';

/// Deletes with an Undo that puts back exactly what was removed.
Future<void> deleteWithUndo(BuildContext context, WidgetRef ref, List<int> ids) async {
  final repo = ref.read(servicesProvider).transactions;
  final messenger = ScaffoldMessenger.of(context);
  final rows = await repo.delete(ids);
  HapticFeedback.mediumImpact();
  if (rows.isEmpty) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      duration: const Duration(seconds: 6), persist: false,
      content: Text(rows.length == 1 ? 'Transaction deleted' : '${rows.length} transactions deleted'),
      action: SnackBarAction(label: 'Undo', onPressed: () => repo.restore(rows)),
    ));
}

Color txColor(BuildContext context, TxType t) => switch (t) {
      TxType.income || TxType.refund => context.colors.income,
      TxType.expense => context.colors.expense,
      TxType.transfer => context.scheme.onSurface,
    };

String txAmount(Tx t, Map<int, Account> accounts, {int? viewedFrom}) {
  final into = t.type == TxType.transfer && viewedFrom != null && t.toAccountId == viewedFrom;
  final minor = into ? (t.toAmountMinor ?? t.amountMinor) : t.amountMinor;
  final currency = accounts[into ? t.toAccountId : t.accountId]?.currency ?? kDefaultCurrency;
  final sign = switch (t.type) {
    TxType.expense => '-',
    TxType.income || TxType.refund => '+',
    TxType.transfer => viewedFrom == null ? '' : (into ? '+' : '-'),
  };
  return '$sign${formatMoney(minor, currency: currency)}';
}

class TxTile extends ConsumerWidget {
  const TxTile(this.tx, {super.key, this.selected = false, this.selecting = false, this.onSelect, this.showDate = false, this.viewedFrom, this.swipe = true});
  final Tx tx;
  final bool selected;
  final bool selecting;
  final VoidCallback? onSelect;
  final bool showDate;
  final int? viewedFrom;
  final bool swipe;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cats = ref.watch(categoryMapProvider);
    final accounts = ref.watch(accountMapProvider);
    final transfer = tx.type == TxType.transfer;
    final cat = cats[tx.categoryId];
    final sub = cats[tx.subcategoryId];
    final title = tx.description.isNotEmpty ? tx.description : transfer ? 'Transfer' : (sub ?? cat)?.name ?? 'Uncategorised';
    final where = transfer
        ? '${accounts[tx.accountId]?.name ?? ''} to ${accounts[tx.toAccountId]?.name ?? ''}'
        : [if (tx.type == TxType.refund) 'Refund', if (tx.description.isNotEmpty) (sub ?? cat)?.name, accounts[tx.accountId]?.name].nonNulls.join(' · ');
    final when = showDate ? DateFormat('d MMM').format(tx.at) : DateFormat('h:mm a').format(tx.at);

    final tile = InkWell(
      onLongPress: onSelect,
      onTap: selecting ? onSelect : () => push(context, TxDetailScreen(tx.id)),
      child: Container(
        color: selected ? context.scheme.primaryContainer.withValues(alpha: 0.5) : null,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(children: [
          if (selected)
            IconBadge(Icons.check_rounded, context.scheme.primary)
          else
            IconBadge(transfer ? Icons.swap_horiz_rounded : iconFor(cat?.icon), Color(transfer ? 0xFF5B9BF0 : cat?.color ?? 0xFF8B98B0)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.titleSmall!.copyWith(fontSize: 14.5))),
                if (tx.receipt != null) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(Icons.attach_file_rounded, size: 14, color: context.colors.muted, semanticLabel: 'Has receipt')),
                if (tx.recurringId != null) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(Icons.autorenew_rounded, size: 14, color: context.colors.muted, semanticLabel: 'Recurring')),
              ]),
              const SizedBox(height: 2),
              Text(where, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.bodySmall),
            ]),
          ),
          const SizedBox(width: 10),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(txAmount(tx, accounts, viewedFrom: viewedFrom),
                style: context.text.titleSmall!.copyWith(color: txColor(context, tx.type), fontFeatures: tabular, fontSize: 14.5)),
            const SizedBox(height: 2),
            Text(when, style: context.text.labelSmall),
          ]),
        ]),
      ),
    );
    if (!swipe || selecting) return tile;
    return _Swipe(
      key: ValueKey('swipe-${tx.id}'),
      onEdit: () => push(context, TxEditor(existing: tx)),
      onDuplicate: () => push(context, TxEditor(copyOf: tx)),
      onDelete: () => deleteWithUndo(context, ref, [tx.id]),
      child: tile,
    );
  }
}

/// Swipe left to reveal Edit, Copy and Delete. Buttons are revealed rather than
/// triggered, so a stray swipe never deletes anything.
class _Swipe extends StatefulWidget {
  const _Swipe({super.key, required this.child, required this.onEdit, required this.onDuplicate, required this.onDelete});
  final Widget child;
  final VoidCallback onEdit, onDuplicate, onDelete;
  @override
  State<_Swipe> createState() => _SwipeState();
}

class _SwipeState extends State<_Swipe> with SingleTickerProviderStateMixin {
  static const _width = 198.0;
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _button(IconData icon, String label, Color color, VoidCallback onTap) => Expanded(
        child: Material(
          color: color.withValues(alpha: 0.16),
          child: InkWell(
            onTap: () {
              _c.reverse();
              onTap();
            },
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 20, color: color),
              const SizedBox(height: 2),
              Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color)),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => GestureDetector(
        onHorizontalDragUpdate: (d) => _c.value -= d.primaryDelta! / _width,
        onHorizontalDragEnd: (d) {
          final open = (d.primaryVelocity ?? 0) < -250 || ((d.primaryVelocity ?? 0) < 250 && _c.value > 0.45);
          if (open) HapticFeedback.selectionClick();
          open ? _c.forward() : _c.reverse();
        },
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _c,
            child: widget.child,
            builder: (context, child) => Stack(children: [
              if (_c.value > 0)
                Positioned.fill(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SizedBox(
                      width: _width,
                      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        _button(Icons.edit_rounded, 'Edit', context.colors.info, widget.onEdit),
                        _button(Icons.copy_rounded, 'Copy', context.colors.income, widget.onDuplicate),
                        _button(Icons.delete_outline_rounded, 'Delete', context.colors.expense, widget.onDelete),
                      ]),
                    ),
                  ),
                ),
              Transform.translate(offset: Offset(-_width * _c.value, 0), child: ColoredBox(color: context.colors.card, child: child)),
            ]),
          ),
        ),
      );
}
