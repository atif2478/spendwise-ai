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
import 'categories.dart';
import 'tx_detail.dart';

/// Add, edit or copy a transaction.
class TxEditor extends ConsumerStatefulWidget {
  const TxEditor({super.key, this.existing, this.copyOf, this.type = TxType.expense, this.accountId, this.date});
  final Tx? existing;
  final Tx? copyOf;
  final TxType type;
  final int? accountId;
  final DateTime? date;
  @override
  ConsumerState<TxEditor> createState() => _TxEditorState();
}

class _TxEditorState extends ConsumerState<TxEditor> {
  late TxType _type;
  late DateTime _at;
  int? _account, _toAccount, _category, _sub;
  String? _method, _receipt;
  late List<String> _tags;
  Frequency? _repeat;
  bool _more = false, _saving = false;
  final _amount = TextEditingController(), _toAmount = TextEditingController(), _description = TextEditingController();
  final _notes = TextEditingController(), _location = TextEditingController(), _tag = TextEditingController();

  @override
  void initState() {
    super.initState();
    final t = widget.existing ?? widget.copyOf;
    final now = ref.read(clockProvider)();
    _type = t?.type ?? widget.type;
    _at = widget.existing?.at ?? (widget.date == null ? now : DateTime(widget.date!.year, widget.date!.month, widget.date!.day, now.hour, now.minute));
    final accounts = ref.read(activeAccountsProvider);
    final preferred = ref.read(settingsProvider).defaultAccountId;
    _account = t?.accountId ?? widget.accountId ?? (accounts.any((a) => a.id == preferred) ? preferred : accounts.firstOrNull?.id);
    _toAccount = t?.toAccountId;
    _category = t?.categoryId;
    _sub = t?.subcategoryId;
    _method = t?.paymentMethod;
    // A copy gets its own details but not the original's receipt photo.
    _receipt = widget.existing?.receipt;
    _tags = [...?t?.tags];
    if (t != null) {
      _amount.text = editableAmount(t.amountMinor);
      if (t.toAmountMinor != null) _toAmount.text = editableAmount(t.toAmountMinor!);
      _description.text = t.description;
      _notes.text = t.notes;
      _location.text = t.location ?? '';
      _more = t.notes.isNotEmpty || t.location != null || t.tags.isNotEmpty || _receipt != null || t.paymentMethod != null;
    }
  }

  @override
  void dispose() {
    for (final c in [_amount, _toAmount, _description, _notes, _location, _tag]) {
      c.dispose();
    }
    super.dispose();
  }

  CategoryKind get _kind => _type == TxType.income ? CategoryKind.income : CategoryKind.expense;

