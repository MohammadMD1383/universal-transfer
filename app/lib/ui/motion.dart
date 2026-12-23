/// The app's way of moving. Everything here ends quickly, runs beside the
/// work and never in front of it, and stands still when the person or the
/// system asks for less motion.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';

import '../activity.dart';

const quick = Duration(milliseconds: 180), normal = Duration(milliseconds: 320);
const ease = Easing.emphasizedDecelerate;

/// Set for the whole app by the system or in Settings.
bool calm(BuildContext c) => MediaQuery.disableAnimationsOf(c);

/// Knows whether drawing is hard work for this device, as without a graphics
/// chip. A running transfer then gets the processor and the picture moves in
/// fewer steps.
class Pace {
  static double _cost = 0;
  static bool _on = false, _heavy = false;
  static bool get heavy => _heavy;
  static void watch() {
    if (_on) return;
    _on = true;
    SchedulerBinding.instance.addTimingsCallback((l) {
      for (final t in l) {
        final ms = (t.buildDuration + t.rasterDuration).inMicroseconds / 1000;
        _cost += (min(ms, 40) - _cost) * .08;
      }
      _heavy = _cost > (_heavy ? 4 : 6);
      Activity.beat = _heavy ? 160 : 80;
    });
  }
}

/// Overshoots a little and settles, like something with weight.
class Springy extends Curve {
  const Springy();
  static final _s = SpringSimulation(SpringDescription.withDampingRatio(mass: 1, stiffness: 180, ratio: .58), 0, 1, 0);
  static final _end = _s.x(1);
  @override
  double transformInternal(double t) => _s.x(t) + (1 - _end) * t;
}

/// Comes up into place once, later the higher [index] is.
class Reveal extends StatefulWidget {
  const Reveal({super.key, this.index = 0, this.pop = false, required this.child});
  final int index;

  /// Grows from the middle instead of rising.
  final bool pop;
  final Widget child;
  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  static const _step = 32, _len = 380;
  late final int _wait = min(widget.index, 10) * _step;
  late final _c = AnimationController(vsync: this, duration: Duration(milliseconds: _wait + _len));
  late final Animation<double> _in =
      CurvedAnimation(parent: _c, curve: Interval(_wait / (_wait + _len), 1, curve: widget.pop ? const Springy() : ease));
  late final Animation<double> _seen =
      CurvedAnimation(parent: _c, curve: Interval(_wait / (_wait + _len), (_wait + _len * .5) / (_wait + _len)));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (calm(context)) {
      _c.value = 1;
    } else if (_c.isDismissed) {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _seen,
        child: AnimatedBuilder(
          animation: _in,
          child: widget.child,
          builder: (_, child) => widget.pop
              ? Transform.scale(scale: .6 + .4 * _in.value, child: child)
              : Transform.translate(offset: Offset(0, 18 * (1 - _in.value)), child: child),
        ),
      );
}

/// Opens and closes the space of [child] while fading it.
class Fold extends StatefulWidget {
  const Fold({super.key, required this.open, this.first = false, this.duration = normal, required this.child});
  final bool open;

  /// Also plays when it is built for the first time.
  final bool first;
  final Duration duration;
  final Widget child;
  @override
  State<Fold> createState() => _FoldState();
}

class _FoldState extends State<Fold> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: widget.duration, value: widget.open && !widget.first ? 1 : 0);
  late final _size = CurvedAnimation(parent: _c, curve: ease, reverseCurve: Easing.emphasizedAccelerate.flipped);
  late final _seen = CurvedAnimation(parent: _c, curve: const Interval(.2, 1));

  void _go() {
    if (calm(context)) {
      _c.value = widget.open ? 1 : 0;
    } else {
      widget.open ? _c.forward() : _c.reverse();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _go();
  }

  @override
  void didUpdateWidget(Fold old) {
    super.didUpdateWidget(old);
    if (old.open != widget.open) _go();
  }

  @override
  void dispose() {
    _size.dispose();
    _seen.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        child: widget.child,
        // A closed one costs nothing and is not read out.
        builder: (_, child) => _c.isDismissed && !widget.open
            ? const SizedBox(width: double.infinity)
            // Always the same shape, or the child would lose its state.
            : ClipRect(
                clipBehavior: _c.isCompleted ? Clip.none : Clip.hardEdge,
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: max(0, _size.value),
                  child: FadeTransition(opacity: _seen, child: child),
                ),
              ),
      );
}

