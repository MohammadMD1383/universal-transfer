import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../sound.dart';
import 'fields.dart';
import 'look.dart';
import 'motion.dart';
import 'scan_page.dart';
import 'scenes.dart';
import 'shell.dart';

class SoundSendPage extends StatefulWidget {
  const SoundSendPage(this.m, {super.key});
  final AppModel m;
  @override
  State<SoundSendPage> createState() => _SoundSendPageState();
}

class _SoundSendPageState extends State<SoundSendPage> {
  final _sound = SoundLoop();
  late final List<SendItem> _items = List.of(widget.m.tray);
  SoundProfile _p = SoundProfile.standard;
  bool _playing = false;
  int _round = 0, _run = 0;
  String? _pass, _error;
  Duration? _each;

  late double _volume = widget.m.soundVolume;

  /// Near-silent is hard to hear for people and phones alike, so turning it
  /// down would only break it.
  bool get _canTurnDown => _p != SoundProfile.quiet;
  double get _gain => _canTurnDown ? soundGain(_volume) : 1;

  /// Heard at once, also in the middle of a sound.
  void _turn(double v) {
    setState(() => _volume = v);
    _sound.gain = _gain;
  }

  bool get _needsPass => _items.any((i) => i.kind.isSecret) && _pass == null;

  @override
  void dispose() {
    _sound.stop();
    super.dispose();
  }

  Future<void> _play() async {
    if (_needsPass) {
      final p = await askText(context, title: 'Passphrase', label: 'The other device will ask for it', action: 'Lock');
      if (p == null || p.isEmpty) return;
      _pass = p;
    }
    if (!mounted || _playing) return;
    final run = ++_run;
    setState(() {
      _playing = true;
      _error = null;
      _round = 0;
    });
    try {
      _sound.gain = _gain;
      await _sound.play(
        () async => SoundSender(await Bundle.pack(_items, passphrase: _pass), _p),
        onRound: (tx, n) {
          if (mounted) {
            setState(() {
              _each = tx.duration;
              _round = n;
            });
          }
        },
      );
    } catch (e) {
      if (mounted && run == _run) setState(() => _error = AppModel.readable(e));
    } finally {
      if (mounted && run == _run) setState(() => _playing = false);
    }
  }

  Future<void> _halt() async {
    _run++;
    setState(() => _playing = false);
    await _sound.stop();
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
  late final _ear = SoundEar(
    onChange: () => setState(() {}),
    onHeard: (d) => finishLight(context, widget.m, d, 'Sound'),
  );

  @override
  void initState() {
    super.initState();
    _ear.listen();
  }

  @override
  void dispose() {
    _ear.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final best = _ear.best, error = _ear.error;
    final level = (_ear.level * 6).clamp(0.0, 1.0);
    return Scaffold(
      appBar: AppBar(title: const Text('Listen for sound')),
      body: PageBody(title: best.heard > 0 ? 'Receiving' : 'Listening', children: [
        if (error != null)
          Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error))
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
