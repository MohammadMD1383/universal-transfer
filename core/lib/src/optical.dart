import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'fountain.dart';
import 'noise.dart' show KeyPairBytes, noiseHkdf, sha256;
import 'util.dart';

/// Frames carried by QR codes, one frame per code.
///
///   'U' 'Q' type session(4) length(4) seq(4) block... crc32(4)
const _magic0 = 0x55, _magic1 = 0x51;
const int opticalOverhead = 19;
const int opticalMaxBytes = 8 << 20;

enum _T { data, hello, duplex }

Uint8List _seal(List<List<int>> parts) {
  final b = concat(parts);
  final c = ByteData(4)..setUint32(0, crc32(b));
  return concat([b, c.buffer.asUint8List()]);
}

Uint8List _u32(List<int> v) {
  final d = ByteData(v.length * 4);
  for (final (i, x) in v.indexed) {
    d.setUint32(i * 4, x);
  }
  return d.buffer.asUint8List();
}

Uint8List? _check(Uint8List f) {
  if (f.length < 8 || f[0] != _magic0 || f[1] != _magic1) return null;
  final n = f.length - 4;
  if (ByteData.sublistView(f).getUint32(n) != crc32(Uint8List.sublistView(f, 0, n))) return null;
  return Uint8List.sublistView(f, 0, n);
}

/// One-way: show frames until the other camera has them all.
class OpticalSender {
  OpticalSender(Uint8List data, {int blockSize = 600})
    : _e = FountainEncoder(data, min(blockSize, max(24, data.length))) {
    if (data.length > opticalMaxBytes) throw ArgumentError('Too large for light transfer');
  }
  final FountainEncoder _e;
  final int _session = ByteData.sublistView(randomBytes(4)).getUint32(0);
  int _seq = 0;
  int get blocks => _e.k;
  Uint8List next() => frame(_seq++);
  Uint8List frame(int seq) => _seal([
    [_magic0, _magic1, _T.data.index],
    _u32([_session, _e.data.length, seq]),
    _e.symbol(seq),
  ]);

  /// The fixed codes for a still picture: all blocks at once, plus spares.
  List<Uint8List> still({int spare = 0}) => [for (var i = 0; i < blocks + spare; i++) frame(i)];
}

class OpticalReceiver {
  int? _session;
  FountainDecoder? _d;
  int frames = 0;
  double get progress => _d == null ? 0 : _d!.rank / _d!.k;
  int get length => _d?.length ?? 0;
  Uint8List? result;

  static bool isFrame(Uint8List b) => _check(b) != null;

  bool add(Uint8List f) {
    final b = _check(f);
    if (b == null || b[2] != _T.data.index || b.length <= 15) return false;
    final v = ByteData.sublistView(b);
    return addParts(v.getUint32(3), v.getUint32(7), v.getUint32(11), Uint8List.sublistView(b, 15));
  }

  bool addParts(int session, int len, int seq, Uint8List block) {
    if (len > opticalMaxBytes || block.isEmpty) return false;
    if (session != _session) {
      if (result != null) return false;
      _session = session;
      _d = FountainDecoder(len, block.length);
      frames = 0;
    }
    final d = _d!;
    if (d.length != len || d.blockSize != block.length || result != null) return false;
    frames++;
    final news = d.add(seq, block);
    if (d.done) result = d.result();
    return news;
  }
}

enum DuplexStage { searching, exchanging, finished }

/// Two-way: both screens show codes while both cameras read. Each frame also
/// reports what was received, so each side knows when it can stop. The first
/// frames swap one-time keys, and everything after them is encrypted.
class DuplexLink {
  DuplexLink._(this._keys, this._outgoing, this._block);

  static Future<DuplexLink> create(Uint8List outgoing, {int blockSize = 300}) async =>
      DuplexLink._(await KeyPairBytes.generate(), outgoing, blockSize);

  final KeyPairBytes _keys;
  final Uint8List _outgoing;
  int _block;
  FountainEncoder? _enc;
  final OpticalReceiver _dec = OpticalReceiver();
  Uint8List? _peer, _rxKey;
  int _seq = 0;
  bool peerHasAll = false, _peerHasKey = false;
  double peerProgress = 0;
  Uint8List? received;
  double get progress => received != null ? 1 : _dec.progress;
  static final _aead = DartChacha20.poly1305Aead();

  DuplexStage get stage => _peer == null
      ? DuplexStage.searching
      : received != null && peerHasAll
      ? DuplexStage.finished
      : DuplexStage.exchanging;

  int get _id => ByteData.sublistView(_keys.public).getUint32(0);

  Uint8List next() {
    if (_enc == null || !_peerHasKey) {
      return _seal([
        [_magic0, _magic1, _T.hello.index],
        _keys.public,
        [_enc != null ? 1 : 0],
      ]);
    }
    final e = _enc!;
    return _seal([
      [_magic0, _magic1, _T.duplex.index],
      _u32([_id, e.data.length, _seq]),
      [received != null ? 255 : (_dec.progress * 254).floor()],
      e.symbol(_seq++),
    ]);
  }

  /// Bytes per code. Lower it when the peer's camera struggles.
  int get blockSize => _block;

  Future<void> onFrame(Uint8List f) async {
    final b = _check(f);
    if (b == null) return;
    if (b[2] == _T.hello.index && b.length == 36) {
      final pub = Uint8List.fromList(b.sublist(3, 35));
      if (bytesEqual(pub, _keys.public)) return; // our own reflection
      if (_peer == null) {
        _peer = pub;
        await _derive(pub);
      }
      if (bytesEqual(pub, _peer!) && b[35] == 1) _peerHasKey = true;
      return;
    }
    if (b[2] != _T.duplex.index || b.length < 17 || _rxKey == null) return;
    final v = ByteData.sublistView(b);
    final id = v.getUint32(3);
    if (id != ByteData.sublistView(_peer!).getUint32(0)) return;
    _peerHasKey = true;
    peerProgress = b[15] / 255;
    if (b[15] == 255) peerHasAll = true;
    if (received != null) return;
    _dec.addParts(id, v.getUint32(7), v.getUint32(11), Uint8List.sublistView(b, 16));
    final r = _dec.result;
    if (r != null) {
      received = Uint8List.fromList(await _aead.decrypt(
        SecretBox(r.sublist(0, r.length - 16), nonce: Uint8List(12), mac: Mac(r.sublist(r.length - 16))),
        secretKey: SecretKeyData(_rxKey!),
      ));
    }
  }

  Future<void> _derive(Uint8List peer) async {
    final secret = await _keys.dh(peer);
    final low = _less(_keys.public, peer);
    final salt = sha256([
      ...utf8.encode('ut-duplex'),
      ...low ? _keys.public : peer,
      ...low ? peer : _keys.public,
    ]);
    final k = noiseHkdf(salt, secret, 2);
    _rxKey = k[low ? 1 : 0];
    final box = await _aead.encrypt(
      _outgoing,
      secretKey: SecretKeyData(k[low ? 0 : 1]),
      nonce: Uint8List(12),
    );
    final sealed = concat([box.cipherText, box.mac.bytes]);
    _block = min(_block, sealed.length);
    _enc = FountainEncoder(sealed, _block);
  }

  static bool _less(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return a[i] < b[i];
    }
    return false;
  }
}
