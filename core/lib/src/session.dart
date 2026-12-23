import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'chacha.dart';
import 'channel.dart';
import 'noise.dart';
import 'util.dart';

class DeviceInfo {
  const DeviceInfo(this.name, this.os);
  final String name;
  final String os;
}

/// How this device identifies itself and whom it already trusts.
class LocalIdentity {
  LocalIdentity({required this.keys, required this.device, Set<String>? trusted})
    : trusted = trusted ?? {};
  final KeyPairBytes keys;
  DeviceInfo device;

  /// Hex public keys of devices the user has confirmed before.
  final Set<String> trusted;
  String get id => hex(keys.public);
}

enum FrameType { control, data, alive }

/// How the QR code that proves a session starts.
const proofPrefix = 'utransfer://v#';

typedef Frame = (FrameType, Uint8List);

/// An authenticated, encrypted conversation over any [ByteChannel].
class SecureSession {
  SecureSession._(
    this.channel,
    this._reader,
    this._tx,
    this._rx,
    this.initiator,
    this.peerKey,
    this.usedTicket,
    this._export,
  ) {
    // A device that walks out of range says no goodbye, and the system can
    // take many minutes to notice. So both sides show that they are there.
    _pulse = Timer.periodic(beat, (_) {
      if (_reader.quiet > silence) {
        _reader.end(ChannelClosed('The other device went silent'));
      } else {
        send(FrameType.alive, const []).ignore();
      }
    });
    _reader.ended.then((_) => _pulse.cancel());
  }

  static const beat = Duration(seconds: 4), silence = Duration(seconds: 16);
  late final Timer _pulse;

  /// Completes when the other device has hung up or gone silent.
  Future<void> get ended => _reader.ended;

  final ByteChannel channel;
  final ChannelReader _reader;
  final CipherState _tx, _rx;
  final Uint8List _export;
  final bool initiator;
  final Uint8List peerKey;

  /// Paired by scanning, tapping or typing a one-time ticket.
  final bool usedTicket;
  late DeviceInfo peer;

  /// Four digits that are equal on both screens unless someone is in between.
  late String code;

  /// The same on both sides unless someone is in between, for checking by
  /// machine: shown as a QR code or passed on by a touch.
  late Uint8List proof;

  /// Each side has proof of the other's identity, so no code check is needed.
  late bool verified;
  String get peerId => hex(peerKey);
  Future<void> _lock = Future.value();
  static const _maxFrame = 4 << 20;

  static Uint8List tokenId(Uint8List token) =>
      Uint8List.sublistView(sha256([...utf8.encode('ut-token'), ...token]), 0, 8);

  static Uint8List _psk(Uint8List token) =>
      sha256([...utf8.encode('ut-psk'), ...token]);

  static Uint8List _prologue(Uint8List hello) => concat([utf8.encode('UniversalTransfer/2'), hello]);

  /// Device that opened the connection. Pass [token] and [expectPeer] from a
  /// ticket when there is one.
  static Future<SecureSession> connect(
    ByteChannel ch,
    LocalIdentity me, {
    Uint8List? token,
    Uint8List? expectPeer,
  }) => _guard(ch, () async {
    final hello = token == null
        ? Uint8List.fromList([0])
        : concat([
            [1],
            tokenId(token),
          ]);
    final r = ChannelReader(ch);
    final n = NoiseXX(
      initiator: true,
      staticKey: me.keys,
      prologue: _prologue(hello),
      psk: token == null ? null : _psk(token),
    );
    await _sendRaw(ch, concat([hello, await n.write1(const [])]));
    await n.read2(await _readRaw(r));
    if (expectPeer != null && !bytesEqual(expectPeer, n.remoteStatic!)) {
      throw const HandshakeFailed('This is not the device you scanned');
    }
    await _sendRaw(ch, await n.write3(const []));
    return _finish(ch, r, n, me, token != null);
  });

  /// Device that was connected to. [findToken] looks up a live ticket.
  static Future<SecureSession> accept(
    ByteChannel ch,
    LocalIdentity me, {
    Uint8List? Function(Uint8List tokenId)? findToken,
  }) => _guard(ch, () async {
    final r = ChannelReader(ch);
    final m = await _readRaw(r);
    final withToken = m.isNotEmpty && m[0] == 1;
    final cut = withToken ? 9 : 1;
    if (m.length < cut + 32) throw const HandshakeFailed('Bad handshake');
    final hello = Uint8List.sublistView(m, 0, cut);
    Uint8List? token;
    if (withToken) {
      token = findToken?.call(Uint8List.sublistView(hello, 1));
      if (token == null) {
        throw const HandshakeFailed('That pairing code is no longer valid');
      }
    }
    final n = NoiseXX(
      initiator: false,
      staticKey: me.keys,
      prologue: _prologue(hello),
      psk: token == null ? null : _psk(token),
    );
    await n.read1(Uint8List.sublistView(m, cut));
    await _sendRaw(ch, await n.write2(const []));
    await n.read3(await _readRaw(r));
    return _finish(ch, r, n, me, token != null);
  });

