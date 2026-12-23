import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:transfer_core/transfer_core.dart';

import 'bluetooth.dart';
import 'desktop_wifi.dart';
import 'platform.dart';

enum TransferState { connecting, waiting, running, done, stopped, failed }

/// One row in the activity list.
class Activity extends ChangeNotifier {
  Activity(this.peer, {required this.sending, required this.via});
  String peer;
  bool sending;
  String via;
  TransferState state = TransferState.connecting;
  String status = 'Connecting';
  TransferProgress? progress;
  List<ReceivedItem> received = const [];
  int items = 0, bytes = 0;
  final CancelToken cancel = CancelToken();
  final DateTime started = DateTime.now();
  bool get active => state.index < TransferState.done.index;
  DateTime _last = DateTime(0);

  void set(TransferState s, String text) {
    state = s;
    status = text;
    notifyListeners();
  }

  void onProgress(TransferProgress x) {
    progress = x;
    if (state != TransferState.running) return set(TransferState.running, sending ? 'Sending' : 'Receiving');
    final now = DateTime.now();
    if (now.difference(_last).inMilliseconds < 80 && x.done < x.total) return;
    _last = now;
    notifyListeners();
  }
}

/// Questions only a person can answer. The UI supplies the dialogs.
abstract class Asker {
  /// With [showCode] this appears at once, before [offer] arrives, because the
  /// person sending is looking for the code on this screen.
  Future<bool> accept(Future<Offer> offer, SecureSession s, {required bool showCode});
  Future<bool> codeMatches(SecureSession s);
}

class AppModel extends ChangeNotifier {
  AppModel({this.dataDir, this.saveDirOverride, this.network = true});

  final Directory? dataDir;
  final Directory? saveDirOverride;

  /// Off in widget tests.
  final bool network;

  late LocalIdentity me;
  late Directory saveDir;
  late Asker asker;
  NativeCaps caps = const NativeCaps();
  final List<SendItem> tray = [];
  final List<Activity> activity = [];
  List<Peer> peers = [];
  bool checkCodes = true, autoAccept = false, visible = true;
  String? startError;

  late File _settings;
  late TlsIdentity _tls;
  LanServer? _server;
  Discovery? _discovery;
  final Map<String, _Live> _tickets = {};
  final Set<String> _confirmed = {}, _approved = {};
  final List<StreamSubscription<Object?>> _subs = [];

  int get port => _server?.port ?? kTransferPort;
  int get trayBytes => tray.fold(0, (a, b) => a + b.size);
  bool get trayHasSecret => tray.any((i) => i.kind == ItemKind.secret);
  bool get canHostWifi => caps.hotspot || DesktopWifi.canHost;
  bool get canJoinWifi => caps.joinWifi || !Native.isPhone;

