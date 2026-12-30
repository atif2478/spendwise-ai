import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/money.dart';
import '../theme.dart';

class ChartSeries {
  const ChartSeries(this.name, this.color, this.values);
  final String name;
  final Color color;
  final List<int> values;
}

enum ChartStyle { bars, line }

/// Bar or line chart. Tap or drag to read a point: its values replace the
/// legend's text, so nothing is hidden under a finger. Screen readers get the
/// figures as text.
class TrendChart extends StatefulWidget {
  const TrendChart({super.key, required this.labels, required this.series, this.style = ChartStyle.bars, this.height = 180, this.pointLabel, this.limit, this.limitLabel});
  final List<String> labels;
  final List<ChartSeries> series;
  final ChartStyle style;
  final double height;

  /// Fuller label for the selected point, e.g. "March 2026".
  final String Function(int index)? pointLabel;

  /// Dashed reference line, such as a budget.
  final int? limit;
  final String? limitLabel;

  @override
  State<TrendChart> createState() => _TrendChartState();
}

class _TrendChartState extends State<TrendChart> with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 650))..forward();
  int? _selected;

  /// Measuring text is the slow part of drawing a chart, so it is done once.
  final _texts = <Object, TextPainter>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clearTexts();
  }

  void _clearTexts() {
    for (final p in _texts.values) {
      p.dispose();
    }
    _texts.clear();
  }

  @override
  void didUpdateWidget(TrendChart old) {
    super.didUpdateWidget(old);
    if (_texts.length > 80) _clearTexts();
    if (old.labels.length != widget.labels.length || old.labels.firstOrNull != widget.labels.firstOrNull) {
      _selected = null;
      _anim.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    _clearTexts();
    super.dispose();
  }

  void _pick(double x, double width) {
    final n = widget.labels.length;
    if (n == 0) return;
    final plot = width - _ChartPainter.axisWidth;
    final i = ((x - _ChartPainter.axisWidth) / plot * n).floor().clamp(0, n - 1);
    if (i != _selected) {
      HapticFeedback.selectionClick();
      setState(() => _selected = i);
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.labels.length;
    final i = _selected != null && _selected! < n ? _selected : null;
    final empty = widget.series.every((s) => s.values.every((v) => v == 0));
    String label(int k) => widget.pointLabel?.call(k) ?? widget.labels[k];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final s in widget.series)
            Expanded(
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 4), child: Container(width: 9, height: 9, decoration: BoxDecoration(color: s.color, borderRadius: BorderRadius.circular(3)))),
                const SizedBox(width: 7),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(i == null ? s.name : '${s.name}, ${label(i)}', style: context.text.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(formatMoney(i == null ? s.values.fold(0, (a, b) => a + b) : s.values[i]),
                      style: context.text.titleSmall!.copyWith(fontFeatures: tabular), maxLines: 1, overflow: TextOverflow.ellipsis),
                ])),
              ]),
            ),
        ]),
      ),
      const SizedBox(height: 10),
      Semantics(
        label: [
          for (var k = 0; k < n; k++)
            if (widget.series.any((s) => s.values[k] != 0)) '${label(k)}: ${widget.series.map((s) => '${s.name} ${formatMoney(s.values[k])}').join(', ')}',
        ].join('. '),
        child: LayoutBuilder(
          builder: (context, box) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _pick(d.localPosition.dx, box.maxWidth),
            onHorizontalDragUpdate: (d) => _pick(d.localPosition.dx, box.maxWidth),
            child: RepaintBoundary(child: Stack(alignment: Alignment.center, children: [
              AnimatedBuilder(
                animation: _anim,
                builder: (_, _) => CustomPaint(
                  size: Size(box.maxWidth, widget.height),
                  painter: _ChartPainter(
                    labels: widget.labels, series: widget.series, style: widget.style, selected: i,
                    t: MediaQuery.disableAnimationsOf(context) ? 1 : Curves.easeOutCubic.transform(_anim.value),
                    grid: context.colors.border, muted: context.colors.muted, surface: context.colors.card,
                    highlight: context.colors.track.withValues(alpha: 0.55), limit: widget.limit, limitLabel: widget.limitLabel,
                    scaler: MediaQuery.textScalerOf(context), texts: _texts,
                  ),
                ),
              ),
              if (empty) Text('Nothing recorded for this period', style: context.text.bodySmall),
            ])),
          ),
        ),
      ),
    ]);
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({required this.labels, required this.series, required this.style, required this.selected, required this.t, required this.grid, required this.muted, required this.surface, required this.highlight, required this.limit, required this.limitLabel, required this.scaler, required this.texts});
  final List<String> labels;
  final List<ChartSeries> series;
  final ChartStyle style;
  final int? selected;
  final double t;
  final Color grid, muted, surface, highlight;
  final int? limit;
  final String? limitLabel;
  final TextScaler scaler;
  final Map<Object, TextPainter> texts;

  static const axisWidth = 40.0;
  static const _bottom = 24.0;

  /// The next round number at or above [v]: 1, 2, 2.5 or 5 times a power of ten.
  static double _nice(double v) {
    if (v <= 0) return 1;
    final p = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
    for (final m in const [1, 2, 2.5, 5, 10]) {
      if (v <= m * p) return m * p;
    }
    return 10 * p;
  }

  TextPainter _text(String s, {bool strong = false}) => texts[(s, strong, muted)] ??= TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontFamily: 'Inter', fontSize: 11, color: muted, fontWeight: strong ? FontWeight.w700 : FontWeight.w500, fontFeatures: tabular)),
      textDirection: TextDirection.ltr, textScaler: scaler.clamp(maxScaleFactor: 1.3))
    ..layout();

  @override
  void paint(Canvas canvas, Size size) {
    final n = labels.length;
    if (n == 0) return;
    final all = [for (final s in series) ...s.values, ?limit];
    final hi = all.fold(0, math.max), lo = all.fold(0, math.min);
    const ticks = 4;
    final step = _nice(math.max((hi - lo) / ticks, 25000));
    final top = (hi / step).ceil() * step, bottom = (lo / step).floor() * step;
    final range = top - bottom == 0 ? step : top - bottom;
    final plotH = size.height - _bottom - 6;
    double y(num v) => 6 + (top - v) / range * plotH;
    final slot = (size.width - axisWidth) / n;
    double cx(int i) => axisWidth + slot * (i + 0.5);

    if (selected != null) {
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(axisWidth + slot * selected!, 0, slot, size.height - _bottom + 2), const Radius.circular(8)), Paint()..color = highlight);
    }
    for (var v = bottom; v <= top + 1; v += step) {
      canvas.drawLine(Offset(axisWidth, y(v)), Offset(size.width, y(v)), Paint()..color = grid..strokeWidth = 1);
      final p = _text(formatCompact(v.round()));
      p.paint(canvas, Offset(axisWidth - 8 - p.width, y(v) - p.height / 2));
    }

    if (style == ChartStyle.bars) {
      final k = series.length;
      final w = math.min(18.0, (slot * 0.72 - 2 * (k - 1)) / k).clamp(1.5, 18.0);
      for (var i = 0; i < n; i++) {
        final left = cx(i) - (w * k + 2 * (k - 1)) / 2;
        for (var s = 0; s < k; s++) {
          final v = series[s].values[i] * t;
          if (v == 0) continue;
          final r = Radius.circular(math.min(4, w / 2));
          final a = y(v), b = y(0);
          final rect = Rect.fromLTRB(left + s * (w + 2), math.min(a, b), left + s * (w + 2) + w, math.max(math.max(a, b), math.min(a, b) + 1.5));
          canvas.drawRRect(v > 0 ? RRect.fromRectAndCorners(rect, topLeft: r, topRight: r) : RRect.fromRectAndCorners(rect, bottomLeft: r, bottomRight: r), Paint()..color = series[s].color);
        }
      }
    } else {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, -4, axisWidth + (size.width - axisWidth) * t, size.height + 8));
      for (final s in series) {
        final line = Path();
        for (var i = 0; i < n; i++) {
          final p = Offset(cx(i), y(s.values[i]));
          if (i == 0) {
            line.moveTo(p.dx, p.dy);
          } else {
            line.lineTo(p.dx, p.dy);
          }
        }
        if (series.length == 1 && n > 1) {
          final area = Path.from(line)..lineTo(cx(n - 1), y(0))..lineTo(cx(0), y(0))..close();
          canvas.drawPath(area, Paint()..color = s.color.withValues(alpha: 0.12));
        }
        canvas.drawPath(line, Paint()..style = PaintingStyle.stroke..strokeWidth = 2..strokeJoin = StrokeJoin.round..strokeCap = StrokeCap.round..color = s.color);
        final i = selected ?? n - 1;
        final dot = Offset(cx(i), y(s.values[i]));
        canvas.drawCircle(dot, 6.5, Paint()..color = surface);
        canvas.drawCircle(dot, 4.5, Paint()..color = s.color);
      }
      canvas.restore();
    }

    if (limit != null) {
      final yy = y(limit!);
      for (var x = axisWidth; x < size.width; x += 10) {
        canvas.drawLine(Offset(x, yy), Offset(math.min(x + 6, size.width), yy), Paint()..color = muted..strokeWidth = 1.5);
      }
      if (limitLabel != null) {
        final p = _text(limitLabel!, strong: true);
        final at = Offset(size.width - p.width, yy > 22 ? yy - p.height - 3 : yy + 4);
        canvas.drawRect((at & p.size).inflate(2), Paint()..color = surface);
        p.paint(canvas, at);
      }
    }

    // Skip labels rather than let them collide.
    final widest = labels.map((l) => _text(l).width).fold(0.0, math.max);
    final every = math.max(1, ((widest + 8) / slot).ceil());
    for (var i = 0; i < n; i++) {
      if (i != selected && (i % every != 0 || (selected != null && (i - selected!).abs() < every))) continue;
      final p = _text(labels[i], strong: i == selected);
      p.paint(canvas, Offset((cx(i) - p.width / 2).clamp(axisWidth - 4, size.width - p.width), size.height - _bottom + 8));
    }
  }

  @override
  bool shouldRepaint(_ChartPainter o) =>
      o.t != t || o.selected != selected || o.series != series || o.labels != labels || o.style != style || o.grid != grid || o.limit != limit || o.limitLabel != limitLabel || o.scaler != scaler;
}

