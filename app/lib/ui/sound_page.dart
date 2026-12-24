import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'add_items.dart' show noMicrophone;
import 'fields.dart';
import 'look.dart';
import 'motion.dart';
import 'scan_page.dart';
import 'scenes.dart';
import 'shell.dart';

/// Tests set this, because they bring their own player.
@visibleForTesting
bool? canPlaySound;

class SoundSendPage extends StatefulWidget {
  const SoundSendPage(this.m, {super.key});
  final AppModel m;
  @override
  State<SoundSendPage> createState() => _SoundSendPageState();
}

class _SoundSendPageState extends State<SoundSendPage> {
  /// The player of the sound that is running. Each Play gets its own, so one
  /// that was stopped can neither go on beside the next nor disturb it.
  AudioPlayer? _player;
  static int _runs = 0;
  late final List<SendItem> _items = List.of(widget.m.tray);
  SoundProfile _p = SoundProfile.standard;
  bool _playing = false;
  int _round = 0;
  String? _pass, _error;
  Duration? _each;

  /// A Linux without the system's sound parts would end the whole app as soon
  /// as a player is made, so that is looked at first.
  static final bool _canPlay = !Platform.isLinux || _gstreamer();
  static bool _gstreamer() {
    try {
      final g = ffi.DynamicLibrary.open('libgstreamer-1.0.so.0');
      g.lookupFunction<ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>), int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>)>(
          'gst_init_check')(ffi.nullptr, ffi.nullptr, ffi.nullptr);
      final find = g.lookupFunction<ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Uint8>), ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Uint8>)>(
          'gst_element_factory_find');
      final name = 'playbin'.toNativeUtf8();
      final found = find(name.cast()) != ffi.nullptr;
      malloc.free(name);
      return found;
    } catch (_) {
      return false;
    }
  }

  late double _volume = widget.m.soundVolume;

  /// Near-silent is hard to hear for people and phones alike, so turning it
  /// down would only break it.
  bool get _canTurnDown => _p != SoundProfile.quiet;
  double get _gain => _canTurnDown ? soundGain(_volume) : 1;

  /// Heard at once, also in the middle of a sound.
  void _turn(double v) {
    setState(() => _volume = v);
    _player?.setVolume(_gain).ignore();
  }

  bool get _needsPass => _items.any((i) => i.kind.isSecret) && _pass == null;

  @override
  void dispose() {
    screenOn(false);
    _end();
    super.dispose();
  }

  Future<void> _play() async {
    if (!(canPlaySound ?? _canPlay)) {
      return setState(() => _error = 'this Linux has no GStreamer base plugins. Install gstreamer1.0-plugins-base and gstreamer1.0-plugins-good.');
    }
    if (_needsPass) {
      final p = await askText(context, title: 'Passphrase', label: 'The other device will ask for it', action: 'Lock');
      if (p == null || p.isEmpty) return;
      _pass = p;
    }
    if (!mounted || _playing) return;
    final player = _player = AudioPlayer();
    final run = _runs++;
    final files = <File>{};
    bool current() => mounted && identical(_player, player);
    setState(() {
      _playing = true;
      _error = null;
      _round = 0;
    });
    try {
      await screenOn(true);
      final data = await Bundle.pack(_items, passphrase: _pass);
      final tx = SoundSender(data, _p);
      if (!current()) return;
      setState(() => _each = tx.duration);
      final dir = await getTemporaryDirectory();
      // The whole message, then extra packets that fill whatever was missed.
      final step = min(tx.packets, 20);
      for (var at = 0; current(); at += step) {
        final wav = await compute(_render, (tx, at, step));
        final f = File('${dir.path}/ut-sound-$run-${at ~/ step % 2}.wav');
        files.add(f);
        await f.writeAsBytes(wav);
        if (!current()) break;
        setState(() => _round = at ~/ tx.packets);
        final done = player.onPlayerComplete.first..ignore();
        await player.play(DeviceFileSource(f.path), volume: _gain);
        await done.timeout(const Duration(minutes: 5));
      }
    } catch (e) {
      // Stopping cuts the player off in the middle, which is not a problem.
      if (current()) {
        setState(() => _error = switch (e) {
              PlatformException() || AudioPlayerException() || TimeoutException() =>
                "this device's player stopped working. Press Play to start again.",
              _ => AppModel.readable(e),
            });
      }
    } finally {
      if (current()) {
        setState(() => _playing = false);
        unawaited(screenOn(false));
        await _end();
      }
      for (final f in files) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }

  /// Silences the running sound and lets go of its player.
  Future<void> _end() async {
    final p = _player;
    _player = null;
    try {
      await p?.dispose();
    } catch (_) {}
  }

  static Uint8List _render((SoundSender, int, int) a) => a.$1.wav(a.$2, a.$3);

  Future<void> _halt() async {
    setState(() => _playing = false);
    unawaited(screenOn(false));
    await _end();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Send by sound')),
        body: PageBody(title: _playing ? 'Playing' : 'Play it to the other device', children: [
          Text(_playing
              ? 'Keep the devices close${_canTurnDown ? '' : ' and turn this device all the way up'}. ${_each == null ? '' : 'Each round takes ${max(1, _each!.inSeconds)} s. '}'
                  '${_round > 0 ? 'Round ${_round + 1}, filling gaps. ' : ''}Stop when the other device has it.'
              : 'Open Receive, then Listen for sound on the other device, then press Play.'),
          const SizedBox(height: 24),
          SoundWave(playing: _playing),
          const SizedBox(height: 24),
          SegmentedButton<SoundProfile>(
            segments: [for (final p in SoundProfile.all) ButtonSegment(value: p, label: Text(p.name))],
            selected: {_p},
            // The tick would break "Standard" in two on a narrow phone.
            showSelectedIcon: false,
            onSelectionChanged: _playing ? null : (s) => setState(() => _p = s.first),
          ),
          const SizedBox(height: 8),
          Text(switch (_p) {
            SoundProfile.robust => 'Slowest and hardest to disturb.',
            SoundProfile.quiet => 'Pitched above what most adults hear. Some phones cannot play or hear it. Always at full volume, or it would not arrive.',
            _ => 'A good balance for a normal room.',
          }),
          Fold(
            open: _canTurnDown,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 16),
              Row(children: [
                const Text('Volume'),
                Expanded(
                  child: Slider(
                    value: _volume,
                    min: kMinSoundVolume,
                    divisions: 8,
                    label: '${(_volume * 100).round()}%',
                    semanticFormatterCallback: (v) => 'Volume ${(v * 100).round()}%',
                    onChanged: _turn,
                    onChangeEnd: (v) => widget.m.update(soundVolume: v),
                  ),
                ),
                Text('${(_volume * 100).round()}%'),
              ]),
              const Text("Comes on top of this device's own volume. If the other device misses parts, turn it up or move closer."),
            ]),
          ),
          const SizedBox(height: 24),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: _playing ? _halt : _play,
              icon: AnimatedSwitcher(
                duration: calm(context) ? Duration.zero : quick,
                transitionBuilder: (w, a) => ScaleTransition(scale: a, child: w),
                child: Icon(_playing ? Icons.stop_rounded : Icons.play_arrow_rounded, key: ValueKey(_playing)),
              ),
              label: Text(_playing ? 'Stop' : 'Play'),
            ),
          ),
          if (_error != null)
            Padding(padding: const EdgeInsets.only(top: 16), child: Text('Sound could not be played: $_error')),
        ]),
      );
}

