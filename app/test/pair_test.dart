import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/platform.dart';
import 'package:universal_transfer/ui/pair.dart';

/// The phone's own side of NFC: what was switched on, and touches.
class FakePhone {
  FakePhone(WidgetTester t) : this.on(t.binding.defaultBinaryMessenger);
  FakePhone.on(this.b) {
    Native.pretend = true;
    b.setMockMethodCallHandler(const MethodChannel('universal_transfer/events'), (_) async => null);
    b.setMockMethodCallHandler(const MethodChannel('universal_transfer/native'), (c) async {
      final a = c.arguments as Map<Object?, Object?>?;
      switch (c.method) {
        case 'nfcCard':
          card = a!['on']! as bool;
        case 'nfcReader':
          reader = a!['on']! as bool;
        case 'nfcSend':
          return other?.call(a!['data']! as Uint8List) ?? Uint8List.fromList([0x6A, 0x82]);
        case 'nfcReply':
          final r = _reply;
          _reply = null;
          r?.complete(a!['data']! as Uint8List);
      }
      return null;
    });
  }
  final TestDefaultBinaryMessenger b;

  /// What this phone reads. Without it, a card that is not this app.
  Uint8List Function(Uint8List)? other;
  bool card = false, reader = false;
  Completer<Uint8List>? _reply;

  Future<void> event(Map<String, Object?> e) => b.handlePlatformMessage(
      'universal_transfer/events', const StandardMethodCodec().encodeSuccessEnvelope(e), (_) {});

  /// What another phone's reader gets back.
  Future<Uint8List> ask(Uint8List apdu) {
    final r = _reply = Completer<Uint8List>();
    event({'e': 'apdu', 'data': apdu});
    return r.future.timeout(const Duration(seconds: 5));
  }
}

class Yes implements Asker {
  @override
  Future<bool> accept(Future<Offer> offer, SecureSession s, {required bool showCode}) async => true;
  @override
  Future<bool> sameDevice(SecureSession s) async => fail('A touch already proves which device it is');
  @override
  Future<bool> acceptWeb(String from, List<WebFile> files) async => true;
}

void main() {
  final nav = GlobalKey<NavigatorState>();

  Future<AppModel> open(WidgetTester t, Widget Function(AppModel) page, {bool network = false}) async {
    final d = Directory.systemTemp.createTempSync('utpair');
    File('${d.path}/settings.json').writeAsStringSync('{"name":"Anna","bluetooth":false}');
    final m = AppModel(dataDir: d, saveDirOverride: Directory('${d.path}/got'), network: network)..asker = Yes();
    await t.runAsync(m.start);
    m.caps = const NativeCaps({'nfcCard': true, 'nfcRead': true});
    addTearDown(() => Native.pretend = false);
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: Scaffold(body: SingleChildScrollView(child: page(m)))));
    return m;
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  }

  testWidgets('the page with the code can be touched, and gives way to questions', (t) async {
    final phone = FakePhone(t);
    await open(t, (m) => PairHere(m, sending: null));
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(phone.card, isTrue);
    unawaited(showDialog<void>(context: nav.currentContext!, builder: (_) => const AlertDialog(title: Text('?'))));
    await t.pump(const Duration(milliseconds: 300));
    expect(phone.card, isFalse);
    nav.currentState!.pop();
    await t.pump(const Duration(milliseconds: 500));
    expect(phone.card, isFalse, reason: 'the last answer may still be on its way');
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(phone.card, isTrue);
    await close(t);
    expect(phone.card, isFalse);
  });

  testWidgets('one touch on the page with the code, then the network carries it', (t) async {
    final phone = FakePhone(t);
    final m = await open(t, (m) => PairHere(m, sending: [SendItem.text('hello')]), network: true);
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(phone.card, isTrue);
    Object? wrong;
    var done = false;
    Future<void> ben() async {
      final me = LocalIdentity(keys: await KeyPairBytes.generate(), device: const DeviceInfo('Ben', 'android'));
      final ch = NfcReaderChannel(phone.ask);
      await ch.start();
      final s = await SecureSession.connect(ch, me);
      final g = await agree(s, me,
          fast: FastPath(
            addresses: () async => const [],
            port: 1,
            token: Ticket.newToken(),
            waitForPeer: () => Completer<SecureSession>().future,
          ));
      expect(g.peerSends, isTrue);
      expect(g.session.channel.host, isNotNull, reason: 'moved from NFC to the network');
      final got = await receiveItems(g.session, await readOffer(g.session), Directory.systemTemp);
      expect(got.single.text, 'hello');
    }

    // The page lives in the test's own time, which moves only when pumped.
    await t.runAsync(() async => unawaited(ben().then((_) => done = true, onError: (Object e) => wrong = e)));
    for (var i = 0; i < 1000 && wrong == null && !(done && !m.activity.single.active); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump(const Duration(milliseconds: 5));
    }
    expect(wrong, isNull);
    expect(m.activity.single.status, 'Sent');
    expect(m.activity.single.peer, 'Ben');
    await close(t);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await t.pump();
    await t.runAsync(() async => m.dispose());
  });

  testWidgets('the scanner lists devices to pick, and a bank card is not a phone', (t) async {
    final phone = FakePhone(t);
    var left = false;
    final m = await open(t, (m) => PairThere(m, sending: false, onPaired: () => left = true));
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(phone.reader, isTrue);
    await phone.event({'e': 'nfcTag', 'max': 250});
    await t.pump();
    await t.pump();
    expect(left, isFalse);
    expect(find.textContaining('not ready'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    await t.pump();
    expect(find.textContaining('not ready'), findsNothing, reason: 'waiting again');

    m.devices = [const Device('1', 'Laptop', 'linux')];
    m.add(const []);
    await t.pump();
    await t.tap(find.text('Laptop'));
    expect(left, isTrue);
    m.activity.single.cancel.cancel();
    await close(t);
    expect(phone.reader, isFalse);
  });
}
