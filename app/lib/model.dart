import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' show CentralManager, PeripheralManager;
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:transfer_core/transfer_core.dart';

import 'activity.dart';
import 'bluetooth.dart';
import 'desktop_wifi.dart';
import 'platform.dart';

export 'activity.dart';

/// Light or dark, as the system says or as chosen here.
enum Shade { system, light, dark }

/// How a new device proves that nobody sits in between.
enum Confirm { code, qr, tap, none }

/// A device close enough to send to, over the network, Bluetooth or both.
class Device {
  const Device(this.id, this.name, this.os, {this.net, this.ble});
  final String id, name, os;
  final Peer? net;
  final BleFound? ble;
}

/// What the cable, Bluetooth and code pages hold ready. The device at the other end
/// can fetch it while the page is open, and at no other time.
class Offering {
  Offering(this.items);
  final List<SendItem> items;
  final Completer<void> _taken = Completer();
  Future<void> get taken => _taken.future;
}

/// Questions only a person can answer. The UI supplies the dialogs.
abstract class Asker {
  /// With [showCode] this appears at once, before [offer] arrives, because the
  /// person sending is looking for the code on this screen.
  Future<bool> accept(Future<Offer> offer, SecureSession s, {required bool showCode});

  /// Whether the device at the other end really is the one the person means.
  Future<bool> sameDevice(SecureSession s);

  /// A browser on the network wants to store files here.
  Future<bool> acceptWeb(String from, List<WebFile> files);
}

class AppModel extends ChangeNotifier {
  AppModel({this.dataDir, this.saveDirOverride, this.network = true, this.opened = const []});

  final Directory? dataDir;
  final Directory? saveDirOverride;

  /// Off in widget tests.
  final bool network;

  /// Stand-ins for the hardware, set by tests: Bluetooth's two halves, and what
  /// is at the other end of the cable.
  @visibleForTesting
  (CentralManager, PeripheralManager)? testBluetooth;
  @visibleForTesting
  Future<ByteChannel?> Function()? testCable;

  /// Files the app was started with.
  final List<String> opened;

  late LocalIdentity me;
  late Directory saveDir;
  late Asker asker;
  NativeCaps caps = const NativeCaps();
  final List<SendItem> tray = [];
  final List<Activity> activity = [];
  List<Device> devices = [];
  Confirm confirm = Confirm.code;
  bool autoAccept = false, visible = true, keepHistory = true;

  /// How loud sending by sound is, from [kMinSoundVolume] to 1.
  double soundVolume = 1;

  /// How the app looks, and whether it keeps still.
  final ValueNotifier<(Shade, bool)> looks = ValueNotifier((Shade.system, false));

  /// While true, the first start explains what the app may be allowed to use.
  /// Whatever makes the system ask waits until that is done.
  final ValueNotifier<bool> introducing = ValueNotifier(false);

  /// As they were at the start.
  List<Permission> permissions = const [];

  /// Null until the person has decided. Phones ask for permission, so it is
  /// not switched on by itself there.
  bool? bluetooth;
  String? startError, bluetoothError;

  /// Text and the like that just arrived, to be shown at once.
  void Function(Activity)? onArrived;

  late File _settings;
  late History _history;
  LanServer? _server;
  Discovery? _discovery;
  final Map<String, _Live> _tickets = {};
  final Set<String> _confirmed = {}, _approved = {};
  final List<StreamSubscription<Object?>> _subs = [];

  String get shortId => Discovery.shortId(me.keys.public);
  int get port => _server?.port ?? kTransferPort;
  int get trayBytes => tray.fold(0, (a, b) => a + b.size);
  bool get trayHasSecret => tray.any((i) => i.kind.isSecret);
  bool get canHostWifi => caps.hotspot || DesktopWifi.canHost;
  bool get canJoinWifi => caps.joinWifi || !Native.isPhone;

