import 'dart:async';
import 'dart:typed_data';

import 'channel.dart';
import 'lan.dart';
import 'noise.dart';
import 'session.dart';

/// What this device can offer to move a conversation from a slow link
/// (Bluetooth, NFC) to fast Wi-Fi.
class FastPath {
  FastPath({
    required this.addresses,
    required this.port,
    required this.token,
    required this.waitForPeer,
    this.startHotspot,
    this.joinWifi,
    this.hosting = false,
  });

  final Future<List<String>> Function() addresses;
  final int port;

  /// One-time secret the other device will present when it reconnects.
  final List<int> token;

  /// Completes when the other device has connected with [token].
  final Future<SecureSession> Function() waitForPeer;

  /// Null when this device cannot create a network.
  final Future<(String ssid, String pass)> Function()? startHotspot;
  final Future<void> Function(String ssid, String pass)? joinWifi;

  /// Whether this device's temporary network is already up.
  final bool hosting;
}

class Agreement {
  Agreement(this.session, {required this.iSend, required this.peerSends, required this.meFirst});
  final SecureSession session;
  final bool iSend, peerSends;

  /// When both have something to send, the device that connected goes first.
  final bool meFirst;
}

/// Both devices say whether they have something to send, so it does not matter
/// which of them opened the connection. With [fast] on both sides the
/// conversation then moves to Wi-Fi when that is possible, or stays put.
///
/// The one who connected speaks first and says [via] what, such as a cable.
/// The other can let that decide what it sends, with [sendFor].
Future<Agreement> agree(
  SecureSession s,
  LocalIdentity me, {
  bool send = false,
  bool Function(String via)? sendFor,
  String via = '',
  FastPath? fast,
  void Function(String)? onStatus,
}) async {
  Map<String, dynamic>? first;
  if (!s.initiator) {
    first = await s.readJson();
    if (sendFor != null) send = sendFor('${first['via'] ?? ''}');
  }
  await s.sendJson({
    't': 'intent',
    'send': send,
    'via': via,
    if (fast != null) ...{
      'ips': await fast.addresses(),
      'port': fast.port,
      'token': fast.token,
      'host': fast.startHotspot != null,
      'join': fast.joinWifi != null,
      'up': fast.hosting,
      'says': true,
    },
  });
  final p = first ?? await s.readJson();
  if (p['t'] != 'intent') throw const HandshakeFailed('Unexpected answer');
  Agreement on(SecureSession x) {
    // The one-time token came over [s], so the new link is only as trustworthy
    // as [s] was: people still compare codes if they had not done so.
    x.verified = s.verified;
    return Agreement(x, iSend: send, peerSends: p['send'] == true, meFirst: s.initiator);
  }

  if (fast == null || p['port'] == null) return on(s);

  Future<SecureSession> reach(List<String> ips, int port, int tries) async {
    for (var i = 1; ; i++) {
      ByteChannel? ch;
      try {
        ch = await connectAny(ips, port, timeout: const Duration(seconds: 2));
        final n = await SecureSession.connect(ch, me,
            token: Uint8List.fromList((p['token'] as List).cast<int>()), expectPeer: s.peerKey);
        return n;
      } catch (_) {
        if (i >= tries) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
    }
  }

  // The slow link may end as soon as the network has taken over, or before
  // that: people move two phones apart after one tap, and Android ends NFC
  // itself when it asks whether to join a network. So the other device arriving
  // over the network counts as much as its word, for [after] the link is gone.
  final arriving = fast.waitForPeer();
  Future<(SecureSession?, Map<String, dynamic>)> hear(Duration limit, {required Duration after}) {
    Future<(SecureSession?, Map<String, dynamic>)> word() async {
      try {
        return (null, await s.readJson());
      } catch (_) {
        final n = await Future.any<SecureSession?>([arriving, Future.delayed(after)]);
        if (n == null) rethrow;
        return (n, const <String, dynamic>{});
      }
    }

    return Future.any([arriving.then((n) => (n, const <String, dynamic>{})), word()]).timeout(limit);
  }

  /// For when the network link is up already, and is itself the message.
  Future<void> say(Map<String, dynamic> m) async {
    try {
      await s.sendJson(m);
    } catch (_) {}
  }

  // 1. Already on the same network? Each side tries, because a firewall may
  // let only one of them in.
  final hold = s.channel.physical ? '. Keep the phones together' : '';
  onStatus?.call('Looking for a faster connection$hold');
  for (final mine in [s.initiator, !s.initiator]) {
    if (!mine) {
      final (came, m) = await hear(const Duration(seconds: 60), after: const Duration(seconds: 3));
      if (came == null && m['lan'] != true) continue;
      final n = came ?? await arriving.timeout(const Duration(seconds: 20));
      unawaited(s.close());
      return on(n);
    }
    SecureSession? n;
    try {
      n = await reach((p['ips'] as List).cast<String>(), p['port'] as int, 1);
    } catch (_) {}
    if (n == null) {
      await s.sendJson({'t': 'path', 'lan': false});
    } else {
      await say({'t': 'path', 'lan': true});
      unawaited(s.close());
      return on(n);
    }
  }

  // 2. Otherwise one of them creates a temporary network for the other.
  final iCan = fast.startHotspot != null && p['join'] == true;
  final peerCan = p['host'] == true && fast.joinWifi != null;
  // A network that is already up is used rather than a second one created.
  // Versions that do not say so leave it to the one who connected.
  final up = p['up'];
  final iGoFirst = up is bool && up != fast.hosting ? fast.hosting : s.initiator;
  final iHost = iCan && (iGoFirst || !peerCan);
  if (iHost) {
    onStatus?.call('Creating a temporary Wi-Fi network$hold');
    try {
      final (ssid, pass) = await fast.startHotspot!(); // may have to ask the person
      await s.sendJson({'t': 'ap', 'ssid': ssid, 'pass': pass, 'ips': await fast.addresses()});
    } catch (_) {
      await s.sendJson({'t': 'ap'});
      return on(s);
    }
    var (came, m) = await hear(const Duration(seconds: 75), after: Duration.zero);
    // It has the name of the network, so it can come without another word.
    if (came == null && m['t'] == 'joining') {
      onStatus?.call('Waiting for the other device to join the temporary Wi-Fi');
      // Long enough to switch Wi-Fi on there first.
      (came, m) = await hear(const Duration(minutes: 3), after: const Duration(minutes: 2));
    }
    if (came == null && m['ok'] != true) return on(s);
    final n = came ?? await arriving.timeout(const Duration(seconds: 20));
    unawaited(s.close());
    return on(n);
  }
  if (peerCan) {
    onStatus?.call('Joining the other device\'s temporary Wi-Fi');
    final m = await s.readJson().timeout(const Duration(minutes: 3));
    if (m['ssid'] == null) return on(s);
    if (p['says'] == true) {
      await s.sendJson({'t': 'joining'});
      await Future<void>.delayed(const Duration(milliseconds: 200)); // to get across before the question
    }
    try {
      await fast.joinWifi!(m['ssid'] as String, m['pass'] as String);
      final n = await reach((m['ips'] as List).cast<String>(), p['port'] as int, 12);
      await say({'t': 'joined', 'ok': true});
      unawaited(s.close());
      return on(n);
    } catch (_) {
      await s.sendJson({'t': 'joined', 'ok': false});
    }
  }
  return on(s);
}
