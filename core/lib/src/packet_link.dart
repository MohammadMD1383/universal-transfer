import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'channel.dart';

/// Makes a byte pipe out of small messages that may be lost or doubled, such
/// as Bluetooth LE writes and notifications. Sliding window, cumulative
/// acknowledgements, resend on silence.
class PacketLink extends ByteChannel {
  PacketLink({
    required this.label,
    required this.sendPacket,
    required Stream<Uint8List> packets,
    required this.maxPacket,
    this.window = 24,
    this.onClose,
    Duration resendAfter = const Duration(milliseconds: 700),
  }) : _wait = resendAfter {
    _sub = packets.listen(_onPacket, onDone: _finish, onError: (_) => _finish());
    _timer = Timer.periodic(resendAfter ~/ 4, (_) => _tick());
  }

  static const _dataType = 0, _ackType = 1, _closeType = 2;
  static const _header = 5;

  @override
  final String label;
  final Future<void> Function(Uint8List) sendPacket;
  final int Function() maxPacket;
  final int window;
  final Future<void> Function()? onClose;
  final Duration _wait;
  late final StreamSubscription<Uint8List> _sub;
  late final Timer _timer;
  final StreamController<Uint8List> _in = StreamController();
  final Queue<(int, Uint8List)> _unacked = Queue();
  Completer<void>? _room;
  int _next = 0, _expected = 0, _sinceAck = 0, _silent = 0;
  DateTime _lastAck = DateTime.now();
  bool _closed = false;
  Future<void> _out = Future.value();

  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  int get chunkSize => 4096;

  void _post(int type, int seq, [Uint8List? body]) {
    final p = Uint8List(_header + (body?.length ?? 0));
    p[0] = type;
    ByteData.sublistView(p)
      ..setUint16(1, seq)
      ..setUint16(3, _expected);
    if (body != null) p.setAll(_header, body);
    _out = _out.then((_) => _closed && type != _closeType ? null : sendPacket(p)).catchError((_) {});
    _sinceAck = 0;
  }

  static bool _before(int a, int b) => ((b - a) & 0xFFFF) < 0x8000 && a != b;

  @override
  Future<void> write(Uint8List data) async {
    for (var o = 0; o < data.length;) {
      while (_unacked.length >= window) {
        if (_closed) throw ChannelClosed();
        await (_room ??= Completer<void>()).future;
      }
      if (_closed) throw ChannelClosed();
      final n = min(maxPacket() - _header, data.length - o);
      final part = Uint8List.fromList(Uint8List.sublistView(data, o, o + n));
      if (_unacked.isEmpty) _lastAck = DateTime.now();
      _unacked.add((_next, part));
      _post(_dataType, _next, part);
      _next = (_next + 1) & 0xFFFF;
      o += n;
    }
  }

  void _onPacket(Uint8List p) {
    if (p.length < _header || _closed) return;
    final v = ByteData.sublistView(p);
    final ack = v.getUint16(3);
    _silent = 0;
    var moved = false;
    while (_unacked.isNotEmpty && _before(_unacked.first.$1, ack)) {
      _unacked.removeFirst();
      moved = true;
    }
    if (moved) {
      _lastAck = DateTime.now();
      _room?.complete();
      _room = null;
    }
    if (p[0] == _closeType) {
      _finish();
    } else if (p[0] == _dataType) {
      final seq = v.getUint16(1);
      if (seq == _expected) {
        _expected = (_expected + 1) & 0xFFFF;
        _in.add(Uint8List.sublistView(p, _header));
        if (++_sinceAck >= window ~/ 3) _post(_ackType, 0);
      } else {
        _post(_ackType, 0);
      }
    }
  }

  void _tick() {
    if (_sinceAck > 0) _post(_ackType, 0);
    if (_unacked.isEmpty || DateTime.now().difference(_lastAck) < _wait) return;
    if (++_silent > 12) return _finish();
    _lastAck = DateTime.now();
    for (final (s, d) in _unacked.take(max(4, window ~/ 2))) {
      _post(_dataType, s, d);
    }
  }

  void _finish() {
    if (_closed) return;
    _closed = true;
    _timer.cancel();
    _room?.complete();
    _room = null;
    unawaited(_sub.cancel());
    unawaited(_in.close());
    unawaited(onClose?.call());
  }

  @override
  Future<void> close() async {
    final end = DateTime.now().add(const Duration(seconds: 4));
    while (!_closed && _unacked.isNotEmpty && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    if (_closed) return;
    _post(_closeType, 0);
    await _out;
    _finish();
  }
}
