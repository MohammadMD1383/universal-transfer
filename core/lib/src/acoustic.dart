import 'dart:math';
import 'dart:typed_data';

import 'fountain.dart';
import 'reed_solomon.dart';
import 'util.dart';

const int kSampleRate = 48000;

/// How the sound link trades speed for reach.
///
/// Data rides on groups of 16 tones; each group plays one tone at a time, which
/// is four bits. Tones are [spacing] FFT bins apart, so small frequency shifts
/// still land on the right tone.
class SoundProfile {
  const SoundProfile._(this.name, this.baseHz, this.groups, this.window, this.guard, this.parity, this.packet);
  final String name;
  final double baseHz;
  final int groups, window, guard, parity, packet;
  static const spacing = 2;

  static const standard = SoundProfile._('Standard', 1500, 8, 2048, 1024, 40, 128);
  static const robust = SoundProfile._('Noisy room', 1500, 8, 4096, 2048, 64, 128);
  static const quiet = SoundProfile._('Near-silent', 17500, 4, 2048, 1024, 40, 96);
  static const all = [standard, robust, quiet];

  int get symbol => window + guard;
  int get blockSize => packet - parity - _head - 4;
  int get symbolsPerPacket => packet * 2 ~/ groups;
  int get packetSamples => _chirpLen + _gap + symbolsPerPacket * symbol + _gap;
  int bin(int group, int tone) =>
      (baseHz * window / kSampleRate).round() + (group * 16 + tone) * spacing;
  double get lowHz => baseHz;
  double get highHz => baseHz + groups * 16 * spacing * kSampleRate / window;
  double get bytesPerSecond => blockSize * kSampleRate / packetSamples;
}

const int _chirpLen = 4096;
const int _gap = 1024;
const int _head = 7; // session 2, length 3, sequence 2
const int soundMaxBytes = 64 * 1024;

/// The lowest volume offered. Below it, ordinary room noise drowns the tones.
const double kMinSoundVolume = .2;

/// How far to turn the samples down for a [volume] from 0 to 1. Squared,
/// because half the amplitude hardly sounds quieter.
double soundGain(double volume) {
  final v = volume.clamp(kMinSoundVolume, 1.0);
  return v * v;
}

Float64List _chirp(SoundProfile p) {
  final c = Float64List(_chirpLen);
  for (var i = 0; i < _chirpLen; i++) {
    final t = i / kSampleRate, d = _chirpLen / kSampleRate;
    final ph = 2 * pi * (p.lowHz * t + (p.highHz - p.lowHz) * t * t / (2 * d));
    final edge = min(1.0, min(i, _chirpLen - 1 - i) / 256);
    c[i] = sin(ph) * edge;
  }
  return c;
}

class SoundSender {
  SoundSender(Uint8List data, this.profile) : _e = FountainEncoder(data, profile.blockSize) {
    if (data.length > soundMaxBytes) throw ArgumentError('Too large for sound');
  }
  final SoundProfile profile;
  final FountainEncoder _e;
  final int _session = randomBytes(2).buffer.asByteData().getUint16(0);
  late final ReedSolomon _rs = ReedSolomon(profile.parity);
  late final Float64List _c = _chirp(profile);

  /// Packets needed when nothing is lost.
  int get packets => _e.k;
  Duration get duration =>
      Duration(milliseconds: packets * profile.packetSamples * 1000 ~/ kSampleRate);

  /// The audio of packet [seq]. Packets past [packets] are repair packets, so
  /// playing on simply fills whatever the listener missed.
  Float64List packet(int seq) {
    final p = profile;
    final body = Uint8List(p.packet - p.parity);
    ByteData.sublistView(body)
      ..setUint16(0, _session)
      ..setUint8(2, _e.data.length >> 16)
      ..setUint16(3, _e.data.length & 0xFFFF)
      ..setUint16(5, seq);
    body.setAll(_head, _e.symbol(seq));
    ByteData.sublistView(body)
        .setUint32(body.length - 4, crc32(Uint8List.sublistView(body, 0, body.length - 4)));
    final code = _rs.encode(body);
    final out = Float64List(p.packetSamples);
    for (var i = 0; i < _chirpLen; i++) {
      out[i] = _c[i] * 0.8;
    }
    var o = _chirpLen + _gap, nib = 0;
    for (var s = 0; s < p.symbolsPerPacket; s++) {
      for (var g = 0; g < p.groups; g++, nib++) {
        final v = nib.isEven ? code[nib >> 1] >> 4 : code[nib >> 1] & 15;
        final w = 2 * pi * p.bin(g, v) / p.window;
        final ph = 2.399963 * g * g; // spreads the peaks of the tones
        for (var i = 0; i < p.symbol; i++) {
          out[o + i] += sin(w * i + ph);
        }
      }
      for (var i = 0; i < p.symbol; i++) {
        final edge = min(1.0, min(i, p.symbol - 1 - i) / 192);
        out[o + i] *= edge * 0.9 / (p.groups * 0.62);
      }
      o += p.symbol;
    }
    for (var i = 0; i < out.length; i++) {
      out[i] = out[i].clamp(-1.0, 1.0);
    }
    return out;
  }

