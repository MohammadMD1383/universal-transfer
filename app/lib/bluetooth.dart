import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:geolocator/geolocator.dart';
import 'package:transfer_core/transfer_core.dart';

import 'bluez_host.dart';
import 'platform.dart';

/// Every device announces an address that starts like this and ends in its own
/// identifier, so that one glance tells which device it is.
const _prefix = '7b1d0a10-5c6e-4b7e';
const bleService = '$_prefix-9d52-4f1f6b1e7a01';
const bleToHost = '7b1d0a11-5c6e-4b7e-9d52-4f1f6b1e7a01';
const bleToGuest = '7b1d0a12-5c6e-4b7e-9d52-4f1f6b1e7a01';
const bleInfo = '7b1d0a13-5c6e-4b7e-9d52-4f1f6b1e7a01';

/// What [id] looks like when announced.
String bleAddress(String id) => '$_prefix-${id.substring(0, 4)}-${id.substring(4)}';

/// The device behind an announced address. Null when it is not this app, and
/// empty when it is but does not say which device.
String? bleOwner(String uuid) {
  final u = uuid.toLowerCase();
  if (!u.startsWith(_prefix)) return null;
  return u == bleService ? '' : u.substring(_prefix.length).replaceAll('-', '');
}

Uint8List bleInfoBytes(String id, DeviceInfo d) => utf8.encode(jsonEncode({'i': id, 'n': d.name, 'o': d.os}));

/// Something about Bluetooth that the person can read and act on.
class BluetoothTrouble extends ChannelClosed {
  BluetoothTrouble(super.message, {this.lasting = false});

  /// Trying again by itself would not help.
  final bool lasting;
}

/// The number a system gives for a failure, worth having in a bug report.
String _code(Object e) {
  final n = RegExp(r'(?:status|code): (-?\d+)').firstMatch('$e')?.group(1);
  return n == null ? '' : ' (code $n)';
}

class BleFound {
  BleFound(this.peripheral);
  final Peripheral peripheral;

  /// Empty until known. A device can be chosen before its name is known.
  String id = '', name = '', os = '';
  int rssi = 0, _tries = 0;
  DateTime seen = DateTime.now(), _next = DateTime(0);
}

/// Bluetooth LE works between every pair of systems, which classic Bluetooth
/// does not (iPhone apps cannot use it).
class Bluetooth {
  Bluetooth({
    required this.id,
    required this.device,
    required this.visible,
    required this.onChannel,
    required this.onChange,
    required this.known,
    CentralManager? central,
    PeripheralManager Function()? peripheral,
    Future<bool> Function()? locationOn,
    String? system,
  })  : _central = central ?? CentralManager(),
        _peripheral = peripheral ?? PeripheralManager.new,
        _locationOn = locationOn ?? Geolocator.isLocationServiceEnabled,
        _system = system ?? Platform.operatingSystem;

  final String id;
  final DeviceInfo device;
  final bool visible;
  final void Function(ByteChannel) onChannel;
  final void Function() onChange;

  /// Devices the network already told us about need no question over the air.
  final DeviceInfo? Function(String id) known;

  final CentralManager _central;
  final PeripheralManager Function() _peripheral;
  final Future<bool> Function() _locationOn;
  final String _system;
  bool get _android => _system == 'android';

  final Map<UUID, BleFound> _found = {};
  final List<StreamSubscription<Object?>> _subs = [];

  /// What arrives on each open connection. Closing one ends the connection.
  final Set<StreamController<Uint8List>> _inboxes = {};
  Future<void> Function()? _stopHost;
  Timer? _tidy;
  bool _asking = false, _stopped = false, _on = true;

  /// Connections this device opened, and those that others opened to it.
  int _busy = 0, _guests = 0;

  /// Ends the question for a name, because the person wants to connect.
  Completer<void>? _hurry;

  /// Each start of the announcement. An older one must not change anything.
  int _round = 0;
  String? _notSeen;

  // Whether the search hears anything at all, from any Bluetooth device.
  final List<DateTime> _scans = [];
  DateTime? _scanning;
  int _heard = 0;
  bool _again = false;
  String? _deaf;
  String _told = '';

  List<BleFound> get found => [
        for (final f in _found.values)
          if (f.id.isNotEmpty) _named(f),
      ]..sort((a, b) => b.rssi.compareTo(a.rssi));
  BleFound? byId(String id) => _found.values.where((f) => f.id == id).firstOrNull;

