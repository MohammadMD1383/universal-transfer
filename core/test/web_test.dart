import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

void main() {
  test('browser page in a real browser: opens a password with and without the scanned key', () async {
    final chrome = ['chromium', 'google-chrome', 'chrome', 'chromium-browser']
        .where((n) => Process.runSync('which', [n]).exitCode == 0)
        .firstOrNull;
    if (chrome == null) return markTestSkipped('no Chrome here');
    final w = await WebShare.start([
      SendItem.text('سلام ✓ long enough to fill more than one block of the cipher, which is 64 bytes', title: 'text'),
      SendItem.text('https://example.com/x'),
    ], deviceName: 'Me', port: 0);
    for (final u in [w.link('127.0.0.1'), w.base('127.0.0.1')]) {
      final r = await Process.run(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu', '--virtual-time-budget=4000', '--dump-dom', u],
          stdoutEncoding: utf8);
      expect(r.stdout, contains('سلام ✓ long enough'), reason: u);
      expect(r.stdout, contains('href="https://example.com/x"'));
    }
    await w.stop();
  });

  test('an Android app is served as one, with how to install it', () async {
    final tmp = Directory.systemTemp.createTempSync('utapk');
    final f = File(p.join(tmp.path, 'base.apk'))..writeAsBytesSync([1, 2, 3]);
    final w = await WebShare.start([await SendItem.file(f, name: 'Universal Transfer.apk'), await SendItem.file(f, name: 'x.bin')],
        deviceName: 'Me', port: 0);
    final c = HttpClient();
    Future<HttpClientResponse> get(String path) async => (await c.getUrl(Uri.parse('${w.base('127.0.0.1')}$path'))).close();
    expect('allow installing'.allMatches(await utf8.decodeStream(await get(''))), hasLength(1));
    final r = await get('f/0');
    expect(r.headers.contentType?.mimeType, 'application/vnd.android.package-archive');
    expect(r.headers.value('content-disposition'), contains('Universal Transfer.apk'));
    expect(await r.expand((b) => b).toList(), [1, 2, 3]);
    final other = await get('f/1');
    expect(other.headers.contentType?.mimeType, 'application/octet-stream');
    await other.drain<void>();
    c.close();
    await w.stop();
    tmp.deleteSync(recursive: true);
  });

  test('browser share: token, PIN, ranges, zip, upload', () async {
    final tmp = Directory.systemTemp.createTempSync('utw');
    final f = File(p.join(tmp.path, 'گزارش "1".bin'))..writeAsBytesSync(List.generate(100000, (i) => i % 251));
    final d = Directory(p.join(tmp.path, 'dir', 'sub'))..createSync(recursive: true);
    File(p.join(d.path, 'a.txt')).writeAsStringSync('hello');
    final up = Directory(p.join(tmp.path, 'up'))..createSync();
    final w = await WebShare.start([
      SendItem.text('top secret', kind: ItemKind.secret, title: 'Mail'),
      await SendItem.file(f),
      ...await SendItem.folder(Directory(p.join(tmp.path, 'dir'))),
    ], deviceName: '<b>Me</b>', uploads: up, port: 0, allow: (from, l) async => l.first.name == 'x.txt');
    final c = HttpClient();
    Future<(int, Uint8List, HttpHeaders)> get(String u, {Map<String, String> h = const {}, String m = 'GET', List<int>? body}) async {
      final q = await c.openUrl(m, Uri.parse(u));
      q.followRedirects = false;
      h.forEach(q.headers.set);
      if (body != null) q.add(body);
      final r = await q.close();
      final b = BytesBuilder();
      await r.forEach(b.add);
      return (r.statusCode, b.toBytes(), r.headers);
    }

    final base = w.base('127.0.0.1');
    final page = utf8.decode((await get(base)).$2);
    expect(page.contains('top secret'), false);
    expect(page.contains('<b>Me</b>'), false);
    expect((await get('http://127.0.0.1:${w.port}/wrong/')).$1, 404);
    final root = 'http://127.0.0.1:${w.port}/';
    expect((await get(root, m: 'POST', body: utf8.encode('pin=${w.pin == '000000' ? '111111' : '000000'}'))).$1, 403);
    expect((await get(root, m: 'POST', body: utf8.encode('pin=${w.pin}'))).$1, 303);
    final r = await get('${base}f/1', h: {'range': 'bytes=99990-'});
    expect(r.$1, 206);
    expect(r.$2, f.readAsBytesSync().sublist(99990));
    expect((await get('${base}f/0')).$1, 404, reason: 'secrets are never served in the clear');
    final z = File(p.join(tmp.path, 'o.zip'))..writeAsBytesSync((await get('${base}all.zip')).$2);
    final t = await Process.run('python3', ['-c', 'import zipfile,sys;z=zipfile.ZipFile(sys.argv[1]);assert z.testzip() is None;print(sorted(z.namelist()));print(z.read("dir/sub/a.txt"))', z.path]);
    expect(t.stdout, contains('dir/sub/a.txt'), reason: '${t.stderr}');
    // Nothing is stored before the person here has agreed.
    expect((await get('${base}up?name=x.txt', m: 'PUT', body: [1, 2, 3])).$1, 403);
    expect((await get('${base}ask', m: 'POST', body: utf8.encode('[{"n":"virus.exe","s":9}]'))).$1, 403);
    final g = utf8.decode((await get('${base}ask', m: 'POST', body: utf8.encode('[{"n":"x.txt","s":3}]'))).$2);
    expect((await get('${base}up?g=$g&name=..%2F..%2Fx.txt', m: 'PUT', body: [1, 2, 3])).$1, 204);
    expect(File(p.join(up.path, 'x.txt')).readAsBytesSync(), [1, 2, 3]);
    for (var i = 0; i < 12; i++) {
      await get(root, m: 'POST', body: utf8.encode('pin=abcdef'));
    }
    expect((await get(root, m: 'POST', body: utf8.encode('pin=${w.pin}'))).$1, 429);
    c.close();
    await w.stop();
    tmp.deleteSync(recursive: true);
  });
}
