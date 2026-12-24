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

/// How much one picture carries: codes side by side, and blocks in each code.
typedef DuplexLevel = ({int codes, int blocks});

/// Two-way: both screens show codes while both cameras read. Each frame also
/// reports what was received, so each side knows when it can stop and how
/// dense its codes can be for the other camera. The first frames swap one-time
/// keys, and everything after them is encrypted.
class DuplexLink {
  DuplexLink._(this._keys, this._outgoing, this._now);

  /// [now] is a clock in milliseconds, for tests.
  static Future<DuplexLink> create(Uint8List outgoing, {int Function()? now}) async {
    final w = Stopwatch()..start();
    return DuplexLink._(await KeyPairBytes.generate(), outgoing, now ?? () => w.elapsedMilliseconds);
  }

  /// From coarse to fine: every step makes the squares on the screen smaller
  /// or the picture taller. Six codes are two across and three down.
  static const List<DuplexLevel> levels = [
    (codes: 1, blocks: 1),
    (codes: 1, blocks: 2),
    (codes: 1, blocks: 4),
    (codes: 1, blocks: 6),
    (codes: 4, blocks: 2),
    (codes: 6, blocks: 2),
    (codes: 6, blocks: 3),
    (codes: 6, blocks: 4),
    (codes: 6, blocks: 5),
  ];
  static const int blockSize = 240;

  final KeyPairBytes _keys;
  final Uint8List _outgoing;
  final int Function() _now;
  FountainEncoder? _enc;
  final OpticalReceiver _dec = OpticalReceiver();
  Uint8List? _peer, _rxKey;
  int _seq = 0;
  bool peerHasAll = false, _peerHasKey = false;
  double peerProgress = 0;
  Uint8List? received;
  double get progress => received != null ? 1 : _dec.progress;
  static final _aead = DartChacha20.poly1305Aead();

  int _level = 4;
  DuplexLevel get level => _enc == null || !_peerHasKey ? levels[0] : levels[_level];

  // What was shown and what the other camera says it read, to find the
  // densest codes that still get across.
  int _shown = 0, _seenByPeer = 0, _lastReport = 0, _read = 0;
  int _since = 0, _heard = 0, _shownThen = 0, _seenThen = 0;
  final List<int> _avoid = List.filled(levels.length, -1);

  DuplexStage get stage => _peer == null
      ? DuplexStage.searching
      : received != null && peerHasAll
      ? DuplexStage.finished
      : DuplexStage.exchanging;

  /// Whether the other side has something to give. False until its first
  /// frame with data: a side that only receives sends an empty, sealed box.
  bool get peerSends => _dec.length > 16;

  /// Whether [f] was shown by a device that is face to face, rather than by a
  /// one-way [OpticalSender].
  static bool isFrame(Uint8List f) {
    final b = _check(f);
    return b != null && (b[2] == _T.hello.index || b[2] == _T.duplex.index);
  }

  int get _id => ByteData.sublistView(_keys.public).getUint32(0);

  Uint8List next() {
    final e = _enc;
    if (e == null || !_peerHasKey) {
      return _seal([
        [_magic0, _magic1, _T.hello.index],
        _keys.public,
        [e != null ? 1 : 0],
      ]);
    }
    _adapt();
    _shown++;
    final n = min(levels[_level].blocks, e.k);
    return _seal([
      [_magic0, _magic1, _T.duplex.index],
      _u32([_id, e.data.length, _seq]),
      [received != null ? 255 : (_dec.progress * 254).floor(), _read >> 8 & 255, _read & 255, n],
      for (var i = 0; i < n; i++) e.symbol(_seq++),
    ]);
  }

  void _adapt() {
    final t = _now();
    if (_since == 0) {
      _since = _heard = t;
      return;
    }
    void go(int to) {
      _level = to.clamp(0, levels.length - 1);
      _since = t;
      _shownThen = _shown;
      _seenThen = _seenByPeer;
    }

    if (t - _heard > 1500) {
      // Neither side may be able to read the other, so both make it easier.
      _heard = t;
      return go(_level - 1);
    }
    if (t - _since < 1200) return;
    final shown = _shown - _shownThen;
    if (shown < 4) return;
    final got = (_seenByPeer - _seenThen) / shown;
    if (got < .4) {
      _avoid[_level] = t + 8000;
      go(got < .1 ? _level - 2 : _level - 1);
    } else if (got > .7 && _level + 1 < levels.length && t > _avoid[_level + 1]) {
      go(_level + 1);
    } else {
      go(_level);
    }
  }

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
      _heard = _now();
      return;
    }
    if (b[2] != _T.duplex.index || b.length < 20 || _rxKey == null) return;
    final v = ByteData.sublistView(b);
    final id = v.getUint32(3), n = b[18];
    if (id != ByteData.sublistView(_peer!).getUint32(0) || n == 0 || (b.length - 19) % n != 0) return;
    _peerHasKey = true;
    _heard = _now();
    peerProgress = max(peerProgress, b[15] / 255);
    if (b[15] == 255) peerHasAll = true;
    final said = b[16] << 8 | b[17];
    _seenByPeer += (said - _lastReport) & 0xFFFF;
    _lastReport = said;
    _read++;
    if (received != null) return;
    final size = (b.length - 19) ~/ n, seq = v.getUint32(11);
    for (var i = 0; i < n; i++) {
      _dec.addParts(id, v.getUint32(7), seq + i, Uint8List.sublistView(b, 19 + i * size, 19 + (i + 1) * size));
    }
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
    _enc = FountainEncoder(sealed, min(blockSize, sealed.length));
  }

  static bool _less(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return a[i] < b[i];
    }
    return false;
  }
}
