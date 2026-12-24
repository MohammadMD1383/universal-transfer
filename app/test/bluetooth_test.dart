import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/bluetooth.dart';

/// One phone's address on the air.
class Spot implements Peripheral, Central {
  Spot(this.uuid);
  @override
  final UUID uuid;
}

mixin Power {
  BluetoothLowEnergyState state = BluetoothLowEnergyState.poweredOn;
  final _states = StreamController<BluetoothLowEnergyStateChangedEventArgs>.broadcast();
  Stream<BluetoothLowEnergyStateChangedEventArgs> get stateChanged => _states.stream;
  void power(BluetoothLowEnergyState s) {
    state = s;
    _states.add(BluetoothLowEnergyStateChangedEventArgs(s));
  }
}

/// Stands in for the part of Android that looks for devices and connects.
class FakeCentral with Power implements CentralManager {
  FakeCentral(this.me);
  final Spot me;
  FakeHost? other;
  int searches = 0, connects = 0;
  Future<void> Function()? onConnect;
  final _seen = StreamController<DiscoveredEventArgs>.broadcast();
  final _links = StreamController<PeripheralConnectionStateChangedEventArgs>.broadcast();
  final _told = StreamController<GATTCharacteristicNotifiedEventArgs>.broadcast();

  void see(Spot who, String id) => _seen.add(DiscoveredEventArgs(who, -50, Advertisement(serviceUUIDs: [UUID.fromString(bleAddress(id))])));

  @override
  Stream<DiscoveredEventArgs> get discovered => _seen.stream;
  @override
  Stream<PeripheralConnectionStateChangedEventArgs> get connectionStateChanged => _links.stream;
  @override
  Stream<GATTCharacteristicNotifiedEventArgs> get characteristicNotified => _told.stream;
  @override
  Future<void> startDiscovery({List<UUID>? serviceUUIDs}) async => searches++;
  @override
  Future<void> stopDiscovery() async {}
  @override
  Future<void> connect(Peripheral p) async {
    connects++;
    await onConnect?.call();
  }

  @override
  Future<void> disconnect(Peripheral p) async {
    other?.links.add(CentralConnectionStateChangedEventArgs(me, ConnectionState.disconnected));
    _links.add(PeripheralConnectionStateChangedEventArgs(p, ConnectionState.disconnected));
  }

  @override
  Future<int> requestMTU(Peripheral p, {required int mtu}) async => mtu;
  @override
  Future<int> getMaximumWriteLength(Peripheral p, {required GATTCharacteristicWriteType type}) async => 512;
  @override
  Future<List<GATTService>> discoverGATT(Peripheral p) async => other!.services;
  @override
  Future<void> setCharacteristicNotifyState(Peripheral p, GATTCharacteristic x, {required bool state}) async {
    other!
      ..guest = this
      ..host = p
      ..notify.add(GATTCharacteristicNotifyStateChangedEventArgs(me, x, state));
  }

  @override
  Future<void> writeCharacteristic(Peripheral p, GATTCharacteristic x,
          {required Uint8List value, required GATTCharacteristicWriteType type}) async =>
      other!.writes.add(GATTCharacteristicWriteRequestedEventArgs(me, x, Written(value)));
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

class Written implements GATTWriteRequest {
  Written(this.value);
  @override
  final Uint8List value;
  @override
  int get offset => 0;
}

/// Stands in for the part of Android that announces and is connected to.
class FakeHost with Power implements PeripheralManager {
  List<GATTService> services = [];
  Advertisement? announced;
  Object? refuses;
  FakeCentral? guest;
  Peripheral? host;
  final links = StreamController<CentralConnectionStateChangedEventArgs>.broadcast();
  final notify = StreamController<GATTCharacteristicNotifyStateChangedEventArgs>.broadcast();
  final writes = StreamController<GATTCharacteristicWriteRequestedEventArgs>.broadcast();

  @override
  // The real one never answers when it is asked right after it was made.
  Future<bool> authorize() => Completer<bool>().future;
  @override
  Stream<CentralConnectionStateChangedEventArgs> get connectionStateChanged => links.stream;
  @override
  Stream<GATTCharacteristicNotifyStateChangedEventArgs> get characteristicNotifyStateChanged => notify.stream;
  @override
  Stream<GATTCharacteristicWriteRequestedEventArgs> get characteristicWriteRequested => writes.stream;
  @override
  Future<void> respondWriteRequest(GATTWriteRequest r) async {}
  @override
  Future<void> addService(GATTService s) async => services.add(s);
  @override
  Future<void> removeAllServices() async => services = [];
  @override
  Future<void> startAdvertising(Advertisement a) async {
    if (refuses case final e?) throw e;
    announced = a;
  }

