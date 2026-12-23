import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../activity.dart';
import 'look.dart';
import 'motion.dart';
import 'scenes.dart';
import 'shell.dart' show osIcon;

/// The way between the two devices, with what is travelling on it. It shows
/// the real state: the head stands at the real share, and the stream behind it
/// runs faster on a faster link.
class Lane extends StatefulWidget {
  const Lane({super.key, required this.a, required this.icon, required this.mine});
  final Activity a;

  /// The thing on its way.
  final IconData icon;

  /// The system of this device.
  final String mine;
  @override
  State<Lane> createState() => _LaneState();
}

class _LaneState extends State<Lane> with SingleTickerProviderStateMixin {
  late final Ticker _t = createTicker(_tick);
  final _beat = ValueNotifier(0);
  Duration _last = Duration.zero;
  double _time = 0, _flow = 0, _share = 0, _end = 0;

  Activity get a => widget.a;
  double get _target => a.state == TransferState.done ? 1 : a.progress?.fraction ?? 0;

  /// While drawing would slow the transfer down, the picture only moves when
  /// there is news, a few times a second.
  final _since = Stopwatch();
  bool get _spare => Pace.heavy && a.state == TransferState.running;

  void _tick(Duration d) {
    final dt = min(.05, (d - _last).inMicroseconds / 1e6);
    _last = d;
    _step(dt);
    if (_spare && _t.isActive) {
      _t.stop();
      _since
        ..reset()
        ..start();
    }
  }

  void _step(double dt) {
    _time += dt;
    final rate = a.progress?.bytesPerSecond ?? 0;
    _flow += dt * (a.state == TransferState.running ? 40 + 34 * (log(max(rate, 1e4) / 1e4) / ln10) : 46);
    _share += (_target - _share) * (1 - exp(-dt * (a.state == TransferState.done ? 14 : 8)));
    if (!a.active && (a.state != TransferState.done || _share > .985)) {
      if (a.state == TransferState.done) _share = 1;
      _end = min(1, _end + dt / .8);
      if (_end == 1) _t.stop();
    }
    _beat.value++;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _go();
  }

  @override
  void didUpdateWidget(Lane old) {
    super.didUpdateWidget(old);
    _go();
  }

  void _go() {
    if (calm(context)) {
      _t.stop();
      _share = _target;
      _end = a.active ? 0 : 1;
      _beat.value++;
    } else if (!_t.isActive && _spare && _since.isRunning) {
      final dt = min(.25, _since.elapsedMicroseconds / 1e6);
      _since.reset();
      _step(dt);
    } else if (!_t.isActive && _end < 1) {
      _last = Duration.zero;
      _t.start();
    }
  }

  @override
  void dispose() {
    _t.dispose();
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
        label: a.state == TransferState.running ? 'Progress' : null,
        value: a.state == TransferState.running ? '${(_target * 100).floor()}%' : null,
        child: RepaintBoundary(
          child: CustomPaint(
            size: const Size(double.infinity, 76),
            painter: _LanePainter(this, Look.of(context), Theme.of(context).colorScheme),
          ),
        ),
      );
}

class _LanePainter extends CustomPainter {
  _LanePainter(this.s, this.l, this.c) : super(repaint: s._beat);
  final _LaneState s;
  final Look l;
  final ColorScheme c;

