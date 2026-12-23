import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'channel.dart';
import 'lan.dart';

/// Speaks to an iPhone's USB port directly, for hosts that have no Apple
/// service to do it: an Android phone with the cable in its own port.
///
/// The iPhone carries small TCP-like connections inside USB packets. Its app
/// sees an ordinary connection to its normal port.
class MuxHost {
  MuxHost._(this._pipe) {
    _r = ChannelReader(_pipe);
  }

  final ByteChannel _pipe;
  late final ChannelReader _r;
  final Map<int, _MuxStream> _open = {};
  int _version = 0, _tx = 0, _rx = 0xFFFF, _nextPort = 1 + Random().nextInt(30000);
  Object? _error;
  static const _mVersion = 0, _mControl = 1, _mSetup = 2, _mTcp = 6;

  /// Every USB packet stays within one 16 KB transfer.
  static const _maxPacket = 16384, _tcpHead = 20;

  static Future<MuxHost> start(ByteChannel pipe) async {
    final h = MuxHost._(pipe);
    try {
      await h._hello().timeout(const Duration(seconds: 6),
          onTimeout: () => throw ChannelClosed('The iPhone did not answer on the cable. Unlock it and try again.'));
    } catch (_) {
      await pipe.close();
      rethrow;
    }
    unawaited(h._loop());
    return h;
  }

  Future<void> _hello() async {
    final v = ByteData(12)..setUint32(0, 2);
    await _packet(_mVersion, v.buffer.asUint8List());
    final (kind, b) = await _read();
    if (kind != _mVersion || b.length < 8) throw ChannelClosed('Unexpected answer from the iPhone');
    _version = ByteData.sublistView(b).getUint32(0);
    if (_version >= 2) await _packet(_mSetup, Uint8List.fromList([7]));
  }

  Future<void> _sending = Future.value();
  Future<void> _packet(int kind, Uint8List body, [Uint8List? data]) {
    final head = _version < 2 ? 8 : 16, n = head + body.length + (data?.length ?? 0);
    final b = Uint8List(n), d = ByteData.sublistView(b);
    d
      ..setUint32(0, kind)
      ..setUint32(4, n);
    if (head == 16) {
      if (kind == _mSetup) {
        _tx = 0;
        _rx = 0xFFFF;
      }
      d
        ..setUint32(8, 0xFEEDFACE)
        ..setUint16(12, _tx++ & 0xFFFF)
        ..setUint16(14, _rx);
    }
    b.setAll(head, body);
    if (data != null) b.setAll(head + body.length, data);
    return _sending = _sending.then((_) => _pipe.write(b));
  }

  Future<(int, Uint8List)> _read() async {
    final h = await _r.read(8), d = ByteData.sublistView(h);
    final kind = d.getUint32(0), n = d.getUint32(4), head = _version < 2 ? 8 : 16;
    if (n < head || n > 1 << 17) throw ChannelClosed('The cable connection lost its place');
    if (head == 16) _rx = ByteData.sublistView(await _r.read(8)).getUint16(6);
    return (kind, await _r.read(n - head));
  }

  Future<void> _loop() async {
    try {
      while (true) {
        final (kind, b) = await _read();
        if (kind == _mTcp && b.length >= _tcpHead) {
          final to = ByteData.sublistView(b).getUint16(2);
          await _open[to]?._arrived(b);
        } else if (kind == _mControl && b.isNotEmpty && b[0] == 3) {
          throw ChannelClosed('The iPhone reported: ${utf8.decode(b.sublist(1), allowMalformed: true)}');
        }
      }
    } catch (e) {
      _error = e;
      for (final c in _open.values.toList()) {
        c._end();
      }
      await _r.cancel();
    }
  }

  /// Opens the app's port on the iPhone.
  Future<ByteChannel> connect([int port = kTransferPort]) async {
    if (_error != null) throw _error!;
    final c = _MuxStream(this, _nextPort++, port);
    _open[c._from] = c;
    await c._segment(_syn);
    await c._ready.future.timeout(const Duration(seconds: 6), onTimeout: () {
      _open.remove(c._from);
      throw ChannelClosed('Open Universal Transfer on the iPhone and unlock it');
    });
    return c;
  }