  static Uint8List pcm16(Float64List s) {
    final d = ByteData(s.length * 2);
    for (var i = 0; i < s.length; i++) {
      d.setInt16(i * 2, (s[i] * 32767).round(), Endian.little);
    }
    return d.buffer.asUint8List();
  }

  Uint8List wav(int from, int count, {double volume = 0.9}) {
    final b = BytesBuilder(copy: false);
    for (var i = from; i < from + count; i++) {
      final s = packet(i);
      for (var j = 0; j < s.length; j++) {
        s[j] *= volume;
      }
      b.add(pcm16(s));
    }
    final body = b.toBytes();
    final h = ByteData(44);
    void tag(int o, String t) {
      for (var i = 0; i < 4; i++) {
        h.setUint8(o + i, t.codeUnitAt(i));
      }
    }

    tag(0, 'RIFF');
    h.setUint32(4, 36 + body.length, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    h.setUint32(16, 16, Endian.little);
    h.setUint16(20, 1, Endian.little);
    h.setUint16(22, 1, Endian.little);
    h.setUint32(24, kSampleRate, Endian.little);
    h.setUint32(28, kSampleRate * 2, Endian.little);
    h.setUint16(32, 2, Endian.little);
    h.setUint16(34, 16, Endian.little);
    tag(36, 'data');
    h.setUint32(40, body.length, Endian.little);
    return concat([h.buffer.asUint8List(), body]);
  }
}

/// Listens for one profile. Feed it microphone samples; [result] is set once
/// everything has arrived.
class SoundReceiver {
  SoundReceiver(this.profile) {
    final c = _chirp(profile);
    _cr = Float64List(_n);
    _ci = Float64List(_n);
    _cr.setAll(0, c);
    _fft.run(_cr, _ci);
    _energy = c.fold(0.0, (a, b) => a + b * b);
  }

  final SoundProfile profile;
  static const _n = 16384;
  static final _fft = Fft(_n);
  late final _sym = Fft(profile.window);
  late final _rs = ReedSolomon(profile.parity);
  late final Float64List _cr, _ci;
  late final double _energy;

  final Float64List _buf = Float64List(1 << 20);
  int _len = 0, _scan = 0;
  int? _session;
  FountainDecoder? _d;
  Uint8List? result;
  int heard = 0, damaged = 0;
  double level = 0;
  double get progress => _d == null ? 0 : _d!.rank / _d!.k;

  void addPcm16(Uint8List b) {
    final d = ByteData.sublistView(b);
    final f = Float64List(b.length >> 1);
    for (var i = 0; i < f.length; i++) {
      f[i] = d.getInt16(i * 2, Endian.little) / 32768;
    }
    add(f);
  }

  void add(Float64List s) {
    var e = 0.0;
    for (var o = 0; o < s.length;) {
      final k = min(s.length - o, _buf.length - _len);
      for (var i = 0; i < k; i++) {
        final x = s[o + i];
        _buf[_len + i] = x;
        e += x * x;
      }
      _len += k;
      o += k;
      _run();
    }
    if (s.isNotEmpty) level = sqrt(e / s.length);
  }

  void _drop(int n) {
    _buf.setRange(0, _len - n, _buf, n);
    _len -= n;
    _scan -= n;
  }

  void _run() {
    final p = profile;
    while (result == null) {
      if (_len - _scan < _n) break;
      final hit = _find(_scan);
      if (hit == null) {
        _scan += _n - _chirpLen;
        if (_scan > _buf.length ~/ 2) _drop(_scan);
        continue;
      }
      if (hit + p.packetSamples > _len) {
        // Wait for the rest, scanning again from just before this chirp.
        if (hit > 64) _drop(hit - 64);
        _scan = 0;
        break;
      }
      if (_decode(hit)) {
        _scan = hit + p.packetSamples - _gap;
      } else {
        damaged++;
        _scan = hit + _chirpLen;
      }
    }
    if (_len == _buf.length) _drop(_len ~/ 2);
    if (_scan < 0) _scan = 0;
  }

