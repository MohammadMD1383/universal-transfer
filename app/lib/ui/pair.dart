import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'motion.dart';
import 'shell.dart';

/// Waits for a touch by NFC for as long as the page is in front. Questions on
/// top of it use NFC themselves, so it gives way to them and returns after.
mixin _Touch<T extends StatefulWidget> on State<T>, WidgetsBindingObserver {
  AppModel get m;

  /// Whether this phone reads the other one or is read by it.
  bool get reads;

  /// An iPhone covers the page with a window of its own while it reads, so
  /// there it starts with a tap.
  bool get byItself;
  List<SendItem> get items;
  void touched();

  /// Ready to be touched right now.
  bool ready = false;
  String? trouble;
  bool _front = false, _busy = false;
  int _run = 0;
  int? _turn;
  Timer? _soon;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final front = ModalRoute.isCurrentOf(context) ?? true;
    if (front == _front) return;
    _front = front;
    if (front) {
      // The last answer of a question may still be on its way by touch.
      _again(const Duration(seconds: 1));
    } else {
      _rest();
    }
  }

  /// Android forgets who answers as a card when the app leaves the screen.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _again(Duration.zero);
  }

  void _again(Duration wait) {
    if (!byItself || !_front || _busy) return;
    _soon?.cancel();
    _soon = Timer(wait, waitForTouch);
  }

  void _rest() {
    _soon?.cancel();
    if (_busy) return;
    _run++;
    ready = false;
    if (_turn != null) cancelNfc(turn: _turn);
    _turn = null;
  }

  Future<void> waitForTouch() async {
    if (!mounted || _busy) return;
    final n = ++_run;
    bool mine() => mounted && n == _run;
    try {
      final talk = m.overNfc(
        reader: reads,
        everything: false,
        items: items,
        onReady: () {
          if (mine()) {
            setState(() {
              ready = true;
              trouble = null;
            });
          }
        },
        onTouch: () {
          if (!mine()) return;
          _busy = true;
          HapticFeedback.mediumImpact();
          touched();
        },
      );
      _turn = nfcTurn;
      await talk;
    } catch (e) {
      if (mine()) trouble = AppModel.readable(e);
    }
    if (!mine()) return;
    setState(() => _busy = ready = false);
    // For the next phone, or once NFC has been switched on.
    _again(const Duration(seconds: 3));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rest();
    super.dispose();
  }
}

/// Beside the code this device shows: the ways to connect to it without a
/// camera. The other device has its scanner open.
class PairHere extends StatefulWidget {
  const PairHere(this.m, {super.key, required this.sending});
  final AppModel m;

  /// Null when this device wants to receive.
  final List<SendItem>? sending;
  @override
  State<PairHere> createState() => _PairHereState();
}

class _PairHereState extends State<PairHere> with WidgetsBindingObserver, _Touch {
  Offering? _offer;

  @override
  AppModel get m => widget.m;
  @override
  bool get reads => false;
  @override
  bool get byItself => m.caps.nfcCard;
  @override
  List<SendItem> get items => widget.sending ?? const [];
  @override
  void touched() {} // The transfer appears on the same page.

  @override
  void initState() {
    super.initState();
    if (items.isNotEmpty) _offer = m.offer(items);
  }

  @override
  void dispose() {
    if (_offer != null) m.withdraw(_offer!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: m,
        builder: (context, _) {
          final page = items.isEmpty ? 'Send, then "Scan their code"' : 'Receive, then "Scan a code"';
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SectionTitle('Or pair without the camera'),
            Text('On the other device open $page. Files still go over Wi-Fi when it can be used.'),
            const SizedBox(height: 12),
            TileGroup([
              if (m.caps.nfcCard)
                ListTile(
                  leading: const Icon(Icons.contactless_outlined),
                  title: const Text('NFC'),
                  subtitle: Text(trouble ?? 'Hold the two phones back to back'),
                ),
              _BluetoothTile(m, on: m.visible ? 'Pick "${m.me.device.name}" there' : 'This device is hidden in Settings, so it cannot be picked'),
            ]),
          ]);
        },
      );
}

/// Below the camera: the devices that can be picked instead of scanned, and
/// touching the phone that shows the code.
class PairThere extends StatefulWidget {
  const PairThere(this.m, {super.key, required this.sending, required this.onPaired});
  final AppModel m;
  final bool sending;

  /// Leaves the page. The transfer goes on without it.
  final VoidCallback onPaired;
  @override
  State<PairThere> createState() => _PairThereState();
}

class _PairThereState extends State<PairThere> with WidgetsBindingObserver, _Touch {
  @override
  AppModel get m => widget.m;
  @override
  bool get reads => true;
  @override
  bool get byItself => m.caps.nfcRead && !Platform.isIOS;
  @override
  late final List<SendItem> items = widget.sending ? List.of(m.tray) : const [];
  @override
  void touched() => widget.onPaired();

  void _pick(Device d) {
    widget.onPaired();
    widget.sending ? m.sendTo(d) : m.fetchFrom(d);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: m,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const SizedBox(height: 12),
              TileGroup([
                if (m.caps.nfcRead)
                  ListTile(
                    leading: const Icon(Icons.contactless_outlined),
                    title: const Text('NFC'),
                    subtitle: Text(trouble ?? (byItself ? 'Or hold the two phones back to back' : 'Or tap here, then hold the two phones together')),
                    onTap: byItself ? null : waitForTouch,
                  ),
                for (final d in m.devices)
                  ListTile(
                    leading: Icon(osIcon(d.os), color: Theme.of(context).colorScheme.primary),
                    title: Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(d.net != null ? 'On this network' : 'Found by Bluetooth'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _pick(d),
                  ),
                if (!m.bluetoothRunning || m.devices.isEmpty) _BluetoothTile(m, on: 'Looking for the other device'),
              ]),
            ]),
          ),
        ),
      );
}

class _BluetoothTile extends StatelessWidget {
  const _BluetoothTile(this.m, {required this.on});
  final AppModel m;

  /// What to say while Bluetooth works.
  final String on;
  @override
  Widget build(BuildContext context) => ListTile(
        leading: const Icon(Icons.bluetooth_rounded),
        title: const Text('Bluetooth'),
        subtitle: SwapText(m.bluetoothRunning ? m.bluetoothNotices.firstOrNull ?? on : m.bluetoothError ?? 'Off'),
        trailing: m.bluetoothRunning ? null : TextButton(onPressed: () => m.useBluetooth(true), child: const Text('Turn on')),
      );
}
