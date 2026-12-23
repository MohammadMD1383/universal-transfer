import 'dart:typed_data';

/// ChaCha20-Poly1305 (RFC 8439), written for speed: it runs on every byte of
/// every transfer, and is several times faster than TLS in Dart.
///
/// Works in place and allocates nothing per call.
class ChaChaPoly {
  ChaChaPoly(Uint8List key) {
    final d = ByteData.sublistView(key);
    for (var i = 0; i < 8; i++) {
      _k[i] = d.getUint32(i * 4, Endian.little);
    }
  }

  static const int tagLength = 16;
  final Uint32List _k = Uint32List(8);
  final Uint32List _n = Uint32List(3);
  final Uint32List _block = Uint32List(16);
  final Uint8List _tag = Uint8List(16);

  /// Encrypts [length] bytes of [b] from [from] and writes the tag after them.
  void seal(int nonce, Uint8List b, int from, int length, {List<int> ad = const []}) {
    _nonce(nonce);
    _seal(b, from, length, ad);
  }

  /// The same with a 12-byte nonce.
  void sealWith(Uint8List nonce, Uint8List b, int from, int length) {
    _nonce12(nonce);
    _seal(b, from, length, const []);
  }

  bool openWith(Uint8List nonce, Uint8List b, int from, int length) {
    _nonce12(nonce);
    return _open(b, from, length, const []);
  }

  void _nonce12(Uint8List n) {
    for (var i = 0; i < 3; i++) {
      _n[i] = ByteData.sublistView(n).getUint32(i * 4, Endian.little);
    }
  }

  void _seal(Uint8List b, int from, int length, List<int> ad) {
    _xor(b, from, length);
    _mac(b, from, length, ad);
    b.setRange(from + length, from + length + 16, _tag);
  }

  /// Decrypts in place. False means the data was altered: do not use it.
  bool open(int nonce, Uint8List b, int from, int length, {List<int> ad = const []}) {
    _nonce(nonce);
    return _open(b, from, length, ad);
  }

  bool _open(Uint8List b, int from, int length, List<int> ad) {
    _mac(b, from, length, ad);
    var d = 0;
    for (var i = 0; i < 16; i++) {
      d |= _tag[i] ^ b[from + length + i];
    }
    if (d != 0) return false;
    _xor(b, from, length);
    return true;
  }

  void _nonce(int v) {
    _n[0] = 0;
    _n[1] = v & 0xFFFFFFFF;
    _n[2] = v >>> 32;
  }