  /// Position of the best chirp in the next window, by matched filter.
  int? _find(int o) {
    final re = Float64List(_n), im = Float64List(_n);
    re.setRange(0, _n, _buf, o);
    _fft.run(re, im);
    for (var i = 0; i < _n; i++) {
      final a = re[i], b = im[i];
      re[i] = a * _cr[i] + b * _ci[i];
      im[i] = -(b * _cr[i] - a * _ci[i]); // conjugate, for the inverse
    }
    _fft.run(re, im);
    var e = 0.0;
    for (var i = 0; i < _chirpLen; i++) {
      e += _buf[o + i] * _buf[o + i];
    }
    var best = 0.0;
    int? at;
    for (var i = 0; i < _n - _chirpLen; i++) {
      final c = (re[i] / _n).abs() / sqrt(e * _energy + 1e-9);
      if (c > best) {
        best = c;
        at = i;
      }
      final x = _buf[o + i], y = _buf[o + i + _chirpLen];
      e = max(0, e + y * y - x * x);
    }
    return best > 0.16 ? o + at! : null;
  }

  bool _decode(int at) {
    final p = profile;
    final code = Uint8List(p.packet);
    final doubt = Float64List(p.packet);
    final re = Float64List(p.window), im = Float64List(p.window);
    var nib = 0;
    for (var s = 0; s < p.symbolsPerPacket; s++) {
      // The guard comes first, so echoes of the previous tone have died away.
      final o = at + _chirpLen + _gap + s * p.symbol + p.guard * 3 ~/ 4;
      for (var i = 0; i < p.window; i++) {
        re[i] = _buf[o + i] * (0.5 - 0.5 * cos(2 * pi * i / p.window));
        im[i] = 0;
      }
      _sym.run(re, im);
      for (var g = 0; g < p.groups; g++, nib++) {
        var best = -1.0, second = 0.0, v = 0;
        for (var t = 0; t < 16; t++) {
          final b = p.bin(g, t);
          final m = re[b] * re[b] + im[b] * im[b];
          if (m > best) {
            second = max(best, 0);
            best = m;
            v = t;
          } else if (m > second) {
            second = m;
          }
        }
        code[nib >> 1] |= nib.isEven ? v << 4 : v;
        final q = best <= 0 ? 1.0 : second / best;
        doubt[nib >> 1] = max(doubt[nib >> 1], q);
      }
    }
    final order = List.generate(p.packet, (i) => i)
      ..sort((a, b) => doubt[b].compareTo(doubt[a]));
    for (final cut in [0, p.parity ~/ 4, p.parity ~/ 2, p.parity * 3 ~/ 4, p.parity - 2]) {
      final body = _rs.decode(code, order.take(cut).toList());
      if (body == null) continue;
      final n = body.length - 4;
      final v = ByteData.sublistView(body);
      if (v.getUint32(n) != crc32(Uint8List.sublistView(body, 0, n))) continue;
      final ses = v.getUint16(0), len = v.getUint8(2) << 16 | v.getUint16(3);
      if (len == 0 || len > soundMaxBytes) return false;
      if (ses != _session) {
        _session = ses;
        _d = FountainDecoder(len, p.blockSize);
        heard = 0;
      }
      heard++;
      _d!.add(v.getUint16(5), Uint8List.fromList(body.sublist(_head, n)));
      if (_d!.done) result = _d!.result();
      return true;
    }
    return false;
  }
}

/// In-place radix-2 FFT.
class Fft {
  Fft(this.n) {
    _cos = Float64List(n ~/ 2);
    _sin = Float64List(n ~/ 2);
    for (var i = 0; i < n ~/ 2; i++) {
      _cos[i] = cos(2 * pi * i / n);
      _sin[i] = -sin(2 * pi * i / n);
    }
  }
  final int n;
  late final Float64List _cos, _sin;

  void run(Float64List re, Float64List im) {
    for (var i = 1, j = 0; i < n; i++) {
      var bit = n >> 1;
      for (; j & bit != 0; bit >>= 1) {
        j ^= bit;
      }
      j ^= bit;
      if (i < j) {
        final a = re[i], b = im[i];
        re[i] = re[j];
        im[i] = im[j];
        re[j] = a;
        im[j] = b;
      }
    }
    for (var len = 2; len <= n; len <<= 1) {
      final h = len >> 1, step = n ~/ len;
      for (var i = 0; i < n; i += len) {
        for (var k = 0, t = 0; k < h; k++, t += step) {
          final a = i + k, b = a + h;
          final x = re[b] * _cos[t] - im[b] * _sin[t];
          final y = re[b] * _sin[t] + im[b] * _cos[t];
          re[b] = re[a] - x;
          im[b] = im[a] - y;
          re[a] += x;
          im[a] += y;
        }
      }
    }
  }
}
