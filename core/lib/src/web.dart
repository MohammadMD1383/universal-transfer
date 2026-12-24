import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'chacha.dart';
import 'items.dart';
import 'noise.dart' show KeyPairBytes;
import 'util.dart';
import 'web_page.dart';

/// Serves items to a device that does not have the app, and takes files back.
///
/// Browsers refuse self-signed certificates, so this is plain HTTP on the local
/// link. The long random path keeps others out, and text and passwords are
/// additionally encrypted: with a key that only the QR code carries, or, when
/// the address was typed, with one the page and this device agree on.
class WebShare {
  WebShare._(this._server, this.items, this.deviceName, this.uploads, this.allow);

  final HttpServer _server;
  final List<SendItem> items;
  final String deviceName;

  /// Where files sent back are stored. Null turns sending back off.
  final Directory? uploads;

  /// Asked before anything sent back is stored.
  final Future<bool> Function(String from, List<WebFile> files)? allow;
  final Set<String> _granted = {};
  bool _asking = false;
  final List<Uint8List> _agreed = [];
  final String _token = hex(randomBytes(12));
  final Uint8List _key = randomBytes(32);

  /// For people who type the address instead of scanning.
  final String pin = (ByteData.sublistView(randomBytes(4)).getUint32(0) % 1000000)
      .toString()
      .padLeft(6, '0');
  int _wrongPins = 0;

  final StreamController<WebEvent> _events = StreamController.broadcast();
  Stream<WebEvent> get events => _events.stream;
  int get port => _server.port;
  String get keyText => base64Url.encode(_key).replaceAll('=', '');
  String base(String host) => 'http://$host:$port/$_token/';
  String link(String host) => '${base(host)}#k=$keyText';

