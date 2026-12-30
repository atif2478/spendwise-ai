import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/coordinator.dart';
import '../../app/pin.dart';
import '../../app/providers.dart';
import '../../core/dates.dart';
import '../../domain/models.dart';
import '../../platform/platform_services.dart';
import '../../services/backup_service.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'accounts.dart';
import 'ai_settings.dart';
import 'categories.dart';
import 'goals.dart';
import 'lock.dart';
import 'recurring.dart';
import 'transactions.dart';

final _pinSetProvider = FutureProvider.autoDispose<bool>((ref) => ref.watch(pinServiceProvider).isSet);

class _Group extends StatelessWidget {
  const _Group(this.title, this.children);
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(title), AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: children)),
      ]);
}

Widget _link(BuildContext context, IconData icon, String title, String? subtitle, VoidCallback onTap) => ListTile(
      leading: Icon(icon, color: context.colors.muted), title: Text(title), subtitle: subtitle == null ? null : Text(subtitle, style: context.text.bodySmall),
      trailing: Icon(Icons.chevron_right_rounded, color: context.colors.muted), onTap: onTap,
    );

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final set = ref.read(settingsProvider.notifier).set;
    final accounts = ref.watch(activeAccountsProvider);
    final locked = ref.watch(_pinSetProvider).value ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Profile and settings')),
      body: PageBody(children: [
        AppCard(
          onTap: () async {
            final c = TextEditingController(text: s.name);
            final name = await showDialog<String>(context: context, builder: (d) => AlertDialog(
                  title: const Text('Your name'), content: TextField(controller: c, autofocus: true, maxLength: 24, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(helperText: 'Only used for the greeting on this phone')),
                  actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Save'))]));
            if (name != null) await set('name', name);
          },
          child: Row(children: [
            CircleAvatar(radius: 24, backgroundColor: context.scheme.primaryContainer, child: s.name.isEmpty ? Icon(Icons.person_rounded, color: context.scheme.onPrimaryContainer) : Text(s.name.characters.first.toUpperCase(), style: context.text.titleLarge!.copyWith(color: context.scheme.onPrimaryContainer))),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.name.isEmpty ? 'Add your name' : s.name, style: context.text.titleMedium),
              Text('No account needed. Your data stays on this phone.', style: context.text.bodySmall),
            ])),
          ]),
        ),
        const SectionHeader('Appearance'),
        SegmentedButton<String>(
          selected: {s.theme}, onSelectionChanged: (v) => set('theme', v.first), showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'light', icon: Icon(Icons.light_mode_rounded), label: Text('Light')), ButtonSegment(value: 'dark', icon: Icon(Icons.dark_mode_rounded), label: Text('Dark')),
            ButtonSegment(value: 'system', icon: Icon(Icons.brightness_auto_rounded), label: Text('System')),
          ],
        ),
        _Group('Money', [
          _link(context, Icons.account_balance_wallet_rounded, 'Accounts', '${accounts.length} active', () => push(context, const AccountsScreen())),
          _link(context, Icons.category_rounded, 'Categories', null, () => push(context, const CategoriesScreen())),
          _link(context, Icons.autorenew_rounded, 'Recurring and subscriptions', null, () => push(context, const RecurringScreen())),
          _link(context, Icons.flag_rounded, 'Savings goals', null, () => push(context, const GoalsScreen())),
          _link(context, Icons.star_outline_rounded, 'Default account', accounts.where((a) => a.id == s.defaultAccountId).firstOrNull?.name ?? 'First in the list', () async {
            final a = await choose<Account>(context, 'Default account', accounts, label: (a) => a.name);
            if (a != null) await set('default_account', a.id);
          }),
          _link(context, Icons.calendar_view_week_rounded, 'Week starts on', const {1: 'Monday', 6: 'Saturday', 7: 'Sunday'}[s.weekStart], () async {
            final d = await choose<int>(context, 'Week starts on', const [1, 6, 7], label: (d) => const {1: 'Monday', 6: 'Saturday', 7: 'Sunday'}[d]!, selected: s.weekStart);
            if (d != null) await set('week_start', d);
          }),
        ]),
        _Group('Assistant and alerts', [
          _link(context, Icons.auto_awesome_rounded, 'AI assistant', s.aiMode.label, () => push(context, const AiSettingsScreen())),
          _link(context, Icons.notifications_rounded, 'Notifications and reminders', null, () => push(context, const NotificationSettingsScreen())),
        ]),
        _Group('Privacy and data', [
          SwitchListTile(
            secondary: Icon(Icons.lock_rounded, color: context.colors.muted), title: const Text('App lock'), subtitle: Text('Ask for a PIN when the app opens', style: context.text.bodySmall), value: locked,
            onChanged: (on) async {
              if (on) {
                await push<bool>(context, const SetPinScreen());
              } else {
                await ref.read(pinServiceProvider).remove();
              }
              ref.invalidate(_pinSetProvider);
            },
          ),
          _link(context, Icons.backup_rounded, 'Backup, restore and export', s.lastBackup == null ? 'No backup yet' : 'Last backup ${friendlyDay(fromStamp(s.lastBackup!), ref.watch(clockProvider)()).toLowerCase()}', () => push(context, const BackupScreen())),
          ListTile(
            leading: Icon(Icons.delete_forever_rounded, color: context.scheme.error), title: Text('Erase all data', style: TextStyle(color: context.scheme.error)),
            onTap: () async {
              if (!await confirm(context, 'Erase everything?', 'All transactions, budgets, goals, conversations and settings will be deleted from this phone. Make a backup first if you may want them back.', action: 'Continue')) return;
              if (!context.mounted || !await confirm(context, 'This can\'t be undone', 'Erase all data now?', action: 'Erase')) return;
              if (!context.mounted) return;
              if (await attempt(context, ref.read(coordinatorProvider).eraseEverything) && context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
            },
          ),
        ]),
        const SizedBox(height: 22),
        Center(child: TextButton(onPressed: () => showLicensePage(context: context, applicationName: 'SpendWise AI', applicationVersion: '1.0.0'), child: const Text('SpendWise AI 1.0.0 · Licences'))),
      ]),
    );
  }
}

