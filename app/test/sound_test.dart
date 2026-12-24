import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/model.dart';
import 'package:universal_transfer/sound.dart';
import 'package:universal_transfer/ui/sound_page.dart';

/// Stands in for the system's player and notes what it is told to play.
class Speaker {
  /// The plugin starts once for all players. Begun inside a test, it would
  /// belong to that test's clock and never answer the next one.
  static Future<void> prepare() async {
    final b = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    b.setMockStreamHandler(const EventChannel('xyz.luan/audioplayers.global/events'), MockStreamHandler.inline(onListen: (_, _) {}));
    b.setMockMethodCallHandler(const MethodChannel('xyz.luan/audioplayers.global'), (_) async => 1);
    await AudioPlayer.global.ensureInitialized();
  }

  Speaker(this.t, this.dir) {
    canPlaySound = true;
    final b = t.binding.defaultBinaryMessenger;
    void mock(String name, Future<Object?>? Function(MethodCall) f) {
      b.setMockMethodCallHandler(MethodChannel(name), f);
      addTearDown(() => b.setMockMethodCallHandler(MethodChannel(name), null));
    }

    mock('plugins.flutter.io/path_provider', (_) async => dir.path);
    mock('xyz.luan/audioplayers', (c) async {
      final id = (c.arguments as Map)['playerId'] as String;
      switch (c.method) {
        case 'create':
          b.setMockStreamHandler(EventChannel('xyz.luan/audioplayers/events/$id'),
              MockStreamHandler.inline(onListen: (_, s) {
                _events[id] = s;
              }));
        case 'setVolume':
          volume = (c.arguments as Map)['volume'] as double;
        case 'setSourceUrl':
          played.add((c.arguments as Map)['url'] as String);
          last = id;
          scheduleMicrotask(() => broken
              ? _events[id]!.error(code: 'AndroidAudioError', message: 'Failed to set source. See: https://github.com/x')
              : _events[id]!.success({'event': 'audio.onPrepared', 'value': true}));
      }
      return c.method.startsWith('get') ? null : 1;
    });
    addTearDown(() => canPlaySound = null);
  }
  final WidgetTester t;
  final Directory dir;
  final _events = <String, MockStreamHandlerEventSink>{};
  final played = <String>[];
  late String last;
  double? volume;
  bool broken = false;

  void finish() => _events[last]!.success({'event': 'audio.onComplete'});
}

void main() {
  setUpAll(Speaker.prepare);

  Future<Speaker> open(WidgetTester t) async {
    t.view.physicalSize = const Size(400, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final d = Directory.systemTemp.createTempSync('utsound');
    addTearDown(() => d.deleteSync(recursive: true));
    final s = Speaker(t, d);
    final m = AppModel(dataDir: d, saveDirOverride: d, network: false)..tray.add(SendItem.text('hello'));
    await t.pumpWidget(MaterialApp(home: SoundSendPage(m)));
    return s;
  }

  // Sound is worked out in another isolate, so real time has to pass.
  Future<void> settle(WidgetTester t, [bool Function()? until]) async {
    for (var i = 0; i < (until == null ? 10 : 200) && !(until?.call() ?? false); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
  }

  testWidgets('stopping and playing in the other kind leaves one sound running', (t) async {
    final s = await open(t);
    await t.tap(find.text('Play'));
    await settle(t, () => s.played.length == 1);
    await t.tap(find.text('Stop'));
    await settle(t);
    await t.tap(find.text('Near-silent'));
    await t.pump();
    await t.tap(find.text('Play'));
    await settle(t, () => s.played.length == 2);
    expect(s.played, hasLength(2));
    s.finish();
    await settle(t, () => s.played.length == 3);
    await settle(t);
    expect(s.played, hasLength(3), reason: 'the stopped sound must not go on beside the new one');
    await t.tap(find.text('Stop'));
    await settle(t);
    expect(find.textContaining('Sound could not be played'), findsNothing);
    expect(s.dir.listSync().where((f) => f.path.endsWith('.wav')), isEmpty);
    await t.pumpWidget(const SizedBox());
    await settle(t);
  });

  testWidgets('the volume changes a running sound, is remembered, and leaves near-silent alone', (t) async {
    final s = await open(t);
    final m = t.widget<SoundSendPage>(find.byType(SoundSendPage)).m;
    await t.runAsync(m.start);
    await t.tap(find.text('Play'));
    await settle(t, () => s.played.length == 1);
    expect(s.volume, 1);
    // In real time, because saving starts another program on Linux.
    await t.runAsync(() => t.drag(find.byType(Slider), const Offset(-400, 0)));
    await settle(t);
    expect(find.text('20%'), findsOneWidget);
    expect(s.volume, closeTo(.04, 1e-9), reason: 'heard at once');
    s.finish();
    await settle(t, () => s.played.length == 2);
    expect(s.volume, closeTo(.04, 1e-9), reason: 'and in the next round');
    await t.tap(find.text('Stop'));
    await settle(t);

    await settle(t, () => File('${s.dir.path}/settings.json').readAsStringSync().contains('"soundVolume":0.2'));
    final later = AppModel(dataDir: s.dir, saveDirOverride: s.dir, network: false);
    await t.runAsync(later.start);
    expect(later.soundVolume, closeTo(.2, 1e-9));

    await t.tap(find.text('Near-silent'));
    await t.pumpAndSettle();
    await t.tap(find.text('Play'));
    await settle(t, () => s.played.length == 3);
    expect(s.volume, 1);
    await t.tap(find.text('Stop'));
    await settle(t);
    await t.pumpWidget(const SizedBox());
    await settle(t);
  });

  testWidgets('a player that fails is told in plain words', (t) async {
    final s = await open(t);
    s.broken = true;
    await t.tap(find.text('Play'));
    await settle(t, () => find.textContaining('Sound could not be played').evaluate().isNotEmpty);
    expect(find.textContaining('Sound could not be played'), findsOneWidget);
    expect(find.textContaining('github'), findsNothing);
    expect(find.text('Play'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t);
  });
}
