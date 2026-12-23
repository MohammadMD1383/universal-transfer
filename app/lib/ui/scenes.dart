/// Moving pictures: what the app is doing and what the person should do with
/// the devices. Each one paints on its own layer and builds nothing per frame.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'look.dart';
import 'motion.dart';

final Map<(IconData, double, Color), TextPainter> _glyphs = {};

void glyph(Canvas c, IconData i, Offset at, double size, Color color) {
  if (_glyphs.length > 200) _glyphs.clear();
  final t = _glyphs[(i, size, color)] ??= TextPainter(
    textDirection: TextDirection.ltr,
    text: TextSpan(
      text: String.fromCharCode(i.codePoint),
      style: TextStyle(fontFamily: i.fontFamily, package: i.fontPackage, fontSize: size, height: 1, color: color),
    ),
  )..layout();
  t.paint(c, at - Offset(t.width / 2, t.height / 2));
}

typedef Paints = void Function(Canvas c, Size s, double t, Look l);

class _Scene extends CustomPainter {
  _Scene(this.paints, this.look, this.time) : super(repaint: time);
  final Paints paints;
  final Look look;
  final ValueNotifier<double> time;
  @override
  void paint(Canvas c, Size s) => paints(c, s, time.value, look);
  @override
  bool shouldRepaint(_Scene o) => o.paints != paints || o.look != look;
}

/// Calls [paint] with the seconds since it started. With [until] it rests
/// after that long, and starts again when [wake] changes.
class Moving extends StatefulWidget {
  const Moving({super.key, required this.paint, this.height, this.still = 1, this.until, this.wake, this.child});
  final Paints paint;
  final double? height;

  /// The moment to show when nothing may move.
  final double still;
  final double? until;
  final Object? wake;
  final Widget? child;
  @override
  State<Moving> createState() => _MovingState();
}

class _MovingState extends State<Moving> with SingleTickerProviderStateMixin {
  late final Ticker _t = createTicker(_tick);
  final _time = ValueNotifier(0.0);

  void _tick(Duration d) {
    final s = d.inMicroseconds / 1e6;
    _time.value = s;
    if (widget.until case final end? when s >= end) _t.stop();
  }

  void _go() {
    if (calm(context)) {
      _t.stop();
      _time.value = widget.still;
    } else if (!_t.isActive) {
      _t.start();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _go();
  }

  @override
  void didUpdateWidget(Moving old) {
    super.didUpdateWidget(old);
    if (old.wake != widget.wake || old.until != widget.until) {
      _t.stop();
      _go();
    }
  }

  @override
  void dispose() {
    _t.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: Size(double.infinity, widget.height ?? double.infinity),
          painter: _Scene(widget.paint, Look.of(context), _time),
          child: widget.child,
        ),
      );
}

double _ramp(double t, double a, double b) => ((t - a) / (b - a)).clamp(0.0, 1.0);
double _soft(double t, double a, double b) => Curves.easeInOutCubic.transform(_ramp(t, a, b));

/// One circle line. As two halves, because the renderer leaves a faint square
/// around large circles that it draws in one piece.
void ring(Canvas c, Offset at, double r, Paint p) {
  final box = Rect.fromCircle(center: at, radius: r);
  c.drawPath(Path()..addArc(box, 0, pi)..addArc(box, pi, pi), p);
}

/// Rings that leave [at], one every [gap] seconds, [count] of them at once.
void rings(Canvas c, Offset at, double t, Color color, {double from = 34, double to = 220, double gap = 1.1, int count = 3, double strength = .5}) {
  final p = Paint()..style = PaintingStyle.stroke;
  for (var i = 0; i < count; i++) {
    final x = (t / gap - i) / count;
    if (x < 0) continue;
    final q = x % 1, r = from + (to - from) * Curves.easeOut.transform(q);
    p
      ..color = color.withValues(alpha: strength * (1 - q) * min(1, q * 8))
      ..strokeWidth = 2.5 - 1.5 * q;
    ring(c, at, r, p);
  }
}

