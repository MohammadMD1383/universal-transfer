import 'dart:convert';
import 'dart:io';

import 'package:transfer_core/transfer_core.dart';

/// Serves one of everything to `tools/browser_test.mjs`. Usage: web_host.dart <folder to share> <folder for uploads>
Future<void> main(List<String> a) async {
  final w = await WebShare.start([
    SendItem.text('سلام دنیا ✓ text'),
    SendItem.text('https://example.com/x?a=1&b=<2>'),
    SendItem.text(r'p<a>ss "w\rd"', kind: ItemKind.secret, title: 'Bank'),
    SendItem.text(const Login(site: 'mail', user: 'jim', password: 'hunter2').text, kind: ItemKind.login, title: 'mail'),
    SendItem.text(geoUri(35.6892, 51.389, 'Tehran')),
    for (final e in Directory(a[0]).listSync()) ...await SendItem.path(e.path),
  ], deviceName: 'Test <b>laptop</b>', uploads: Directory(a[1]), port: 0,
      allow: (from, files) async => files.every((f) => !f.name.startsWith('refuse')));
  w.events.where((e) => e.kind == 'received').listen((e) => print(jsonEncode({'got': e.item!.kind.isInline ? e.item!.text : e.text})));
  print(jsonEncode({'link': w.link('127.0.0.1'), 'typed': 'http://127.0.0.1:${w.port}/', 'pin': w.pin}));
}
