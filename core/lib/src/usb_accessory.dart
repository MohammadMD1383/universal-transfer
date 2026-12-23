import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'channel.dart';

/// Talks to the Android app over a plain USB cable with Android Open Accessory.
/// The computer asks the phone to switch to accessory mode; Android then opens
/// the app. No developer mode and no network needed. Uses libusb.
class UsbAccessory {
  static const _google = 0x18D1;
  static const _strings = [
    'Universal Transfer', 'Universal Transfer', 'Universal Transfer', '1.0',
    '', '1',
  ];

  static DynamicLibrary? _load() {
    final names = Platform.isWindows
        ? ['libusb-1.0.dll']
        : Platform.isMacOS
        ? ['libusb-1.0.dylib', '/opt/homebrew/lib/libusb-1.0.dylib', '/usr/local/lib/libusb-1.0.dylib']
        : ['libusb-1.0.so.0', 'libusb-1.0.so'];
    for (final n in names) {
      try {
        return DynamicLibrary.open(n);
      } catch (_) {}
    }
    return null;
  }

  static bool get available => _load() != null;

  /// Finds a phone, switches it if needed and opens the pipe. Null when no
  /// Android phone is connected.
  static Future<ByteChannel?> open() async {
    final out = ReceivePort(), exit = ReceivePort();
    await Isolate.spawn(_worker, out.sendPort, onExit: exit.sendPort);
    final it = StreamIterator(out);
    unawaited(exit.first.then((_) => out.close()));
    if (!await it.moveNext()) return null;
    final first = it.current;
    if (first is! SendPort) {
      out.close();
      if (first is String) throw ChannelClosed(first);
      return null;
    }
    return _UsbChannel(first, it, out);
  }

  /// Runs in its own isolate because libusb reads block.
  static void _worker(SendPort out) {
    final lib = _load();
    if (lib == null) {
      out.send('libusb is not installed on this computer');
      return;
    }
    final u = _LibUsb(lib);
    final ctx = calloc<Pointer<Void>>();
    if (u.init(ctx) != 0) {
      out.send('The USB system could not be opened');
      return;
    }
    final c = ctx.value;
    var h = _openAccessory(u, c);
    if (h == nullptr && _switchPhones(u, c)) {
      for (var i = 0; i < 25 && h == nullptr; i++) {
        sleep(const Duration(milliseconds: 200));
        h = _openAccessory(u, c);
      }
    }
    if (h == nullptr) {
      out.send(null);
      u.exit(c);
      return;
    }
    if (u.claim(h, 0) != 0) {
      out.send('Another program is using the phone');
      u.close(h);
      u.exit(c);
      return;
    }
    // Accessory interface: bulk endpoint 0x81 in, 0x01 or 0x02 out.
    final outEp = u.outEndpoint(h);
    final cmd = ReceivePort();
    out.send(cmd.sendPort);
    final n = calloc<Int32>(), buf = calloc<Uint8>(16384);
    var open = true;
    void finish() {
      if (!open) return;
      open = false;
      cmd.close();
      u.release(h, 0);
      u.close(h);
      u.exit(c);
      calloc
        ..free(n)
        ..free(buf)
        ..free(ctx);
      out.send(false);
    }

    cmd.listen((m) {
      if (!open) return;
      if (m is! (int, Uint8List)) return finish();
      final d = m.$2;
      final p = calloc<Uint8>(d.length);
      p.asTypedList(d.length).setAll(0, d);
      var o = 0;
      while (o < d.length) {
        final k = d.length - o > 16384 ? 16384 : d.length - o;
        final r = u.bulk(h, outEp, p + o, k, n, 5000);
        if (r != 0) {
          calloc.free(p);
          return finish();
        }
        o += n.value;
      }
      calloc.free(p);
      out.send(m.$1);
    });
    void poll() {
      if (!open) return;
      final r = u.bulk(h, 0x81, buf, 16384, n, 8);
      if (n.value > 0) out.send(Uint8List.fromList(buf.asTypedList(n.value)));
      if (r != 0 && r != -7) return finish(); // -7 is a timeout
      Timer.run(poll);
    }

    poll();
  }

  static Pointer<Void> _openAccessory(_LibUsb u, Pointer<Void> c) {
    for (final pid in [0x2D00, 0x2D01]) {
      final h = u.openId(c, _google, pid);
      if (h != nullptr) return h;
    }
    return nullptr;
  }

