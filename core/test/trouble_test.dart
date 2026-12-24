/// What goes wrong in real life: clashing names, stalled devices, full disks,
/// files that change, the same thing sent twice, and strangers on the network.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

Future<LocalIdentity> who(String n) async =>
    LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, 'test'));

/// Sits between two devices and can go silent, as Wi-Fi does out of range:
/// nothing arrives any more and nobody is told.
class Silence {
  Silence._(this._srv, this.toPort);
  final ServerSocket _srv;
  final int toPort;
  final List<Socket> _open = [];
  final List<StreamSubscription<Uint8List>> _subs = [];
  int get port => _srv.port;
  int passed = 0;
  int? silentAfter;

  static Future<Silence> before(int port) async {
    final s = Silence._(await ServerSocket.bind('127.0.0.1', 0), port);
    s._srv.listen((a) async {
      final b = await Socket.connect('127.0.0.1', port);
      s._join(a, b);
      s._join(b, a);
    });
    return s;
  }

  void _join(Socket from, Socket to) {
    _open.add(from);
    from.done.catchError((_) {});
    late StreamSubscription<Uint8List> sub;
    sub = from.listen((d) {
      passed += d.length;
      if (silentAfter != null && passed > silentAfter!) return _hush();
      to.add(d);
    }, onError: (_) {}, onDone: to.destroy);
    _subs.add(sub);
  }

  void _hush() {
    for (final s in _subs) {
      if (!s.isPaused) s.pause();
    }
  }

  Future<void> close() async {
    for (final s in _open) {
      s.destroy();
    }
    await _srv.close();
  }
}

