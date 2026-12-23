import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:transfer_core/transfer_core.dart';

/// Command-line version for servers and scripts. Works with the apps.
///
///   utransfer receive [folder]
///   utransfer list
///   utransfer send <address[:port]> <file, folder or text>...
Future<void> main(List<String> args) async {
  final me = await _identity();
  switch (args.isEmpty ? '' : args.first) {
    case 'receive':
      await _receive(me, Directory(args.length > 1 ? args[1] : '.'));
    case 'list':
      final d = Discovery(id: Discovery.shortId(me.keys.public), name: me.device.name, os: me.device.os, port: kTransferPort);
      await d.start();
      await Future<void>.delayed(const Duration(seconds: 3));
      for (final p in d.current) {
        print('${p.name}  ${p.addresses.first}:${p.port}  ${p.os}');
      }
      await d.stop();
    case 'send' when args.length > 2:
      await _send(me, args[1], args.sublist(2));
    default:
      print('utransfer receive [folder]\nutransfer list\nutransfer send <address[:port]> <file, folder or text>...');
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

bool _yes(String q) {
  stdout.write('$q [y/N] ');
  return (stdin.readLineSync() ?? '').toLowerCase().startsWith('y');
}

void _bar(TransferProgress p) {
  if (!stdout.hasTerminal) return;
  stdout.write('\r\x1b[K${(p.fraction * 100).toStringAsFixed(0)}%  '
      '${formatBytes(p.bytesPerSecond)}/s  ${p.current}');
}

Future<void> _receive(LocalIdentity me, Directory dir) async {
  final srv = await LanServer.bind(TlsIdentity.create(), (ch) async {
    try {
      final s = await SecureSession.accept(ch, me);
      final a = await agree(s, me, send: false);
      if (!a.peerSends) return await s.close();
      final o = await readOffer(s);
      final what = '${o.items.length} item(s), ${formatBytes(o.totalBytes)}';
      if (!_yes('${s.peer.name} wants to send $what. Code ${s.code}. Accept?')) {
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
  final host = to.split(':').first;
  final port = to.contains(':') ? int.parse(to.split(':')[1]) : kTransferPort;
  await sendWithRetry(() async {
    final s = await SecureSession.connect(await connectLan(host, port), me);
    print('Code ${s.code}: check that ${s.peer.name} shows the same.');
    await agree(s, me, send: true);
    return s;
  }, items, onProgress: _bar);
  print('\nSent.');
  exit(0);
}
