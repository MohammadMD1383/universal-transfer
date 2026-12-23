import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Any ordered, reliable, two-way byte pipe: TCP, Bluetooth, USB, NFC.
///
/// Everything above this (encryption, transfer, resume) is shared, so a new
/// way to connect only has to implement this class.
abstract class ByteChannel {
  String get label;
  Stream<Uint8List> get input;

  /// Completes when the channel can take more data.
  Future<void> write(Uint8List data);
  Future<void> close();

  /// Data bytes per frame that suit this link.
  int get chunkSize => 64 * 1024;

  /// The other device's address, when this is a network connection beside
  /// which more can be opened.
  String? get host => null;

  /// A cable or a touch: being connected already proves which device it is, so
  /// nobody has to compare codes.
  bool get physical => false;
}

class ChannelClosed implements Exception {
  ChannelClosed([this.message = 'The connection was closed']);
  final String message;
  @override
  String toString() => message;
}

/// Pull-style reader over a channel, pausing the source for backpressure.
class ChannelReader {
  ChannelReader(ByteChannel ch) {
    _sub = ch.input.listen(
      (d) {
        if (d.isEmpty) return;
        _chunks.add(d);
        _have += d.length;
        _quiet.reset();
        if (_have > 4 << 20 && !_sub.isPaused) _sub.pause();
        _wake();
      },
      onError: (Object e) => end(e),
      onDone: () => end(ChannelClosed()),
    );
  }

  late final StreamSubscription<Uint8List> _sub;
  final List<Uint8List> _chunks = [];
  int _head = 0, _have = 0;
  Object? _error;
  Completer<void>? _waiter;
  final Stopwatch _quiet = Stopwatch()..start();
  final Completer<void> _ended = Completer();

  /// How long nothing has come in. Data nobody has read yet counts as life.
  Duration get quiet => _have > 0 ? Duration.zero : _quiet.elapsed;

  /// Completes when nothing more will come.
  Future<void> get ended => _ended.future;

  /// Gives up on the link. Whoever is reading gets [e].
  void end(Object e) {
    _error ??= e;
    if (!_ended.isCompleted) _ended.complete();
    _wake();
  }

  void _wake() {
    final w = _waiter;
    _waiter = null;
    w?.complete();
  }

  Future<Uint8List> read(int n) async {
    while (_have < n) {
      if (_error != null) throw _error!;
      if (_sub.isPaused) _sub.resume();
      await (_waiter = Completer<void>()).future;
    }
    _have -= n;
    _quiet.reset();
    if (_have < 1 << 20 && _sub.isPaused) _sub.resume();
    final first = _chunks.isEmpty ? Uint8List(0) : _chunks.first;
    if (first.length - _head >= n && n > 0) {
      final r = Uint8List.sublistView(first, _head, _head + n);
      _head += n;
      if (_head == first.length) {
        _chunks.removeAt(0);
        _head = 0;
      }
      return r;
    }
    final out = Uint8List(n);
    var o = 0, used = 0;
    while (o < n) {
      final c = _chunks[used];
      final k = (n - o) < (c.length - _head) ? n - o : c.length - _head;
      out.setRange(o, o + k, c, _head);
      o += k;
      _head += k;
      if (_head == c.length) {
        used++;
        _head = 0;
      }
    }
    if (used > 0) _chunks.removeRange(0, used);
    return out;
  }

  Future<void> cancel() async {
    end(ChannelClosed());
    await _sub.cancel();
  }
}

class SocketChannel extends ByteChannel {
  SocketChannel(this.socket, this.label, {this.host}) {
    socket.setOption(SocketOption.tcpNoDelay, true);
    socket.done.catchError((_) {});
  }
  final Socket socket;
  @override
  final String label;
  @override
  final String? host;
  @override
  int get chunkSize => 256 * 1024;
  @override
  Stream<Uint8List> get input => socket;
  int _pending = 0;

  @override
  Future<void> write(Uint8List data) async {
    socket.add(data);
    _pending += data.length;
    if (_pending >= 1 << 20) {
      _pending = 0;
      await socket.flush();
    }
  }

  @override
  Future<void> close() async {
    try {
      await socket.flush().timeout(const Duration(seconds: 3));
      await socket.close().timeout(const Duration(seconds: 3));
    } catch (_) {}
    socket.destroy();
  }
}

/// Two channels wired to each other, for tests and in-process use.
class MemoryChannel extends ByteChannel {
  MemoryChannel._(this.label);
  static (MemoryChannel, MemoryChannel) pair() {
    final a = MemoryChannel._('a'), b = MemoryChannel._('b');
    a._peer = b;
    b._peer = a;
    return (a, b);
  }

  late final MemoryChannel _peer;
  final StreamController<Uint8List> _in = StreamController();

  /// Test hook to drop the link after this many written bytes.
  int? failAfter;
  int written = 0;
  @override
  final String label;
  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  Future<void> write(Uint8List data) async {
    written += data.length;
    if (failAfter != null && written > failAfter!) {
      await close();
    }
    if (_peer._in.isClosed || _in.isClosed) throw ChannelClosed();
    _peer._in.add(Uint8List.fromList(data));
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<void> close() async {
    if (!_in.isClosed) unawaited(_in.close());
    if (!_peer._in.isClosed) unawaited(_peer._in.close());
  }
}
