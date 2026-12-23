import 'dart:math' show max, min;
import 'dart:typed_data';

/// Splits data into K blocks and makes an endless stream of symbols from them.
/// Any slightly more than K distinct symbols rebuild the data, so missed or
/// blurred frames never have to be asked for again.
///
/// Symbols 0..K-1 are the plain blocks. Later ones XOR a random few, chosen
/// from the symbol number alone so both sides agree.
class FountainEncoder {
  FountainEncoder(this.data, this.blockSize) : k = blockCount(data.length, blockSize);
  final Uint8List data;
  final int blockSize;
  final int k;
  static int blockCount(int len, int block) => max(1, (len + block - 1) ~/ block);

  Uint8List symbol(int seq) {
    final out = Uint8List(blockSize);
    for (final b in members(seq, k)) {
      final o = b * blockSize;
      final n = min(blockSize, data.length - o);
      for (var i = 0; i < n; i++) {
        out[i] ^= data[o + i];
      }
    }
    return out;
  }

  static List<int> members(int seq, int k) {
    if (seq < k) return [seq];
    var s = (seq * 0x9E3779B1 + k * 0x85EBCA6B) & 0xFFFFFFFF;
    int next() {
      s = (s + 0x6D2B79F5) & 0xFFFFFFFF;
      var t = s;
      t = ((t ^ (t >>> 15)) * (t | 1)) & 0xFFFFFFFF;
      t ^= (t + ((t ^ (t >>> 7)) * (t | 61) & 0xFFFFFFFF)) & 0xFFFFFFFF;
      return (t ^ (t >>> 14)) & 0xFFFFFFFF;
    }

    // Half of all blocks on average: whatever was missed, almost every new
    // symbol helps, so about K + 2 good frames are enough at any loss rate.
    final r = <int>[];
    for (var i = 0; i < k; i += 32) {
      final bits = next();
      for (var j = 0; j < 32 && i + j < k; j++) {
        if (bits & (1 << j) != 0) r.add(i + j);
      }
    }
    return r.isEmpty ? [next() % k] : r;
  }
}

/// Rebuilds the data by elimination as symbols arrive, in any order.
class FountainDecoder {
  FountainDecoder(this.length, this.blockSize)
    : k = FountainEncoder.blockCount(length, blockSize) {
    _words = (k + 63) >> 6;
    _rows = List.filled(k, null);
  }
  final int length;
  final int blockSize;
  final int k;
  late final int _words;
  late final List<(Uint64List, Uint8List)?> _rows;
  int rank = 0;
  final Set<int> _seen = {};
  bool get done => rank == k;

  bool add(int seq, Uint8List symbol) {
    if (done || symbol.length != blockSize || !_seen.add(seq)) return false;
    final v = Uint64List(_words);
    for (final b in FountainEncoder.members(seq, k)) {
      v[b >> 6] ^= 1 << (b & 63);
    }
    final d = Uint8List.fromList(symbol);
    for (var c = 0; c < k; c++) {
      if (v[c >> 6] == 0) {
        c |= 63;
        continue;
      }
      if (v[c >> 6] & (1 << (c & 63)) == 0) continue;
      final row = _rows[c];
      if (row == null) {
        _rows[c] = (v, d);
        rank++;
        return true;
      }
      _xorRow(v, row.$1);
      _xor(d, row.$2);
    }
    return false;
  }

  static void _xorRow(Uint64List a, Uint64List b) {
    for (var i = 0; i < a.length; i++) {
      a[i] ^= b[i];
    }
  }

  static void _xor(Uint8List a, Uint8List b) {
    final n = a.length >> 3;
    final x = Uint64List.view(a.buffer, 0, n), y = Uint64List.view(b.buffer, 0, n);
    for (var i = 0; i < n; i++) {
      x[i] ^= y[i];
    }
    for (var i = n << 3; i < a.length; i++) {
      a[i] ^= b[i];
    }
  }

  Uint8List result() {
    if (!done) throw StateError('Not complete');
    for (var c = k - 1; c >= 0; c--) {
      final (v, d) = _rows[c]!;
      for (var j = c + 1; j < k; j++) {
        if (v[j >> 6] & (1 << (j & 63)) != 0) _xor(d, _rows[j]!.$2);
      }
    }
    final out = Uint8List(k * blockSize);
    for (var c = 0; c < k; c++) {
      out.setAll(c * blockSize, _rows[c]!.$2);
    }
    return Uint8List.sublistView(out, 0, length);
  }
}
