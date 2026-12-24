import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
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

class BleFound {
  BleFound(this.peripheral);
  final Peripheral peripheral;

  /// Empty until known.
  String id = '', name = '', os = '';
  int rssi = 0, _tries = 0;
  DateTime seen = DateTime.now(), _next = DateTime(0);
}

/// Bluetooth LE works between every pair of systems, which classic Bluetooth
/// does not (iPhone apps cannot use it).
class Bluetooth {
  Bluetooth({required this.id, required this.device, required this.visible, required this.onChannel, required this.onChange, required this.known});

  final String id;
  final DeviceInfo device;
  final bool visible;
  final void Function(ByteChannel) onChannel;
  final void Function() onChange;

  /// Devices the network already told us about need no question over the air.
  final bool Function(String id) known;

  final Map<UUID, BleFound> _found = {};
  final List<StreamSubscription<Object?>> _subs = [];
  Future<void> Function()? _stopHost;
  Timer? _tidy;
  bool _asking = false, _busy = false, _stopped = false;

  List<BleFound> get found => [
        for (final f in _found.values)
          if (f.id.isNotEmpty && f.name.isNotEmpty) f,
      ]..sort((a, b) => b.rssi.compareTo(a.rssi));
  BleFound? byId(String id) => _found.values.where((f) => f.id == id).firstOrNull;

  /// Throws when Bluetooth is off, missing or not allowed. With [ask], Android
  /// first offers to switch it on. No app may do that there without a yes.
  Future<void> start({bool ask = false}) async {
    final c = CentralManager();
    await _ready(c, ask: ask);
    if (_stopped) return;
    _subs.add(c.discovered.listen(_onSeen));
    await c.startDiscovery();
    _tidy = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
    if (!visible) return;
    try {
      final stop = Platform.isLinux
          ? await BluezHost.start(bleAddress(id), bleInfoBytes(id, device), onChannel)
          : await _host();
      _stopped ? await stop() : _stopHost = stop;
    } catch (_) {
      // Some adapters can look but cannot be found. The other device then has
      // to be the one that is found.
      if (_stopped) return;
      onChange();
    }
  }

  bool get canBeFound => _stopHost != null;

  Future<void> stop() async {
    _stopped = true;
    _tidy?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    try {
      await CentralManager().stopDiscovery();
    } catch (_) {}
    await _stopHost?.call();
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

  void _onSeen(DiscoveredEventArgs e) {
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
    if (!_busy) _found.removeWhere((_, f) => f.seen.isBefore(old));
    if (_found.length != n) onChange();
    _ask();
  }

  /// There is no room for a name in the announcement, so it is read once.
  Future<void> _ask() async {
    if (_asking || _busy) return;
    final now = DateTime.now();
    final f = _found.values
        .where((f) => f.os.isEmpty && f._tries < 4 && f._next.isBefore(now) && !(f.id.isNotEmpty && known(f.id)))
        .firstOrNull;
    if (f == null) return;
    _asking = true;
    final c = CentralManager(), p = f.peripheral;
    try {
      await c.connect(p).timeout(const Duration(seconds: 12));
      final s = (await c.discoverGATT(p)).firstWhere((s) => s.uuid == UUID.fromString(bleService));
      final x = s.characteristics.firstWhere((x) => x.uuid == UUID.fromString(bleInfo));
      final j = jsonDecode(utf8.decode(await c.readCharacteristic(p, x))) as Map<String, dynamic>;
      f
        ..id = j['i'] as String
        ..name = j['n'] as String
        ..os = j['o'] as String;
      _found.removeWhere((_, o) => o != f && o.id == f.id);
      if (f.id == id) _found.remove(p.uuid);
      onChange();
    } catch (_) {
      f
        .._tries += 1
        .._next = DateTime.now().add(Duration(seconds: 5 * f._tries));
    } finally {
      _asking = false;
      if (!_busy) await c.disconnect(p).catchError((_) {});
    }
  }

  Future<ByteChannel> connect(BleFound f) async {
    final c = CentralManager(), p = f.peripheral;
    _busy = true;
    while (_asking) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    try {
      await c.connect(p).timeout(const Duration(seconds: 15), onTimeout: () => throw ChannelClosed('No answer over Bluetooth'));
      if (Platform.isAndroid) await c.requestMTU(p, mtu: 517);
      final all = await c.discoverGATT(p);
      final s = all.firstWhere((s) => s.uuid == UUID.fromString(bleService), orElse: () => throw ChannelClosed('The app is not open on the other device'));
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
      await c.setCharacteristicNotifyState(p, rx, state: true);
      return PacketLink(
        label: 'Bluetooth',
        maxPacket: () => max.clamp(20, 512),
        packets: inbox.stream,
        sendPacket: (d) => c.writeCharacteristic(p, tx, value: d, type: GATTCharacteristicWriteType.withoutResponse),
        onClose: () async {
          _busy = false;
          await a.cancel();
          await b.cancel();
          await c.disconnect(p).catchError((_) {});
        },
      );
    } catch (_) {
      _busy = false;
      await c.disconnect(p).catchError((_) {});
      rethrow;
    }
  }

  Future<Future<void> Function()> _host() async {
    final m = PeripheralManager();
    await _ready(m);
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
        uuid: UUID.fromString(bleService), isPrimary: true, includedServices: [], characteristics: [rx, tx, info]));
    final boxes = <UUID, StreamController<Uint8List>>{};
    final subs = <StreamSubscription<Object?>>[
      m.characteristicWriteRequested.listen((e) async {
        boxes[e.central.uuid]?.add(e.request.value);
        try {
          await m.respondWriteRequest(e.request);
        } catch (_) {} // writes without response need no answer
      }),
      m.characteristicNotifyStateChanged.listen((e) async {
        final who = e.central.uuid;
        if (!e.state) {
          await boxes.remove(who)?.close();
          return;
        }
        final box = boxes[who] = StreamController<Uint8List>();
        final max = await m.getMaximumNotifyLength(e.central);
        onChannel(PacketLink(
          label: 'Bluetooth',
          maxPacket: () => max.clamp(20, 512),
          packets: box.stream,
          sendPacket: (d) => m.notifyCharacteristic(e.central, tx, value: d),
          onClose: () async => boxes.remove(who),
        ));
      }),
    ];
    final apple = Platform.isIOS || Platform.isMacOS;
    await m.startAdvertising(Advertisement(
      // Only Apple's systems take a name here. Windows refuses one, and on
      // Android it would rename the whole phone.
      name: apple ? String.fromCharCodes(device.name.runes.take(8)) : null,
      serviceUUIDs: [UUID.fromString(bleAddress(id))],
    ));
    return () async {
      await m.stopAdvertising().catchError((_) {});
      await m.removeAllServices().catchError((_) {});
      for (final s in subs) {
        await s.cancel();
      }
    };
  }
}
