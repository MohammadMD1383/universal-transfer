import 'dart:typed_data';

/// Reed-Solomon over GF(256) that corrects unknown errors and known-bad
/// positions (erasures) together: 2 x errors + erasures <= parity bytes.
class ReedSolomon {
  ReedSolomon(this.parity) {
    _log.length; // fills both tables before first use
    var g = [1];
    for (var i = 0; i < parity; i++) {
      final n = List.filled(g.length + 1, 0);
      for (var j = 0; j < g.length; j++) {
        n[j] ^= g[j];
        n[j + 1] ^= _mul(g[j], _exp[i]);
      }
      g = n;
    }
    _gen = g;
  }
  final int parity;
  late final List<int> _gen;

  static final Uint8List _exp = Uint8List(512);
  static final Uint8List _log = () {
    final l = Uint8List(256);
    var x = 1;
    for (var i = 0; i < 255; i++) {
      _exp[i] = _exp[i + 255] = x;
      l[x] = i;
      x <<= 1;
      if (x & 256 != 0) x ^= 0x11d;
    }
    return l;
  }();
  static int _mul(int a, int b) => a == 0 || b == 0 ? 0 : _exp[_log[a] + _log[b]];
  static int _inv(int a) => _exp[255 - _log[a]];
  static int _pow(int e) => _exp[((e % 255) + 255) % 255];

  Uint8List encode(Uint8List data) {
    final out = Uint8List(data.length + parity)..setAll(0, data);
    for (var i = 0; i < data.length; i++) {
      final c = out[i];
      if (c == 0) continue;
      for (var j = 1; j < _gen.length; j++) {
        out[i + j] ^= _mul(_gen[j], c);
      }
    }
    return out..setAll(0, data);
  }

  /// Polynomials below are lowest degree first.
  static int _eval(List<int> p, int x) {
    var y = 0;
    for (var i = p.length - 1; i >= 0; i--) {
      y = _mul(y, x) ^ p[i];
    }
    return y;
  }

  static List<int> _polyMul(List<int> a, List<int> b) {
    final r = List.filled(a.length + b.length - 1, 0);
    for (var i = 0; i < a.length; i++) {
      for (var j = 0; j < b.length; j++) {
        r[i + j] ^= _mul(a[i], b[j]);
      }
    }
    return r;
  }

  List<int> _syndromes(Uint8List c) {
    final s = List.filled(parity, 0);
    for (var i = 0; i < parity; i++) {
      var y = 0;
      for (final b in c) {
        y = _mul(y, _exp[i]) ^ b;
      }
      s[i] = y;
    }
    return s;
  }

  /// Returns the data bytes, or null when there is too much damage.
  Uint8List? decode(Uint8List code, [List<int> erasures = const []]) {
    if (erasures.length > parity) return null;
    final c = Uint8List.fromList(code), n = c.length;
    final syn = _syndromes(c);
    if (syn.every((x) => x == 0)) return c.sublist(0, n - parity);
    var gamma = [1];
    for (final e in erasures) {
      gamma = _polyMul(gamma, [1, _pow(n - 1 - e)]);
    }
    // Berlekamp-Massey, started from the erasure locator.
    var lambda = [...gamma], b = [...gamma];
    var l = erasures.length;
    for (var r = erasures.length; r < parity; r++) {
      var d = 0;
      for (var j = 0; j < lambda.length && j <= r; j++) {
        d ^= _mul(lambda[j], syn[r - j]);
      }
      b = [0, ...b];
      if (d == 0) continue;
      final t = [...lambda];
      while (t.length < b.length) {
        t.add(0);
      }
      for (var j = 0; j < b.length; j++) {
        t[j] ^= _mul(d, b[j]);
      }
      if (2 * l <= r + erasures.length) {
        l = r + 1 + erasures.length - l;
        final di = _inv(d);
        b = [for (final x in lambda) _mul(x, di)];
      }
      lambda = t;
    }
    while (lambda.length > 1 && lambda.last == 0) {
      lambda.removeLast();
    }
    final deg = lambda.length - 1;
    final pos = <int>[];
    for (var i = 0; i < n; i++) {
      if (_eval(lambda, _pow(-(n - 1 - i))) == 0) pos.add(i);
    }
    if (pos.length != deg || deg == 0) return null;
    final omega = _polyMul(syn, lambda).take(parity).toList();
    for (final i in pos) {
      final xi = _pow(-(n - 1 - i));
      var den = 0;
      for (var j = 1; j < lambda.length; j += 2) {
        den ^= _mul(lambda[j], _pow(-(n - 1 - i) * (j - 1)));
      }
      if (den == 0) return null;
      c[i] ^= _mul(_mul(_pow(n - 1 - i), _eval(omega, xi)), _inv(den));
    }
    return _syndromes(c).every((x) => x == 0) ? c.sublist(0, n - parity) : null;
  }
}
