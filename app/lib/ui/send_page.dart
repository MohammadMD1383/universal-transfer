import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import 'add_items.dart';
import 'bluetooth_page.dart';
import 'cable_page.dart';
import 'code_page.dart';
import 'fields.dart';
import 'light_page.dart';
import 'nfc_page.dart';
import 'scan_page.dart';
import 'shell.dart';
import 'sound_page.dart';

class SendPage extends StatelessWidget {
  const SendPage(this.m, {super.key});
  final AppModel m;

  void _open(BuildContext c, Widget page) =>
      Navigator.push(c, MaterialPageRoute<void>(builder: (_) => page));

  Future<void> _start(BuildContext c, Future<Activity> Function() f) async {
    Shell.of(c)?.go(2);
    await f();
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 1080;
    final what = _What(m), where = _where(context);
    return PageBody(
      title: 'Send',
      maxWidth: wide ? 1080 : 680,
      children: wide
          ? [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: m.tray.isEmpty
                      ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [what, const _Hint()])
                      : what,
                ),
                const SizedBox(width: 32),
                Expanded(child: where),
              ]),
            ]
          : [what, if (m.tray.isNotEmpty) where else const _Hint()],
    );
  }

  Widget _where(BuildContext context) {
    final ready = m.tray.isNotEmpty;
    final n = m.trayBytes;
    String about(double bytesPerSecond) {
      final s = (n / bytesPerSecond).ceil();
      return s < 60 ? 'about ${s < 1 ? 1 : s} s' : s < 3600 ? 'about ${(s / 60).ceil()} min' : 'over an hour';
    }

    final small = n <= 2 << 20;
    // A link or a few words fit in one ordinary code.
    final short = m.tray.length == 1 && m.tray.first.kind.isInline && !m.tray.first.kind.isSecret && n > 0 && n <= 1200;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (m.startError != null) Padding(padding: const EdgeInsets.only(top: 16), child: Text(m.startError!)),
      SectionTitle('Nearby devices', trailing: TextButton.icon(
        onPressed: ready ? () => _byAddress(context) : null,
        icon: const Icon(Icons.dialpad_rounded, size: 18),
        label: const Text('Enter address'),
      )),
      TileGroup([
        for (final d in m.devices)
          WayTile(
            icon: osIcon(d.os),
            title: d.name,
            note: d.net != null ? 'Same network, ${about(60e6)}' : 'Over Bluetooth, then Wi-Fi by itself when it can',
            best: d.net != null && m.devices.where((x) => x.net != null).length == 1 && !short ? 'Fastest here' : null,
            onTap: ready ? () => _start(context, () => m.sendTo(d)) : null,
          ),
        if (m.devices.isEmpty)
          ListTile(
            minTileHeight: 64,
            leading: const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            title: Text(m.bluetoothRunning ? 'Looking on this network and Bluetooth' : 'Looking on this network'),
            subtitle: const Text('Open the app on the other device, or use a way below.'),
          ),
        if (!m.bluetoothRunning)
          ListTile(
            leading: const Icon(Icons.bluetooth_searching_rounded),
            title: const Text('Also look over Bluetooth'),
            subtitle: Text(m.bluetoothError ?? 'Finds devices that share no network with this one'),
            trailing: TextButton(onPressed: () => m.useBluetooth(true), child: const Text('Turn on')),
          ),
      ]),
      const SectionTitle('Other ways'),
      TileGroup([
        if (short)
          WayTile(
            icon: Icons.qr_code_rounded,
            title: 'Show it as a QR code',
            note: 'Any phone camera reads it. Nothing to connect or install',
            best: 'Quickest',
            onTap: () => _open(context, LightPage(m)),
          ),
        WayTile(
          icon: Icons.qr_code_2_rounded,
          title: 'Show a code',
          note: 'Any phone can scan it, with or without the app',
          onTap: ready ? () => _open(context, CodePage(m, sending: List.of(m.tray))) : null,
        ),
        WayTile(
          icon: Icons.qr_code_scanner_rounded,
          title: 'Scan their code',
          note: 'The other device shows its code on Receive',
          onTap: ready ? () => _open(context, ScanPage(m)) : null,
        ),
        WayTile(
          icon: Icons.cable_rounded,
          title: 'Cable',
          note: 'USB between a phone and another device, ${about(18e6)}. No network needed',
          onTap: ready ? () => _open(context, CablePage(m, sending: true)) : null,
        ),
        WayTile(
          icon: Icons.bluetooth_rounded,
          title: 'Bluetooth',
          note: 'No network needed. Moves to Wi-Fi by itself when it can',
          onTap: ready ? () => _open(context, BluetoothPage(m, sending: true)) : null,
        ),
        if (m.caps.nfcRead || m.caps.nfcCard)
          WayTile(
            icon: Icons.contactless_outlined,
            title: 'Tap phones together',
            note: 'NFC connects, Wi-Fi carries the data',
            onTap: ready ? () => _open(context, NfcPage(m, sending: true)) : null,
          ),
        WayTile(
          icon: Icons.flare_rounded,
          title: 'Light',
          note: small ? 'Screen to camera, ${about(30e3)}. No radio at all' : 'Screen to camera. Best under 2 MB',
          onTap: ready && n <= opticalMaxBytes ? () => _open(context, LightPage(m)) : null,
        ),
        WayTile(
          icon: Icons.graphic_eq_rounded,
          title: 'Sound',
          note: m.trayHasSecret
              ? 'Needs a passphrase, since anyone nearby can hear it'
              : n <= soundMaxBytes ? 'Speaker to microphone, ${about(35)}' : 'Speaker to microphone. For short text only',
          onTap: ready && n <= soundMaxBytes ? () => _open(context, SoundSendPage(m)) : null,
        ),
      ]),
    ]);
  }

  Future<void> _byAddress(BuildContext context) async {
    final t = await askText(context, title: 'Enter address', label: 'For example 192.168.1.20', action: 'Send');
    if (t == null || t.trim().isEmpty || !context.mounted) return;
    final at = readAddress(t);
    if (at == null) return toast(context, 'That is not an address this app can use.');
    await _start(context, () => m.sendTo(Device('manual-${at.$1}', at.$1, '', net: Peer('manual-${at.$1}', at.$1, '', at.$2, [at.$1]))));
  }
}