class NotificationSettingsScreen extends ConsumerWidget {
  const NotificationSettingsScreen({super.key});

  /// Asks the system for permission when something is switched on.
  Future<void> _set(BuildContext context, WidgetRef ref, String key, bool on) async {
    if (on && !await ref.read(platformProvider).notifier.requestPermission()) {
      if (context.mounted) toast(context, 'Notifications are blocked. Allow them for SpendWise in your phone\'s settings.');
    }
    await ref.read(settingsProvider.notifier).set(key, on);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final reminders = ref.watch(remindersProvider).value ?? const [];
    Widget toggle(String title, String sub, bool v, String key) =>
        SwitchListTile(title: Text(title), subtitle: Text(sub, style: context.text.bodySmall), value: v, onChanged: (on) => _set(context, ref, key, on));
    final at = TimeOfDay(hour: s.dailyReminderAt ~/ 60, minute: s.dailyReminderAt % 60);
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: PageBody(children: [
        AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [
          toggle('Budget alerts', 'When you reach the levels set on each budget', s.notifyBudgets, 'notify_budgets'),
          toggle('Upcoming payments', 'Before bills and other scheduled payments', s.notifyPayments, 'notify_payments'),
          toggle('Upcoming subscriptions', 'Before a subscription renews', s.notifySubscriptions, 'notify_subscriptions'),
          toggle('Daily reminder', 'A nudge to record the day\'s spending', s.dailyReminder, 'daily_reminder'),
          if (s.dailyReminder)
            ListTile(title: const Text('Time'), trailing: Text(at.format(context), style: context.text.titleSmall), onTap: () async {
              final t = await showTimePicker(context: context, initialTime: at);
              if (t != null) await ref.read(settingsProvider.notifier).set('daily_reminder_at', t.hour * 60 + t.minute);
            }),
        ])),
        SectionHeader('Your reminders', action: 'Add', onAction: () => showSheet<void>(context, const _ReminderForm())),
        if (reminders.isEmpty)
          Text('For example, "Pay the committee" on the 5th of every month.', style: context.text.bodySmall)
        else
          AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [
            for (final r in reminders)
              ListTile(
                title: Text(r.title),
                subtitle: Text('${DateFormat('d MMM yyyy, h:mm a').format(r.at)}${r.repeat == 'none' ? '' : ', repeats ${r.repeat}'}', style: context.text.bodySmall),
                trailing: IconButton(tooltip: 'Delete reminder', icon: const Icon(Icons.close_rounded), onPressed: () => ref.read(servicesProvider).reminders.delete(r.id)),
              ),
          ])),
        Padding(padding: const EdgeInsets.fromLTRB(4, 14, 4, 0), child: Text('To save battery, your phone may deliver reminders a few minutes late.', style: context.text.bodySmall)),
      ]),
    );
  }
}

class _ReminderForm extends ConsumerStatefulWidget {
  const _ReminderForm();
  @override
  ConsumerState<_ReminderForm> createState() => _ReminderFormState();
}

