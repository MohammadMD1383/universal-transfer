import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as c;
import 'package:cryptography/dart.dart';
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

void main() {
  test('ranges behave like a set of bytes', () {
    final rng = Random(3);
    for (var round = 0; round < 200; round++) {
      final r = Ranges(), all = <int>{};
      for (var k = 0; k < 12; k++) {
        final a = rng.nextInt(60), b = a + rng.nextInt(12);
        r.add(a, b);
        all.addAll([for (var i = a; i < b; i++) i]);
      }
      expect(r.covered, all.length);
      final gaps = r.missing(64).toList(), want = <int>{};
      for (var i = 0; i < gaps.length; i += 2) {
        want.addAll([for (var j = gaps[i]; j < gaps[i + 1]; j++) j]);
      }
      expect(want, {for (var i = 0; i < 64; i++) if (!all.contains(i)) i});
    }
  });

  test('the fast cipher equals the reference one, and notices changes', () async {
    final rng = Random(1);
    Uint8List some(int n) => Uint8List.fromList(List.generate(n, (_) => rng.nextInt(256)));
    // RFC 8439, section 2.8.2.
    final ref = DartChacha20.poly1305Aead();
    for (var n = 0; n < 300; n++) {
      final key = some(32), ad = some(n % 33), at = n % 5, nonce = n * 0x1000001;
      final plain = some(n * 7 % 700), b = Uint8List(at + plain.length + 16)..setAll(at, plain);
      ChaChaPoly(key).seal(nonce, b, at, plain.length, ad: ad);
      final box = await ref.encrypt(plain,
          secretKey: c.SecretKeyData(key),
          nonce: (ByteData(12)..setUint64(4, nonce, Endian.little)).buffer.asUint8List(),
          aad: ad);
      expect(b.sublist(at), [...box.cipherText, ...box.mac.bytes]);
      final flip = Uint8List.fromList(b);
      flip[at + rng.nextInt(plain.length + 16)] ^= 1 << rng.nextInt(8);
      expect(ChaChaPoly(key).open(nonce, flip, at, plain.length, ad: ad), false);
      expect(ChaChaPoly(key).open(nonce, b, at, plain.length, ad: ad), true);
      expect(b.sublist(at, at + plain.length), plain);
    }
  });
}
