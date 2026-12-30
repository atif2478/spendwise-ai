import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/ai_config.dart';
import '../../ai/ai_provider.dart';
import '../../app/providers.dart';
import '../../app/settings.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Shown before online mode is ever used.
Future<bool> askAiConsent(BuildContext context, WidgetRef ref) async {
  final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Send data to Google?'),
          content: SingleChildScrollView(
            child: Text(
              'Online answers come from Google Gemini, so some information leaves your phone.\n\n'
              'Sent: your messages, and the totals, category and account names, budgets, goals and up to 20 matching transactions needed to answer them.\n\n'
              'Never sent: receipt photos, notes, places, tags, your PIN or your full database.\n\n'
              'Google handles this under its own terms. On Gemini\'s free tier, Google says it uses this content to improve its products. Don\'t type anything you wouldn\'t want Google to see.',
              style: c.text.bodyMedium!.copyWith(height: 1.45),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Allow')),
          ],
        ),
      ) ??
      false;
  if (yes) await ref.read(settingsProvider.notifier).set('ai_consent', true);
  return yes;
}

class AiSettingsScreen extends ConsumerStatefulWidget {
  const AiSettingsScreen({super.key});
  @override
  ConsumerState<AiSettingsScreen> createState() => _AiSettingsScreenState();
}

class _AiSettingsScreenState extends ConsumerState<AiSettingsScreen> {
  final _key = TextEditingController();
  bool _testing = false;
  String? _result;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _mode(AiMode m) async {
    if (m == AiMode.online && !ref.read(settingsProvider).aiConsent && !await askAiConsent(context, ref)) return;
    await ref.read(settingsProvider.notifier).set('ai_mode', m.name);
  }

  Future<void> _saveKey() async {
    final k = _key.text.trim();
    if (k.length < 20) return toast(context, 'That doesn\'t look like a complete API key.');
    await ref.read(platformProvider).secrets.write(kApiKeySecret, k);
    ref.invalidate(apiKeyProvider);
    _key.clear();
    if (mounted) toast(context, 'Key saved in this phone\'s secure storage');
  }

  Future<void> _test() async {
    setState(() { _testing = true; _result = null; });
    String text;
    try {
      final reply = ref.read(aiProviderProvider).generate(const AiRequest(system: 'Reply with the single word OK.', turns: [AiTurn.user('Ready?')], tools: []));
      text = 'Connected. ${AiConfig.nameOf(ref.read(aiConfigProvider).model)} is answering.';
      await for (final e in reply) {
        if (e is AiNotice) text = 'Your key works. ${e.text}';
      }
    } on AiException catch (e) {
      text = e.userMessage;
    } catch (_) {
      text = 'The connection failed. Please try again.';
    }
    if (mounted) setState(() { _testing = false; _result = text; });
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final config = ref.watch(aiConfigProvider);
    final hasKey = (ref.watch(apiKeyProvider).value ?? '').isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('AI assistant')),
      body: PageBody(children: [
        AppCard(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: RadioGroup<AiMode>(
            groupValue: s.aiMode, onChanged: (m) => m == null ? null : _mode(m),
            child: Column(children: [
              for (final m in AiMode.values) RadioListTile(value: m, title: Text(m.label), subtitle: Text(m.detail, style: context.text.bodySmall)),
            ]),
          ),
        ),
        if (s.aiMode == AiMode.online) ...[
          const SectionHeader('Gemini connection'),
          AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (config.usesProxy)
              const Text('Using this app\'s own server. No key is needed here.')
            else if (hasKey)
              Row(children: [
                Icon(Icons.key_rounded, color: context.colors.income), const SizedBox(width: 10),
                const Expanded(child: Text('Your key is saved on this phone')),
                TextButton(onPressed: () async {
                  await ref.read(platformProvider).secrets.delete(kApiKeySecret);
                  ref.invalidate(apiKeyProvider);
                }, child: Text('Remove', style: TextStyle(color: context.scheme.error))),
              ])
            else ...[
              if (config.isReady) const Padding(padding: EdgeInsets.only(bottom: 12), child: Text('Using the development key from your env.json. A key added here takes priority.')),
              TextField(controller: _key, obscureText: true, autocorrect: false, enableSuggestions: false, decoration: InputDecoration(
                    labelText: 'Gemini API key',
                    suffixIcon: IconButton(tooltip: 'Paste', icon: const Icon(Icons.content_paste_rounded), onPressed: () async => _key.text = (await Clipboard.getData('text/plain'))?.text?.trim() ?? ''))),
              const SizedBox(height: 10),
              FilledButton(onPressed: _saveKey, child: const Text('Save key')),
              const SizedBox(height: 10),
              Text('Create a free key at aistudio.google.com/apikey. It stays in secure storage and is never included in backups.', style: context.text.bodySmall),
            ],
            if (config.isReady) ...[
              const SizedBox(height: 14),
              PickerField(label: 'Model', value: AiConfig.nameOf(config.model), onTap: () async {
                final m = await choose<String>(context, 'Model', const [AiConfig.defaultModel, AiConfig.strongModel], label: AiConfig.nameOf, subtitle: (m) => m == AiConfig.defaultModel ? 'Recommended for free keys: many more questions a day' : 'More capable, but few free questions a day', selected: config.model);
                if (m != null) await ref.read(settingsProvider.notifier).set('ai_model', m);
              }),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _testing ? null : _test, child: Text(_testing ? 'Testing' : 'Test connection')),
              if (_result != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_result!, style: context.text.bodySmall)),
            ],
          ])),
          if (!config.isReady) Padding(padding: const EdgeInsets.fromLTRB(4, 10, 4, 0), child: Text('Until a key is added, questions are answered on this phone.', style: context.text.bodySmall)),
          const SectionHeader('Privacy'),
          AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: [
            SwitchListTile(
              value: s.shareDescriptions, onChanged: (v) => ref.read(settingsProvider.notifier).set('ai_descriptions', v), title: const Text('Send transaction descriptions'),
              subtitle: Text('When off, Gemini sees amounts, dates and categories only', style: context.text.bodySmall),
            ),
            ListTile(title: const Text('What gets sent to Google'), trailing: const Icon(Icons.chevron_right_rounded), onTap: () => askAiConsent(context, ref)),
          ])),
        ],
        const SizedBox(height: 14),
        AppCard(padding: const EdgeInsets.symmetric(vertical: 6), child: ListTile(
          leading: Icon(Icons.delete_sweep_outlined, color: context.scheme.error), title: const Text('Delete all conversations'),
          onTap: () async {
            if (!await confirm(context, 'Delete all conversations?', 'Your financial records are not affected. This can\'t be undone.')) return;
            await ref.read(servicesProvider).chat.deleteAll();
            if (context.mounted) toast(context, 'Conversations deleted');
          },
        )),
        Padding(padding: const EdgeInsets.fromLTRB(4, 14, 4, 0), child: Text('Answers can be wrong and aren\'t professional financial advice. Every figure is calculated on your phone, and nothing is saved without your approval.', style: context.text.bodySmall!.copyWith(height: 1.45))),
      ]),
    );
  }
}
