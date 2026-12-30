import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/coordinator.dart';
import '../../app/providers.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';

/// One screen: opening balances are what make the first balance correct.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});
  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  static const _options = [
    ('Cash', AccountType.cash, 'cash', 0xFF1BAF7A), ('Bank Account', AccountType.bank, 'bank', 0xFF3987E5), ('Savings Account', AccountType.savings, 'savings', 0xFFEDA100),
    ('JazzCash', AccountType.wallet, 'phone', 0xFFE34948), ('Easypaisa', AccountType.wallet, 'phone', 0xFF6B9E3F),
  ];
  final _on = {'Cash', 'Bank Account'};
  final _amounts = {for (final o in _options) o.$1: TextEditingController()};
  bool _busy = false;

  @override
  void dispose() {
    for (final c in _amounts.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _busy = true);
    final ok = await attempt(context, () async {
      final repo = ref.read(servicesProvider).accounts;
      final existing = {for (final a in await repo.all(includeArchived: true)) a.name: a};
      for (final (name, type, icon, color) in _options) {
        final a = existing[name];
        if (!_on.contains(name)) continue;
        await repo.save(Account(id: a?.id ?? 0, name: name, type: type, icon: icon, color: color, openingMinor: parseAmount(_amounts[name]!.text) ?? 0));
      }
      for (final a in existing.values) {
        if (!_on.contains(a.name)) await repo.setArchived(a.id, true);
      }
      await ref.read(settingsProvider.notifier).set('onboarded', true);
    });
    if (!ok && mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: PageBody(children: [
          SizedBox(height: MediaQuery.paddingOf(context).top + 36),
          Align(alignment: AlignmentDirectional.centerStart, child: IconBadge(Icons.account_balance_wallet_rounded, context.scheme.primary, size: 62)),
          const SizedBox(height: 20),
          Text('Know where your money goes', style: context.text.headlineMedium),
          const SizedBox(height: 8),
          Text('SpendWise works offline and needs no sign-up. Your records stay on this phone.', style: context.text.bodyLarge!.copyWith(color: context.colors.muted, height: 1.45)),
          const SizedBox(height: 28),
          Text('Where do you keep money?', style: context.text.titleMedium),
          const SizedBox(height: 4),
          Text('Enter what each holds today. You can change this later.', style: context.text.bodySmall),
          const SizedBox(height: 14),
          for (final (name, _, icon, color) in _options)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
                onTap: () => setState(() => _on.contains(name) ? _on.remove(name) : _on.add(name)),
                child: Row(children: [
                  IconBadge(iconFor(icon), Color(color), size: 38),
                  const SizedBox(width: 12),
                  Expanded(child: Text(name, style: context.text.titleSmall)),
                  if (_on.contains(name)) SizedBox(width: 134, child: AmountField(controller: _amounts[name]!, label: 'Balance')),
                  Checkbox(value: _on.contains(name), onChanged: (_) => setState(() => _on.contains(name) ? _on.remove(name) : _on.add(name))),
                ]),
              ),
            ),
          const SizedBox(height: 14),
          FilledButton(onPressed: _busy || _on.isEmpty ? null : _start, child: const Text('Start tracking')),
          const SizedBox(height: 4),
          TextButton(
            onPressed: () => attempt(context, () async {
              final json = await ref.read(platformProvider).files.openBackup();
              if (json != null) await ref.read(coordinatorProvider).restoreBackup(json);
            }),
            child: const Text('Restore a backup instead'),
          ),
        ]),
      );
}