  static bool _switchPhones(_LibUsb u, Pointer<Void> c) {
    final list = calloc<Pointer<Pointer<Void>>>();
    final n = u.list(c, list);
    var switched = false;
    final hp = calloc<Pointer<Void>>(), b = calloc<Uint8>(256), desc = calloc<Uint8>(18);
    for (var i = 0; i < n; i++) {
      final dev = (list.value + i).value;
      if (u.descriptor(dev, desc) != 0) continue;
      // Hubs, keyboards, storage and the like say so; phones do not.
      if (![0, 0xEF, 0xFF].contains(desc[4])) continue;
      if (u.open(dev, hp) != 0) continue;
      final h = hp.value;
      // 51: which accessory version do you speak? Others reject the request.
      if (u.control(h, 0xC0, 51, 0, 0, b, 2, 500) == 2 && b[0] >= 1) {
        for (final (k, s) in _strings.indexed) {
          final z = s.toNativeUtf8();
          u.control(h, 0x40, 52, 0, k, z.cast(), s.length + 1, 500);
          calloc.free(z);
        }
        if (u.control(h, 0x40, 53, 0, 0, nullptr, 0, 500) >= 0) switched = true;
      }
      u.close(h);
    }
    if (n >= 0) u.freeList(list.value, 1);
    calloc
      ..free(list)
      ..free(hp)
      ..free(b)
      ..free(desc);
    return switched;
  }
}

class _UsbChannel extends ByteChannel {
  _UsbChannel(this._cmd, StreamIterator<Object?> it, this._port) {
    () async {
      while (await it.moveNext()) {
        final m = it.current;
        if (m is Uint8List) _in.add(m);
        if (m is int) _acks.remove(m)?.complete();
        if (m == false) break;
      }
      _end();
    }();
  }
  final SendPort _cmd;
  final ReceivePort _port;
  final StreamController<Uint8List> _in = StreamController();
  final Map<int, Completer<void>> _acks = {};
  int _n = 0;
  bool _closed = false;

  void _end() {
    if (_closed) return;
    _closed = true;
    for (final c in _acks.values) {
      c.completeError(ChannelClosed('The cable was unplugged'));
    }
    _acks.clear();
    _port.close();
    _in.close();
  }

  @override
  String get label => 'USB cable';
  @override
  bool get physical => true;
  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  Future<void> write(Uint8List data) {
    if (_closed) throw ChannelClosed();
    final c = _acks[++_n] = Completer<void>();
    _cmd.send((_n, data));
    return c.future;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _cmd.send(null);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    _end();
  }
}

typedef _H = Pointer<Void>;

class _LibUsb {
  _LibUsb(DynamicLibrary l)
    : init = l.lookupFunction<Int32 Function(Pointer<_H>), int Function(Pointer<_H>)>('libusb_init'),
      exit = l.lookupFunction<Void Function(_H), void Function(_H)>('libusb_exit'),
      openId = l.lookupFunction<_H Function(_H, Uint16, Uint16), _H Function(_H, int, int)>('libusb_open_device_with_vid_pid'),
      close = l.lookupFunction<Void Function(_H), void Function(_H)>('libusb_close'),
      claim = l.lookupFunction<Int32 Function(_H, Int32), int Function(_H, int)>('libusb_claim_interface'),
      release = l.lookupFunction<Int32 Function(_H, Int32), int Function(_H, int)>('libusb_release_interface'),
      list = l.lookupFunction<IntPtr Function(_H, Pointer<Pointer<_H>>), int Function(_H, Pointer<Pointer<_H>>)>('libusb_get_device_list'),
      freeList = l.lookupFunction<Void Function(Pointer<_H>, Int32), void Function(Pointer<_H>, int)>('libusb_free_device_list'),
      descriptor = l.lookupFunction<Int32 Function(_H, Pointer<Uint8>), int Function(_H, Pointer<Uint8>)>('libusb_get_device_descriptor'),
      open = l.lookupFunction<Int32 Function(_H, Pointer<_H>), int Function(_H, Pointer<_H>)>('libusb_open'),
      getDevice = l.lookupFunction<_H Function(_H), _H Function(_H)>('libusb_get_device'),
      maxPacket = l.lookupFunction<Int32 Function(_H, Uint8), int Function(_H, int)>('libusb_get_max_packet_size'),
      control = l.lookupFunction<
        Int32 Function(_H, Uint8, Uint8, Uint16, Uint16, Pointer<Uint8>, Uint16, Uint32),
        int Function(_H, int, int, int, int, Pointer<Uint8>, int, int)>('libusb_control_transfer'),
      bulk = l.lookupFunction<
        Int32 Function(_H, Uint8, Pointer<Uint8>, Int32, Pointer<Int32>, Uint32),
        int Function(_H, int, Pointer<Uint8>, int, Pointer<Int32>, int)>('libusb_bulk_transfer');

  final int Function(Pointer<_H>) init;
  final void Function(_H) exit, close;
  final _H Function(_H, int, int) openId;
  final _H Function(_H) getDevice;
  final int Function(_H, int) claim, release, maxPacket;
  final int Function(_H, Pointer<Pointer<_H>>) list;
  final void Function(Pointer<_H>, int) freeList;
  final int Function(_H, Pointer<Uint8>) descriptor;
  final int Function(_H, Pointer<_H>) open;
  final int Function(_H, int, int, int, int, Pointer<Uint8>, int, int) control;
  final int Function(_H, int, Pointer<Uint8>, int, Pointer<Int32>, int) bulk;

  int outEndpoint(_H h) {
    for (final e in [0x01, 0x02, 0x03]) {
      if (maxPacket(getDevice(h), e) > 0) return e;
    }
    return 0x02;
  }
}
