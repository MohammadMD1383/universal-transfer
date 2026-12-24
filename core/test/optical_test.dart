import 'dart:math';
import 'dart:typed_data';
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

void main() {
  final r = Random(5);
  Uint8List rnd(int n) => Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));

  test('fountain: any set of frames works, with small overhead', () {
    for (final (n, block, loss) in [(1, 24, .0), (900, 300, .5), (20000, 600, .4), (300000, 900, .3), (1000000, 1100, .6)]) {
      final data = rnd(n);
      final tx = OpticalSender(data, blockSize: block);
      final rx = OpticalReceiver();
      var got = 0;
      while (rx.result == null) {
        final f = tx.next();
        if (r.nextDouble() < loss) continue;
        got++;
        rx.add(f);
        if (got > tx.blocks * 3 + 50) fail('no convergence at $n');
      }
      expect(rx.result, data);
      print('$n B, ${tx.blocks} blocks, ${(loss * 100).round()}% lost: needed $got frames');
      if (tx.blocks > 30) expect(got, lessThan(tx.blocks + 8));
    }
  });

  test('damaged frames are ignored', () {
    final tx = OpticalSender(rnd(5000));
    final rx = OpticalReceiver();
    final f = tx.next();
    f[30] ^= 1;
    expect(rx.add(f), false);
    expect(OpticalReceiver.isFrame(Uint8List.fromList('https://x.y'.codeUnits)), false);
  });

  test('two-way: both directions finish through heavy loss', () async {
    final a = rnd(40000), b = rnd(700);
    var t = 0;
    final x = await DuplexLink.create(a, now: () => t * 80), y = await DuplexLink.create(b, now: () => t * 80);
    while (x.stage != DuplexStage.finished || y.stage != DuplexStage.finished) {
      if (++t > 2000) fail('stuck');
      final fx = x.next(), fy = y.next();
      if (r.nextDouble() > .4) await y.onFrame(fx);
      if (r.nextDouble() > .4) await x.onFrame(fy);
      await x.onFrame(fx); // own reflection must not confuse it
    }
    expect(y.received, a);
    expect(x.received, b);
    print('two-way finished after $t frames for ${(40000 / 240).ceil()} blocks');
  });

  test('two-way: a side with nothing to send receives, and both finish', () async {
    final a = rnd(40000);
    var t = 0;
    final x = await DuplexLink.create(a, now: () => t * 80), y = await DuplexLink.create(Uint8List(0), now: () => t * 80);
    expect(DuplexLink.isFrame(x.next()), true);
    expect(DuplexLink.isFrame(OpticalSender(a).next()), false);
    while (x.stage != DuplexStage.finished || y.stage != DuplexStage.finished) {
      if (++t > 2000) fail('stuck');
      final fx = x.next(), fy = y.next();
      if (r.nextDouble() > .4) await y.onFrame(fx);
      if (r.nextDouble() > .4) await x.onFrame(fy);
    }
    expect(DuplexLink.isFrame(x.next()), true);
    expect(y.received, a);
    expect(x.received, isEmpty);
    expect((x.peerSends, y.peerSends), (false, true));
  });

  // Squares across the picture, margins included, for a frame of [n] bytes.
  int across(int n, int codes) {
    const fits = {1: 17, 5: 106, 10: 271, 15: 520, 19: 792, 22: 1003, 25: 1273, 27: 1465, 30: 1732};
    final v = fits.entries.firstWhere((e) => e.value >= n).key;
    return (17 + 4 * v + 8) * (codes == 1 ? 1 : 2);
  }

  // Cameras that read squares down to a certain size, 12 pictures a second.
  for (final (name, finest, clear) in [('good camera', 230, .9), ('average camera', 175, .75), ('poor camera', 115, .6)]) {
    test('two-way: 250 KB each way, $name', () async {
      final a = rnd(250000), b = rnd(250000);
      var t = 0;
      final x = await DuplexLink.create(a, now: () => t), y = await DuplexLink.create(b, now: () => t);
      Future<void> look(DuplexLink from, DuplexLink to) async {
        for (var i = from.level.codes, n = i; i > 0; i--) {
          final f = from.next();
          if (r.nextDouble() < (across(f.length, n) > finest ? .02 : clear)) await to.onFrame(f);
        }
      }

      while (x.stage != DuplexStage.finished || y.stage != DuplexStage.finished) {
        t += 83;
        if (t > 600000) fail('stuck');
        await look(x, y);
        await look(y, x);
      }
      expect([y.received, x.received], [a, b]);
      print('250 KB each way, $name: ${(t / 1000).toStringAsFixed(0)} s, ${(500000 / t).toStringAsFixed(0)} KB/s together');
    });
  }

  test('bundle with and without passphrase', () async {
    final items = [SendItem.text('hello ' * 100), SendItem.bytes(rnd(500), kind: ItemKind.file, name: 'a.bin')];
    final plain = await Bundle.pack(items);
    expect(plain.length, lessThan(800));
    final hurt = Uint8List.fromList(plain)..[20] ^= 4;
    expect(() => Bundle.unpack(hurt), throwsFormatException);
    expect((await Bundle.unpack(plain))[0].text, 'hello ' * 100);
    final locked = await Bundle.pack(items, passphrase: '1234');
    expect(Bundle.needsPassphrase(locked), true);
    expect(() => Bundle.unpack(locked, passphrase: '1235'), throwsA(isA<WrongPassphrase>()));
    expect((await Bundle.unpack(locked, passphrase: '1234'))[1].size, 500);
  });
}