  BleFound _named(BleFound f) {
    if (f.os.isNotEmpty) return f;
    final d = known(f.id);
    if (d != null) {
      f
        ..name = d.name
        ..os = d.os;
    }
    return f;
  }

  /// What keeps devices from finding each other right now, in words for the
  /// person. Empty when all is well.
  List<String> get notices {
    if (!_on) return const ['Bluetooth was turned off. The search goes on once it is on again.'];
    final since = _scanning;
    return [
      ?_deaf,
      if (!visible)
        'This device is hidden in Settings, so the other one cannot see it. Pick the other device here instead.'
      else
        ?_notSeen,
      if (_deaf == null && _heard > 0 && since != null && found.isEmpty && DateTime.now().difference(since) > const Duration(seconds: 20))
        'Bluetooth works here, but no device nearby has this app open with Bluetooth on. Check the other device.',
    ];
  }

  /// Throws when Bluetooth is off, missing or not allowed. With [ask], Android
  /// first offers to switch it on. No app may do that there without a yes.
  Future<void> start({bool ask = false}) async {
    final c = _central;
    await _ready(c, ask: ask);
    if (_stopped) return;
    _subs
      ..add(c.discovered.listen(_onSeen))
      ..add(c.stateChanged.listen((e) => _onPower(e.state == BluetoothLowEnergyState.poweredOn)));
    await _scan();
    if (_stopped) return _pause();
    _tidy = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
    unawaited(_beFound());
  }

  /// False while Bluetooth is off. The search waits for it.
  bool get powered => _on;
  bool get canBeFound => _stopHost != null;

  Future<void> stop() async {
    _stopped = true;
    _tidy?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    try {
      await _central.stopDiscovery();
    } catch (_) {}
    await _endHost();
  }

  /// Systems drop the search, the announcement and every connection when
  /// Bluetooth goes off, and bring none of them back.
  Future<void> _onPower(bool on) async {
    if (on == _on || _stopped) return;
    _on = on;
    if (on) {
      onChange();
      try {
        await _scan();
      } catch (e) {
        _deaf = 'The Bluetooth search could not start again${_code(e)}. Turn Bluetooth off and on.';
      }
      unawaited(_beFound());
    } else {
      _round++;
      _found.clear();
      _scanning = _deaf = _notSeen = null;
      for (final b in _inboxes.toList()) {
        unawaited(b.close());
      }
      onChange();
      await _endHost();
    }
    onChange();
  }

  /// Android gives an app that starts more than five searches in half a
  /// minute no results, without saying so.
  Future<void> _scan() async {
    if (_android) {
      _scans.removeWhere((t) => DateTime.now().difference(t) > const Duration(seconds: 31));
      if (_scans.length >= 4) {
        await Future<void>.delayed(const Duration(seconds: 31) - DateTime.now().difference(_scans.first));
        if (_stopped || !_on || _busy > 0) return;
      }
      _scans.add(DateTime.now());
    }
    await _central.startDiscovery();
    _scanning = DateTime.now();
    _heard = 0;
  }

  Future<void> _pause() async {
    _scanning = null;
    try {
      await _central.stopDiscovery();
    } catch (_) {}
  }

  /// The system has one announcement per app. Starting a new one while an old
  /// one is being taken back would take back both.
  static Future<void> _turn = Future.value();
  static Future<void> _inTurn(Future<void> Function() work) {
    final mine = _turn.then((_) => work());
    // One that gets stuck must not keep all later ones from starting.
    _turn = mine.timeout(const Duration(seconds: 30)).catchError((_) {});
    return mine;
  }

  Future<void> _endHost() async {
    final stop = _stopHost;
    _stopHost = null;
    if (stop != null) await _inTurn(stop);
  }

  /// Announces this device, so that others find it.
  Future<void> _beFound() async {
    if (!visible) return;
    final round = ++_round;
    bool old() => _stopped || round != _round;
    for (var n = 1; ; n++) {
      try {
        await _inTurn(() async {
          if (old()) return;
          final stop = _system == 'linux'
              ? await BluezHost.start(bleAddress(id), bleInfoBytes(id, device), onChannel)
              : await _host();
          old() ? await stop() : _stopHost = stop;
        });
        if (old()) return;
        _notSeen = null;
        return onChange();
      } catch (e) {
        if (old()) return;
        final why = e is BluetoothTrouble ? '$e' : e is ChannelClosed ? '$e.' : 'Announcing it failed${_code(e)}.';
        _notSeen = 'Other devices cannot see this one. $why You can still pick the other device here.';
        onChange();
        if (n >= 3 || e is BluetoothTrouble && e.lasting) return;
        await Future<void>.delayed(Duration(seconds: 3 * n));
        if (old()) return;
      }
    }
  }