  Future<void> start() async {
    final dir = dataDir ?? await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    _settings = File(p.join(dir.path, 'settings.json'));
    _history = History(File(p.join(dir.path, 'history.json')));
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
    confirm = Confirm.values.asNameMap()[j['confirm']] ?? Confirm.code;
    autoAccept = j['autoAccept'] as bool? ?? false;
    visible = j['visible'] as bool? ?? true;
    keepHistory = j['history'] as bool? ?? true;
    soundVolume = (j['soundVolume'] as num? ?? 1).toDouble().clamp(kMinSoundVolume, 1);
    looks.value = (Shade.values.asNameMap()[j['shade']] ?? Shade.system, j['still'] as bool? ?? false);
    // Windows and Linux ask nothing before Bluetooth is used.
    bluetooth = j['bluetooth'] as bool? ?? (Platform.isWindows || Platform.isLinux ? true : null);
    if (j['introduced'] != true) {
      permissions = await Native.permissions();
      introducing.value = permissions.any((p) => p.state != PermissionState.allowed);
    }
    final saved = j['folder'] as String?;
    saveDir = saveDirOverride ??
        (saved != null && !Native.isPhone && await Directory(saved).exists()
            ? Directory(saved)
            : await _defaultFolder());
    await _save();
    if (keepHistory) activity.addAll(await _history.load());
    try {
      await addPaths(opened);
    } catch (e) {
      startError = readable(e);
    }
    if (!network) return;
    try {
      _server = await LanServer.bind(_incoming);
    } catch (e) {
      startError = 'This device cannot be reached over the network: $e';
    }
    _subs
      ..add(Native.on('shared').listen((e) => addShared(e['items']! as List)))
      ..add(Native.on('p2pPeer').listen((e) {
        final id = e['id']! as String;
        _nearApple[id] = Peer(id, e['name']! as String, e['os']! as String, e['port']! as int, ['127.0.0.1']);
        _merge();
      }))
      ..add(Native.on('p2pLost').listen((e) {
        _nearApple.remove(e['id']);
        _merge();
      }))
      // Plugged into something that runs the app and has started to talk.
      ..add(Native.on('usbOpen').listen((_) => _incoming(NativeUsbChannel(false))));
    if (!introducing.value) {
      await _applyVisible();
      if (bluetooth ?? false) unawaited(_bluetoothOn());
    }
    try {
      addShared(await Native.call<List<Object?>>('takeShared') ?? const []);
    } catch (_) {}
    notifyListeners();
  }

  /// The person has seen what the app may use, and allowed it or not.
  Future<void> finishIntroduction() async {
    if (!introducing.value) return;
    introducing.value = false;
    await _save();
    if (!network) return;
    await _applyVisible();
    // Allowing it is the choice to use it, unless it was switched off before.
    final allowed = (await Native.permissions()).any((p) =>
        const {'nearby', 'locationNearby', 'bluetooth'}.contains(p.id) && p.state == PermissionState.allowed);
    if (allowed && bluetooth != false) {
      unawaited(useBluetooth(true));
    } else if (bluetooth ?? false) {
      unawaited(_bluetoothOn());
    }
  }

  static String _defaultName() {
    if (Platform.isAndroid) return 'Android phone';
    if (Platform.isIOS) return 'iPhone';
    final h = Platform.localHostname.split('.').first;
    return h.isEmpty ? 'Computer' : h;
  }

