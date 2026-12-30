import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';

enum CharacterMood { idle, thinking, talking, happy }

/// The assistant's host: one picture, moved by bending it slightly.
///
/// The picture is stretched over a fine grid whose points move a little: he
/// breathes, tilts and turns his head. Only the eyes (blinking) and the mouth
/// (talking) use extra pieces, kept in the same file under the picture.
class AssistantCharacter extends StatefulWidget {
  const AssistantCharacter({super.key, this.mood = CharacterMood.idle, this.size = 160, this.closeUp = false});
  final CharacterMood mood;
  final double size;

  /// Head and shoulders only, for small sizes.
  final bool closeUp;

  /// Loads the picture ahead of time, so he is there when the page opens.
  static Future<void> preload() => _Picture.load().then<void>((_) {}, onError: (Object e) => debugPrint('The character did not load: $e'));

  @override
  State<AssistantCharacter> createState() => _AssistantCharacterState();
}

/// Decoded once and shared by every place that shows him.
class _Picture {
  _Picture(ui.Image image)
      : paint = (Paint()
          ..shader = ui.ImageShader(image, TileMode.clamp, TileMode.clamp, Matrix4.identity().storage, filterQuality: FilterQuality.medium));
  final Paint paint;

  static _Picture? ready;
  static Future<_Picture>? _loading;
  static Future<_Picture> load() => _loading ??= _load();

