import 'dart:async';

import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../bluetooth.dart';
import '../model.dart';
import 'scan_page.dart';
import 'shell.dart';

/// Sender and receiver both advertise and both look, so it does not matter
/// who opens this page first.
class BluetoothPage extends StatefulWidget {
  const BluetoothPage(this.m, {super.key, required this.sending});
  final AppModel m;
  final bool sending;
  @override
  State<BluetoothPage> createState() => _BluetoothPageState();
}

class _BluetoothPageState extends State<BluetoothPage> {
  List<BleFound> _found = const [];
  String? _error;
  StreamSubscription<List<BleFound>>? _scan;
  Future<void> Function()? _stop;
  late final List<SendItem> _items = widget.sending ? List.of(widget.m.tray) : const [];

  @override
  void initState() {
    super.initState();
    _begin();
  }

  Future<void> _begin() async {
    void fail(Object e) {
      if (mounted) setState(() => _error = AppModel.readable(e));
    }

    if (Bluetooth.canBeFound) {
      try {
        final stop = await Bluetooth.host(widget.m.me.device.name, (ch) {
          widget.m.serve(ch, initiator: false, outgoing: _items).catchError(fail);
        });
        mounted ? _stop = stop : await stop();
      } catch (e) {
        fail(e);
      }
    }
    if (!mounted) return;
    _scan = Bluetooth.scan().listen((l) {
      if (mounted) setState(() => _found = l);
    }, onError: fail);
  }

  @override
  void dispose() {
    _scan?.cancel();
    // A running transfer keeps its link; only new ones stop being accepted.
    final stop = _stop, m = widget.m;
    if (stop != null) {
      void check() => m.activity.any((a) => a.active && a.via == 'Bluetooth')
          ? Timer(const Duration(seconds: 2), check)
          : stop();
      check();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Bluetooth')),
        body: PageBody(title: widget.sending ? 'Choose the other device' : 'Waiting for the other device', children: [
          Text(widget.sending
              ? 'Open Receive, then Bluetooth on the other device.'
              : 'Open Send, then Bluetooth on the other device. Or pick it here.'),
          const SizedBox(height: 16),
          if (_error != null)
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
          else if (_found.isEmpty)
            const LinearProgressIndicator()
          else
            TileGroup([
              for (final f in _found)
                WayTile(
                  icon: Icons.bluetooth_rounded,
                  title: f.name,
                  note: f.rssi > -60 ? 'Very close' : f.rssi > -80 ? 'Nearby' : 'Further away',
                  onTap: () {
                    Navigator.pop(context);
                    goToActivity(widget.m);
                    widget.m.overBluetooth(f, items: _items);
                  },
                ),
            ]),
        ]),
      );
}