  Future<void> close() => _pipe.close();
}

const int _syn = 2, _rst = 4, _ack = 16;

class _MuxStream extends ByteChannel {
  _MuxStream(this._host, this._from, this._to) {
    _in = StreamController(onResume: () => _acknowledge().ignore());
  }

  final MuxHost _host;
  final int _from, _to;
  final Completer<void> _ready = Completer();
  late final StreamController<Uint8List> _in;
  static const _window = 131072;

  // What we have sent and they have confirmed, and the other way round.
  int _seq = 0, _seqSeen = 0, _theirWindow = 0, _got = 0, _gotSaid = 0;
  Completer<void>? _room;
  bool _closed = false;

  @override
  String get label => 'USB cable';
  @override
  int get chunkSize => 128 * 1024;
  @override
  Stream<Uint8List> get input => _in.stream;

  Future<void> _segment(int flags, [Uint8List? data]) {
    final t = ByteData(MuxHost._tcpHead)
      ..setUint16(0, _from)
      ..setUint16(2, _to)
      ..setUint32(4, _seq & 0xFFFFFFFF)
      ..setUint32(8, _got & 0xFFFFFFFF)
      ..setUint8(12, 5 << 4)
      ..setUint8(13, flags)
      ..setUint16(14, _window >> 8);
    _gotSaid = _got;
    return _host._packet(MuxHost._mTcp, t.buffer.asUint8List(), data);
  }

  Future<void> _acknowledge() async {
    if (_got != _gotSaid && !_closed) await _segment(_ack);
  }

  Future<void> _arrived(Uint8List b) async {
    final d = ByteData.sublistView(b), flags = d.getUint8(13);
    if (flags & _rst != 0) {
      if (!_ready.isCompleted) _ready.completeError(ChannelClosed('Open Universal Transfer on the iPhone'));
      return _end();
    }
    // Sequence numbers wrap at 4 GB; ours keep counting.
    _seqSeen += (d.getUint32(8) - _seqSeen) & 0xFFFFFFFF;
    _theirWindow = d.getUint16(14) << 8;
    if (!_ready.isCompleted) {
      if (flags & (_syn | _ack) != _syn | _ack) return;
      _seq++;
      _got++;
      _seqSeen = 1;
      await _segment(_ack);
      return _ready.complete();
    }
    _room?.complete();
    _room = null;
    final head = (d.getUint8(12) >> 4) * 4;
    if (b.length <= head) return;
    _got += b.length - head;
    if (!_in.isClosed) _in.add(Uint8List.sublistView(b, head));
    // While nobody reads, the iPhone waits at the end of its window.
    if (!_in.isPaused && (_got - _gotSaid >= 32768 || b.length < 4096)) await _acknowledge();
  }

  @override
  Future<void> write(Uint8List data) async {
    for (var o = 0; o < data.length;) {
      if (_closed) throw ChannelClosed('The cable was unplugged');
      final room = _theirWindow - (_seq - _seqSeen);
      if (room <= 0) {
        await (_room ??= Completer()).future;
        continue;
      }
      var n = min(min(room, data.length - o), MuxHost._maxPacket - 16 - MuxHost._tcpHead);
      // A transfer that ends exactly on a USB packet would need an empty one
      // after it, so such a piece is sent one byte shorter.
      if ((n + 16 + MuxHost._tcpHead) % 512 == 0 && n > 1) n--;
      final part = Uint8List.sublistView(data, o, o + n);
      final sent = _segment(_ack, part);
      _seq += n;
      o += n;
      await sent;
    }
  }

  void _end() {
    if (_closed) return;
    _closed = true;
    _host._open.remove(_from);
    _room?.complete();
    _room = null;
    if (!_ready.isCompleted) _ready.completeError(ChannelClosed());
    if (!_in.isClosed) _in.close();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    try {
      await _segment(_rst).timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    } catch (_) {}
    _end();
    await _host.close();
  }
}
