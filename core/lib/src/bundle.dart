import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'items.dart';
import 'util.dart';

/// Packs small transfers into one compact blob for the light and sound links,
/// where there is no connection to negotiate over.
class Bundle {
  static Future<Uint8List> pack(List<SendItem> items, {String? passphrase}) async {
    // A lone piece of text, the usual case for sound, costs six extra bytes.
    if (items.length == 1 && items.first.kind.isInline && items.first.name == items.first.kind.name) {
      final b = await items.first.readAll();
      final z = zlib.encode(b);
      final small = z.length < b.length;
      return _lock(concat([[small ? 4 : 3, items.first.kind.index], small ? z : b]), passphrase);
    }
    final head = utf8.encode(jsonEncode([for (final i in items) i.info]));
    final body = BytesBuilder();
    body.add((ByteData(4)..setUint32(0, head.length)).buffer.asUint8List());
    body.add(head);
    for (final i in items) {
      final b = await i.readAll();
      if (b.length != i.size) throw StateError('"${i.name}" changed while reading');
      body.add(b);
    }
    final raw = body.toBytes();
    final z = zlib.encode(raw);
    final zipped = z.length < raw.length;
    return _lock(concat([[zipped ? 1 : 0], zipped ? z : raw]), passphrase);
  }

  static Future<Uint8List> _lock(Uint8List out, String? passphrase) async {
    if (passphrase != null && passphrase.isNotEmpty) {
      final salt = randomBytes(16);
      final box = await _aead.encrypt(out, secretKey: await _derive(passphrase, salt), nonce: Uint8List(12));
      out = concat([[2], salt, box.cipherText, box.mac.bytes]);
    }
    // Every frame and sound packet has its own CRC. This one covers the whole.
    return concat([out, (ByteData(4)..setUint32(0, crc32(out))).buffer.asUint8List()]);
  }

  static bool needsPassphrase(Uint8List d) => d.isNotEmpty && d[0] == 2;

  static Future<List<ReceivedItem>> unpack(Uint8List d, {String? passphrase}) async {
    final n = d.length - 4;
    if (n < 2 || ByteData.sublistView(d).getUint32(n) != crc32(Uint8List.sublistView(d, 0, n))) {
      throw const FormatException('It was damaged on the way. Send it again.');
    }
    d = Uint8List.sublistView(d, 0, n);
    if (needsPassphrase(d)) {
      if (passphrase == null) throw const WrongPassphrase();
      try {
        d = Uint8List.fromList(await _aead.decrypt(
          SecretBox(d.sublist(17, d.length - 16), nonce: Uint8List(12), mac: Mac(d.sublist(d.length - 16))),
          secretKey: await _derive(passphrase, d.sublist(1, 17)),
        ));
      } on SecretBoxAuthenticationError {
        throw const WrongPassphrase();
      }
    }
    if (d[0] == 3 || d[0] == 4) {
      final b = d[0] == 4 ? _inflate(d.sublist(2)) : d.sublist(2);
      final k = ItemKind.values[d[1] < ItemKind.values.length ? d[1] : 0];
      return [ReceivedItem(k, k.name, b.length, bytes: b)];
    }
    final raw = d[0] == 1 ? _inflate(d.sublist(1)) : d.sublist(1);
    final h = ByteData.sublistView(raw).getUint32(0);
    final infos = (jsonDecode(utf8.decode(raw.sublist(4, 4 + h))) as List)
        .map((j) => ItemInfo.fromJson(j as Map<String, dynamic>));
    var o = 4 + h;
    return [
      for (final i in infos)
        ReceivedItem(i.kind, i.name, i.size, bytes: Uint8List.sublistView(raw, o, o += i.size)),
    ];
  }

  /// Bounded, so a tiny hostile blob cannot expand to fill memory.
  static Uint8List _inflate(Uint8List z) {
    final out = BytesBuilder(copy: false);
    final sink = zlib.decoder.startChunkedConversion(_Limited(out, 64 << 20));
    for (var i = 0; i < z.length; i += 4096) {
      sink.add(z.sublist(i, i + 4096 > z.length ? z.length : i + 4096));
    }
    sink.close();
    return out.toBytes();
  }

  static final _aead = DartChacha20.poly1305Aead();
  static Future<SecretKey> _derive(String pass, List<int> salt) => DartPbkdf2(
    macAlgorithm: DartHmac.sha256(),
    iterations: 100000,
    bits: 256,
  ).deriveKeyFromPassword(password: pass, nonce: salt);
}

class _Limited implements Sink<List<int>> {
  _Limited(this.out, this.max);
  final BytesBuilder out;
  final int max;
  @override
  void add(List<int> d) {
    if (out.length + d.length > max) throw const FormatException('Too large');
    out.add(d);
  }

  @override
  void close() {}
}

class WrongPassphrase implements Exception {
  const WrongPassphrase();
  @override
  String toString() => 'That passphrase does not open this transfer';
}