/// Dots along a straight path. [flow] moves them, in pixels.
void dots(Canvas c, Offset a, Offset b, Color color, {double flow = 0, double r = 1.8, double gap = 13}) {
  final len = (b - a).distance;
  if (len < 1) return;
  final u = (b - a) / len, p = Paint()..color = color;
  for (var x = flow % gap; x <= len; x += gap) {
    c.drawCircle(a + u * x, r, p);
  }
}

void _device(Canvas c, Offset at, Size s, Color line, Color fill, {double turn = 0, bool wide = false}) {
  c
    ..save()
    ..translate(at.dx, at.dy)
    ..rotate(turn);
  final r = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: s.width, height: s.height), Radius.circular(wide ? 8 : 12));
  final stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3
    ..strokeCap = StrokeCap.round
    ..color = line;
  c
    ..drawRRect(r, Paint()..color = fill)
    ..drawRRect(r, stroke);
  if (wide) {
    c.drawLine(Offset(-s.width / 2 - 12, s.height / 2 + 7), Offset(s.width / 2 + 12, s.height / 2 + 7), stroke..strokeWidth = 5);
  } else {
    c.drawLine(Offset(-7, -s.height / 2 + 9), Offset(7, -s.height / 2 + 9), stroke..strokeWidth = 2.5);
  }
  c.restore();
}

/// Plug it in, and it flows.
void cableScene(Canvas c, Size s, double t, Look l, {required bool sending, required Color fill}) {
  final x = t % 5, w = min(s.width, 380.0), mid = Offset(s.width / 2, s.height / 2);
  final phone = mid + Offset(-w / 2 + 40, 0), pc = mid + Offset(w / 2 - 66, -6);
  final port = phone + const Offset(28, 0);
  final inn = _soft(x, .3, 1) - _soft(x, 4.4, 4.95);
  final plug = port + Offset(52 * (1 - inn), 14 * (1 - inn));
  final live = _ramp(x, 1.05, 1.3) - _ramp(x, 4.1, 4.4);
  final from = pc + const Offset(-50, 10), way = l.way(sending);
  final path = Path()
    ..moveTo(from.dx, from.dy)
    ..cubicTo(from.dx - 40, from.dy + 44, plug.dx + 74, plug.dy + 40, plug.dx + 16, plug.dy);
  final cord = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = 5
    ..color = Color.lerp(l.track, way, live * .45)!;
  c.drawPath(path, cord);
  c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: plug + const Offset(8, 0), width: 20, height: 15), const Radius.circular(4)),
      Paint()..color = l.out);
  _device(c, phone, const Size(54, 100), l.out, fill);
  _device(c, pc, const Size(98, 66), l.out, fill, wide: true);
  if (live <= 0) return;
  final m = path.computeMetrics().first, p = Paint()..color = way.withValues(alpha: live);
  // The path runs from the computer to the phone.
  for (var i = 0; i < 5; i++) {
    var q = (x * .55 + i / 5) % 1;
    if (sending) q = 1 - q;
    c.drawCircle(m.getTangentForOffset(m.length * q)!.position, 5, p);
  }
}

/// Two phones seen from the side, screens outward, backs coming together.
void touchScene(Canvas c, Size s, double t, Look l, {required Color fill}) {
  final x = t % 3.6, mid = Offset(s.width / 2, s.height / 2);
  final near = _soft(x, .2, 1) - _soft(x, 2.8, 3.5), gap = 64 - 48 * near, tilt = .24 * (1 - near);
  if (x > .95) rings(c, mid, (x - .95) * 1.3, l.out, from: 24, to: 84, gap: .55, strength: .8 * (1 - _ramp(x, 2.5, 3.1)));
  for (final (side, color) in [(-1.0, l.out), (1.0, l.intoText)]) {
    c
      ..save()
      ..translate(mid.dx + side * gap, mid.dy)
      ..rotate(side * tilt)
      ..scale(side, 1);
    final body = RRect.fromRectAndRadius(const Rect.fromLTRB(-9, -58, 9, 58), const Radius.circular(8));
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = color;
    c
      // The camera, so that the back is recognised.
      ..drawRRect(RRect.fromRectAndRadius(const Rect.fromLTRB(-14, -46, -6, -26), const Radius.circular(3)), Paint()..color = color)
      ..drawRRect(body, Paint()..color = fill)
      ..drawRRect(body, line)
      // The screen, lit.
      ..drawLine(const Offset(15, -42), const Offset(15, 42), line..color = color.withValues(alpha: .35))
      ..restore();
  }
}

