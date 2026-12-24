import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_transfer/main.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/platform.dart';
import 'package:universal_transfer/ui/permissions_page.dart';
import 'package:universal_transfer/ui/shell.dart';

/// Stands in for the system: what is allowed, and what the person answers.
class FakeSystem {
  FakeSystem(this.state, {this.answers = const {}});
  final Map<String, String> state, answers;
  final List<String> asked = [];
  int settings = 0;

  Future<Object?> call(MethodCall c) async {
    switch (c.method) {
      case 'permissions':
        return [for (final e in state.entries) {'id': e.key, 'state': e.value}];
      case 'askPermission':
        final id = (c.arguments as Map)['id'] as String;
        asked.add(id);
        final a = answers[id] ?? 'allowed';
        // Android only tells this once, right after the question.
        state[id] = a == 'settings' ? 'ask' : a;
        return a;
      case 'permissionSettings':
        settings++;
    }
    return null;
  }
}

const _all = ['nearby', 'notifications', 'camera', 'microphone', 'contacts', 'location'];

void main() {
  const channel = MethodChannel('universal_transfer/native');
  late Directory dir;
  setUp(() {
    Native.pretend = true;
    dir = Directory.systemTemp.createTempSync('utperm');
  });
  tearDown(() => Native.pretend = false);

  Map<String, dynamic> saved() => jsonDecode(File('${dir.path}/settings.json').readAsStringSync()) as Map<String, dynamic>;

  Future<void> open(WidgetTester t, FakeSystem s) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, s.call);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    await t.runAsync(() async {
      await t.pumpWidget(TransferApp(key: UniqueKey(), model: AppModel(dataDir: dir, saveDirOverride: dir, network: false)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    await t.pump(const Duration(seconds: 1));
  }

  /// Lets files be written and pages change.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('the first start explains and asks for each, then never again', (t) async {
    final s = FakeSystem({for (final p in _all) p: 'ask', 'camera': 'allowed'});
    await open(t, s);
    expect(find.byType(PermissionsPage), findsOneWidget);
    expect(find.textContaining('Receives by sound'), findsOneWidget);
    expect(s.asked, isEmpty, reason: 'nothing is asked before it is explained');
    expect(saved()['introduced'], false);
    await t.tap(find.widgetWithText(FilledButton, 'Allow all'));
    await settle(t);
    expect(s.asked, [for (final p in _all) if (p != 'camera') p]);
    expect(find.byType(Shell), findsOneWidget);
    expect(saved()['introduced'], true);

    s.state['camera'] = 'ask';
    await open(t, s);
    expect(find.byType(Shell), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a no is accepted, and one that is final leads to the settings', (t) async {
    final s = FakeSystem({for (final p in _all) p: 'ask'}, answers: {'camera': 'ask', 'contacts': 'settings'});
    await open(t, s);
    await t.tap(find.widgetWithText(FilledButton, 'Allow all'));
    await settle(t);
    expect(s.asked, _all, reason: 'a no does not end the round, and nothing is asked twice');
    expect(find.byType(PermissionsPage), findsOneWidget, reason: 'shows what is still missing');
    // Coming back to the app looks again, which must not forget the final no.
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t);
    expect(find.widgetWithText(TextButton, 'Allow'), findsOneWidget);
    await t.ensureVisible(find.text('Settings'));
    await t.tap(find.text('Settings'));
    expect(s.settings, 1);
    await t.tap(find.text('Continue'));
    await settle(t);
    expect(find.byType(Shell), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('"Not now" asks nothing', (t) async {
    final s = FakeSystem({for (final p in _all) p: 'ask'});
    await open(t, s);
    await t.tap(find.text('Not now'));
    await settle(t);
    expect(s.asked, isEmpty);
    expect(find.byType(Shell), findsOneWidget);
    expect(saved()['introduced'], true);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('nothing is shown when everything is allowed already', (t) async {
    await open(t, FakeSystem({for (final p in _all) p: 'allowed'}));
    expect(find.byType(Shell), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final size in [const Size(320, 568), const Size(1280, 800)]) {
    testWidgets('fits ${size.width.toInt()} px with large text', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      t.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await open(t, FakeSystem({'locationNearby': 'ask', 'storage': 'allowed', for (final p in _all) p: 'ask'}));
      expect(find.byType(PermissionsPage), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}
