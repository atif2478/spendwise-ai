import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/coordinator.dart';
import '../../app/providers.dart';
import '../../core/money.dart';
import '../../domain/models.dart';
import '../theme.dart';
import '../widgets/character.dart';
import '../widgets/common.dart';
import 'analytics.dart';
import 'assistant.dart';
import 'budgets.dart';
import 'home.dart';
import 'transactions.dart';
import 'tx_editor.dart';

class Shell extends ConsumerStatefulWidget {
  const Shell({super.key});
  @override
  ConsumerState<Shell> createState() => _ShellState();
}

class _ShellState extends ConsumerState<Shell> {
  /// Tabs are built on first visit or shortly after launch, then kept alive.
  final _seen = {0};
  Timer? _warmUp;
  StreamSubscription<Object?>? _alerts;

  @override
  void initState() {
    super.initState();
    // Prepares the other tabs one at a time while the app is quiet, so that
    // opening one for the first time is instant.
    _warmUp = Timer.periodic(const Duration(milliseconds: 450), (t) {
      final next = [for (var i = 0; i < _pages.length; i++) if (!_seen.contains(i)) i].firstOrNull;
      if (next == null) {
        t.cancel();
        unawaited(AssistantCharacter.preload());
      } else {
        setState(() => _seen.add(next));
      }
    });
    _alerts = ref.read(coordinatorProvider).alerts.listen((a) {
      // In the chat it would cover the message box; the budget screens show it too.
      if (!mounted || ref.read(tabProvider) == 4) return;
      final b = a.status;
      toast(context, b.remainingMinor < 0 ? '${b.budget.name} budget exceeded by ${formatMoney(-b.remainingMinor)}' : '${b.budget.name} budget: ${a.threshold}% used',
          action: 'View', onAction: () => ref.read(tabProvider.notifier).go(2));
    });
  }

  @override
  void dispose() {
    _warmUp?.cancel();
    _alerts?.cancel();
    super.dispose();
  }

  static const _pages = [HomeScreen(), TransactionsScreen(), BudgetsScreen(), AnalyticsScreen(), AssistantScreen()];
  static const _items = [
    ('Home', Icons.home_outlined, Icons.home_rounded), ('Transactions', Icons.receipt_long_outlined, Icons.receipt_long_rounded), ('Budgets', Icons.donut_large_outlined, Icons.donut_large_rounded),
    ('Analytics', Icons.insights_outlined, Icons.insights_rounded), ('Assistant', Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final tab = ref.watch(tabProvider);
    _seen.add(tab);
    final wide = MediaQuery.sizeOf(context).width >= 840;
    void go(int i) {
      HapticFeedback.selectionClick();
      FocusManager.instance.primaryFocus?.unfocus();
      ref.read(tabProvider.notifier).go(i);
    }

    final body = IndexedStack(index: tab, children: [
      for (var i = 0; i < _pages.length; i++) _seen.contains(i) ? _TabLayout(active: i == tab, child: TickerMode(enabled: i == tab, child: _pages[i])) : const SizedBox(),
    ]);
    return PopScope(
      canPop: tab == 0,
      onPopInvokedWithResult: (did, _) {
        if (!did && tab != 0) go(0);
      },
      child: Scaffold(
        body: wide
            ? Row(children: [
                NavigationRail(
                  selectedIndex: tab, onDestinationSelected: go, labelType: NavigationRailLabelType.all, backgroundColor: context.colors.card,
                  destinations: [for (final (l, i, s) in _items) NavigationRailDestination(icon: Icon(i), selectedIcon: Icon(s), label: Text(l))],
                ),
                Expanded(child: body),
              ])
            : body,
        floatingActionButton: tab == 4 ? null : const AddButton(),
        bottomNavigationBar: wide
            ? null
            : DecoratedBox(
                decoration: BoxDecoration(border: Border(top: BorderSide(color: context.colors.border))),
                child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1, child: NavigationBar(
                  selectedIndex: tab, onDestinationSelected: go,
                  destinations: [for (final (l, i, s) in _items) NavigationDestination(icon: Icon(i), selectedIcon: Icon(s), label: l)],
                )),
              ),
      ),
    );
  }
}

/// Leaves a hidden tab at the size it had. Without this, every tab is laid out
/// again on each frame while the keyboard slides in or out.
class _TabLayout extends SingleChildRenderObjectWidget {
  const _TabLayout({required this.active, super.child});
  final bool active;
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTabLayout(active);
  @override
  void updateRenderObject(BuildContext context, _RenderTabLayout r) => r.active = active;
}

class _RenderTabLayout extends RenderProxyBox {
  _RenderTabLayout(this._active);
  bool _active;
  BoxConstraints? _kept;
  set active(bool v) {
    if (v == _active) return;
    _active = v;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final c = _active ? constraints : _kept ?? constraints;
    _kept = c;
    child!.layout(c, parentUsesSize: true);
    size = constraints.constrain(child!.size);
  }
}

/// Opens to Add expense, Add income and Transfer money.
class AddButton extends StatefulWidget {
  const AddButton({super.key});
  @override
  State<AddButton> createState() => _AddButtonState();
}

class _AddButtonState extends State<AddButton> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  final _portal = OverlayPortalController();
  final _link = LayerLink();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    await _c.reverse();
    if (mounted) _portal.hide();
  }

  void _toggle() {
    HapticFeedback.lightImpact();
    if (_portal.isShowing) {
      _close();
    } else {
      _portal.show();
      _c.forward();
    }
  }

  @override
  Widget build(BuildContext context) => CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: (context) => PopScope(
            canPop: false,
            onPopInvokedWithResult: (_, _) => _close(),
            child: Stack(children: [
              Positioned.fill(child: FadeTransition(opacity: _c, child: GestureDetector(onTap: _close, child: ColoredBox(color: Colors.black.withValues(alpha: 0.5))))),
              CompositedTransformFollower(
                link: _link, targetAnchor: Alignment.bottomRight, followerAnchor: Alignment.bottomRight,
                child: Material(
                  color: Colors.transparent,
                  child: FadeTransition(opacity: _c, child: ScaleTransition(
                    scale: Tween(begin: 0.85, end: 1.0).animate(CurvedAnimation(parent: _c, curve: Curves.easeOutBack)), alignment: Alignment.bottomRight,
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                      for (final (label, icon, type, color) in [
                        ('Transfer money', Icons.swap_horiz_rounded, TxType.transfer, context.colors.info),
                        ('Add income', Icons.south_west_rounded, TxType.income, context.colors.income),
                        ('Add expense', Icons.north_east_rounded, TxType.expense, context.colors.expense),
                      ])
                        Padding(padding: const EdgeInsets.only(bottom: 10), child: AppCard(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          onTap: () { _portal.hide(); _c.value = 0; push(context, TxEditor(type: type)); },
                          child: Row(mainAxisSize: MainAxisSize.min, children: [Text(label, style: context.text.titleSmall), const SizedBox(width: 12), Icon(icon, color: color, size: 21)]),
                        )),
                      // No tooltip here: tooltips can't be positioned inside a follower layer.
                      FloatingActionButton(heroTag: null, onPressed: _close, child: const Icon(Icons.close_rounded, semanticLabel: 'Close')),
                    ]),
                  )),
                ),
              ),
            ]),
          ),
          child: FloatingActionButton(heroTag: null, tooltip: 'Add a transaction', onPressed: _toggle, child: const Icon(Icons.add_rounded, size: 28)),
        ),
      );
}
