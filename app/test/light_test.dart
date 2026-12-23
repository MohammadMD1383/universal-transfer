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
Future<Uint8List> photo(List<Uint8List> frames, Random rnd, {double blur = 1.2}) async {
  const w = 1920.0, h = 1080.0, side = 860.0;
  final codes = await Future.wait(frames.map(frameWriter.encodeBytes));
  final r = ui.PictureRecorder();
  final c = Canvas(r)..drawRect(const Rect.fromLTWH(0, 0, w, h), Paint()..color = const Color(0xff505050));
  c.saveLayer(null, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur));
  c
    ..translate(w / 2 + rnd.nextDouble() * 60 - 30, h / 2 + rnd.nextDouble() * 60 - 30)
    ..transform((Matrix4.identity()
          ..setEntry(3, 2, .0005)
          ..rotateX(.12)
          ..rotateY(-.1)
          ..rotateZ(rnd.nextDouble() * .16 - .08))
        .storage)
    ..translate(-side / 2, -side / 2)
    ..drawRect(const Rect.fromLTWH(0, 0, side, side), Paint()..color = Colors.white);
  QrPainter(codes).paint(c, const Size(side, side));
  c.restore();
  final img = await r.endRecording().toImage(w.toInt(), h.toInt());
  final px = (await img.toByteData())!.buffer.asUint8List();
  final out = Uint8List(w ~/ 1 * h ~/ 1);
  for (var i = 0; i < out.length; i++) {
    out[i] = (45 + px[i * 4] * .65 + rnd.nextInt(24) - 12).clamp(0, 255).toInt();
  }
  return out;
}

Future<List<Uint8List>> see(Uint8List p) async => [
  for (final b in await const BarcodeReader(formats: {BarcodeFormat.qrCode})
      .readAllPixels(PixelBuffer(p, width: 1920, height: 1080), maxBarcodes: 9))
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

  testWidgets('light, face to face: both directions through pictures', (t) => t.runAsync(() async {
    final rnd = Random(2), x = randomBytes(5000), y = randomBytes(3000);
    final a = await DuplexLink.create(x, blockSize: 260), b = await DuplexLink.create(y, blockSize: 260);
    for (var i = 0; i < 80 && !(a.stage == DuplexStage.finished && b.stage == DuplexStage.finished); i++) {
      for (final f in await see(await photo([a.next()], rnd, blur: 2))) {
        await b.onFrame(f);
      }
      for (final f in await see(await photo([b.next()], rnd, blur: 2))) {
        await a.onFrame(f);
      }
    }
    expect([a.received, b.received], [y, x]);
  }), timeout: const Timeout(Duration(minutes: 2)));
}
