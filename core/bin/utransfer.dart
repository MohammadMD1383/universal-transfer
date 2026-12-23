import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:transfer_core/transfer_core.dart';

/// Command-line version for servers and scripts. Works with the apps.
///
///   utransfer receive [folder] [--yes]
///   utransfer list
///   utransfer send <device name or address[:port]> <file, folder or text>...
Future<void> main(List<String> args) async {
  final me = await _identity();
  switch (args.isEmpty ? '' : args.first) {
    case 'receive':
      final rest = args.sublist(1).where((a) => a != '--yes').toList();
      await _receive(me, Directory(rest.isEmpty ? '.' : rest.first), always: args.contains('--yes'));
    case 'list':
      for (final p in await _nearby(me, const Duration(seconds: 3))) {
        print('${p.name}  ${p.addresses.first} port ${p.port}  ${p.os}');
      }
    case 'send' when args.length > 2:
      await _send(me, args[1], args.sublist(2));
    default:
      print('utransfer receive [folder] [--yes]\nutransfer list\nutransfer send <device name or address[:port]> <file, folder or text>...');
      exitCode = 64;
  }
}

Future<LocalIdentity> _identity() async {
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
  final f = File('$home/.config/universal-transfer/cli.key');
  Uint8List? seed;
  if (await f.exists()) seed = await f.readAsBytes();
  if (seed == null || seed.length != 32) {
    seed = randomBytes(32);
    await f.create(recursive: true);
    if (!Platform.isWindows) await Process.run('chmod', ['600', f.path]);
    await f.writeAsBytes(seed);
  }
  return LocalIdentity(
    keys: await KeyPairBytes.generate(seed),
    device: DeviceInfo(Platform.localHostname, Platform.operatingSystem),
  );
}

/// Looks for other devices in our own way and with Bonjour, for iPhones.
Future<List<Peer>> _nearby(LocalIdentity me, Duration time, {String? until}) async {
  final d = Discovery(id: Discovery.shortId(me.keys.public), name: me.device.name, os: me.device.os,
      port: kTransferPort, silent: true);
  final m = _bonjour(me, kTransferPort, d, show: false);
  await d.start();
  await m.start();
  final w = Stopwatch()..start();
  while (w.elapsed < time && (until == null || d.current.every((p) => p.name != until))) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  await d.stop();
  await m.stop();
  return d.current;
}

Mdns _bonjour(LocalIdentity me, int port, Discovery d, {required bool show}) {
  final id = Discovery.shortId(me.keys.public);
  return Mdns(
    type: '_utransfer._tcp',
    name: '${me.device.name} ${id.substring(0, 4)}',
    host: 'ut-${id.substring(0, 8)}',
    port: port,
    txt: {'id': id, 'n': me.device.name, 'o': me.device.os},
    advertise: show,
    onFound: (t, p, ips) {
      final other = t['id'];
      if (other != null) d.found(other, t['n'] ?? 'Device', t['o'] ?? '', p, ips.first);
    },
  );
}

bool _yes(String q) {
  stdout.write('$q [y/N] ');
  return (stdin.readLineSync() ?? '').toLowerCase().startsWith('y');
}

void _bar(TransferProgress p) {
  if (!stdout.hasTerminal) return;
  stdout.write('\r\x1b[K${(p.fraction * 100).toStringAsFixed(0)}%  '
      '${formatBytes(p.bytesPerSecond)}/s  ${p.current}');
}

Future<void> _receive(LocalIdentity me, Directory dir, {bool always = false}) async {
  final srv = await LanServer.bind((ch) async {
    try {
      final s = await SecureSession.accept(ch, me);
      final a = await agree(s, me, send: false);
      if (!a.peerSends) return await s.close();
      final o = await readOffer(s);
      final what = '${o.items.length} item(s), ${formatBytes(o.totalBytes)}';
      final q = '${s.peer.name} wants to send $what. Code ${s.code}. Accept?';
      if (always) print(q);
      if (!always && !_yes(q)) {
        await rejectOffer(s);
        return;
      }
      final w = Stopwatch()..start();
      for (final r in await receiveItems(s, o, dir, onProgress: _bar)) {
        print('\n${r.kind.name}: ${r.path ?? r.text}');
      }
      print('${formatBytes(o.totalBytes * 1e6 / w.elapsedMicroseconds)}/s');
      await s.close();
    } catch (e) {
      print('Failed: $e');
    }
  });
  final d = Discovery(id: Discovery.shortId(me.keys.public), name: me.device.name, os: me.device.os, port: srv.port);
  await d.start();
  await _bonjour(me, srv.port, d, show: true).start();
  print('Ready on ${(await localAddresses()).join(', ')} port ${srv.port}');
}

Future<void> _send(LocalIdentity me, String to, List<String> what) async {
  final items = <SendItem>[];
  for (final w in what) {
    if (await FileSystemEntity.type(w) == FileSystemEntityType.notFound) {
      items.add(SendItem.text(w));
    } else {
      items.addAll(await SendItem.path(w));
    }
  }
  var hosts = [to], port = kTransferPort;
  if (RegExp(r'^([^:]+):(\d+)$').firstMatch(to) case final m?) {
    hosts = [m[1]!];
    port = int.parse(m[2]!);
  }
  final named = (await _nearby(me, const Duration(seconds: 3), until: to)).where((p) => p.name == to).firstOrNull;
  if (named != null) {
    hosts = named.addresses;
    port = named.port;
  }
  await sendWithRetry(() async {
    final s = await SecureSession.connect(await connectAny(hosts, port), me);
    print('Code ${s.code}: check that ${s.peer.name} shows the same.');
    await agree(s, me, send: true);
    return s;
  }, items, onProgress: _bar);
  print('\nSent.');
  exit(0);
}