  @override
  Future<void> stopAdvertising() async => announced = null;
  @override
  Future<int> getMaximumNotifyLength(Central c) async => 512;
  @override
  Future<void> notifyCharacteristic(Central c, GATTCharacteristic x, {required Uint8List value}) async =>
      guest!._told.add(GATTCharacteristicNotifiedEventArgs(host!, x, value));
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

const _a = 'aaaaaaaaaaaaaaaa', _b = 'bbbbbbbbbbbbbbbb';
final _spotA = Spot(UUID.fromString('00000000-0000-0000-0000-00000000000a'));
final _spotB = Spot(UUID.fromString('00000000-0000-0000-0000-00000000000b'));

Bluetooth phone(FakeCentral c, FakeHost h,
        {String id = _a, DeviceInfo? Function(String)? known, void Function(ByteChannel)? onChannel, bool location = true, bool visible = true}) =>
    Bluetooth(
      id: id,
      device: DeviceInfo('Phone $id', 'android'),
      visible: visible,
      onChannel: onChannel ?? (_) {},
      onChange: () {},
      known: known ?? (_) => null,
      central: c,
      peripheral: () => h,
      locationOn: () async => location,
      system: 'android',
    );

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

void main() {
  test('a device on the same network is listed over Bluetooth too', () async {
    final c = FakeCentral(_spotA), b = phone(c, FakeHost(), known: (id) => id == _b ? const DeviceInfo('Kitchen', 'android') : null);
    await b.start();
    addTearDown(b.stop);
    c.see(_spotB, _b);
    await settle();
    expect(b.found.single.name, 'Kitchen');
    expect(c.connects, 0);
  });

  test('a device can be chosen before its name is known', () async {
    final c = FakeCentral(_spotA), b = phone(c, FakeHost());
    await b.start();
    addTearDown(b.stop);
    c.see(_spotB, _b);
    await settle();
    expect(b.found.single.id, _b);
  });

  test('announces itself when the permission was given a moment ago', () async {
    final h = FakeHost()..state = BluetoothLowEnergyState.unauthorized;
    final b = phone(FakeCentral(_spotA), h);
    await b.start();
    addTearDown(b.stop);
    await settle();
    expect(h.announced, null);
    h.power(BluetoothLowEnergyState.poweredOn);
    await settle();
    expect(bleOwner('${h.announced!.serviceUUIDs.single}'), _a);
    expect(b.notices, isEmpty);
  });

  test('says why others cannot see it', () async {
    final h = FakeHost()..refuses = StateError('Start advertising failed with error code: 2');
    final b = phone(FakeCentral(_spotA), h);
    await b.start();
    addTearDown(b.stop);
    await settle();
    expect(b.notices.single, allOf(contains('cannot see this one'), contains('code 2')));
    final hidden = phone(FakeCentral(_spotA), FakeHost(), visible: false);
    await hidden.start();
    addTearDown(hidden.stop);
    expect(hidden.notices.single, contains('hidden in Settings'));
  });

  test('goes on by itself after Bluetooth was off', () async {
    final c = FakeCentral(_spotA), h = FakeHost(), b = phone(c, h);
    await b.start();
    addTearDown(b.stop);
    await settle();
    c.see(_spotB, _b);
    await settle();
    c.power(BluetoothLowEnergyState.poweredOff);
    h.power(BluetoothLowEnergyState.poweredOff);
    await settle();
    expect(b.found, isEmpty);
    expect(b.notices.single, contains('turned off'));
    h.power(BluetoothLowEnergyState.poweredOn);
    c.power(BluetoothLowEnergyState.poweredOn);
    await settle();
    expect(c.searches, 2);
    expect(h.announced, isNotNull);
    expect(b.notices, isEmpty);
  });

  test('says that Location is off when nothing at all is heard', () async {
    final b = phone(FakeCentral(_spotA), FakeHost(), location: false);
    await b.start();
    addTearDown(b.stop);
    await Future<void>.delayed(const Duration(seconds: 16));
    expect(b.notices.single, contains('Turn on Location'));
  });

  test('two phones connect over Bluetooth and a file arrives', () async {
    Future<LocalIdentity> who(String n) async => LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, 'android'));
    final one = await who('One'), two = await who('Two');
    final host = FakeHost(), c = FakeCentral(_spotA)..other = host;
    // The first attempt fails, as it often does.
    var n = 0;
    c.onConnect = () async => n++ == 0 ? throw StateError('Connect failed with status: 133') : null;
    final heard = Completer<SecureSession>();
    final a = phone(c, FakeHost(), known: (_) => const DeviceInfo('Two', 'android'));
    final b = phone(FakeCentral(_spotB), host, id: _b, onChannel: (ch) => heard.complete(SecureSession.accept(ch, two)));
    await a.start();
    await b.start();
    addTearDown(a.stop);
    addTearDown(b.stop);
    c.see(_spotB, _b);
    await settle();
    final s = await SecureSession.connect(await a.connect(a.found.single), one), r = await heard.future;
    final data = randomBytes(60000), dir = Directory.systemTemp.createTempSync('utble');
    addTearDown(() => dir.deleteSync(recursive: true));
    final got = readOffer(r).then((o) => receiveItems(r, o, dir));
    await sendItems(s, [SendItem.bytes(data, kind: ItemKind.file, name: 'x.bin')]);
    await got;
    expect(File('${dir.path}/x.bin').readAsBytesSync(), data);
    await s.close();
    await r.ended.timeout(const Duration(seconds: 5));
    // The search goes on once the connection has ended.
    await settle();
    expect(c.searches, 2);
  }, timeout: const Timeout(Duration(seconds: 40)));

  // Last, because what it leaves behind stays in its own, stopped time.
  testWidgets('a connection that never comes about ends with a reason', (t) async {
    final c = FakeCentral(_spotA)..onConnect = () => Completer<void>().future;
    final b = phone(c, FakeHost(), known: (_) => const DeviceInfo('Kitchen', 'android'));
    await b.start();
    c.see(_spotB, _b);
    await t.pump(const Duration(milliseconds: 100));
    Object? error;
    unawaited(b.connect(b.found.single).then<void>((_) {}, onError: (Object e) => error = e));
    await t.pump(const Duration(seconds: 15));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 15));
    await t.pump(const Duration(seconds: 1));
    expect('$error', 'Could not connect to Kitchen over Bluetooth (no answer)');
    expect(c.connects, 2);
    unawaited(b.stop());
    await t.pump(const Duration(seconds: 1));
  });
}
