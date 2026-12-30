import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/agent.dart';
import '../../ai/ai_provider.dart';
import '../../ai/tools.dart';
import '../../app/providers.dart';
import '../../app/settings.dart';
import '../../core/dates.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/character.dart';
import '../widgets/common.dart';
import 'ai_settings.dart';

const _welcome = 'Hello! I\'m your personal financial assistant. I can help you understand your spending, manage budgets, track savings, and make smarter financial decisions.';
const _prompts = [
  'How much did I spend this month?', 'Where does most of my money go?', 'Am I overspending?',
  'How much can I save this month?', 'Compare my spending with last month.', 'Analyze my financial health.',
];

/// Follow-ups that make sense after the last answer.
List<String> _followUps(ChatMessage m) {
  if (m.payload['action'] != null || m.payload['error'] != null) return const [];
  final tools = [for (final t in m.payload['tools'] as List? ?? const []) (t as Map)['name'] as String];
  return switch (tools.lastOrNull) {
    'get_monthly_expenses' => const ['What about last month?', 'Where does most of my money go?'],
    'get_category_spending' => const ['What about last month?', 'What were my biggest expenses?'],
    'compare_financial_periods' => const ['Where does most of my money go?', 'How much can I save this month?'],
    'get_budget_status' || 'check_affordability' => const ['How much can I save this month?', 'What stands out? Any insights?'],
    'get_financial_health' => const ['How can I improve?', 'What is my savings rate this year?'],
    'get_spending_forecast' => const ['How much budget do I have left?', 'Show my upcoming payments'],
    'calculate_savings_rate' || 'get_monthly_income' => const ['What about last month?', 'Show my savings goals'],
    _ => const [],
  };
}

class AssistantScreen extends ConsumerStatefulWidget {
  const AssistantScreen({super.key});
  @override
  ConsumerState<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends ConsumerState<AssistantScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  int? _chat;
  List<ChatMessage> _messages = [];
  String? _status;

  /// The answer so far. Each new word redraws only its bubble.
  final _partial = ValueNotifier<String?>(null);
  StreamSubscription<AgentEvent>? _run;
  bool _loading = true;

  /// Keeps the character talking or smiling for a moment after the text is done.
  CharacterMood? _after;
  Timer? _afterTimer;

  CharacterMood get _mood => _partial.value != null ? CharacterMood.talking : _busy ? CharacterMood.thinking : _after ?? CharacterMood.idle;

  void _react(CharacterMood mood, Duration time) {
    _afterTimer?.cancel();
    if (!mounted) return;
    setState(() => _after = mood);
    _afterTimer = Timer(time, () {
      if (mounted) setState(() => _after = null);
    });
  }

  bool get _busy => _run != null;

  @override
  void initState() {
    super.initState();
    unawaited(_openLatest());
  }

  @override
  void dispose() {
    _run?.cancel();
    _afterTimer?.cancel();
    _partial.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _openLatest() async {
    final all = await ref.read(servicesProvider).chat.conversations();
    final today = toDay(ref.read(clockProvider)());
    // Pick up today's conversation; otherwise start fresh.
    final latest = all.where((c) => toDay(c.updatedAt) == today).firstOrNull;
    if (latest != null) await _open(latest.id);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(int id) async {
    await _stop();
    _chat = id;
    await _reload();
  }

  Future<void> _reload() async {
    final id = _chat;
    final list = id == null ? <ChatMessage>[] : await ref.read(servicesProvider).chat.messages(id);
    if (!mounted || id != _chat) return;
    setState(() => _messages = list);
    _toEnd();
  }

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      });

  Future<void> _stop() async {
    await _run?.cancel();
    if (mounted) setState(() { _run = null; _status = null; _partial.value = null; });
  }

  void _new() {
    unawaited(_stop());
    setState(() { _chat = null; _messages = []; });
  }

  Future<void> _send(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    HapticFeedback.selectionClick();
    final chat = ref.read(servicesProvider).chat;
    final now = ref.read(clockProvider)();
    _chat ??= await chat.create(text, now);
    await chat.add(_chat!, ChatMessage(fromUser: true, text: text.length > 2000 ? text.substring(0, 2000) : text), now);
    await _reload();
    _answer();
  }

