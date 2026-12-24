import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

Future<LocalIdentity> who(String n) async =>
    LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, 'test'));

Uint8List noise(int n, [int seed = 1]) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

void main() {
  late Directory tmp, src, dst;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ut');
    src = Directory(p.join(tmp.path, 'src'))..createSync();
    dst = Directory(p.join(tmp.path, 'dst'))..createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<(SecureSession, SecureSession)> link(LocalIdentity a, LocalIdentity b,
      {Uint8List? token, ByteChannel? ca, ByteChannel? cb}) async {
    if (ca == null) {
      final (x, y) = MemoryChannel.pair();
      ca = x;
      cb = y;
    }
    final r = await Future.wait([
      SecureSession.connect(ca, a, token: token, expectPeer: token == null ? null : b.keys.public),
      SecureSession.accept(cb!, b, findToken: (id) =>
          token != null && bytesEqual(id, SecureSession.tokenId(token)) ? token : null),
    ]);
    return (r[0], r[1]);
  }

  test('codes match, trust and tickets remove the check', () async {
    final a = await who('A'), b = await who('B');
    var (x, y) = await link(a, b);
    expect(x.code, y.code);
    expect(x.verified || y.verified, false);
    expect(x.peer.name, 'B');
    a.trusted.add(b.id);
    (x, y) = await link(a, b);
    expect(x.verified || y.verified, false, reason: 'one-sided trust is not enough');
    b.trusted.add(a.id);
    (x, y) = await link(a, b);
    expect(x.verified && y.verified, true);
    (x, y) = await link(await who('C'), b, token: Ticket.newToken());
    expect(x.verified && y.verified, true);
  });

  test('a wrong or expired ticket is refused', () async {
    final a = await who('A'), b = await who('B');
    final (x, y) = MemoryChannel.pair();
    final r = SecureSession.accept(y, b, findToken: (_) => null);
    unawaited(SecureSession.connect(x, a, token: Ticket.newToken()).then((_) {}, onError: (_) {}));
    await expectLater(r, throwsA(isA<HandshakeFailed>()));
  });

  test('files of the same name that arrive together are all kept', () async {
    final me = await who('B');
    for (var round = 0; round < 5; round++) {
      final to = Directory(p.join(dst.path, '$round'))..createSync();
      await Future.wait([
        for (var i = 0; i < 12; i++)
          () async {
            final (x, y) = await link(await who('A$i'), me);
            final sending = sendItems(x, [SendItem.bytes(noise(20, i), kind: ItemKind.file, name: 'same.bin')]);
            await receiveItems(y, await readOffer(y), to);
            await sending;
          }(),
      ]);
      final kept = {for (final f in to.listSync().whereType<File>()) hex(f.readAsBytesSync())};
      expect(kept, {for (var i = 0; i < 12; i++) hex(noise(20, i))});
    }
  });

  test('mixed payload: text, secret, files, nested and empty folders', () async {
    final d = Directory(p.join(src.path, 'photos'))..createSync();
    Directory(p.join(d.path, 'empty')).createSync();
    Directory(p.join(d.path, 'sub')).createSync();
    final big = noise(3000001);
    File(p.join(d.path, 'sub', 'عکس.jpg')).writeAsBytesSync(big);
    final zero = File(p.join(src.path, 'zero.bin'))..writeAsBytesSync([]);
    File(p.join(dst.path, 'zero.bin')).writeAsStringSync('already here');
    final items = [
      SendItem.text('https://example.com/a?b=c'),
      SendItem.text('hunter2 ✓', kind: ItemKind.secret, title: 'Bank'),
      SendItem.text('سلام دنیا'),
      ...await SendItem.folder(d),
      await SendItem.file(zero),
    ];
    final (x, y) = await link(await who('A'), await who('B'));
    final sending = sendItems(x, items);
    final offer = await readOffer(y);
    expect(offer.hasSecret, true);
    TransferProgress? last;
    final got = await receiveItems(y, offer, dst, onProgress: (q) => last = q);
    await sending;
    expect(got[0].kind, ItemKind.link);
    expect(got[1].text, 'hunter2 ✓');
    expect(got[2].text, 'سلام دنیا');
    expect(File(p.join(dst.path, 'photos', 'sub', 'عکس.jpg')).readAsBytesSync(), big);
    expect(Directory(p.join(dst.path, 'photos', 'empty')).existsSync(), true);
    expect(File(p.join(dst.path, 'zero (1).bin')).existsSync(), true);
    expect(File(p.join(dst.path, 'zero.bin')).readAsStringSync(), 'already here');
    expect(last!.fraction, 1);
  });

  test('continues after the link drops, without resending', () async {
    final data = noise(5000000);
    final f = File(p.join(src.path, 'big.bin'))..writeAsBytesSync(data);
    final a = await who('A'), b = await who('B');
    var tries = 0;
    var resent = 0;
    final done = Completer<List<ReceivedItem>>();
    await sendWithRetry(() async {
      tries++;
      final (ca, cb) = MemoryChannel.pair();
      if (tries < 3) ca.failAfter = 2000000;
      unawaited(() async {
        try {
          final s = await SecureSession.accept(cb, b);
          final got = await receiveItems(s, await readOffer(s), dst);
          resent = ca.written;
          done.complete(got);
        } catch (_) {}
      }());
      return SecureSession.connect(ca, a);
    }, [await SendItem.file(f)], pause: const Duration(milliseconds: 20));
    await done.future;
    expect(tries, 3);
    // Three tries, each of which can lose one piece of 1 MB.
    expect(resent, lessThan(3100000));
    expect(File(p.join(dst.path, 'big.bin')).readAsBytesSync(), data);
  });

  test('a stale partial file is detected and sent again', () async {
    final data = noise(400000);
    final f = File(p.join(src.path, 'x.bin'))..writeAsBytesSync(data);
    final a = await who('A'), b = await who('B');
    final item = await SendItem.file(f);
    final part = File(p.join(dst.path, '.universal-transfer',
        '${a.id.substring(0, 16)}-${transferId([item.info])}', '0.part'));
    part.createSync(recursive: true);
    part.writeAsBytesSync(Uint8List(100000));
    final (x, y) = await link(a, b);
    final sending = sendItems(x, [item]);
    await receiveItems(y, await readOffer(y), dst);
    await sending;
    expect(File(p.join(dst.path, 'x.bin')).readAsBytesSync(), data);
  });

  test('hostile names stay inside the folder', () async {
    for (final n in ['../../evil', '/etc/passwd', r'C:\x\..\y', 'a/../../b', '..', 'CON.txt', 'a\u202egpj.exe']) {
      final s = safeRelativePath(n);
      expect(p.isWithin('/d', p.normalize(p.join('/d', s))), true, reason: '$n -> $s');
      expect(s.contains('\u202e'), false);
    }
    final (x, y) = await link(await who('A'), await who('B'));
    final sending = sendItems(x, [
      SendItem.bytes(noise(10), kind: ItemKind.file, name: '../../../evil.txt'),
    ]);
    final got = await receiveItems(y, await readOffer(y), dst);
    await sending;
    expect(p.isWithin(dst.path, got.single.path!), true);
  });

  test('decline and cancel reach the other side', () async {
    var (x, y) = await link(await who('A'), await who('B'));
    final s1 = sendItems(x, [SendItem.text('hi')]);
    final e1 = expectLater(s1, throwsA(isA<TransferStopped>()));
    await readOffer(y);
    await rejectOffer(y);
    await e1;
    (x, y) = await link(await who('A'), await who('B'));
    final c = CancelToken();
    final s2 = sendItems(x, [SendItem.bytes(noise(9000000), kind: ItemKind.file, name: 'n')]);
    final e2 = expectLater(s2, throwsA(isA<TransferStopped>()));
    await expectLater(
      receiveItems(y, await readOffer(y), dst, cancel: c, onProgress: (q) {
        if (q.done > 1000000) c.cancel();
      }),
      throwsA(isA<TransferStopped>()),
    );
    await e2;
    expect(Directory(p.join(dst.path, '.universal-transfer')).existsSync(), isFalse);
  });

  /// A receiving device on a real socket.
  Future<(LanServer, Future<List<ReceivedItem>>)> device(LocalIdentity b,
      {bool sends = false, List<SendItem> items = const []}) async {
    final got = Completer<List<ReceivedItem>>();
    final srv = await LanServer.bind((ch) async {
      try {
        final s = await SecureSession.accept(ch, b);
        if (sends) {
          await sendItems(s, items);
          return got.complete(const []);
        }
        final r = await receiveItems(s, await readOffer(s), dst);
        if (!got.isCompleted) got.complete(r);
      } catch (_) {}
    }, port: 0);
    return (srv, got.future);
  }

  File bigFile(int mb) {
    final f = File(p.join(src.path, 'big.bin'));
    final out = f.openSync(mode: FileMode.write);
    for (var i = 0; i < mb; i++) {
      out.writeFromSync(noise(1 << 20, i));
    }
    out.closeSync();
    return f;
  }

  test('a large file, many small ones and a text over several connections', () async {
    final f = bigFile(100);
    final d = Directory(p.join(src.path, 'many'))..createSync();
    for (var i = 0; i < 300; i++) {
      File(p.join(d.path, '$i.txt')).writeAsBytesSync(noise(i * 7, i));
    }
    final items = [
      SendItem.text('hello'),
      await SendItem.file(f),
      ...await SendItem.folder(d),
      SendItem.bytes(noise(700000), kind: ItemKind.file, name: 'memory.bin'),
    ];
    final (srv, got) = await device(await who('B'));
    final s = await SecureSession.connect(await connectLan('127.0.0.1', srv.port), await who('A'));
    final w = Stopwatch()..start();
    TransferProgress? last;
    await sendItems(s, items, onProgress: (x) => last = x);
    final r = await got;
    print('Several connections, both ends in one process: ${((100 << 20) / w.elapsedMicroseconds).toStringAsFixed(0)} MB/s');
    expect(last!.fraction, 1);
    expect(r.first.text, 'hello');
    String sum(File f) => XxHash64.of(f.readAsBytesSync());
    expect(sum(File(p.join(dst.path, 'big.bin'))), sum(f));
    for (var i = 0; i < 300; i++) {
      expect(File(p.join(dst.path, 'many', '$i.txt')).readAsBytesSync(), noise(i * 7, i));
    }
    expect(File(p.join(dst.path, 'memory.bin')).readAsBytesSync(), noise(700000));
    expect(Directory(p.join(dst.path, '.universal-transfer')).existsSync(), isFalse);
    await srv.close();
  });

  test('files known only by an open number, or only readable in order, arrive too', () async {
    final data = noise(9 << 20), f = File(p.join(src.path, 'x'))..writeAsBytesSync(data);
    final libc = DynamicLibrary.process();
    final open = libc.lookupFunction<Int32 Function(Pointer<Utf8>, Int32), int Function(Pointer<Utf8>, int)>('open');
    final close = libc.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
    final closed = <int>[];
    SendItem item(String name, bool number) => SendItem(
          kind: ItemKind.file,
          name: name,
          size: data.length,
          open: (start) => f.openRead(start),
          lane: LaneSource(() async {
            if (!number) return (path: null, fd: null);
            final z = f.path.toNativeUtf8();
            final fd = open(z, 0);
            malloc.free(z);
            return (path: null, fd: fd);
          }, (fd) => closed.add(close(fd))),
        );
    final a = await who('A'), b = await who('B');
    final got = Completer<List<ReceivedItem>>();
    final srv = await LanServer.bind((ch) async {
      final s = await SecureSession.accept(ch, b);
      got.complete(await receiveItems(s, await readOffer(s), dst));
    }, port: 0);
    final s = await SecureSession.connect(await connectLan('127.0.0.1', srv.port), a);
    await sendItems(s, [item('number.bin', true), item('order.bin', false)]);
    await got.future;
    expect(File(p.join(dst.path, 'number.bin')).readAsBytesSync(), data);
    expect(File(p.join(dst.path, 'order.bin')).readAsBytesSync(), data);
    expect(closed, [0]);
    await srv.close();
  }, testOn: 'linux || mac-os');

  test('the device that was connected to can send over several connections too', () async {
    final f = bigFile(30);
    final (srv, sent) = await device(await who('B'), sends: true, items: [await SendItem.file(f)]);
    final s = await SecureSession.connect(await connectLan('127.0.0.1', srv.port), await who('A'));
    await receiveItems(s, await readOffer(s), dst);
    await sent;
    expect(XxHash64.of(File(p.join(dst.path, 'big.bin')).readAsBytesSync()), XxHash64.of(f.readAsBytesSync()));
    await srv.close();
  });

  test('a large file continues after a break, keeping the pieces that arrived', () async {
    final f = bigFile(120);
    final a = await who('A');
    final (srv, got) = await device(await who('B'));
    var tries = 0, atBreak = 0, resumed = -1;
    SecureSession? s;
    await sendWithRetry(() async {
      tries++;
      return s = await SecureSession.connect(await connectLan('127.0.0.1', srv.port), a);
    }, [await SendItem.file(f)], pause: const Duration(milliseconds: 300), onProgress: (x) {
      if (tries == 1 && x.done > 60 << 20 && atBreak == 0) {
        atBreak = x.done;
        (s!.channel as SocketChannel).socket.destroy();
      }
      if (tries == 2 && resumed < 0) resumed = x.done;
    });
    await got;
    expect(tries, 2);
    expect(resumed, greaterThan(20 << 20));
    expect(XxHash64.of(File(p.join(dst.path, 'big.bin')).readAsBytesSync()), XxHash64.of(f.readAsBytesSync()));
    await srv.close();
  });

  test('someone in between cannot stay unnoticed', () async {
    final a = await who('A'), b = await who('B'), evil = await who('B');
    final (srv, _) = await device(b);
    // It poses as B towards A. Without a ticket the codes differ...
    final codes = <String>[];
    final mitm = await LanServer.bind((ch) async {
      try {
        codes.add((await SecureSession.accept(ch, evil)).code);
        codes.add((await SecureSession.connect(await connectLan('127.0.0.1', srv.port), evil)).code);
      } catch (_) {}
    }, port: 0);
    // (three goes, as two random codes are equal once in 10,000)
    var differ = false;
    for (var i = 0; i < 3 && !differ; i++) {
      codes.clear();
      final s = await SecureSession.connect(await connectLan('127.0.0.1', mitm.port), a);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      differ = codes.length == 2 && codes[1] != s.code;
    }
    expect(differ, true);
    // ...and with a scanned ticket the connection is refused outright.
    await expectLater(
      () async => SecureSession.connect(await connectLan('127.0.0.1', mitm.port), a,
          token: Ticket.newToken(), expectPeer: b.keys.public),
      throwsA(anything),
    );
    // Changing one byte on the way ends the conversation.
    final (x, y) = MemoryChannel.pair();
    final (sx, sy) = await link(a, b, ca: x, cb: y);
    final bad = sx.send(FrameType.data, [Uint8List(100)]);
    await bad;
    expect((await sy.read()).$2.length, 100);
    x.write(Uint8List.fromList([0, 0, 0, 40, ...noise(40)])).ignore();
    await expectLater(sy.read(), throwsA(isA<HandshakeFailed>()));
    await mitm.close();
    await srv.close();
  });

  test('two devices discover each other and say goodbye', () async {
    Discovery d(String id) => Discovery(id: id, name: 'dev $id', os: 't', port: 1234,
        discoveryPort: 47991, every: const Duration(milliseconds: 200));
    final a = d('aaaa'), b = d('bbbb');
    await a.start();
    final seen = a.peers.firstWhere((l) => l.any((q) => q.id == 'bbbb'));
    await b.start();
    final l = await seen.timeout(const Duration(seconds: 5));
    expect(l.single.name, 'dev bbbb');
    final gone = a.peers.firstWhere((l) => l.isEmpty);
    await b.stop();
    await gone.timeout(const Duration(seconds: 5));
    await a.stop();
  });

  test('devices also find each other over Bonjour', () async {
    final found = Completer<(Map<String, String>, int, List<String>)>();
    Mdns m(String id, bool show, void Function(Map<String, String>, int, List<String>) f) => Mdns(
        type: '_utransfer._tcp', name: 'Dev. $id', host: 'ut-$id', port: 4321, mdnsPort: 47990,
        txt: {'id': id, 'n': 'سلام'}, advertise: show, onFound: f);
    final a = m('aa', true, (_, _, _) {});
    final b = m('bb', false, (t, p, ips) {
      if (!found.isCompleted) found.complete((t, p, ips));
    });
    await a.start();
    await b.start();
    final (t, p, ips) = await found.future.timeout(const Duration(seconds: 5));
    expect((t['id'], t['n'], p), ('aa', 'سلام', 4321));
    expect(ips, isNotEmpty);
    await a.stop();
    await b.stop();
  });

  test('tickets survive the round trip, and Wi-Fi codes are standard', () {
    final t = Ticket(name: "Jimmy's phone", addresses: ['192.168.43.1', '10.0.0.7', 'fe80::1c2:33ff:fe44:5566'], port: 47800,
        publicKey: noise(32), token: noise(16), ssid: 'a;b', passphrase: r'p\"q');
    for (final u in [t.toUri(), t.toUri(webBase: 'http://192.168.43.1:47880/abc/', webKey: 'zz')]) {
      final r = Ticket.tryParse(u)!;
      expect([r.name, r.addresses, r.port, r.ssid, r.passphrase, r.token, r.publicKey],
          [t.name, t.addresses, t.port, t.ssid, t.passphrase, t.token, t.publicKey]);
    }
    expect(Ticket.tryParse('https://example.com/#t=xx'), null);
    expect(parseWifiQr(wifiQr('a;b', r'p\"q')), ('a;b', r'p\"q'));
  });

  test('ticket by sound: short, without the secret, and not taken for anything else', () async {
    final key = noise(32);
    final t = Ticket(name: 'Xiaomi Redmi Note 13 Pro', addresses: ['192.168.43.1', '10.0.0.7', '10.0.0.8', 'fe80::1c2:33ff:fe44:5566'], port: 47800,
        publicKey: key, token: Ticket.newToken(), ssid: 'AndroidShare_1234', passphrase: 'abcdefghijk2345', senderShows: false);
    final d = t.toSound(), r = Ticket.fromSound(d)!;
    expect(SoundSender(d, SoundProfile.standard).duration, lessThan(const Duration(seconds: 5)));
    expect((r.name, r.port, r.ssid, r.passphrase, r.senderShows), (t.name, 47800, 'AndroidShare_1234', 'abcdefghijk2345', false));
    expect(r.addresses, ['192.168.43.1', '10.0.0.7']);
    expect(r.publicKey, key);
    expect(r.token, isEmpty);
    expect(Ticket.fromSound(await Bundle.pack([SendItem.text('hello')])), null);
    expect(Ticket.fromSound(await Bundle.pack([SendItem.text('hello')], passphrase: 'moon')), null);
    expect(Ticket.fromSound(Uint8List.sublistView(d, 0, 30)), null);
  });
}
