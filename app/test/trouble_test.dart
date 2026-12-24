/// What goes wrong between two real copies of the app, and what the questions
/// on the screen do about it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/ui/ask.dart';

class Yes implements Asker {
  Duration wait = Duration.zero;
  int asked = 0;
  @override
  Future<bool> accept(Future<Offer> offer, SecureSession s, {required bool showCode}) async {
    asked++;
    await Future<void>.delayed(wait);
    return true;
  }

  @override
  Future<bool> sameDevice(SecureSession s) async => true;
  @override
  Future<bool> acceptWeb(String from, List<WebFile> files) async => true;
}

Future<void> until(bool Function() f, String what, [int seconds = 15]) async {
  for (var i = 0; i < seconds * 40; i++) {
    if (f()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('Did not happen: $what');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  final open = <AppModel>[];
  // Test files run at the same time and see each other's devices on the network,
  // so every file has its own names.
  Future<(AppModel, Yes)> device(String name) async {
    final d = Directory('${tmp.path}/$name')..createSync();
    final settings = File('${d.path}/settings.json');
    if (!settings.existsSync()) settings.writeAsStringSync('{"name":"$name","bluetooth":false}');
    final y = Yes();
    final m = AppModel(dataDir: d, saveDirOverride: Directory('${d.path}/got'))..asker = y;
    await m.start();
    open.add(m);
    return (m, y);
  }

  Future<Device> locate(AppModel m, String name) async {
    await until(() => m.devices.any((d) => d.name == name), 'finding $name');
    return m.devices.firstWhere((d) => d.name == name);
  }

  setUp(() => tmp = Directory.systemTemp.createTempSync('uttrouble'));
  tearDown(() async {
    for (final m in open) {
      m.dispose();
    }
    open.clear();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    tmp.deleteSync(recursive: true);
  });

  test('one of everything arrives as it was sent', () async {
    final (a, _) = await device('Dora');
    final (b, _) = await device('Emil');
    final ben = await locate(a, 'Emil');
    final trip = Directory('${tmp.path}/سفر ۱۴۰۵/روز دوم')..createSync(recursive: true);
    Directory('${trip.parent.path}/empty').createSync();
    final files = <String, List<int>>{
      'سفر ۱۴۰۵/عکس.jpg': randomBytes(300000),
      'سفر ۱۴۰۵/روز دوم/note.txt': utf8.encode('سلام'),
      'archive.zip': randomBytes(2000000),
      'song.mp3': randomBytes(50000),
      'film.mp4': randomBytes(5 << 20),
      'empty.txt': <int>[],
      '.hidden': [1],
      'no extension': [2],
      'app.apk': randomBytes(1000),
    };
    files.forEach((n, d) => File('${tmp.path}/$n').writeAsBytesSync(d));
    final texts = [
      SendItem.text('چند خط\nبا فاصله  و 👩‍👩‍👧 emoji'),
      SendItem.text('https://example.com/?q=سلام&x=1#here'),
      SendItem.text('p@ss "w\\örd" \u{1F511}', kind: ItemKind.secret, title: 'Bank'),
      SendItem.text(const Login(site: 'a.example', user: 'jim', password: 'x"y').text, kind: ItemKind.login, title: 'a.example'),
      SendItem.text('BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Sara\r\nEND:VCARD\r\n'),
      SendItem.text(wifiQr('Home;net', r'pa\ss')),
      SendItem.text(calendarEvent(title: 'شام', start: DateTime(2027), end: DateTime(2027, 1, 2))),
      SendItem.text(geoUri(35.6892, 51.389, 'Tehran')),
      SendItem.text(' '),
    ];
    a.add(texts);
    await a.addPaths(['${tmp.path}/سفر ۱۴۰۵', for (final n in files.keys.where((n) => !n.contains('/'))) '${tmp.path}/$n']);
    final r = await a.sendTo(ben);
    expect(r.status, 'Sent');
    await until(() => b.activity.isNotEmpty && !b.activity.first.active, 'arriving');
    final got = b.activity.first.received;
    expect([for (final x in got.where((x) => x.kind.isInline)) (x.kind, x.name, x.text)],
        [for (final x in texts) (x.kind, x.name, utf8.decode(await x.readAll()))]);
    for (final MapEntry(key: n, value: d) in files.entries) {
      expect(File('${b.saveDir.path}/$n').readAsBytesSync(), d, reason: n);
    }
    expect(Directory('${b.saveDir.path}/سفر ۱۴۰۵/empty').existsSync(), true);
    expect(b.saveDir.listSync().map((e) => e.path), isNot(contains(endsWith('.universal-transfer'))));
  });

  test('a file edited after it was picked goes out as it is now', () async {
    final (a, _) = await device('Dora');
    final (b, _) = await device('Emil');
    final f = File('${tmp.path}/notes.txt')..writeAsStringSync('first draft');
    await a.addPaths([f.path]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    f.writeAsStringSync('the final and longer version');
    expect((await a.sendTo(await locate(a, 'Emil'))).status, 'Sent');
    expect(File('${b.saveDir.path}/notes.txt').readAsStringSync(), 'the final and longer version');
    expect(a.tray, isEmpty);
  });

  test('a file deleted after it was picked is named, and the rest is kept', () async {
    final (a, _) = await device('Dora');
    await device('Emil');
    final f = File('${tmp.path}/gone.txt')..writeAsStringSync('x');
    await a.addPaths([f.path]);
    a.add([SendItem.text('stay')]);
    f.deleteSync();
    final r = await a.sendTo(await locate(a, 'Emil'));
    expect(r.state, TransferState.failed);
    expect(r.status, contains('gone.txt'));
    expect(a.tray.length, 2);
  });

  test('adding files: what is there is added, what is not is reported', () async {
    final (a, _) = await device('Dora');
    final f = File('${tmp.path}/here.txt')..writeAsStringSync('x');
    await expectLater(a.addPaths(['${tmp.path}/missing', f.path]), throwsA(isA<FileSystemException>()));
    expect(a.tray.single.name, 'here.txt');
  });

  test('another device at the address of the one that was tapped gets nothing', () async {
    final (a, _) = await device('Dora');
    final (b, _) = await device('Emil');
    final (c, _) = await device('Finn');
    final ben = await locate(a, 'Emil'), cem = await locate(a, 'Finn');
    a.add([SendItem.text('hello')]);
    await a.sendTo(cem); // now a trusted device
    a.add([SendItem.text('for Emil')]);
    final r = await a.sendTo(Device(ben.id, 'Old Emil', '', net: Peer('0' * 16, 'Old Emil', '', c.port, ['127.0.0.1'])));
    // The list knows Emil's address, so take one that is not on the list at all.
    final gone = await a.sendTo(Device('0' * 16, 'Gone', '', net: Peer('0' * 16, 'Gone', '', c.port, ['127.0.0.1'])));
    expect((r.status, gone.state), ('Sent', TransferState.failed));
    expect(gone.status, contains('Finn answered instead of Gone'));
    expect(b.activity.single.received.single.text, 'for Emil');
    expect(c.activity.length, 1);
  });

  test('tapping a device twice sends once', () async {
    final (a, _) = await device('Dora');
    final (b, y) = await device('Emil');
    y.wait = const Duration(milliseconds: 300);
    final ben = await locate(a, 'Emil');
    a.add([SendItem.bytes(randomBytes(3 << 20), kind: ItemKind.file, name: 'x.bin')]);
    await Future.wait([a.sendTo(ben), a.sendTo(ben)]);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect((y.asked, a.activity.length, b.activity.length), (1, 1, 1));
    expect(b.saveDir.listSync().length, 1);
  });

  test('three devices send to one at the same time, while it sends too', () async {
    final (b, _) = await device('Emil');
    final others = [for (final n in ['Dora', 'Finn', 'Gina']) (await device(n)).$1];
    final data = {for (final o in others) o.me.device.name: randomBytes(6 << 20)};
    final ben = [for (final o in others) await locate(o, 'Emil')];
    final anna = await locate(b, 'Dora');
    b.add([SendItem.bytes(randomBytes(6 << 20), kind: ItemKind.file, name: 'from Emil.bin')]);
    final r = await Future.wait([
      for (final (i, o) in others.indexed)
        () {
          o.add([SendItem.bytes(data[o.me.device.name]!, kind: ItemKind.file, name: 'same name.bin')]);
          return o.sendTo(ben[i]);
        }(),
      b.sendTo(anna),
    ]);
    expect(r.map((x) => x.status).toSet(), {'Sent'});
    await until(() => b.activity.every((a) => !a.active), 'finishing');
    final sums = {for (final f in b.saveDir.listSync().whereType<File>()) XxHash64.of(f.readAsBytesSync())};
    expect(sums, {for (final d in data.values) XxHash64.of(d)});
  });

  test('an app that is closed in the middle continues when it is opened again', () async {
    final (a, _) = await device('Dora');
    final (b, _) = await device('Emil');
    final data = Uint8List(400 << 20);
    for (var i = 0; i < data.length; i += 4096) {
      data[i] = i >> 12;
    }
    final f = File('${tmp.path}/big.bin')..writeAsBytesSync(data);
    await a.addPaths([f.path]);
    final sending = a.sendTo(await locate(a, 'Emil'));
    await until(() => (b.activity.firstOrNull?.progress?.done ?? 0) > 40 << 20, 'starting');
    b.activity.first.cancel; // not cancelled: the app simply goes away
    open.remove(b);
    b.dispose();
    await b.dropConnections();
    final before = b.activity.first.progress!.done;
    expect(before, lessThan(data.length), reason: 'it was over too soon to test this');
    final (c, _) = await device('Emil');
    expect((await sending).status, 'Sent');
    await until(() => c.activity.any((a) => a.state == TransferState.done), 'finishing', 40);
    expect(XxHash64.of(File('${c.saveDir.path}/big.bin').readAsBytesSync()), XxHash64.of(data));
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('questions', () {
    final nav = GlobalKey<NavigatorState>();
    Future<(SecureSession, SecureSession)> link(String from) async {
      Future<LocalIdentity> who(String n) async => LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, 'test'));
      final (x, y) = MemoryChannel.pair();
      final r = await Future.wait([SecureSession.connect(x, await who(from)), SecureSession.accept(y, await who('Me'))]);
      return (r[0], r[1]);
    }

    final offer = Offer('0' * 16, const [ItemInfo(ItemKind.text, 'text', 5)]);
    Future<void> settle(WidgetTester t) async {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
    }

    testWidgets('accepting one device never accepts another that asks meanwhile', (t) async {
      await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold()));
      final asker = DialogAsker(nav, AppModel(network: false));
      final (_, good) = (await t.runAsync(() => link('Friend')))!;
      final (_, bad) = (await t.runAsync(() => link('Stranger')))!;
      final first = Completer<Offer>();
      bool? a, b;
      unawaited(asker.accept(first.future, good, showCode: true).then((x) => a = x));
      await settle(t);
      await t.tap(find.text('Accept')); // the friend still has to confirm
      await settle(t);
      unawaited(asker.accept(Future.value(offer), bad, showCode: true).then((x) => b = x));
      await settle(t);
      first.complete(offer);
      await settle(t);
      expect((a, b), (true, null));
      expect(find.textContaining('Stranger'), findsWidgets);
      await t.tap(find.text('Decline'));
      await settle(t);
      expect(b, false);
      await t.runAsync(() async {
        await good.close();
        await bad.close();
      });
    });

    testWidgets('a question goes away when the other person cancels', (t) async {
      await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold()));
      final asker = DialogAsker(nav, AppModel(network: false));
      for (final sending in [true, false]) {
        final (them, me) = (await t.runAsync(() => link('Friend')))!;
        bool? a;
        unawaited((sending ? asker.sameDevice(me) : asker.accept(Future.value(offer), me, showCode: true)).then((x) => a = x));
        await settle(t);
        expect(find.byType(AlertDialog), findsOneWidget);
        await t.runAsync(them.close);
        await settle(t);
        expect((a, find.byType(AlertDialog).evaluate().length), (false, 0));
        await t.runAsync(me.close);
      }
    });
  });
}
