import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

Future<LocalIdentity> who(String n) async =>
    LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, 'test'));

/// Runs a whole encrypted transfer over [a] and [b] and checks the bytes.
Future<void> roundTrip(ByteChannel a, ByteChannel b, int size) async {
  final r = Random(3), dst = Directory.systemTemp.createTempSync('utl');
  final data = Uint8List.fromList(List.generate(size, (_) => r.nextInt(256)));
  final got = () async {
    final s = await SecureSession.accept(b, await who('B'));
    final x = await receiveItems(s, await readOffer(s), dst);
    return x;
  }();
  final s = await SecureSession.connect(a, await who('A'));
  await sendItems(s, [SendItem.text('hi'), SendItem.bytes(data, kind: ItemKind.file, name: 'f.bin')]);
  expect((await got)[0].text, 'hi');
  expect(File(p.join(dst.path, 'f.bin')).readAsBytesSync(), data);
  await s.close();
  dst.deleteSync(recursive: true);
}

void main() {
  test('Bluetooth-style packets: loss, duplicates and small MTU', () async {
    final r = Random(9);
    final ab = StreamController<Uint8List>(), ba = StreamController<Uint8List>();
    Future<void> Function(Uint8List) via(StreamController<Uint8List> c, int mtu) => (d) async {
      expect(d.length, lessThanOrEqualTo(mtu));
      await Future<void>.delayed(Duration.zero);
      if (c.isClosed || r.nextDouble() < .03) return;
      c.add(d);
      if (r.nextDouble() < .02 && !c.isClosed) c.add(d);
    };
    PacketLink l(String n, StreamController<Uint8List> o, StreamController<Uint8List> i) => PacketLink(
      label: n, sendPacket: via(o, 182), packets: i.stream, maxPacket: () => 182, resendAfter: const Duration(milliseconds: 60));
    await roundTrip(l('a', ab, ba), l('b', ba, ab), 200000);
  });

  for (final (name, size) in [('short', 250), ('extended', 2000)]) {
    test('NFC exchange, $name commands', () async {
      final card = NfcCardChannel();
      var n = 0;
      final reader = NfcReaderChannel((a) async {
        n++;
        await Future<void>.delayed(Duration.zero);
        return NfcCardChannel.isSelect(a) ? NfcCardChannel.selected : card.handle(a);
      }, maxSend: size, maxReceive: size);
      await reader.start();
      await roundTrip(reader, card, 60000);
      print('60 KB took $n taps of $size bytes');
    });
    test('NFC the other way, $name: the card phone sends', () async {
      final card = NfcCardChannel();
      final reader = NfcReaderChannel((a) async =>
          NfcCardChannel.isSelect(a) ? NfcCardChannel.selected : card.handle(a), maxSend: size, maxReceive: size);
      await reader.start();
      await roundTrip(card, reader, 30000);
    });
  }

  test('iPhone cable path through a stand-in USB service', () async {
    final done = Completer<void>();
    final b = await who('phone');
    final dst = Directory.systemTemp.createTempSync('utu');
    final phone = await LanServer.bind(TlsIdentity.create(), (ch) async {
      final s = await SecureSession.accept(ch, b);
      await receiveItems(s, await readOffer(s), dst);
      done.complete();
    }, port: 0);
    final mux = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    mux.listen((s) {
      Socket? out;
      late StreamSubscription<Uint8List> sub;
      sub = s.listen((d) async {
        if (out != null) return out!.add(d);
        final x = utf8.decode(d.sublist(16));
        void reply(String body) {
          final e = utf8.encode('<plist><dict>$body</dict></plist>');
          final h = ByteData(16)..setUint32(0, 16 + e.length, Endian.little);
          s.add([...h.buffer.asUint8List(), ...e]);
        }

        if (x.contains('ListDevices')) {
          reply('<key>DeviceList</key><array><dict><key>DeviceID</key><integer>4</integer><key>Properties</key><dict>'
              '<key>ConnectionType</key><string>USB</string><key>DeviceID</key>\n<integer>4</integer></dict></dict></array>');
          return;
        }
        final port = int.parse(RegExp(r'PortNumber</key><integer>(\d+)').firstMatch(x)![1]!);
        sub.pause();
        out = await Socket.connect('127.0.0.1', (port & 255) << 8 | port >> 8);
        reply('<key>MessageType</key><string>Result</string><key>Number</key><integer>0</integer>');
        await s.flush();
        out!.listen(s.add, onDone: s.destroy);
        sub.resume();
      }, onDone: () => out?.destroy(), onError: (_) {});
    });
    final u = UsbMux(testAddress: InternetAddress.loopbackIPv4, testPort: mux.port);
    expect(await u.devices(), [4]);
    final s = await SecureSession.connect(await u.connect(4, port: phone.port), await who('pc'));
    await sendItems(s, [SendItem.bytes(Uint8List(300000), kind: ItemKind.file, name: 'z')]);
    await done.future;
    await phone.close();
    await mux.close();
    dst.deleteSync(recursive: true);
  });

  test('Android cable: libusb loads, scans, and reports no phone', () async {
    if (!UsbAccessory.available) return markTestSkipped('no libusb here');
    expect(await UsbAccessory.open(), null);
  });
}
