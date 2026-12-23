import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'channel.dart';
import 'chacha.dart';
import 'noise.dart';
import 'util.dart';

/// Large files leave the main connection and travel over several connections
/// side by side ("lanes"). Each lane runs in its own isolate, so it uses its
/// own processor core and never makes the screen stutter.
///
/// A lane belongs to one transfer. Its keys come from the secured
/// conversation, so nobody else can open one or read it.

/// Bytes per piece. A piece has its own checksum and is what a broken
/// connection can cost at most.
const int kUnit = 4 << 20;
const int _frame = 256 * 1024;
const int _head = 13;
const int kFirst = 1, kLast = 2;
const int _fin = 4;

/// The head of every piece of file data, on lanes and on the main connection.
void writeHead(Uint8List b, int at, int flags, int item, int offset) =>
    ByteData.sublistView(b, at, at + _head)
      ..setUint8(0, flags)
      ..setUint32(1, item)
      ..setUint64(5, offset);

Uint8List sumBytes(XxHash64 x) => (ByteData(8)..setUint64(0, x.digest())).buffer.asUint8List();

class Unit {
  const Unit(this.item, this.from, this.to);
  final int item, from, to;
}

/// Where a lane can read a file: a path, or an open file number that Android
/// gave us.
typedef LaneFile = ({String? path, int? fd});

/// How many lanes this device can serve.
int laneCount() => (Platform.numberOfProcessors ~/ 2).clamp(1, 4);

class LanePool {
  LanePool._(this._lanes, this._events) {
    _events.listen(_on);
  }

  final List<_Lane> _lanes;
  final ReceivePort _events;
  final Completer<void> _gone = Completer();
  int _exits = 0;

  /// Ports the other device can connect to, when this side listens.
  List<int> ports = const [];

  /// Bytes moved since the last call.
  void Function(int bytes)? onBytes;

  /// A piece was sent, or has arrived and passed its checksum or not.
  void Function(Unit u, bool good)? onUnit;

  /// Connects to [ports] on [host], or listens when there is no [host].
  static Future<LanePool> start({
    required bool sending,
    required Uint8List secret,
    required int count,
    String? host,
    List<int>? ports,
    String? partFolder,
  }) async {
    final events = ReceivePort();
    final pool = LanePool._([for (var i = 0; i < count; i++) _Lane()], events);
    for (final (i, l) in pool._lanes.indexed) {
      l.isolate = await Isolate.spawn(
        _work,
        (events.sendPort, i, sending, _keys(secret, i), host, ports?[i], partFolder),
        onExit: events.sendPort,
        debugName: 'lane $i',
      );
    }
    if (host == null) {
      pool.ports = await Future.wait([for (final l in pool._lanes) l.port.future])
          .timeout(const Duration(seconds: 5), onTimeout: () => const []);
    }
    return pool;
  }

  static (Uint8List, Uint8List, Uint8List) _keys(Uint8List secret, int i) {
    final k = noiseHkdf(secret, utf8.encode('lane $i'), 3);
    return (k[0], k[1], k[2]);
  }

  void _on(Object? m) {
    if (m == null) {
      if (++_exits == _lanes.length) _gone.complete();
      return;
    }
    final (int i, String what, Object? data) = m as (int, String, Object?);
    final l = _lanes[i];
    switch (what) {
      case 'port':
        l.port.complete(data! as int);
      case 'up' when !l.ended:
        l.cmd = data! as SendPort;
        l.up.complete(true);
      case 'bytes':
        onBytes?.call(data! as int);
      case 'sent' when !l.ended:
        onUnit?.call(l.queue.removeFirst(), true);
        l.wake();
      case 'unit':
        final (int item, int from, int to, bool good) = data! as (int, int, int, bool);
        onUnit?.call(Unit(item, from, to), good);
      case 'end':
        l.error = data as String?;
        l.end();
    }
  }

  /// Waits until every lane is connected or has failed, but not for long.
  Future<int> connected({Duration limit = const Duration(seconds: 3)}) async {
    final r = await Future.wait([
      for (final l in _lanes) l.up.future.timeout(limit, onTimeout: () => false),
    ]);
    for (var i = 0; i < r.length; i++) {
      if (!r[i]) _lanes[i].kill();
    }
    return r.where((x) => x).length;
  }

