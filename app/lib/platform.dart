import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// What the phone's hardware and system allow. All false on desktop.
class NativeCaps {
  const NativeCaps([this._m = const {}]);
  final Map<Object?, Object?> _m;
  bool _b(String k) => _m[k] == true;
  bool get hotspot => _b('hotspot');
  bool get joinWifi => _b('joinWifi');
  bool get nfcRead => _b('nfcRead');
  bool get nfcCard => _b('nfcCard');
  bool get usb => _b('usb');
  bool get appleP2p => _b('appleP2p');
  bool get apps => _b('apps');
  bool get contacts => _b('contacts');

  /// Such as "Pixel 9", so that two phones do not carry the same name.
  String? get model => _m['model'] as String?;
}

/// [settings]: the system no longer shows the question, only its settings help.
enum PermissionState { allowed, ask, settings }

/// Something the person can allow the app to use. Which there are is decided
/// by Permissions.kt and Permissions.swift.
class Permission {
  const Permission(this.id, this.state);
  final String id;
  final PermissionState state;
}

/// The one bridge to Kotlin (MainActivity.kt) and Swift (AppDelegate.swift).
class Native {
  static const _m = MethodChannel('universal_transfer/native');
  static const _e = EventChannel('universal_transfer/events');
  static bool get isPhone => Platform.isAndroid || Platform.isIOS;
  static bool get _present => isPhone || Platform.isMacOS || pretend;

  /// Lets tests stand in for the phone's side.
  @visibleForTesting
  static bool pretend = false;

  static final Stream<Map<Object?, Object?>> events = _present
      ? _e.receiveBroadcastStream().map((e) => e as Map<Object?, Object?>).asBroadcastStream()
      : const Stream.empty();

  static Stream<Map<Object?, Object?>> on(String kind) => events.where((e) => e['e'] == kind);

  static Future<T?> call<T>(String name, [Map<String, Object?>? args]) =>
      _present ? _m.invokeMethod<T>(name, args) : Future.value();

  static Future<NativeCaps> caps() async {
    if (!_present) return const NativeCaps();
    try {
      return NativeCaps(await _m.invokeMapMethod<Object?, Object?>('caps') ?? const {});
    } catch (_) {
      return const NativeCaps();
    }
  }

  /// Windows and Linux have none.
  static bool get hasPermissions => _present;

