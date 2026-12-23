import 'dart:math';

import 'package:flutter/material.dart';

import '../model.dart';
import 'look.dart';
import 'motion.dart';
import 'scenes.dart';
import 'shell.dart';

/// The devices around this one, as places to send to: this device below, the
/// others in front of it. With many devices or large text it is a plain list.
class Nearby extends StatefulWidget {
  const Nearby({super.key, required this.m, required this.devices, required this.note, required this.looking, required this.onTap, this.best, this.below});
  final AppModel m;
  final List<Device> devices;

  /// A few words under the name, and the whole sentence for the list.
  final (String, String) Function(Device) note;
  final (String, String) looking;

  /// With the place on the screen that was tapped.
  final void Function(Device, BuildContext) onTap;
  final String? Function(Device)? best;

  /// Shown on this device: what is about to leave it.
  final int? below;
  @override
  State<Nearby> createState() => _NearbyState();
}

class _NearbyState extends State<Nearby> {
  /// In the order they turned up, so that nobody changes place while a finger
  /// is on the way.
  final List<String> _order = [];
  String? _over;

  @override
  Widget build(BuildContext context) {
    final ids = {for (final d in widget.devices) d.id: d};
    _order
      ..removeWhere((id) => !ids.containsKey(id))
      ..addAll(ids.keys.where((id) => !_order.contains(id)).toList());
    final devices = [for (final id in _order) ids[id]!];
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    return LayoutBuilder(builder: (context, box) {
      final perRow = max(1, min(4, box.maxWidth ~/ 116)), rows = max(1, (devices.length / perRow).ceil());
      return large || rows > 2 ? _list(context, devices) : _field(context, devices, box.maxWidth, perRow, rows);
    });
  }

  Widget _list(BuildContext context, List<Device> devices) => Column(children: [
        if (devices.isEmpty)
          ListTile(
            minTileHeight: 72,
            leading: SizedBox.square(
              dimension: 32,
              child: Moving(paint: (c, s, t, l) => rings(c, s.center(Offset.zero), t, l.out, from: 3, to: 16, gap: .7, strength: 1)),
            ),
            title: Text(widget.looking.$1),
            subtitle: Text(widget.looking.$2),
          ),
        MotionItems(
          items: devices,
          keyOf: (d) => d.id,
          item: (c, d, first) => Column(children: [
            if (!first) const Divider(indent: 56),
            Builder(builder: (c) => WayTile(
              icon: osIcon(d.os),
              title: d.name,
              note: widget.note(d).$2,
              best: widget.best?.call(d),
              onTap: () => widget.onTap(d, c),
            )),
          ]),
          builder: (_, rows) => Column(children: rows),
        ),
      ]);