  /// Sends [units] and returns those that no lane could deliver.
  Future<List<Unit>> send(List<Unit> units, Future<LaneFile> Function(int item) open) async {
    final work = Queue.of(units), elsewhere = <Unit>[];
    Object? failed;
    Future<void> run(_Lane l) async {
      while (!l.ended && failed == null) {
        // Three at a time, so that a lane never waits for its next piece.
        if (l.queue.length >= 3 || work.isEmpty) {
          if (l.queue.isEmpty) break;
          await l.changed();
          continue;
        }
        final u = work.removeFirst();
        l.queue.add(u);
        try {
          final f = await open(u.item);
          if (f.path == null && f.fd == null) {
            // Can only be read from start to end, which the caller does.
            l.queue.remove(u);
            elsewhere.add(u);
            continue;
          }
          l.cmd!.send((u.item, u.from, u.to, f.path, f.fd));
        } catch (e) {
          failed ??= e;
        }
      }
      if (l.ended) {
        if (l.error case final e? when e.startsWith('!')) failed ??= FileSystemException(e.substring(1));
        work.addAll(l.queue); // for the lanes that still work
        l.queue.clear();
      } else {
        l.cmd!.send(null);
        await l.finished.future;
      }
    }

    await Future.wait(_lanes.where((l) => l.cmd != null).map(run));
    if (failed != null) throw failed!;
    return [...work, ...elsewhere]..sort((a, b) => a.item != b.item ? a.item - b.item : a.from - b.from);
  }

  /// Completes when every lane has said that it is finished, or has broken.
  Future<void> drained() async {
    for (final l in _lanes) {
      if (l.cmd != null) await l.finished.future;
    }
  }

  Future<void> close() async {
    for (final l in _lanes) {
      l.kill();
    }
    await _gone.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    _events.close();
  }
}

class _Lane {
  late final Isolate isolate;
  SendPort? cmd;
  final Completer<int> port = Completer();
  final Completer<bool> up = Completer();
  final Completer<void> finished = Completer();

  /// Handed to the lane and not yet sent.
  final Queue<Unit> queue = Queue();
  String? error;
  bool ended = false;
  Completer<void>? _change;

  Future<void> changed() => ended ? Future.value() : (_change ??= Completer()).future;
  void wake() {
    _change?.complete();
    _change = null;
  }

  void end() {
    if (ended) return;
    ended = true;
    if (!up.isCompleted) up.complete(false);
    finished.complete();
    wake();
  }

  void kill() {
    isolate.kill(priority: Isolate.immediate);
    end();
  }
}

typedef _Start = (SendPort, int, bool, (Uint8List, Uint8List, Uint8List), String?, int?, String?);

Future<void> _work(_Start a) async {
  final (out, index, sending, keys, host, port, folder) = a;
  void tell(String what, [Object? data]) => out.send((index, what, data));
  final cmd = ReceivePort();
  _Pipe? pipe;
  String? error;
  try {
    pipe = port != null
        ? await _dial(host!, port, keys)
        : await _listen(keys, (n) => tell('port', n));
    tell('up', cmd.sendPort);
    if (sending) {
      await _send(pipe, ChaChaPoly(keys.$3), cmd, tell);
    } else {
      await _receive(pipe, ChaChaPoly(keys.$3), folder!, tell);
    }
    await pipe.close();
  } catch (e) {
    // A leading ! marks trouble with a file rather than with the connection.
    error = e is FileSystemException ? '!A file could not be read or saved: ${e.message}' : '$e';
    pipe?.destroy();
  }
  cmd.close();
  tell('end', error);
}

// The one who connects says hello and the one who listens answers, both with
// keys that only the two devices know.
final Uint8List _hello = utf8.encode('universal-transfer-lane');

Uint8List _sealed(Uint8List key) {
  final b = Uint8List(_hello.length + 16)..setAll(0, _hello);
  ChaChaPoly(key).seal(0, b, 0, _hello.length);
  return b;
}

Future<bool> _checks(_Pipe p, Uint8List key) async {
  final b = Uint8List(_hello.length + 16);
  await p.read(b, 0, b.length).timeout(const Duration(seconds: 3));
  return ChaChaPoly(key).open(0, b, 0, _hello.length);
}

Future<_Pipe> _dial(String host, int port, (Uint8List, Uint8List, Uint8List) k) async {
  final p = _Pipe(await RawSocket.connect(host, port, timeout: const Duration(seconds: 2)));
  try {
    await p.write(_sealed(k.$1));
    if (await _checks(p, k.$2)) return p;
  } catch (_) {}
  p.destroy();
  throw ChannelClosed('Not the other device');
}