  void _answer() {
    setState(() => _status = 'Thinking');
    _run = ref.read(agentProvider).respond(_chat!).listen(
      (e) {
        if (!mounted) return;
        if (e case AgentText(:final text) when text.isNotEmpty && _partial.value != null) {
          _partial.value = text;
          return;
        }
        setState(() {
          switch (e) {
            case AgentStatus(:final text): _status = text;
            case AgentText(:final text): _partial.value = text.isEmpty ? null : text;
            case AgentReply(:final message):
              _partial.value = null;
              // About the time it takes to say it, within reason.
              if (message.text.isNotEmpty) _react(CharacterMood.talking, Duration(milliseconds: (message.text.length * 28).clamp(900, 5000)));
          }
        });
      },
      onError: (Object e) {
        debugPrint('Assistant failed: $e');
        if (mounted) toast(context, e is AiException ? e.userMessage : 'The assistant couldn\'t answer that. Please try again.');
      },
      onDone: () async {
        _run = null;
        await _reload();
        if (mounted) setState(() { _status = null; _partial.value = null; });
      },
    );
    setState(() {});
  }

  /// Answers the last question again.
  Future<void> _retry() async {
    final last = _messages.lastOrNull;
    if (last == null || _busy) return;
    if (!last.fromUser) await ref.read(servicesProvider).chat.deleteMessage(last.id);
    await _reload();
    _answer();
  }

  /// The card itself shows the outcome, so success needs no extra message.
  Future<void> _act(Future<void> Function(FinanceAgent) task, {bool happy = false}) async {
    if (await attempt(context, () => task(ref.read(agentProvider)))) {
      HapticFeedback.mediumImpact();
      if (happy) _react(CharacterMood.happy, const Duration(milliseconds: 2600));
    }
    await _reload();
  }

