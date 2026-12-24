import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:transfer_core/transfer_core.dart';

import 'model.dart';
import 'platform.dart';

const noMicrophone = 'No sound is coming in. Check that this device has a microphone and that it is on.';

/// Tests set this, because they bring their own player.
@visibleForTesting
bool? canPlaySound;

/// A Linux without the system's sound parts would end the whole app as soon
/// as a player is made, so that is looked at first.
final bool _canPlay = !Platform.isLinux || _gstreamer();
bool _gstreamer() {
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

/// Plays one message over and over until it is stopped.
class SoundLoop {
  /// The player of the sound that is running. Each [play] gets its own, so one
  /// that was stopped can neither go on beside the next nor disturb it.
  AudioPlayer? _player;
  static int _runs = 0;
  bool get playing => _player != null;

  /// How loud, heard at once.
  double get gain => _gain;
  double _gain = 1;
  set gain(double v) {
    _gain = v;
    _player?.setVolume(v).ignore();
  }

  /// Completes when it was stopped, or after [rounds] of the whole message.
  /// An error is one to show, and none comes from being stopped.
  Future<void> play(Future<SoundSender> Function() message, {void Function(SoundSender tx, int round)? onRound, int? rounds}) async {
    if (!(canPlaySound ?? _canPlay)) {
      throw ChannelClosed('this Linux has no GStreamer base plugins. Install gstreamer1.0-plugins-base and gstreamer1.0-plugins-good.');
    }
    await stop();
    final player = _player = AudioPlayer();
    final run = _runs++;
    final files = <File>{};
    bool current() => identical(_player, player);
    try {
      await screenOn(true);
      final tx = await message();
      if (!current()) return;
      onRound?.call(tx, 0);
      final dir = await getTemporaryDirectory();
      // The whole message, then extra packets that fill whatever was missed.
      final step = min(tx.packets, 20);
      for (var at = 0; current() && (rounds == null || at < rounds * tx.packets); at += step) {
        final wav = await compute(_render, (tx, at, step));
        final f = File('${dir.path}/ut-sound-$run-${at ~/ step % 2}.wav');
        files.add(f);
        await f.writeAsBytes(wav);
        if (!current()) break;
        onRound?.call(tx, at ~/ tx.packets);
        final done = player.onPlayerComplete.first..ignore();
        await player.play(DeviceFileSource(f.path), volume: _gain);
        await done.timeout(const Duration(minutes: 5));
      }
    } catch (e) {
      // Stopping cuts the player off in the middle, which is not a problem.
      if (!current()) return;
      if (e is PlatformException || e is AudioPlayerException || e is TimeoutException) {
        throw ChannelClosed("this device's player stopped working. Press Play to start again.");
      }
      rethrow;
    } finally {
      if (current()) await stop();
      for (final f in files) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }

  static Uint8List _render((SoundSender, int, int) a) => a.$1.wav(a.$2, a.$3);

  /// Silences the running sound and lets go of its player.
  Future<void> stop() async {
    final p = _player;
    if (p == null) return;
    _player = null;
    unawaited(screenOn(false));
    try {
      await p.dispose();
    } catch (_) {}
  }
}

/// Listens until a whole message has been heard. All three kinds are heard at
/// once, so there is nothing to set.
class SoundEar {
  SoundEar({required this.onHeard, required this.onChange});
  final void Function(Uint8List message) onHeard;

  /// Something arrived, or [error] changed.
  final void Function() onChange;

  final _rec = AudioRecorder();
  final _rx = [for (final p in SoundProfile.all) SoundReceiver(p)];
  StreamSubscription<Uint8List>? _sub;
  Timer? _wait;
  int _odd = -1;
  bool _over = false;

  String? error;
  SoundReceiver get best => _rx.reduce((a, b) => b.progress > a.progress ? b : a);
  double get level => _rx.first.level;

  /// Whether it can listen without a question to the person.
  static Future<bool> allowed() async {
    final r = AudioRecorder();
    try {
      return await r.hasPermission(request: false);
    } catch (_) {
      return false;
    } finally {
      r.dispose().ignore();
    }
  }

  Future<void> listen() async {
    try {
      if (!await _rec.hasPermission()) throw ChannelClosed('Allow the microphone to listen');
      if (_over) return;
      final s = await _rec.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: kSampleRate,
        numChannels: 1,
        // Voice clean-up would remove exactly the tones we need.
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
      ));
      if (_over) return;
      await screenOn(true);
      if (_over) return;
      _sub = s.listen(_onAudio, onError: (Object e) => _say(AppModel.readable(e)), onDone: _silent);
      _wait = Timer(const Duration(seconds: 4), _silent);
    } catch (e) {
      _say(AppModel.readable(e));
    }
  }

  void _silent() => _say(noMicrophone);

  void _say(String e) {
    if (_over) return;
    error = e;
    onChange();
  }

  void _onAudio(Uint8List b) {
    if (_over) return;
    _wait?.cancel();
    error = null;
    if (_odd >= 0) b = Uint8List.fromList([_odd, ...b]);
    _odd = b.length.isOdd ? b.last : -1;
    if (b.length.isOdd) b = Uint8List.sublistView(b, 0, b.length - 1);
    for (final r in _rx) {
      r.addPcm16(b);
      if (r.result != null) {
        close();
        return onHeard(r.result!);
      }
    }
    onChange();
  }

  void close() {
    if (_over) return;
    _over = true;
    _wait?.cancel();
    _sub?.cancel();
    _rec.dispose().ignore();
    screenOn(false);
  }
}