  static Future<SecureSession> _guard(
    ByteChannel ch,
    Future<SecureSession> Function() f,
  ) async {
    try {
      return await f().timeout(
        const Duration(seconds: 30),
        onTimeout: () => throw const HandshakeFailed('The other device did not answer'),
      );
    } catch (_) {
      unawaited(ch.close());
      rethrow;
    }
  }

  static Future<SecureSession> _finish(
    ByteChannel ch,
    ChannelReader r,
    NoiseXX n,
    LocalIdentity me,
    bool ticket,
  ) async {
    final (tx, rx) = n.split();
    final s = SecureSession._(ch, r, tx, rx, n.initiator, n.remoteStatic!, ticket, n.export('session'));
    // Commit, answer, reveal: neither side (nor anyone in between) can steer
    // the code, so a four-digit match leaves a 1 in 10,000 chance per attempt.
    final nonce = randomBytes(16);
    final hello = {
      'name': me.device.name,
      'os': me.device.os,
      'trust': ticket || me.trusted.contains(s.peerId),
    };
    late Map<String, dynamic> ph;
    late Uint8List ni, nr;
    if (n.initiator) {
      await s.sendJson({...hello, 'commit': hex(sha256(nonce))});
      ph = await s.readJson();
      await s.sendJson({'reveal': hex(nonce)});
      ni = nonce;
      nr = unhex(ph['nonce'] as String);
    } else {
      ph = await s.readJson();
      await s.sendJson({...hello, 'nonce': hex(nonce)});
      ni = unhex((await s.readJson())['reveal'] as String);
      nr = nonce;
      if (hex(sha256(ni)) != ph['commit']) {
        throw const HandshakeFailed('The pairing check failed');
      }
    }
    final d = sha256([...utf8.encode('ut-code'), ...n.handshakeHash, ...ni, ...nr]);
    final v = ByteData.sublistView(d).getUint32(0) % 10000;
    s.code = v.toString().padLeft(4, '0');
    s.proof = Uint8List.sublistView(sha256([...utf8.encode('ut-proof'), ...d]), 0, 16);
    String clean(Object? x) {
      final t = '$x'.replaceAll(RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'), ' ');
      return t.length > 60 ? t.substring(0, 60) : t;
    }

    s.peer = DeviceInfo(clean(ph['name']), clean(ph['os']));
    s.verified = ch.physical || (hello['trust'] as bool) && ph['trust'] == true;
    return s;
  }

  static Future<void> _sendRaw(ByteChannel ch, Uint8List m) =>
      ch.write(concat([[m.length >> 8, m.length & 255], m]));

  static Future<Uint8List> _readRaw(ChannelReader r) async {
    final l = await r.read(2);
    return r.read(l[0] << 8 | l[1]);
  }

  Future<void> send(FrameType t, List<Uint8List> parts) {
    final run = _lock.then((_) async {
      final n = parts.fold(1, (int a, p) => a + p.length);
      final b = Uint8List(4 + n + ChaChaPoly.tagLength);
      ByteData.sublistView(b).setUint32(0, b.length - 4);
      b[4] = t.index;
      var o = 5;
      for (final p in parts) {
        b.setAll(o, p);
        o += p.length;
      }
      _tx.sealFrame(b, 4);
      // A silent device leaves a write waiting for ever. One that hangs up may
      // well have read this first, so that alone does not make it a failure.
      final write = channel.write(b);
      await Future.any([
        write,
        _reader.ended.then((_) => write.timeout(const Duration(seconds: 3), onTimeout: () => throw ChannelClosed())),
      ]);
    });
    _lock = run.catchError((_) {});
    return run;
  }

  Future<Frame> read() async {
    while (true) {
      final f = await _next();
      if (f.$1 != FrameType.alive) return f;
    }
  }

  Future<Frame> _next() async {
    final len = ByteData.sublistView(await _reader.read(4)).getUint32(0);
    if (len < 1 || len > _maxFrame) throw const HandshakeFailed('Bad frame size');
    // A copy of its own, because it is decrypted in place.
    final b = _rx.openFrame(Uint8List.fromList(await _reader.read(len)));
    if (b.isEmpty || b[0] >= FrameType.values.length) {
      throw const HandshakeFailed('Unknown frame');
    }
    return (FrameType.values[b[0]], Uint8List.sublistView(b, 1));
  }

  /// The text of the QR code that proves this session to the other device.
  String get proofText => '$proofPrefix${base64Url.encode(proof).replaceAll('=', '')}';

  /// A key only these two devices know, different for every [salt].
  Uint8List secret(Uint8List salt) => noiseHkdf(_export, salt, 1).first;

  Future<void> sendJson(Map<String, dynamic> m) =>
      send(FrameType.control, [utf8.encode(jsonEncode(m))]);

  Future<Map<String, dynamic>> readJson() async {
    final (t, b) = await read();
    if (t != FrameType.control) throw const HandshakeFailed('Unexpected data');
    return jsonDecode(utf8.decode(b)) as Map<String, dynamic>;
  }

  Future<void> close() async {
    await _lock.timeout(const Duration(seconds: 2), onTimeout: () {});
    await channel.close();
    await _reader.cancel();
  }
}
