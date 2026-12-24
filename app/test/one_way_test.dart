/// Light, sound and codes, from what one device plays or shows to what the
/// other one's page makes of it. Camera and microphone are left out.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/platform.dart';
import 'package:universal_transfer/ui/scan_page.dart';
import 'package:universal_transfer/ui/sound_page.dart';

import 'face_to_face_test.dart' show later, seen;

void main() {
  late Directory d;
  setUp(() => d = Directory.systemTemp.createTempSync('utoneway'));
  tearDown(() => d.deleteSync(recursive: true));

  Future<AppModel> page(WidgetTester t, Widget Function(AppModel) p) async {
    t.view.physicalSize = const Size(400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final nav = GlobalKey<NavigatorState>();
    final m = AppModel(dataDir: d, saveDirOverride: Directory('${d.path}/got'), network: false);
    await t.runAsync(m.start);
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold()));
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => p(m))));
    await later(t);
    return m;
  }

  /// A microphone that is allowed. What it returns plays a sound to it.
  Future<void> Function(SoundSender, {required bool Function() until}) microphone(WidgetTester t) {
    final b = t.binding.defaultBinaryMessenger;
    MockStreamHandlerEventSink? air;
    b.setMockMethodCallHandler(const MethodChannel('com.llfbandit.record/messages'), (c) async {
      final id = (c.arguments as Map)['recorderId'] as String;
      if (c.method == 'create') {
        b.setMockStreamHandler(EventChannel('com.llfbandit.record/events/$id'), MockStreamHandler.inline(onListen: (_, _) {}));
        b.setMockStreamHandler(EventChannel('com.llfbandit.record/eventsRecord/$id'), MockStreamHandler.inline(onListen: (_, s) {
          air = s;
        }));
      }
      return c.method == 'hasPermission' ? true : null;
    });
    return (tx, {required until}) async {
      // After the file's own header, and some quiet before it starts.
      final sound = Uint8List.fromList([...Uint8List(9001), 0, ...tx.wav(0, tx.packets).skip(44)]);
      for (var o = 0; o < sound.length && !until(); o += 16384) {
        air!.success(Uint8List.sublistView(sound, o, min(o + 16384, sound.length)));
        await t.pump(const Duration(milliseconds: 100));
      }
      if (!until()) air!.success(Uint8List(48000));
      await later(t);
    };
  }

  Future<void> unlock(WidgetTester t, String word) async {
    await t.enterText(find.byType(TextField), word);
    await t.tap(find.text('Open'));
    await later(t);
  }

  for (final locked in [false, true]) {
    testWidgets('light, one way${locked ? ', locked with a passphrase' : ''}: a photo and a text', (t) async {
      final m = await page(t, (m) => ScanPage(m, sending: false));
      final photo = randomBytes(9000);
      final data = await t.runAsync(() => Bundle.pack([SendItem.bytes(photo, kind: ItemKind.image, name: 'a.jpg'), SendItem.text('hello')], passphrase: locked ? 'moon' : null));
      final tx = OpticalSender(data!, blockSize: 600), luck = Random(5);
      for (var i = 0; i < 200 && find.byType(ScanPage).evaluate().isNotEmpty && find.byType(TextField).evaluate().isEmpty; i++) {
        final f = tx.next();
        if (luck.nextInt(4) == 0) continue; // the camera misses some
        t.widget<BarcodeScanner>(find.byType(BarcodeScanner)).onDetect!(seen(f));
        await t.pump(const Duration(milliseconds: 80));
      }
      if (locked) await unlock(t, 'moon');
      await later(t);
      expect(m.activity.single.received.last.text, 'hello');
      expect(File('${m.saveDir.path}/a.jpg').readAsBytesSync(), photo);
    });
  }

  testWidgets('a plain code: what it says is kept', (t) async {
    final m = await page(t, (m) => ScanPage(m, sending: false));
    final b = seen(Uint8List(0)).barcodes.single;
    t.widget<BarcodeScanner>(find.byType(BarcodeScanner)).onDetect!(BarcodeCapture(
      barcodes: [Barcode(format: b.format, text: 'https://example.com', bytes: b.bytes, position: b.position)],
      imageSize: const Size(1920, 1080),
      time: DateTime(2026),
    ));
    await later(t);
    final r = m.activity.single.received.single;
    expect((r.kind, r.text), (ItemKind.link, 'https://example.com'));
  });

  for (final (kind, pass) in [(SoundProfile.standard, null), (SoundProfile.robust, null), (SoundProfile.quiet, 'moon')]) {
    testWidgets('sound, ${kind.name}: heard, opened and kept', (t) async {
      final hear = microphone(t);
      final m = await page(t, SoundListenPage.new);
      final data = await t.runAsync(() => Bundle.pack([SendItem.text('hello')], passphrase: pass));
      await hear(SoundSender(data!, kind), until: () => find.byType(TextField).evaluate().isNotEmpty || m.activity.isNotEmpty);
      if (pass != null) await unlock(t, pass);
      await later(t);
      expect(m.activity.single.received.single.text, 'hello');
      expect(m.activity.single.via, 'Sound');
    });
  }

  for (final (where, open) in <(String, Widget Function(AppModel))>[
    ('the scanner', (m) => ScanPage(m, sending: false)),
    ('the page for sound', SoundListenPage.new),
  ]) {
    testWidgets('sound, a pairing code heard by $where: joins the temporary network by itself', (t) async {
      final hear = microphone(t);
      final joined = <Object?>[];
      Native.pretend = true;
      addTearDown(() => Native.pretend = false);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('universal_transfer/native'), (c) async {
        if (c.method != 'joinWifi') return null;
        joined.add(c.arguments);
        throw PlatformException(code: 'failed', message: 'No');
      });
      final m = await page(t, open);
      m.caps = const NativeCaps({'joinWifi': true});
      final code = Ticket(name: 'Ben', addresses: ['127.0.0.1'], port: 1, publicKey: randomBytes(32), token: Uint8List(0), ssid: 'AndroidShare_1234', passphrase: 'abcdefghijk2345');
      await hear(SoundSender(code.toSound(), SoundProfile.standard), until: () => m.activity.isNotEmpty);
      await later(t);
      expect(find.byType(ScanPage), findsNothing);
      expect(find.byType(SoundListenPage), findsNothing);
      expect(m.activity.single.peer, 'Ben');
      expect(joined, [{'ssid': 'AndroidShare_1234', 'pass': 'abcdefghijk2345'}]);
    });
  }
}