  Widget _field(BuildContext context, List<Device> devices, double w, int perRow, int rows) {
    final t = Theme.of(context), l = Look.of(context), still = calm(context);
    const tall = 122.0;
    final cell = min(148.0, w / max(1, min(perRow, devices.length)));
    final h = rows * tall + (devices.isEmpty ? 120.0 : 96.0), me = Offset(w / 2, h - 44);
    Offset place(int i) {
      // The first row to fill is the one nearest to this device. The ends of
      // a row sit lower, as on a ring.
      final row = i ~/ perRow, n = min(perRow, devices.length - row * perRow);
      final x = i % perRow - (n - 1) / 2, step = min(w / n, 148.0);
      return Offset(w / 2 + x * step, h - 56 - tall * (row + 1) + (n > 1 ? 20 * x.abs() / (n - 1) : 0));
    }

    final at = _order.indexOf(_over ?? '');
    return AnimatedContainer(
      duration: still ? Duration.zero : normal,
      curve: ease,
      height: h,
      child: Stack(clipBehavior: Clip.hardEdge, children: [
        Positioned.fill(
          child: Moving(
            // Searching goes on for as long as nobody is there. After that a
            // few rings are enough, and the picture comes to rest.
            until: devices.isEmpty ? null : 6.6,
            wake: devices.length,
            still: 2.4,
            paint: (c, s, x, l) {
              final to = Offset(s.width / 2, s.height - 44), far = devices.isEmpty ? 140.0 : s.height;
              c.clipRect(Offset.zero & s);
              final base = Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.2;
              // Fainter with distance, gone before they meet the edge.
              for (var r = 74.0; r < far - 44; r += 56) {
                ring(c, to, r, base..color = l.track.withValues(alpha: .75 * (1 - r / far)));
              }
              final fade = devices.isEmpty ? 1.0 : 1 - ((x - 4.4) / 2.2).clamp(0.0, 1.0);
              if (fade > 0) rings(c, to, x, l.out, from: 30, to: far - 30, gap: 1.2, strength: .6 * fade);
            },
          ),
        ),
        // The way it would take.
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: at < 0 ? 0 : 1,
              duration: quick,
              child: at < 0
                  ? const SizedBox()
                  : Moving(key: ValueKey(at), paint: (c, s, x, l) {
                      final a = me, b = place(at), u = (b - a) / (b - a).distance;
                      dots(c, a + u * 36, b - u * 40, l.out, flow: x * 60, r: 2.6);
                    }),
            ),
          ),
        ),
        if (devices.isEmpty)
          Positioned(
            left: 24, right: 24, top: 18,
            child: Column(children: [
              Text(widget.looking.$1, textAlign: TextAlign.center, style: t.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(widget.looking.$2, textAlign: TextAlign.center, style: t.textTheme.bodyMedium!.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ]),
          ),
        for (final (i, d) in devices.indexed)
          AnimatedPositioned(
            key: ValueKey(d.id),
            duration: still ? Duration.zero : const Duration(milliseconds: 420),
            curve: ease,
            left: place(i).dx - cell / 2,
            top: place(i).dy - 34,
            width: cell,
            child: Reveal(pop: true, child: _Spot(
              device: d,
              note: widget.note(d),
              onHover: (v) => setState(() => _over = v ? d.id : _over == d.id ? null : _over),
              onTap: (c) => widget.onTap(d, c),
            )),
          ),
        Positioned(
          left: me.dx - 30,
          top: me.dy - 30,
          child: Semantics(
            label: 'This device',
            child: SizedBox.square(
              dimension: 60,
              child: Stack(clipBehavior: Clip.none, children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: l.out, shape: BoxShape.circle),
                    child: Icon(osIcon(widget.m.me.device.os), color: l.onOut, size: 28),
                  ),
                ),
                if (widget.below case final n? when n > 0)
                  Positioned(
                    right: -8,
                    top: -4,
                    child: Reveal(key: ValueKey(n), pop: true, child: Container(
                      constraints: const BoxConstraints(minWidth: 26),
                      height: 26,
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: l.into,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: t.colorScheme.surface, width: 2),
                      ),
                      child: Text('$n', style: t.textTheme.labelMedium!.copyWith(color: l.onInto, height: 1, fontWeight: FontWeight.w600)),
                    )),
                  ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

class _Spot extends StatelessWidget {
  const _Spot({required this.device, required this.note, required this.onTap, required this.onHover});
  final Device device;
  final (String, String) note;
  final void Function(BuildContext) onTap;
  final ValueChanged<bool> onHover;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), l = Look.of(context), c = t.colorScheme;
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: () => onTap(context),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Builder(builder: (spot) => SizedBox.square(
              dimension: 64,
              child: Pressable(
                radius: 32,
                color: c.secondaryContainer,
                onTap: () => onTap(spot),
                onHover: onHover,
                child: Icon(osIcon(device.os), size: 30, color: l.out),
              ),
            )),
            const SizedBox(height: 4),
            // Keeps the rings behind it from crossing the letters.
            DecoratedBox(
              decoration: BoxDecoration(color: c.surface.withValues(alpha: .88), borderRadius: BorderRadius.circular(8)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Column(children: [
                  Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                      style: t.textTheme.labelLarge!.copyWith(height: 1.2, letterSpacing: 0)),
                  Text(note.$1, semanticsLabel: note.$2, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                      style: t.textTheme.bodySmall!.copyWith(color: c.onSurfaceVariant)),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
