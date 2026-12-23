import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'bluetooth_page.dart';
import 'code_page.dart';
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
                Expanded(child: what),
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
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (m.startError != null) Padding(padding: const EdgeInsets.only(top: 16), child: Text(m.startError!)),
      SectionTitle('Nearby devices', trailing: TextButton.icon(
        onPressed: ready ? () => _byAddress(context) : null,
        icon: const Icon(Icons.dialpad_rounded, size: 18),
        label: const Text('Enter address'),
      )),
      if (m.peers.isEmpty)
        Card(
          child: ListTile(
            minTileHeight: 64,
            leading: const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            title: const Text('Looking on this network'),
            subtitle: const Text('Open the app on the other device, or use a way below.'),
          ),
        )
      else
        TileGroup([
          for (final (i, p) in m.peers.indexed)
            WayTile(
              icon: osIcon(p.os),
              title: p.name,
              note: 'Same network, ${about(25e6)}',
              best: i == 0 && m.peers.length == 1,
              onTap: ready ? () => _start(context, () => m.sendTo(p)) : null,
            ),
        ]),
      const SectionTitle('Other ways'),
      TileGroup([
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
        if (Platform.isAndroid || !Native.isPhone)
          WayTile(
            icon: Icons.cable_rounded,
            title: 'Cable',
            note: 'USB to a phone, ${about(18e6)}. Works without any network',
            onTap: ready ? () => _start(context, m.overCable) : null,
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
    if (t == null || !context.mounted) return;
    final parts = t.trim().split(':');
    final port = parts.length > 1 ? int.tryParse(parts[1]) : kTransferPort;
    if (port == null || port < 1 || port > 65535) return toast(context, 'That address has a wrong port number.');
    await _start(context, () => m.sendTo(Peer('manual-${parts[0]}', parts[0], '', port, [parts[0]])));
  }
}

IconData osIcon(String os) => switch (os) {
  'android' => Icons.phone_android_rounded,
  'ios' => Icons.phone_iphone_rounded,
  'macos' => Icons.laptop_mac_rounded,
  'windows' => Icons.laptop_windows_rounded,
  _ => Icons.computer_rounded,
};

class _Hint extends StatelessWidget {
  const _Hint();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Text('Choose what to send first. You can mix files, folders, text and passwords.',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );
}

class _What extends StatelessWidget {
  const _What(this.m);
  final AppModel m;

  @override
  Widget build(BuildContext context) {
    Widget b(IconData i, String t, Future<void> Function() f) => ActionChip(
          avatar: Icon(i, size: 18),
          label: Text(t),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          onPressed: () async {
            try {
              await f();
            } catch (e) {
              if (context.mounted) toast(context, AppModel.readable(e));
            }
          },
        );
    final top = m.tray.where((i) => !i.name.contains('/')).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        b(Icons.insert_drive_file_outlined, 'Files', () => _pick(FileType.any)),
        b(Icons.image_outlined, 'Photos', () => _pick(FileType.media)),
        b(Icons.folder_outlined, 'Folder', _folder),
        b(Icons.notes_rounded, 'Text or link', () => _text(context)),
        b(Icons.content_paste_rounded, 'Paste', () => _paste(context)),
        b(Icons.key_rounded, 'Password', () => _secret(context)),
        b(Icons.person_outline_rounded, 'Contact', () => _contact(context)),
        b(Icons.wifi_password_rounded, 'Wi-Fi network', () => _wifi(context)),
        if (m.caps.apps) b(Icons.apps_rounded, 'App', () => _app(context)),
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
              subtitle: Text(i.kind == ItemKind.folder
                  ? '${m.tray.where((x) => x.name.startsWith('${i.name}/') && x.kind != ItemKind.folder).length} files'
                  : i.kind == ItemKind.secret ? 'Hidden' : i.preview ?? formatBytes(i.size), maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                tooltip: 'Remove',
                icon: const Icon(Icons.close_rounded),
                onPressed: () => m.remove(i),
              ),
            ),
        ]),
      ],
    ]);
  }

  Future<void> _pick(FileType t) async {
    for (final f in await FilePicker.pickFiles(type: t)) {
      final path = f.path;
      if (path != null) {
        m.add([await SendItem.file(File(path), name: f.name)]);
      } else {
        final size = f.lengthSync() ?? await f.length() ?? (await f.readAsBytes()).length;
        m.add([
          SendItem(kind: kindForFile(f.name), name: f.name, size: size, open: (start) => _skip(f.readAsByteStream(), start)),
        ]);
      }
    }
  }

  static Stream<List<int>> _skip(Stream<Uint8List> s, int n) async* {
    await for (final c in s) {
      if (n >= c.length) {
        n -= c.length;
        continue;
      }
      yield n == 0 ? c : Uint8List.sublistView(c, n);
      n = 0;
    }
  }

  Future<void> _folder() async {
    if (Platform.isAndroid) {
      final l = await Native.call<List<Object?>>('pickFolder') ?? const [];
      m.add([for (final x in l) Native.contentItem(x! as Map<Object?, Object?>)]);
      return;
    }
    final d = (await FilePicker.pickDirectory())?.toFilePath();
    if (d != null) m.add(await SendItem.folder(Directory(d)));
  }

  Future<void> _text(BuildContext c) async {
    final t = await askText(c, title: 'Text or link', label: 'Write or paste', action: 'Add', lines: 5);
    if (t != null && t.isNotEmpty) m.add([SendItem.text(t)]);
  }

  Future<void> _paste(BuildContext c) async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    if (d?.text?.isNotEmpty ?? false) {
      m.add([SendItem.text(d!.text!)]);
    } else if (c.mounted) {
      toast(c, 'The clipboard has no text.');
    }
  }

  Future<void> _secret(BuildContext c) async {
    final r = await askFields(c, title: 'Password', fields: [('What it is for', false), ('Password', true)], action: 'Add');
    if (r == null || r[1].isEmpty) return;
    m.add([SendItem.text(r[1], kind: ItemKind.secret, title: r[0].isEmpty ? 'Password' : r[0])]);
  }

  Future<void> _wifi(BuildContext c) async {
    final r = await askFields(c, title: 'Wi-Fi network', fields: [('Network name', false), ('Password', true)], action: 'Add');
    if (r == null || r[0].isEmpty) return;
    m.add([SendItem.text(wifiQr(r[0], r[1]), kind: ItemKind.wifi, title: r[0])]);
  }

  Future<void> _contact(BuildContext c) async {
    final r = await askFields(c, title: 'Contact', fields: [('Name', false), ('Phone', false), ('Email', false)], action: 'Add');
    if (r == null || r[0].isEmpty) return;
    String e(String s) => s.replaceAllMapped(RegExp(r'[\\;,]'), (x) => '\\${x[0]}').replaceAll('\n', ' ');
    m.add([
      SendItem.text(
        'BEGIN:VCARD\r\nVERSION:3.0\r\nN:;${e(r[0])};;;\r\nFN:${e(r[0])}\r\n'
        '${r[1].isEmpty ? '' : 'TEL;TYPE=CELL:${e(r[1])}\r\n'}${r[2].isEmpty ? '' : 'EMAIL:${e(r[2])}\r\n'}END:VCARD\r\n',
        kind: ItemKind.contact,
        title: r[0],
      ),
    ]);
  }

  Future<void> _app(BuildContext c) async {
    final apps = (await Native.call<List<Object?>>('listApps') ?? const []).cast<Map<Object?, Object?>>();
    if (!c.mounted) return;
    final a = await showModalBottomSheet<Map<Object?, Object?>>(
      context: c,
      showDragHandle: true,
      builder: (c) => ListView(children: [
        for (final a in apps)
          ListTile(
            title: Text(a['name']! as String),
            subtitle: Text(formatBytes(a['size']! as int)),
            onTap: () => Navigator.pop(c, a),
          ),
      ]),
    );
    if (a != null) m.add([await SendItem.file(File(a['path']! as String), name: '${a['name']}.apk')]);
  }
}

