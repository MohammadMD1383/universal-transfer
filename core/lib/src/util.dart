import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

final Random _rng = Random.secure();

Uint8List randomBytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _rng.nextInt(256)));

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List unhex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

bool bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

Uint8List concat(List<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.toBytes();
}

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    t[n] = c;
  }
  return t;
}();

int crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// Streaming XXH64. Fast enough to checksum files at network speed; tampering
/// is prevented separately by the encrypted channel.
class XxHash64 {
  static const int _p1 = 0x9E3779B185EBCA87;
  static const int _p2 = 0xC2B2AE3D27D4EB4F;
  static const int _p3 = 0x165667B19E3779F9;
  static const int _p4 = 0x85EBCA77C2B2AE63;
  static const int _p5 = 0x27D4EB2F165667C5;

  int _a = _p1 + _p2, _b = _p2, _c = 0, _d = -_p1;
  int _total = 0;
  final Uint8List _buf = Uint8List(32);
  int _n = 0;

  static int _rotl(int x, int r) => (x << r) | (x >>> (64 - r));
  static int _round(int acc, int v) => _rotl(acc + v * _p2, 31) * _p1;

  void _stripe(ByteData d, int o) {
    _a = _round(_a, d.getUint64(o, Endian.little));
    _b = _round(_b, d.getUint64(o + 8, Endian.little));
    _c = _round(_c, d.getUint64(o + 16, Endian.little));
    _d = _round(_d, d.getUint64(o + 24, Endian.little));
  }

  void add(Uint8List data) {
    _total += data.length;
    var i = 0;
    if (_n > 0) {
      while (_n < 32 && i < data.length) {
        _buf[_n++] = data[i++];
      }
      if (_n < 32) return;
      _stripe(ByteData.sublistView(_buf), 0);
      _n = 0;
    }
    final d = ByteData.sublistView(data);
    for (; i + 32 <= data.length; i += 32) {
      _stripe(d, i);
    }
    while (i < data.length) {
      _buf[_n++] = data[i++];
    }
  }

  int digest() {
    int h;
    if (_total >= 32) {
      h = _rotl(_a, 1) + _rotl(_b, 7) + _rotl(_c, 12) + _rotl(_d, 18);
      for (final v in [_a, _b, _c, _d]) {
        h = (h ^ _round(0, v)) * _p1 + _p4;
      }
    } else {
      h = _p5;
    }
    h += _total;
    final d = ByteData.sublistView(_buf);
    var i = 0;
    for (; i + 8 <= _n; i += 8) {
      h = _rotl(h ^ _round(0, d.getUint64(i, Endian.little)), 27) * _p1 + _p4;
    }
    if (i + 4 <= _n) {
      h = _rotl(h ^ (d.getUint32(i, Endian.little) * _p1), 23) * _p2 + _p3;
      i += 4;
    }
    for (; i < _n; i++) {
      h = _rotl(h ^ (_buf[i] * _p5), 11) * _p1;
    }
    h = (h ^ (h >>> 33)) * _p2;
    h = (h ^ (h >>> 29)) * _p3;
    return h ^ (h >>> 32);
  }

  String hexDigest() {
    final b = ByteData(8)..setUint64(0, digest());
    return hex(b.buffer.asUint8List());
  }

  static String of(Uint8List data) => (XxHash64()..add(data)).hexDigest();
}

/// Turns an untrusted relative path into a safe one: no traversal, no absolute
/// paths, and no names that Windows cannot store.
String safeRelativePath(String raw) {
  final parts = <String>[];
  for (var p in raw.replaceAll('\\', '/').split('/')) {
    p = p.replaceAll(RegExp(r'[\x00-\x1f\x7f<>:"|?*\u202a-\u202e\u2066-\u2069]'), '_');
    p = p.replaceAll(RegExp(r'[. ]+$'), '').trimLeft().replaceAll(RegExp(r'[. ]+$'), '');
    if (p.isEmpty) continue; // also drops '.' and '..'
    if (RegExp(
      r'^(con|prn|aux|nul|com\d|lpt\d)(\..*)?$',
      caseSensitive: false,
    ).hasMatch(p)) {
      p = '_$p';
    }
    parts.add(_fitName(p));
  }
  return parts.isEmpty ? 'file' : parts.join('/');
}

/// File systems count bytes, not letters: 255 of them, and a Persian letter
/// takes two. Leaves room for a number behind the name.
String _fitName(String s) {
  const most = 200;
  if (utf8.encode(s).length <= most) return s;
  final dot = s.lastIndexOf('.');
  final ext = dot > 0 && utf8.encode(s.substring(dot)).length <= 16 ? s.substring(dot) : '';
  final out = StringBuffer();
  var left = most - utf8.encode(ext).length;
  for (final r in s.substring(0, s.length - ext.length).runes) {
    final c = String.fromCharCode(r);
    if ((left -= utf8.encode(c).length) < 0) break;
    out.write(c);
  }
  return '${out.toString().replaceAll(RegExp(r'[. ]+$'), '')}$ext';
}

String formatBytes(num n) {
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  var i = 0;
  while (n >= 1000 && i < 4) {
    n /= 1000;
    i++;
  }
  return '${i == 0 || n >= 100 ? n.round() : n.toStringAsFixed(1)} ${u[i]}';
}

/// Streaming CRC-32.
class Crc32Stream {
  int _c = 0xFFFFFFFF;
  void add(List<int> d) {
    var c = _c;
    final t = _crcTable;
    for (var i = 0; i < d.length; i++) {
      c = t[(c ^ d[i]) & 0xFF] ^ (c >>> 8);
    }
    _c = c;
  }

  int get value => _c ^ 0xFFFFFFFF;
}
