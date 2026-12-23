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
final InternetAddress kMulticastGroup6 = InternetAddress('ff12::7574:1');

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
}) async {
  final all = <String>{};
  for (final h in hosts) {
    if (h.toLowerCase().startsWith('fe80:') && !h.contains('%')) {
      // Such an address needs to be told which of our connections leads to it.
      for (final i in await linkInterfaces()) {
        all.add('$h%${Platform.isWindows ? i.index : i.name}');
      }
    } else {
      all.add(h);
    }
  }
  if (all.isEmpty) throw ChannelClosed('No address to connect to');
  final win = Completer<ByteChannel>();
  var left = all.length;
  for (final h in all) {
    connectLan(h, port, timeout: timeout).then(
      (c) => win.isCompleted ? c.close() : win.complete(c),
      onError: (Object e) {
        if (--left == 0 && !win.isCompleted) win.completeError(e);
      },
    );
  }
  return win.future;
}

/// Connections that other devices can be on. A cable straight from one
/// computer to another gives both only a "link-local" address, so those count.
Future<List<NetworkInterface>> linkInterfaces() async => [
  for (final i in await NetworkInterface.list(includeLinkLocal: true))
    if (!RegExp(r'^(awdl|llw|utun|ipsec|rmnet|pdp_ip|ccmni|gif|stf|anpi|dummy|tun|tap|tailscale|zt)').hasMatch(i.name.toLowerCase()))
      i,
];

/// Where others can reach this device, most likely first.
Future<List<String>> localAddresses() async {
  final all = <(int, String)>[];
  for (final i in await linkInterfaces()) {
    final virtual = RegExp(r'docker|veth|br-|virbr|vmnet|vbox|vethernet|wsl').hasMatch(i.name.toLowerCase()) ? 10 : 0;
    for (final a in i.addresses) {
      if (a.isLoopback) continue;
      if (a.type == InternetAddressType.IPv4) {
        all.add((virtual + (a.isLinkLocal ? 1 : 0), a.address));
      } else if (a.isLinkLocal) {
        all.add((virtual + 2, a.address.split('%').first));
      }
    }
  }
  all.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final a in all) a.$2];
}

/// Joins [group] on [i] the first time and points [s] at that interface.
void multicastOn(RawDatagramSocket s, NetworkInterface i, InternetAddress own, InternetAddress group, Set<String> joined) {
  // New interfaces appear when a hotspot, cable or dongle comes up.
  if (joined.add('${i.name}/${own.address}/${group.type.name}')) {
    try {
      s.joinMulticast(group, i);
    } catch (_) {}
  }
  try {
    s.setRawOption(own.type == InternetAddressType.IPv4
        ? RawSocketOption(RawSocketOption.levelIPv4, RawSocketOption.IPv4MulticastInterface, own.rawAddress)
        : RawSocketOption.fromInt(RawSocketOption.levelIPv6, RawSocketOption.IPv6MulticastInterface, i.index));
  } catch (_) {}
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
  RawDatagramSocket? _socket, _socket6;
  Timer? _timer;

  Stream<List<Peer>> get peers => _out.stream;
  List<Peer> get current => _peers.values.toList();

  Future<void> start() async {
    Future<RawDatagramSocket> open(InternetAddress any) async {
      final s = await RawDatagramSocket.bind(any, discoveryPort,
          reuseAddress: true, reusePort: !Platform.isWindows && !Platform.isAndroid);
      s.multicastLoopback = true;
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        for (Datagram? d; (d = s.receive()) != null;) {
          _onPacket(d!, s);
        }
      }, onError: (_) {});
      return s;
    }

    Object? problem;
    try {
      _socket = await open(InternetAddress.anyIPv4)
        ..broadcastEnabled = true;
    } catch (e) {
      problem = e;
    }
    try {
      _socket6 = await open(InternetAddress.anyIPv6);
    } catch (_) {
      if (problem != null) throw problem;
    }
    await _announce();
    _timer = Timer.periodic(every, (_) => _announce());
  }

  Uint8List _packet(String type) => utf8.encode(
    jsonEncode({'ut': 1, 't': type, 'id': id, 'n': name, 'o': os, 'p': port}),
  );

  final Set<String> _joined = {};

  /// Sends [b] out of every connection this device has.
  Future<void> _everywhere(Uint8List b, {bool send = true}) async {
    void to(RawDatagramSocket? s, InternetAddress a) {
      if (!send) return;
      try {
        s?.send(b, a, discoveryPort);
      } catch (_) {}
    }

    for (final i in await linkInterfaces()) {
      final v4 = i.addresses.where((a) => a.type == InternetAddressType.IPv4).toList();
      if (_socket case final s? when v4.isNotEmpty) {
        multicastOn(s, i, v4.first, kMulticastGroup, _joined);
        to(s, kMulticastGroup);
        for (final a in v4) {
          final r = a.rawAddress;
          to(s, InternetAddress(a.isLinkLocal ? '169.254.255.255' : '${r[0]}.${r[1]}.${r[2]}.255'));
        }
      }
      final v6 = i.addresses.where((a) => a.type == InternetAddressType.IPv6 && a.isLinkLocal).firstOrNull;
      if (_socket6 case final s? when v6 != null) {
        multicastOn(s, i, v6, kMulticastGroup6, _joined);
        to(s, kMulticastGroup6);
      }
    }
    to(_socket, InternetAddress('255.255.255.255'));
  }

  Future<void> _announce() async {
    if (_socket == null && _socket6 == null) return;
    try {
      await _everywhere(_packet('hi'), send: !silent);
    } catch (_) {}
    final old = DateTime.now().subtract(every * 5);
    final before = _peers.length;
    _peers.removeWhere((_, p) => p.seen.isBefore(old));
    if (_peers.length != before) _emit();
  }

  void _emit() {
    if (!_out.isClosed) _out.add(current);
  }

  void _onPacket(Datagram d, RawDatagramSocket from) {
    if (d.data.length > 1024) return;
    try {
      final j = jsonDecode(utf8.decode(d.data)) as Map<String, dynamic>;
      if (j['ut'] != 1 || j['id'] == id) return;
      final pid = j['id'] as String;
      if (j['t'] == 'bye') {
        if (_peers.remove(pid) != null) _emit();
        return;
      }
      found(pid, '${j['n']}', '${j['o']}', j['p'] as int, plainAddress(d.address));
      if (j['t'] == 'hi' && !silent) from.send(_packet('yo'), d.address, d.port);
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
      ..addresses = [address, ...p.addresses.where((a) => a != address)].take(5).toList();
    // An address with a router behind it beats one that only this cable knows.
    p.addresses.sort((a, b) => (a.contains(':') ? 1 : 0) - (b.contains(':') ? 1 : 0));
    if (known == null) _emit();
  }

  Future<void> stop() async {
    _timer?.cancel();
    if (!silent) {
      try {
        await _everywhere(_packet('bye'));
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    _socket?.close();
    _socket6?.close();
    _socket = _socket6 = null;
    _joined.clear();
  }

  static String shortId(Uint8List publicKey) => hex(sha256(publicKey)).substring(0, 16);
}
