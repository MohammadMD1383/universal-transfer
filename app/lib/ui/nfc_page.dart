import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'motion.dart';
import 'scan_page.dart';
import 'scenes.dart';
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
  String? _error;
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
    if (_error != null) setState(() => _error = null);
    await cancelNfc();
    if (!mounted || n != _run) return;
    try {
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
    } catch (e) {
      if (mounted && n == _run) setState(() => _error = AppModel.readable(e));
    }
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
              ? 'Keep them together until it finishes. If they come apart, hold them together again and it continues. ${widget.sending ? 'About ${(widget.m.trayBytes / 12000).ceil()} s.' : ''}'
              : 'Touching connects them, and Wi-Fi then carries the data. If they share no Wi-Fi, keep them together a few seconds longer, until one of them asks to join a temporary network.${Platform.isIOS && !widget.sending ? ' On the Android phone, turn off "This phone starts the tap".' : ''}'),
          const SizedBox(height: 24),
          Moving(height: 170, still: 1.5, paint: (c, s, t, l) => touchScene(c, s, t, l, fill: Theme.of(context).colorScheme.surface)),
          const SizedBox(height: 24),
          if (_error != null) ...[
            Reveal(key: ValueKey(_error), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(onPressed: _start, child: const Text('Try again')),
            ),
            const SizedBox(height: 16),
          ],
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
                subtitle: const Text('Exactly one of the two phones should have this on. Turn it off if the other one is an iPhone, which always starts.'),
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
