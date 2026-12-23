import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:transfer_core/transfer_core.dart';

final _service = UUID.fromString('7b1d0a10-5c6e-4b7e-9d52-4f1f6b1e7a01');
final _toHost = UUID.fromString('7b1d0a11-5c6e-4b7e-9d52-4f1f6b1e7a01');
final _toGuest = UUID.fromString('7b1d0a12-5c6e-4b7e-9d52-4f1f6b1e7a01');

class BleFound {
  BleFound(this.peripheral, this.name, this.rssi);
  final Peripheral peripheral;
  final String name;
  int rssi;
}

/// Bluetooth LE works between every pair of systems, which classic Bluetooth
/// does not (iPhone apps cannot use it). Linux can connect but not be found.
class Bluetooth {
  static bool get canBeFound => !Platform.isLinux;

  static Future<void> _ready(BluetoothLowEnergyManager m) async {
    if (Platform.isAndroid) await m.authorize();
    if (m.state == BluetoothLowEnergyState.unsupported) {
      throw ChannelClosed('This device has no Bluetooth LE');
    }
    if (m.state != BluetoothLowEnergyState.poweredOn) {
      await m.stateChanged
          .firstWhere((e) => e.state == BluetoothLowEnergyState.poweredOn)
          .timeout(const Duration(seconds: 6), onTimeout: () => throw ChannelClosed('Turn Bluetooth on'));
    }
  }

  static Stream<List<BleFound>> scan() {
    final c = CentralManager();
    final found = <UUID, BleFound>{};
    StreamSubscription<DiscoveredEventArgs>? sub;
    late final StreamController<List<BleFound>> out;
    out = StreamController(
      onListen: () async {
        try {
          await _ready(c);
          sub = c.discovered.listen((e) {
            final id = e.peripheral.uuid;
            found[id] = BleFound(e.peripheral, e.advertisement.name ?? found[id]?.name ?? 'Nearby device', e.rssi);
            out.add(found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi)));
          });
          await c.startDiscovery(serviceUUIDs: [_service]);
        } catch (e) {
          out.addError(e);
        }
      },
      onCancel: () async {
        await sub?.cancel();
        try {
          await c.stopDiscovery();
        } catch (_) {}
      },
    );
    return out.stream;
  }

  static Future<ByteChannel> connect(BleFound f) async {
    final c = CentralManager(), p = f.peripheral;
    await c.connect(p).timeout(const Duration(seconds: 15));
    try {
      if (Platform.isAndroid) await c.requestMTU(p, mtu: 517);
      final all = await c.discoverGATT(p);
      final s = all.firstWhere((s) => s.uuid == _service);
      final tx = s.characteristics.firstWhere((x) => x.uuid == _toHost);
      final rx = s.characteristics.firstWhere((x) => x.uuid == _toGuest);
      final max = await c.getMaximumWriteLength(p, type: GATTCharacteristicWriteType.withoutResponse);
      final inbox = StreamController<Uint8List>();
      final a = c.characteristicNotified.listen((e) {
        if (e.peripheral.uuid == p.uuid && e.characteristic.uuid == _toGuest) inbox.add(e.value);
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
          await a.cancel();
          await b.cancel();
          await c.disconnect(p).catchError((_) {});
        },
      );
    } catch (_) {
      await c.disconnect(p).catchError((_) {});
      rethrow;
    }
  }

  /// Makes this device findable and calls [onChannel] for each that connects.
  /// Returns a function that stops it.
  static Future<Future<void> Function()> host(String name, void Function(ByteChannel) onChannel) async {
    final m = PeripheralManager();
    await _ready(m);
    final tx = GATTCharacteristic.mutable(
      uuid: _toGuest,
      properties: [GATTCharacteristicProperty.notify],
      permissions: [GATTCharacteristicPermission.read],
      descriptors: [],
    );
    final rx = GATTCharacteristic.mutable(
      uuid: _toHost,
      properties: [GATTCharacteristicProperty.write, GATTCharacteristicProperty.writeWithoutResponse],
      permissions: [GATTCharacteristicPermission.write],
      descriptors: [],
    );
    await m.removeAllServices();
    await m.addService(GATTService(uuid: _service, isPrimary: true, includedServices: [], characteristics: [rx, tx]));
    final boxes = <UUID, StreamController<Uint8List>>{};
    final subs = <StreamSubscription<Object?>>[
      m.characteristicWriteRequested.listen((e) async {
        boxes[e.central.uuid]?.add(e.request.value);
        try {
          await m.respondWriteRequest(e.request);
        } catch (_) {} // writes without response need no answer
      }),
      m.characteristicNotifyStateChanged.listen((e) async {
        final id = e.central.uuid;
        if (!e.state) {
          await boxes.remove(id)?.close();
          return;
        }
        final box = boxes[id] = StreamController<Uint8List>();
        final max = await m.getMaximumNotifyLength(e.central);
        onChannel(PacketLink(
          label: 'Bluetooth',
          maxPacket: () => max.clamp(20, 512),
          packets: box.stream,
          sendPacket: (d) => m.notifyCharacteristic(e.central, tx, value: d),
          onClose: () async => boxes.remove(id),
        ));
      }),
    ];
    await m.startAdvertising(Advertisement(
      // Windows rejects a name here and Android has little room for one.
      name: Platform.isWindows ? null : name.length > 8 ? name.substring(0, 8) : name,
      serviceUUIDs: [_service],
    ));
    return () async {
      await m.stopAdvertising().catchError((_) {});
      for (final s in subs) {
        await s.cancel();
      }
    };
  }
}
