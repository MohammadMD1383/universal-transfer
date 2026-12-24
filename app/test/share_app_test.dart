/// "Share this app": easy to find, and its code leads to the real download.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_transfer/main.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/ui/code_page.dart';
import 'package:universal_transfer/ui/pair.dart';
import 'package:universal_transfer/ui/qr.dart';
import 'package:universal_transfer/ui/share_app_page.dart';

/// The code is drawn on another processor core, which needs real time.
Future<void> until(WidgetTester t, Finder f) async {
  for (var i = 0; i < 50 && f.evaluate().isEmpty; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump(const Duration(milliseconds: 50));
  }
  expect(f, findsOneWidget);
  await t.pump(const Duration(milliseconds: 600));
}

void main() {
  // The writer is shared by all tests, so it must not begin in the made-up
  // time of the first one.
  setUpAll(() => frameWriter.encode('x'));

  for (final (size, text) in [(const Size(400, 860), 1.0), (const Size(360, 720), 1.6), (const Size(1280, 800), 1.0)]) {
    testWidgets('opens from Send and from Settings at ${size.width.toInt()} px, text x$text', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      t.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final d = Directory.systemTemp.createTempSync('utshare');
      addTearDown(() => d.deleteSync(recursive: true));
      final m = AppModel(dataDir: d, saveDirOverride: d, network: false);
      await t.runAsync(() async {
        await t.pumpWidget(TransferApp(model: m));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));

      for (final tab in ['Send', 'Settings']) {
        await t.tap(find.text(tab).last);
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
        await t.scrollUntilVisible(find.byType(ShareAppTile), 200, scrollable: find.byType(Scrollable).first);
        await t.ensureVisible(find.byType(ShareAppTile));
        await t.pump();
        await t.tap(find.byType(ShareAppTile));
        await until(t, find.byType(QrGrid));
        await t.scrollUntilVisible(find.text('Copy link'), 200, scrollable: find.descendant(of: find.byType(ShareAppPage), matching: find.byType(Scrollable)).first);
        expect(t.takeException(), isNull, reason: tab);
        await t.tap(find.byType(BackButton));
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
      }
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a phone gives its own copy to whoever scans the code', (t) async {
    t.view.physicalSize = const Size(400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final d = Directory.systemTemp.createTempSync('utshare');
    addTearDown(() => d.deleteSync(recursive: true));
    final apk = File('${d.path}/base.apk')..writeAsBytesSync([1, 2, 3]);
    final m = AppModel(dataDir: d, saveDirOverride: d, network: false);
    await t.runAsync(() async {
      await t.pumpWidget(TransferApp(model: m));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await t.pumpWidget(MaterialApp(home: ShareAppPage(m, apk: apk.path)));
    await until(t, find.byType(QrGrid));
    expect(find.text('Send the app file'), findsOneWidget);
    await t.tap(find.text('Show a code'));
    await until(t, find.byType(CodePage));
    expect(find.byType(PairHere), findsNothing, reason: 'the other phone has no app to pair with');
    final sent = t.widget<CodePage>(find.byType(CodePage)).sending!;
    expect(sent.single.name, 'Universal Transfer.apk');
    expect(await t.runAsync(sent.single.readAll), [1, 2, 3]);
    await t.pumpWidget(const SizedBox());
  });

  test('the download has the name that the release gives it', () {
    final build = File('../.github/workflows/build.yml').readAsStringSync();
    expect(build, contains(r'universal-transfer-android-$abi.apk'));
    expect(build, contains('for abi in arm64-v8a '));
    expect(androidDownload, endsWith('/latest/download/universal-transfer-android-arm64-v8a.apk'));
  });
}
