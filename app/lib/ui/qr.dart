import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/scanner.dart';

const frameWriter = BarcodeWriter(BarcodeFormat.qrCode, errorCorrection: ErrorCorrection.low);

/// Paints one or more QR codes in a grid, always black on white so that any
/// camera can read them, in dark mode too.
class QrGrid extends StatelessWidget {
  const QrGrid(this.codes, {super.key, required this.label});
  final List<BarcodeSymbol> codes;
  final String label;
  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        image: true,
        child: AspectRatio(
          aspectRatio: _shape(codes.length).$1 / _shape(codes.length).$2,
          child: DecoratedBox(
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)),
            child: RepaintBoundary(child: CustomPaint(painter: QrPainter(codes))),
          ),
        ),
      );

  static (int cols, int rows) _shape(int n) => switch (n) {
    0 || 1 => (1, 1),
    2 => (2, 1),
    <= 4 => (2, 2),
    <= 6 => (2, 3),
    _ => (3, 3),
  };
}

class QrPainter extends CustomPainter {
  QrPainter(this.codes);
  final List<BarcodeSymbol> codes;

  @override
  void paint(Canvas canvas, Size size) {
    if (codes.isEmpty) return;
    final (cols, _) = QrGrid._shape(codes.length);
    final cell = size.width / cols;
    final ink = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (final (i, s) in codes.indexed) {
      final m = cell / (s.width + 8); // the standard's 4-module margin
      final ox = (i % cols) * cell + 4 * m, oy = (i ~/ cols) * cell + 4 * m;
      final path = Path();
      for (var y = 0; y < s.height; y++) {
        for (var x = 0; x < s.width; x++) {
          if (!s.isDark(x, y)) continue;
          final from = x;
          while (x < s.width && s.isDark(x, y)) {
            x++;
          }
          path.addRect(Rect.fromLTRB(ox + from * m, oy + y * m, ox + x * m, oy + (y + 1) * m));
        }
      }
      canvas.drawPath(path, ink);
    }
  }

  @override
  bool shouldRepaint(QrPainter old) => old.codes != codes;
}

/// Shows a stream of frames as changing codes, [perPicture] at a time.
class QrPlayer extends StatefulWidget {
  const QrPlayer({super.key, required this.next, this.perPicture = 1, this.fps = 12, required this.label});
  final Uint8List Function() next;
  final int perPicture;
  final double fps;
  final String label;
  @override
  State<QrPlayer> createState() => _QrPlayerState();
}

class _QrPlayerState extends State<QrPlayer> with SingleTickerProviderStateMixin {
  late final Ticker _t = createTicker(_tick)..start();
  List<BarcodeSymbol> _now = const [];
  List<BarcodeSymbol>? _ready;
  bool _busy = false;
  int _shownAt = -1000;

  @override
  void initState() {
    super.initState();
    _t;
    _prepare();
  }

  Future<void> _prepare() async {
    if (_busy) return;
    _busy = true;
    try {
      final l = await Future.wait([for (var i = 0; i < widget.perPicture; i++) frameWriter.encodeBytes(widget.next())]);
      if (mounted) _ready = l;
    } finally {
      _busy = false;
    }
  }

  void _tick(Duration d) {
    if (_ready == null || d.inMilliseconds - _shownAt < 1000 / widget.fps - 4) return;
    _shownAt = d.inMilliseconds;
    setState(() => _now = _ready!);
    _ready = null;
    _prepare();
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => QrGrid(_now, label: widget.label);
}

/// The largest square that fits, so codes use as much screen as possible.
class SquareFit extends StatelessWidget {
  const SquareFit({super.key, required this.child, this.reserve = 260, this.max = 640, this.shape = 1});
  final Widget child;
  final double reserve, max;

  /// Width divided by height.
  final double shape;
  @override
  Widget build(BuildContext context) {
    final s = MediaQuery.sizeOf(context);
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: min(max, min(s.width - 24, (s.height - reserve) * shape)).clamp(160, max)),
        child: child,
      ),
    );
  }
}