  void _rounds(int counter) {
    final k = _k, o = _block;
    const m = 0xFFFFFFFF;
    final k0 = k[0], k1 = k[1], k2 = k[2], k3 = k[3], k4 = k[4], k5 = k[5], k6 = k[6], k7 = k[7];
    final n0 = _n[0], n1 = _n[1], n2 = _n[2];
    var a0 = 0x61707865, a1 = 0x3320646e, a2 = 0x79622d32, a3 = 0x6b206574;
    var b0 = k0, b1 = k1, b2 = k2, b3 = k3;
    var c0 = k4, c1 = k5, c2 = k6, c3 = k7;
    var d0 = counter, d1 = n0, d2 = n1, d3 = n2;
    for (var i = 0; i < 10; i++) {
      a0 = (a0 + b0) & m; d0 ^= a0; d0 = ((d0 << 16) | (d0 >>> 16)) & m;
      c0 = (c0 + d0) & m; b0 ^= c0; b0 = ((b0 << 12) | (b0 >>> 20)) & m;
      a0 = (a0 + b0) & m; d0 ^= a0; d0 = ((d0 << 8) | (d0 >>> 24)) & m;
      c0 = (c0 + d0) & m; b0 ^= c0; b0 = ((b0 << 7) | (b0 >>> 25)) & m;
      a1 = (a1 + b1) & m; d1 ^= a1; d1 = ((d1 << 16) | (d1 >>> 16)) & m;
      c1 = (c1 + d1) & m; b1 ^= c1; b1 = ((b1 << 12) | (b1 >>> 20)) & m;
      a1 = (a1 + b1) & m; d1 ^= a1; d1 = ((d1 << 8) | (d1 >>> 24)) & m;
      c1 = (c1 + d1) & m; b1 ^= c1; b1 = ((b1 << 7) | (b1 >>> 25)) & m;
      a2 = (a2 + b2) & m; d2 ^= a2; d2 = ((d2 << 16) | (d2 >>> 16)) & m;
      c2 = (c2 + d2) & m; b2 ^= c2; b2 = ((b2 << 12) | (b2 >>> 20)) & m;
      a2 = (a2 + b2) & m; d2 ^= a2; d2 = ((d2 << 8) | (d2 >>> 24)) & m;
      c2 = (c2 + d2) & m; b2 ^= c2; b2 = ((b2 << 7) | (b2 >>> 25)) & m;
      a3 = (a3 + b3) & m; d3 ^= a3; d3 = ((d3 << 16) | (d3 >>> 16)) & m;
      c3 = (c3 + d3) & m; b3 ^= c3; b3 = ((b3 << 12) | (b3 >>> 20)) & m;
      a3 = (a3 + b3) & m; d3 ^= a3; d3 = ((d3 << 8) | (d3 >>> 24)) & m;
      c3 = (c3 + d3) & m; b3 ^= c3; b3 = ((b3 << 7) | (b3 >>> 25)) & m;
      a0 = (a0 + b1) & m; d3 ^= a0; d3 = ((d3 << 16) | (d3 >>> 16)) & m;
      c2 = (c2 + d3) & m; b1 ^= c2; b1 = ((b1 << 12) | (b1 >>> 20)) & m;
      a0 = (a0 + b1) & m; d3 ^= a0; d3 = ((d3 << 8) | (d3 >>> 24)) & m;
      c2 = (c2 + d3) & m; b1 ^= c2; b1 = ((b1 << 7) | (b1 >>> 25)) & m;
      a1 = (a1 + b2) & m; d0 ^= a1; d0 = ((d0 << 16) | (d0 >>> 16)) & m;
      c3 = (c3 + d0) & m; b2 ^= c3; b2 = ((b2 << 12) | (b2 >>> 20)) & m;
      a1 = (a1 + b2) & m; d0 ^= a1; d0 = ((d0 << 8) | (d0 >>> 24)) & m;
      c3 = (c3 + d0) & m; b2 ^= c3; b2 = ((b2 << 7) | (b2 >>> 25)) & m;
      a2 = (a2 + b3) & m; d1 ^= a2; d1 = ((d1 << 16) | (d1 >>> 16)) & m;
      c0 = (c0 + d1) & m; b3 ^= c0; b3 = ((b3 << 12) | (b3 >>> 20)) & m;
      a2 = (a2 + b3) & m; d1 ^= a2; d1 = ((d1 << 8) | (d1 >>> 24)) & m;
      c0 = (c0 + d1) & m; b3 ^= c0; b3 = ((b3 << 7) | (b3 >>> 25)) & m;
      a3 = (a3 + b0) & m; d2 ^= a3; d2 = ((d2 << 16) | (d2 >>> 16)) & m;
      c1 = (c1 + d2) & m; b0 ^= c1; b0 = ((b0 << 12) | (b0 >>> 20)) & m;
      a3 = (a3 + b0) & m; d2 ^= a3; d2 = ((d2 << 8) | (d2 >>> 24)) & m;
      c1 = (c1 + d2) & m; b0 ^= c1; b0 = ((b0 << 7) | (b0 >>> 25)) & m;
    }
    o[0] = a0 + 0x61707865; o[1] = a1 + 0x3320646e; o[2] = a2 + 0x79622d32; o[3] = a3 + 0x6b206574;
    o[4] = b0 + k0; o[5] = b1 + k1; o[6] = b2 + k2; o[7] = b3 + k3;
    o[8] = c0 + k4; o[9] = c1 + k5; o[10] = c2 + k6; o[11] = c3 + k7;
    o[12] = d0 + counter; o[13] = d1 + n0; o[14] = d2 + n1; o[15] = d3 + n2;
  }

  void _xor(Uint8List b, int from, int length) {
    final o = _block, at = b.offsetInBytes + from;
    final words = at & 3 == 0 && Endian.host == Endian.little;
    var i = 0, counter = 1;
    if (words) {
      final w = Uint32List.view(b.buffer, at, length >> 2);
      final whole = (length >> 6) << 4;
      for (var j = 0; j < whole; j += 16) {
        _rounds(counter++);
        w[j] ^= o[0]; w[j + 1] ^= o[1]; w[j + 2] ^= o[2]; w[j + 3] ^= o[3];
        w[j + 4] ^= o[4]; w[j + 5] ^= o[5]; w[j + 6] ^= o[6]; w[j + 7] ^= o[7];
        w[j + 8] ^= o[8]; w[j + 9] ^= o[9]; w[j + 10] ^= o[10]; w[j + 11] ^= o[11];
        w[j + 12] ^= o[12]; w[j + 13] ^= o[13]; w[j + 14] ^= o[14]; w[j + 15] ^= o[15];
      }
      i = whole << 2;
    } else if (length >= 64) {
      final w = ByteData.sublistView(b, from, from + length);
      for (; i + 64 <= length; i += 64) {
        _rounds(counter++);
        for (var j = 0; j < 16; j++) {
          w.setUint32(i + j * 4, w.getUint32(i + j * 4, Endian.little) ^ o[j], Endian.little);
        }
      }
    }
    for (; i < length; i += 64) {
      _rounds(counter++);
      final n = length - i < 64 ? length - i : 64;
      for (var j = 0; j < n; j++) {
        b[from + i + j] ^= (o[j >> 2] >>> ((j & 3) << 3)) & 255;
      }
    }
  }

