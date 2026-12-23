import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'channel.dart';
import 'lanes.dart';
import 'noise.dart';
import 'util.dart';

const int kTransferPort = 47800;
const int kDiscoveryPort = 47801;
final InternetAddress kMulticastGroup = InternetAddress('239.77.84.1');

/// Accepts connections from other devices that have the app. Encryption starts
/// with the first message, in [SecureSession].
class LanServer {
  LanServer._(this._server);
  final ServerSocket _server;
  int get port => _server.port;

  static Future<LanServer> bind(void Function(ByteChannel) onChannel, {int port = kTransferPort}) async {
    ServerSocket srv;
    try {
      srv = await bindAny(port, ServerSocket.bind);
    } on SocketException {
      srv = await bindAny(0, ServerSocket.bind);
    }
    srv.listen((c) {
      try {
        final from = plainAddress(c.remoteAddress);
        onChannel(SocketChannel(c, from, host: from));
      } catch (_) {
        c.destroy(); // hung up already
      }
    }, onError: (_) {});
    return LanServer._(srv);
  }

  Future<void> close() => _server.close();
}

/// IPv4 callers of an IPv6 server look like ::ffff:192.168.1.5.
String plainAddress(InternetAddress a) {
  final r = a.rawAddress;
  if (r.length == 16 && r[10] == 255 && r[11] == 255 && r.take(10).every((b) => b == 0)) {
    return r.skip(12).join('.');
  }
  return a.address;
}

Future<ByteChannel> connectLan(
  String host,
  int port, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final s = await Socket.connect(host, port, timeout: timeout);
  return SocketChannel(s, plainAddress(s.remoteAddress), host: plainAddress(s.remoteAddress));
}

/// Tries every address of a device at once and keeps the first that answers.
Future<ByteChannel> connectAny(
  List<String> hosts,
  int port, {
  Duration timeout = const Duration(seconds: 6),
}) {
  if (hosts.isEmpty) return Future.error(ChannelClosed('No address to connect to'));
  final win = Completer<ByteChannel>();
  var left = hosts.length;
  for (final h in hosts) {
    connectLan(h, port, timeout: timeout).then(
      (c) => win.isCompleted ? c.close() : win.complete(c),
      onError: (Object e) {
        if (--left == 0 && !win.isCompleted) win.completeError(e);
      },
    );
  }
  return win.future;
}

Future<List<String>> localAddresses() async {
  final all = <(int, String)>[];
  for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    final n = i.name.toLowerCase();
    final virtual = RegExp(r'docker|veth|br-|virbr|vmnet|vbox|tun|tap|utun|tailscale|zt|wsl').hasMatch(n);
    for (final a in i.addresses) {
      if (a.isLoopback) continue;
      all.add((virtual ? 1 : 0, a.address));
    }
  }
  all.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final a in all) a.$2];
}

class Peer {
  Peer(this.id, this.name, this.os, this.port, this.addresses);
  final String id;
  String name;
  String os;
  int port;

  /// Most recently heard first.
  List<String> addresses;
  DateTime seen = DateTime.now();
}

/// Announces this device on every network interface and lists the others.
class Discovery {
  Discovery({
    required this.id,
    required this.name,
    required this.os,
    required this.port,
    this.discoveryPort = kDiscoveryPort,
    this.every = const Duration(seconds: 2),
    this.silent = false,
  });

  /// Lists others without announcing this device.
  final bool silent;
  final String id;
  String name;
  final String os;
  final int port;
  final int discoveryPort;
  final Duration every;
  final Map<String, Peer> _peers = {};
  final StreamController<List<Peer>> _out = StreamController.broadcast();
  RawDatagramSocket? _socket;
  Timer? _timer;

  Stream<List<Peer>> get peers => _out.stream;
  List<Peer> get current => _peers.values.toList();

  Future<void> start() async {
    final s = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      discoveryPort,
      reuseAddress: true,
      reusePort: !Platform.isWindows && !Platform.isAndroid,
    );
    s.broadcastEnabled = true;
    s.multicastLoopback = true;
    _socket = s;
    s.listen((e) {
      if (e != RawSocketEvent.read) return;
      for (Datagram? d; (d = s.receive()) != null;) {
        _onPacket(d!);
      }
    }, onError: (_) {});
    await _announce();
    _timer = Timer.periodic(every, (_) => _announce());
  }

  Uint8List _packet(String type) => utf8.encode(
    jsonEncode({'ut': 1, 't': type, 'id': id, 'n': name, 'o': os, 'p': port}),
  );

  final Set<String> _joined = {};
  Future<void> _announce() async {
    final s = _socket;
    if (s == null) return;
    final b = _packet('hi');
    void to(InternetAddress a) {
      if (silent) return;
      try {
        s.send(b, a, discoveryPort);
      } catch (_) {}
    }

    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        // New interfaces appear when a hotspot, cable or dongle comes up.
        if (_joined.add('${i.name}/${i.addresses.first.address}')) {
          try {
            s.joinMulticast(kMulticastGroup, i);
          } catch (_) {}
        }
        try {
          s.setRawOption(
            RawSocketOption(
              RawSocketOption.levelIPv4,
              RawSocketOption.IPv4MulticastInterface,
              i.addresses.first.rawAddress,
            ),
          );
        } catch (_) {}
        to(kMulticastGroup);
        for (final a in i.addresses) {
          final r = a.rawAddress;
          to(InternetAddress('${r[0]}.${r[1]}.${r[2]}.255'));
        }
      }
    } catch (_) {}
    to(InternetAddress('255.255.255.255'));
    final old = DateTime.now().subtract(every * 5);
    final before = _peers.length;
    _peers.removeWhere((_, p) => p.seen.isBefore(old));
    if (_peers.length != before) _emit();
  }

  void _emit() {
    if (!_out.isClosed) _out.add(current);
  }

  void _onPacket(Datagram d) {
    if (d.data.length > 1024) return;
    try {
      final j = jsonDecode(utf8.decode(d.data)) as Map<String, dynamic>;
      if (j['ut'] != 1 || j['id'] == id) return;
      final pid = j['id'] as String;
      if (j['t'] == 'bye') {
        if (_peers.remove(pid) != null) _emit();
        return;
      }
      found(pid, '${j['n']}', '${j['o']}', j['p'] as int, d.address.address);
      if (j['t'] == 'hi' && !silent) _socket?.send(_packet('yo'), d.address, d.port);
    } catch (_) {}
  }

  /// Also called with devices found another way, such as Bonjour.
  void found(String pid, String name, String os, int port, String address) {
    if (pid == id || port < 1 || port > 65535) return;
    if (!_peers.containsKey(pid) && _peers.length >= 200) return;
    final known = _peers[pid];
    final p = _peers[pid] ??= Peer(pid, name, os, port, []);
    p
      ..name = name.length > 60 ? name.substring(0, 60) : name
      ..os = os
      ..port = port
      ..seen = DateTime.now()
      ..addresses = [address, ...p.addresses.where((a) => a != address)].take(4).toList();
    if (known == null) _emit();
  }

  Future<void> stop() async {
    _timer?.cancel();
    final s = _socket;
    if (s != null) {
      try {
        s.send(_packet('bye'), kMulticastGroup, discoveryPort);
        s.send(_packet('bye'), InternetAddress('255.255.255.255'), discoveryPort);
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 20));
      s.close();
    }
    _socket = null;
    _joined.clear();
  }

  static String shortId(Uint8List publicKey) => hex(sha256(publicKey)).substring(0, 16);
}
