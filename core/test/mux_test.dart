import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

/// The iPhone's end of the cable, written from the packet layout that Apple's
/// USB service uses. It checks everything the host sends.
class FakeIPhone {
  FakeIPhone(this.usb, this.app) {
    () async {
      final r = ChannelReader(usb);
      try {
        while (true) {
          final h = await r.read(8);
          final kind = u32(h, 0), n = u32(h, 4);
          expect(n, lessThanOrEqualTo(16384));
          expect(n % 512, isNot(0), reason: 'would need an empty packet');
          if (kind == 0) {
            expect(u32(await r.read(n - 8), 0), 2);
            await usb.write(Uint8List.fromList([0, 0, 0, 0, 0, 0, 0, 20, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0]));
            continue;
          }
          final x = await r.read(8);
          expect(u32(x, 0), 0xFEEDFACE);
          final body = await r.read(n - 16);
          if (kind == 2) {
            expect(body, [7]);
            expect(x.sublist(4), [0, 0, 255, 255]);
            nextSeq = 1;
            continue;
          }
          expect(kind, 6);
          expect(x[4] << 8 | x[5], nextSeq++ & 0xFFFF, reason: 'packets are numbered');
          await tcp(body);
        }
      } on ChannelClosed catch (_) {}
    }();
  }

  final ByteChannel usb;
  final int app;
  int nextSeq = -1, sentPackets = 0, broken = 0;
  Socket? out;
  int port = 0, seq = 0, got = 0, acked = 0, win = 0;
  Completer<void>? room;
  static int u32(Uint8List b, int o) => ByteData.sublistView(b).getUint32(o);

  Future<void> send(int flags, [Uint8List? d]) async {
    final n = 36 + (d?.length ?? 0), b = Uint8List(n);
    ByteData.sublistView(b)
      ..setUint32(0, 6)
      ..setUint32(4, n)
      ..setUint32(8, 0xFEEDFACE)
      ..setUint16(12, sentPackets++)
      ..setUint16(14, nextSeq)
      ..setUint16(16, app)
      ..setUint16(18, port)
      ..setUint32(20, seq)
      ..setUint32(24, got)
      ..setUint8(28, 0x50)
      ..setUint8(29, flags)
      ..setUint16(30, 65536 >> 8);
    if (d != null) b.setAll(36, d);
    // The host reads at most 16 KB at a time.
    for (var o = 0; o < n; o += 16384) {
      await usb.write(Uint8List.sublistView(b, o, min(n, o + 16384)));
    }
  }

  Future<void> tcp(Uint8List b) async {
    final flags = b[13];
    port = b[0] << 8 | b[1];
    if (flags == 2) {
      try {
        out = await Socket.connect('127.0.0.1', b[2] << 8 | b[3]);
      } catch (_) {
        return send(4);
      }
      got = 1;
      await send(18);
      seq = 1;
      unawaited(() async {
        try {
          await for (final d in out!) {
            for (var o = 0; o < d.length;) {
              while (win - (seq - acked) <= 0) {
                await (room ??= Completer()).future;
              }
              final n = min(min(40000, d.length - o), win - (seq - acked));
              final part = d.sublist(o, o + n);
              final f = send(16, part);
              seq += n;
              o += n;
              await f;
            }
          }
          await send(4);
        } catch (_) {}
      }());
      return;
    }
    if (flags & 4 != 0) return out?.destroy();
    acked = u32(b, 8);
    win = (b[14] << 8 | b[15]) << 8;
    room?.complete();
    room = null;
    if (b.length > 20) {
      expect(u32(b, 4), got, reason: 'nothing lost or doubled');
      got += b.length - 20;
      out!.add(b.sublist(20));
      await send(16);
    }
  }
}

Future<LocalIdentity> who(String n) async =>
    LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, 'test'));

void main() {
  test('Android talks to an iPhone through the cable, both ways', () async {
    final rng = Random(5);
    final data = Uint8List.fromList(List.generate(3000000, (_) => rng.nextInt(256)));
    final dir = Directory.systemTemp.createTempSync('utm');
    final phone = await who('iPhone');
    final srv = await LanServer.bind((ch) async {
      final s = await SecureSession.accept(ch, phone);
      await receiveItems(s, await readOffer(s), dir);
      await sendItems(s, [SendItem.bytes(data, kind: ItemKind.file, name: 'back.bin')]);
      await s.close();
    }, port: 0);
    final (host, device) = MemoryChannel.pair();
    FakeIPhone(device, srv.port);
    final mux = await MuxHost.start(host);
    final s = await SecureSession.connect(await mux.connect(srv.port), await who('Android'));
    await sendItems(s, [SendItem.bytes(data, kind: ItemKind.file, name: 'there.bin')]);
    await receiveItems(s, await readOffer(s), dir);
    expect(File('${dir.path}/there.bin').readAsBytesSync(), data);
    expect(File('${dir.path}/back.bin').readAsBytesSync(), data);
    await s.close();
    await srv.close();
    dir.deleteSync(recursive: true);
  });

  test('says so when the app is not open on the iPhone', () async {
    final (host, device) = MemoryChannel.pair();
    FakeIPhone(device, 1);
    final mux = await MuxHost.start(host);
    await expectLater(mux.connect(1), throwsA(isA<ChannelClosed>()));
  });
}