  Future<void> _save() async {
    if (_saving) return;
    final amount = parseAmount(_amount.text);
    if (amount == null) return toast(context, 'Enter an amount greater than zero.');
    if (_account == null) return toast(context, 'Choose an account.');
    if (_type == TxType.transfer && _toAccount == null) return toast(context, 'Choose the account to transfer to.');
    if (_type != TxType.transfer && _category == null) return toast(context, 'Choose a category.');
    if (_tag.text.trim().isNotEmpty) _addTag(_tag.text);
    final old = widget.existing;
    final t = Tx(
      id: old?.id ?? 0, type: _type, amountMinor: amount, accountId: _account!, toAccountId: _type == TxType.transfer ? _toAccount : null,
      toAmountMinor: _crossCurrency ? parseAmount(_toAmount.text) : null,
      categoryId: _category, subcategoryId: _sub, at: _at, description: _description.text.trim(), notes: _notes.text.trim(),
      paymentMethod: _method, tags: _tags, receipt: _receipt, location: _location.text.trim().isEmpty ? null : _location.text.trim(),
      recurringId: old?.recurringId, occurrence: old?.occurrence,
    );
    setState(() => _saving = true);
    final s = ref.read(servicesProvider);
    if (old == null && (await s.transactions.likelyDuplicates(t)).isNotEmpty) {
      if (!mounted) return;
      final go = await confirm(context, 'Record this again?', 'You already recorded ${formatMoney(amount, currency: _currency(_account))} in the same category and account on this day.',
          action: 'Record anyway', danger: false);
      if (!go) return setState(() => _saving = false);
    }
    if (!mounted) return;
    final ok = await attempt(context, () async {
      if (_repeat != null && old == null) {
        final rule = RecurringRule(
          name: t.description.isNotEmpty ? t.description : _type == TxType.transfer ? 'Transfer' : ref.read(categoryMapProvider)[_category]?.name ?? 'Payment',
          type: _type, amountMinor: amount, accountId: _account!, toAccountId: t.toAccountId, categoryId: _category, frequency: _repeat!, start: _at, nextIndex: 1,
        );
        final id = await s.recurringRules.save(rule);
        await s.transactions.save(Tx.fromRow({...t.toRow(), 'id': 0, 'recurring_id': id, 'occurrence': 0}));
      } else {
        await s.transactions.save(t);
      }
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      HapticFeedback.lightImpact();
      toast(context, old == null ? '${_type.label} saved' : 'Changes saved');
      Navigator.pop(context);
    }
  }

  void _addTag(String raw) {
    final tag = raw.trim().replaceAll(',', ' ').replaceAll('#', '').toLowerCase();
    setState(() {
      if (tag.isNotEmpty && !_tags.contains(tag)) _tags.add(tag);
      _tag.clear();
    });
  }

  String _currency(int? account) => ref.read(accountMapProvider)[account]?.currency ?? kDefaultCurrency;
  bool get _crossCurrency => _type == TxType.transfer && _toAccount != null && _currency(_account) != _currency(_toAccount);

  Future<void> _pickAccount(bool to) async {
    final accounts = ref.read(activeAccountsProvider);
    final a = await choose<Account>(context, to ? 'To account' : 'Account', accounts,
        label: (a) => a.name, subtitle: (a) => formatMoney(a.balanceMinor, currency: a.currency),
        leading: (a) => IconBadge(iconFor(a.icon), Color(a.color), size: 38));
    if (a != null) setState(() => to ? _toAccount = a.id : _account = a.id);
  }

  Future<void> _pickDate() async {
    final now = ref.read(clockProvider)();
    final d = await showDatePicker(context: context, initialDate: _at.isAfter(now) ? now : _at, firstDate: DateTime(2000), lastDate: now);
    if (d != null) setState(() => _at = DateTime(d.year, d.month, d.day, _at.hour, _at.minute));
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_at));
    if (t != null) setState(() => _at = DateTime(_at.year, _at.month, _at.day, t.hour, t.minute));
  }

  Future<void> _addReceipt() async {
    final camera = await choose<bool>(context, 'Receipt photo', const [true, false],
        label: (c) => c ? 'Take a photo' : 'Choose from gallery',
        leading: (c) => Icon(c ? Icons.photo_camera_rounded : Icons.photo_library_rounded));
    if (camera == null || !mounted) return;
    await attempt(context, () async {
      final name = await ref.read(platformProvider).receipts.pick(camera: camera);
      if (name != null && mounted) setState(() => _receipt = name);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cats = ref.watch(categoriesProvider).value ?? const [];
    final accounts = ref.watch(accountMapProvider);
    final transfer = _type == TxType.transfer;
    final main = cats.where((c) => c.kind == _kind && c.parentId == null && (!c.archived || c.id == _category)).toList();
    // "Other" belongs at the end, after any newer categories.
    main.addAll([for (final c in [...main]) if (c.name == 'Other' && main.remove(c)) c]);
    final subs = cats.where((c) => c.parentId != null && c.parentId == _category && (!c.archived || c.id == _sub)).toList();
    final now = ref.watch(clockProvider)();
    final color = txColor(_type);

    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: Text(widget.existing != null ? 'Edit ${_type.label.toLowerCase()}' : switch (_type) { TxType.transfer => 'Transfer money', _ => 'Add ${_type.label.toLowerCase()}' }),
      ),
      body: PageBody(children: [
        SegmentedButton<TxType>(
          showSelectedIcon: false,
          segments: [for (final t in TxType.values) ButtonSegment(value: t, label: FittedBox(child: Text(t.label)))],
          selected: {_type},
          onSelectionChanged: (s) => setState(() {
            final before = _kind;
            _type = s.first;
            if (before != _kind) _category = _sub = null;
          }),
        ),
        if (transfer)
          Padding(
            padding: const EdgeInsets.only(top: 10, left: 4, right: 4),
            child: Text('Moves money between your own accounts, such as cash to bank. It isn\'t counted as income or spending.', style: context.text.bodySmall),
          ),
        const SizedBox(height: 18),
        TextField(
          controller: _amount,
          autofocus: widget.existing == null && widget.copyOf == null,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), LengthLimitingTextInputFormatter(15)],
          textAlign: TextAlign.center,
          style: context.text.headlineMedium!.copyWith(fontSize: 38, color: color),
          decoration: InputDecoration(
            hintText: '0', labelText: 'Amount in ${_currency(_account)}', floatingLabelAlignment: FloatingLabelAlignment.center,
            floatingLabelBehavior: FloatingLabelBehavior.always,
            hintStyle: context.text.headlineMedium!.copyWith(fontSize: 38, color: context.colors.muted.withValues(alpha: 0.5)),
          ),
        ),
        const SizedBox(height: 18),
        if (!transfer) ...[
          Text('Category', style: context.text.titleSmall),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in main)
              ChoiceChip(
                avatar: Icon(iconFor(c.icon), size: 17, color: Color(c.color)),
                label: Text(c.name), selected: c.id == _category,
                onSelected: (_) => setState(() {
                  _category = c.id;
                  _sub = null;
                }),
              ),
            ActionChip(
              avatar: const Icon(Icons.add_rounded, size: 17), label: const Text('New'),
              onPressed: () async {
                final id = await showSheet<int>(context, CategoryForm(kind: _kind));
                if (id != null) setState(() => _category = id);
              },
            ),
          ]),
          if (subs.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text('Subcategory (optional)', style: context.text.bodySmall),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final c in subs)
                ChoiceChip(label: Text(c.name), selected: c.id == _sub, onSelected: (on) => setState(() => _sub = on ? c.id : null)),
            ]),
          ],
          const SizedBox(height: 18),
        ],
        PickerField(
          label: transfer ? 'From' : _type == TxType.income || _type == TxType.refund ? 'Into account' : 'Paid from',
          value: accounts[_account]?.name, onTap: () => _pickAccount(false),
          leading: accounts[_account] == null ? null : IconBadge(iconFor(accounts[_account]!.icon), Color(accounts[_account]!.color), size: 32),
        ),
        if (transfer) ...[
          const SizedBox(height: 12),
          PickerField(
            label: 'To', value: accounts[_toAccount]?.name, onTap: () => _pickAccount(true),
            leading: accounts[_toAccount] == null ? null : IconBadge(iconFor(accounts[_toAccount]!.icon), Color(accounts[_toAccount]!.color), size: 32),
          ),
          if (_crossCurrency) ...[
            const SizedBox(height: 12),
            AmountField(controller: _toAmount, label: 'Amount received (optional)', currency: _currency(_toAccount)),
            Padding(padding: const EdgeInsets.only(top: 6, left: 4), child: Text('Left empty, it is worked out from your saved exchange rates.', style: context.text.bodySmall)),
          ],
        ],
        const SizedBox(height: 12),
        Row(children: [
          Expanded(flex: 3, child: PickerField(label: 'Date', value: friendlyDay(_at, now), onTap: _pickDate)),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: PickerField(label: 'Time', value: DateFormat('h:mm a').format(_at), onTap: _pickTime)),
        ]),
        const SizedBox(height: 12),
        TextField(controller: _description, maxLength: 100, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Description', counterText: '')),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () => setState(() => _more = !_more),
            icon: Icon(_more ? Icons.expand_less_rounded : Icons.expand_more_rounded),
            label: Text(_more ? 'Fewer details' : 'Receipt, tags, notes and more'),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut, alignment: Alignment.topCenter,
          child: !_more
              ? const SizedBox(width: double.infinity)
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (_receipt == null)
                    OutlinedButton.icon(onPressed: _addReceipt, icon: const Icon(Icons.add_a_photo_rounded, size: 20), label: const Text('Add receipt photo'))
                  else
                    AppCard(
                      padding: const EdgeInsets.all(10),
                      child: Row(children: [
                        ReceiptThumb(_receipt!),
                        const SizedBox(width: 8),
                        TextButton(onPressed: _addReceipt, child: const Text('Replace')),
                        TextButton(onPressed: () => setState(() => _receipt = null), child: Text('Remove', style: TextStyle(color: context.scheme.error))),
                      ]),
                    ),
                  const SizedBox(height: 12),
                  PickerField(
                    label: 'Payment method', value: _method, onClear: () => setState(() => _method = null),
                    onTap: () async {
                      final m = await choose<String>(context, 'Payment method', kPaymentMethods, label: (m) => m, selected: _method);
                      if (m != null) setState(() => _method = m);
                    },
                  ),
                  if (widget.existing == null) ...[
                    const SizedBox(height: 12),
                    PickerField(
                      label: 'Repeats', value: _repeat?.label, onClear: () => setState(() => _repeat = null),
                      onTap: () async {
                        final f = await choose<Frequency>(context, 'Repeats', Frequency.values, label: (f) => f.label, selected: _repeat);
                        if (f != null) setState(() => _repeat = f);
                      },
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: _tag, onSubmitted: _addTag, textInputAction: TextInputAction.done,
                    decoration: InputDecoration(labelText: 'Add a tag', suffixIcon: IconButton(tooltip: 'Add tag', icon: const Icon(Icons.add_rounded), onPressed: () => _addTag(_tag.text))),
                  ),
                  if (_tags.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(spacing: 8, children: [for (final t in _tags) InputChip(label: Text('#$t'), onDeleted: () => setState(() => _tags.remove(t)))]),
                    ),
                  const SizedBox(height: 12),
                  TextField(controller: _location, decoration: const InputDecoration(labelText: 'Place')),
                  const SizedBox(height: 12),
                  TextField(controller: _notes, minLines: 2, maxLines: 5, decoration: const InputDecoration(labelText: 'Notes', alignLabelWithHint: true)),
                ]),
        ),
        const SizedBox(height: 20),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 12 + MediaQuery.viewInsetsOf(context).bottom),
          child: Align(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 648),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(onPressed: _saving ? null : _save, child: Text(widget.existing != null ? 'Save changes' : 'Save ${_type.label.toLowerCase()}')),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Color txColor(TxType t) => switch (t) {
        TxType.expense => context.colors.expense,
        TxType.income || TxType.refund => context.colors.income,
        TxType.transfer => context.colors.info,
      };
}
