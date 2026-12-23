import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'lan.dart';

/// Bonjour (multicast DNS service discovery, RFC 6762 and 6763) without help
/// from the system. Linux often has no Bonjour service that apps can use, and
/// Bonjour is the only way an iPhone lets itself be found.
class Mdns {
  Mdns({required this.type, required this.name, required this.host, required this.port, required this.txt,
      required this.onFound, this.advertise = true, this.mdnsPort = 5353});

  /// Such as `_utransfer._tcp`.
  final String type;
  final String name, host;
  final int port;
  final Map<String, String> txt;
  final bool advertise;
  final int mdnsPort;
  final void Function(Map<String, String> txt, int port, List<String> addresses) onFound;

  static final _v4 = InternetAddress('224.0.0.251'), _v6 = InternetAddress('ff02::fb');
  RawDatagramSocket? _s4, _s6;
  Timer? _timer;
  int _round = 0;
  final Set<String> _joined = {};
  final Map<String, (String host, int port)> _srv = {};
  final Map<String, Map<String, String>> _txt = {};
  final Map<String, Set<String>> _hosts = {};

  List<String> get _service => [...type.split('.'), 'local'];
  List<String> get _instance => [name, ..._service];
  List<String> get _target => [host, 'local'];

  Future<void> start() async {
    Future<RawDatagramSocket?> open(InternetAddress a) async {
      try {
        final s = await RawDatagramSocket.bind(a, mdnsPort, reuseAddress: true, reusePort: !Platform.isWindows, ttl: 255);
        s.multicastHops = 255;
        s.listen((e) {
          if (e != RawSocketEvent.read) return;
          for (Datagram? d; (d = s.receive()) != null;) {
            try {
              _packet(d!, s);
            } catch (_) {} // someone else's odd packet
          }
        }, onError: (_) {});
        return s;
      } catch (_) {
        return null;
      }
    }

    _s4 = await open(InternetAddress.anyIPv4);
    _s6 = await open(InternetAddress.anyIPv6);
    await _tick();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  Future<void> stop() async {
    _timer?.cancel();
    if (advertise) await _send(await _answer(0));
    _s4?.close();
    _s6?.close();
    _s4 = _s6 = null;
  }

  Future<void> _tick() async {
    final n = _round++;
    if (advertise && (n == 0 || n == 1 || n % 20 == 0)) await _send(await _answer(120));
    if (n == 0 || n == 1 || n % 4 == 0) await _send(_question([(_service, 12)]));
  }

  Future<void> _send(Uint8List b) async {
    for (final i in await linkInterfaces()) {
      for (final (s, group, want) in [(_s4, _v4, InternetAddressType.IPv4), (_s6, _v6, InternetAddressType.IPv6)]) {
        final own = i.addresses.where((a) => a.type == want).firstOrNull;
        if (s == null || own == null) continue;
        multicastOn(s, i, own, group, _joined);
        try {
          s.send(b, group, mdnsPort);
        } catch (_) {}
      }
    }
  }

  void _packet(Datagram d, RawDatagramSocket from) {
    final r = _Reader(d.data);
    final response = r.u16At(2) & 0x8000 != 0;
    final questions = r.u16At(4), records = r.u16At(6) + r.u16At(8) + r.u16At(10);
    r.at = 12;
    var asked = false;
    for (var i = 0; i < questions; i++) {
      final q = r.name();
      final kind = r.u16(), c = r.u16();
      if (c & 0x7FFF != 1) continue;
      bool same(List<String> x) => q.join('.').toLowerCase() == x.join('.').toLowerCase();
      if ((same(_service) && (kind == 12 || kind == 255)) || same(_instance) || same(_target)) asked = true;
    }
    if (!response) {
      if (!asked || !advertise) return;
      _answer(120).then((b) {
        _send(b);
        try {
          from.send(b, d.address, d.port); // for those who asked directly
        } catch (_) {}
      }).ignore();
      return;
    }
    final touched = <String>{};
    for (var i = 0; i < records; i++) {
      final n = r.name(), kind = r.u16();
      r.u16();
      final ttl = r.u32(), size = r.u16(), end = r.at + size;
      final key = n.join('.');
      switch (kind) {
        case 12 when key.toLowerCase() == _service.join('.').toLowerCase():
          final x = r.name().join('.');
          ttl == 0 ? _srv.remove(x) : touched.add(x);
        case 33 when _ours(key):
          r.at += 4;
          final p = r.u16();
          _srv[key] = (r.name().join('.'), p);
          touched.add(key);
        case 16 when _ours(key):
          final m = <String, String>{};
          while (r.at < end) {
            final t = utf8.decode(r.take(r.u8()), allowMalformed: true), eq = t.indexOf('=');
            if (eq > 0) m[t.substring(0, eq)] = t.substring(eq + 1);
          }
          _txt[key] = m;
          touched.add(key);
        case 1 when size == 4:
          (_hosts[key] ??= {}).add(r.take(4).join('.'));
        case 28 when size == 16:
          (_hosts[key] ??= {}).add(InternetAddress.fromRawAddress(r.take(16)).address);
      }
      r.at = end;
    }
    if (_srv.length > 300) _srv.clear();
    if (_hosts.length > 300) _hosts.clear();
    for (final x in touched) {
      final s = _srv[x], t = _txt[x];
      if (s == null || t == null) {
        _send(_question([(_split(x), 33), (_split(x), 16)])).ignore();
        continue;
      }
      // The packet came from an address that evidently works.
      final source = plainAddress(d.address);
      onFound(t, s.$2, {source, ...?_hosts[s.$1]}.toList());
    }
  }

  bool _ours(String key) => key.toLowerCase().endsWith('.${_service.join('.').toLowerCase()}');

  /// The instance name itself may contain dots.
  List<String> _split(String key) => [key.substring(0, key.length - _service.join('.').length - 1), ..._service];

  static Uint8List _question(List<(List<String>, int)> q) {
    final w = _Writer()..head(questions: q.length);
    for (final (n, k) in q) {
      w
        ..name(n)
        ..u16(k)
        ..u16(1);
    }
    return w.done();
  }

  Future<Uint8List> _answer(int ttl) async {
    final v4 = <Uint8List>{}, v6 = <Uint8List>{};
    for (final i in await linkInterfaces()) {
      for (final a in i.addresses) {
        (a.type == InternetAddressType.IPv4 ? v4 : v6).add(a.rawAddress);
      }
    }
    const flush = 0x8001;
    final w = _Writer()..head(answers: 3 + v4.length + v6.length);
    w.record(_service, 12, 1, ttl, (d) => d.name(_instance));
    w.record(_instance, 33, flush, ttl, (d) => d
      ..u16(0)
      ..u16(0)
      ..u16(port)
      ..name(_target));
    w.record(_instance, 16, flush, ttl, (d) {
      txt.forEach((k, v) {
        var b = utf8.encode('$k=$v');
        if (b.length > 255) b = b.sublist(0, 255);
        d
          ..u8(b.length)
          ..add(b);
      });
    });
    for (final a in v4) {
      w.record(_target, 1, flush, ttl, (d) => d.add(a));
    }
    for (final a in v6) {
      w.record(_target, 28, flush, ttl, (d) => d.add(a));
    }
    return w.done();
  }
}

class _Reader {
  _Reader(this.b);
  final Uint8List b;
  int at = 0;
  int u8() => b[at++];
  int u16At(int i) => b[i] << 8 | b[i + 1];
  int u16() => u16At((at += 2) - 2);
  int u32() => u16() << 16 | u16();
  Uint8List take(int n) => b.sublist(at, at += n);

