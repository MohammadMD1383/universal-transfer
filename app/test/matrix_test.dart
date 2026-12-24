/// Every way to connect against every step: found, paired, checked, and data in
/// both directions, whichever of the two devices starts. Whole copies of the
/// app talk to each other. Only the hardware is a stand-in. Light, sound and
/// single codes have no connection: see one_way_test.dart.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show UUID;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/platform.dart';
import 'package:universal_transfer/ui/ask.dart';

import 'bluetooth_test.dart' show FakeCentral, FakeHost, Spot;
import 'face_to_face_test.dart' show seen;
import 'model_test.dart' show Person, until;
import 'pair_test.dart' show FakePhone;

/// One end of a cable.
class Plug extends ByteChannel {
  Plug(this._in, {required this.physical});
  static (Plug, Plug) cable({required bool physical}) {
    final (a, b) = MemoryChannel.pair();
    return (Plug(a, physical: physical), Plug(b, physical: physical));
  }

  final MemoryChannel _in;
  @override
  final bool physical;
  @override
  String get label => 'USB cable';
  @override
  Stream<Uint8List> get input => _in.input;
  @override
  Future<void> write(Uint8List d) => _in.write(d);
  @override
  Future<void> close() => _in.close();
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory tmp;
  final open = <AppModel>[];
  // Test files run at the same time and see each other's devices on the network,
  // so every file has its own names.
  Future<(AppModel, Person)> device(String name) async {
    final d = Directory('${tmp.path}/$name')..createSync();
    File('${d.path}/settings.json').writeAsStringSync('{"name":"$name","bluetooth":false}');
    final p = Person();
    final m = AppModel(dataDir: d, saveDirOverride: Directory('${d.path}/got'))..asker = p;
    await m.start();
    open.add(m);
    return (m, p);
  }

  // The phone's events are listened to once for the whole file.
  setUpAll(() {
    FakePhone.on(messenger);
    Native.events;
    Native.pretend = false;
  });
  setUp(() => tmp = Directory.systemTemp.createTempSync('utmatrix'));
  tearDown(() async {
    for (final m in open) {
      m.dispose();
    }
    open.clear();
    Native.pretend = false;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    tmp.deleteSync(recursive: true);
  });

  final file = randomBytes(200000);
  List<SendItem> things() => [SendItem.bytes(file, kind: ItemKind.file, name: 'x.bin'), SendItem.text('hello')];

  /// [a] sent [things], and [b] has all of them.
  Future<void> arrived(AppModel a, AppModel b) async {
    await until(() => [a, b].every((m) => m.activity.isNotEmpty && !m.activity.first.active), 'finishing');
    expect((a.activity.first.status, b.activity.first.status), ('Sent', 'Received'));
    expect(b.activity.first.received.last.text, 'hello');
    expect(File(b.activity.first.received.first.path!).readAsBytesSync(), file);
  }

  for (final way in ['network', 'Bluetooth']) {
    for (final senderPicks in [true, false]) {
      test('$way, ${senderPicks ? 'the sender' : 'the receiver'} picks the other: found, checked once, sent', () async {
        final (a, pa) = await device('Hana');
        final (b, pb) = await device('Ivan');
        if (way == 'Bluetooth') {
          Spot spot(int n) => Spot(UUID.fromString('00000000-0000-0000-0000-00000000000$n'));
          final ha = FakeHost(), hb = FakeHost(), sa = spot(1), sb = spot(2);
          final ca = FakeCentral(sa)..other = hb, cb = FakeCentral(sb)..other = ha;
          a.testBluetooth = (ca, ha);
          b.testBluetooth = (cb, hb);
          await a.useBluetooth(true);
          await b.useBluetooth(true);
          await until(() => ha.announced != null && hb.announced != null, 'announcing');
          ca.see(sb, b.shortId);
          cb.see(sa, a.shortId);
        }
        List<Device> near(AppModel m) => way == 'Bluetooth' ? m.bluetoothDevices : m.devices;
        await until(() => near(a).any((d) => d.name == 'Ivan') && near(b).any((d) => d.name == 'Hana'), 'finding');

        Future<void> go() async {
          if (senderPicks) {
            a.add(things());
            await a.sendTo(near(a).firstWhere((d) => d.name == 'Ivan'));
          } else {
            final o = a.offer(things());
            await b.fetchFrom(near(b).firstWhere((d) => d.name == 'Hana'));
            a.withdraw(o);
          }
          await arrived(a, b);
        }

        await go();
        expect([pa.asked, pb.asked], [['same'], ['accept+code']]);
        expect([a.me.trusted, b.me.trusted], [{b.me.id}, {a.me.id}]);
        await go();
        expect([pa.asked, pb.asked], [['same'], ['accept+code', 'accept']], reason: 'paired by now');
      });
    }
  }

