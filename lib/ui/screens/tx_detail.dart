import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import '../widgets/tx_tile.dart';
import 'tx_editor.dart';

final _txProvider = FutureProvider.autoDispose.family<Tx?, int>((ref, id) {
  ref.watch(revisionProvider);
  return ref.watch(servicesProvider).transactions.byId(id);
});

class TxDetailScreen extends ConsumerWidget {
  const TxDetailScreen(this.id, {super.key});
  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(_txProvider(id));
    final t = value.value;
    final accounts = ref.watch(accountMapProvider);
    final cats = ref.watch(categoryMapProvider);
    final cat = cats[t?.categoryId];
    return Scaffold(
      appBar: AppBar(title: Text(t?.type.label ?? 'Transaction'), actions: [
        if (t != null) ...[
          IconButton(tooltip: 'Copy', icon: const Icon(Icons.copy_rounded), onPressed: () => push(context, TxEditor(copyOf: t))),
          IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_rounded), onPressed: () => push(context, TxEditor(existing: t))),
          IconButton(
            tooltip: 'Delete', icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () async {
              final nav = Navigator.of(context);
              await deleteWithUndo(context, ref, [t.id]);
              nav.pop();
            },
          ),
        ],
      ]),
      body: t == null
          ? (value.isLoading ? const Padding(padding: EdgeInsets.all(16), child: Skeleton(height: 200)) : const EmptyState(icon: Icons.search_off_rounded, title: 'Not found', body: 'This transaction has been deleted.'))
          : PageBody(children: [
              const SizedBox(height: 12),
              Center(child: IconBadge(t.type == TxType.transfer ? Icons.swap_horiz_rounded : iconFor(cat?.icon), Color(cat?.color ?? 0xFF5B9BF0), size: 64)),
              const SizedBox(height: 14),
              Center(child: Text(txAmount(t, accounts), style: context.text.headlineMedium!.copyWith(color: txColor(context, t.type)))),
              if (t.description.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(t.description, textAlign: TextAlign.center, style: context.text.titleMedium)),
              const SizedBox(height: 22),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Column(children: [
                  for (final (k, v) in [
                    ('Date', DateFormat('EEEE, d MMMM yyyy').format(t.at)),
                    ('Time', DateFormat('h:mm a').format(t.at)),
                    if (t.type == TxType.transfer) ('From', accounts[t.accountId]?.name ?? '') else ('Account', accounts[t.accountId]?.name ?? ''),
                    if (t.type == TxType.transfer) ('To', accounts[t.toAccountId]?.name ?? ''),
                    if (t.type == TxType.transfer && accounts[t.toAccountId]?.currency != accounts[t.accountId]?.currency)
                      ('Received', formatMoney(t.toAmountMinor ?? 0, currency: accounts[t.toAccountId]?.currency ?? kDefaultCurrency)),
                    if (cat != null) ('Category', [cat.name, cats[t.subcategoryId]?.name].nonNulls.join(' / ')),
                    if (t.amountMinor != t.baseMinor) ('In rupees', formatMoney(t.baseMinor)),
                    if (t.paymentMethod != null) ('Payment method', t.paymentMethod!),
                    if (t.location != null) ('Place', t.location!),
                    if (t.recurringId != null) ('Created by', 'Recurring schedule'),
                  ])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        SizedBox(width: 120, child: Text(k, style: context.text.bodyMedium!.copyWith(color: context.colors.muted))),
                        Expanded(child: Text(v, textAlign: TextAlign.end, style: context.text.titleSmall)),
                      ]),
                    ),
                ]),
              ),
              if (t.tags.isNotEmpty) ...[
                const SizedBox(height: 14),
                Wrap(spacing: 8, children: [for (final x in t.tags) Chip(label: Text('#$x'))]),
              ],
              if (t.notes.isNotEmpty) ...[
                const SizedBox(height: 14),
                AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('Notes', style: context.text.bodySmall), const SizedBox(height: 4), SelectableText(t.notes)])),
              ],
              if (t.receipt != null) ...[
                const SectionHeader('Receipt'),
                ReceiptThumb(t.receipt!, height: 240),
              ],
            ]),
    );
  }
}

/// Loads the photo only when shown. Tap for a full-screen, zoomable view.
class ReceiptThumb extends ConsumerWidget {
  const ReceiptThumb(this.name, {super.key, this.height = 76});
  final String name;
  final double height;
  @override
  Widget build(BuildContext context, WidgetRef ref) => AsyncBuilder(
        ref.watch(receiptProvider(name)),
        loadingHeight: height,
        builder: (bytes) => bytes == null
            ? SizedBox(height: height, child: Center(child: Text('Photo not found', style: context.text.bodySmall)))
            : Semantics(
                button: true, label: 'Receipt photo, open full screen',
                child: InkWell(
                  onTap: () => push(context, Scaffold(
                    backgroundColor: Colors.black,
                    appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, title: const Text('Receipt', style: TextStyle(color: Colors.white))),
                    body: Center(child: InteractiveViewer(maxScale: 5, child: Image.memory(bytes))),
                  )),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.memory(bytes, height: height, fit: BoxFit.cover, gaplessPlayback: true,
                        cacheHeight: (height * MediaQuery.devicePixelRatioOf(context)).round()),
                  ),
                ),
              ),
      );
}
