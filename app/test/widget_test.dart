import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/main.dart';
import 'package:universal_transfer/model.dart';

void main() {
  for (final size in [const Size(360, 720), const Size(1280, 800)]) {
    testWidgets('every tab lays out at ${size.width.toInt()} px, also with large text', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      t.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final d = Directory.systemTemp.createTempSync('utapp');
      final m = AppModel(dataDir: d, saveDirOverride: d, network: false);
      await t.runAsync(() async {
        await t.pumpWidget(TransferApp(model: m));
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await t.pump();
      m.add([SendItem.text('hello'), SendItem.text('x', kind: ItemKind.secret, title: 'A very long title ' * 5)]);
      m.peers = [Peer('1', 'Laptop with quite a long device name indeed', 'linux', 1, ['10.0.0.2'])];
      m.activity.add(Activity('Phone', sending: false, via: 'Wi-Fi')
        ..received = [ReceivedItem(ItemKind.link, 'link', 5, bytes: utf8.encode('https://a.b')), ReceivedItem(ItemKind.file, 'a' * 90, 5, path: '/x')]
        ..set(TransferState.done, 'Received'));
      m.update(codes: true);
      await t.pump();
      for (final tab in ['Receive', 'Activity', 'Settings', 'Send']) {
        await t.tap(find.text(tab).last);
        await t.pump(const Duration(milliseconds: 400));
        expect(t.takeException(), isNull, reason: tab);
      }
      await t.pumpWidget(const SizedBox());
    });
  }
}
