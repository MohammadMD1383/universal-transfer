import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../model.dart';
import '../platform.dart';
import 'send_page.dart';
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
        ]),
        const SectionTitle('Safety'),
        TileGroup([
          SwitchListTile(
            title: const Text('Compare a 4-digit code with new devices'),
            subtitle: const Text('Once per device. Not needed after scanning a code or tapping.'),
            value: m.checkCodes,
            onChanged: (v) => m.update(codes: v),
          ),
          SwitchListTile(
            title: const Text('Accept from known devices without asking'),
            subtitle: const Text('For moving things between your own devices.'),
            value: m.autoAccept,
            onChanged: (v) => m.update(auto: v),
          ),
        ]),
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
          ]),
      ]);
}
