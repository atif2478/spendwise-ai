import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/ai_provider.dart';
import '../../ai/number_guard.dart';
import '../../app/providers.dart';
import '../../core/money.dart';
import '../../services/insight_service.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import 'tx_detail.dart';

(Color, String) toneLook(BuildContext c, InsightTone t) => switch (t) {
      InsightTone.good => (c.colors.income, 'Good news'),
      InsightTone.info => (c.colors.info, 'For information'),
      InsightTone.warning => (c.colors.warning, 'Worth checking'),
      InsightTone.critical => (c.colors.expense, 'Needs attention'),
    };

class InsightTile extends StatelessWidget {
  const InsightTile(this.insight, {super.key});
  final Insight insight;
  @override
  Widget build(BuildContext context) {
    final (color, tone) = toneLook(context, insight.tone);
    return AppCard(
      onTap: insight.txIds.isEmpty ? null : () => push(context, TxDetailScreen(insight.txIds.last)),
      padding: const EdgeInsets.all(14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Semantics(label: tone, child: IconBadge(iconFor(insight.icon), color, size: 38)),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(insight.title, style: context.text.titleSmall),
          const SizedBox(height: 3),
          Text(insight.body, style: context.text.bodySmall!.copyWith(height: 1.45)),
        ])),
        if (insight.txIds.isNotEmpty) Icon(Icons.chevron_right_rounded, color: context.colors.muted),
      ]),
    );
  }
}

class InsightsScreen extends ConsumerWidget {
  const InsightsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final f = ref.watch(forecastProvider).value;
    int r(int v) => (v / 100).round() * 100;
    return Scaffold(
      appBar: AppBar(title: const Text('Insights')),
      body: PageBody(children: [
        AsyncBuilder(ref.watch(healthProvider), builder: (h) => !h.hasData
            ? const AppCard(child: Text('Your financial health score appears once you\'ve recorded some transactions.'))
            : AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  AnimatedRing(h.score / 100, h.score >= 60 ? context.colors.income : h.score >= 40 ? context.colors.warning : context.colors.expense, size: 92, child: Text('${h.score}', style: context.text.headlineSmall)),
                  const SizedBox(width: 18),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Financial health', style: context.text.bodySmall),
                    Text(h.label, style: context.text.titleLarge),
                    Text('A simple guide out of 100, not a credit score.', style: context.text.bodySmall),
                  ])),
                ]),
                const SizedBox(height: 16),
                for (final p in h.parts) ...[
                  Row(children: [Expanded(child: Text(p.name, style: context.text.titleSmall)), Text('${p.score} of ${p.max}', style: context.text.bodySmall)]),
                  const SizedBox(height: 6),
                  AnimatedBar(p.score / p.max, context.scheme.primary, height: 6),
                  const SizedBox(height: 4),
                  Text(p.detail, style: context.text.bodySmall),
                  const SizedBox(height: 14),
                ],
              ]))),
        if (f != null) ...[
          const SectionHeader('How this month may end'),
          AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Stat('Spending', formatMoney(r(f.projectedExpenseMinor)))),
              Expanded(child: Stat('Savings', formatMoney(r(f.projectedSavingsMinor)))),
            ]),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: Stat('Closing balance', formatMoney(r(f.projectedBalanceMinor)))),
              Expanded(child: Stat('Next month\'s spending', formatMoney(r(f.nextMonthMinor)))),
            ]),
            const SizedBox(height: 12),
            Text('Estimates with ${f.confidence} confidence, from ${f.monthsOfHistory} full month${f.monthsOfHistory == 1 ? '' : 's'} of history, your current pace and ${formatMoney(r(f.scheduledExpenseMinor))} of scheduled payments.', style: context.text.bodySmall),
          ])),
        ],
        const SectionHeader('What stands out'),
        AsyncBuilder(ref.watch(insightsProvider), builder: (list) => list.isEmpty
            ? Text('Keep recording. Patterns show up after a week or two.', style: context.text.bodySmall)
            : Column(children: [for (final i in list) Padding(padding: const EdgeInsets.only(bottom: 10), child: InsightTile(i))])),
        const _AiSummary(),
      ]),
    );
  }
}

/// Optional written summary from the online model, requested as structured
/// JSON. It only sees the findings above, not the ledger.
class _AiSummary extends ConsumerStatefulWidget {
  const _AiSummary();
  @override
  ConsumerState<_AiSummary> createState() => _AiSummaryState();
}

class _AiSummaryState extends ConsumerState<_AiSummary> {
  bool _busy = false;
  String? _summary, _error;
  List<String> _steps = const [];

  Future<void> _ask() async {
    setState(() { _busy = true; _error = null; });
    try {
      final share = ref.read(settingsProvider).shareDescriptions;
      final facts = [
        for (final i in (await ref.read(insightsProvider.future)).take(8)) if (share || !i.id.startsWith('unusual')) '${i.title}: ${i.body}',
      ];
      final r = await ref.read(aiProviderProvider).generateJson(
        system: 'You write short, plain, encouraging summaries of personal finance findings for a user in Pakistan. Use only the facts and figures given. Never add a figure. Do not recommend specific investments.',
        prompt: 'Findings:\n${facts.join('\n')}\n\nSummarise in at most two sentences, then give up to three practical next steps.',
        schema: const {
          'type': 'object',
          'properties': {'summary': {'type': 'string'}, 'next_steps': {'type': 'array', 'items': {'type': 'string'}}},
          'required': ['summary', 'next_steps'],
        },
      );
      final summary = r['summary'] as String;
      final steps = [for (final s in r['next_steps'] as List) '$s'];
      if (unverifiedFigures('$summary ${steps.join(' ')}', facts).isNotEmpty) throw const AiException(AiErrorKind.invalid);
      if (mounted) setState(() { _summary = summary; _steps = steps; });
    } on AiException catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    } catch (_) {
      if (mounted) setState(() => _error = const AiException(AiErrorKind.invalid).userMessage);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(aiProviderProvider).isRemote) return const SizedBox();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_summary != null) ...[
          Text(_summary!),
          for (final s in _steps) Padding(padding: const EdgeInsets.only(top: 6), child: Text('•  $s')),
          const SizedBox(height: 10),
        ],
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: context.text.bodySmall)),
        OutlinedButton.icon(onPressed: _busy ? null : _ask, icon: const Icon(Icons.auto_awesome_rounded, size: 18), label: Text(_busy ? 'Writing' : _summary == null ? 'Summarise with Gemini' : 'Write again')),
        const SizedBox(height: 6),
        Text('Sends the findings above to Google.', style: context.text.bodySmall),
      ])),
    );
  }
}
