/// The moving parts: that they end, keep out of the way, and stand still when
/// asked to.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/main.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/ui/lane.dart';
import 'package:universal_transfer/ui/motion.dart';
import 'package:universal_transfer/ui/nearby.dart';

Device near(String id, String name) => Device(id, name, 'linux', net: Peer(id, name, 'linux', 1, ['10.0.0.2']));

void main() {
  late Directory d;
  setUp(() => d = Directory.systemTemp.createTempSync('utmotion'));
  tearDown(() => d.deleteSync(recursive: true));

  Future<AppModel> app(WidgetTester t, {String settings = '{}', Size size = const Size(400, 860)}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    File('${d.path}/settings.json').writeAsStringSync(settings);
    final m = AppModel(dataDir: d, saveDirOverride: d, network: false);
    await t.runAsync(() async {
      await t.pumpWidget(TransferApp(model: m));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    return m;
  }

  testWidgets('a removed row folds away and is gone, the others keep their state', (t) async {
    Widget list(List<String> l) => MaterialApp(
          home: Scaffold(
            body: MotionItems(
              items: l,
              item: (_, x, _) => TextField(key: ValueKey('f$x'), decoration: InputDecoration(labelText: x)),
              builder: (_, rows) => ListView(children: rows),
            ),
          ),
        );
    await t.pumpWidget(list(['a', 'b', 'c']));
    await t.enterText(find.byKey(const ValueKey('fc')), 'typed');
    await t.pumpWidget(list(['a', 'c', 'd']));
    await t.pump(const Duration(milliseconds: 60));
    expect(find.text('b'), findsOneWidget, reason: 'still folding');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    expect(find.text('b'), findsNothing);
    expect(find.text('d'), findsOneWidget);
    expect(find.text('typed'), findsOneWidget);
    // Removed and back again before it had gone.
    await t.pumpWidget(list(['c', 'd']));
    await t.pump(const Duration(milliseconds: 60));
    await t.pumpWidget(list(['a', 'c', 'd']));
    await t.pump(const Duration(milliseconds: 800));
    expect(find.text('a'), findsOneWidget);
  });

  testWidgets('tapping a device with nothing chosen says what to do, and sends nothing', (t) async {
    final m = await app(t);
    m.devices = [near('1', 'Laptop')];
    m.clearTray();
    await t.pump(const Duration(milliseconds: 600));
    await t.tap(find.text('Laptop'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Choose what to send first'), findsOneWidget);
    expect(m.activity, isEmpty);
    await t.pump(const Duration(seconds: 6));
  });

  testWidgets('devices never sit on top of each other, and many become a list', (t) async {
    final m = await app(t);
    for (final n in [1, 2, 3, 4, 6]) {
      m.devices = [for (var i = 0; i < n; i++) near('$i', 'Device number $i')];
      m.clearTray();
      await t.pump(const Duration(milliseconds: 50));
      await t.pump(const Duration(milliseconds: 800));
      expect(t.takeException(), isNull);
      final at = [for (var i = 0; i < n; i++) t.getRect(find.text('Device number $i'))];
      for (var i = 0; i < n; i++) {
        for (var j = 0; j < i; j++) {
          expect(at[i].overlaps(at[j]), false, reason: '$i and $j of $n');
        }
      }
    }
    m.devices = [for (var i = 0; i < 12; i++) near('$i', 'Device number $i')];
    m.clearTray();
    await t.pump(const Duration(milliseconds: 800));
    expect(find.descendant(of: find.byType(Nearby), matching: find.byType(ListTile)), findsAtLeast(12));
    expect(t.takeException(), isNull);
  });

  for (final still in [false, true]) {
    testWidgets('a transfer from start to end${still ? ', without animations' : ''}', (t) async {
      final m = await app(t, settings: '{"still":$still}');
      final a = Activity('Laptop', sending: true, via: 'Wi-Fi', outgoing: [SendItem.text('x')]);
      m.activity.add(a);
      m.clearTray();
      await t.tap(find.text('Activity').last);
      await t.pump(const Duration(milliseconds: 500));
      a.set(TransferState.waiting, 'Waiting');
      await t.pump(const Duration(milliseconds: 500));
      a.onProgress(TransferProgress(100)..done = 40);
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('40%'), findsOneWidget);
      expect(find.byType(Lane), findsOneWidget);
      a.set(TransferState.done, 'Sent');
      await t.pump();
      expect(find.text('Sent'), findsOneWidget, reason: 'the words never wait for the picture');
      // Everything comes to rest, and the picture makes room.
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(find.byType(Lane), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('without animations every page stands still at once', (t) async {
    final m = await app(t, settings: '{"still":true}');
    m.devices = [near('1', 'Laptop')];
    m.add([SendItem.text('hello')]);
    for (final tab in ['Receive', 'Activity', 'Settings', 'Send']) {
      await t.tap(find.text(tab).last);
      // Gives up, and fails, on anything that keeps moving.
      await t.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 3));
    }
  });

  testWidgets('light, dark and stillness are remembered', (t) async {
    final m = await app(t);
    await t.runAsync(() => m.update(shade: Shade.dark, still: true));
    await t.pumpAndSettle();
    expect(Theme.of(t.element(find.byType(Nearby))).brightness, Brightness.dark);
    expect(File('${d.path}/settings.json').readAsStringSync(), allOf(contains('"shade":"dark"'), contains('"still":true')));
  });
}