  static Future<Directory> _defaultFolder() async {
    if (Platform.isAndroid) {
      // Not there for a moment after the phone has started.
      final d = await getExternalStorageDirectory() ?? await getApplicationSupportDirectory();
      return Directory(p.join(d.path, 'Received'));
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

  Future<void>? _saving;

  /// One at a time, because all of them write the same file.
  Future<void> _save() {
    final before = _saving;
    late final Future<void> mine;
    Future<void> run() async {
      try {
        await before;
      } catch (_) {}
      try {
        await _write();
      } finally {
        if (identical(_saving, mine)) _saving = null;
      }
    }

    return _saving = mine = run();
  }

  Future<void> _write() async {
    final tmp = File('${_settings.path}.new');
    await tmp.writeAsString(jsonEncode({
      'key': hex(me.keys.private),
      'name': me.device.name,
      'trusted': me.trusted.toList(),
      'names': trustedNames,
      'confirm': confirm.name,
      'autoAccept': autoAccept,
      'visible': visible,
      'history': keepHistory,
      'soundVolume': soundVolume,
      'shade': looks.value.$1.name,
      'still': looks.value.$2,
      'bluetooth': ?bluetooth,
      'introduced': !introducing.value,
      'folder': saveDir.path,
    }));
    if (Platform.isLinux || Platform.isMacOS) await Process.run('chmod', ['600', tmp.path]);
    await tmp.rename(_settings.path);
  }

  Future<void> update({String? name, Confirm? confirm, bool? auto, bool? show, bool? history, Directory? folder, Shade? shade, bool? still, double? soundVolume}) async {
    this.soundVolume = soundVolume ?? this.soundVolume;
    looks.value = (shade ?? looks.value.$1, still ?? looks.value.$2);
    if (name != null && name.trim().isNotEmpty) me.device = DeviceInfo(name.trim(), me.device.os);
    this.confirm = confirm ?? this.confirm;
    autoAccept = auto ?? autoAccept;
    visible = show ?? visible;
    keepHistory = history ?? keepHistory;
    saveDir = folder ?? saveDir;
    await _save();
    if (history != null) keepHistory ? await _history.save(activity) : await _history.clear();
    if (name != null || show != null) {
      await _applyVisible();
      if (_ble != null) {
        await _bluetoothOff();
        unawaited(_bluetoothOn());
      }
    }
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
  Mdns? _mdns;

  Future<void> _applyVisible() async {
    await _discovery?.stop();
    await _bonjour?.stop();
    _bonjour = null;
    await _mdns?.stop();
    _mdns = null;
    if (!network || _server == null) return;
    final id = shortId;
    try {
      await Native.call<void>('multicast', {'on': true});
    } catch (_) {}
    final d = _discovery = Discovery(id: id, name: me.device.name, os: me.device.os, port: port, silent: !visible);
    _subs.add(d.peers.listen((l) {
      _lanPeers = l;
      _merge();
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
    const type = '_utransfer._tcp';
    if (Platform.isLinux) {
      // Linux has no Bonjour that every desktop comes with, so we speak it.
      final m = _mdns = Mdns(
        type: type,
        name: '${me.device.name} ${id.substring(0, 4)}',
        host: 'ut-$id',
        port: port,
        txt: {'id': id, 'n': me.device.name, 'o': me.device.os},
        advertise: visible,
        onFound: (txt, port, addresses) => _answers(txt, port, addresses),
      );
      try {
        await m.start();
      } catch (e) {
        debugPrint('bonjour: $e');
      }
      return;
    }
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
  void _merge() {
    final net = {for (final p in _nearApple.values) p.id: p, for (final p in _lanPeers) p.id: p};
    final ble = {for (final f in _ble?.found ?? const <BleFound>[]) f.id: f};
    devices = [
      for (final p in net.values) Device(p.id, p.name, p.os, net: p, ble: _ble?.byId(p.id)),
      for (final f in ble.values)
        if (!net.containsKey(f.id)) _overBluetooth(f),
    ];
    notifyListeners();
  }

  final Map<String, BonsoirService> _resolved = {};
  Future<void> _fromBonjour(BonsoirService s) async {
    final id = s.attributes['id'];
    if (id == null) return;
    _resolved[id] = s;
    await _answers({'n': s.name, ...s.attributes}, s.port, s.hostAddresses);
  }

  final Set<String> _asking = {};

  /// Lists a device only while it really answers, since Bonjour can be out of
  /// date. One that was heard a moment ago is not asked again.
  Future<void> _answers(Map<String, String> txt, int port, List<String> addresses) async {
    final id = txt['id'];
    if (id == null || id == shortId || addresses.isEmpty) return;
    final known = _discovery?.current.where((p) => p.id == id && p.port == port).firstOrNull;
    if (known != null && DateTime.now().difference(known.seen) < const Duration(seconds: 4)) return;
    if (!_asking.add(id)) return;
    try {
      final c = await connectAny(addresses, port, timeout: const Duration(seconds: 2));
      final host = c.host;
      await c.close();
      if (host != null) _discovery?.found(id, txt['n'] ?? id, txt['o'] ?? '', port, host);
    } catch (_) {
    } finally {
      _asking.remove(id);
    }
  }

  // ---- Bluetooth ----

  Bluetooth? _ble;
  bool get bluetoothRunning => _ble?.powered ?? false;

  /// Reached over Bluetooth even where the network could be used too.
  List<Device> get bluetoothDevices => [for (final f in _ble?.found ?? const <BleFound>[]) _overBluetooth(f)];

  /// Its name is read over the air, which can take a while or fail. It can be
  /// chosen all the same, and says its name once connected.
  static Device _overBluetooth(BleFound f) => Device(f.id, f.name.isEmpty ? 'Nearby device' : f.name, f.os, ble: f);

  /// What keeps devices from finding each other over Bluetooth right now.
  List<String> get bluetoothNotices => _ble?.notices ?? const [];

  Future<void> restartBluetooth() async {
    await _bluetoothOff();
    await useBluetooth(true);
  }

  /// The person's choice, which is remembered.
  Future<void> useBluetooth(bool on) async {
    bluetooth = on;
    await _save();
    on ? await _bluetoothOn(ask: true) : await _bluetoothOff();
  }

  /// Only a tap may [ask] to switch Bluetooth on, not the start of the app.
  Future<void> _bluetoothOn({bool ask = false}) async {
    if (_ble != null) {
      // It may have been switched off in the system since.
      if (!ask || !Platform.isAndroid) return;
      final on = await Native.call<bool>('bluetoothOn', {'ask': true}).catchError((_) => false);
      if (_ble != null || !(on ?? false)) return;
    }
    bluetoothError = null;
    final b = _ble = Bluetooth(
      id: shortId,
      device: me.device,
      visible: visible,
      onChannel: (ch) => _incoming(ch, fast: true),
      onChange: _merge,
      known: (id) {
        final p = _nearApple[id] ?? _lanPeers.where((p) => p.id == id).firstOrNull;
        return p == null ? null : DeviceInfo(p.name, p.os);
      },
      central: testBluetooth?.$1,
      peripheral: testBluetooth == null ? null : () => testBluetooth!.$2,
      system: testBluetooth == null ? null : 'android',
    );
    notifyListeners();
    try {
      await b.start(ask: ask);
    } catch (e) {
      bluetoothError = readable(e);
      _ble = null;
      await b.stop();
    }
    notifyListeners();
  }

  Future<void> _bluetoothOff() async {
    final b = _ble;
    _ble = null;
    await b?.stop();
    _merge();
  }

  // ---- choosing what to send ----

  void add(Iterable<SendItem> items) {
    tray.addAll(items);
    notifyListeners();
  }

  /// Adds what can be read, then says what could not.
  Future<void> addPaths(Iterable<String> paths) async {
    Object? problem;
    for (final x in paths) {
      try {
        add(await SendItem.path(x));
      } catch (e) {
        problem ??= e;
      }
    }
    if (problem != null) throw problem;
  }

  /// Files may have been edited since they were picked.
  Future<List<SendItem>> _refreshed(List<SendItem> items) async {
    final out = <SendItem>[];
    for (final i in items) {
      final now = await i.refreshed();
      out.add(now);
      final at = tray.indexOf(i);
      if (at >= 0) tray[at] = now;
    }
    return out;
  }

  void addShared(List<Object?> items) {
    for (final m in items.cast<Map<Object?, Object?>>()) {
      final t = m['text'] as String?;
      if (m['path'] case final String path) {
        addPaths([path]).catchError((Object e) => debugPrint('shared: $e'));
        continue;
      }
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

  /// Hides something that turned out to be a password, or the other way round.
  Future<void> setSecret(SendItem i, bool secret) async {
    final at = tray.indexOf(i);
    if (at < 0) return;
    final text = utf8.decode(await i.readAll(), allowMalformed: true);
    tray[at] = SendItem.text(text, kind: secret ? ItemKind.secret : null, title: secret ? 'Password' : null);
    notifyListeners();
  }

  /// Puts what a row sent back, to send it another way or to someone else.
  void reuse(Activity a) {
    tray.addAll(a.outgoing.where((i) => !tray.contains(i)));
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

  /// What [Ticket.toSound] plays. Nothing has to stay open for it, because
  /// whoever hears it connects like someone who picked this device.
  Future<Ticket> soundTicket({required bool sending}) async => Ticket(
        name: me.device.name,
        addresses: await localAddresses(),
        port: port,
        publicKey: me.keys.public,
        token: Uint8List(0),
        ssid: hotspot?.$1,
        passphrase: hotspot?.$2,
        senderShows: sending,
      );

  void closeTicket(Ticket t) => _tickets.remove(hex(SecureSession.tokenId(t.token)));

  // ---- incoming connections ----

  /// As if another device had connected over [ch], such as a cable.
  @visibleForTesting
  Future<void> connected(ByteChannel ch) => _incoming(ch);

  Future<void> _incoming(ByteChannel ch, {bool fast = false}) async {
    try {
      _Live? live;
      final s = await SecureSession.accept(ch, me, findToken: (id) {
        live = _tickets[hex(id)];
        return live?.token;
      });
      if (live?.waiter case final w? when !w.isCompleted) return w.complete(s);
      final items = live?.sending ?? const <SendItem>[];
      final a = Activity(s.peer.name, sending: items.isNotEmpty, via: ch.label, outgoing: items);
      try {
        await _talk(s, items, a, fast: fast);
      } catch (e) {
        if (activity.contains(a) && a.active) _fail(a, e);
        await s.close();
      }
    } catch (e) {
      debugPrint('incoming: $e');
    }
  }

  /// A page shows the temporary network's codes, so the end of one transfer
  /// must not take the network away.
  bool holdWifi = false;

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
      hosting: hotspot != null,
    );
  }

  Offering? _offering;

  /// Holds [items] ready for whoever is at the other end of a cable or picks
  /// this device over Bluetooth.
  Offering offer(List<SendItem> items) => _offering = Offering(items);
  void withdraw(Offering o) {
    if (_offering == o) _offering = null;
  }

  /// One conversation from start to end, in whichever directions there is
  /// something to move. Says whether there was. Throws when it breaks. With
  /// [keepWifi] the temporary network stays up for another try.
  Future<bool> _talk(SecureSession s, List<SendItem> items, Activity a, {String via = '', bool fast = false, bool keepWifi = false}) async {
    Offering? from;
    _talking.add(s);
    try {
      final g = await agree(
        s,
        me,
        via: via,
        send: items.isNotEmpty,
        sendFor: (v) {
          if (v == 'cable') a.via = 'USB cable';
          if (items.isEmpty && (v == 'cable' || v == 'pull') && _offering != null) {
            from = _offering;
            items = from!.items;
            a
              ..outgoing = items
              ..count(items.length, items.fold(0, (x, y) => x + y.size));
          }
          return items.isNotEmpty;
        },
        fast: fast ? _fastPath() : null,
        onStatus: (t) => a.set(TransferState.connecting, t),
      );
      a
        ..peer = s.peer.name
        ..os = s.peer.os
        ..sending = g.iSend || !g.peerSends && a.sending;
      Future<void> tx() async {
        if (!g.iSend) return;
        _list(a);
        if (from != null && !from!._taken.isCompleted) from!._taken.complete();
        await _transmit(g.session, items, a);
      }

      if (g.meFirst) await tx();
      if (g.peerSends) {
        await _receive(g.session, g.iSend ? (Activity(a.peer, sending: false, via: g.session.channel.label)..os = a.os) : a);
      }
      if (!g.meFirst) await tx();
      await g.session.close();
      return g.iSend || g.peerSends;
    } finally {
      _talking.remove(s);
      if (fast && !holdWifi && !keepWifi) unawaited(stopWifi());
    }
  }

  void _list(Activity a) {
    if (activity.contains(a)) return;
    activity.insert(0, a);
    if (activity.length > 100) activity.removeLast();
    var was = a.active;
    a.addListener(() {
      if (was == a.active) return;
      was = a.active;
      if (!was && keepHistory) _history.save(activity);
    });
    notifyListeners();
  }

  void removeActivity(Activity a) {
    activity.remove(a);
    if (keepHistory) _history.save(activity);
    notifyListeners();
  }

  void clearActivity() {
    activity.removeWhere((a) => !a.active);
    _history.clear();
    notifyListeners();
  }

  /// Runs a row that did not make it once more. What had already arrived is
  /// not sent twice.
  Future<void> tryAgain(Activity a) async {
    final f = a.again;
    if (f == null) return;
    activity.remove(a);
    await f();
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
    ArgumentError(:final message?) => '$message',
    PlatformException(:final message?) => message,
    // Linux without the service that shows file dialogs.
    _ when '$e'.contains('portal.Desktop') => 'This desktop has no file dialog (xdg-desktop-portal). Drag the files into this window instead.',
    _ => '$e'.replaceFirst('Exception: ', ''),
  };

  Future<void> _receive(SecureSession s, Activity a) async {
    final offer = readOffer(s);
    final showCode = !s.verified && confirm != Confirm.none;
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
    final key = '${s.peerId}/${o.id}';
    a
      ..key = key
      ..count(o.items.length, o.totalBytes);
    answer ??= _approved.contains(key) || (autoAccept && s.verified) || await asker.accept(offer, s, showCode: false);
    if (!answer) {
      await rejectOffer(s);
      return;
    }
    _approved.add(key);
    if (showCode || s.verified) await _trust(s);
    // The rest of a transfer that broke off takes the place of its old row.
    activity.removeWhere((x) => x != a && x.key == key && x.state == TransferState.failed);
    _list(a);
    unawaited(Native.keepAwake(true, 'Receiving from ${s.peer.name}'));
    try {
      await saveDir.create(recursive: true);
      var got = await receiveItems(s, o, saveDir, onProgress: a.onProgress, cancel: a.cancel);
      got = await _publish(got);
      _approved.remove(key);
      _arrived(a, got);
    } catch (e) {
      if (e is TransferStopped) {
        _approved.remove(key);
        a.set(TransferState.stopped, '$e');
      } else if (e is FileSystemException) {
        a.set(TransferState.failed, readable(e));
      } else {
        a.set(TransferState.failed, 'Interrupted. It continues when the sender tries again.');
      }
      rethrow;
    } finally {
      unawaited(Native.keepAwake(false));
    }
  }

  void _arrived(Activity a, List<ReceivedItem> got) {
    a.received = got;
    a.set(TransferState.done, 'Received');
    if (got.any((r) => r.kind.isInline)) onArrived?.call(a);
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
    // Folders are empty here once their files have moved.
    for (final r in l.where((r) => r.kind == ItemKind.folder && r.path != null)) {
      final d = Directory(r.path!);
      try {
        if (await d.list(recursive: true).every((e) => e is Directory)) await d.delete(recursive: true);
      } catch (_) {}
    }
    return out;
  }

  /// Saves items that arrived over light or sound.
  Future<Activity> keep(List<ReceivedItem> items, String via) async {
    final a = Activity('Nearby device', sending: false, via: via)
      ..count(items.length, items.fold(0, (x, y) => x + y.size));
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
    _list(a);
    _arrived(a, await _publish(out));
    return a;
  }

  // ---- outgoing ----

  Future<void> _transmit(SecureSession s, List<SendItem> items, Activity a) async {
    a
      ..peer = s.peer.name
      ..via = s.channel.host == null && a.via.isNotEmpty ? a.via : s.channel.label;
    if (confirm != Confirm.none && !s.verified && !_confirmed.contains(s.peerId)) {
      a.set(TransferState.waiting, 'Check that it is ${s.peer.name}');
      var gone = false;
      unawaited(s.ended.then((_) => gone = true));
      if (!await asker.sameDevice(s)) {
        throw TransferStopped(gone ? 'The other device ended the connection' : 'Not confirmed, so nothing was sent');
      }
      await _trust(s);
    }
    a.set(TransferState.waiting, 'Waiting for ${s.peer.name} to accept');
    unawaited(Native.keepAwake(true, 'Sending to ${s.peer.name}'));
    // Accepted, so it is on its way and need not wait on the Send page.
    void off() {
      final n = tray.length;
      tray.removeWhere(items.contains);
      if (tray.length != n) notifyListeners();
    }

    try {
      await sendItems(s, items, cancel: a.cancel, onProgress: (x) {
        off();
        a.onProgress(x);
      });
      off();
      a.set(TransferState.done, 'Sent');
    } finally {
      unawaited(Native.keepAwake(false));
    }
  }

  /// Reconnects by itself after an interruption, and continues where it was.
  Future<Activity> _outgoing(String who, String name, String via, List<SendItem> items, Future<SecureSession> Function(Activity) connect,
      {int tries = 5, String? again, String intent = ''}) async {
    // A second tap on the same device means the same transfer.
    final id = items.isEmpty ? null : transferId([for (final i in items) i.info]);
    final same = id == null ? null : activity.where((a) => a.active && a.to == (who, id)).firstOrNull;
    if (same != null) return same;
    final a = Activity(name, sending: items.isNotEmpty, via: via, outgoing: items)
      ..to = (who, id)
      ..os = devices.where((d) => d.id == who).firstOrNull?.os ?? '';
    a.again = () => _outgoing(who, name, via, items, connect, tries: tries, again: again, intent: intent);
    _list(a);
    try {
      items = a.outgoing = await _refreshed(items);
      a.count(items.length, items.fold(0, (x, y) => x + y.size));
    } catch (e) {
      _fail(a, e);
      return a;
    }
    var met = false;
    for (var n = 1; ; n++) {
      SecureSession? s;
      try {
        a.cancel.check();
        s = await connect(a);
        met = true;
        a.via = s.channel.label;
        final any = await _talk(s, items, a, via: intent, fast: _slow(s.channel));
        if (a.active) a.set(TransferState.stopped, any ? 'Declined' : 'Connected, but neither device had anything to send');
        return a;
      } catch (e) {
        await s?.close();
        if (e is TransferStopped || a.cancel.cancelled || e is HandshakeFailed || n >= tries) {
          _fail(a, e);
          return a;
        }
        a.set(TransferState.connecting, again ?? (met ? 'Connection lost. Trying again' : '${e is BluetoothTrouble ? e : 'Not reached yet'}. Trying again'));
        await Future<void>.delayed(Duration(seconds: n < 5 ? 2 * n : 10));
      }
    }
  }

  static bool _slow(ByteChannel c) => c.label == 'Bluetooth';

  Future<Activity> sendTo(Device d) => _to(d, List.of(tray));

  Future<Activity> _to(Device d, List<SendItem> items, {String intent = ''}) =>
      _outgoing(d.id, d.name, d.net == null ? 'Bluetooth' : 'Wi-Fi', items, (_) async {
        // An address can belong to another device by now, perhaps one that is
        // trusted too and would be sent this without a question.
        Future<SecureSession> on(ByteChannel c) async {
          final s = await SecureSession.connect(c, me);
          if (d.id.startsWith('manual-') || Discovery.shortId(s.peerKey) == d.id) return s;
          await s.close();
          throw HandshakeFailed('${s.peer.name} answered instead of ${d.name}, so nothing was sent');
        }

        final now = devices.where((x) => x.id == d.id).firstOrNull ?? d;
        final net = d.net == null ? null : now.net ?? d.net, ble = now.ble ?? d.ble, b = _ble;
        if (net == null || net.addresses.isEmpty) {
          if (ble == null || b == null) throw ChannelClosed('${d.name} is no longer nearby');
          return on(await b.connect(ble));
        }
        try {
          return await on(await connectAny(net.addresses, net.port));
        } on HandshakeFailed {
          rethrow;
        } catch (_) {
          // Networks for guests often keep devices apart. Bluetooth does not.
          if (ble == null || b == null) rethrow;
          return on(await b.connect(ble));
        }
      }, intent: intent);

  /// Fetches what a device on its Bluetooth or code page holds ready.
  Future<Activity> fetchFrom(Device d) => _to(d, const [], intent: 'pull');

  /// After scanning a code or hearing one: joins the temporary network if there is
  /// one, connects, and moves data in whichever direction the code was for.
  Future<Activity> useTicket(Ticket t) async {
    final items = t.senderShows ? <SendItem>[] : List.of(tray);
    var joined = false;
    final a = await _outgoing(hex(t.publicKey), t.name, 'Wi-Fi', items, (_) async {
      Future<SecureSession> on(ByteChannel c) => SecureSession.connect(c, me, token: t.token.isEmpty ? null : t.token, expectPeer: t.publicKey);
      Future<SecureSession> go(Duration limit) async => on(await connectAny(t.addresses, t.port, timeout: limit));
      if (t.ssid == null || joined) {
        try {
          return await go(const Duration(seconds: 5));
        } on HandshakeFailed {
          rethrow;
        } catch (_) {
          final b = _ble, near = b?.byId(Discovery.shortId(t.publicKey));
          if (near == null) {
            if (joined) rethrow;
            throw ChannelClosed('${t.name} was not reached. If it is not on the same network, turn on "Use a temporary Wi-Fi network" there and try once more');
          }
          return on(await b!.connect(near));
        }
      }
      try {
        return await go(const Duration(milliseconds: 1500));
      } on HandshakeFailed {
        rethrow;
      } catch (_) {}
      try {
        await joinWifi(t.ssid!, t.passphrase ?? '');
      } on PlatformException catch (e) {
        // The phone has asked and looked for a minute already. Asking five
        // times would not be better.
        throw TransferStopped(readable(e));
      }
      joined = true;
      return go(const Duration(seconds: 8));
    }, intent: t.token.isEmpty && t.senderShows ? 'pull' : '');
    if (joined) await stopWifi();
    return a;
  }

  /// Links where both ends are equal and either can break at any time.
  Future<void> _direct(String name, String via, List<SendItem> items, Future<ByteChannel> Function() open,
      {required bool initiator, required bool fast, required int tries, required String again, String intent = ''}) async {
    try {
      await _tryDirect(name, via, items, open, initiator: initiator, fast: fast, tries: tries, again: again, intent: intent);
    } finally {
      // Kept until here, so that a second touch need not wait for it again.
      if (fast && !holdWifi) await stopWifi();
    }
  }

  Future<void> _tryDirect(String name, String via, List<SendItem> items, Future<ByteChannel> Function() open,
      {required bool initiator, required bool fast, required int tries, required String again, required String intent}) async {
    final a = Activity(name, sending: items.isNotEmpty, via: via, outgoing: items);
    if (items.isNotEmpty) {
      a.again = () => _direct(name, via, items, open, initiator: initiator, fast: fast, tries: tries, again: again, intent: intent);
    }
    _list(a);
    for (var n = 1; ; n++) {
      SecureSession? s;
      try {
        a.cancel.check();
        final stop = Completer<ByteChannel>();
        a.cancel.onCancel(() {
          if (!stop.isCompleted) stop.completeError(const TransferStopped('Cancelled'));
        });
        final ch = await Future.any([open(), stop.future]);
        if (!stop.isCompleted) stop.complete(ch);
        s = initiator ? await SecureSession.connect(ch, me) : await SecureSession.accept(ch, me);
        final any = await _talk(s, items, a, fast: fast, via: intent, keepWifi: true);
        if (a.active) a.set(TransferState.stopped, any ? 'Declined' : 'Connected, but neither device had anything to send');
        return;
      } catch (e) {
        await s?.close();
        if (e is TransferStopped || a.cancel.cancelled || n >= tries) return _fail(a, e);
        a.set(TransferState.connecting, again);
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  /// [reader] decides which phone reads and which answers. [everything] keeps
  /// the whole transfer on NFC, for when there is no Wi-Fi at all. Nothing is
  /// listed before the first touch.
  Future<void> overNfc({required bool reader, required bool everything, required List<SendItem> items, required void Function() onTouch, void Function()? onReady}) async {
    Future<ByteChannel> open([void Function()? ready, void Function()? touched]) =>
        reader ? openNfcReader(onReady: ready, onTouch: touched) : openNfcCard(onReady: ready, onTouch: touched);
    ByteChannel? first = await open(onReady, onTouch);
    await _direct('Tapped phone', 'NFC', items, () async {
      final c = first;
      first = null;
      if (c != null) return c;
      await cancelNfc();
      return open().timeout(const Duration(seconds: 60), onTimeout: () {
        cancelNfc();
        throw const TransferStopped('The phones were not held together again');
      });
    }, initiator: reader, fast: !everything, tries: everything ? 200 : 4, again: 'Hold the phones together again to continue');
  }

  // ---- cable ----

  MuxHost? _iphone;

  /// The device at the other end of a USB cable, whichever of the three ways
  /// it takes to reach it. Null while nothing is connected.
  Future<ByteChannel?> _cable() async {
    if (testCable case final f?) return f();
    if (Platform.isIOS) return null; // An iPhone is always the one being asked.
    if (Platform.isAndroid) {
      if (_iphone case final h?) {
        try {
          return await h.connect();
        } catch (_) {
          _iphone = null;
          await h.close();
          rethrow;
        }
      }
      switch (await Native.call<String>('usbHost')) {
        case 'android':
          return NativeUsbChannel(true);
        case 'iphone':
          final h = _iphone = await MuxHost.start(NativeUsbChannel(true));
          return h.connect();
      }
      return null;
    }
    final mux = UsbMux();
    final phones = await mux.devices();
    if (phones.isNotEmpty) return mux.connect(phones.first);
    return UsbAccessory.open();
  }

  /// Looks for the other device and talks to it for as long as [open] says so,
  /// or until something was moved. [started] is called once that begins.
  Future<void> cable(List<SendItem> items, {required bool Function() open, required void Function(String) status, required void Function() started}) async {
    while (open()) {
      ByteChannel? ch;
      try {
        ch = await _cable();
        if (ch == null) {
          status('');
        } else if (!open()) {
          await ch.close();
        } else {
          status('Connected');
          final s = await SecureSession.connect(ch, me).timeout(const Duration(seconds: 8),
              onTimeout: () => throw ChannelClosed('Open the app on the other device'));
          final a = Activity(s.peer.name, sending: items.isNotEmpty, via: 'USB cable', outgoing: items);
          a.again = () => _cableAgain(items);
          var shown = false;
          void watch() {
            if (!shown && activity.contains(a)) {
              shown = true;
              started();
            }
          }

          addListener(watch);
          try {
            if (await _talk(s, items, a, via: 'cable')) {
              if (shown && a.active) a.set(TransferState.stopped, 'Declined');
              if (shown) return;
            }
            status('Connected to ${s.peer.name}. Choose what to send there, then Cable.');
          } catch (e) {
            await s.close();
            if (!shown) rethrow;
            if (a.active) _fail(a, e);
            return;
          } finally {
            removeListener(watch);
          }
        }
      } catch (e) {
        await ch?.close();
        status(readable(e));
      }
      for (var i = 0; i < 6 && open(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    await _iphone?.close();
    _iphone = null;
  }

  Future<void> _cableAgain(List<SendItem> items) async {
    final a = Activity('Cable', sending: items.isNotEmpty, via: 'USB cable', outgoing: items)..again = () => _cableAgain(items);
    _list(a);
    final until = DateTime.now().add(const Duration(minutes: 1));
    var last = '';
    await cable(items,
        open: () => !a.cancel.cancelled && DateTime.now().isBefore(until),
        status: (t) {
          last = t;
          a.set(TransferState.connecting, t.isEmpty ? 'Connect the cable' : t);
        },
        started: () => activity.remove(a));
    if (activity.contains(a)) _fail(a, ChannelClosed(last.isEmpty ? 'Nothing was found on the cable' : last));
    notifyListeners();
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

  final Set<SecureSession> _talking = {};

  /// What the system does to connections when it ends the app.
  @visibleForTesting
  Future<void> dropConnections() => Future.wait([for (final s in _talking.toList()) s.close()]);

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _discovery?.stop();
    _mdns?.stop();
    _ble?.stop();
    _bonjour?.stop();
    _browse?.stop();
    _server?.close();
    looks.dispose();
    super.dispose();
  }
}

class _Live {
  _Live(this.token, this.sending);
  final Uint8List token;
  final List<SendItem>? sending;
  Completer<SecureSession>? waiter;
}