  Future<void> _history() => showSheet<void>(context, Consumer(builder: (context, ref, _) {
        final all = ref.watch(conversationsProvider).value ?? const [];
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(padding: const EdgeInsets.fromLTRB(20, 0, 12, 6), child: Row(children: [
              Expanded(child: Text('Conversations', style: context.text.titleLarge)),
              if (all.isNotEmpty)
                TextButton(
                  onPressed: () async {
                    if (!await confirm(context, 'Delete all conversations?', 'Your transactions, budgets and goals are not affected. This can\'t be undone.')) return;
                    await ref.read(servicesProvider).chat.deleteAll();
                    if (context.mounted) Navigator.pop(context);
                    _new();
                  },
                  child: Text('Delete all', style: TextStyle(color: context.scheme.error)),
                ),
            ])),
            if (all.isEmpty) const Padding(padding: EdgeInsets.all(28), child: Text('No conversations yet.')),
            Flexible(child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 16), children: [
              for (final c in all)
                ListTile(
                  title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(friendlyDay(c.updatedAt, ref.read(clockProvider)()), style: context.text.bodySmall), selected: c.id == _chat,
                  trailing: IconButton(tooltip: 'Delete conversation', icon: const Icon(Icons.delete_outline_rounded, size: 20), onPressed: () async {
                    await ref.read(servicesProvider).chat.delete(c.id);
                    if (c.id == _chat) _new();
                  }),
                  onTap: () { Navigator.pop(context); _open(c.id); },
                ),
            ])),
          ]),
        );
      }));

  /// Newest at the bottom. Older messages are built only when scrolled to.
  Widget _list(List<Widget> latest, Widget Function(ChatMessage) bubble) => ListView.builder(
        controller: _scroll, reverse: true, padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        itemCount: latest.length + _messages.length,
        itemBuilder: (_, i) => i < latest.length ? latest[i] : bubble(_messages[_messages.length - 1 - (i - latest.length)]),
      );

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(settingsProvider.select((s) => s.aiMode));
    final remote = ref.watch(aiProviderProvider).isRemote;
    final last = _messages.lastOrNull;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('SpendWise AI'),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(remote ? Icons.cloud_outlined : Icons.phone_android_rounded, size: 12, color: context.colors.muted), const SizedBox(width: 4),
            Text(remote ? 'Google Gemini' : 'Answering on this phone', style: context.text.labelSmall),
          ]),
        ]),
        actions: [
          IconButton(tooltip: 'New conversation', icon: const Icon(Icons.add_comment_outlined), onPressed: _messages.isEmpty ? null : _new),
          PopupMenuButton<String>(
            tooltip: 'More options',
            onSelected: (v) async {
              switch (v) {
                case 'history': await _history();
                case 'clear':
                  if (await confirm(context, 'Clear this conversation?', 'Anything you approved stays recorded.', action: 'Clear')) {
                    await _stop();
                    await ref.read(servicesProvider).chat.clearMessages(_chat!);
                    await _reload();
                  }
                default: await push(context, const AiSettingsScreen());
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'history', child: Text('Past conversations')),
              if (_messages.isNotEmpty) const PopupMenuItem(value: 'clear', child: Text('Clear conversation')),
              const PopupMenuItem(value: 'settings', child: Text('Assistant settings')),
            ],
          ),
        ],
      ),
      body: mode == AiMode.off
          ? EmptyState(icon: Icons.auto_awesome_rounded, title: 'The assistant is off', body: 'Everything else in the app works without it.', action: 'Assistant settings', onAction: () => push(context, const AiSettingsScreen()))
          : Column(children: [
              if (_messages.isNotEmpty && !_loading)
                _Host(_mood, _busy && _partial.value == null ? _status ?? 'Thinking' : null),
              Expanded(
                child: _loading
                    ? ListView(padding: const EdgeInsets.all(20), children: const [Skeleton(height: 54), SizedBox(height: 14), Skeleton(height: 90), SizedBox(height: 14), Skeleton(height: 54)])
                    : _messages.isEmpty
                        ? _Welcome(onPick: _send)
                        : _list([
                            if (!_busy && last != null && !last.fromUser)
                              Padding(padding: const EdgeInsets.only(top: 10), child: Wrap(spacing: 8, runSpacing: 8, children: [for (final f in _followUps(last)) ActionChip(label: Text(f), onPressed: () => _send(f))])),
                            if (_partial.value != null)
                              ValueListenableBuilder(valueListenable: _partial, builder: (_, text, _) => text == null ? const SizedBox() : _Bubble(ChatMessage(fromUser: false, text: text), live: true)),
                          ], (m) => _Bubble(m, key: ValueKey(m.id), isLast: m == last && !_busy, onRetry: _retry,
                                  onApprove: () => _act((a) => a.approve(m.id), happy: true), onCancel: () => _act((a) => a.cancel(m.id)), onUndo: () => _act((a) => a.undo(m.id)), onRemove: (i) => _act((a) => a.removeItem(m.id, i)))),
              ),
              _Composer(_input, busy: _busy, onSend: _send, onStop: _stop),
            ]),
    );
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome({required this.onPick});
  final ValueChanged<String> onPick;
  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.fromLTRB(20, 20, 20, 20), children: [
        const Center(child: AssistantCharacter(size: 220)),
        const SizedBox(height: 18),
        Text(_welcome, style: context.text.titleMedium!.copyWith(height: 1.5, fontWeight: FontWeight.w500)),
        const SizedBox(height: 24),
        Text('Try asking', style: context.text.bodySmall),
        const SizedBox(height: 10),
        for (final p in _prompts)
          Padding(padding: const EdgeInsets.only(bottom: 8), child: AppCard(
            onTap: () => onPick(p), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(children: [Expanded(child: Text(p, style: context.text.bodyMedium)), Icon(Icons.north_west_rounded, size: 16, color: context.colors.muted)]),
          )),
        const SizedBox(height: 8),
        Text('You can also record things, several at once: "I got 30,000 salary, paid 15,000 rent and spent 200 on a shawarma". You\'ll always see a preview before anything is saved.', style: context.text.bodySmall!.copyWith(height: 1.45)),
      ]);
}

/// The character above the conversation. He shrinks while the keyboard is open.
class _Host extends StatefulWidget {
  const _Host(this.mood, this.status);
  final CharacterMood mood;
  final String? status;
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> with WidgetsBindingObserver {
  bool _small = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _small = _cramped;
  }

  /// Asks the window itself: the pages around this one already hide the keyboard's height.
  bool get _cramped {
    final view = View.of(context);
    return view.viewInsets.bottom > 0 || view.physicalSize.height / view.devicePixelRatio < 520;
  }

