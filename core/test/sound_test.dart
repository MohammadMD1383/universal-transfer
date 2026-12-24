import 'dart:math';
import 'dart:typed_data';
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

final r = Random(7);
double gauss() => sqrt(-2 * log(1 - r.nextDouble())) * cos(2 * pi * r.nextDouble());

/// A plausible room: echoes, noise, slightly different sample clocks, and an
/// offset so nothing lines up.
Float64List room(Float64List s, {double noise = .02, double echo = .4, double ppm = 0, int offset = 1234}) {
  final n = s.length + offset + 8000;
  final o = Float64List(n);
  for (var i = 0; i < s.length; i++) {
    o[i + offset] += s[i] * .3;
    for (final (d, g) in [(310, echo), (893, echo * .6), (2100, echo * .3), (4700, echo * .12)]) {
      o[i + offset + d] += s[i] * .3 * g;
    }
  }
  final m = (n / (1 + ppm * 1e-6)).floor() - 1;
  final q = Float64List(m);
  for (var i = 0; i < m; i++) {
    final x = i * (1 + ppm * 1e-6), k = x.floor();
    q[i] = o[k] * (1 - (x - k)) + (k + 1 < n ? o[k + 1] : 0) * (x - k) + gauss() * noise;
  }
  return q;
}

void main() {
  test('Reed-Solomon corrects errors and erasures up to its limit', () {
    final rs = ReedSolomon(40);
    for (var t = 0; t < 300; t++) {
      final d = Uint8List.fromList(List.generate(88, (_) => r.nextInt(256)));
      final c = rs.encode(d);
      final era = r.nextInt(41), err = (40 - era) ~/ 2;
      final pos = (List.generate(128, (i) => i)..shuffle(r)).take(era + err).toList();
      for (final (i, p) in pos.indexed) {
        c[p] ^= i < era ? r.nextInt(256) : 1 + r.nextInt(255);
      }
      expect(rs.decode(c, pos.take(era).toList()), d, reason: '$era erasures $err errors');
    }
  });

  final data = Uint8List.fromList(List.generate(200, (_) => r.nextInt(256)));
  for (final p in [SoundProfile.standard, SoundProfile.robust]) {
    test('${p.name}: the lowest volume still arrives in a room with some noise', () {
      final tx = SoundSender(data, p), rx = SoundReceiver(p);
      for (var i = 0; rx.result == null && i < tx.packets * 2; i++) {
        final s = tx.packet(i);
        for (var j = 0; j < s.length; j++) {
          s[j] *= soundGain(0);
        }
        rx.add(room(s, noise: .008));
      }
      if (rx.result == null) rx.add(Float64List(20000));
      expect(rx.result, data);
    });
  }

  for (final p in SoundProfile.all) {
    for (final (name, noise, echo, ppm) in [('clean', .001, .0, 0.0), ('echo and clock drift', .01, .5, 120.0), ('loud noise', p == SoundProfile.robust ? .25 : .1, .3, -80.0)]) {
      test('${p.name}: $name', () {
        final tx = SoundSender(data, p), rx = SoundReceiver(p);
        var i = 0;
        for (; rx.result == null && i < tx.packets * 3 + 2; i++) {
          final s = room(tx.packet(i), noise: noise, echo: echo, ppm: ppm, offset: r.nextInt(3000));
          for (var o = 0; o < s.length; o += 4800) {
            rx.add(Float64List.sublistView(s, o, min(o + 4800, s.length)));
          }
        }
        if (rx.result == null) rx.add(Float64List(20000));
        expect(rx.result, data);
        print('${p.name} / $name: $i of ${tx.packets} packets, ${p.bytesPerSecond.toStringAsFixed(0)} B/s');
      });
    }
  }
}