  List<String> name() {
    final out = <String>[];
    var i = at, jumped = false, hops = 0;
    while (true) {
      final n = b[i++];
      if (n == 0) break;
      if (n & 0xC0 == 0xC0) {
        if (++hops > 30) throw const FormatException('Name loop');
        final to = (n & 0x3F) << 8 | b[i++];
        if (!jumped) at = i;
        jumped = true;
        i = to;
        continue;
      }
      out.add(utf8.decode(b.sublist(i, i += n), allowMalformed: true));
    }
    if (!jumped) at = i;
    return out;
  }
}

class _Writer {
  final BytesBuilder _b = BytesBuilder();
  void u8(int v) => _b.addByte(v & 255);
  void u16(int v) => _b.add([v >> 8 & 255, v & 255]);
  void add(List<int> x) => _b.add(x);
  void head({int questions = 0, int answers = 0}) {
    u16(0);
    u16(answers > 0 ? 0x8400 : 0);
    u16(questions);
    u16(answers);
    u16(0);
    u16(0);
  }

  void name(List<String> n) {
    for (final l in n) {
      var b = utf8.encode(l);
      if (b.length > 63) b = b.sublist(0, 63);
      u8(b.length);
      add(b);
    }
    u8(0);
  }

  void record(List<String> n, int kind, int cls, int ttl, void Function(_Writer) data) {
    name(n);
    u16(kind);
    u16(cls);
    u16(ttl >> 16);
    u16(ttl);
    final d = _Writer();
    data(d);
    final x = d.done();
    u16(x.length);
    add(x);
  }

  Uint8List done() => _b.toBytes();
}