Future<String?> askText(BuildContext c, {required String title, required String label, required String action, int lines = 1}) async =>
    (await askFields(c, title: title, fields: [(label, false)], action: action, lines: lines))?.first;

Future<List<String>?> askFields(BuildContext c,
        {required String title, required List<(String, bool)> fields, required String action, int lines = 1}) =>
    showDialog<List<String>>(context: c, builder: (_) => _Fields(title, fields, action, lines));

class _Fields extends StatefulWidget {
  const _Fields(this.title, this.fields, this.action, this.lines);
  final String title, action;
  final List<(String, bool)> fields;
  final int lines;
  @override
  State<_Fields> createState() => _FieldsState();
}

class _FieldsState extends State<_Fields> {
  late final _c = [for (final _ in widget.fields) TextEditingController()];
  bool _hidden = true;
  @override
  void dispose() {
    for (final c in _c) {
      c.dispose();
    }
    super.dispose();
  }

  void _done() => Navigator.pop(context, [for (final c in _c) c.text]);

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final (i, (label, secret)) in widget.fields.indexed)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: TextField(
                  controller: _c[i],
                  autofocus: i == 0,
                  obscureText: secret && _hidden,
                  enableSuggestions: !secret,
                  autocorrect: !secret,
                  minLines: widget.lines,
                  maxLines: secret ? 1 : widget.lines == 1 ? 1 : 10,
                  textInputAction: widget.lines > 1
                      ? TextInputAction.newline
                      : i == _c.length - 1 ? TextInputAction.done : TextInputAction.next,
                  onSubmitted: widget.lines == 1 && i == _c.length - 1 ? (_) => _done() : null,
                  decoration: InputDecoration(
                    labelText: label,
                    border: const OutlineInputBorder(),
                    suffixIcon: secret
                        ? IconButton(
                            tooltip: _hidden ? 'Show' : 'Hide',
                            icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                            onPressed: () => setState(() => _hidden = !_hidden),
                          )
                        : null,
                  ),
                ),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _done, child: Text(widget.action)),
        ],
      );
}
