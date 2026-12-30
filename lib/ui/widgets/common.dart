import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:material_ui/material_ui.dart';

import '../../core/money.dart';
import '../../data/repositories.dart';
import '../theme.dart';
import 'icons.dart';

const kPagePadding = EdgeInsets.symmetric(horizontal: 16);

Future<T?> push<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => page));

Future<T?> showSheet<T>(BuildContext context, Widget child) => showModalBottomSheet<T>(
    context: context, isScrollControlled: true, useSafeArea: true,
    builder: (c) => Padding(padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom), child: child));

void toast(BuildContext context, String text, {String? action, VoidCallback? onAction}) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(text),
      duration: Duration(seconds: action == null ? 3 : 6),
      persist: false,
      action: action == null ? null : SnackBarAction(label: action, onPressed: onAction!),
    ));
}

/// Runs a save and turns rule violations into a readable message.
/// Returns true when it worked.
Future<bool> attempt(BuildContext context, Future<void> Function() task) async {
  try {
    await task();
    return true;
  } on ValidationException catch (e) {
    HapticFeedback.heavyImpact();
    if (context.mounted) toast(context, e.message);
  } catch (e, st) {
    debugPrint('$e\n$st');
    if (context.mounted) toast(context, 'That didn\'t work, and nothing was changed. Please try again.');
  }
  return false;
}

Future<bool> confirm(BuildContext context, String title, String body, {String action = 'Delete', bool danger = true}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            style: danger ? FilledButton.styleFrom(backgroundColor: c.scheme.error, foregroundColor: c.scheme.onError) : null,
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class AppCard extends StatelessWidget {
  const AppCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.onTap, this.color});
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          boxShadow: context.isDark
              ? null
              : const [BoxShadow(color: Color(0x0A15202E), blurRadius: 18, offset: Offset(0, 6))],
        ),
        child: Material(
          color: color ?? context.colors.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: context.colors.border)),
          // Only edge-to-edge content can reach the corners.
          clipBehavior: padding.horizontal < 24 ? Clip.antiAlias : Clip.none,
          child: onTap == null ? Padding(padding: padding, child: child) : InkWell(borderRadius: BorderRadius.circular(20), onTap: onTap, child: Padding(padding: padding, child: child)),
        ),
      );
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.action, this.onAction});
  final String title;
  final String? action;
  final VoidCallback? onAction;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 24, 0, 8),
        child: SizedBox(
          height: 36,
          child: Row(children: [
            Expanded(child: Text(title, style: context.text.titleMedium, overflow: TextOverflow.ellipsis)),
            if (action != null) TextButton(onPressed: onAction, child: Text(action!)),
          ]),
        ),
      );
}

/// Counts smoothly from the previous amount to the new one.
class AnimatedMoney extends StatelessWidget {
  const AnimatedMoney(this.minor, {super.key, this.style, this.plus = false});
  final int minor;
  final TextStyle? style;
  final bool plus;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(end: minor.toDouble()),
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 700),
        curve: Curves.easeOutCubic,
        builder: (_, v, _) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(formatMoney(v == minor ? minor : (v / 100).round() * 100, plus: plus),
              semanticsLabel: formatMoney(minor), maxLines: 1, style: (style ?? const TextStyle()).copyWith(fontFeatures: tabular)),
        ),
      );
}

class IconBadge extends StatelessWidget {
  const IconBadge(this.icon, this.color, {super.key, this.size = 42});
  final IconData icon;
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size, height: size,
        decoration: BoxDecoration(color: color.withValues(alpha: context.isDark ? 0.18 : 0.13), borderRadius: BorderRadius.circular(size * 0.32)),
        child: Icon(icon, size: size * 0.5, color: Color.lerp(color, context.isDark ? Colors.white : Colors.black, 0.16)),
      );
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, required this.body, this.action, this.onAction});
  final IconData icon;
  final String title;
  final String body;
  final String? action;
  final VoidCallback? onAction;
  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            IconBadge(icon, context.scheme.primary, size: 68),
            const SizedBox(height: 18),
            Text(title, style: context.text.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(body, style: context.text.bodyMedium!.copyWith(color: context.colors.muted), textAlign: TextAlign.center),
            if (action != null) ...[
              const SizedBox(height: 20),
              FilledButton(onPressed: onAction, child: Text(action!)),
            ],
          ]),
        ),
      );
}

/// Softly pulsing placeholder with the size of the content to come.
class Skeleton extends StatefulWidget {
  const Skeleton({super.key, this.height = 80, this.width = double.infinity});
  final double height;
  final double width;
  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween(begin: 0.45, end: 1.0).animate(_c),
        child: Container(
            height: widget.height, width: widget.width,
            decoration: BoxDecoration(color: context.colors.track.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(16))),
      );
}