  static Future<void> _ready(BluetoothLowEnergyManager m, {bool ask = false}) async {
    if (Platform.isAndroid) {
      if (!await m.authorize()) throw ChannelClosed('Allow access to nearby devices to use Bluetooth');
      if (!(await Native.call<bool>('bluetoothOn', {'ask': ask}) ?? false)) throw ChannelClosed('Bluetooth is off');
    }
    if (m.state == BluetoothLowEnergyState.unsupported) throw ChannelClosed('This device has no Bluetooth LE');
    // On Android this can still be the answer from before the person said yes.
    if (m.state == BluetoothLowEnergyState.unauthorized && !Platform.isAndroid) throw ChannelClosed('Allow Bluetooth for this app in the system settings');
    if (m.state != BluetoothLowEnergyState.poweredOn) {
      await m.stateChanged
          .firstWhere((e) => e.state == BluetoothLowEnergyState.poweredOn)
          .timeout(const Duration(seconds: 6), onTimeout: () => throw ChannelClosed('Turn Bluetooth on'));
    }
  }

  /// Announcing has a permission of its own on Android. Right after it is
  /// given, the plugin still says "not allowed" until the app is back in front,
  /// so only a state that stays wrong counts.
  Future<void> _readyToHost(PeripheralManager m) async {
    if (_android && !await m.authorize()) {
      throw BluetoothTrouble('Allow this app to use nearby devices in the system settings.', lasting: true);
    }
    const on = BluetoothLowEnergyState.poweredOn;
    if (m.state == on) return;
    try {
      await m.stateChanged.firstWhere((e) => e.state == on).timeout(Duration(seconds: _android ? 8 : 30));
    } on TimeoutException {
      throw switch (m.state) {
        BluetoothLowEnergyState.unsupported => BluetoothTrouble('Its Bluetooth can only look for others.', lasting: true),
        BluetoothLowEnergyState.unauthorized => BluetoothTrouble('Allow Bluetooth for this app in the system settings.'),
        _ => BluetoothTrouble('Its Bluetooth did not get ready.'),
      };
    }
  }

  void _onSeen(DiscoveredEventArgs e) {
    _heard++;
    if (_deaf != null) {
      _deaf = null;
      onChange();
    }
    String? owner;
    for (final u in e.advertisement.serviceUUIDs) {
      final o = bleOwner('$u');
      if (o != null && (owner == null || o.isNotEmpty)) owner = o;
    }
    final before = _found[e.peripheral.uuid];
    if (owner == null && before == null || owner == id) return;
    final f = before ?? (_found[e.peripheral.uuid] = BleFound(e.peripheral));
    // A phone changes its Bluetooth address now and then.
    if (owner != null && owner.isNotEmpty && f.id != owner) {
      final old = _found.entries.where((x) => x.value.id == owner && x.value != f).firstOrNull;
      if (old != null) {
        f
          ..name = old.value.name
          ..os = old.value.os;
        _found.remove(old.key);
      }
      f.id = owner;
    }
    f
      ..rssi = e.rssi
      ..seen = DateTime.now();
    if (f.name.isEmpty && (e.advertisement.name?.isNotEmpty ?? false)) f.name = e.advertisement.name!;
    if (before == null) onChange();
  }

  void _tick() {
    // BlueZ reports a device once and then only when something changes.
    final old = DateTime.now().subtract(Duration(seconds: Platform.isLinux ? 90 : 20));
    final n = _found.length;
    // Nothing is heard while the search rests.
    if (_busy == 0 && _scanning != null) _found.removeWhere((_, f) => f.seen.isBefore(old));
    final said = notices.join();
    if (_found.length != n || said != _told) {
      _told = said;
      onChange();
    }
    if (_android) unawaited(_listenCheck());
    unawaited(_ask());
  }

  /// Android reports neither a search that failed nor one that it keeps
  /// empty. Hearing nothing at all is the only sign of both.
  Future<void> _listenCheck() async {
    final since = _scanning;
    if (since == null || _heard > 0 || _busy > 0 || _deaf != null) return;
    if (DateTime.now().difference(since) < const Duration(seconds: 12)) return;
    bool location;
    try {
      location = await _locationOn();
    } catch (_) {
      location = true;
    }
    if (_stopped || !_on || _busy > 0 || _heard > 0 || _scanning != since) return;
    if (location && !_again) {
      _again = true;
      await _pause();
      try {
        await _scan();
        return;
      } catch (_) {}
    }
    _deaf = location
        ? 'This phone hears no Bluetooth device at all. If the other one is close, turn Bluetooth off and on.'
        : 'This phone hears no Bluetooth device at all. Turn on Location: many Android phones hide nearby devices without it.';
    onChange();
  }