Future<_Pipe> _listen((Uint8List, Uint8List, Uint8List) k, void Function(int) onPort) async {
  final srv = await bindAny(0, RawServerSocket.bind);
  onPort(srv.port);
  final won = Completer<_Pipe>();
  srv.listen((s) async {
    final p = _Pipe(s);
    try {
      if (!won.isCompleted && await _checks(p, k.$1) && !won.isCompleted) {
        won.complete(p);
        await p.write(_sealed(k.$2));
        return;
      }
    } catch (_) {}
    p.destroy();
  });
  final p = await won.future;
  await srv.close();
  return p;
}

/// Listens for IPv6 and IPv4 together where the system has both.
Future<T> bindAny<T>(int port, Future<T> Function(dynamic address, int port, {bool v6Only}) bind) async {
  try {
    return await bind(InternetAddress.anyIPv6, port, v6Only: false);
  } on SocketException {
    return bind(InternetAddress.anyIPv4, port);
  }
}

Future<void> _send(_Pipe p, ChaChaPoly c, ReceivePort cmd, void Function(String, [Object?]) tell) async {
  final b = Uint8List(4 + _head + _frame + 8 + 16);
  var nonce = 0, moved = 0;
  final clock = Stopwatch()..start();
  Future<void> push(int length) {
    ByteData.sublistView(b).setUint32(0, length + 16);
    c.seal(nonce++, b, 4, length);
    return p.write(b, 4 + length + 16);
  }

  _Source? open;
  var openItem = -1;
  await for (final m in cmd) {
    if (m == null) {
      writeHead(b, 4, _fin, 0, 0);
      await push(_head);
      break;
    }
    final (int item, int from, int to, String? path, int? fd) = m as (int, int, int, String?, int?);
    if (item != openItem) {
      open?.close();
      open = path != null ? _PathSource(path) : _FdSource(fd!);
      openItem = item;
    }
    final sum = XxHash64();
    for (var at = from; at < to;) {
      final n = to - at < _frame ? to - at : _frame;
      open!.read(b, 4 + _head, n, at);
      sum.add(Uint8List.sublistView(b, 4 + _head, 4 + _head + n));
      final last = at + n == to;
      writeHead(b, 4, (at == from ? kFirst : 0) | (last ? kLast : 0), item, at);
      var length = _head + n;
      if (last) {
        ByteData.sublistView(b).setUint64(4 + length, sum.digest());
        length += 8;
      }
      await push(length);
      at += n;
      moved += n;
      if (clock.elapsedMilliseconds > 60) {
        tell('bytes', moved);
        moved = 0;
        clock.reset();
      }
    }
    if (moved > 0 && to - from >= _frame) {
      tell('bytes', moved);
      moved = 0;
    }
    tell('sent');
  }
  if (moved > 0) tell('bytes', moved);
  open?.close();
}

Future<void> _receive(_Pipe p, ChaChaPoly c, String folder, void Function(String, [Object?]) tell) async {
  // The cipher is fastest on whole words, so the frame starts on one.
  final b = Uint8List(_head + _frame + 8 + 16), size = Uint8List(4);
  var nonce = 0, moved = 0;
  final clock = Stopwatch()..start();
  RandomAccessFile? f;
  var openItem = -1, item = -1, from = 0, next = 0;
  var sum = XxHash64();
  try {
    while (true) {
      await p.read(size, 0, 4);
      final n = ByteData.sublistView(size).getUint32(0);
      if (n < _head + 16 || n > b.length) throw const FormatException('Bad frame size');
      await p.read(b, 0, n);
      if (!c.open(nonce++, b, 0, n - 16)) throw const HandshakeFailed('The data was altered');
      final d = ByteData.sublistView(b);
      final flags = d.getUint8(0);
      if (flags & _fin != 0) break;
      final last = flags & kLast != 0;
      final i = d.getUint32(1), off = d.getUint64(5), end = n - 16 - (last ? 8 : 0);
      if (flags & kFirst != 0) {
        item = i;
        from = next = off;
        sum = XxHash64();
      } else if (i != item || off != next) {
        throw const FormatException('Data out of order');
      }
      if (i != openItem) {
        f?.closeSync();
        f = File('$folder${Platform.pathSeparator}$i.part').openSync(mode: FileMode.append);
        openItem = i;
      }
      sum.add(Uint8List.sublistView(b, _head, end));
      f!
        ..setPositionSync(off)
        ..writeFromSync(b, _head, end);
      next = off + end - _head;
      moved += end - _head;
      if (clock.elapsedMilliseconds > 60) {
        tell('bytes', moved);
        moved = 0;
        clock.reset();
      }
      if (last) tell('unit', (i, from, next, d.getUint64(end) == sum.digest()));
    }
    if (moved > 0) tell('bytes', moved);
  } finally {
    f?.closeSync();
  }
}

