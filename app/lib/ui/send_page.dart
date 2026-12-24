import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import 'add_items.dart';
import 'bluetooth_page.dart';
import 'cable_page.dart';
import 'code_page.dart';
import 'fields.dart';
import 'light_page.dart';
import 'look.dart';
import 'motion.dart';
import 'nearby.dart';
import 'nfc_page.dart';
import 'scan_page.dart';
import 'share_app_page.dart';
import 'shell.dart';
import 'sound_page.dart';
import 'thumb.dart';

class SendPage extends StatefulWidget {
  const SendPage(this.m, {super.key});
  final AppModel m;
  @override
  State<SendPage> createState() => _SendPageState();
}

class _SendPageState extends State<SendPage> {
  final _tray = GlobalKey();
  int _nudges = 0;
  AppModel get m => widget.m;

  void _open(BuildContext c, Widget page) =>
      Navigator.push(c, MaterialPageRoute<void>(builder: (_) => page));

  /// Sends at once. The things on the tray fly to the device meanwhile, and
  /// then the page follows them.
  Future<void> _to(Device d, BuildContext spot) async {
    if (m.tray.isEmpty) {
      setState(() => _nudges++);
      return toast(context, 'Choose what to send first, then ${d.name}.');
    }
    final shell = Shell.of(context), from = _tray.currentContext, l = Look.of(context);
    final icons = [for (final i in m.tray.where((i) => !i.name.contains('/')).take(5)) kindIcon(i.kind)];
    final sending = m.sendTo(d);
    if (from != null) await fly(from, spot, icons, l.out, l.onOut);
    if (shell != null && shell.mounted && shell.tab == 0) shell.go(2);
    await sending;
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 1080;
    final empty = m.tray.isEmpty;
    final what = KeyedSubtree(key: _tray, child: Nudge(times: _nudges, child: _What(m)));
    final near = _near(context), ways = _ways(context);
    return PageBody(
      title: 'Send',
      about: empty
          ? 'Pick anything, and as many things as you like.'
          : m.devices.isEmpty ? 'Now choose how it should travel.' : 'Now tap the device it is for.',
      maxWidth: wide ? 1080 : 680,
      children: wide
          ? [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: what),
                const SizedBox(width: 32),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [near, ways])),
              ]),
            ]
          : [
              what,
              const SizedBox(height: 20),
              near,
              // One thing at a time: the other ways come once there is
              // something to send.
              Fold(open: !empty, child: ways),
            ],
    );
  }

  String _takes(double bytesPerSecond) {
    final s = (m.trayBytes / bytesPerSecond).ceil();
    return s < 60 ? 'about ${s < 1 ? 1 : s} s' : s < 3600 ? 'about ${(s / 60).ceil()} min' : 'over an hour';
  }

  // A link or a few words fit in one ordinary code.
  bool get _short => m.tray.length == 1 && m.tray.first.kind.isInline && !m.tray.first.kind.isSecret && m.trayBytes > 0 && m.trayBytes <= 1200;

  Widget _near(BuildContext context) {
    final empty = m.tray.isEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (m.startError != null) Padding(padding: const EdgeInsets.only(bottom: 16), child: Text(m.startError!)),
      Card(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 8, 0),
            child: SizedBox(
              width: double.infinity,
              child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Semantics(header: true, child: Text('Nearby devices', style: Theme.of(context).textTheme.titleMedium)),
                TextButton.icon(
                  onPressed: empty ? null : () => _byAddress(context),
                  icon: const Icon(Icons.dialpad_rounded, size: 18),
                  label: const Text('Enter address'),
                ),
              ]),
            ),
          ),
          Nearby(
            m: m,
            devices: m.devices,
            below: m.tray.where((i) => !i.name.contains('/')).length,
            looking: (
              m.bluetoothRunning ? 'Looking on this network and Bluetooth' : 'Looking on this network',
              empty ? 'Open the app on the other device to see it here.' : 'Open the app on the other device, or use a way below.',
            ),
            note: (d) => d.net != null
                ? (empty ? 'Same network' : _takes(60e6), 'Same network, ${_takes(60e6)}')
                : ('Bluetooth', 'Over Bluetooth, then Wi-Fi by itself when it can'),
            best: (d) => d.net != null && m.devices.where((x) => x.net != null).length == 1 && !_short ? 'Fastest here' : null,
            onTap: _to,
          ),
          Fold(
            open: m.bluetoothRunning && m.devices.isEmpty && m.bluetoothNotices.isNotEmpty,
            child: ListTile(
              leading: const Icon(Icons.info_outline_rounded),
              title: Text(m.bluetoothNotices.firstOrNull ?? ''),
            ),
          ),
          Fold(
            open: !m.bluetoothRunning,
            child: Column(children: [
              const Divider(),
              ListTile(
                leading: const Icon(Icons.bluetooth_searching_rounded),
                title: const Text('Also look over Bluetooth'),
                subtitle: Text(m.bluetoothError ?? 'Finds devices that share no network with this one'),
                trailing: TextButton(onPressed: () => m.useBluetooth(true), child: const Text('Turn on')),
              ),
            ]),
          ),
          const Divider(),
          ShareAppTile(m),
        ]),
      ),
    ]);
  }

  Widget _ways(BuildContext context) {
    final ready = m.tray.isNotEmpty, n = m.trayBytes, short = _short;
    final about = _takes;
    final small = n <= 2 << 20;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
          icon: Icons.wifi_rounded,
          title: 'Show a code',
          note: 'They scan it, with or without the app${_or(m.caps.nfcCard)}',
          onTap: ready ? () => _open(context, CodePage(m, sending: List.of(m.tray))) : null,
        ),
        WayTile(
          icon: Icons.qr_code_scanner_rounded,
          title: 'Scan their code',
          note: 'Theirs is under Receive, Show my code${_or(m.caps.nfcRead)}',
          onTap: ready ? () => _open(context, ScanPage(m, sending: true)) : null,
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
          note: 'Pairs by Bluetooth, then sends over Wi-Fi when it can',
          onTap: ready ? () => _open(context, BluetoothPage(m, sending: true)) : null,
        ),
        if (m.caps.nfcRead || m.caps.nfcCard)
          WayTile(
            icon: Icons.contactless_outlined,
            title: 'Tap phones together',
            note: 'Pairs by NFC, then sends over Wi-Fi',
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

  static String _or(bool nfc) => nfc ? '. Or pair by NFC or Bluetooth' : '. Or pair by Bluetooth';

  Future<void> _byAddress(BuildContext context) async {
    final t = await askText(context, title: 'Enter address', label: 'For example 192.168.1.20', action: 'Send');
    if (t == null || t.trim().isEmpty || !context.mounted) return;
    final at = readAddress(t);
    if (at == null) return toast(context, 'That is not an address this app can use.');
    Shell.of(context)?.go(2);
    await m.sendTo(Device('manual-${at.$1}', at.$1, '', net: Peer('manual-${at.$1}', at.$1, '', at.$2, [at.$1])));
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

class _What extends StatefulWidget {
  const _What(this.m);
  final AppModel m;
  @override
  State<_What> createState() => _WhatState();
}

class _WhatState extends State<_What> {
  bool _all = false;
  AppModel get m => widget.m;

  Future<void> _add(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      if (mounted) toast(context, AppModel.readable(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final add = AddItems(m, context);
    final top = m.tray.where((i) => !i.name.contains('/')).toList();
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    final d = calm(context) ? Duration.zero : normal;
    final phone = MediaQuery.sizeOf(context).width < 600;
    final shown = _shown ?? (!phone ? 40 : top.length > 4 ? 3 : 4);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AnimatedSize(
        duration: d,
        curve: ease,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: d,
          switchInCurve: ease,
          switchOutCurve: const Threshold(.7),
          layoutBuilder: (now, old) => Stack(children: [
            for (final w in old) Positioned(left: 0, right: 0, top: 0, child: IgnorePointer(child: w)),
            ?now,
          ]),
          // Large and easy to find at first, out of the way afterwards.
          child: top.isEmpty && !large ? _tiles(add) : _chips(add, few: phone && !_all && top.isNotEmpty),
        ),
      ),
      Fold(
        open: top.isNotEmpty,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SectionTitle('${top.length} item${top.length == 1 ? '' : 's'}, ${formatBytes(m.trayBytes)}',
              trailing: TextButton(onPressed: m.clearTray, child: const Text('Clear'))),
          MotionItems(
            items: top.length > shown ? top.sublist(0, shown) : top,
            builder: (_, rows) => Card(child: Column(children: rows)),
            item: (context, i, first) => Column(children: [if (!first) const Divider(indent: 72), _row(i)]),
          ),
          if (top.length > shown)
            TextButton(onPressed: () => setState(() => _shown = shown + 200), child: Text('Show ${top.length - shown} more')),
        ]),
      ),
    ]);
  }

  /// Hundreds of photos at once should not make the page heavy, and on a
  /// phone the devices have to stay in sight.
  int? _shown;

  List<(IconData, String, VoidCallback)> _choices(AddItems add, {bool few = false}) => [
        for (final x in few ? add.common.where((x) => const {'Files', 'Photos', 'Text or link'}.contains(x.$2)) : add.common) (x.$1, x.$2, () => _add(x.$3)),
        if (_all) for (final x in add.more) (x.$1, x.$2, () => _add(x.$3)),
        (_all ? Icons.expand_less_rounded : Icons.expand_more_rounded, _all ? 'Less' : 'More', () => setState(() => _all = !_all)),
      ];

  Widget _tiles(AddItems add) => LayoutBuilder(
        key: const ValueKey('tiles'),
        builder: (context, box) {
          final t = Theme.of(context), l = Look.of(context), c = t.colorScheme;
          const gap = 10.0;
          final w = (box.maxWidth - 3 * gap) / 4;
          return Wrap(spacing: gap, runSpacing: gap, children: [
            // Files first and twice as wide: it is what most people came for.
            for (final (i, (icon, label, go)) in _choices(add).indexed)
              Reveal(
                key: ValueKey(label),
                index: i > 5 ? i - 6 : i,
                child: SizedBox(
                  width: i == 0 ? w * 2 + gap : w,
                  height: 92,
                  child: Pressable(
                    onTap: go,
                    color: i == 0 ? l.out : c.surface,
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(icon, size: i == 0 ? 32 : 26, color: i == 0 ? l.onOut : l.out),
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: t.textTheme.labelLarge!.copyWith(fontSize: i == 0 ? 15 : 13, height: 1.1, letterSpacing: 0, color: i == 0 ? l.onOut : c.onSurface)),
                      ),
                    ]),
                  ),
                ),
              ),
          ]);
        },
      );

  Widget _chips(AddItems add, {required bool few}) => Wrap(key: const ValueKey('chips'), spacing: 8, runSpacing: 8, children: [
        for (final (i, (icon, label, go)) in _choices(add, few: few).indexed)
          Reveal(
            key: ValueKey(label),
            index: _all && i > 2 ? i - 2 : 0,
            child: ActionChip(
              avatar: Icon(icon, size: 18, color: Look.of(context).out),
              label: Text(label),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
              side: BorderSide.none,
              shape: const StadiumBorder(),
              backgroundColor: Theme.of(context).colorScheme.surface,
              onPressed: go,
            ),
          ),
      ]);

  Widget _row(SendItem i) => ListTile(
        contentPadding: const EdgeInsetsDirectional.only(start: 14, end: 6),
        leading: ItemPicture(i.kind, path: i.localPath, size: i.size),
        title: Text(i.kind.isInline && i.name == i.kind.name ? kindLabel(i.kind) : i.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(_about(i), maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (i.kind == ItemKind.text || i.kind == ItemKind.secret)
            IconButton(
              tooltip: i.kind == ItemKind.secret ? 'Not a password' : 'Treat as a password',
              icon: Icon(i.kind == ItemKind.secret ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              onPressed: () => m.setSecret(i, i.kind != ItemKind.secret),
            ),
          IconButton(tooltip: 'Remove', icon: const Icon(Icons.close_rounded), onPressed: () => m.remove(i)),
        ]),
      );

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