/// A row of bars. [level] gives the height of each, from 0 to 1.
void bars(Canvas c, Size s, Color color, double Function(int i, int n) level) {
  final n = (min(s.width, 520) / 11).floor(), left = (s.width - n * 11 + 5) / 2;
  final p = Paint()..color = color;
  for (var i = 0; i < n; i++) {
    final h = max(5.0, s.height * level(i, n).clamp(0, 1));
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(left + i * 11, (s.height - h) / 2, 6, h), const Radius.circular(3)), p);
  }
}

/// What the speaker is playing.
class SoundWave extends StatelessWidget {
  const SoundWave({super.key, required this.playing});
  final bool playing;
  static void _play(Canvas c, Size s, double t, Look l) => bars(c, s, l.out, (i, n) {
        final x = i / n, hump = sin(x * pi);
        return min(1, t * 2) * hump * (.25 + .75 * (sin(t * 7 + i * .9) * sin(t * 4.3 - i * .47)).abs());
      });
  static void _rest(Canvas c, Size s, double t, Look l) => bars(c, s, l.track, (_, _) => 0);
  @override
  Widget build(BuildContext context) =>
      Moving(key: ValueKey(playing), height: 120, paint: playing ? _play : _rest, still: .6, until: playing ? null : 0);
}

/// What the microphone hears, newest in the middle.
class HeardWave extends StatefulWidget {
  const HeardWave(this.level, {super.key});
  final double level;
  @override
  State<HeardWave> createState() => _HeardWaveState();
}

class _HeardWaveState extends State<HeardWave> {
  final List<double> _past = List.filled(40, 0, growable: true);
  double _at = 0;
  void _paint(Canvas c, Size s, double t, Look l) {
    if (t < _at) _at = t;
    while (t - _at > .045) {
      _at += .045;
      _past
        ..removeLast()
        ..insert(0, _past.first + (widget.level - _past.first) * .6);
    }
    bars(c, s, l.into, (i, n) {
      final d = (i - n / 2).abs().round();
      return d < _past.length ? _past[d] * (1 - d / _past.length) : 0;
    });
  }

  @override
  Widget build(BuildContext context) => Moving(height: 120, paint: _paint);
}

/// The app's mark, two arrows that pass each other, while it starts.
class Opening extends StatelessWidget {
  const Opening({super.key});
  @override
  Widget build(BuildContext context) => Center(
        child: Semantics(
          label: 'Starting',
          child: SizedBox.square(
            dimension: 120,
            child: Moving(paint: (c, s, t, l) {
              for (final (y, sign, color) in [(.36, 1.0, l.out), (.64, -1.0, l.into)]) {
                final q = t % 1.3 / 1.3, x = (Curves.easeOutCubic.transform(_ramp(q, 0, .5)) - 1 + Curves.easeInCubic.transform(_ramp(q, .6, 1))) * sign;
                final a = (1 - x.abs()).clamp(0.0, 1.0);
                glyph(c, sign > 0 ? Icons.arrow_forward_rounded : Icons.arrow_back_rounded, Offset(s.width * (.5 + x * .4), s.height * y), 60,
                    color.withValues(alpha: (a * 10).round() / 10));
              }
            }, still: .7),
          ),
        ),
      );
}
