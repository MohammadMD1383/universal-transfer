import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import '../sound.dart';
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

  /// The page came to the front, or something covers it now.
  void inFront(bool front) {}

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
    inFront(front);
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
    if (_front && state == AppLifecycleState.resumed) inFront(true);
    if (_front && state == AppLifecycleState.paused) inFront(false);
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
  const PairHere(this.m, {super.key, required this.sending, this.ready = true});
  final AppModel m;

  /// Whether this device can be reached yet. The temporary network takes a
  /// moment.
  final bool ready;

  /// Null when this device wants to receive.
  final List<SendItem>? sending;
  @override
  State<PairHere> createState() => _PairHereState();
}

class _PairHereState extends State<PairHere> with WidgetsBindingObserver, _Touch {
  Offering? _offer;
  final _sound = SoundLoop();
  bool _playing = false;
  int _playRun = 0;
  String? _mute;

  Future<void> _play() async {
    final run = ++_playRun;
    setState(() {
      _playing = true;
      _mute = null;
    });
    try {
      _sound.gain = soundGain(m.soundVolume);
      // About a minute. Forgotten, it would play on in an empty room.
      await _sound.play(() async => SoundSender((await m.soundTicket(sending: items.isNotEmpty)).toSound(), SoundProfile.standard), rounds: 14);
    } catch (e) {
      if (mounted && run == _playRun) _mute = 'Sound could not be played: ${AppModel.readable(e)}';
    } finally {
      if (mounted && run == _playRun) setState(() => _playing = false);
    }
  }

  void _halt() {
    if (!_playing) return;
    _playRun++;
    _playing = false;
    _sound.stop();
    if (mounted) setState(() {});
  }

  /// The other device is there once a question about it covers the page or its
  /// transfer appears.
  @override
  void inFront(bool front) {
    if (!front) scheduleMicrotask(_halt);
  }

  Activity? _last;
  void _watch() {
    final a = m.activity.firstOrNull;
    if (a == _last) return;
    _last = a;
    if (a != null && a.active) _halt();
  }

  @override
  void didUpdateWidget(PairHere old) {
    super.didUpdateWidget(old);
    // What is playing names a network that is gone.
    if (!widget.ready) scheduleMicrotask(_halt);
  }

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
    _last = m.activity.firstOrNull;
    m.addListener(_watch);
  }

  @override
  void dispose() {
    m.removeListener(_watch);
    _sound.stop();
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
            Text('On the other device open $page. ${m.hotspot != null ? 'It then joins the temporary network by itself.' : 'Files still go over Wi-Fi when it can be used.'}'),
            const SizedBox(height: 12),
            TileGroup([
              if (m.caps.nfcCard)
                ListTile(
                  leading: const Icon(Icons.contactless_outlined),
                  title: const Text('NFC'),
                  subtitle: Text(trouble ?? 'Hold the two phones back to back'),
                ),
              _BluetoothTile(m, on: m.visible ? 'Pick "${m.me.device.name}" there' : 'This device is hidden in Settings, so it cannot be picked'),
              ListTile(
                leading: const Icon(Icons.graphic_eq_rounded),
                title: const Text('Sound'),
                subtitle: SwapText(_playing ? 'Playing. Turn the volume up and keep the other device close' : _mute ?? 'The other device hears this one and connects'),
                trailing: TextButton(
                  onPressed: _playing ? _halt : widget.ready ? _play : null,
                  child: Text(_playing ? 'Stop' : 'Play', semanticsLabel: _playing ? 'Stop the sound' : 'Play the sound'),
                ),
              ),
            ]),
          ]);
        },
      );
}

/// Below the camera: the devices that can be picked instead of scanned, and
/// touching or hearing the one that shows the code.
class PairThere extends StatefulWidget {
  const PairThere(this.m, {super.key, required this.sending, required this.onPaired, required this.onHeard});
  final AppModel m;
  final bool sending;

  /// Leaves the page. The transfer goes on without it.
  final VoidCallback onPaired;

  /// A whole message arrived by sound.
  final void Function(Uint8List) onHeard;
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

  SoundEar? _ear;

  /// Listens by itself once the microphone is allowed. Until then a tap asks.
  @override
  void inFront(bool front) {
    if (front) {
      SoundEar.allowed().then((yes) {
        if (yes && mounted && _front) _listen();
      });
    } else {
      _ear?.close();
      _ear = null;
    }
  }

  void _listen() {
    if (_ear != null && _ear!.error == null) return;
    _ear?.close();
    late final SoundEar ear;
    ear = SoundEar(
      onHeard: widget.onHeard,
      onChange: () {
        if (mounted && ear == _ear) setState(() {});
      },
    );
    setState(() => _ear = ear);
    ear.listen();
  }

  @override
  void dispose() {
    _ear?.close();
    super.dispose();
  }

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
                ListTile(
                  leading: const Icon(Icons.graphic_eq_rounded),
                  title: const Text('Sound'),
                  subtitle: SwapText(switch (_ear) {
                    null => 'Tap here to listen for the other device',
                    SoundEar(:final error?) => error,
                    SoundEar(:final best) when best.heard > 0 => '${(best.progress * 100).floor()}% heard',
                    _ => 'Listening. Press Play on the other device',
                  }),
                  onTap: _ear == null || _ear!.error != null ? _listen : null,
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