  /// There is no room for a name in the announcement, so it is read once.
  Future<void> _ask() async {
    if (_asking || _busy > 0 || _guests > 0 || !_on) return;
    final now = DateTime.now();
    final f = _found.values
        .where((f) => f.os.isEmpty && f._tries < 4 && f._next.isBefore(now) && !(f.id.isNotEmpty && known(f.id) != null))
        .firstOrNull;
    if (f == null) return;
    _asking = true;
    final hurry = _hurry = Completer<void>();
    try {
      await Future.any([
        _readInfo(f),
        hurry.future.then((_) => throw BluetoothTrouble('Interrupted')),
      ]);
      onChange();
    } catch (_) {
      if (!hurry.isCompleted) f._tries += 1;
      f._next = DateTime.now().add(Duration(seconds: 5 * f._tries));
    } finally {
      await _drop(f.peripheral);
      _asking = false;
    }
  }

  Future<void> _readInfo(BleFound f) async {
    final c = _central, p = f.peripheral;
    await c.connect(p).timeout(const Duration(seconds: 12));
    final s = (await c.discoverGATT(p).timeout(const Duration(seconds: 10))).firstWhere((s) => s.uuid == UUID.fromString(bleService));
    final x = s.characteristics.firstWhere((x) => x.uuid == UUID.fromString(bleInfo));
    final j = jsonDecode(utf8.decode(await c.readCharacteristic(p, x).timeout(const Duration(seconds: 6)))) as Map<String, dynamic>;
    f
      ..id = j['i'] as String
      ..name = j['n'] as String
      ..os = j['o'] as String;
    _found.removeWhere((_, o) => o != f && o.id == f.id);
    if (f.id == id) _found.remove(p.uuid);
  }

