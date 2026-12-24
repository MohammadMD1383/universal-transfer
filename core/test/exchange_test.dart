import 'dart:async';
import 'package:test/test.dart';
import 'package:transfer_core/transfer_core.dart';

Future<LocalIdentity> who(String n) async =>
    LocalIdentity(keys: await KeyPairBytes.generate(), device: DeviceInfo(n, 'test'));

class Dev {
  late LocalIdentity me;
  late LanServer srv;
  final token = Ticket.newToken();
  final arrived = Completer<SecureSession>();
  String? hosted, joined;
  bool canHost = false, canJoin = false, visible = false, up = false;

  /// Runs when someone reaches this device over the network, and when this
  /// device joins the other's.
  Future<void> Function()? onReached, onJoin;
  static Future<Dev> make(String n) async {
    final d = Dev()..me = await who(n);
    d.srv = await LanServer.bind((ch) async {
      await d.onReached?.call();
      try {
        d.arrived.complete(await SecureSession.accept(ch, d.me,
            findToken: (id) => bytesEqual(id, SecureSession.tokenId(d.token)) ? d.token : null));
      } catch (_) {}
    }, port: 0);
    return d;
  }

  FastPath get path => FastPath(
    addresses: () async => visible || hosted != null ? ['127.0.0.1'] : [],
    port: srv.port,
    token: token,
    waitForPeer: () => arrived.future,
    startHotspot: canHost ? () async => (hosted = 'net', 'pw') : null,
    hosting: up,
    joinWifi: canJoin
        ? (s, p) async {
            joined = '$s/$p';
            await onJoin?.call();
          }
        : null,
  );
}

void main() {
  Future<(Agreement, Agreement, Dev, Dev)> run(void Function(Dev, Dev) set, {bool apart = false}) async {
    final a = await Dev.make('A'), b = await Dev.make('B');
    set(a, b);
    final (x, y) = MemoryChannel.pair();
    if (apart) a.onReached = b.onReached = a.onJoin = b.onJoin = x.close;
    final s = await Future.wait([SecureSession.connect(x, a.me), SecureSession.accept(y, b.me)]);
    final r = await Future.wait([
      agree(s[0], a.me, send: false, fast: a.path),
      agree(s[1], b.me, send: true, fast: b.path),
    ]);
    expect([r[0].iSend, r[0].peerSends, r[1].iSend, r[1].peerSends], [false, true, true, false]);
    final sending = sendItems(r[1].session, [SendItem.text('moved')]);
    await readOffer(r[0].session);
    unawaited(sending.catchError((_) {}));
    await rejectOffer(r[0].session);
    await a.srv.close();
    await b.srv.close();
    return (r[0], r[1], a, b);
  }

  test('same network: moves to Wi-Fi', () async {
    final (x, y, _, _) = await run((a, b) => b.visible = true);
    expect(x.session.channel.host, isNotNull);
    expect(y.session.channel.host, isNotNull);
  });
  test('initiator creates the hotspot', () async {
    final (x, _, a, b) = await run((a, b) { a.canHost = true; b.canJoin = true; });
    expect([a.hosted, b.joined], ['net', 'net/pw']);
    expect(x.session.channel.host, isNotNull);
  });
  test('other side creates it when the initiator cannot', () async {
    final (x, _, a, b) = await run((a, b) { b.canHost = true; b.canJoin = true; a.canJoin = true; });
    expect([b.hosted, a.joined], ['net', 'net/pw']);
    expect(x.session.channel.host, isNotNull);
  });
  test('a network that is already up is used, whoever connected', () async {
    final (x, _, a, b) = await run((a, b) {
      a.canHost = b.canHost = a.canJoin = b.canJoin = b.up = true;
    });
    expect([a.hosted, b.hosted, a.joined], [null, 'net', 'net/pw']);
    expect(x.session.channel.host, isNotNull);
  });
  // One tap by NFC, or two devices that lose each other over Bluetooth. Android
  // ends NFC by itself when it asks whether to join the network.
  for (final (what, set) in <(String, void Function(Dev, Dev))>[
    ('same network', (a, b) => b.visible = true),
    ('same network, only the other way', (a, b) => a.visible = true),
    ('hotspot of the one who connected', (a, b) => a.canHost = b.canJoin = true),
    ('hotspot of the other', (a, b) => b.canHost = a.canJoin = true),
  ]) {
    test('moved apart once Wi-Fi takes over: $what', () async {
      final (x, y, _, _) = await run(set, apart: true);
      expect(x.session.channel.host, isNotNull);
      expect(y.session.channel.host, isNotNull);
    });
  }
  test('nothing faster: stays on the first link', () async {
    final (x, y, _, _) = await run((a, b) {});
    expect(x.session.channel.host, isNull);
    expect(y.session.channel.host, isNull);
  });

  test('moving to Wi-Fi does not skip the code check', () async {
    final (x, y, _, _) = await run((a, b) => b.visible = true);
    expect([x.session.verified, y.session.verified], [false, false]);
    expect(x.session.code, y.session.code);
  });
}
