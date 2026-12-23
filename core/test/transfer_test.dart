import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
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
    expect(resent, lessThan(1500000));
    expect(File(p.join(dst.path, 'big.bin')).readAsBytesSync(), data);
  });

  test('a stale partial file is detected and sent again', () async {
    final data = noise(400000);
    final f = File(p.join(src.path, 'x.bin'))..writeAsBytesSync(data);
    final a = await who('A'), b = await who('B');
    final item = await SendItem.file(f);
    final part = File(p.join(dst.path, '.universal-transfer',
        '${a.id.substring(0, 16)}-${transferId([item.info], 'i')}', '0.part'));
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
    expect(Directory(p.join(dst.path, '.universal-transfer')).listSync(), isEmpty);
  });

  test('real sockets with TLS: works, fast, and a relay in the middle fails', () async {
    final a = await who('A'), b = await who('B');
    final f = File(p.join(src.path, 'big.bin'));
    final block = noise(1 << 20);
    final sink = f.openWrite();
    for (var i = 0; i < 200; i++) {
      sink.add(block);
    }
    await sink.close();
    final got = Completer<List<ReceivedItem>>();
    final srv = await LanServer.bind(TlsIdentity.create(), (ch) async {
      try {
        final s = await SecureSession.accept(ch, b);
        final r = await receiveItems(s, await readOffer(s), dst);
        got.complete(r);
      } catch (_) {}
    }, port: 0);
    final s = await SecureSession.connect(await connectLan('127.0.0.1', srv.port), a);
    final w = Stopwatch()..start();
    await sendItems(s, [await SendItem.file(f)]);
    await got.future;
    final mbs = (200 << 20) / w.elapsedMicroseconds;
    print('TLS loopback, both ends in one process: ${mbs.toStringAsFixed(0)} MB/s');
    expect(File(p.join(dst.path, 'big.bin')).lengthSync(), 200 << 20);

    // A relay that terminates TLS on both sides with its own certificate.
    final mitm = await LanServer.bind(TlsIdentity.create(), (ch) async {
      final out = await connectLan('127.0.0.1', srv.port);
      ch.input.listen(out.write, onError: (_) {}, onDone: out.close);
      out.input.listen(ch.write, onError: (_) {}, onDone: ch.close);
    }, port: 0);
    await expectLater(
      () async => SecureSession.connect(await connectLan('127.0.0.1', mitm.port), a),
      throwsA(anything),
    );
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

  test('tickets survive the round trip, and Wi-Fi codes are standard', () {
    final t = Ticket(name: "Jimmy's phone", addresses: ['192.168.43.1', '10.0.0.7'], port: 47800,
        publicKey: noise(32), token: noise(16), ssid: 'a;b', passphrase: r'p\"q');
    for (final u in [t.toUri(), t.toUri(webBase: 'http://192.168.43.1:47880/abc/', webKey: 'zz')]) {
      final r = Ticket.tryParse(u)!;
      expect([r.name, r.addresses, r.port, r.ssid, r.passphrase, r.token, r.publicKey],
          [t.name, t.addresses, t.port, t.ssid, t.passphrase, t.token, t.publicKey]);
    }
    expect(Ticket.tryParse('https://example.com/#t=xx'), null);
    expect(parseWifiQr(wifiQr('a;b', r'p\"q')), ('a;b', r'p\"q'));
  });
}
