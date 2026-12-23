import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

void main() {
  final vs = jsonDecode(File('test/data/noise_vectors.json').readAsStringSync()) as List;
  for (final v in vs.cast<Map<String, dynamic>>()) {
    test('published vector ${v['protocol_name']} ${v['messages'][0]['payload'].length}', () async {
      final psks = v['init_psks'] as List?;
      final psk = psks == null || psks.isEmpty ? null : unhex(psks.first as String);
      Future<NoiseXX> side(bool i) async => NoiseXX(
        initiator: i,
        staticKey: await KeyPairBytes.generate(unhex(v[i ? 'init_static' : 'resp_static'] as String)),
        prologue: unhex(v['init_prologue'] as String),
        psk: psk,
        testEphemeral: unhex(v[i ? 'init_ephemeral' : 'resp_ephemeral'] as String),
      );
      final a = await side(true), b = await side(false);
      final m = (v['messages'] as List).cast<Map<String, dynamic>>();
      List<int> p(int i) => unhex(m[i]['payload'] as String);
      final m1 = await a.write1(p(0));
      expect(hex(m1), m[0]['ciphertext']);
      expect(await b.read1(m1), p(0));
      final m2 = await b.write2(p(1));
      expect(hex(m2), m[1]['ciphertext']);
      expect(await a.read2(m2), p(1));
      final m3 = await a.write3(p(2));
      expect(hex(m3), m[2]['ciphertext']);
      expect(await b.read3(m3), p(2));
      if (v['handshake_hash'] != null) expect(hex(a.handshakeHash), v['handshake_hash']);
      final (at, ar) = a.split();
      final (bt, br) = b.split();
      for (var i = 3; i < m.length; i++) {
        final fromB = i.isOdd != (v['initiator_first'] == true);
        final c = await (fromB ? bt : at).encrypt(const [], p(i));
        expect(hex(c), m[i]['ciphertext']);
        expect(await (fromB ? ar : br).decrypt(const [], c), p(i));
      }
    });
  }
}
