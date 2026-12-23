import 'dart:io';

import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'motion.dart';
import 'scan_page.dart';
import 'scenes.dart';
import 'shell.dart';

/// Both devices open this page, one on Send and one on Receive. Which of them
/// has to start is decided by the cable, not by the people.
class CablePage extends StatefulWidget {
  const CablePage(this.m, {super.key, required this.sending});
  final AppModel m;
  final bool sending;
  @override
  State<CablePage> createState() => _CablePageState();
}

class _CablePageState extends State<CablePage> {
  late final List<SendItem> _items = widget.sending ? List.of(widget.m.tray) : const [];
  Offering? _offer;
  String _status = '';
  bool _done = false;

  @override
  void initState() {
    super.initState();
    if (widget.sending) {
      _offer = widget.m.offer(_items)..taken.then((_) => _leave());
    }
    widget.m.cable(
      _items,
      open: () => mounted && !_done,
      status: (t) {
        if (mounted && t != _status) setState(() => _status = t);
      },
      started: _leave,
    );
  }

  void _leave() {
    if (_done || !mounted) return;
    _done = true;
    Navigator.pop(context);
    goToActivity(widget.m);
  }

  @override
  void dispose() {
    if (_offer != null) widget.m.withdraw(_offer!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final other = widget.sending ? 'Receive' : 'Send';
    return Scaffold(
      appBar: AppBar(title: const Text('Cable')),
      body: PageBody(title: widget.sending ? 'Send over the cable' : 'Receive over the cable', children: [
        Text('1. Connect the two devices with a USB cable.\n2. On the other one, open $other, then Cable.'),
        const SizedBox(height: 24),
        Moving(height: 150, still: 2, paint: (g, s, t, l) => cableScene(g, s, t, l, sending: widget.sending, fill: c.surface)),
        const SizedBox(height: 16),
        Semantics(
          liveRegion: true,
          child: SwapText(_status.isEmpty ? 'Waiting for the other device' : _status,
              align: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
        ),
        const SizedBox(height: 24),
        Text(
          Platform.isIOS
              ? 'Works with a computer or an Android phone. For another iPhone, choose it under Nearby devices: the two connect directly, even without Wi-Fi.'
              : Platform.isAndroid
              ? 'Works with a computer, another Android phone or an iPhone. If two phones only charge, turn the cable around.'
              : Platform.isWindows
              ? 'For an iPhone, Windows needs the Apple Devices app or iTunes. If an Android phone is not found, turn on USB tethering in its settings, under hotspot. The cable then works as a network and the phone appears under Nearby devices.'
              : 'Works with Android and iPhone. Two computers can use a network cable instead: they appear under Nearby devices.',
          style: TextStyle(color: c.onSurfaceVariant),
        ),
        if (Platform.isAndroid)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('If a Windows computer does not find this phone, turn on USB tethering. The cable then works as a network, and the computer appears under Nearby devices.',
                  style: TextStyle(color: c.onSurfaceVariant)),
              TextButton(onPressed: () => Native.call<void>('tetherSettings'), child: const Text('Open tethering settings')),
            ]),
          ),
        if (!Native.isPhone && !UsbAccessory.available)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(Platform.isMacOS
                ? 'For Android phones, install libusb first (brew install libusb).'
                : 'For Android phones, install libusb-1.0 first.'),
          ),
      ]),
    );
  }
}
