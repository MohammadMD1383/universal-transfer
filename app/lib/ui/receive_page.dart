import 'dart:io';

import 'package:flutter/material.dart';

import '../model.dart';
import 'bluetooth_page.dart';
import 'code_page.dart';
import 'nfc_page.dart';
import 'scan_page.dart';
import 'shell.dart';
import 'sound_page.dart';

class ReceivePage extends StatelessWidget {
  const ReceivePage(this.m, {super.key});
  final AppModel m;

  @override
  Widget build(BuildContext context) {
    void open(Widget p) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => p));
    final c = Theme.of(context).colorScheme;
    return PageBody(title: 'Receive', children: [
      Card(
        child: ListTile(
          minTileHeight: 72,
          leading: Icon(m.visible ? Icons.wifi_tethering_rounded : Icons.wifi_tethering_off_rounded, color: c.primary),
          title: Text(m.visible ? 'Ready as "${m.me.device.name}"' : 'Hidden from nearby devices'),
          subtitle: Text(m.visible
              ? 'Devices on this network can find you. You approve each transfer.'
              : 'Others can still reach you with a code.'),
          trailing: Switch(value: m.visible, onChanged: (v) => m.update(show: v)),
        ),
      ),
      const SectionTitle('Other ways'),
      TileGroup([
        WayTile(
          icon: Icons.qr_code_scanner_rounded,
          title: 'Scan a code',
          note: 'Pairing codes, links, and files sent by light',
          onTap: () => open(ScanPage(m)),
        ),
        WayTile(
          icon: Icons.qr_code_2_rounded,
          title: 'Show my code',
          note: 'Anyone who scans it can send to you, even without the app',
          onTap: () => open(CodePage(m, sending: null)),
        ),
        WayTile(
          icon: Icons.bluetooth_rounded,
          title: 'Bluetooth',
          note: Platform.isLinux ? 'Finds a phone or computer that is waiting' : 'Lets a nearby device connect',
          onTap: () => open(BluetoothPage(m, sending: false)),
        ),
        if (m.caps.nfcRead || m.caps.nfcCard)
          WayTile(
            icon: Icons.contactless_outlined,
            title: 'Tap phones together',
            note: 'Hold the backs of the phones together',
            onTap: () => open(NfcPage(m, sending: false)),
          ),
        WayTile(
          icon: Icons.graphic_eq_rounded,
          title: 'Listen for sound',
          note: 'Picks up text played by another device',
          onTap: () => open(SoundListenPage(m)),
        ),
      ]),
      const SizedBox(height: 16),
      Text(
        Platform.isIOS
            ? 'With a cable: connect the iPhone to a computer and send from the app there.'
            : 'With a cable: connect the devices and start from the sending one.',
        style: TextStyle(color: c.onSurfaceVariant),
      ),
    ]);
  }
}