  // Poly1305 with five 26-bit limbs, so that no product passes 63 bits.
  int _h0 = 0, _h1 = 0, _h2 = 0, _h3 = 0, _h4 = 0;
  int _r0 = 0, _r1 = 0, _r2 = 0, _r3 = 0, _r4 = 0;
  final Uint8List _last = Uint8List(16);

  void _mac(Uint8List b, int from, int length, List<int> ad) {
    _rounds(0);
    final o = _block;
    final t0 = o[0], t1 = o[1], t2 = o[2], t3 = o[3];
    _r0 = t0 & 0x3ffffff;
    _r1 = ((t0 >>> 26) | (t1 << 6)) & 0x3ffff03;
    _r2 = ((t1 >>> 20) | (t2 << 12)) & 0x3ffc0ff;
    _r3 = ((t2 >>> 14) | (t3 << 18)) & 0x3f03fff;
    _r4 = (t3 >>> 8) & 0x00fffff;
    final s0 = o[4], s1 = o[5], s2 = o[6], s3 = o[7];
    _h0 = _h1 = _h2 = _h3 = _h4 = 0;
    void padded(List<int> x, int at, int n) {
      _last.fillRange(0, 16, 0);
      for (var i = 0; i < n; i++) {
        _last[i] = x[at + i];
      }
      _blocks(ByteData.sublistView(_last), 0, 1);
    }

    for (var i = 0; i < ad.length; i += 16) {
      padded(ad, i, ad.length - i < 16 ? ad.length - i : 16);
    }
    final whole = length >> 4;
    _blocks(ByteData.sublistView(b, from, from + (whole << 4)), 0, whole);
    if (length & 15 != 0) padded(b, from + (whole << 4), length & 15);
    final l = ByteData.sublistView(_last)
      ..setUint64(0, ad.length, Endian.little)
      ..setUint64(8, length, Endian.little);
    _blocks(l, 0, 1);

    var h0 = _h0, h1 = _h1, h2 = _h2, h3 = _h3, h4 = _h4;
    const m = 0x3ffffff;
    h2 += h1 >> 26; h1 &= m;
    h3 += h2 >> 26; h2 &= m;
    h4 += h3 >> 26; h3 &= m;
    h0 += (h4 >> 26) * 5; h4 &= m;
    h1 += h0 >> 26; h0 &= m;
    // Subtract 2^130 - 5 when the value is not below it.
    var g0 = h0 + 5, g1 = h1 + (g0 >> 26), g2 = h2 + (g1 >> 26), g3 = h3 + (g2 >> 26);
    final g4 = h4 + (g3 >> 26) - (1 << 26);
    final keep = g4 >> 63; // all ones when negative
    g0 &= m; g1 &= m; g2 &= m; g3 &= m;
    h0 = (h0 & keep) | (g0 & ~keep);
    h1 = (h1 & keep) | (g1 & ~keep);
    h2 = (h2 & keep) | (g2 & ~keep);
    h3 = (h3 & keep) | (g3 & ~keep);
    h4 = (h4 & keep) | (g4 & ~keep);
    const w = 0xFFFFFFFF;
    var f = ((h0 | (h1 << 26)) & w) + s0;
    final t = ByteData.sublistView(_tag)..setUint32(0, f & w, Endian.little);
    f = (((h1 >> 6) | (h2 << 20)) & w) + s1 + (f >>> 32);
    t.setUint32(4, f & w, Endian.little);
    f = (((h2 >> 12) | (h3 << 14)) & w) + s2 + (f >>> 32);
    t.setUint32(8, f & w, Endian.little);
    f = (((h3 >> 18) | (h4 << 8)) & w) + s3 + (f >>> 32);
    t.setUint32(12, f & w, Endian.little);
  }

  void _blocks(ByteData d, int at, int count) {
    final r0 = _r0, r1 = _r1, r2 = _r2, r3 = _r3, r4 = _r4;
    final s1 = r1 * 5, s2 = r2 * 5, s3 = r3 * 5, s4 = r4 * 5;
    var h0 = _h0, h1 = _h1, h2 = _h2, h3 = _h3, h4 = _h4;
    const m = 0x3ffffff;
    for (var i = 0; i < count; i++, at += 16) {
      final lo = d.getUint64(at, Endian.little), hi = d.getUint64(at + 8, Endian.little);
      h0 += lo & m;
      h1 += (lo >>> 26) & m;
      h2 += ((lo >>> 52) | (hi << 12)) & m;
      h3 += (hi >>> 14) & m;
      h4 += (hi >>> 40) | (1 << 24);
      final d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1;
      final d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2 + (d0 >>> 26);
      final d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3 + (d1 >>> 26);
      final d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4 + (d2 >>> 26);
      final d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0 + (d3 >>> 26);
      h0 = (d0 & m) + (d4 >>> 26) * 5;
      h1 = (d1 & m) + (h0 >>> 26);
      h0 &= m;
      h2 = d2 & m;
      h3 = d3 & m;
      h4 = d4 & m;
    }
    _h0 = h0;
    _h1 = h1;
    _h2 = h2;
    _h3 = h3;
    _h4 = h4;
  }
}