void main() {
  late Directory tmp, src, dst;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('uttrouble');
    src = Directory(p.join(tmp.path, 'src'))..createSync();
    dst = Directory(p.join(tmp.path, 'dst'))..createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<(SecureSession, SecureSession)> link([LocalIdentity? a, LocalIdentity? b]) async {
    final (x, y) = MemoryChannel.pair();
    final r = await Future.wait([SecureSession.connect(x, a ?? await who('A')), SecureSession.accept(y, b ?? await who('B'))]);
    return (r[0], r[1]);
  }

  Future<List<ReceivedItem>> move(List<SendItem> items) async {
    final (x, y) = await link();
    final sending = sendItems(x, items);
    final got = await receiveItems(y, await readOffer(y), dst);
    await sending;
    return got;
  }

  SendItem small(String name, String text) => SendItem.bytes(utf8.encode(text), kind: ItemKind.file, name: name);
  SendItem folder(String name) => SendItem(kind: ItemKind.folder, name: name, size: 0, open: (_) => const Stream.empty());
  Set<String> texts() => {
    for (final f in dst.listSync(recursive: true).whereType<File>()) f.readAsStringSync(),
  };

  group('nothing is lost when names clash', () {
    test('two folders with the same name, from different places', () async {
      final a = Directory(p.join(src.path, 'a', 'photos'))..createSync(recursive: true);
      final b = Directory(p.join(src.path, 'b', 'photos'))..createSync(recursive: true);
      File(p.join(a.path, '1.txt')).writeAsStringSync('from a');
      File(p.join(b.path, '1.txt')).writeAsStringSync('from b');
      final got = await move([...await SendItem.folder(a), ...await SendItem.folder(b)]);
      expect(texts(), {'from a', 'from b'});
      for (final r in got.where((r) => r.kind == ItemKind.file)) {
        expect(File(r.path!).existsSync(), true, reason: r.path);
      }
    });

    test('names that become equal once they are made safe', () async {
      await move([folder('d'), small('d/a:b.txt', 'one'), small('d/a?b.txt', 'two'), small('x:y', 'three'), small('x?y', 'four')]);
      expect(texts(), {'one', 'two', 'three', 'four'});
    });

    test('a file where a folder of that name should go', () async {
      await move([small('d/x', 'file'), small('d/x/y', 'inside')]);
      expect(texts(), {'file', 'inside'});
    });
  });

  group('long names', () {
    for (final (what, name) in [
      ('Persian', '${'عکس‌های سفر ' * 14}.jpg'),
      ('Chinese', '${'照片' * 85}.jpg'),
      ('emoji', '${'👨‍👩‍👧' * 30}.jpg'),
      ('Latin', '${'a' * 250}.jpg'),
    ]) {
      test(what, () async {
        // Twice, so that the second needs a number behind it.
        for (final t in ['one', 'two']) {
          await move([small(name, t)]);
        }
        expect(texts(), {'one', 'two'});
        expect(dst.listSync().whereType<File>().every((f) => f.path.endsWith('.jpg')), true);
        expect(dst.listSync().every((f) => !p.basename(f.path).contains('\ufffd')), true, reason: 'cut inside a letter');
      });
    }
  });

  test('a file that is gone is an error at once, not an item of size -1', () async {
    await expectLater(SendItem.path(p.join(src.path, 'nothing here')), throwsA(isA<FileSystemException>()));
  });

  test('random names never leave the folder and always fit', () {
    final odd = ['..', '/', r'\', '.', ' ', ':', '\u0000', 'é', '👩', 'ن', 'CON', 'a', '~', '%2e', '\u202e', '\n'];
    var x = 7;
    int next(int n) => (x = x * 1103515245 + 12345 & 0x7fffffff) >> 8 & 0xffff % n == 0 ? 0 : (x >> 8) % n;
    for (var i = 0; i < 20000; i++) {
      final raw = [for (var k = next(40); k >= 0; k--) odd[next(odd.length)]].join();
      final s = safeRelativePath(raw);
      expect(p.isWithin('/d', p.normalize(p.join('/d', s))), true, reason: '${jsonEncode(raw)} became $s');
      for (final part in s.split('/')) {
        expect(utf8.encode(part).length, lessThan(250));
        expect(part, isNot(anyOf('', '.', '..')));
      }
      expect(safeRelativePath(s), s, reason: 'already safe');
    }
  });

  group('silence', () {
    test('a connection that goes quiet is given up and the rest follows on a new one', () async {
      final data = randomBytes(6 << 20);
      final f = File(p.join(src.path, 'x.bin'))..writeAsBytesSync(data);
      final a = await who('A'), b = await who('B');
      final done = Completer<List<ReceivedItem>>();
      final srv = await LanServer.bind((ch) async {
        try {
          final s = await SecureSession.accept(ch, b);
          done.complete(await receiveItems(s, await readOffer(s), dst));
        } catch (_) {}
      }, port: 0);
      final bad = await Silence.before(srv.port)
        ..silentAfter = 3 << 20;
      var tries = 0;
      final w = Stopwatch()..start();
      await sendWithRetry(() async {
        final c = await connectLan('127.0.0.1', tries++ == 0 ? bad.port : srv.port);
        // Without a network address there are no lanes, which would go around the silence.
        return SecureSession.connect(_NoHost(c), a);
      }, [await SendItem.file(f)], pause: const Duration(milliseconds: 100)).timeout(const Duration(seconds: 50));
      await done.future.timeout(const Duration(seconds: 5));
      expect(tries, 2);
      expect(File(p.join(dst.path, 'x.bin')).readAsBytesSync(), data);
      // ignore: avoid_print
      print('Noticed and finished after ${w.elapsed.inSeconds} s');
      await bad.close();
      await srv.close();
    }, timeout: const Timeout(Duration(seconds: 70)));

    test('cancelling works while the other device is silent', () async {
      final b = await who('B');
      final srv = await LanServer.bind((ch) async {
        try {
          final s = await SecureSession.accept(ch, b);
          await receiveItems(s, await readOffer(s), dst);
        } catch (_) {}
      }, port: 0);
      final bad = await Silence.before(srv.port)
        ..silentAfter = 1 << 20;
      // Before connecting: this blocks for many seconds, which would count as silence.
      final data = randomBytes(30 << 20);
      final s = await SecureSession.connect(_NoHost(await connectLan('127.0.0.1', bad.port)), await who('A'));
      final c = CancelToken();
      final sending = sendItems(s, [SendItem.bytes(data, kind: ItemKind.file, name: 'x')], cancel: c);
      final stopped = expectLater(sending.timeout(const Duration(seconds: 12)), throwsA(isA<TransferStopped>()));
      await Future<void>.delayed(const Duration(seconds: 1));
      c.cancel();
      await stopped;
      await s.close().timeout(const Duration(seconds: 8));
      await bad.close();
      await srv.close();
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('waiting for a person to answer is not silence', () async {
      final (x, y) = await link();
      final sending = sendItems(x, [SendItem.text('hi')]);
      final o = await readOffer(y);
      await Future<void>.delayed(const Duration(seconds: 25));
      final got = await receiveItems(y, o, dst);
      await sending;
      expect(got.single.text, 'hi');
    }, timeout: const Timeout(Duration(seconds: 40)));
  });

  test('the sender hears why the other device could not save it', () async {
    final (x, y) = await link();
    // A file in place of the folder that has to be created.
    File(p.join(dst.path, '.universal-transfer')).writeAsStringSync('in the way');
    final sending = expectLater(
        sendItems(x, [small('a', 'b')]), throwsA(isA<TransferStopped>().having((e) => e.message, 'message', contains('save'))));
    await expectLater(receiveItems(y, await readOffer(y), dst), throwsA(isA<FileSystemException>()));
    await y.close();
    await sending;
  });

  test('the same transfer twice at once does not mix up its pieces', () async {
    final data = randomBytes(8 << 20);
    final f = File(p.join(src.path, 'x.bin'))..writeAsBytesSync(data);
    final a = await who('A'), b = await who('B');
    final item = await SendItem.file(f);
    Future<Object> one() async {
      final (x, y) = await link(a, b);
      final tx = sendItems(x, [item]).then<Object>((_) => 'sent', onError: (Object e) => e);
      try {
        await receiveItems(y, await readOffer(y), dst);
      } catch (_) {
        await y.close();
      }
      return tx;
    }

    final r = await Future.wait([one(), one()]);
    expect(r, contains('sent'), reason: '$r');
    for (final f in dst.listSync().whereType<File>()) {
      expect(XxHash64.of(f.readAsBytesSync()), XxHash64.of(data), reason: f.path);
    }
    expect(r.where((x) => x is! String && x is! TransferStopped && x is! ChannelClosed), isEmpty);
  });

  test('garbage from the network neither crashes nor blocks the receiver', () async {
    final b = await who('B');
    var refused = 0;
    final ok = Completer<void>();
    final srv = await LanServer.bind((ch) async {
      try {
        final s = await SecureSession.accept(ch, b);
        await receiveItems(s, await readOffer(s), dst);
        ok.complete();
      } catch (_) {
        refused++;
      }
    }, port: 0);
    for (final junk in <List<int>>[
      utf8.encode('GET / HTTP/1.1\r\nHost: x\r\n\r\n'),
      [0, 0],
      [0, 1, 5],
      [255, 255, ...randomBytes(65535)],
      [0, 33, 0, ...Uint8List(32)],
      for (var i = 0; i < 20; i++) randomBytes(200 + i * 50),
    ]) {
      final s = await Socket.connect('127.0.0.1', srv.port);
      s.done.catchError((_) {});
      s.add(junk);
      await s.flush().catchError((_) {});
      await s.close().catchError((_) {});
    }
    final s = await SecureSession.connect(await connectLan('127.0.0.1', srv.port), await who('A'));
    await sendItems(s, [small('fine', 'yes')]);
    await ok.future.timeout(const Duration(seconds: 5));
    expect(texts(), {'yes'});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(refused, 25);
    await srv.close();
  });

  test('a hostile sender cannot write outside, too much, or crash the receiver', () async {
    Future<Object?> offer(Map<String, Object?> m, [List<Uint8List>? data]) async {
      final (x, y) = await link();
      unawaited(() async {
        try {
          await x.sendJson(m);
          await x.readJson();
          if (data != null) await x.send(FrameType.data, data);
          await x.sendJson({'t': 'all'});
        } catch (_) {}
      }());
      try {
        await receiveItems(y, await readOffer(y), dst).timeout(const Duration(seconds: 5));
        return null;
      } on TimeoutException {
        return 'hung';
      } catch (e) {
        return e;
      } finally {
        await y.close();
      }
    }

    Map<String, Object?> one(Object? name, Object? size, [String kind = 'file']) => {
      't': 'offer', 'id': '0123456789abcdef', 'items': [{'k': kind, 'n': name, 's': size}],
    };
    Uint8List head(int flags, int item, int at) => Uint8List(13)..buffer.asByteData().setUint8(0, flags)
      ..buffer.asByteData().setUint32(1, item)..buffer.asByteData().setUint64(5, at);
    final bad = <String, Object?>{
      'negative size': await offer(one('a', -5)),
      'size is text': await offer(one('a', '5')),
      'huge text': await offer(one('a', 1 << 40, 'text')),
      'id is a path': await offer({...one('a', 1), 'id': '../../../../x'}),
      'more than offered': await offer(one('a', 4), [head(3, 0, 0), Uint8List(100), Uint8List(8)]),
      'another item': await offer(one('a', 4), [head(3, 7, 0), Uint8List(4), Uint8List(8)]),
      'far offset': await offer(one('a', 4), [head(3, 0, 1 << 40), Uint8List(4), Uint8List(8)]),
      'negative offset': await offer(one('a', 4), [head(3, 0, -4), Uint8List(4), Uint8List(8)]),
      'not an offer': await offer({'t': 'done'}),
    };
    expect(bad.entries.where((e) => e.value == null || e.value == 'hung').map((e) => e.key), isEmpty, reason: '$bad');
    expect(bad.entries.where((e) => e.value is Error).map((e) => '${e.key}: ${e.value.runtimeType}'), isEmpty);
    expect(Directory(p.join(tmp.path)).listSync().map((e) => p.basename(e.path)).toSet(), {'src', 'dst'});
  });
}

class _NoHost extends ByteChannel {
  _NoHost(this._c);
  final ByteChannel _c;
  @override
  String get label => _c.label;
  @override
  Stream<Uint8List> get input => _c.input;
  @override
  Future<void> write(Uint8List data) => _c.write(data);
  @override
  Future<void> close() => _c.close();
}