  // Android proves itself by the cable. An iPhone only sees a connection from
  // its own system, so there people compare the code once.
  for (final (phone, physical) in [('Android', true), ('iPhone', false)]) {
    for (final computerSends in [true, false]) {
      test('cable, computer ${computerSends ? 'to' : 'from'} $phone: found, checked, sent', () async {
        final (pc, ppc) = await device('Computer');
        final (ph, pph) = await device('Phone');
        final (x, y) = Plug.cable(physical: physical);
        pc.testCable = () async {
          unawaited(ph.connected(y));
          return x;
        };
        final from = computerSends ? pc : ph, to = computerSends ? ph : pc;
        final (asks, answers) = computerSends ? (ppc, pph) : (pph, ppc);
        if (!computerSends) ph.offer(things());
        var started = false;
        await pc.cable(computerSends ? things() : const [], open: () => !started, status: (_) {}, started: () => started = true);
        await arrived(from, to);
        expect(started, true);
        expect([asks.asked, answers.asked], physical ? [<String>[], ['accept']] : [['same'], ['accept+code']]);
      });
    }
  }

  for (final reads in [true, false]) {
    for (final sends in [true, false]) {
      for (final everything in [true, false]) {
        test('NFC, this phone ${reads ? 'reads' : 'answers'} and ${sends ? 'sends' : 'receives'}, '
            '${everything ? 'all of it by NFC, moved apart once' : 'then the network'}', () async {
          final phone = FakePhone.on(messenger);
          final (m, p) = await device('Hana');
          final got = Directory('${tmp.path}/other');
          final other = LocalIdentity(keys: await KeyPairBytes.generate(), device: const DeviceInfo('Ivan', 'android'));
          const words = 'a password, or a short note';
          var touched = false;
          final mine = m.overNfc(
            reader: reads,
            everything: everything,
            items: sends ? [SendItem.text(words)] : const [],
            onTouch: () => touched = true,
          );

          /// The other phone, from the touch until it has what it wants or the
          /// two are moved apart.
          Future<List<ReceivedItem>?> touch({bool apart = false}) async {
            await until(() => reads ? phone.reader : phone.card, 'waiting for a touch');
            final ByteChannel ch;
            if (reads) {
              final card = ch = NfcCardChannel();
              phone.other = (a) => NfcCardChannel.isSelect(a) ? NfcCardChannel.selected : card.handle(a);
              await phone.event({'e': 'nfcTag', 'max': 250});
            } else {
              ch = NfcReaderChannel(phone.ask);
              await (ch as NfcReaderChannel).start();
            }
            final s = reads ? await SecureSession.accept(ch, other) : await SecureSession.connect(ch, other);
            if (apart) {
              // Both sides see at once that nobody answers any more.
              phone.other = null;
              await phone.event({'e': 'nfcCardLost'});
              await s.close();
              return null;
            }
            final g = await agree(s, other,
                send: !sends,
                fast: everything
                    ? null
                    : FastPath(
                        addresses: () async => const [],
                        port: 1,
                        token: Ticket.newToken(),
                        waitForPeer: () => Completer<SecureSession>().future,
                      ));
            expect((g.iSend, g.peerSends), (!sends, sends));
            expect(g.session.channel.host, everything ? isNull : isNotNull);
            if (sends) return receiveItems(g.session, await readOffer(g.session), got);
            await sendItems(g.session, [SendItem.text(words)]);
            return const [];
          }

          if (everything) await touch(apart: true);
          final r = await touch();
          await mine;
          expect(touched, true);
          expect(m.activity.single.status, sends ? 'Sent' : 'Received');
          expect((sends ? r! : m.activity.single.received).single.text, words);
          expect(p.asked, sends ? isEmpty : ['accept'], reason: 'a touch proves which device it is');
        });
      }
    }
  }

