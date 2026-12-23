/// Which bytes of a file have arrived: sorted ranges that never touch.
class Ranges {
  Ranges([List<int> flat = const []]) {
    if (flat.length.isOdd) throw const FormatException('Bad ranges');
    for (var i = 0; i < flat.length; i += 2) {
      add(flat[i], flat[i + 1]);
    }
  }

  final List<int> _r = [];
  bool get isEmpty => _r.isEmpty;

  /// Start, end, start, end, and so on.
  List<int> toList() => List.of(_r);

  int get covered {
    var n = 0;
    for (var i = 0; i < _r.length; i += 2) {
      n += _r[i + 1] - _r[i];
    }
    return n;
  }

  void add(int from, int to) {
    if (from < 0 || to < from) throw const FormatException('Bad range');
    if (from == to) return;
    var i = 0;
    while (i < _r.length && _r[i + 1] < from) {
      i += 2;
    }
    var j = i;
    while (j < _r.length && _r[j] <= to) {
      if (_r[j] < from) from = _r[j];
      if (_r[j + 1] > to) to = _r[j + 1];
      j += 2;
    }
    _r.replaceRange(i, j, [from, to]);
  }

  /// What [size] bytes still lack.
  Ranges missing(int size) {
    final out = Ranges();
    var at = 0;
    for (var i = 0; i < _r.length && at < size; i += 2) {
      if (_r[i] > at) out.add(at, _r[i] < size ? _r[i] : size);
      at = _r[i + 1];
    }
    if (at < size) out.add(at, size);
    return out;
  }
}