class _ReminderFormState extends ConsumerState<_ReminderForm> {
  final _title = TextEditingController();
  late DateTime _at = () {
    final d = addDays(ref.read(clockProvider)(), 1);
    return DateTime(d.year, d.month, d.day, 10);
  }();
  NoticeRepeat _repeat = NoticeRepeat.none;
  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await ref.read(platformProvider).notifier.requestPermission();
    if (!mounted) return;
    if (_repeat == NoticeRepeat.none && !_at.isAfter(ref.read(clockProvider)())) return toast(context, 'Choose a time in the future.');
    if (await attempt(context, () => ref.read(servicesProvider).reminders.save(Reminder(title: _title.text.trim(), at: _at, repeat: _repeat.name))) && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => FormSheet(title: 'New reminder', onSave: _save, children: [
        TextField(controller: _title, autofocus: true, maxLength: 80, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Remind me to', counterText: '')),
        Row(children: [
          Expanded(flex: 3, child: PickerField(label: 'Date', value: DateFormat('d MMM yyyy').format(_at), onTap: () async {
            final d = await showDatePicker(context: context, initialDate: _at, firstDate: ref.read(clockProvider)(), lastDate: DateTime(2100));
            if (d != null) setState(() => _at = DateTime(d.year, d.month, d.day, _at.hour, _at.minute));
          })),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: PickerField(label: 'Time', value: DateFormat('h:mm a').format(_at), onTap: () async {
            final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_at));
            if (t != null) setState(() => _at = DateTime(_at.year, _at.month, _at.day, t.hour, t.minute));
          })),
        ]),
        Wrap(spacing: 8, children: [
          for (final r in NoticeRepeat.values) ChoiceChip(label: Text(r == NoticeRepeat.none ? 'Once' : '${r.name[0].toUpperCase()}${r.name.substring(1)}'), selected: r == _repeat, onSelected: (_) => setState(() => _repeat = r)),
        ]),
      ]);
}

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key});
  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  late Future<List<LocalBackup>> _local = ref.read(platformProvider).files.listLocal();
  bool _busy = false;

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    await attempt(context, task);
    if (mounted) setState(() { _busy = false; _local = ref.read(platformProvider).files.listLocal(); });
  }

  Future<void> _restore(Future<String?> Function() load) => _run(() async {
        final json = await load();
        if (json == null || !mounted) return;
        final info = BackupService(ref.read(servicesProvider).db).inspect(json);
        final made = info.createdAt.isEmpty ? '' : ' made on ${DateFormat('d MMM yyyy, h:mm a').format(fromStamp(info.createdAt))}';
        if (!await confirm(context, 'Replace your current data?', 'This backup$made has ${info.transactions} transactions, ${info.accounts} accounts and ${info.receipts} receipt photos. It replaces everything now on this phone.', action: 'Restore')) return;
        await ref.read(coordinatorProvider).restoreBackup(json);
        if (mounted) toast(context, 'Backup restored');
      });

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Backup and export'), bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(3), child: LinearProgressIndicator(minHeight: 3)) : null),
      body: PageBody(children: [
        AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Complete backup', style: context.text.titleMedium),
          const SizedBox(height: 4),
          Text('One file with your transactions, accounts, categories, budgets, goals, schedules, receipts, conversations and settings. It isn\'t encrypted, so keep it somewhere private.', style: context.text.bodySmall!.copyWith(height: 1.45)),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _busy ? null : () => _run(() async {
                  final json = await ref.read(coordinatorProvider).buildBackup();
                  final now = ref.read(clockProvider)();
                  await ref.read(platformProvider).files.share('spendwise-backup-${toDay(now)}.json', utf8.encode(json), 'application/json');
                  await ref.read(settingsProvider.notifier).set('last_backup', toStamp(now));
                }),
            icon: const Icon(Icons.ios_share_rounded, size: 20), label: const Text('Create and share backup'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(onPressed: _busy ? null : () => _restore(ref.read(platformProvider).files.openBackup), icon: const Icon(Icons.restore_rounded, size: 20), label: const Text('Restore from a file')),
        ])),
        const SectionHeader('Automatic backups on this phone'),
        AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, children: [
            for (final (k, l) in const [('off', 'Off'), ('daily', 'Daily'), ('weekly', 'Weekly'), ('monthly', 'Monthly')])
              ChoiceChip(label: Text(l), selected: s.backupEvery == k, onSelected: (_) => ref.read(settingsProvider.notifier).set('backup_every', k)),
          ]),
          const SizedBox(height: 8),
          Text('Made when you open the app; the latest five are kept. They are lost if you uninstall, so share one somewhere safe now and then.', style: context.text.bodySmall!.copyWith(height: 1.45)),
          FutureBuilder(future: _local, builder: (context, snap) => Column(children: [
                for (final b in snap.data ?? const <LocalBackup>[])
                  ListTile(
                    contentPadding: EdgeInsets.zero, title: Text(DateFormat('d MMM yyyy, h:mm a').format(b.modified)), subtitle: Text('${(b.bytes / 1024).ceil()} KB', style: context.text.bodySmall),
                    trailing: TextButton(onPressed: _busy ? null : () => _restore(() => ref.read(platformProvider).files.readLocal(b.name)), child: const Text('Restore')),
                  ),
              ])),
          Align(alignment: AlignmentDirectional.centerStart, child: TextButton(onPressed: _busy ? null : () => _run(() async => ref.read(coordinatorProvider).saveBackup()), child: const Text('Back up on this phone now'))),
        ])),
        const SectionHeader('Export'),
        AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [
          _link(context, Icons.table_chart_rounded, 'All transactions as CSV', 'Opens in Excel or Google Sheets', () => exportCsv(context, ref, TxFilter())),
          _link(context, Icons.picture_as_pdf_rounded, 'PDF report', 'Choose a period in Analytics, then tap Export', () {
            Navigator.of(context).popUntil((r) => r.isFirst);
            ref.read(tabProvider.notifier).go(3);
          }),
        ])),
      ]),
    );
  }
}
