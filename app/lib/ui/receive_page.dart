import 'dart:math';

import 'package:flutter/material.dart';

import '../model.dart';
import 'bluetooth_page.dart';
import 'cable_page.dart';
import 'code_page.dart';
import 'light_page.dart';
import 'look.dart';
import 'motion.dart';
import 'nfc_page.dart';
import 'scan_page.dart';
import 'scenes.dart';
import 'shell.dart';
import 'sound_page.dart';

class ReceivePage extends StatelessWidget {
  const ReceivePage(this.m, {super.key});
  final AppModel m;

  @override
  Widget build(BuildContext context) {
    void open(Widget p) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => p));
    final t = Theme.of(context), l = Look.of(context), on = m.visible;
    return PageBody(title: 'Receive', about: on ? 'Nothing to do here. Things arrive once you accept them.' : 'Turn this on to be found.', children: [
      Card(
        child: Column(children: [
          SizedBox(
            height: 196,
            width: double.infinity,
            child: Stack(alignment: Alignment.center, children: [
              Positioned.fill(
                child: on
                    ? Moving(
                        // Calls out for a while, then rests until something changes.
                        until: 120,
                        still: 2.4,
                        paint: (c, s, x, l) {
                          c.clipRect(Offset.zero & s);
                          final at = s.center(Offset.zero), far = max(s.width / 2, 220.0);
                          final p = Paint()
                            ..style = PaintingStyle.stroke
                            ..strokeWidth = 1.2;
                          for (var r = 70.0; r < far; r += 34) {
                            ring(c, at, r, p..color = l.track.withValues(alpha: .75 * (1 - r / far)));
                          }
                          rings(c, at, x, l.into, from: 40, to: far, gap: 1.2, strength: 1 - ((x - 117) / 3).clamp(0, 1));
                        },
                      )
                    : const SizedBox(),
              ),
              AnimatedContainer(
                duration: calm(context) ? Duration.zero : normal,
                width: 84,
                height: 84,
                decoration: BoxDecoration(color: on ? l.into : l.track, shape: BoxShape.circle),
                child: Icon(osIcon(m.me.device.os), size: 38, color: on ? l.onInto : t.colorScheme.onSurfaceVariant),
              ),
            ]),
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.fromLTRB(20, 0, 16, 12),
            title: SwapText(on ? 'Ready as "${m.me.device.name}"' : 'Hidden from nearby devices', style: t.textTheme.titleMedium),
            subtitle: Text(on
                ? '${m.bluetoothRunning ? 'Devices nearby' : 'Devices on this network'} can find you. You approve each transfer.'
                : 'Others can still reach you with a code.'),
            value: on,
            onChanged: (v) => m.update(show: v),
          ),
        ]),
      ),
      const SectionTitle('Other ways'),
      TileGroup([
        WayTile(
          icon: Icons.qr_code_scanner_rounded,
          title: 'Scan a code',
          note: 'Pairing codes, links, and files sent by light. Or pair by ${m.caps.nfcRead ? 'NFC, ' : ''}Bluetooth or sound',
          onTap: () => open(ScanPage(m, sending: false)),
        ),
        WayTile(
          icon: Icons.flare_rounded,
          title: 'Face to face',
          note: 'Light between two screens and their front cameras',
          onTap: () => open(FaceToFacePage(m)),
        ),
        WayTile(
          icon: Icons.wifi_rounded,
          title: 'Show my code',
          note: 'Anyone who scans it can send to you, even without the app. Or pair by ${m.caps.nfcCard ? 'NFC, ' : ''}Bluetooth or sound',
          onTap: () => open(CodePage(m, sending: null)),
        ),
        WayTile(
          icon: Icons.cable_rounded,
          title: 'Cable',
          note: 'USB to or from a phone',
          onTap: () => open(CablePage(m, sending: false)),
        ),
        WayTile(
          icon: Icons.bluetooth_rounded,
          title: 'Bluetooth',
          note: 'Pairs by Bluetooth, then receives over Wi-Fi when it can',
          onTap: () => open(BluetoothPage(m, sending: false)),
        ),
        if (m.caps.nfcRead || m.caps.nfcCard)
          WayTile(
            icon: Icons.contactless_outlined,
            title: 'Tap phones together',
            note: 'Pairs by NFC, then receives over Wi-Fi',
            onTap: () => open(NfcPage(m, sending: false)),
          ),
        WayTile(
          icon: Icons.graphic_eq_rounded,
          title: 'Listen for sound',
          note: 'Picks up text played by another device',
          onTap: () => open(SoundListenPage(m)),
        ),
      ]),
    ]);
  }
}
