import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import 'nearby.dart';
import 'scan_page.dart';
import 'shell.dart';

/// Both devices announce themselves and both look, so it does not matter who
/// opens this page first or who picks the other.
class BluetoothPage extends StatefulWidget {
  const BluetoothPage(this.m, {super.key, required this.sending});
  final AppModel m;
  final bool sending;
  @override
  State<BluetoothPage> createState() => _BluetoothPageState();
}

class _BluetoothPageState extends State<BluetoothPage> {
  late final List<SendItem> _items = widget.sending ? List.of(widget.m.tray) : const [];
  Offering? _offer;

  @override
  void initState() {
    super.initState();
    if (widget.sending) _offer = widget.m.offer(_items)..taken.then((_) => _leave());
    if (!widget.m.bluetoothRunning) widget.m.useBluetooth(true);
  }

  void _leave() {
    if (!mounted) return;
    Navigator.pop(context);
    goToActivity(widget.m);
  }

  @override
  void dispose() {
    if (_offer != null) widget.m.withdraw(_offer!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Bluetooth')),
        body: ListenableBuilder(
          listenable: widget.m,
          builder: (context, _) {
            final m = widget.m, found = m.bluetoothDevices;
            return PageBody(title: widget.sending ? 'Choose the other device' : 'Waiting for the other device', children: [
              Text(widget.sending
                  ? 'Open Receive, then Bluetooth on the other device.'
                  : 'Open Send, then Bluetooth on the other device. Pick either one from the other.'),
              const SizedBox(height: 16),
              if (m.bluetoothError != null) ...[
                Text(m.bluetoothError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilledButton.tonal(onPressed: () => m.useBluetooth(true), child: const Text('Try again')),
                ),
              ] else ...[
                for (final n in m.bluetoothNotices)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(Icons.info_outline_rounded, size: 20, color: Theme.of(context).colorScheme.error),
                      const SizedBox(width: 8),
                      Expanded(child: Semantics(liveRegion: true, child: Text(n))),
                    ]),
                  ),
                if (m.bluetoothNotices.isNotEmpty) ...[
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FilledButton.tonal(onPressed: m.restartBluetooth, child: const Text('Start Bluetooth again')),
                  ),
                  const SizedBox(height: 12),
                ],
                Card(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Nearby(
                      m: m,
                      devices: found,
                      looking: ('Looking for the other device', 'Keep the two within a few steps of each other.'),
                      note: (f) {
                        final far = f.ble!.rssi > -60 ? 'Very close' : f.ble!.rssi > -80 ? 'Nearby' : 'Further away';
                        return (far, far);
                      },
                      onTap: (f, _) {
                        _leave();
                        widget.sending ? m.sendTo(f) : m.fetchFrom(f);
                      },
                    ),
                  ),
                ),
              ],
            ]);
          },
        ),
      );
}