class SoundListenPage extends StatefulWidget {
  const SoundListenPage(this.m, {super.key});
  final AppModel m;
  @override
  State<SoundListenPage> createState() => _SoundListenPageState();
}

class _SoundListenPageState extends State<SoundListenPage> {
  final _rec = AudioRecorder();
  // All three kinds are heard at once, so the receiver has nothing to set.
  final _rx = [for (final p in SoundProfile.all) SoundReceiver(p)];
  StreamSubscription<Uint8List>? _sub;
  String? _error;
  int _odd = -1;
  bool _done = false;
  Timer? _wait;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  Future<void> _listen() async {
    try {
      if (!await _rec.hasPermission()) throw ChannelClosed('Allow the microphone to listen');
      final s = await _rec.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: kSampleRate,
        numChannels: 1,
        // Voice clean-up would remove exactly the tones we need.
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
      ));
      if (!mounted) return;
      await screenOn(true);
      _sub = s.listen(
        _onAudio,
        onError: (Object e) => setState(() => _error = AppModel.readable(e)),
        onDone: _silent,
      );
      _wait = Timer(const Duration(seconds: 4), _silent);
    } catch (e) {
      if (mounted) setState(() => _error = AppModel.readable(e));
    }
  }

  void _silent() {
    if (mounted && !_done) setState(() => _error = noMicrophone);
  }

  void _onAudio(Uint8List b) {
    if (_done || !mounted) return;
    _wait?.cancel();
    _error = null;
    if (_odd >= 0) b = Uint8List.fromList([_odd, ...b]);
    _odd = b.length.isOdd ? b.last : -1;
    if (b.length.isOdd) b = Uint8List.sublistView(b, 0, b.length - 1);
    for (final r in _rx) {
      r.addPcm16(b);
      if (r.result != null) {
        _done = true;
        _sub?.cancel();
        finishLight(context, widget.m, r.result!, 'Sound');
        return;
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    _wait?.cancel();
    _sub?.cancel();
    _rec.dispose();
    screenOn(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final best = _rx.reduce((a, b) => b.progress > a.progress ? b : a);
    final level = (_rx.first.level * 6).clamp(0.0, 1.0);
    return Scaffold(
      appBar: AppBar(title: const Text('Listen for sound')),
      body: PageBody(title: best.heard > 0 ? 'Receiving' : 'Listening', children: [
        if (_error != null)
          Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
        else ...[
          Text(best.heard > 0 ? '${(best.progress * 100).floor()}% heard' : 'Press Play on the other device and keep it close.'),
          const SizedBox(height: 32),
          Semantics(label: 'Microphone level', value: '${(level * 100).round()}%', child: HeardWave(level)),
          const SizedBox(height: 32),
          Fold(open: best.heard > 0, child: SmoothBar(best.progress, color: Look.of(context).into)),
        ],
      ]),
    );
  }
}