/// Shows loaded data, keeps the old data visible while it refreshes, and offers
/// a retry when loading fails.
class AsyncBuilder<T> extends StatelessWidget {
  const AsyncBuilder(this.value, {super.key, required this.builder, this.loadingHeight = 120, this.onRetry});
  final AsyncValue<T> value;
  final Widget Function(T data) builder;
  final double loadingHeight;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) {
    if (value.hasValue) return builder(value.requireValue);
    if (value.hasError) {
      debugPrint('${value.error}\n${value.stackTrace}');
      return SizedBox(
        height: loadingHeight,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('This couldn\'t be loaded.', style: context.text.bodySmall),
            if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('Try again')),
          ]),
        ),
      );
    }
    return Skeleton(height: loadingHeight);
  }
}

/// An [AsyncBuilder] that watches its own data, so new data redraws this part
/// and not the whole page. Below the screen's edge it loads nothing until needed.
class Live<T> extends ConsumerWidget {
  const Live(this.data, {super.key, required this.builder, this.loadingHeight = 120});
  final ProviderListenable<AsyncValue<T>> data;
  final Widget Function(T data) builder;
  final double loadingHeight;
  @override
  Widget build(BuildContext context, WidgetRef ref) => AsyncBuilder(ref.watch(data), loadingHeight: loadingHeight, builder: builder);
}

class AnimatedBar extends StatelessWidget {
  const AnimatedBar(this.fraction, this.color, {super.key, this.height = 8});
  final double fraction;
  final Color color;
  final double height;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: fraction.clamp(0, 1).toDouble()),
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 700),
        curve: Curves.easeOutCubic,
        builder: (_, v, _) => ClipRRect(
          borderRadius: BorderRadius.circular(height),
          child: Stack(children: [
            Container(height: height, color: context.colors.track),
            FractionallySizedBox(
                widthFactor: v == 0 ? 0 : math.max(v, 0.02),
                child: Container(height: height, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(height)))),
          ]),
        ),
      );
}

class AnimatedRing extends StatelessWidget {
  const AnimatedRing(this.fraction, this.color, {super.key, this.size = 84, this.stroke = 9, this.child});
  final double fraction;
  final Color color;
  final double size;
  final double stroke;
  final Widget? child;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: fraction.clamp(0, 1).toDouble()),
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 900),
        curve: Curves.easeOutCubic,
        child: child,
        builder: (_, v, child) => SizedBox.square(
          dimension: size,
          child: CustomPaint(painter: _RingPainter(v, color, context.colors.track, stroke), child: Center(child: child)),
        ),
      );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.v, this.color, this.track, this.stroke);
  final double v;
  final Color color, track;
  final double stroke;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..style = PaintingStyle.stroke..strokeWidth = stroke..strokeCap = StrokeCap.round..color = track;
    final r = Rect.fromCircle(center: size.center(Offset.zero), radius: (size.shortestSide - stroke) / 2);
    canvas.drawArc(r, 0, math.pi * 2, false, p);
    if (v > 0) canvas.drawArc(r, -math.pi / 2, math.pi * 2 * v, false, p..color = color);
  }

  @override
  bool shouldRepaint(_RingPainter o) => o.v != v || o.color != color || o.track != track;
}

/// A label with a value under it.
class Stat extends StatelessWidget {
  const Stat(this.label, this.value, {super.key, this.color, this.caption, this.dot});
  final String label;
  final String value;
  final Color? color;
  final String? caption;
  final Color? dot;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (dot != null) ...[Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)), const SizedBox(width: 6)],
          Flexible(child: Text(label, style: context.text.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis)),
        ]),
        const SizedBox(height: 4),
        FittedBox(
            fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerStart,
            child: Text(value, maxLines: 1, style: context.text.titleMedium!.copyWith(color: color, fontFeatures: tabular))),
        if (caption != null) Text(caption!, style: context.text.labelSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
      ]);
}

/// Page scaffold for lists: comfortable width on tablets, safe areas handled.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.children, this.bottom = 32});
  final List<Widget> children;
  final double bottom;
  @override
  Widget build(BuildContext context) => SafeArea(
        top: false, bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(padding: EdgeInsets.fromLTRB(16, 4, 16, bottom + MediaQuery.paddingOf(context).bottom), children: children),
          ),
        ),
      );
}

/// Money text field. Returns minor units through [parseAmount].
class AmountField extends StatelessWidget {
  const AmountField({super.key, required this.controller, this.label = 'Amount', this.currency = kDefaultCurrency, this.autofocus = false, this.onChanged});
  final TextEditingController controller;
  final String label;
  final String currency;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  @override
  Widget build(BuildContext context) => TextField(
        controller: controller, autofocus: autofocus, onChanged: onChanged,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')), LengthLimitingTextInputFormatter(15)],
        decoration: InputDecoration(labelText: label, prefixText: '$currency '),
      );
}

