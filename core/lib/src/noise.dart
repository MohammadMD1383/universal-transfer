import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as h;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'util.dart';

/// Noise_XX_25519_ChaChaPoly_SHA256 and its psk0 variant (noiseprotocol.org).
///
/// Implemented to the letter of the specification and checked against the
/// published test vectors in test/noise_test.dart.
class CipherState {
  CipherState([this._key]);
  Uint8List? _key;
  int _n = 0;
  static final _aead = DartChacha20.poly1305Aead();
  bool get hasKey => _key != null;

  Uint8List _nonce() {
    final b = ByteData(12)..setUint64(4, _n++, Endian.little);
    return b.buffer.asUint8List();
  }

  Future<Uint8List> encrypt(List<int> ad, List<int> plain) async {
    if (_key == null) return Uint8List.fromList(plain);
    final box = await _aead.encrypt(
      plain,
      secretKey: SecretKeyData(_key!),
      nonce: _nonce(),
      aad: ad,
    );
    return concat([box.cipherText, box.mac.bytes]);
  }

  Future<Uint8List> decrypt(List<int> ad, Uint8List data) async {
    if (_key == null) return data;
    if (data.length < 16) throw const HandshakeFailed('Message too short');
    final cut = data.length - 16;
    try {
      final p = await _aead.decrypt(
        SecretBox(
          Uint8List.sublistView(data, 0, cut),
          nonce: _nonce(),
          mac: Mac(Uint8List.sublistView(data, cut)),
        ),
        secretKey: SecretKeyData(_key!),
        aad: ad,
      );
      return p is Uint8List ? p : Uint8List.fromList(p);
    } on SecretBoxAuthenticationError {
      throw const HandshakeFailed('The data was altered or the keys differ');
    }
  }
}

class HandshakeFailed implements Exception {
  const HandshakeFailed(this.message);
  final String message;
  @override
  String toString() => message;
}

class KeyPairBytes {
  KeyPairBytes(this.private, this.public);
  final Uint8List private;
  final Uint8List public;

  static final _x = DartX25519();
  static Future<KeyPairBytes> generate([Uint8List? seed]) async {
    final s = seed ?? randomBytes(32);
    final kp = await _x.newKeyPairFromSeed(s);
    return KeyPairBytes(
      s,
      Uint8List.fromList((await kp.extractPublicKey()).bytes),
    );
  }

  Future<Uint8List> dh(Uint8List peer) async {
    final kp = SimpleKeyPairData(
      private,
      publicKey: SimplePublicKey(public, type: KeyPairType.x25519),
      type: KeyPairType.x25519,
    );
    final s = await _x.sharedSecretKey(
      keyPair: kp,
      remotePublicKey: SimplePublicKey(peer, type: KeyPairType.x25519),
    );
    final b = Uint8List.fromList(await s.extractBytes());
    if (b.every((x) => x == 0)) throw const HandshakeFailed('Invalid peer key');
    return b;
  }
}

Uint8List sha256(List<int> d) => Uint8List.fromList(h.sha256.convert(d).bytes);
Uint8List _hmac(List<int> k, List<int> d) =>
    Uint8List.fromList(h.Hmac(h.sha256, k).convert(d).bytes);

List<Uint8List> noiseHkdf(Uint8List ck, List<int> ikm, int n) {
  final t = _hmac(ck, ikm);
  final out = <Uint8List>[];
  var prev = <int>[];
  for (var i = 1; i <= n; i++) {
    out.add(_hmac(t, [...prev, i]));
    prev = out.last;
  }
  return out;
}

class NoiseXX {
  NoiseXX({
    required this.initiator,
    required this.staticKey,
    required List<int> prologue,
    this.psk,
    this.testEphemeral,
  }) {
    final name = utf8.encode(
      'Noise_XX${psk != null ? 'psk0' : ''}_25519_ChaChaPoly_SHA256',
    );
    _h = name.length <= 32
        ? (Uint8List(32)..setAll(0, name))
        : sha256(name);
    _ck = _h;
    _mixHash(prologue);
  }

  final bool initiator;
  final KeyPairBytes staticKey;
  final Uint8List? psk;
  final Uint8List? testEphemeral;
  late Uint8List _h, _ck;
  CipherState _c = CipherState();
  late KeyPairBytes _e;
  Uint8List? _re, remoteStatic;

  void _mixHash(List<int> d) => _h = sha256([..._h, ...d]);
  void _mixKey(List<int> ikm) {
    final o = noiseHkdf(_ck, ikm, 2);
    _ck = o[0];
    _c = CipherState(o[1]);
  }

  void _mixPsk() {
    final o = noiseHkdf(_ck, psk!, 3);
    _ck = o[0];
    _mixHash(o[1]);
    _c = CipherState(o[2]);
  }

  Future<Uint8List> _seal(List<int> p) async {
    final c = await _c.encrypt(_h, p);
    _mixHash(c);
    return c;
  }

  Future<Uint8List> _open(Uint8List c) async {
    final p = await _c.decrypt(_h, c);
    _mixHash(c);
    return p;
  }

  Future<Uint8List> _writeE() async {
    _e = await KeyPairBytes.generate(testEphemeral);
    _mixHash(_e.public);
    if (psk != null) _mixKey(_e.public);
    return _e.public;
  }

  void _readE(Uint8List e) {
    _re = Uint8List.fromList(e);
    _mixHash(_re!);
    if (psk != null) _mixKey(_re!);
  }

  // -> [psk] e
  Future<Uint8List> write1(List<int> payload) async {
    if (psk != null) _mixPsk();
    final e = await _writeE();
    return concat([e, await _seal(payload)]);
  }

  Future<Uint8List> read1(Uint8List m) async {
    if (m.length < 32) throw const HandshakeFailed('Bad handshake');
    if (psk != null) _mixPsk();
    _readE(Uint8List.sublistView(m, 0, 32));
    return _open(Uint8List.sublistView(m, 32));
  }

  // <- e, ee, s, es
  Future<Uint8List> write2(List<int> payload) async {
    final e = await _writeE();
    _mixKey(await _e.dh(_re!));
    final s = await _seal(staticKey.public);
    _mixKey(await staticKey.dh(_re!));
    return concat([e, s, await _seal(payload)]);
  }

  Future<Uint8List> read2(Uint8List m) async {
    if (m.length < 80) throw const HandshakeFailed('Bad handshake');
    _readE(Uint8List.sublistView(m, 0, 32));
    _mixKey(await _e.dh(_re!));
    remoteStatic = await _open(Uint8List.sublistView(m, 32, 80));
    _mixKey(await _e.dh(remoteStatic!));
    return _open(Uint8List.sublistView(m, 80));
  }

  // -> s, se
  Future<Uint8List> write3(List<int> payload) async {
    final s = await _seal(staticKey.public);
    _mixKey(await staticKey.dh(_re!));
    return concat([s, await _seal(payload)]);
  }

  Future<Uint8List> read3(Uint8List m) async {
    if (m.length < 48) throw const HandshakeFailed('Bad handshake');
    remoteStatic = await _open(Uint8List.sublistView(m, 0, 48));
    _mixKey(await _e.dh(remoteStatic!));
    return _open(Uint8List.sublistView(m, 48));
  }

  Uint8List get handshakeHash => _h;

  /// (sending, receiving) keys for this side.
  (CipherState, CipherState) split() {
    final o = noiseHkdf(_ck, const [], 2);
    final a = CipherState(o[0]), b = CipherState(o[1]);
    return initiator ? (a, b) : (b, a);
  }
}