class DonutSlice {
  const DonutSlice(this.id, this.label, this.color, this.value);
  final int? id;
  final String label;
  final Color color;
  final int value;
}

/// Keeps the five largest slices and folds the rest into "Everything else".
List<DonutSlice> foldSlices(List<DonutSlice> slices, Color restColor, {int keep = 5}) {
  final list = slices.where((s) => s.value > 0).toList();
  if (list.length <= keep + 1) return list;
  return [
    ...list.take(keep),
    DonutSlice(-1, 'Everything else', restColor, list.skip(keep).fold(0, (a, s) => a + s.value)),
  ];
}

/// Donut with its own readable legend. Tap a slice or a row to select it.
class DonutChart extends StatefulWidget {
  const DonutChart({super.key, required this.slices, this.onOpen, this.caption = 'Total'});
  final List<DonutSlice> slices;
  final ValueChanged<DonutSlice>? onOpen;
  final String caption;
  @override
  State<DonutChart> createState() => _DonutChartState();
}

class _DonutChartState extends State<DonutChart> {
  int? _sel;
  static const _size = 156.0;

  void _tap(Offset p, int total) {
    final d = p - const Offset(_size / 2, _size / 2);
    if (d.distance < 40 || d.distance > _size / 2 + 6) return setState(() => _sel = null);
    var a = math.atan2(d.dy, d.dx) + math.pi / 2;
    if (a < 0) a += math.pi * 2;
    var sum = 0.0;
    for (var i = 0; i < widget.slices.length; i++) {
      sum += widget.slices[i].value / total * math.pi * 2;
      if (a <= sum) {
        HapticFeedback.selectionClick();
        return setState(() => _sel = _sel == i ? null : i);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final slices = widget.slices;
    final total = slices.fold(0, (a, s) => a + s.value);
    if (total == 0) {
      return SizedBox(height: 120, child: Center(child: Text('Nothing recorded for this period', style: context.text.bodySmall)));
    }
    final sel = _sel != null && _sel! < slices.length ? _sel : null;
    final ring = GestureDetector(
      onTapDown: (d) => _tap(d.localPosition, total),
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 800),
        curve: Curves.easeOutCubic,
        builder: (_, t, child) => CustomPaint(size: const Size.square(_size), painter: _DonutPainter(slices, total, sel, t), child: child),
        child: SizedBox.square(
          dimension: _size,
          child: Padding(
            padding: const EdgeInsets.all(34),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(sel == null ? widget.caption : formatPercent(slices[sel].value / total * 100), style: context.text.bodySmall),
                Text(formatCompact(sel == null ? total : slices[sel].value), style: context.text.titleLarge!.copyWith(fontFeatures: tabular)),
                Text(kDefaultCurrency, style: context.text.labelSmall),
              ]),
            ),
          ),
        ),
      ),
    );
    final legend = Column(mainAxisSize: MainAxisSize.min, children: [
      for (final (i, s) in slices.indexed)
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => s.id == -1 || widget.onOpen == null ? setState(() => _sel = _sel == i ? null : i) : widget.onOpen!(s),
          child: Opacity(
            opacity: sel == null || sel == i ? 1 : 0.45,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
              child: Row(children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: s.color, borderRadius: BorderRadius.circular(3))),
                const SizedBox(width: 8),
                Expanded(child: Text(s.label, style: context.text.bodyMedium!.copyWith(fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 6),
                Text(formatPercent(s.value / total * 100), style: context.text.bodySmall!.copyWith(fontFeatures: tabular)),
              ]),
            ),
          ),
        ),
    ]);
    return LayoutBuilder(
      builder: (_, box) => box.maxWidth < 300 || MediaQuery.textScalerOf(context).scale(10) > 14
          ? Column(children: [ring, const SizedBox(height: 12), legend])
          : Row(children: [ring, const SizedBox(width: 16), Expanded(child: legend)]),
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter(this.slices, this.total, this.selected, this.t);
  final List<DonutSlice> slices;
  final int total;
  final int? selected;
  final double t;
  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 20.0;
    final r = size.shortestSide / 2 - stroke / 2 - 3;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: r);
    final gap = slices.length > 1 ? 2.5 / r : 0.0;
    var a = -math.pi / 2;
    for (final (i, s) in slices.indexed) {
      final sweep = s.value / total * math.pi * 2 * t;
      final on = selected == i;
      canvas.drawArc(rect, a + gap / 2, math.max(sweep - gap, 0.01), false,
          Paint()..style = PaintingStyle.stroke..strokeWidth = on ? stroke + 6 : stroke..color = selected == null || on ? s.color : s.color.withValues(alpha: 0.35));
      a += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter o) => o.t != t || o.selected != selected || o.slices != slices;
}
