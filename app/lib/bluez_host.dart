import 'dart:async';
import 'dart:typed_data';

import 'package:dbus/dbus.dart';
import 'package:transfer_core/transfer_core.dart';

import 'bluetooth.dart';

/// Lets a Linux computer be found and connected to over Bluetooth, by asking
/// the system's Bluetooth service (BlueZ) to announce it. The plugin used on
/// the other systems can only look for devices here.
class BluezHost {
  static const _root = '/app/universaltransfer';

  static Future<Future<void> Function()> start(String announce, Uint8List info, void Function(ByteChannel) onChannel, {DBusClient? bus}) async {
    final c = bus ?? DBusClient.system();
    try {
      final all = DBusRemoteObjectManager(c, name: 'org.bluez', path: DBusObjectPath('/'));
      final adapters = await all.getManagedObjects();
      final at = adapters.entries
          .where((e) => e.value.containsKey('org.bluez.LEAdvertisingManager1') && e.value.containsKey('org.bluez.GattManager1'))
          .firstOrNull
          ?.key;
      if (at == null) throw ChannelClosed('This Bluetooth adapter cannot be found by others');
      final host = _Host(onChannel);
      final service = DBusObjectPath('$_root/s');
      final toGuest = _Characteristic('$_root/s/c1', bleToGuest, service, ['notify'], host);
      host.out = toGuest;
      final ad = _Advertisement(announce);
      final objects = [
        DBusObject(DBusObjectPath(_root), isObjectManager: true),
        _Service(service),
        _Characteristic('$_root/s/c0', bleToHost, service, ['write', 'write-without-response'], host),
        toGuest,
        _Characteristic('$_root/s/c2', bleInfo, service, ['read'], host, info),
        ad,
      ];
      for (final o in objects) {
        await c.registerObject(o);
      }
      final adapter = DBusRemoteObject(c, name: 'org.bluez', path: at);
      final none = DBusDict.stringVariant({});
      await adapter.callMethod('org.bluez.GattManager1', 'RegisterApplication', [DBusObjectPath(_root), none],
          replySignature: DBusSignature(''));
      await adapter.callMethod('org.bluez.LEAdvertisingManager1', 'RegisterAdvertisement', [ad.path, none],
          replySignature: DBusSignature(''));
      return () async {
        host.end();
        // Leaving the bus also takes back everything announced.
        await c.close();
      };
    } catch (_) {
      await c.close();
      rethrow;
    }
  }
}

/// One guest at a time: BlueZ sends what we announce to everyone listening.
class _Host {
  _Host(this.onChannel);
  final void Function(ByteChannel) onChannel;
  late final _Characteristic out;
  StreamController<Uint8List>? _box;
  String? _guest;
  int _max = 20;

  void write(Uint8List d, Map<String, DBusValue> options) {
    final b = _box;
    if (b == null) return;
    if (options['device'] case final DBusObjectPath p) {
      _guest ??= p.value;
      if (_guest != p.value) return;
    }
    if (options['mtu'] case final DBusUint16 m) _max = m.value - 3;
    b.add(d);
  }

  void begin() {
    end();
    final box = _box = StreamController<Uint8List>();
    _guest = null;
    _max = 20;
    onChannel(PacketLink(
      label: 'Bluetooth',
      maxPacket: () => _max.clamp(20, 512),
      packets: box.stream,
      sendPacket: (d) => _box == box ? out.notify(d) : throw ChannelClosed('The other device moved away'),
      onClose: () async {
        if (_box == box) end();
      },
    ));
  }

  void end() {
    _box?.close();
    _box = null;
  }
}

class _Service extends DBusObject {
  _Service(super.path);
  static const _i = 'org.bluez.GattService1';
  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
        _i: {'UUID': const DBusString(bleService), 'Primary': const DBusBoolean(true)},
      };
  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(interfacesAndProperties[interface] ?? {});
}

class _Characteristic extends DBusObject {
  _Characteristic(String path, this.uuid, this.service, this.flags, this.host, [this.value]) : super(DBusObjectPath(path));
  final String uuid;
  final DBusObjectPath service;
  final List<String> flags;
  final _Host host;
  final Uint8List? value;
  static const _i = 'org.bluez.GattCharacteristic1';

  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
        _i: {'UUID': DBusString(uuid), 'Service': service, 'Flags': DBusArray.string(flags)},
      };

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(interfacesAndProperties[interface] ?? {});

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != _i) return DBusMethodErrorResponse.unknownInterface();
    switch (call.name) {
      case 'ReadValue':
        final v = value ?? Uint8List(0);
        final from = call.values.first.asStringVariantDict()['offset'];
        final at = from is DBusUint16 ? from.value.clamp(0, v.length) : 0;
        return DBusMethodSuccessResponse([DBusArray.byte(v.sublist(at))]);
      case 'WriteValue':
        host.write(Uint8List.fromList(call.values[0].asByteArray().toList()), call.values[1].asStringVariantDict());
        return DBusMethodSuccessResponse();
      case 'StartNotify':
        host.begin();
        return DBusMethodSuccessResponse();
      case 'StopNotify':
        host.end();
        return DBusMethodSuccessResponse();
    }
    return DBusMethodErrorResponse.unknownMethod();
  }

  Future<void> notify(Uint8List d) =>
      emitPropertiesChanged(_i, changedProperties: {'Value': DBusArray.byte(d)});
}

class _Advertisement extends DBusObject {
  _Advertisement(this.uuid) : super(DBusObjectPath('${BluezHost._root}/ad'));
  final String uuid;
  static const _i = 'org.bluez.LEAdvertisement1';
  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
        _i: {'Type': const DBusString('peripheral'), 'ServiceUUIDs': DBusArray.string([uuid])},
      };
  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(interfacesAndProperties[interface] ?? {});
  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async =>
      call.interface == _i && call.name == 'Release' ? DBusMethodSuccessResponse() : DBusMethodErrorResponse.unknownMethod();
}
