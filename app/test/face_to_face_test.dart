/// Receiving by light with both screens. The camera is left out: what it
/// would read is handed to the page.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/main.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/ui/light_page.dart';
import 'package:universal_transfer/ui/qr.dart';

BarcodeCapture seen(Uint8List frame) => BarcodeCapture(
      barcodes: [Barcode(format: BarcodeFormat.qrCode, text: '', bytes: frame, position: const BarcodePosition(topLeft: Offset.zero, topRight: Offset.zero, bottomRight: Offset.zero, bottomLeft: Offset.zero))],
      imageSize: const Size(1920, 1080),
      time: DateTime(2026),
    );

void main() {
  late Directory d;
  setUp(() => d = Directory.systemTemp.createTempSync('utface'));
  tearDown(() => d.deleteSync(recursive: true));

  Future<AppModel> app(WidgetTester t) async {
    t.view.physicalSize = const Size(400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    File('${d.path}/settings.json').writeAsStringSync('{"still":true}');
    final m = AppModel(dataDir: d, saveDirOverride: d, network: false);
    await t.runAsync(() async {
      await t.pumpWidget(TransferApp(model: m));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await t.pump(const Duration(milliseconds: 600));
    await t.tap(find.text('Receive').last);
    await t.pump(const Duration(milliseconds: 600));
    return m;
  }

  Future<void> tapWay(WidgetTester t, String title) async {
    await t.scrollUntilVisible(find.text(title), 100, scrollable: find.byType(Scrollable).last);
    await t.tap(find.text(title));
    await later(t);
  }

  Future<void> show(WidgetTester t, Uint8List frame) async {
    final read = t.widget<BarcodeScanner>(find.byType(BarcodeScanner)).onDetect!;
    await t.runAsync(() async {
      read(seen(frame));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await t.pump(const Duration(milliseconds: 50));
  }

  /// Plays the sending device until both have finished.
  Future<void> exchange(WidgetTester t, DuplexLink sender) async {
    for (var i = 0; i < 100 && sender.stage != DuplexStage.finished; i++) {
      await show(t, sender.next());
      final page = t.widget<QrPlayer>(find.byType(QrPlayer));
      await t.runAsync(() => sender.onFrame(page.next()));
    }
    await show(t, sender.next());
    expect(sender.stage, DuplexStage.finished);
    expect(sender.received, isEmpty);
  }

  Future<DuplexLink> sender(WidgetTester t, {String? passphrase}) async => (await t.runAsync(
      () async => DuplexLink.create(await Bundle.pack([SendItem.text('hello from the light')], passphrase: passphrase))))!;

  testWidgets('Receive has face to face, and what the other screen sends arrives', (t) async {
    final m = await app(t);
    await tapWay(t, 'Face to face');
    expect(find.byType(FaceToFacePage), findsOneWidget);
    expect(find.textContaining('open Send, then Light'), findsOneWidget);
    await exchange(t, await sender(t));
    expect(m.activity, isEmpty, reason: 'what arrived must not cover the codes yet');
    expect(find.textContaining('Hold both still'), findsOneWidget);
    await heldStill(t);
    expect(find.text('Everything arrived.'), findsOneWidget);
    expect(find.textContaining('Sent '), findsNothing, reason: 'this device sends nothing');
    expect(m.activity.single.received.single.text, 'hello from the light');
    await t.tapAt(const Offset(200, 20)); // closes the sheet with the text
    await later(t);
    await t.tap(find.text('Done'));
    await later(t);
    expect(find.byType(FaceToFacePage), findsNothing);
  });

  testWidgets('a transfer locked with a passphrase can be opened, also at the second try', (t) async {
    final m = await app(t);
    await tapWay(t, 'Face to face');
    await exchange(t, await sender(t, passphrase: 'moon'));
    await heldStill(t);
    await t.tap(find.text('Cancel'));
    await later(t);
    expect(m.activity, isEmpty);
    await t.tap(find.text('Open with passphrase'));
    await later(t);
    for (final word in ['sun', 'moon']) {
      await t.enterText(find.byType(TextField), word);
      await t.tap(find.text('Open'));
      await later(t);
    }
    expect(m.activity.single.received.single.text, 'hello from the light');
    expect(find.text('Open with passphrase'), findsNothing);
    await t.pump(const Duration(seconds: 6));
  });

  testWidgets('closing the page right after the last code loses nothing', (t) async {
    final m = await app(t);
    await tapWay(t, 'Face to face');
    await exchange(t, await sender(t));
    await t.tap(find.byType(BackButton));
    await later(t);
    expect(m.activity.single.received.single.text, 'hello from the light');
  });

  testWidgets('scanning a face to face screen leads there', (t) async {
    await app(t);
    await tapWay(t, 'Scan a code');
    await show(t, (await sender(t)).next());
    await t.tap(find.text('Open face to face'));
    await later(t);
    expect(find.byType(FaceToFacePage), findsOneWidget);
  });
}

/// Lets real work, such as keys and files, and the pages come to an end.
Future<void> later(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// The time the codes stay up for the other camera, on the real clock.
Future<void> heldStill(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 3200)));
  await later(t);
}