  group('checking the other device', () {
    final nav = GlobalKey<NavigatorState>();

    /// Two connected devices, and the question that this one asks.
    Future<(SecureSession, SecureSession, DialogAsker)> ask(WidgetTester t, {required NativeCaps caps, String os = 'android', Confirm confirm = Confirm.code}) async {
      await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold()));
      final r = await t.runAsync(() async {
        Future<LocalIdentity> who(String n, String os) async => LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, os));
        final (x, y) = MemoryChannel.pair();
        return Future.wait([SecureSession.connect(x, await who('Me', 'android')), SecureSession.accept(y, await who('Friend', os))]);
      });
      final m = AppModel(network: false)
        ..caps = caps
        ..confirm = confirm;
      return (r![0], r[1], DialogAsker(nav, m));
    }

    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 12; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await t.pump(const Duration(milliseconds: 60));
      }
    }

    Future<void> end(WidgetTester t, SecureSession a, SecureSession b) async {
      await t.runAsync(() async {
        await a.close();
        await b.close();
      });
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 2));
      Native.pretend = false;
    }

    testWidgets('by the QR code on the other screen', (t) async {
      final (s, friend, asker) = await ask(t, caps: const NativeCaps(), confirm: Confirm.qr);
      bool? same;
      unawaited(asker.sameDevice(s).then((x) => same = x));
      await settle(t);
      Future<void> scan(String text) async {
        final b = seen(Uint8List(0)).barcodes.single;
        t.widget<BarcodeScanner>(find.byType(BarcodeScanner)).onDetect!(BarcodeCapture(
          barcodes: [Barcode(format: b.format, text: text, bytes: b.bytes, position: b.position)],
          imageSize: const Size(1920, 1080),
          time: DateTime(2026),
        ));
        await settle(t);
      }

      await scan('${proofPrefix}AAAA');
      expect(find.textContaining('Do not send'), findsOneWidget);
      await t.tap(find.text('Scan its QR code'));
      await settle(t);
      expect(same, null);
      await scan(friend.proofText);
      expect(same, true);
      await end(t, s, friend);
    });

    for (final honest in [true, false]) {
      testWidgets('by touch, this phone reads: ${honest ? 'the right one' : 'someone in between'}', (t) async {
        final phone = FakePhone(t);
        final (s, friend, asker) = await ask(t, caps: const NativeCaps({'nfcRead': true, 'nfcCard': true}), confirm: Confirm.tap);
        bool? same;
        unawaited(asker.sameDevice(s).then((x) => same = x));
        await settle(t);
        expect(phone.reader, true);
        final card = NfcCardChannel();
        phone.other = (a) => NfcCardChannel.isSelect(a) ? NfcCardChannel.selected : card.handle(a);
        await card.write(honest ? friend.proof : Uint8List(16));
        await phone.event({'e': 'nfcTag', 'max': 250});
        await settle(t);
        expect(same, honest ? true : null);
        expect(find.textContaining('Do not send'), honest ? findsNothing : findsOneWidget);
        await end(t, s, friend);
      });
    }

    testWidgets('by touch, an iPhone that receives reads the other phone', (t) async {
      final phone = FakePhone(t);
      final (friend, s, asker) = await ask(t, caps: const NativeCaps({'nfcRead': true}), os: 'ios');
      final offer = Offer('0' * 16, const [ItemInfo(ItemKind.text, 'text', 5)]);
      bool? yes;
      unawaited(asker.accept(Future.value(offer), s, showCode: true).then((x) => yes = x));
      await settle(t);
      expect(phone.reader, false, reason: 'the system shows a window of its own, so it waits for a tap');
      await t.tap(find.text('Check by touch'));
      await settle(t);
      final card = NfcCardChannel();
      phone.other = (a) => NfcCardChannel.isSelect(a) ? NfcCardChannel.selected : card.handle(a);
      await card.write(friend.proof);
      await phone.event({'e': 'nfcTag', 'max': 250});
      await settle(t);
      expect(find.text('Confirmed by touch.'), findsOneWidget);
      await t.tap(find.text('Accept'));
      await settle(t);
      expect(yes, true);
      await end(t, s, friend);
    });

    testWidgets('by touch, a phone that sends to an iPhone waits to be read', (t) async {
      final phone = FakePhone(t);
      final (s, friend, asker) = await ask(t, caps: const NativeCaps({'nfcRead': true, 'nfcCard': true}), os: 'ios', confirm: Confirm.tap);
      bool? same;
      unawaited(asker.sameDevice(s).then((x) => same = x));
      await settle(t);
      expect((phone.reader, phone.card), (false, true));
      expect(find.text('Touch it'), findsNothing);
      Uint8List? read;
      Future<void> iphone() async {
        final ch = NfcReaderChannel(phone.ask);
        await ch.start();
        await ch.write(friend.proof);
        read = await ChannelReader(ch).read(16);
        await ch.close();
      }

      // The question lives in the test's own time, which moves only when pumped.
      await t.runAsync(() async => unawaited(iphone()));
      await settle(t);
      expect(same, true);
      expect(read, friend.proof);
      await end(t, s, friend);
    });
  });
}