  static Future<List<Permission>> permissions() async {
    try {
      return [
        for (final p in await call<List<Object?>>('permissions') ?? const [])
          if (p case {'id': final String id, 'state': final String s}) Permission(id, PermissionState.values.byName(s)),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Shows the system's question.
  static Future<PermissionState> askPermission(String id) async =>
      PermissionState.values.byName((await call<String>('askPermission', {'id': id}))!);

  static Future<void> permissionSettings() => call<void>('permissionSettings');

  /// Copies a finished file where other apps can see it (Downloads on Android).
  static Future<String?> export(String path, String name) =>
      Platform.isAndroid ? call<String>('export', {'path': path, 'name': name}) : Future.value();

  static Future<void> keepAwake(bool on, [String text = '']) async {
    try {
      await call<void>('keepAwake', {'on': on, 'text': text});
    } catch (_) {}
  }

  /// Android hands out folders and shared files as content addresses.
  static SendItem contentItem(Map<Object?, Object?> m) {
    final name = m['name']! as String, uri = m['uri'] as String?;
    final dir = m['dir'] == true;
    // On an iPhone these are ordinary paths that the person has opened for us.
    final path = !dir && Platform.isIOS && (uri?.startsWith('file:') ?? false) ? Uri.parse(uri!).toFilePath() : null;
    return SendItem(
      kind: dir ? ItemKind.folder : kindForFile(name),
      name: name,
      size: (m['size'] as int?) ?? 0,
      modified: m['modified'] == null ? null : DateTime.fromMillisecondsSinceEpoch(m['modified']! as int),
      open: (start) => dir
          ? const Stream.empty()
          : path != null
          ? File(path).openRead(start)
          : _content(uri!, start),
      // An open file's number lets several connections read it at once. Not
      // every app that shares something can give one.
      lane: path != null
          ? LaneSource.path(path)
          : dir || !Platform.isAndroid
          ? null
          : LaneSource(
              () async => (path: null, fd: await call<int>('contentFd', {'uri': uri})),
              (fd) => call<void>('closeFd', {'fd': fd}),
            ),
    );
  }

  static Stream<List<int>> _content(String uri, int start) async* {
    final id = await call<int>('openContent', {'uri': uri, 'start': start});
    try {
      while (true) {
        final b = await call<Uint8List>('readContent', {'id': id, 'n': 256 * 1024});
        if (b == null || b.isEmpty) return;
        yield b;
      }
    } finally {
      await call<void>('closeContent', {'id': id});
    }
  }
}

/// Counts who asked for NFC last. The phone has only one, and whoever had it
/// before must not switch it off for the next.
int get nfcTurn => _nfcTurn;
int _nfcTurn = 0;

/// Ends the wait of a card that was never touched.
void Function()? _unwait;

int _takeNfc() {
  _unwait?.call();
  _unwait = null;
  return ++_nfcTurn;
}

/// This phone answering as an NFC card. Android only. [onReady] says that it
/// can be touched now. Never completes when someone else takes NFC over.
Future<NfcCardChannel> openNfcCard({void Function()? onReady, void Function()? onTouch}) async {
  final turn = _takeNfc();
  final done = Completer<NfcCardChannel>();
  NfcCardChannel? ch;
  var used = false;
  late final StreamSubscription<Map<Object?, Object?>> sub;
  sub = Native.events.listen((e) {
    if (e['e'] == 'apdu') {
      final a = e['data']! as Uint8List;
      if (NfcCardChannel.isSelect(a)) {
        // An iPhone selects the app once by itself and once for us, so a
        // second request before any data belongs to the same touch.
        if (ch != null) {
          if (used) ch!.lost();
          Native.call<void>('nfcReply', {'data': NfcCardChannel.selected});
          return;
        }
        final fresh = ch = NfcCardChannel(onClose: () async {
          await sub.cancel();
          if (turn == _nfcTurn) await Native.call<void>('nfcCard', {'on': false});
        });
        _unwait = null;
        onTouch?.call();
        Native.call<void>('nfcReply', {'data': NfcCardChannel.selected});
        if (!done.isCompleted) done.complete(fresh);
      } else if (ch != null) {
        used = true;
        Native.call<void>('nfcReply', {'data': ch!.handle(a)});
      }
    } else if (e['e'] == 'nfcCardLost') {
      ch?.lost();
    }
  });
  _unwait = () => sub.cancel();
  await Native.call<void>('nfcCard', {'on': true});
  if (turn == _nfcTurn) onReady?.call();
  return done.future;
}

/// With [turn], only while NFC still belongs to it.
Future<void> cancelNfc({int? turn}) async {
  if (turn != null && turn != _nfcTurn) return;
  _takeNfc();
  try {
    // Both at once, so that neither comes after someone's next start.
    await Future.wait([
      Native.call<void>('nfcCard', {'on': false}),
      Native.call<void>('nfcReader', {'on': false}),
    ]);
  } catch (_) {}
}

/// This phone reading the other one. Android and iPhone. A touched card that
/// is not the app, such as a bank card, is an error and not a touch. Never
/// completes when someone else takes NFC over.
Future<NfcReaderChannel> openNfcReader({void Function()? onReady, void Function()? onTouch}) async {
  final turn = _takeNfc();
  final tag = Native.on('nfcTag').firstWhere((_) => turn == _nfcTurn);
  await Native.call<void>('nfcReader', {'on': true});
  if (turn == _nfcTurn) onReady?.call();
  final t = await tag;
  if (t['error'] != null) throw ChannelClosed('${t['error']}');
  final max = ((t['max'] as int?) ?? 250).clamp(64, 4000);
  final c = NfcReaderChannel(
    (a) async => (await Native.call<Uint8List>('nfcSend', {'data': a})) ?? Uint8List(0),
    maxSend: max,
    maxReceive: max,
    onClose: () async {
      if (turn == _nfcTurn) await Native.call<void>('nfcReader', {'on': false});
    },
  );
  await c.start();
  onTouch?.call();
  return c;
}

/// Two phones that are already connected show each other, by touch, that
/// nobody is in between. Completes with the answer once they have touched.
Future<bool> proveByTouch(Uint8List proof, {required bool reader}) async {
  final ch = reader ? await openNfcReader() : await openNfcCard();
  final r = ChannelReader(ch);
  try {
    if (reader) await ch.write(proof);
    final other = await r.read(proof.length).timeout(const Duration(seconds: 10));
    if (!reader) await ch.write(proof);
    var diff = 0;
    for (var i = 0; i < proof.length; i++) {
      diff |= proof[i] ^ other[i];
    }
    return diff == 0;
  } finally {
    // The answer has to leave before the link closes.
    Timer(const Duration(milliseconds: 600), ch.close);
  }
}

/// Puts text on the clipboard. Something [secret] is marked so that keyboards
/// and clipboard histories leave it alone, where the system knows such a mark.
Future<void> copyText(String text, {bool secret = false}) async {
  if (secret && Native.isPhone || secret && Platform.isMacOS) {
    try {
      return await Native.call<void>('copySecret', {'text': text});
    } catch (_) {}
  }
  await Clipboard.setData(ClipboardData(text: text));
}

/// USB pipe opened by Android, either as the accessory or as the host.
class NativeUsbChannel extends ByteChannel {
  NativeUsbChannel(this.isHost) {
    _sub = Native.events.listen((e) {
      if (e['e'] == 'usbData') {
        final d = e['data']! as Uint8List;
        _unread += d.length;
        _in.add(d);
        if (!_in.isPaused) _ack();
      }
      if (e['e'] == 'usbClosed') _end();
    });
  }

  /// The side that runs the cable starts the conversation.
  final bool isHost;
  late final StreamController<Uint8List> _in = StreamController(onListen: _ack, onResume: _ack);
  late final StreamSubscription<Map<Object?, Object?>> _sub;

  /// The phone stops reading the cable while too much is unacknowledged, so a
  /// slow disk cannot fill the memory.
  int _unread = 0;
  void _ack() {
    if (_unread == 0) return;
    Native.call<void>('usbAck', {'n': _unread});
    _unread = 0;
  }

  void _end() {
    if (_in.isClosed) return;
    _in.close();
    _sub.cancel();
  }

  @override
  String get label => 'USB cable';
  @override
  bool get physical => true;
  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  Future<void> write(Uint8List d) async {
    if (_in.isClosed) throw ChannelClosed('The cable was unplugged');
    await Native.call<void>('usbWrite', {'data': d});
  }

  @override
  Future<void> close() async {
    if (_in.isClosed) return;
    await Native.call<void>('usbClose');
    _end();
  }
}

/// Keeps the screen on while it is showing or hearing something. Some Linux
/// desktops have no way to ask for that, which must not stop the transfer.
Future<void> screenOn(bool on) async {
  try {
    await WakelockPlus.toggle(enable: on);
  } catch (_) {}
}
