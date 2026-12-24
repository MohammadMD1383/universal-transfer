import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/platform.dart';
import 'package:universal_transfer/ui/add_items.dart' show readPlace;
import 'package:universal_transfer/ui/send_page.dart' show readAddress;

/// Two people at two devices, answering each other's questions.
class Person implements Asker {
  final List<String> asked = [];
  bool accepts = true, matches = true;
  static final Map<String, Uint8List> screens = {};

  @override
  Future<bool> accept(Future<Offer> offer, SecureSession s, {required bool showCode}) async {
    asked.add(showCode ? 'accept+code' : 'accept');
    screens[s.proofText] = s.proof;
    return accepts;
  }

  @override
  Future<bool> sameDevice(SecureSession s) async {
    asked.add('same');
    for (var i = 0; i < 50 && !screens.containsKey(s.proofText); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return matches && screens.containsKey(s.proofText);
  }

  @override
  Future<bool> acceptWeb(String from, List<WebFile> files) async => accepts;
}

Future<void> until(bool Function() f, [String what = '']) async {
  for (var i = 0; i < 400; i++) {
    if (f()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('Did not happen: $what');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  final open = <AppModel>[];
  Future<(AppModel, Person)> device(String name) async {
    final d = Directory('${tmp.path}/$name')..createSync();
    File('${d.path}/settings.json').writeAsStringSync('{"name":"$name","bluetooth":false}');
    final p = Person();
    final m = AppModel(dataDir: d, saveDirOverride: Directory('${d.path}/got'))..asker = p;
    await m.start();
    open.add(m);
    return (m, p);
  }

  setUp(() => tmp = Directory.systemTemp.createTempSync('utmodel'));
  tearDown(() async {
    for (final m in open) {
      m.dispose();
    }
    open.clear();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    tmp.deleteSync(recursive: true);
  });

  test('two devices find each other, confirm once, and move a file and text', () async {
    final (a, pa) = await device('Anna');
    final (b, pb) = await device('Ben');
    await until(() => a.devices.any((d) => d.name == 'Ben') && b.devices.any((d) => d.name == 'Anna'), 'finding');
    final big = File('${tmp.path}/big.bin')..writeAsBytesSync(List.generate(5 << 20, (i) => i * 7 & 255));
    a.add([await SendItem.file(big), SendItem.text('https://example.com')]);
    final shown = <Activity>[];
    b.onArrived = shown.add;
    final r = await a.sendTo(a.devices.firstWhere((d) => d.name == 'Ben'));
    expect(r.status, 'Sent');
    await until(() => shown.isNotEmpty, 'showing the text');
    expect(shown.single.received.last.text, 'https://example.com');
    expect(File('${b.saveDir.path}/big.bin').readAsBytesSync(), big.readAsBytesSync());
    expect(a.tray, isEmpty, reason: 'it was sent');
    expect([pa.asked, pb.asked], [['same'], ['accept+code']]);

    a.add([SendItem.text('once more')]);
    await a.sendTo(a.devices.firstWhere((d) => d.name == 'Ben'));
    expect([pa.asked.length, pb.asked.last], [1, 'accept'], reason: 'known by now');
  });

  test('a declined transfer can be tried again and stays on the tray', () async {
    final (a, _) = await device('Anna');
    final (b, pb) = await device('Ben');
    await until(() => a.devices.any((d) => d.name == 'Ben'), 'finding');
    pb.accepts = false;
    a.add([SendItem.text('hello')]);
    final r = await a.sendTo(a.devices.firstWhere((d) => d.name == 'Ben'));
    expect(r.state, TransferState.stopped);
    expect(a.tray.length, 1);
    pb.accepts = true;
    await a.tryAgain(r);
    expect(a.activity.single.status, 'Sent');
    expect(b.activity.single.received.single.text, 'hello');
    expect(a.tray, isEmpty);
  });

  test('a device that is not confirmed gets nothing', () async {
    final (a, pa) = await device('Anna');
    final (b, _) = await device('Ben');
    await until(() => a.devices.any((d) => d.name == 'Ben'), 'finding');
    pa.matches = false;
    a.add([SendItem.text('for Ben only')]);
    final r = await a.sendTo(a.devices.firstWhere((d) => d.name == 'Ben'));
    expect(r.state, TransferState.stopped);
    expect(b.activity.expand((x) => x.received), isEmpty);
    expect(a.me.trusted, isEmpty);
  });

  test('held items are given out only while their page is open', () async {
    final (a, _) = await device('Anna');
    final (b, _) = await device('Ben');
    await until(() => a.devices.any((d) => d.name == 'Ben') && b.devices.any((d) => d.name == 'Anna'), 'finding');
    final ben = a.devices.firstWhere((d) => d.name == 'Ben');
    b.add([SendItem.text('private')]);
    final none = await a.fetchFrom(ben);
    expect(none.status, contains('neither device'));
    final o = b.offer(List.of(b.tray));
    final got = await a.fetchFrom(ben);
    await o.taken;
    expect(got.received.single.text, 'private');
    b.withdraw(o);
  });

  test('a code heard as a sound works in both directions, and is checked once because anyone can hear it', () async {
    final (a, pa) = await device('Anna');
    final (b, pb) = await device('Ben');
    Future<Ticket> heard({required bool sending}) async => Ticket.fromSound((await a.soundTicket(sending: sending)).toSound())!;
    final o = a.offer([SendItem.text('from Anna')]);
    final r = await b.useTicket(await heard(sending: true));
    a.withdraw(o);
    expect(r.received.single.text, 'from Anna');
    expect([pa.asked, pb.asked], [['same'], ['accept+code']]);
    b.add([SendItem.text('from Ben')]);
    expect((await b.useTicket(await heard(sending: false))).status, 'Sent');
    expect([pa.asked, pb.asked], [['same', 'accept'], ['accept+code']]);
  });

  test('a temporary network that is refused is not asked for again', () async {
    final (a, _) = await device('Anna');
    final b = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
    const native = MethodChannel('universal_transfer/native');
    final asked = <Object?>[];
    b.setMockMethodCallHandler(native, (c) async {
      if (c.method == 'joinWifi') {
        asked.add((c.arguments as Map)['ssid']);
        throw PlatformException(code: 'failed', message: 'The temporary network was not joined');
      }
      return null;
    });
    Native.pretend = true;
    addTearDown(() {
      Native.pretend = false;
      b.setMockMethodCallHandler(native, null);
    });
    a.caps = const NativeCaps({'joinWifi': true});
    final r = await a.useTicket(Ticket(name: 'Ben', addresses: ['127.0.0.1'], port: 1, publicKey: randomBytes(32), token: Ticket.newToken(), ssid: 'net', passphrase: 'pw'));
    expect((r.state, r.status), (TransferState.stopped, 'The temporary network was not joined'));
    expect(r.again, isNotNull);
    expect(asked, ['net']);
  });

  test('a ticket works in both directions', () async {
    final (a, pa) = await device('Anna');
    final (b, pb) = await device('Ben');
    final t = await a.openTicket(sending: [SendItem.text('from Anna')]);
    final r = await b.useTicket(Ticket.tryParse(t.toUri())!);
    expect(r.received.single.text, 'from Anna');
    final u = await a.openTicket();
    b.add([SendItem.text('from Ben')]);
    expect((await b.useTicket(Ticket.tryParse(u.toUri())!)).status, 'Sent');
    expect([pa.asked, pb.asked], [['accept'], ['accept']], reason: 'the code already proved who it is');
  });

  test('history keeps files but never text', () async {
    final (b, _) = await device('Ben');
    await b.keep([
      ReceivedItem(ItemKind.secret, 'Bank', 7, bytes: Uint8List.fromList('hunter2'.codeUnits)),
      ReceivedItem(ItemKind.file, 'a.txt', 3, bytes: Uint8List.fromList([1, 2, 3])),
    ], 'Light');
    final f = File('${tmp.path}/Ben/history.json');
    await until(() => f.existsSync() && f.readAsStringSync().contains('a.txt'), 'saving');
    expect(f.readAsStringSync(), isNot(contains('hunter2')));
    final again = AppModel(dataDir: f.parent, saveDirOverride: b.saveDir, network: false);
    await again.start();
    expect(again.activity.single.received.single.name, 'a.txt');
    b.clearActivity();
    await until(() => !f.existsSync(), 'clearing');
  });

  test('places and addresses are read the way people write them', () {
    expect(readPlace('35.6892, 51.3890'), (35.6892, 51.389));
    expect(readPlace('https://www.google.com/maps/@35.6892,51.3890,12z'), (35.6892, 51.389));
    expect(readPlace('https://www.google.com/maps/place/X/@1.5,2.5,17z/data=!3d35.7!4d51.4'), (35.7, 51.4));
    expect(readPlace('https://maps.apple.com/?ll=-33.86,151.2'), (-33.86, 151.2));
    expect(readPlace('https://www.openstreetmap.org/?mlat=52.5&mlon=13.4#map=16/52.5/13.4'), (52.5, 13.4));
    expect(readPlace('at home'), null);
    expect(readPlace('120, 10'), null);
    expect(readAddress('192.168.1.20'), ('192.168.1.20', kTransferPort));
    expect(readAddress('laptop:4000'), ('laptop', 4000));
    expect(readAddress('fe80::1%eth0'), ('fe80::1%eth0', kTransferPort));
    expect(readAddress('[fd00::2]:4000'), ('fd00::2', 4000));
    expect(readAddress('a:b'), null);
  });

  test('the files of a folder are listed under it', () {
    final a = Activity('x', sending: false, via: '')
      ..received = [
        ReceivedItem(ItemKind.folder, 'trip', 0),
        ReceivedItem(ItemKind.image, 'trip/a.jpg', 5),
        ReceivedItem(ItemKind.image, 'trip/day 2/b.jpg', 6),
        ReceivedItem(ItemKind.file, 'c.bin', 7),
        ReceivedItem(ItemKind.link, 'a/b', 3),
      ];
    expect([for (final (r, inside) in a.arrived) '${r.name} ${inside.length}'], ['trip 2', 'c.bin 0', 'a/b 0']);
  });
}