  static Future<WebShare> start(
    List<SendItem> items, {
    required String deviceName,
    Directory? uploads,
    Future<bool> Function(String from, List<WebFile> files)? allow,
    int port = 47880,
  }) async {
    HttpServer s;
    try {
      s = await HttpServer.bind(InternetAddress.anyIPv4, port);
    } on SocketException {
      s = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    s.serverHeader = null;
    final w = WebShare._(s, items, deviceName, uploads, allow);
    s.listen((r) => w._handle(r).catchError((Object _) async {
      try {
        r.response.statusCode = 500;
        await r.response.close();
      } catch (_) {}
    }), onError: (_) {});
    return w;
  }

  Future<void> stop() async {
    await _server.close(force: true);
    await _events.close();
  }

  void _emit(WebEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  Future<void> _handle(HttpRequest q) async {
    final r = q.response;
    r.headers
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('Cache-Control', 'no-store')
      ..set(
        'Content-Security-Policy',
        "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
            "img-src 'self' blob:; media-src 'self'; connect-src 'self'; form-action 'self'; "
            "base-uri 'none'; frame-ancestors 'none'",
      );
    Future<void> end(int code, [String text = '']) async {
      r.statusCode = code;
      r.headers.contentType = ContentType.html;
      r.write(text);
      await r.close();
    }

    final seg = q.uri.pathSegments;
    if (seg.isEmpty || seg.first.isEmpty) {
      if (q.method == 'POST') {
        final body = await utf8.decodeStream(q.take(16));
        if (_wrongPins >= 10) return end(429, pinPage(deviceName, 'Too many tries. Scan the QR code instead.'));
        if (body == 'pin=$pin') {
          return r.redirect(Uri.parse('/$_token/'), status: 303);
        }
        _wrongPins++;
        return end(403, pinPage(deviceName, 'That code is not right.'));
      }
      return end(200, pinPage(deviceName));
    }
    if (!bytesEqual(utf8.encode(seg.first), utf8.encode(_token))) {
      return end(404, 'Not found');
    }
    final what = seg.length > 1 ? seg[1] : '';
    switch ((q.method, what)) {
      case ('GET', ''):
        _emit(WebEvent.opened(q.connectionInfo?.remoteAddress.address ?? ''));
        return end(200, sharePage(deviceName, await _model(), uploads != null));
      case ('GET' || 'HEAD', 'f') when seg.length > 2:
        final i = int.tryParse(seg[2]) ?? -1;
        if (i < 0 || i >= items.length || items[i].kind.isInline || items[i].kind == ItemKind.folder) {
          return end(404, 'Not found');
        }
        return _file(q, items[i]);
      case ('GET', 'all.zip'):
        return _zip(r);
      case ('POST', 'key'):
        final b = await _small(q, 32);
        if (b == null || b.length != 32) return end(400);
        final mine = await KeyPairBytes.generate();
        final k = webKey(await mine.dh(b));
        if (_agreed.length >= 50) _agreed.removeAt(0);
        _agreed.add(k);
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode({'p': base64.encode(mine.public), 'd': await _texts(k)}));
        return r.close();
      case ('POST', 'ask') when uploads != null:
        return _ask(q, end);
      case ('PUT', 'up') when uploads != null:
        if (!_may(q)) return end(403);
        return _upload(q);
      case ('POST', 'text') when uploads != null:
        if (!_may(q)) return end(403);
        final sealed = await _small(q, 1 << 20);
        if (sealed == null) return end(413);
        final t = _open(sealed);
        if (t == null) return end(400);
        final text = utf8.decode(t, allowMalformed: true);
        _emit(WebEvent.received(ReceivedItem(kindForText(text), 'text', t.length, bytes: t)));
        return end(204);
    }
    return end(404, 'Not found');
  }

  static Future<Uint8List?> _small(HttpRequest q, int max) async {
    final b = BytesBuilder();
    await for (final c in q) {
      b.add(c);
      if (b.length > max) return null;
    }
    return b.toBytes();
  }

  bool _may(HttpRequest q) => allow == null || _granted.contains(q.uri.queryParameters['g']);

  Future<void> _ask(HttpRequest q, Future<void> Function(int, [String]) end) async {
    final b = await _small(q, 1 << 18);
    if (b == null) return end(413);
    final files = [
      for (final f in jsonDecode(utf8.decode(b)) as List)
        (name: safeRelativePath('${(f as Map)['n']}'), size: (f['s'] as num).toInt()),
    ];
    if (allow == null) return end(200, '');
    if (_asking) return end(409); // one question at a time
    _asking = true;
    try {
      if (!await allow!(q.connectionInfo?.remoteAddress.address ?? '', files)) return await end(403);
    } finally {
      _asking = false;
    }
    final g = hex(randomBytes(12));
    _granted.add(g);
    await end(200, g);
  }

  Future<List<Map<String, Object>>> _model() async => [
    for (final (i, it) in items.indexed)
      if (it.kind != ItemKind.folder && !it.kind.isInline)
        {'i': i, 'k': it.kind.name, 'n': it.name, 's': formatBytes(it.size)},
    ...await _texts(_key),
  ];

  Future<List<Map<String, Object>>> _texts(Uint8List key) async => [
    for (final (i, it) in items.indexed)
      if (it.kind.isInline)
        {'i': i, 'k': it.kind.name, 'n': it.name, 'c': base64.encode(_seal(key, await it.readAll()))},
  ];

  /// Turns the shared secret into a key with the one primitive that the page
  /// has anyway.
  static Uint8List webKey(Uint8List shared) {
    final b = Uint8List(48);
    // An empty keystream block: encrypting zeros gives the stream itself.
    ChaChaPoly(shared).seal(0, b, 0, 32);
    return Uint8List.sublistView(b, 0, 32);
  }

  static Uint8List _seal(Uint8List key, Uint8List b) {
    final n = randomBytes(12), out = Uint8List(12 + b.length + 16);
    out
      ..setAll(0, n)
      ..setAll(12, b);
    ChaChaPoly(key).sealWith(n, out, 12, b.length);
    return out;
  }

  Uint8List? _open(Uint8List d) {
    if (d.length < 28) return null;
    for (final k in [_key, ..._agreed.reversed]) {
      final b = Uint8List.fromList(Uint8List.sublistView(d, 12));
      if (ChaChaPoly(k).openWith(Uint8List.sublistView(d, 0, 12), b, 0, b.length - 16)) {
        return Uint8List.sublistView(b, 0, b.length - 16);
      }
    }
    return null;
  }

  static String _disposition(String name) {
    final base = p.posix.basename(name);
    final ascii = base.replaceAll(RegExp(r'[^ -~]|["\\%]'), '_');
    return 'attachment; filename="$ascii"; '
        "filename*=UTF-8''${Uri.encodeComponent(base).replaceAll("'", '%27')}";
  }

  Future<void> _file(HttpRequest q, SendItem it) async {
    final r = q.response;
    var from = 0, to = it.size;
    final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(q.headers.value('range') ?? '');
    if (m != null) {
      from = int.parse(m[1]!);
      if (m[2]!.isNotEmpty) to = int.parse(m[2]!) + 1;
      if (to > it.size) to = it.size;
      if (from >= to) {
        r.statusCode = 416;
        r.headers.set('Content-Range', 'bytes */${it.size}');
        return r.close();
      }
      r.statusCode = 206;
      r.headers.set('Content-Range', 'bytes $from-${to - 1}/${it.size}');
    }
    r.headers
      ..set('Accept-Ranges', 'bytes')
      // With its own type, a phone offers to install the app once it is there.
      ..set('Content-Type', isApk(it.name) ? 'application/vnd.android.package-archive' : 'application/octet-stream')
      ..set('Content-Disposition', _disposition(it.name))
      ..contentLength = to - from;
    if (q.method == 'HEAD') return r.close();
    await r.addStream(_limit(it.open(from), to - from));
    await r.close();
    if (to == it.size) _emit(WebEvent.sent(it.name));
  }

  static Stream<List<int>> _limit(Stream<List<int>> s, int n) async* {
    await for (final c in s) {
      if (c.length >= n) {
        yield c.sublist(0, n);
        return;
      }
      n -= c.length;
      yield c;
    }
  }

  /// Streams a stored (uncompressed) ZIP64 archive, so size is no limit and
  /// nothing is written to disk first.
  Future<void> _zip(HttpResponse r) async {
    r.headers
      ..set('Content-Type', 'application/zip')
      ..set('Content-Disposition', 'attachment; filename="transfer.zip"');
    await r.addStream(zipStream(items.where((i) => !i.kind.isInline).toList()));
    await r.close();
    _emit(WebEvent.sent('transfer.zip'));
  }

  Future<void> _upload(HttpRequest q) async {
    final name = safeRelativePath(q.uri.queryParameters['name'] ?? 'file');
    final dir = uploads!;
    var target = p.join(dir.path, name);
    late File tmp;
    // Two uploads of the same name can run side by side.
    for (var n = 1; ; n++) {
      tmp = File('$target.part');
      if (await FileSystemEntity.type(target) == FileSystemEntityType.notFound) {
        try {
          await tmp.create(recursive: true, exclusive: true);
          break;
        } on PathExistsException {
          // Somebody else is writing it. Take the next number.
        }
      }
      target = p.join(dir.path, p.dirname(name), '${p.basenameWithoutExtension(name)} ($n)${p.extension(name)}');
    }
    final sink = tmp.openWrite();
    var n = 0;
    try {
      await sink.addStream(q.map((c) {
        n += c.length;
        _emit(WebEvent.progress(name, n, q.contentLength));
        return c;
      }));
      await sink.close();
      if (q.contentLength >= 0 && n != q.contentLength) throw const HttpException('cut off');
      await tmp.rename(target);
    } catch (_) {
      await sink.close().catchError((_) {});
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
    _emit(WebEvent.received(ReceivedItem(kindForFile(name), name, n, path: target)));
    q.response.statusCode = 204;
    await q.response.close();
  }
}

typedef WebFile = ({String name, int size});

class WebEvent {
  WebEvent.opened(this.text) : kind = 'opened', item = null, done = 0, total = 0;
  WebEvent.sent(this.text) : kind = 'sent', item = null, done = 0, total = 0;
  WebEvent.progress(this.text, this.done, this.total) : kind = 'progress', item = null;
  WebEvent.received(ReceivedItem this.item)
    : kind = 'received', text = item.name, done = 0, total = 0;
  final String kind;
  final String text;
  final ReceivedItem? item;
  final int done, total;
}

Stream<List<int>> zipStream(List<SendItem> items) async* {
  Uint8List le(List<(int, int)> f) {
    final b = BytesBuilder();
    for (final (v, n) in f) {
      for (var i = 0; i < n; i++) {
        b.addByte((v >>> (8 * i)) & 255);
      }
    }
    return b.toBytes();
  }

  var off = 0;
  final central = BytesBuilder();
  final used = <String>{};
  for (final it in items) {
    final dir = it.kind == ItemKind.folder;
    var n = safeRelativePath(it.name);
    for (var k = 1; !used.add(n); k++) {
      n = safeRelativePath('${p.withoutExtension(it.name)} ($k)${p.extension(it.name)}');
    }
    final name = utf8.encode(dir ? '$n/' : n);
    final t = it.modified ?? DateTime.now();
    final time = t.hour << 11 | t.minute << 5 | t.second ~/ 2;
    final date = (t.year < 1980 ? 0 : t.year - 1980) << 9 | t.month << 5 | t.day;
    final start = off;
    // Sizes follow the data (flag bit 3) with ZIP64 fields.
    final head = concat([
      le([(0x04034b50, 4), (45, 2), (dir ? 0x800 : 0x808, 2), (0, 2), (time, 2), (date, 2), (0, 4),
        (dir ? 0 : 0xFFFFFFFF, 4), (dir ? 0 : 0xFFFFFFFF, 4), (name.length, 2), (dir ? 0 : 20, 2)]),
      name,
      if (!dir) le([(1, 2), (16, 2), (0, 8), (0, 8)]),
    ]);
    yield head;
    off += head.length;
    var crc = 0, size = 0;
    if (!dir) {
      final c = Crc32Stream();
      await for (final d in it.open(0)) {
        c.add(d);
        size += d.length;
        yield d;
      }
      crc = c.value;
      off += size;
      final tail = le([(0x08074b50, 4), (crc, 4), (size, 8), (size, 8)]);
      yield tail;
      off += tail.length;
    }
    central.add(concat([
      le([(0x02014b50, 4), (45, 2), (45, 2), (dir ? 0x800 : 0x808, 2), (0, 2), (time, 2), (date, 2),
        (crc, 4), (0xFFFFFFFF, 4), (0xFFFFFFFF, 4), (name.length, 2), (28, 2), (0, 2), (0, 2), (0, 2),
        (dir ? 16 : 0, 4), (0xFFFFFFFF, 4)]),
      name,
      le([(1, 2), (24, 2), (size, 8), (size, 8), (start, 8)]),
    ]));
  }
  final cd = central.toBytes();
  yield cd;
  final count = items.length;
  yield le([
    (0x06064b50, 4), (44, 8), (45, 2), (45, 2), (0, 4), (0, 4), (count, 8), (count, 8), (cd.length, 8), (off, 8),
    (0x07064b50, 4), (0, 4), (off + cd.length, 8), (1, 4),
    (0x06054b50, 4), (0, 2), (0, 2), (0xFFFF, 2), (0xFFFF, 2), (0xFFFFFFFF, 4), (0xFFFFFFFF, 4), (0, 2),
  ]);
}