String editableAmount(int minor) => minor % 100 == 0 ? '${minor ~/ 100}' : (minor / 100).toStringAsFixed(2);

/// A tappable form row showing the current choice.
class PickerField extends StatelessWidget {
  const PickerField({super.key, required this.label, required this.value, required this.onTap, this.leading, this.onClear});
  final String label;
  final String? value;
  final VoidCallback onTap;
  final Widget? leading;
  final VoidCallback? onClear;
  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(14), onTap: onTap,
        child: InputDecorator(
          isEmpty: value == null,
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: leading == null ? null : Padding(padding: const EdgeInsets.only(left: 10, right: 8), child: leading),
            prefixIconConstraints: const BoxConstraints(minHeight: 34, minWidth: 34),
            suffixIcon: onClear != null && value != null
                ? IconButton(tooltip: 'Clear $label', icon: const Icon(Icons.close_rounded, size: 18), onPressed: onClear)
                : Icon(Icons.keyboard_arrow_down_rounded, color: context.colors.muted),
          ),
          child: value == null ? null : Text(value!, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );
}

/// Bottom-sheet chooser for a short list.
Future<T?> choose<T>(BuildContext context, String title, List<T> items, {required String Function(T) label, Widget Function(T)? leading, String? Function(T)? subtitle, T? selected}) =>
    showSheet<T>(
      context,
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 10), child: Align(alignment: AlignmentDirectional.centerStart, child: Text(title, style: context.text.titleLarge))),
          Flexible(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 16), children: [
              for (final x in items)
                ListTile(
                  leading: leading?.call(x), title: Text(label(x)),
                  subtitle: subtitle?.call(x) == null ? null : Text(subtitle!(x)!),
                  trailing: x == selected ? Icon(Icons.check_rounded, color: context.scheme.primary) : null,
                  onTap: () => Navigator.pop(context, x),
                ),
            ]),
          ),
        ]),
      ),
    );

/// Icon and colour choice shared by categories, accounts and goals.
class LookPicker extends StatelessWidget {
  const LookPicker({super.key, required this.icon, required this.color, required this.onIcon, required this.onColor});
  final String icon;
  final int color;
  final ValueChanged<String> onIcon;
  final ValueChanged<int> onColor;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Colour', style: context.text.bodySmall),
        const SizedBox(height: 8),
        Wrap(spacing: 4, runSpacing: 4, children: [
          for (final (i, c) in kPalette.indexed)
            Semantics(
              button: true, selected: c == color, label: 'Colour ${i + 1}',
              child: InkResponse(
                onTap: () => onColor(c),
                child: SizedBox.square(
                  dimension: 40,
                  child: Center(child: Container(
                    width: 30, height: 30,
                    decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle),
                    child: c == color ? const Icon(Icons.check_rounded, size: 18, color: Colors.white) : null,
                  )),
                ),
              ),
            ),
        ]),
        const SizedBox(height: 14),
        Text('Icon', style: context.text.bodySmall),
        const SizedBox(height: 8),
        SizedBox(
          height: 104,
          child: GridView.count(
            crossAxisCount: 2, scrollDirection: Axis.horizontal, mainAxisSpacing: 6, crossAxisSpacing: 6,
            children: [
              for (final k in kPickableIcons)
                Semantics(
                  button: true, selected: k == icon, label: k,
                  child: Material(
                    color: k == icon ? Color(color).withValues(alpha: 0.24) : context.scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(borderRadius: BorderRadius.circular(12), onTap: () => onIcon(k), child: Icon(iconFor(k), size: 22, color: k == icon ? Color(color) : context.colors.muted)),
                  ),
                ),
            ],
          ),
        ),
      ]);
}

/// Scrollable content of a form sheet with its title and save button.
class FormSheet extends StatelessWidget {
  const FormSheet({super.key, required this.title, required this.children, required this.onSave, this.saveLabel = 'Save', this.onDelete});
  final String title;
  final List<Widget> children;
  final VoidCallback? onSave;
  final String saveLabel;
  final VoidCallback? onDelete;
  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
          child: Row(children: [
            Expanded(child: Text(title, style: context.text.titleLarge)),
            if (onDelete != null) IconButton(tooltip: 'Delete', onPressed: onDelete, icon: Icon(Icons.delete_outline_rounded, color: context.scheme.error)),
          ]),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, c) in children.indexed) ...[if (i > 0) const SizedBox(height: 14), c],
            ]),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: SizedBox(width: double.infinity, child: FilledButton(onPressed: onSave, child: Text(saveLabel))),
          ),
        ),
      ]);
}
