import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import 'transactions.dart';
import 'tx_editor.dart';

class AccountForm extends ConsumerStatefulWidget {
  const AccountForm({super.key, this.existing});
  final Account? existing;
  @override
  ConsumerState<AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends ConsumerState<AccountForm> {
  late final e = widget.existing;
  late final _name = TextEditingController(text: e?.name);
  late final _opening = TextEditingController(text: e == null ? '' : editableAmount(e!.openingMinor.abs()));
  late final _rate = TextEditingController(text: e == null || e!.rate == 1 ? '' : '${e!.rate}');
  late AccountType _type = e?.type ?? AccountType.cash;
  late String _currency = e?.currency ?? kDefaultCurrency;
  late String _icon = e?.icon ?? 'cash';
  late int _color = e?.color ?? kPalette[0];
  late bool _owed = (e?.openingMinor ?? 0) < 0;

  static const _suggestions = [
    ('Savings Account', AccountType.savings, 0xFFEDA100), ('JazzCash', AccountType.wallet, 0xFFE34948),
    ('Easypaisa', AccountType.wallet, 0xFF6B9E3F), ('Credit Card', AccountType.card, 0xFF7A6FE0), ('Other Wallet', AccountType.wallet, 0xFF2F9FB5),
  ];

  @override
  void dispose() {
    _name.dispose();
    _opening.dispose();
    _rate.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final rate = _currency == kDefaultCurrency ? 1.0 : double.tryParse(_rate.text) ?? 0;
    final opening = parseAmount(_opening.text) ?? 0;
    final ok = await attempt(context, () => ref.read(servicesProvider).accounts.save(Account(
        id: e?.id ?? 0, name: _name.text, type: _type, currency: _currency, rate: rate, openingMinor: _owed ? -opening : opening, icon: _icon, color: _color, archived: e?.archived ?? false)));
    if (ok && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final used = ref.watch(activeAccountsProvider).map((a) => a.name.toLowerCase()).toSet();
    return FormSheet(
      title: e == null ? 'New account' : 'Edit account', onSave: _save,
      children: [
        if (e == null)
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final (name, type, color) in _suggestions)
              if (!used.contains(name.toLowerCase()))
                ActionChip(label: Text(name), onPressed: () => setState(() { _name.text = name; _type = type; _icon = type.icon; _color = color; })),
          ]),
        TextField(controller: _name, maxLength: 30, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Name', counterText: '')),
        PickerField(label: 'Type', value: _type.label, onTap: () async {
          final t = await choose<AccountType>(context, 'Type', AccountType.values, label: (t) => t.label, leading: (t) => Icon(iconFor(t.icon)), selected: _type);
          if (t != null) setState(() { _type = t; _icon = t.icon; });
        }),
        PickerField(label: 'Currency', value: _currency, onTap: () async {
          final c = await choose<String>(context, 'Currency', kCurrencies, label: (c) => c, selected: _currency);
          if (c != null) setState(() => _currency = c);
        }),
        if (_currency != kDefaultCurrency)
          TextField(
            controller: _rate, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
            decoration: InputDecoration(labelText: 'Rupees for 1 $_currency', helperText: 'You set this rate; update it here when it changes. Past transactions keep the old one.', helperMaxLines: 2),
          ),
        AmountField(controller: _opening, label: 'Opening balance', currency: _currency),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _owed, onChanged: (v) => setState(() => _owed = v), title: const Text('This is money I owe'), subtitle: const Text('For example a credit card balance')),
        LookPicker(icon: _icon, color: _color, onIcon: (v) => setState(() => _icon = v), onColor: (v) => setState(() => _color = v)),
      ],
    );
  }
}

class AccountsScreen extends ConsumerWidget {
  const AccountsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(accountsProvider).value ?? const [];
    final setAside = (ref.watch(goalsProvider).value ?? const []).fold<int>(0, (a, g) => a + g.savedMinor);
    final archived = all.where((a) => a.archived).toList();
    Widget row(Account a) => ListTile(
          leading: IconBadge(iconFor(a.icon), Color(a.color)),
          title: Text(a.name, style: context.text.titleSmall),
          subtitle: Text(a.type.label, style: context.text.bodySmall),
          trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(formatMoney(a.balanceMinor, currency: a.currency), style: context.text.titleSmall!.copyWith(fontFeatures: tabular, color: a.balanceMinor < 0 ? context.colors.expense : null)),
            if (a.currency != kDefaultCurrency) Text(formatMoney(a.baseBalanceMinor), style: context.text.labelSmall),
          ]),
          onTap: () => push(context, AccountDetailScreen(a.id)),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('Accounts'), actions: [
        IconButton(tooltip: 'Transfer money', icon: const Icon(Icons.swap_horiz_rounded), onPressed: () => push(context, const TxEditor(type: TxType.transfer))),
      ]),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => showSheet<void>(context, const AccountForm()), icon: const Icon(Icons.add_rounded), label: const Text('Account')),
      body: PageBody(bottom: 96, children: [
        AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Total balance', style: context.text.bodySmall),
          const SizedBox(height: 4),
          AnimatedMoney(ref.watch(balanceProvider), style: context.text.headlineMedium),
          if (setAside > 0) Padding(padding: const EdgeInsets.only(top: 4), child: Text('${formatMoney(setAside)} of this is set aside for goals', style: context.text.bodySmall)),
        ])),
        const SizedBox(height: 14),
        AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [for (final a in all.where((a) => !a.archived)) row(a)])),
        if (archived.isNotEmpty) ...[
          const SectionHeader('Archived'),
          AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [for (final a in archived) row(a)])),
        ],
      ]),
    );
  }
}

class AccountDetailScreen extends ConsumerWidget {
  const AccountDetailScreen(this.id, {super.key});
  final int id;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = ref.watch(accountMapProvider)[id];
    if (a == null) return const Scaffold(body: SizedBox());
    return Scaffold(
      appBar: AppBar(title: Text(a.name), actions: [
        IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_rounded), onPressed: () => showSheet<void>(context, AccountForm(existing: a))),
        IconButton(
          tooltip: a.archived ? 'Restore' : 'Archive', icon: Icon(a.archived ? Icons.unarchive_rounded : Icons.archive_outlined),
          onPressed: () async {
            if (!a.archived && !await confirm(context, 'Archive ${a.name}?', 'It leaves your total balance and account lists. Its history stays, and you can restore it at any time.', action: 'Archive', danger: false)) return;
            if (context.mounted) await attempt(context, () => ref.read(servicesProvider).accounts.setArchived(id, !a.archived));
          },
        ),
      ]),
      floatingActionButton: a.archived ? null : FloatingActionButton(tooltip: 'Add to this account', onPressed: () => push(context, TxEditor(accountId: id)), child: const Icon(Icons.add_rounded)),
      body: TxList(
        filter: TxFilter(accountIds: {id}), viewedFrom: id, bottom: 96,
        header: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: AppCard(child: Row(children: [
            IconBadge(iconFor(a.icon), Color(a.color), size: 52),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Balance', style: context.text.bodySmall),
              FittedBox(child: Text(formatMoney(a.balanceMinor, currency: a.currency), style: context.text.headlineSmall)),
              Text('Opened with ${formatMoney(a.openingMinor, currency: a.currency)}', style: context.text.bodySmall),
            ])),
          ])),
        ),
        empty: const EmptyState(icon: Icons.receipt_long_rounded, title: 'No activity yet', body: 'Transactions for this account will appear here.'),
      ),
    );
  }
}