/// Keeps rows that were removed for as long as they need to fold away, and
/// unfolds the ones that were added.
class MotionItems<T extends Object> extends StatefulWidget {
  const MotionItems({super.key, required this.items, required this.item, required this.builder, this.keyOf});
  final List<T> items;

  /// [first] is true for the row on top, which needs no line above it.
  final Widget Function(BuildContext, T, bool first) item;
  final Widget Function(BuildContext, List<Widget> rows) builder;
  final Object Function(T)? keyOf;
  @override
  State<MotionItems<T>> createState() => _MotionItemsState<T>();
}

class _MotionItemsState<T extends Object> extends State<MotionItems<T>> {
  late List<(Object, T)> _all = _now;
  final Set<Object> _fresh = {}, _leaving = {};
  final List<Timer> _timers = [];

  Object _key(T x) => widget.keyOf?.call(x) ?? x;
  List<(Object, T)> get _now => [for (final x in widget.items) (_key(x), x)];

  @override
  void didUpdateWidget(MotionItems<T> old) {
    super.didUpdateWidget(old);
    final next = _now, keys = {for (final (k, _) in next) k}, had = {for (final (k, _) in _all) k};
    _leaving.removeAll(keys);
    _fresh
      ..retainAll(keys)
      ..addAll(keys.difference(had));
    if (calm(context)) {
      _leaving.clear();
      _all = next;
      return;
    }
    final gone = <Object>[];
    // A row on its way out stays below the row it was below.
    Object? above;
    final after = <Object?, List<(Object, T)>>{};
    for (final (k, x) in _all) {
      if (keys.contains(k)) {
        above = k;
      } else {
        (after[above] ??= []).add((k, x));
        if (_leaving.add(k)) gone.add(k);
      }
    }
    _all = [
      ...?after[null],
      for (final (k, x) in next) ...[(k, x), ...?after[k]],
    ];
    if (gone.isNotEmpty) {
      _timers.add(Timer(normal, () {
        if (mounted) setState(() => _all.removeWhere((e) => gone.contains(e.$1) && _leaving.remove(e.$1)));
      }));
    }
  }

