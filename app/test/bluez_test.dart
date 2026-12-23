@TestOn('linux')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transfer_core/transfer_core.dart';
import 'package:universal_transfer/bluetooth.dart';
import 'package:universal_transfer/bluez_host.dart';

/// Stands in for the system's Bluetooth service and one phone that connects.
class FakeBluez extends DBusObject {
  FakeBluez() : super(DBusObjectPath('/org/bluez/hci0'));
  String? app, owner, ad;
  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties =>
      {'org.bluez.GattManager1': {}, 'org.bluez.LEAdvertisingManager1': {}};
  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall c) async {
    final path = c.values.first.asObjectPath().value;
    c.name == 'RegisterApplication' ? app = path : ad = path;
    owner = c.sender;
    return DBusMethodSuccessResponse();
  }
}

void main() {
  test('a phone connects to a Linux computer over Bluetooth', () async {
    final d = await Process.start('dbus-daemon', ['--session', '--nofork', '--print-address']);
    addTearDown(d.kill);
    final address = DBusAddress(await d.stdout.map(String.fromCharCodes).first.then((s) => s.trim()));
    final sys = DBusClient(address), fake = FakeBluez();
    await sys.requestName('org.bluez');
    await sys.registerObject(DBusObject(DBusObjectPath('/'), isObjectManager: true));
    await sys.registerObject(fake);

    Future<LocalIdentity> who(String n) async => LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, 'test'));
    final computer = await who('Computer'), phone = await who('Phone');
    final id = Discovery.shortId(computer.keys.public);
    final heard = Completer<SecureSession>();
    final stop = await BluezHost.start(bleAddress(id), bleInfoBytes(id, computer.device),
        (ch) => heard.complete(SecureSession.accept(ch, computer)), bus: DBusClient(address));

    // What it announces.
    final ad = await DBusRemoteObject(sys, name: fake.owner!, path: DBusObjectPath(fake.ad!)).getAllProperties('org.bluez.LEAdvertisement1');
    expect(ad['Type'], const DBusString('peripheral'));
    expect(bleOwner(ad['ServiceUUIDs']!.asStringArray().single), id);
    final tree = await DBusRemoteObjectManager(sys, name: fake.owner!, path: DBusObjectPath(fake.app!)).getManagedObjects();
    DBusRemoteObject at(String uuid) => DBusRemoteObject(sys, name: fake.owner!, path: tree.entries
        .firstWhere((e) => e.value['org.bluez.GattCharacteristic1']?['UUID'] == DBusString(uuid)).key);
    expect(tree.values.where((v) => v['org.bluez.GattService1']?['UUID'] == const DBusString(bleService)), hasLength(1));
    const i = 'org.bluez.GattCharacteristic1';
    final info = await at(bleInfo).callMethod(i, 'ReadValue', [DBusDict.stringVariant({'offset': const DBusUint16(0)})]);
    expect(String.fromCharCodes(info.values.first.asByteArray()), contains('"n":"Computer"'));

    // The phone's end of the link.
    final inbox = StreamController<Uint8List>(), out = at(bleToGuest), into = at(bleToHost);
    final sub = out.propertiesChanged.listen((s) {
      if (s.changedProperties['Value'] case final v?) inbox.add(Uint8List.fromList(v.asByteArray().toList()));
    });
    await out.callMethod(i, 'StartNotify', []);
    final options = DBusDict.stringVariant({
      'device': DBusObjectPath('/org/bluez/hci0/dev_1'),
      'mtu': const DBusUint16(247),
    });
    final link = PacketLink(
      label: 'Bluetooth',
      maxPacket: () => 244,
      packets: inbox.stream,
      sendPacket: (p) => into.callMethod(i, 'WriteValue', [DBusArray.byte(p), options]),
      onClose: () async => out.callMethod(i, 'StopNotify', []),
    );
    final s = await SecureSession.connect(link, phone), c = await heard.future;
    expect(s.code, c.code);
    final data = randomBytes(60000), dir = Directory.systemTemp.createTempSync('utble');
    final got = () async => receiveItems(c, await readOffer(c), dir);
    final r = got();
    await sendItems(s, [SendItem.bytes(data, kind: ItemKind.file, name: 'x.bin')]);
    await r;
    expect(File('${dir.path}/x.bin').readAsBytesSync(), data);
    await s.close();
    await stop();
    await sub.cancel();
    await sys.close();
    dir.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('announced addresses name their device', () {
    expect(bleOwner(bleAddress('0123456789abcdef')), '0123456789abcdef');
    expect(bleOwner(bleService), '');
    expect(bleOwner('0000180f-0000-1000-8000-00805f9b34fb'), null);
  });
}
