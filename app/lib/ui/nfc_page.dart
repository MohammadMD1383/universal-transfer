import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'scan_page.dart';
import 'shell.dart';

class NfcPage extends StatefulWidget {
  const NfcPage(this.m, {super.key, required this.sending});
  final AppModel m;
  final bool sending;
  @override
  State<NfcPage> createState() => _NfcPageState();
}

class _NfcPageState extends State<NfcPage> {
  bool _all = false, _touched = false;
  int _run = 0;
  late final List<SendItem> _items = widget.sending ? List.of(widget.m.tray) : const [];

  // One phone must read and the other answer. The sender reads, except that an
  // iPhone can only read and a phone that cannot read must answer.
  late bool _reads = Platform.isIOS || !widget.m.caps.nfcCard || (widget.sending && widget.m.caps.nfcRead);

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final n = ++_run;
    await cancelNfc();
    if (!mounted || n != _run) return;
    await widget.m.overNfc(
      reader: _reads,
      everything: _all,
      items: _items,
      onTouch: () {
        if (!mounted || n != _run) return;
        HapticFeedback.mediumImpact();
        _touched = true;
        Navigator.pop(context);
        goToActivity(widget.m);
      },
    );
  }

  @override
  void dispose() {
    if (!_touched) cancelNfc();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Tap phones together')),
        body: PageBody(title: 'Hold the phones back to back', children: [
          Text(_all
              ? 'Keep them together until it finishes. ${widget.sending ? 'About ${(widget.m.trayBytes / 12000).ceil()} s.' : ''}'
              : 'One short tap connects them. Wi-Fi then carries the data, and a temporary network is created if they share none.'),
          const SizedBox(height: 24),
          Icon(Icons.contactless_outlined, size: 96, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 24),
          TileGroup([
            SwitchListTile(
              title: const Text('Send everything by NFC'),
              subtitle: const Text('For when Wi-Fi is off or not allowed. Slow, best under 1 MB. Set it on both phones.'),
              value: _all,
              onChanged: (v) {
                setState(() => _all = v);
                _start();
              },
            ),
            if (Platform.isAndroid && widget.m.caps.nfcCard && widget.m.caps.nfcRead)
              SwitchListTile(
                title: const Text('This phone starts the tap'),
                subtitle: const Text('Exactly one of the two phones should have this on. An iPhone always starts.'),
                value: _reads,
                onChanged: (v) {
                  setState(() => _reads = v);
                  _start();
                },
              ),
          ]),
        ]),
      );
}