  @override
  void didChangeMetrics() {
    if (_cramped != _small) setState(() => _small = !_small);
  }

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.colors.border))),
        child: Column(children: [
          TweenAnimationBuilder<double>(
            tween: Tween(end: _small ? 64 : 124), duration: const Duration(milliseconds: 220), curve: Curves.easeOut,
            builder: (_, size, _) => AssistantCharacter(mood: widget.mood, size: size, closeUp: true),
          ),
          SizedBox(height: 26, child: Center(child: widget.status == null ? null : _Typing(widget.status!))),
        ]),
      );
}

class _Typing extends StatefulWidget {
  const _Typing(this.status);
  final String status;
  @override
  State<_Typing> createState() => _TypingState();
}

class _TypingState extends State<_Typing> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1000))..repeat();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          AnimatedBuilder(animation: _c, builder: (_, _) => Row(children: [
                for (var i = 0; i < 3; i++)
                  Container(
                    width: 7, height: 7, margin: const EdgeInsets.only(right: 4),
                    decoration: BoxDecoration(shape: BoxShape.circle, color: context.scheme.primary.withValues(alpha: 0.25 + 0.75 * (1 - ((_c.value * 3 - i).abs().clamp(0, 1))))),
                  ),
              ])),
          const SizedBox(width: 6),
          Semantics(liveRegion: true, child: Text(widget.status, style: context.text.bodySmall)),
        ]),
      );
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.m, {super.key, this.live = false, this.isLast = false, this.onRetry, this.onApprove, this.onCancel, this.onUndo, this.onRemove});
  final ValueChanged<int>? onRemove;
  final ChatMessage m;
  final bool live, isLast;
  final VoidCallback? onRetry, onApprove, onCancel, onUndo;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (m.fromUser) {
      return Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Container(
          constraints: BoxConstraints(maxWidth: width * 0.8), margin: const EdgeInsets.only(top: 14, bottom: 2), padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
          decoration: BoxDecoration(color: context.scheme.primaryContainer, borderRadius: const BorderRadiusDirectional.only(topStart: Radius.circular(18), topEnd: Radius.circular(18), bottomStart: Radius.circular(18), bottomEnd: Radius.circular(5))),
          child: SelectableText(m.text, style: context.text.bodyLarge!.copyWith(fontSize: 15, height: 1.4, color: context.scheme.onPrimaryContainer)),
        ),
      );
    }
    final p = m.payload;
    final error = p['error'] as String?;
    final odd = (p['unverified'] as List?)?.join(', ');
    final action = p['action'] is Map ? PendingAction((p['action'] as Map).cast<String, dynamic>()) : null;
    Widget note(IconData icon, String text, Color color) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(icon, size: 15, color: color), const SizedBox(width: 6), Expanded(child: Text(text, style: context.text.bodySmall!.copyWith(height: 1.4)))]),
        );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width * 0.9 > 560 ? 560 : width * 0.9),
        child: Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (error != null) note(Icons.cloud_off_rounded, error, context.colors.warning),
            if (m.text.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
                decoration: BoxDecoration(
                  color: context.colors.card, border: Border.all(color: context.colors.border),
                  borderRadius: const BorderRadiusDirectional.only(topStart: Radius.circular(18), topEnd: Radius.circular(18), bottomEnd: Radius.circular(18), bottomStart: Radius.circular(5)),
                ),
                child: SelectableText(m.text, style: context.text.bodyLarge!.copyWith(fontSize: 15, height: 1.5, fontFeatures: tabular)),
              ),
            if (action != null) Padding(padding: const EdgeInsets.only(top: 10), child: _ActionCard(action, onApprove: onApprove, onCancel: onCancel, onUndo: onUndo, onRemove: onRemove)),
            if (p['notice'] != null) note(Icons.info_outline_rounded, p['notice'] as String, context.colors.muted),
            if (odd != null) note(Icons.warning_amber_rounded, 'Check before relying on: $odd. These figures weren\'t found in your records.', context.colors.warning),
            if (!live && action == null)
              Row(children: [
                if (m.text.isNotEmpty)
                  IconButton(tooltip: 'Copy', visualDensity: VisualDensity.compact, iconSize: 17, color: context.colors.muted, icon: const Icon(Icons.copy_rounded), onPressed: () {
                    Clipboard.setData(ClipboardData(text: m.text));
                    toast(context, 'Copied');
                  }),
                if (isLast) IconButton(tooltip: 'Try again', visualDensity: VisualDensity.compact, iconSize: 18, color: context.colors.muted, icon: const Icon(Icons.refresh_rounded), onPressed: onRetry),
                if ((p['tools'] as List?)?.isNotEmpty ?? false) ...[
                  const SizedBox(width: 2),
                  Icon(Icons.verified_outlined, size: 14, color: context.colors.income), const SizedBox(width: 4),
                  Flexible(child: Text('Figures from your records', style: context.text.labelSmall, overflow: TextOverflow.ellipsis)),
                ],
              ]),
          ]),
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard(this.a, {this.onApprove, this.onCancel, this.onUndo, this.onRemove});
  final ValueChanged<int>? onRemove;
  final PendingAction a;
  final VoidCallback? onApprove, onCancel, onUndo;
  @override
  Widget build(BuildContext context) {
    final (icon, color, label) = switch (a.status) {
      'done' => (Icons.check_circle_rounded, context.colors.income, a.tool == 'delete_transaction' ? 'Deleted' : 'Saved'),
      'cancelled' => (Icons.cancel_rounded, context.colors.muted, 'Cancelled'),
      'undone' => (Icons.undo_rounded, context.colors.muted, 'Undone'),
      _ => (Icons.pending_rounded, context.colors.info, 'Waiting for your approval'),
    };
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(a.title, style: context.text.titleMedium),
        const SizedBox(height: 10),
        for (final (i, x) in a.items.indexed)
          Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(x['label'] as String, style: context.text.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(x['detail'] as String, style: context.text.bodySmall),
            ])),
            const SizedBox(width: 8),
            Text(x['amount'] as String, style: context.text.titleSmall!.copyWith(fontFeatures: tabular, color: (x['amount'] as String).startsWith('+') ? context.colors.income : (x['amount'] as String).startsWith('-') ? context.colors.expense : null)),
            if (a.status == 'pending')
              IconButton(tooltip: 'Leave out ${x['label']}', visualDensity: VisualDensity.compact, iconSize: 17, color: context.colors.muted, icon: const Icon(Icons.close_rounded), onPressed: () => onRemove?.call(i)),
          ])),
        if (a.items.isNotEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Divider()),
        for (final (k, v) in a.fields)
          Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 108, child: Text(k, style: context.text.bodyMedium!.copyWith(color: context.colors.muted))),
            Expanded(child: Text(v, style: context.text.titleSmall)),
          ])),
        if (a.warning != null && a.status == 'pending')
          Padding(padding: const EdgeInsets.only(top: 8), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.warning_amber_rounded, size: 17, color: context.colors.warning), const SizedBox(width: 6), Expanded(child: Text(a.warning!, style: context.text.bodySmall)),
          ])),
        const SizedBox(height: 14),
        if (a.status == 'pending')
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: onCancel, child: const Text('Cancel'))),
            const SizedBox(width: 10),
            Expanded(child: FilledButton(
              style: a.destructive ? FilledButton.styleFrom(backgroundColor: context.scheme.error, foregroundColor: context.scheme.onError) : null,
              onPressed: onApprove, child: Text(a.confirmLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
            )),
          ])
        else
          Row(children: [
            Icon(icon, size: 18, color: color), const SizedBox(width: 6), Expanded(child: Text(label, style: context.text.titleSmall!.copyWith(color: color))),
            if (a.status == 'done') TextButton(onPressed: onUndo, child: const Text('Undo')),
          ]),
      ]),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer(this.controller, {required this.busy, required this.onSend, required this.onStop});
  final TextEditingController controller;
  final bool busy;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;
  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: context.colors.border)), color: context.colors.card),
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(child: TextField(
            controller: controller, minLines: 1, maxLines: 4, onSubmitted: onSend, textInputAction: TextInputAction.send, textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'Ask, or say what you spent', isDense: true),
          )),
          const SizedBox(width: 8),
          SizedBox.square(dimension: 48, child: IconButton.filled(tooltip: busy ? 'Stop' : 'Send', onPressed: busy ? onStop : () => onSend(controller.text), icon: Icon(busy ? Icons.stop_rounded : Icons.arrow_upward_rounded))),
        ]),
      );
}