  @override
  void dispose() {
    for (final t in _timers) {
      t.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, [
        for (final (i, (k, x)) in _all.indexed)
          Fold(
            key: ValueKey(k),
            open: !_leaving.contains(k),
            first: _fresh.contains(k),
            child: IgnorePointer(ignoring: _leaving.contains(k), child: widget.item(context, x, i == 0)),
          ),
      ]);
}

/// Gives way under a finger and lifts under a mouse.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, required this.onTap, this.radius = 20, this.color, this.onHover, this.label});
  final Widget child;
  final VoidCallback? onTap;
  final double radius;
  final Color? color;
  final ValueChanged<bool>? onHover;
  final String? label;
  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false, _over = false;
  @override
  Widget build(BuildContext context) {
    final still = calm(context);
    return Semantics(
      button: true,
      enabled: widget.onTap != null,
      label: widget.label,
      child: AnimatedScale(
        scale: still ? 1 : _down ? .94 : _over ? 1.03 : 1,
        duration: _down ? const Duration(milliseconds: 90) : normal,
        curve: _down ? Curves.easeOut : const Springy(),
        child: Material(
          color: widget.color ?? Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(widget.radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            onHighlightChanged: (v) => setState(() => _down = v),
            onHover: (v) {
              setState(() => _over = v);
              widget.onHover?.call(v);
            },
            onFocusChange: widget.onHover,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Text that rolls over to its next value.
class SwapText extends StatelessWidget {
  const SwapText(this.text, {super.key, this.style, this.align = TextAlign.start});
  final String text;
  final TextStyle? style;
  final TextAlign align;
  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: calm(context) ? Duration.zero : normal,
        switchInCurve: ease,
        switchOutCurve: const Threshold(.6),
        layoutBuilder: (now, old) => Stack(
          alignment: align == TextAlign.center ? Alignment.center : AlignmentDirectional.centerStart,
          children: [...old, ?now],
        ),
        transitionBuilder: (w, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(position: a.drive(Tween(begin: const Offset(0, .5), end: Offset.zero)), child: w),
        ),
        child: Text(text, key: ValueKey(text), style: style, textAlign: align),
      );
}

/// A bar that glides between the values it is given.
class SmoothBar extends StatelessWidget {
  const SmoothBar(this.value, {super.key, this.color});
  final double value;
  final Color? color;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(end: value.clamp(0, 1)),
        duration: calm(context) ? Duration.zero : const Duration(milliseconds: 260),
        curve: Curves.easeOut,
        builder: (_, v, _) => LinearProgressIndicator(value: v, minHeight: 8, color: color, borderRadius: BorderRadius.circular(4)),
      );
}

/// Shakes its child sideways each time [times] goes up: "start here".
class Nudge extends StatefulWidget {
  const Nudge({super.key, required this.times, required this.child});
  final int times;
  final Widget child;
  @override
  State<Nudge> createState() => _NudgeState();
}

class _NudgeState extends State<Nudge> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 460));
  @override
  void didUpdateWidget(Nudge old) {
    super.didUpdateWidget(old);
    if (old.times != widget.times && !calm(context)) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        child: widget.child,
        builder: (_, child) =>
            Transform.translate(offset: Offset(sin(_c.value * pi * 5) * 9 * (1 - _c.value), 0), child: child),
      );
}

/// Sends small copies of [icons] through the air from one widget to another.
/// Only a picture of what already started: nothing waits for it.
Future<void> fly(BuildContext from, BuildContext to, List<IconData> icons, Color color, Color ink) async {
  final a = from.findRenderObject(), b = to.findRenderObject();
  if (calm(from) || a is! RenderBox || b is! RenderBox || !a.hasSize || !b.hasSize || icons.isEmpty) return;
  final over = Overlay.of(from, rootOverlay: true);
  final space = over.context.findRenderObject()! as RenderBox;
  final start = space.globalToLocal(a.localToGlobal(a.size.center(Offset.zero)));
  final end = space.globalToLocal(b.localToGlobal(b.size.center(Offset.zero)));
  final done = Completer<void>();
  late final OverlayEntry e;
  e = OverlayEntry(
    builder: (_) => _Flight(start, end, icons.take(5).toList(), color, ink, () {
      e.remove();
      if (!done.isCompleted) done.complete();
    }),
  );
  over.insert(e);
  // If the app goes to the background there are no frames to finish it.
  return done.future.timeout(const Duration(milliseconds: 900), onTimeout: () {});
}

class _Flight extends StatefulWidget {
  const _Flight(this.a, this.b, this.icons, this.color, this.ink, this.onEnd);
  final Offset a, b;
  final List<IconData> icons;
  final Color color, ink;
  final VoidCallback onEnd;
  @override
  State<_Flight> createState() => _FlightState();
}

class _FlightState extends State<_Flight> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 460))
    ..addStatusListener((s) {
      if (s.isCompleted) widget.onEnd();
    })
    ..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.icons.length, a = widget.a, b = widget.b;
    final side = (b - a).dx >= 0 ? -1.0 : 1.0;
    final mid = Offset.lerp(a, b, .45)! + Offset(side * 60, -40);
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) => Stack(children: [
          for (final (i, icon) in widget.icons.indexed)
            if (((_c.value - i * .07) / (1 - (n - 1) * .07)).clamp(0.0, 1.0) case final raw)
              if (Curves.easeInOutCubic.transform(raw) case final t)
                Positioned(
                  left: _q(a.dx, mid.dx, b.dx, t) - 22,
                  top: _q(a.dy, mid.dy, b.dy, t) - 22,
                  child: Transform.scale(
                    scale: raw == 0 || raw == 1 ? 0 : (1.1 - .6 * t) * min(1, raw * 6),
                    child: Transform.rotate(
                      angle: (1 - t) * .5 * (i.isEven ? 1 : -1),
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(color: widget.color, borderRadius: BorderRadius.circular(14)),
                        child: Icon(icon, size: 22, color: widget.ink),
                      ),
                    ),
                  ),
                ),
        ]),
      ),
    );
  }

  static double _q(double a, double m, double b, double t) => (1 - t) * (1 - t) * a + 2 * (1 - t) * t * m + t * t * b;
}
