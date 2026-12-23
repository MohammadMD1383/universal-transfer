import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/ui/qr.dart';

/// A 1080p picture of the screen as a hand-held camera sees it: tilted, a bit
/// blurred, grey rather than black, with noise. Returns luminance.
///
/// Six codes stand upright on a phone, so the picture is upright as well.
Future<Uint8List> photo(List<Uint8List> frames, Random rnd, {double blur = 1.2}) async {
  final tall = frames.length == 6;
  final w = tall ? 1080.0 : 1920.0, h = tall ? 1920.0 : 1080.0, side = 860.0, down = tall ? side * 1.5 : side;
  final codes = await Future.wait(frames.map(frameWriter.encodeBytes));
  final r = ui.PictureRecorder();
  final c = Canvas(r)..drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = const Color(0xff505050));
  c.saveLayer(null, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur));
  c
    ..translate(w / 2 + rnd.nextDouble() * 60 - 30, h / 2 + rnd.nextDouble() * 60 - 30)
    ..transform((Matrix4.identity()
          ..setEntry(3, 2, .0005)
          ..rotateX(.12)
          ..rotateY(-.1)
          ..rotateZ(rnd.nextDouble() * .16 - .08))
        .storage)
    ..translate(-side / 2, -down / 2)
    ..drawRect(Rect.fromLTWH(0, 0, side, down), Paint()..color = Colors.white);
  QrPainter(codes).paint(c, Size(side, down));
  c.restore();
  final img = await r.endRecording().toImage(w.toInt(), h.toInt());
  final px = (await img.toByteData())!.buffer.asUint8List();
  final out = Uint8List(w ~/ 1 * h ~/ 1);
  for (var i = 0; i < out.length; i++) {
    out[i] = (45 + px[i * 4] * .65 + rnd.nextInt(24) - 12).clamp(0, 255).toInt();
  }
  return out;
}

Future<List<Uint8List>> see(Uint8List p, {bool tall = false}) async => [
  for (final b in await const BarcodeReader(formats: {BarcodeFormat.qrCode})
      .readAllPixels(PixelBuffer(p, width: tall ? 1080 : 1920, height: tall ? 1920 : 1080), maxBarcodes: 9))
    b.bytes,
];

void main() {
  for (final (grid, size) in [(1, 600), (1, 1000), (4, 600)]) {
    testWidgets('light: $grid codes of $size bytes, tilted and noisy', (t) => t.runAsync(() async {
      final rnd = Random(1), data = randomBytes(24000);
      final tx = OpticalSender(data, blockSize: size), rx = OpticalReceiver();
      var pictures = 0, read = 0, ms = 0;
      while (rx.result == null && pictures < 80) {
        final p = await photo([for (var i = 0; i < grid; i++) tx.next()], rnd);
        final w = Stopwatch()..start();
        final got = await see(p);
        ms += w.elapsedMilliseconds;
        pictures++;
        read += got.length;
        got.forEach(rx.add);
      }
      // ignore: avoid_print
      print('$grid x $size B: $pictures pictures, $read of ${pictures * grid} codes read, ${ms ~/ pictures} ms each');
      expect(rx.result, data);
    }), timeout: const Timeout(Duration(minutes: 2)));
  }

  testWidgets('light, face to face: a sharp camera reads every density', (t) => t.runAsync(() async {
    final rnd = Random(3), l = await DuplexLink.create(randomBytes(9000));
    for (final x in DuplexLink.levels) {
      // As long as a real frame at this density.
      final sent = [for (var i = 0; i < x.codes; i++) randomBytes(l.next().length ~/ 4 + x.blocks * DuplexLink.blockSize)];
      var n = 0;
      for (var i = 0; i < 3; i++) {
        n += (await see(await photo(sent, rnd, blur: .8), tall: x.codes == 6)).length;
      }
      // ignore: avoid_print
      print('${x.codes} codes of ${x.blocks} blocks: $n of ${3 * x.codes} read');
      expect(n, greaterThanOrEqualTo(2 * x.codes), reason: '$x');
    }
  }), timeout: const Timeout(Duration(minutes: 2)));

  for (final (blur, kb) in [(.8, 120), (2.0, 12)]) {
    testWidgets('light, face to face: $kb KB each way through pictures, blur $blur', (t) => t.runAsync(() async {
      final rnd = Random(2), x = randomBytes(kb << 10), y = randomBytes(kb << 9);
      final a = await DuplexLink.create(x), b = await DuplexLink.create(y);
      Future<void> show(DuplexLink from, DuplexLink to) async {
        final n = from.level.codes;
        for (final f in await see(await photo([for (var i = 0; i < n; i++) from.next()], rnd, blur: blur), tall: n == 6)) {
          await to.onFrame(f);
        }
      }

      var i = 0;
      while (i < 200 && !(a.stage == DuplexStage.finished && b.stage == DuplexStage.finished)) {
        await show(a, b);
        await show(b, a);
        i++;
      }
      // ignore: avoid_print
      print('$kb KB: $i pictures, ending with ${a.level.codes} codes of ${a.level.blocks} blocks');
      expect(a.received == null || b.received == null, false);
      expect(XxHash64.of(a.received!), XxHash64.of(y));
      expect(XxHash64.of(b.received!), XxHash64.of(x));
    }), timeout: const Timeout(Duration(minutes: 2)));
  }
}