  Future<void> start() async {
    final dir = dataDir ?? await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    _settings = File(p.join(dir.path, 'settings.json'));
    Map<String, dynamic> j = {};
    try {
      j = jsonDecode(await _settings.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    if (network) caps = await Native.caps();
    final seed = j['key'] is String ? unhex(j['key'] as String) : randomBytes(32);
    me = LocalIdentity(
      keys: await KeyPairBytes.generate(seed),
      device: DeviceInfo(j['name'] as String? ?? caps.model ?? _defaultName(), Platform.operatingSystem),
      trusted: {...(j['trusted'] as List? ?? []).cast<String>()},
    );
    trustedNames.addAll((j['names'] as Map? ?? {}).cast<String, String>());
    checkCodes = j['checkCodes'] as bool? ?? true;
    autoAccept = j['autoAccept'] as bool? ?? false;
    visible = j['visible'] as bool? ?? true;
    final saved = j['folder'] as String?;
    saveDir = saveDirOverride ??
        (saved != null && !Native.isPhone && await Directory(saved).exists()
            ? Directory(saved)
            : await _defaultFolder());
    await _save();
    if (!network) return;
    try {
      _tls = await compute((_) => _makeTlsPem(), null).then((x) => TlsIdentity.fromPem(x.$1, x.$2));
      _server = await LanServer.bind(_tls, (ch) => _incoming(ch));
    } catch (e) {
      startError = 'This device cannot be reached over the network: $e';
    }
    _subs
      ..add(Native.on('shared').listen((e) => addShared(e['items']! as List)))
      ..add(Native.on('p2pPeer').listen((e) {
        final id = e['id']! as String;
        _nearApple[id] = Peer(id, e['name']! as String, e['os']! as String, e['port']! as int, ['127.0.0.1']);
        _mergePeers();
      }))
      ..add(Native.on('p2pLost').listen((e) {
        _nearApple.remove(e['id']);
        _mergePeers();
      }))
      ..add(Native.on('usbOpen').listen((e) => _usbOpened(e['host'] == true)));
    await _applyVisible();
    try {
      addShared(await Native.call<List<Object?>>('takeShared') ?? const []);
    } catch (_) {}
    notifyListeners();
  }

  static (String, String) _makeTlsPem() => TlsIdentity.createPem();

  static String _defaultName() {
    if (Platform.isAndroid) return 'Android phone';
    if (Platform.isIOS) return 'iPhone';
    final h = Platform.localHostname.split('.').first;
    return h.isEmpty ? 'Computer' : h;
  }

  static Future<Directory> _defaultFolder() async {
    if (Platform.isAndroid) {
      return Directory(p.join((await getExternalStorageDirectory())!.path, 'Received'));
    }
    if (Platform.isIOS) return getApplicationDocumentsDirectory();
    try {
      final d = await getDownloadsDirectory();
      if (d != null) return d;
    } catch (_) {}
    // Some Linux desktops have no standard folders set up.
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    return home == null ? getApplicationSupportDirectory() : Directory(p.join(home, 'Downloads'));
  }

  final Map<String, String> trustedNames = {};

  Future<void> _save() async {
    final tmp = File('${_settings.path}.new');
    await tmp.writeAsString(jsonEncode({
      'key': hex(me.keys.private),
      'name': me.device.name,
      'trusted': me.trusted.toList(),
      'names': trustedNames,
      'checkCodes': checkCodes,
      'autoAccept': autoAccept,
      'visible': visible,
      'folder': saveDir.path,
    }));
    if (Platform.isLinux || Platform.isMacOS) await Process.run('chmod', ['600', tmp.path]);
    await tmp.rename(_settings.path);
  }

  Future<void> update({String? name, bool? codes, bool? auto, bool? show, Directory? folder}) async {
    if (name != null && name.trim().isNotEmpty) me.device = DeviceInfo(name.trim(), me.device.os);
    checkCodes = codes ?? checkCodes;
    autoAccept = auto ?? autoAccept;
    visible = show ?? visible;
    saveDir = folder ?? saveDir;
    await _save();
    if (name != null || show != null) await _applyVisible();
    notifyListeners();
  }

  Future<void> forget(String id) async {
    me.trusted.remove(id);
    trustedNames.remove(id);
    _confirmed.remove(id);
    await _save();
    notifyListeners();
  }

  Future<void> _trust(SecureSession s) async {
    _confirmed.add(s.peerId);
    if (!me.trusted.add(s.peerId)) return;
    trustedNames[s.peerId] = s.peer.name;
    await _save();
    notifyListeners();
  }

  // ---- being found ----

  BonsoirBroadcast? _bonjour;
  BonsoirDiscovery? _browse;

  Future<void> _applyVisible() async {
    await _discovery?.stop();
    await _bonjour?.stop();
    _bonjour = null;
    if (!network || _server == null) return;
    final id = Discovery.shortId(me.keys.public);
    try {
      await Native.call<void>('multicast', {'on': true});
    } catch (_) {}
    final d = _discovery = Discovery(id: id, name: me.device.name, os: me.device.os, port: port, silent: !visible);
    _subs.add(d.peers.listen((l) {
      _lanPeers = l;
      _mergePeers();
    }));
    try {
      await d.start();
    } catch (e) {
      debugPrint('discovery: $e');
    }
    if (caps.appleP2p) {
      try {
        await Native.call<void>('p2pStart',
            {'id': id, 'name': me.device.name, 'os': me.device.os, 'port': port, 'visible': visible});
      } catch (e) {
        debugPrint('peer to peer: $e');
      }
    }
    // Bonjour as well: iPhones only allow our own broadcast with a special
    // permission from Apple, and Bonjour needs none.
    if (Platform.isLinux) return;
    const type = '_utransfer._tcp';
    try {
      if (visible) {
        final b = _bonjour = BonsoirBroadcast(
          service: BonsoirService(name: '${me.device.name} ${id.substring(0, 4)}', type: type, port: port,
              attributes: {'id': id, 'n': me.device.name, 'o': me.device.os}),
        );
        await b.initialize();
        await b.start();
      }
      if (_browse == null) {
        final b = _browse = BonsoirDiscovery(type: type);
        await b.initialize();
        _subs.add(b.eventStream!.listen((e) {
          if (e is BonsoirDiscoveryServiceFoundEvent) {
            e.service.resolve(b.serviceResolver);
          } else if (e is BonsoirDiscoveryServiceResolvedEvent) {
            _fromBonjour(e.service);
          }
        }));
        await b.start();
        Timer.periodic(const Duration(seconds: 4), (_) => _resolved.values.forEach(_fromBonjour));
      }
    } catch (e) {
      debugPrint('bonjour: $e');
    }
  }

  // Apple devices nearby that share no network with this one. Swift opens a
  // local port that leads to each of them.
  List<Peer> _lanPeers = const [];
  final Map<String, Peer> _nearApple = {};
  void _mergePeers() {
    peers = [..._lanPeers, ..._nearApple.values.where((d) => _lanPeers.every((l) => l.id != d.id))];
    notifyListeners();
  }

  final Map<String, BonsoirService> _resolved = {};
  Future<void> _fromBonjour(BonsoirService s) async {
    final id = s.attributes['id'];
    if (id == null) return;
    _resolved[id] = s;
    for (final a in s.hostAddresses) {
      if (a.contains(':')) continue;
      // Listed only while it really answers, since Bonjour can be out of date.
      try {
        (await Socket.connect(a, s.port, timeout: const Duration(seconds: 2))).destroy();
        _discovery?.found(id, s.attributes['n'] ?? s.name, s.attributes['o'] ?? '', s.port, a);
        return;
      } catch (_) {}
    }
  }

  void addManual(String host, int port) =>
      _discovery?.found('manual-$host', host, '', port, host);

  // ---- choosing what to send ----

  void add(Iterable<SendItem> items) {
    tray.addAll(items);
    notifyListeners();
  }

  Future<void> addPaths(Iterable<String> paths) async {
    for (final x in paths) {
      add(await SendItem.path(x));
    }
  }

  void addShared(List<Object?> items) {
    for (final m in items.cast<Map<Object?, Object?>>()) {
      final t = m['text'] as String?;
      add([t != null ? SendItem.text(t) : Native.contentItem(m)]);
    }
  }

  void remove(SendItem i) {
    if (i.kind == ItemKind.folder) {
      tray.removeWhere((x) => x == i || x.name.startsWith('${i.name}/'));
    } else {
      tray.remove(i);
    }
    notifyListeners();
  }

  void clearTray() {
    tray.clear();
    notifyListeners();
  }

  // ---- one-time tickets ----

  /// Creates a ticket that the QR code, NFC tap or browser link carries.
  Future<Ticket> openTicket({List<SendItem>? sending, (String, String)? wifi}) async {
    final t = Ticket(
      name: me.device.name,
      addresses: await localAddresses(),
      port: port,
      publicKey: me.keys.public,
      token: Ticket.newToken(),
      ssid: wifi?.$1,
      passphrase: wifi?.$2,
      senderShows: sending != null,
    );
    _tickets[hex(SecureSession.tokenId(t.token))] = _Live(t.token, sending);
    return t;
  }

  void closeTicket(Ticket t) => _tickets.remove(hex(SecureSession.tokenId(t.token)));

  // ---- incoming connections ----

  Future<void> _incoming(ByteChannel ch) async {
    try {
      _Live? live;
      final s = await SecureSession.accept(ch, me, findToken: (id) {
        live = _tickets[hex(id)];
        return live?.token;
      });
      if (live?.waiter case final w? when !w.isCompleted) return w.complete(s);
      await _converse(s, live?.sending ?? const []);
    } catch (e) {
      debugPrint('incoming: $e');
    }
  }

  /// Serves a link whose two ends are equal: Bluetooth, NFC, USB.
  Future<void> serve(ByteChannel ch, {required bool initiator, required List<SendItem> outgoing, bool allowFast = true}) async {
    final s = initiator ? await SecureSession.connect(ch, me) : await SecureSession.accept(ch, me);
    await _converse(s, outgoing, fast: allowFast);
  }

  FastPath _fastPath() {
    final token = Ticket.newToken();
    final w = Completer<SecureSession>();
    _tickets[hex(SecureSession.tokenId(token))] = _Live(token, null)..waiter = w;
    return FastPath(
      addresses: localAddresses,
      port: port,
      token: token,
      waitForPeer: () => w.future,
      startHotspot: canHostWifi ? startHotspot : null,
      joinWifi: canJoinWifi ? joinWifi : null,
    );
  }

  Future<void> _converse(SecureSession s, List<SendItem> outgoing, {bool fast = false, Activity? shown}) async {
    final a = shown ?? Activity(s.peer.name, sending: outgoing.isNotEmpty, via: s.channel.label);
    try {
      final g = await agree(s, me, send: outgoing.isNotEmpty, fast: fast ? _fastPath() : null,
          onStatus: (t) => a.set(TransferState.connecting, t));
      Future<void> tx() async {
        if (!g.iSend) return;
        if (shown == null) _list(a);
        await _transmit(g.session, outgoing, a);
      }

      if (g.meFirst) await tx();
      if (g.peerSends) {
        await _receive(g.session, g.iSend ? Activity(s.peer.name, sending: false, via: g.session.channel.label) : a);
      }
      if (!g.meFirst) await tx();
      if (!g.iSend && !g.peerSends && shown != null) {
        a.set(TransferState.stopped, 'Connected, but neither device had anything to send');
      }
      await g.session.close();
    } catch (e) {
      if (activity.contains(a) && a.active) _fail(a, e);
      await s.close();
    } finally {
      if (fast) unawaited(stopWifi());
    }
  }

  void _list(Activity a) {
    if (activity.contains(a)) return;
    activity.insert(0, a);
    if (activity.length > 100) activity.removeLast();
    notifyListeners();
  }

  void _fail(Activity a, Object e) {
    final stopped = e is TransferStopped;
    a.set(stopped ? TransferState.stopped : TransferState.failed, readable(e));
  }

  static String readable(Object e) => switch (e) {
    TransferStopped() || HandshakeFailed() || ChannelClosed() || WrongPassphrase() => '$e',
    TimeoutException() => 'The other device did not answer',
    SocketException() => 'The other device could not be reached',
    FileSystemException(:final message) => 'A file could not be read or saved: $message',
    FormatException(:final message) => message,
    PlatformException(:final message?) => message,
    _ => '$e'.replaceFirst('Exception: ', ''),
  };

  Future<void> _receive(SecureSession s, Activity a) async {
    final offer = readOffer(s);
    final showCode = !s.verified && checkCodes;
    bool? answer;
    if (showCode) {
      answer = await asker.accept(offer, s, showCode: true);
      if (!answer) {
        // The other side may still be on its own question, so wait for it to
        // read the answer before hanging up.
        await rejectOffer(s);
        await offer.timeout(const Duration(minutes: 2));
        return;
      }
    }
    final o = await offer;
    a
      ..items = o.items.length
      ..bytes = o.totalBytes;
    final key = '${s.peerId}/${o.id}';
    answer ??= _approved.contains(key) || (autoAccept && s.verified) || await asker.accept(offer, s, showCode: false);
    if (!answer) {
      await rejectOffer(s);
      return;
    }
    _approved.add(key);
    if (checkCodes || s.verified) await _trust(s);
    _list(a);
    unawaited(Native.keepAwake(true, 'Receiving from ${s.peer.name}'));
    try {
      await saveDir.create(recursive: true);
      var got = await receiveItems(s, o, saveDir, onProgress: a.onProgress, cancel: a.cancel);
      got = await _publish(got);
      _approved.remove(key);
      a.received = got;
      a.set(TransferState.done, 'Received');
    } catch (e) {
      a.set(TransferState.failed, e is TransferStopped ? '$e' : 'Interrupted. It continues when the sender reconnects.');
      if (e is TransferStopped) _approved.remove(key);
    } finally {
      unawaited(Native.keepAwake(false));
    }
  }

  /// On Android, moves files to the public Downloads folder.
  Future<List<ReceivedItem>> _publish(List<ReceivedItem> l) async {
    if (!Platform.isAndroid) return l;
    final out = <ReceivedItem>[];
    for (final r in l) {
      if (r.path == null || r.kind == ItemKind.folder) {
        out.add(r);
        continue;
      }
      final name = p.relative(r.path!, from: saveDir.path);
      try {
        final uri = await Native.export(r.path!, name);
        await File(r.path!).delete();
        out.add(ReceivedItem(r.kind, r.name, r.size, path: uri));
      } catch (_) {
        out.add(r);
      }
    }
    return out;
  }

  /// Saves items that arrived over light or sound.
  Future<Activity> keep(List<ReceivedItem> items, String via) async {
    final a = Activity('Nearby device', sending: false, via: via)
      ..items = items.length
      ..bytes = items.fold(0, (x, y) => x + y.size);
    await saveDir.create(recursive: true);
    final out = <ReceivedItem>[];
    for (final i in items) {
      final rel = safeRelativePath(i.name);
      if (i.kind.isInline) {
        out.add(i);
      } else if (i.kind == ItemKind.folder) {
        await Directory(p.join(saveDir.path, rel)).create(recursive: true);
      } else {
        var f = File(p.join(saveDir.path, rel));
        for (var n = 1; await f.exists(); n++) {
          f = File(p.join(saveDir.path, p.dirname(rel), '${p.basenameWithoutExtension(rel)} ($n)${p.extension(rel)}'));
        }
        await f.parent.create(recursive: true);
        await f.writeAsBytes(i.bytes!);
        out.add(ReceivedItem(i.kind, rel, i.size, path: f.path));
      }
    }
    a.received = await _publish(out);
    a.set(TransferState.done, 'Received');
    _list(a);
    return a;
  }

  // ---- outgoing ----

  Future<void> _transmit(SecureSession s, List<SendItem> items, Activity a) async {
    a
      ..peer = s.peer.name
      ..via = s.channel.label
      ..items = items.length
      ..bytes = items.fold(0, (x, y) => x + y.size);
    if (checkCodes && !s.verified && !_confirmed.contains(s.peerId)) {
      a.set(TransferState.waiting, 'Check the code: ${s.code}');
      if (!await asker.codeMatches(s)) throw const TransferStopped('The codes did not match, so nothing was sent');
      await _trust(s);
    }
    a.set(TransferState.waiting, 'Waiting for ${s.peer.name} to accept');
    unawaited(Native.keepAwake(true, 'Sending to ${s.peer.name}'));
    try {
      await sendItems(s, items, onProgress: a.onProgress, cancel: a.cancel);
      a.set(TransferState.done, 'Sent');
    } finally {
      unawaited(Native.keepAwake(false));
    }
  }

  Future<Activity> _outgoing(String name, String via, List<SendItem> items, Future<SecureSession> Function() connect,
      {bool retry = true}) async {
    final a = Activity(name, sending: items.isNotEmpty, via: via)
      ..items = items.length
      ..bytes = items.fold(0, (x, y) => x + y.size);
    _list(a);
    for (var n = 1; ; n++) {
      SecureSession? s;
      try {
        a.cancel.check();
        s = await connect();
        final g = await agree(s, me, send: items.isNotEmpty);
        if (g.iSend) await _transmit(g.session, items, a);
        if (g.peerSends) {
          await _receive(g.session, g.iSend ? Activity(name, sending: false, via: via) : a);
          if (a.active) a.set(TransferState.stopped, 'Declined');
        } else if (!g.iSend) {
          a.set(TransferState.stopped, 'Connected, but neither device had anything to send');
        }
        await s.close();
        return a;
      } catch (e) {
        await s?.close();
        if (e is TransferStopped || a.cancel.cancelled || e is HandshakeFailed || !retry || n == 5) {
          _fail(a, e);
          return a;
        }
        a.set(TransferState.connecting, 'Connection lost. Trying again ($n of 4)');
        await Future<void>.delayed(Duration(seconds: 2 * n));
      }
    }
  }

  Future<Activity> sendTo(Peer peer) {
    final items = List.of(tray);
    clearTray();
    return _outgoing(peer.name, 'Wi-Fi', items, () async {
      final now = peers.where((x) => x.id == peer.id).firstOrNull ?? peer;
      return SecureSession.connect(await connectAny(now.addresses, now.port), me);
    });
  }

  /// After scanning a code or tapping: joins the temporary network if there is
  /// one, connects, and moves data in whichever direction the code was for.
  Future<Activity> useTicket(Ticket t) async {
    final items = t.senderShows ? <SendItem>[] : List.of(tray);
    if (!t.senderShows) clearTray();
    var joined = false;
    final a = await _outgoing(t.name, 'Wi-Fi', items, () async {
      Future<SecureSession> go(Duration limit) async => SecureSession.connect(
            await connectAny(t.addresses, t.port, timeout: limit),
            me,
            token: t.token,
            expectPeer: t.publicKey,
          );
      if (t.ssid == null || joined) return go(const Duration(seconds: 5));
      try {
        return await go(const Duration(milliseconds: 1500));
      } on HandshakeFailed {
        rethrow;
      } catch (_) {}
      await joinWifi(t.ssid!, t.passphrase ?? '');
      joined = true;
      return go(const Duration(seconds: 8));
    });
    if (joined) await stopWifi();
    return a;
  }

  Future<Activity> overBluetooth(BleFound f, {required List<SendItem> items}) =>
      _direct(f.name, 'Bluetooth', items, () => Bluetooth.connect(f), initiator: true);

  Future<Activity> _direct(String name, String via, List<SendItem> items, Future<ByteChannel> Function() open,
      {required bool initiator, bool allowFast = true}) async {
    final a = Activity(name, sending: items.isNotEmpty, via: via);
    _list(a);
    try {
      final ch = await open();
      // Android decides which end of a cable is in charge.
      final first = ch is NativeUsbChannel ? ch.isHost : initiator;
      final s = first ? await SecureSession.connect(ch, me) : await SecureSession.accept(ch, me);
      a.peer = s.peer.name;
      await _converse(s, items, fast: allowFast, shown: a);
      if (a.active) a.set(TransferState.stopped, 'Declined');
    } catch (e) {
      _fail(a, e);
    }
    return a;
  }

  /// [reader] decides which phone reads and which answers. [everything] keeps
  /// the whole transfer on NFC, for when there is no Wi-Fi at all.
  Future<Activity> overNfc({required bool reader, required bool everything, required List<SendItem> items, void Function()? onTouch}) =>
      _direct('Tapped phone', 'NFC', items,
          () => reader ? openNfcReader(onTouch: onTouch) : openNfcCard(onTouch: onTouch),
          initiator: reader, allowFast: !everything);

  // ---- cable ----

  Completer<NativeUsbChannel>? _usbWait;
  void _usbOpened(bool host) {
    final ch = NativeUsbChannel(host);
    if (_usbWait case final w? when !w.isCompleted) return w.complete(ch);
    // Plugged into a computer that is running the app.
    unawaited(() async {
      try {
        final out = List.of(tray);
        await serve(ch, initiator: host, outgoing: out, allowFast: false);
      } catch (e) {
        debugPrint('usb: $e');
      }
    }());
  }

  Future<Activity> overCable() async {
    final items = List.of(tray);
    if (Platform.isAndroid) {
      return _direct('Cable', 'USB cable', items, () async {
        final w = _usbWait = Completer();
        await Native.call<void>('usbHost');
        return w.future.timeout(const Duration(seconds: 60), onTimeout: () =>
            throw ChannelClosed('No Android phone answered on the cable'));
      }, initiator: true, allowFast: false);
    }
    final mux = UsbMux();
    final phones = await mux.devices();
    if (phones.isNotEmpty) {
      return _outgoing('iPhone', 'USB cable', items, () async =>
          SecureSession.connect(await mux.connect(phones.first), me), retry: false);
    }
    return _direct('Android phone', 'USB cable', items, () async {
      final c = await UsbAccessory.open();
      if (c == null) throw ChannelClosed('No phone found on the cable. Open the app on the phone and unlock it.');
      return c;
    }, initiator: true, allowFast: false);
  }

  // ---- temporary network ----

  (String, String)? hotspot;
  Future<(String, String)> startHotspot() async {
    if (hotspot != null) return hotspot!;
    if (caps.hotspot) {
      final m = await Native.call<Map<Object?, Object?>>('startHotspot');
      hotspot = (m!['ssid']! as String, m['pass']! as String);
    } else {
      hotspot = await DesktopWifi.host();
    }
    // The new network's address appears a moment later.
    final before = await localAddresses();
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if ((await localAddresses()).length > before.length) break;
    }
    notifyListeners();
    return hotspot!;
  }

  Future<void> joinWifi(String ssid, String pass) async {
    if (caps.joinWifi) {
      await Native.call<void>('joinWifi', {'ssid': ssid, 'pass': pass});
    } else {
      await DesktopWifi.join(ssid, pass);
    }
  }

  /// Keeps a network someone sent, rather than using it for one transfer.
  Future<void> saveWifi(String ssid, String pass) =>
      Native.isPhone ? Native.call<void>('saveWifi', {'ssid': ssid, 'pass': pass}) : DesktopWifi.join(ssid, pass, keep: true);

  Future<void> stopWifi() async {
    hotspot = null;
    try {
      await Native.call<void>('stopWifi');
    } catch (_) {}
    if (!Native.isPhone) await DesktopWifi.stop();
    notifyListeners();
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _discovery?.stop();
    _bonjour?.stop();
    _browse?.stop();
    _server?.close();
    super.dispose();
  }
}

class _Live {
  _Live(this.token, this.sending);
  final Uint8List token;
  final List<SendItem>? sending;
  Completer<SecureSession>? waiter;
}