  @override
  void paint(Canvas canvas, Size size) {
    final a = s.a, y = size.height / 2, w = size.width;
    const r = 20.0, edge = 26.0;
    final me = Offset(edge, y), peer = Offset(w - edge, y);
    final (from, to) = a.sending ? (me, peer) : (peer, me);
    final sign = a.sending ? 1.0 : -1.0;
    final start = from + Offset(sign * (r + 10), 0), stop = to - Offset(sign * (r + 10), 0);
    final way = l.way(a.sending), ink = l.onWay(a.sending);
    final done = a.state == TransferState.done, bad = !a.active && !done;
    final end = s._end;

    void place(Offset at, IconData icon, Color ring, Color fill, Color line) {
      canvas
        ..drawCircle(at, r, Paint()..color = fill)
        ..drawCircle(at, r, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = ring);
      glyph(canvas, icon, at, 20, line);
    }

    // The empty road.
    dots(canvas, start, stop, l.track, r: 1.6);

    if (a.state == TransferState.connecting) {
      // Feeling its way to the other side.
      final reach = (s._time * .7) % 1.25;
      for (var i = 0; i < 6; i++) {
        final q = reach - i * .045;
        if (q <= 0 || q >= 1) continue;
        canvas.drawCircle(Offset.lerp(start, stop, q)!, 4.2 - i * .5, Paint()..color = way.withValues(alpha: (1 - q * .55) * (1 - i / 7)));
      }
    }
    if (a.state == TransferState.waiting) rings(canvas, to, s._time, way, from: r, to: r + 17, gap: .8, count: 2, strength: .8);

    place(me, osIcon(s.widget.mine), a.sending ? way : l.track, c.surface, c.onSurface);
    place(peer, osIcon(a.os), a.sending ? l.track : way, c.surface, c.onSurface);

    if (a.state == TransferState.waiting) {
      _thing(canvas, start + Offset(sign * (12 + 5 * sin(s._time * 3.2)), 0), way, ink, 1);
      return;
    }
    if (a.state == TransferState.connecting) return;

    final head = Offset.lerp(start + Offset(sign * 6, 0), stop - Offset(sign * 6, 0), s._share)!;
    if (bad) {
      final fade = 1 - .55 * end, shake = sin(end * pi * 6) * 5 * (1 - end);
      canvas.drawLine(start, head, Paint()
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round
        ..color = c.error.withValues(alpha: .5 * fade));
      canvas.drawCircle(head + Offset(shake, 0), 15, Paint()..color = c.error);
      glyph(canvas, Icons.close_rounded, head + Offset(shake, 0), 18, c.onError);
      return;
    }

    // What has been covered, with the stream that feeds the head.
    canvas.drawLine(start, head, Paint()
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..color = way.withValues(alpha: .3));
    if (!done) {
      final len = (head - start).distance, p = Paint()..color = way;
      for (var x = s._flow % 22; x < len - 10; x += 22) {
        canvas.drawCircle(start + Offset(sign * x, 0), 3, p);
      }
    }
    if (!done || end == 0) return _thing(canvas, head, way, ink, 1);

    // It is there: the place it went to fills, and a check is drawn.
    final fill = Curves.easeOutBack.transform(min(1, end * 2.2));
    if (end < .5) _thing(canvas, Offset.lerp(head, to, min(1, end * 5))!, way, ink, 1 - min(1, end * 4));
    canvas.drawCircle(to, r * (.4 + .65 * fill), Paint()..color = way);
    final q = Curves.easeOutCubic.transform(end);
    if (end < 1) {
      final spark = Paint()..color = way.withValues(alpha: 1 - end);
      for (var i = 0; i < 10; i++) {
        final g = i * pi / 5 + .3, d = r + 4 + (i.isEven ? 16 : 11) * q;
        canvas.drawCircle(to + Offset(cos(g), sin(g)) * d, (i.isEven ? 3 : 2) * (1 - end * .7), spark);
      }
    }
    final k = ((end - .2) / .4).clamp(0.0, 1.0);
    if (k > 0) {
      final path = Path()..moveTo(to.dx - 8, to.dy + .5);
      const m1 = Offset(-2.5, 6), m2 = Offset(8.5, -5.5);
      final p1 = Offset.lerp(const Offset(-8, .5), m1, min(1, k * 2.6))!;
      path.lineTo(to.dx + p1.dx, to.dy + p1.dy);
      if (k > .385) {
        final p2 = Offset.lerp(m1, m2, (k - .385) / .615)!;
        path.lineTo(to.dx + p2.dx, to.dy + p2.dy);
      }
      canvas.drawPath(path, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = ink);
    }
  }

  void _thing(Canvas canvas, Offset at, Color way, Color ink, double size) {
    if (size <= 0) return;
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCircle(center: at, radius: 16 * size), Radius.circular(10 * size)), Paint()..color = way);
    if (size == 1) glyph(canvas, s.widget.icon, at, 18, ink);
  }

  @override
  bool shouldRepaint(_LanePainter o) => o.l != l || o.c != c;
}
