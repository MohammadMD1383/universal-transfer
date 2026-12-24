import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'util.dart';

/// Everything a second device needs to connect with no typing: where we are,
/// who we are, a one-time secret, and the temporary Wi-Fi network if one is up.
///
/// The same bytes travel by QR code, NFC tap or Bluetooth. By sound they leave
/// out the secret, see [toSound].
class Ticket {
  Ticket({
    required this.name,
    required this.addresses,
    required this.port,
    required this.publicKey,
    required this.token,
    this.ssid,
    this.passphrase,
    this.senderShows = true,
  });

  final String name;
  final List<String> addresses;
  final int port;
  final Uint8List publicKey;

  /// Empty in a ticket that came by sound.
  final Uint8List token;
  final String? ssid;
  final String? passphrase;

  /// True when the device showing the ticket is the one sending.
  final bool senderShows;

  static Uint8List newToken() => randomBytes(16);

  Uint8List encode() {
    final b = BytesBuilder();
    void str(String s) {
      final e = utf8.encode(s);
      final n = e.length > 255 ? 255 : e.length;
      b.addByte(n);
      b.add(e.sublist(0, n));
    }

    b.add([1, (senderShows ? 1 : 0) | (ssid != null ? 2 : 0) | (token.isEmpty ? 4 : 0)]);
    b.add([port >> 8, port & 255]);
    b.add(publicKey);
    b.add(token);
    str(name);
    final v4 = [
      for (final a in addresses.take(6)) a.split('.').map(int.tryParse).toList(),
    ].where((a) => a.length == 4 && !a.contains(null)).toList();
    b.addByte(v4.length);
    for (final a in v4) {
      b.add(a.cast<int>());
    }
    if (ssid != null) {
      str(ssid!);
      str(passphrase ?? '');
    }
    // At the end, where versions without IPv6 do not look.
    final v6 = [
      for (final a in addresses)
        if (InternetAddress.tryParse(a) case final x? when x.type == InternetAddressType.IPv6) x.rawAddress,
    ].take(3).toList();
    b.addByte(v6.length);
    v6.forEach(b.add);
    return b.toBytes();
  }

  static Ticket decode(Uint8List d) {
    try {
      var o = 0;
      Uint8List take(int n) => d.sublist(o, o += n);
      String str() => utf8.decode(take(take(1)[0]), allowMalformed: true);
      if (take(1)[0] != 1) throw const FormatException('Newer version');
      final flags = take(1)[0];
      final pt = take(2);
      final pub = take(32), token = take(flags & 4 != 0 ? 0 : 16);
      final name = str();
      final n = take(1)[0];
      final ips = [for (var i = 0; i < n; i++) take(4).join('.')];
      final ssid = flags & 2 != 0 ? str() : null, pass = flags & 2 != 0 ? str() : null;
      if (o < d.length) {
        for (var k = take(1)[0]; k > 0; k--) {
          ips.add(InternetAddress.fromRawAddress(take(16)).address);
        }
      }
      return Ticket(
        name: name,
        addresses: ips,
        port: pt[0] << 8 | pt[1],
        publicKey: pub,
        token: token,
        ssid: ssid,
        passphrase: pass,
        senderShows: flags & 1 != 0,
      );
    } on RangeError {
      throw const FormatException('Damaged pairing code');
    }
  }

  /// Everyone in the room hears a sound. So it carries no secret, and the two
  /// devices check each other as if one had been picked from a list. Bytes are
  /// expensive here: two addresses are enough.
  Uint8List toSound() {
    final v4 = addresses.where((a) => !a.contains(':'));
    final b = Ticket(
      name: name,
      addresses: [...(v4.isEmpty ? addresses : v4).take(2)],
      port: port,
      publicKey: publicKey,
      token: Uint8List(0),
      ssid: ssid,
      passphrase: passphrase,
      senderShows: senderShows,
    ).encode();
    return concat([[_soundMark], b]);
  }

  /// Differs from how every [Bundle] starts.
  static const _soundMark = 0x55;

  /// Null when [d] is something else that was sent by sound.
  static Ticket? fromSound(Uint8List d) {
    if (d.isEmpty || d[0] != _soundMark) return null;
    try {
      final t = decode(Uint8List.sublistView(d, 1));
      return t.token.isEmpty ? t : null;
    } on FormatException {
      return null;
    }
  }

  String get fragment => base64Url.encode(encode()).replaceAll('=', '');

  /// The code to show. With [webBase] (the browser page's address) one QR code
  /// serves both cases: a phone with the app reads the ticket, any other phone
  /// opens the page. The part after # never leaves the scanning device.
  String toUri({String? webBase, String? webKey}) => webBase == null
      ? 'utransfer://p#$fragment'
      : '$webBase#t=$fragment${webKey == null ? '' : '&k=$webKey'}';

  static Ticket? tryParse(String s) {
    final i = s.indexOf('#');
    if (i < 0) return null;
    var f = s.substring(i + 1);
    if (!s.startsWith('utransfer://')) {
      if (!f.startsWith('t=')) return null;
      f = f.substring(2).split('&').first;
    }
    try {
      return decode(base64Url.decode(base64Url.normalize(f)));
    } on FormatException {
      return null;
    }
  }
}

/// The standard Wi-Fi QR text that phone cameras understand.
String wifiQr(String ssid, String pass) {
  String e(String s) =>
      s.replaceAllMapped(RegExp(r'([\\;,:"])'), (m) => '\\${m[1]}');
  return 'WIFI:T:${pass.isEmpty ? 'nopass' : 'WPA'};S:${e(ssid)};P:${e(pass)};;';
}

(String ssid, String pass)? parseWifiQr(String s) {
  if (!s.startsWith('WIFI:')) return null;
  final f = <String, String>{};
  final re = RegExp(r'([A-Z]):((?:\\.|[^;\\])*);');
  for (final m in re.allMatches(s.substring(5))) {
    f[m[1]!] = m[2]!.replaceAllMapped(RegExp(r'\\(.)'), (x) => x[1]!);
  }
  return f['S'] == null ? null : (f['S']!, f['P'] ?? '');
}