  static Future<_Picture> _load() async {
    try {
      final data = await rootBundle.load('assets/host/host.webp');
      final codec = await ui.instantiateImageCodec(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      return ready = _Picture((await codec.getNextFrame()).image);
    } catch (_) {
      _loading = null; // Try again next time he is shown.
      rethrow;
    }
  }
}

double _smooth(double a, double b, double v) {
  final t = ((v - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

double _hill(double x, double y, double cx, double cy, double rx, double ry) => math.exp(-math.pow((x - cx) / rx, 2) - math.pow((y - cy) / ry, 2));

/// How the picture is bent right now, in pixels of the original picture.
class _Pose {
  double breath = 0, tilt = 0, turn = 0, nod = 0, hair = 0, hand = 0;
  int mouth = 0, lid = 0;
}

/// A grid over one rectangle of the original picture. How strongly each point
/// follows each movement never changes, so it is worked out once.
class _Mesh {
  _Mesh(Rect area, Offset texture, int cols, int rows)
      : _n = (cols + 1) * (rows + 1),
        _rest = Float32List((cols + 1) * (rows + 1) * 2),
        _at = Float32List((cols + 1) * (rows + 1) * 2),
        _tex = Float32List((cols + 1) * (rows + 1) * 2),
        _weights = Float32List((cols + 1) * (rows + 1) * 5),
        _index = Uint16List(cols * rows * 6) {
    var i = 0;
    for (var r = 0; r <= rows; r++) {
      for (var c = 0; c <= cols; c++, i++) {
        final x = area.left + area.width * c / cols, y = area.top + area.height * r / rows;
        _rest[i * 2] = x;
        _rest[i * 2 + 1] = y;
        _tex[i * 2] = texture.dx + (x - area.left) * _scale;
        _tex[i * 2 + 1] = texture.dy + (y - area.top) * _scale;
        final head = 1 - _smooth(700, 900, y);
        _weights.setAll(i * 5, [
          head,
          _hill(x, y, 545, 560, 190, 230), // How far forward: the nose moves more than the ear.
          _hill(x, y, 600, 1000, 480, 300), // Chest and shoulders.
          head * ((560 - y) / 400).clamp(0.0, 1.0), // Top of the hair.
          _hill(x, y, 520, 1190, 150, 150), // Hand.
        ]);
      }
    }
    var k = 0;
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final a = r * (cols + 1) + c, b = a + cols + 1;
        for (final v in [a, a + 1, b, a + 1, b + 1, b]) {
          _index[k++] = v;
        }
      }
    }
  }

  /// The stored picture is smaller than the original by this much.
  static const _scale = 0.6;
  final int _n;
  final Float32List _rest, _at, _tex, _weights;
  final Uint16List _index;

  void draw(Canvas canvas, _Pose p, Paint paint) {
    // The head turns around the neck.
    const px = 620.0, py = 800.0;
    final cos = math.cos(p.tilt) - 1, sin = math.sin(p.tilt);
    for (var i = 0; i < _n; i++) {
      final x = _rest[i * 2], y = _rest[i * 2 + 1];
      final w = i * 5;
      final head = _weights[w], front = _weights[w + 1], chest = _weights[w + 2];
      final dx = x - px, dy = y - py;
      _at[i * 2] = x + head * (dx * cos - dy * sin) + p.turn * (front + head * 0.3) + p.hair * _weights[w + 3];
      _at[i * 2 + 1] = y + head * (dx * sin + dy * cos) - p.breath * math.max(chest, head) + p.nod * (front * 0.7 + head * 0.3) + p.hand * _weights[w + 4];
    }
    final vertices = ui.Vertices.raw(ui.VertexMode.triangles, _at, textureCoordinates: _tex, indices: _index);
    canvas.drawVertices(vertices, BlendMode.srcOver, paint);
    vertices.dispose();
  }

  static final body = _Mesh(const Rect.fromLTRB(60, 140, 1100, 1460), Offset.zero, 26, 40);
  static const _mouthArea = Rect.fromLTRB(440, 600, 690, 776), _eyeArea = Rect.fromLTRB(436, 450, 712, 546);

  /// From nearly closed to wide open.
  static final mouths = [
    for (final at in const [Offset(0, 802), Offset(160, 802), Offset(320, 802), Offset(0, 918)]) _Mesh(_mouthArea, at, 8, 6),
  ];

  /// Half closed and closed.
  static final lids = [for (final at in const [Offset(160, 918), Offset(336, 918)]) _Mesh(_eyeArea, at, 8, 4)];
}

class _AssistantCharacterState extends State<AssistantCharacter> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _pose = _Pose();
  final _frame = ValueNotifier(0);
  Duration _last = Duration.zero;
  bool _still = false;

  // Each eases towards its target, so moods flow into each other.
  double _t = 0, _think = 0, _talk = 0, _mouth = 0, _happy = 0, _bounce = 0;
  double _hop = 0;

  @override
  void initState() {
    super.initState();
    if (_Picture.ready == null) {
      unawaited(AssistantCharacter.preload().then((_) {
        if (mounted) _frame.value++;
      }));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
      _ticker.stop();
    } else if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  @override
  void didUpdateWidget(AssistantCharacter old) {
    super.didUpdateWidget(old);
    if (old.mood != widget.mood && widget.mood == CharacterMood.happy) _bounce = 1;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  void _tick(Duration now) {
    final dt = math.min((now - _last).inMicroseconds / 1e6, 0.05);
    _last = now;
    if (_Picture.ready == null) return;
    _t += dt;
    double to(double from, double target, double speed) => from + (target - from) * (1 - math.exp(-speed * dt));
    final mood = widget.mood;
    _think = to(_think, mood == CharacterMood.thinking ? 1 : 0, 5);
    _talk = to(_talk, mood == CharacterMood.talking ? 1 : 0, 6);
    _happy = to(_happy, mood == CharacterMood.happy ? 1 : 0, 8);
    // Three uneven waves look like syllables rather than a metronome.
    final speech = (math.sin(_t * 15) + math.sin(_t * 9.3 + 1) + math.sin(_t * 23 + 2)) / 3;
    _mouth = to(_mouth, switch (mood) { CharacterMood.talking => (0.45 + speech * 0.85).clamp(0.0, 1.0), CharacterMood.happy => 0.9, _ => 0 }, 26);
    _bounce = math.max(0, _bounce - dt / 1.2);
    _hop = math.sin((1 - _bounce) * math.pi * 3).abs() * _bounce;

    _pose
      ..breath = math.sin(_t * 1.7) * 5
      ..tilt = math.sin(_t * 0.8) * 0.02 + _think * 0.05 + _talk * math.sin(_t * 2.6) * 0.022 - _happy * 0.03
      ..turn = math.sin(_t * 0.55 + 1) * 13 * (1 - _think) + _think * (12 + math.sin(_t * 1.1) * 8) + _talk * math.sin(_t * 1.9) * 6
      ..nod = _talk * math.sin(_t * 4.3) * 5 - _think * 7 - _happy * 5
      ..hair = math.sin(_t * 0.8 - 0.9) * 5 + _hop * 6
      ..hand = math.sin(_t * 1.7 - 0.6) * 3 - _hop * 8
      ..mouth = _mouth < 0.12 ? 0 : (_mouth * 4).ceil().clamp(1, 4);
    // A blink every few seconds, now and then a double one.
    final c = _t % 8.3;
    final since = [2.1, 5.6, 5.95].map((at) => c - at).firstWhere((d) => d >= 0 && d < 0.18, orElse: () => -1);
    _pose.lid = since < 0 ? 0 : since < 0.045 || since > 0.13 ? 1 : 2;
    _frame.value++;
  }

  @override
  Widget build(BuildContext context) => Semantics(
        image: true,
        label: 'Your assistant',
        child: RepaintBoundary(
          child: CustomPaint(size: Size(widget.size, widget.size * 1.05), painter: _CharacterPainter(this, _frame, context.isDark, widget.closeUp)),
        ),
      );
}

/// Works on a 200 by 210 grid, then scales. He stands inside the disc while his
/// head rises over its edge.
class _CharacterPainter extends CustomPainter {
  _CharacterPainter(this.of, Listenable frame, this.dark, this.closeUp) : super(repaint: frame);
  final _AssistantCharacterState of;
  final bool dark, closeUp;

  static final _circle = Rect.fromCircle(center: const Offset(100, 116), radius: 92);
  static final _clip = Path()
    ..addOval(_circle)
    ..addRect(const Rect.fromLTRB(-30, -40, 230, 116));
  static Paint _disc(List<Color> colors) => Paint()
    ..shader = RadialGradient(center: const Alignment(-0.35, -0.5), radius: 1.15, colors: colors).createShader(_circle);
  static final _darkDisc = _disc(const [Color(0xFF4ED8B8), Color(0xFF1C6F6A)]), _lightDisc = _disc(const [Color(0xFFB4F0E1), Color(0xFF3FB59F)]);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 200);
    canvas.drawOval(_circle, dark ? _darkDisc : _lightDisc);
    final picture = _Picture.ready;
    if (picture != null) {
      final p = of._pose;
      canvas.clipPath(_clip);
      canvas.translate(100, 5 - of._hop * 7);
      canvas.scale(closeUp ? 0.232 : 0.17);
      canvas.translate(closeUp ? -618 : -590, -162);
      _Mesh.body.draw(canvas, p, picture.paint);
      if (p.lid > 0) _Mesh.lids[p.lid - 1].draw(canvas, p, picture.paint);
      if (p.mouth > 0) _Mesh.mouths[p.mouth - 1].draw(canvas, p, picture.paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CharacterPainter o) => o.dark != dark || o.closeUp != closeUp || o.of != of;
}
