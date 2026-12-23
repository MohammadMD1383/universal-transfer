import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'channel.dart';
import 'lan.dart';

/// Reaches the iPhone app through the USB cable, using the same service that
/// Finder and iTunes use. It is built into macOS, comes with Apple Devices or
/// iTunes on Windows, and is the usbmuxd package on Linux.
class UsbMux {
  UsbMux({this.testAddress, this.testPort});
  final InternetAddress? testAddress;
  final int? testPort;

  Future<Socket> _open() {
    if (testAddress != null) return Socket.connect(testAddress, testPort ?? 0);
    if (Platform.isWindows) return Socket.connect('127.0.0.1', 27015, timeout: const Duration(seconds: 2));
    return Socket.connect(
      InternetAddress('/var/run/usbmuxd', type: InternetAddressType.unix),
      0,
      timeout: const Duration(seconds: 2),
    );
  }

  static Uint8List _message(Map<String, Object> m) {
    final b = StringBuffer('<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>');
    final all = {'ClientVersionString': 'universal-transfer', 'ProgName': 'universal-transfer', ...m};
    all.forEach((k, v) => b.write('<key>$k</key>${v is int ? '<integer>$v</integer>' : '<string>$v</string>'}'));
    b.write('</dict></plist>');
    final x = utf8.encode('$b');
    final d = Uint8List(16 + x.length)..setAll(16, x);
    ByteData.sublistView(d)
      ..setUint32(0, d.length, Endian.little)
      ..setUint32(4, 1, Endian.little)
      ..setUint32(8, 8, Endian.little)
      ..setUint32(12, 1, Endian.little);
    return d;
  }

  static Future<String> _reply(ChannelReader r) async {
    final n = ByteData.sublistView(await r.read(16)).getUint32(0, Endian.little);
    if (n < 16 || n > 1 << 20) throw ChannelClosed('Unexpected answer from the USB service');
    return utf8.decode(await r.read(n - 16));
  }

  /// Device numbers of iPhones and iPads on a cable.
  Future<List<int>> devices() async {
    final Socket s;
    try {
      s = await _open();
    } catch (_) {
      return const []; // service not installed
    }
    try {
      final r = ChannelReader(SocketChannel(s, 'usb'));
      s.add(_message({'MessageType': 'ListDevices'}));
      final x = await _reply(r).timeout(const Duration(seconds: 3));
      // Each device lists its number; Wi-Fi synced ones are skipped.
      return [
        for (final part in x.split('<key>Properties</key>').skip(1))
          if (!part.contains('<string>Network</string>'))
            int.parse(RegExp(r'<key>DeviceID</key>\s*<integer>(\d+)').firstMatch(part)![1]!),
      ];
    } catch (_) {
      return const [];
    } finally {
      s.destroy();
    }
  }

  /// Opens the app's normal port on the phone, then secures it as on Wi-Fi.
  Future<ByteChannel> connect(int device, {int port = kTransferPort}) async {
    final s = await _open();
    late final StreamSubscription<Uint8List> sub;
    final got = BytesBuilder();
    final ready = Completer<void>();
    sub = s.listen((d) {
      if (ready.isCompleted) return;
      got.add(d);
      final b = got.toBytes();
      if (b.length < 16) return;
      final n = ByteData.sublistView(b).getUint32(0, Endian.little);
      if (b.length < n) return;
      sub.pause(); // TLS takes the socket over from here
      final num = RegExp(r'<key>Number</key>\s*<integer>(\d+)').firstMatch(utf8.decode(b.sublist(16, n)))?[1];
      num == '0'
          ? ready.complete()
          : ready.completeError(ChannelClosed(
              num == '3' ? 'Open Universal Transfer on the iPhone' : 'The iPhone did not accept the cable connection'));
    }, onError: ready.completeError, onDone: () {
      if (!ready.isCompleted) ready.completeError(ChannelClosed());
    });
    s.add(_message({
      'MessageType': 'Connect',
      'DeviceID': device,
      'PortNumber': (port & 255) << 8 | port >> 8,
    }));
    try {
      await ready.future.timeout(const Duration(seconds: 5));
    } catch (_) {
      s.destroy();
      rethrow;
    }
    return bridgeTls(s, sub, 'USB cable');
  }
}

/// A socket that already carried another protocol cannot be upgraded to TLS
/// in place, so it is relayed through a loopback connection that can.
Future<ByteChannel> bridgeTls(Socket s, StreamSubscription<Uint8List> sub, String label) async {
  final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final client = Socket.connect(InternetAddress.loopbackIPv4, srv.port);
  final inner = await srv.first;
  final outer = await client;
  if (inner.remotePort != outer.port) {
    inner.destroy();
    outer.destroy();
    s.destroy();
    throw ChannelClosed();
  }
  sub
    ..onData(inner.add)
    ..onDone(inner.destroy)
    ..onError((_) => inner.destroy())
    ..resume();
  inner.done.catchError((_) {});
  unawaited(s.addStream(inner).then((_) => s.close()).catchError((_) => s.destroy()));
  return secureClient(outer, label);
}