/// A socket that fills and empties our own buffers, so that a fast transfer
/// does not keep the garbage collector busy.
class _Pipe {
  _Pipe(this._s) {
    _s.setOption(SocketOption.tcpNoDelay, true);
    _s.writeEventsEnabled = false;
    _s.listen((e) {
      switch (e) {
        case RawSocketEvent.read:
          _take();
        case RawSocketEvent.write:
          _writable?.complete();
          _writable = null;
        case RawSocketEvent.readClosed || RawSocketEvent.closed:
          _take(); // what came just before the end
          _over();
      }
    }, onError: (Object e) => _over(), onDone: _over);
  }

  final RawSocket _s;
  final Queue<Uint8List> _in = Queue();
  int _at = 0, _have = 0;
  bool _closed = false;
  Completer<void>? _readable, _writable;

  void _take() {
    final d = _closed ? null : _s.read();
    if (d != null && d.isNotEmpty) {
      _in.add(d);
      _have += d.length;
      if (_have > 2 << 20) _s.readEventsEnabled = false;
    }
    _readable?.complete();
    _readable = null;
  }

  void _over() {
    _closed = true;
    _readable?.complete();
    _writable?.complete();
    _readable = _writable = null;
  }

  Future<void> read(Uint8List b, int from, int n) async {
    while (n > 0) {
      if (_in.isEmpty) {
        if (_closed) throw ChannelClosed();
        _s.readEventsEnabled = true;
        await (_readable = Completer()).future;
        continue;
      }
      final c = _in.first;
      final k = c.length - _at < n ? c.length - _at : n;
      b.setRange(from, from + k, c, _at);
      from += k;
      n -= k;
      _at += k;
      _have -= k;
      if (_at == c.length) {
        _in.removeFirst();
        _at = 0;
      }
    }
    if (_have < 1 << 20 && !_closed) _s.readEventsEnabled = true;
  }

  Future<void> write(Uint8List b, [int? length]) async {
    final n = length ?? b.length;
    for (var o = 0; o < n;) {
      if (_closed) throw ChannelClosed();
      o += _s.write(b, o, n - o);
      if (o < n) {
        _s.writeEventsEnabled = true;
        await (_writable = Completer()).future;
      }
    }
  }

  /// Hangs up only after the other side has read everything and hung up too.
  Future<void> close() async {
    try {
      _s.shutdown(SocketDirection.send);
      for (var i = 0; i < 100 && !_closed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    } catch (_) {}
    destroy();
  }

  void destroy() => _s.close();
}

abstract class _Source {
  void read(Uint8List into, int at, int n, int from);
  void close();
}

class _PathSource extends _Source {
  _PathSource(String path) : _f = File(path).openSync();
  final RandomAccessFile _f;
  int _pos = 0;
  @override
  void read(Uint8List into, int at, int n, int from) {
    if (from != _pos) _f.setPositionSync(from);
    for (var k = 0; k < n;) {
      final r = _f.readIntoSync(into, at + k, at + n);
      if (r <= 0) throw const FileSystemException('A file changed while it was being sent');
      k += r;
    }
    _pos = from + n;
  }

  @override
  void close() => _f.closeSync();
}

/// Reads an open file by number. Several lanes can share one, because every
/// read names its own position.
class _FdSource extends _Source {
  _FdSource(this._fd);
  final int _fd;
  static const int _size = _frame;
  final Pointer<Uint8> _buf = malloc<Uint8>(_size);
  static final int Function(int, Pointer<Uint8>, int, int) _pread = () {
    final l = DynamicLibrary.process();
    final name = l.providesSymbol('pread64') ? 'pread64' : 'pread';
    return l.lookupFunction<
      IntPtr Function(Int32, Pointer<Uint8>, Size, Int64),
      int Function(int, Pointer<Uint8>, int, int)
    >(name);
  }();

  @override
  void read(Uint8List into, int at, int n, int from) {
    for (var k = 0; k < n;) {
      final r = _pread(_fd, _buf, n - k, from + k);
      if (r <= 0) throw const FileSystemException('A file changed while it was being sent');
      into.setRange(at + k, at + k + r, _buf.asTypedList(r));
      k += r;
    }
  }

  @override
  void close() => malloc.free(_buf);
}