  /// Android does not always confirm that a connection has ended, least of
  /// all one that never came about.
  Future<void> _drop(Peripheral p) async {
    try {
      await _central.disconnect(p).timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  Future<ByteChannel> connect(BleFound f) async {
    if (!_on) throw BluetoothTrouble('Bluetooth was turned off');
    _busy++;
    if (_hurry case final h? when !h.isCompleted) h.complete();
    while (_asking) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    // Many Android phones fail to connect while they search.
    if (_android) await _pause();
    for (var n = 1; ; n++) {
      try {
        return await _open(f);
      } catch (_) {
        await _drop(f.peripheral);
        // The first attempt often fails for no reason of its own.
        if (n < 2 && _on && !_stopped) {
          await Future<void>.delayed(const Duration(milliseconds: 600));
          continue;
        }
        _done();
        if (!_on) throw BluetoothTrouble('Bluetooth was turned off');
        rethrow;
      }
    }
  }

  /// A connection has ended, so the search can go on.
  void _done() {
    if (--_busy > 0 || !_android || _stopped || !_on) return;
    // Nobody could be heard in the meantime, which does not mean they left.
    for (final f in _found.values) {
      f.seen = DateTime.now();
    }
    _scan().catchError((_) {});
  }

  /// No step may wait for ever, and each says what did not work.
  static Future<T> _step<T>(Future<T> work, int seconds, String failed) async {
    try {
      return await work.timeout(Duration(seconds: seconds));
    } on TimeoutException {
      throw BluetoothTrouble('$failed (no answer)');
    } catch (e) {
      throw BluetoothTrouble('$failed${_code(e)}');
    }
  }

  Future<ByteChannel> _open(BleFound f) async {
    final c = _central, p = f.peripheral, who = f.name.isEmpty ? 'the other device' : f.name;
    await _step(c.connect(p), 15, 'Could not connect to $who over Bluetooth');
    if (_android) {
      // Small packets are slow, but they work.
      await c.requestMTU(p, mtu: 517).timeout(const Duration(seconds: 5)).catchError((_) => 0);
    }
    final all = await _step(c.discoverGATT(p), 15, 'Connected to $who, but Bluetooth then failed');
    final s = all.where((s) => s.uuid == UUID.fromString(bleService)).firstOrNull;
    if (s == null) throw BluetoothTrouble('The app is not open on $who');
    final tx = s.characteristics.firstWhere((x) => x.uuid == UUID.fromString(bleToHost));
    final rx = s.characteristics.firstWhere((x) => x.uuid == UUID.fromString(bleToGuest));
    final max = await c.getMaximumWriteLength(p, type: GATTCharacteristicWriteType.withoutResponse);
    final inbox = StreamController<Uint8List>();
    final a = c.characteristicNotified.listen((e) {
      if (e.peripheral.uuid == p.uuid && e.characteristic.uuid == rx.uuid && !inbox.isClosed) inbox.add(e.value);
    });
    final b = c.connectionStateChanged.listen((e) {
      if (e.peripheral.uuid == p.uuid && e.state == ConnectionState.disconnected) inbox.close();
    });
    try {
      await _step(c.setCharacteristicNotifyState(p, rx, state: true), 10, 'Connected to $who, but it does not answer over Bluetooth');
    } catch (_) {
      await a.cancel();
      await b.cancel();
      rethrow;
    }
    _inboxes.add(inbox);
    return PacketLink(
      label: 'Bluetooth',
      maxPacket: () => max.clamp(20, 512),
      packets: inbox.stream,
      sendPacket: (d) => c.writeCharacteristic(p, tx, value: d, type: GATTCharacteristicWriteType.withoutResponse).timeout(_lost),
      onClose: () async {
        _inboxes.remove(inbox);
        await a.cancel();
        await b.cancel();
        await _drop(p);
        _done();
      },
    );
  }

  /// A packet whose confirmation takes this long must not hold up the others.
  static const _lost = Duration(seconds: 3);

  Future<Future<void> Function()> _host() async {
    final m = _peripheral();
    await _readyToHost(m);
    final tx = GATTCharacteristic.mutable(
      uuid: UUID.fromString(bleToGuest),
      properties: [GATTCharacteristicProperty.notify],
      permissions: [GATTCharacteristicPermission.read],
      descriptors: [],
    );
    final rx = GATTCharacteristic.mutable(
      uuid: UUID.fromString(bleToHost),
      properties: [GATTCharacteristicProperty.write, GATTCharacteristicProperty.writeWithoutResponse],
      permissions: [GATTCharacteristicPermission.write],
      descriptors: [],
    );
    final info = GATTCharacteristic.immutable(uuid: UUID.fromString(bleInfo), value: bleInfoBytes(id, device), descriptors: []);
    await m.removeAllServices();
    await m.addService(GATTService(
        uuid: UUID.fromString(bleService), isPrimary: true, includedServices: [], characteristics: [rx, tx, info]))
        .timeout(const Duration(seconds: 8));
    final boxes = <UUID, StreamController<Uint8List>>{};
    Future<void> end(UUID who) async => boxes.remove(who)?.close();
    final subs = <StreamSubscription<Object?>>[
      // The others do not tell when a guest is gone.
      if (_android)
        m.connectionStateChanged.listen((e) {
          if (e.state == ConnectionState.disconnected) end(e.central.uuid);
        }),
      m.characteristicWriteRequested.listen((e) async {
        boxes[e.central.uuid]?.add(e.request.value);
        try {
          await m.respondWriteRequest(e.request);
        } catch (_) {} // writes without response need no answer
      }),
      m.characteristicNotifyStateChanged.listen((e) async {
        final who = e.central.uuid;
        unawaited(end(who));
        if (!e.state) return;
        final box = boxes[who] = StreamController<Uint8List>();
        _inboxes.add(box);
        _guests++;
        final max = await m.getMaximumNotifyLength(e.central);
        onChannel(PacketLink(
          label: 'Bluetooth',
          maxPacket: () => max.clamp(20, 512),
          packets: box.stream,
          sendPacket: (d) => m.notifyCharacteristic(e.central, tx, value: d).timeout(_lost),
          onClose: () async {
            _guests--;
            _inboxes.remove(box);
            // The same device may already be back with a new connection.
            if (boxes[who] == box) boxes.remove(who);
          },
        ));
      }),
    ];
    Future<void> stop() async {
      await m.stopAdvertising().catchError((_) {});
      await m.removeAllServices().catchError((_) {});
      for (final s in subs) {
        await s.cancel();
      }
    }

    final apple = _system == 'ios' || _system == 'macos';
    try {
      await m.startAdvertising(Advertisement(
        // Only Apple's systems take a name here. Windows refuses one, and on
        // Android it would rename the whole phone.
        name: apple ? String.fromCharCodes(device.name.runes.take(8)) : null,
        serviceUUIDs: [UUID.fromString(bleAddress(id))],
      )).timeout(const Duration(seconds: 8));
    } catch (_) {
      await stop();
      rethrow;
    }
    return stop;
  }
}