/// `host`, `host:port`, an IPv6 address, or one with a port in brackets.
(String, int)? readAddress(String s) {
  s = s.trim();
  var host = s, port = '$kTransferPort';
  if (RegExp(r'^\[(.+)\](?::(\d+))?$').firstMatch(s) case final m?) {
    host = m[1]!;
    port = m[2] ?? port;
  } else if (s.split(':') case [final h, final p]) {
    host = h;
    port = p;
  }
  final n = int.tryParse(port);
  return host.isEmpty || host.contains(RegExp(r'[\s/]')) || n == null || n < 1 || n > 65535 ? null : (host, n);
}

class _Hint extends StatelessWidget {
  const _Hint();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Text('Choose what to send first. You can mix files, folders, text, passwords and more.',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );
}

class _What extends StatefulWidget {
  const _What(this.m);
  final AppModel m;
  @override
  State<_What> createState() => _WhatState();
}

class _WhatState extends State<_What> {
  bool _all = false;
  AppModel get m => widget.m;

  @override
  Widget build(BuildContext context) {
    final add = AddItems(m, context);
    Widget b((IconData, String, Future<void> Function()) x) => ActionChip(
          avatar: Icon(x.$1, size: 18),
          label: Text(x.$2),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          onPressed: () async {
            try {
              await x.$3();
            } catch (e) {
              if (context.mounted) toast(context, AppModel.readable(e));
            }
          },
        );
    final top = m.tray.where((i) => !i.name.contains('/')).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final x in add.common) b(x),
        if (_all) for (final x in add.more) b(x),
        ActionChip(
          avatar: Icon(_all ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
          label: Text(_all ? 'Less' : 'More'),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          onPressed: () => setState(() => _all = !_all),
        ),
      ]),
      if (top.isNotEmpty) ...[
        SectionTitle('${top.length} item${top.length == 1 ? '' : 's'}, ${formatBytes(m.trayBytes)}',
            trailing: TextButton(onPressed: m.clearTray, child: const Text('Clear'))),
        TileGroup([
          for (final i in top)
            ListTile(
              leading: Icon(kindIcon(i.kind)),
              title: Text(i.kind.isInline && i.name == i.kind.name ? kindLabel(i.kind) : i.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(_about(i), maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (i.kind == ItemKind.text || i.kind == ItemKind.secret)
                  IconButton(
                    tooltip: i.kind == ItemKind.secret ? 'Not a password' : 'Treat as a password',
                    icon: Icon(i.kind == ItemKind.secret ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                    onPressed: () => m.setSecret(i, i.kind != ItemKind.secret),
                  ),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => m.remove(i),
                ),
              ]),
            ),
        ]),
      ],
    ]);
  }

  String _files(SendItem i) {
    final n = m.tray.where((x) => x.name.startsWith('${i.name}/') && x.kind != ItemKind.folder).length;
    return '$n file${n == 1 ? '' : 's'}';
  }

  String _about(SendItem i) => i.kind == ItemKind.folder
      ? _files(i)
      : i.kind.isSecret
      ? 'Hidden'
      : i.preview ?? (i.kind.isInline ? kindLabel(i.kind) : formatBytes(i.size));
}
