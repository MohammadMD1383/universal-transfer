import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../model.dart';
import '../platform.dart';
import 'fields.dart';
import 'permissions_page.dart';
import 'share_app_page.dart';
import 'shell.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.m, {super.key});
  final AppModel m;
  @override
  Widget build(BuildContext context) => PageBody(title: 'Settings', children: [
        TileGroup([
          ListTile(
            title: const Text('Device name'),
            subtitle: Text(m.me.device.name),
            trailing: TextButton(
              onPressed: () async {
                final n = await askText(context, title: 'Device name', label: 'Shown to others', action: 'Save');
                if (n != null) await m.update(name: n);
              },
              child: const Text('Change'),
            ),
          ),
          if (!Native.isPhone)
            ListTile(
              title: const Text('Save received files in'),
              subtitle: Text(m.saveDir.path),
              trailing: TextButton(
                onPressed: () async {
                  final d = (await FilePicker.pickDirectory())?.toFilePath();
                  if (d != null) await m.update(folder: Directory(d));
                },
                child: const Text('Change'),
              ),
            )
          else
            ListTile(
              title: const Text('Received files'),
              subtitle: Text(Platform.isAndroid
                  ? 'Downloads, in the Universal Transfer folder'
                  : 'Files app, On My iPhone, Universal Transfer'),
            ),
        ], indent: 16),
        const SizedBox(height: 12),
        Card(child: ShareAppTile(m)),
        const SectionTitle('Safety'),
        TileGroup([
          ListTile(
            title: const Text('Confirm new devices with'),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Once per device, and not needed after scanning a pairing code. The question itself offers the other ways too.'),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 4, children: [
                for (final (c, t) in [
                  (Confirm.code, '4-digit code'),
                  (Confirm.qr, 'QR code'),
                  if (m.caps.nfcRead || m.caps.nfcCard) (Confirm.tap, 'NFC touch'),
                  (Confirm.none, 'Nothing'),
                ])
                  ChoiceChip(label: Text(t), selected: m.confirm == c, onSelected: (_) => m.update(confirm: c)),
              ]),
            ]),
          ),
          SwitchListTile(
            title: const Text('Accept from known devices without asking'),
            subtitle: const Text('For moving things between your own devices.'),
            value: m.autoAccept,
            onChanged: (v) => m.update(auto: v),
          ),
        ], indent: 16),
        const SectionTitle('Finding devices'),
        TileGroup([
          SwitchListTile(
            title: const Text('Be found by nearby devices'),
            subtitle: const Text('Off: others can still reach you with a code.'),
            value: m.visible,
            onChanged: (v) => m.update(show: v),
          ),
          SwitchListTile(
            title: const Text('Look over Bluetooth too'),
            subtitle: Text(m.bluetoothError ?? 'Finds devices without a shared network, while the app is open.'),
            value: m.bluetoothRunning,
            onChanged: m.useBluetooth,
          ),
        ], indent: 16),
        const SectionTitle('Look'),
        TileGroup([
          ListTile(
            title: const Text('Colors'),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 8, runSpacing: 4, children: [
                for (final (s, t) in [(Shade.system, 'Same as the system'), (Shade.light, 'Light'), (Shade.dark, 'Dark')])
                  ChoiceChip(label: Text(t), selected: m.looks.value.$1 == s, onSelected: (_) => m.update(shade: s)),
              ]),
            ),
          ),
          SwitchListTile(
            title: const Text('Fewer animations'),
            subtitle: const Text('Also on when the system asks for it.'),
            value: m.looks.value.$2,
            onChanged: (v) => m.update(still: v),
          ),
        ], indent: 16),
        const SectionTitle('Privacy'),
        TileGroup([
          if (Native.hasPermissions)
            ListTile(
              title: const Text('Permissions'),
              subtitle: const Text('What this app may use, and what for.'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PermissionsPage(m))),
            ),
          SwitchListTile(
            title: const Text('Remember finished transfers'),
            subtitle: const Text('On this device only. Text and passwords are never kept.'),
            value: m.keepHistory,
            onChanged: (v) => m.update(history: v),
          ),
        ], indent: 16),
        const SectionTitle('Known devices'),
        if (m.me.trusted.isEmpty)
          Text('Devices you have confirmed are listed here.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))
        else
          TileGroup([
            for (final id in m.me.trusted)
              ListTile(
                title: Text(m.trustedNames[id] ?? 'Device'),
                subtitle: Text('Key ${id.substring(0, 8)}'),
                trailing: TextButton(onPressed: () => m.forget(id), child: const Text('Forget')),
              ),
          ], indent: 16),
      ]);
}
