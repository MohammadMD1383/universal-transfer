import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'channel.dart';

/// Registered by the Android app's card service and listed in the iPhone app's
/// Info.plist. First byte F0 marks a private application.
final Uint8List nfcAid = Uint8List.fromList([0xF0, 0x55, 0x54, 0x52, 0x41, 0x4E, 0x53, 0x01]);

const int _ins = 0x10;
const int _flagMore = 1, _flagClosed = 2;

/// Phone acting as the NFC reader. NFC lets only the reader start an exchange,
/// so it keeps asking, carrying our bytes out and the other phone's bytes back.
class NfcReaderChannel extends ByteChannel {
  NfcReaderChannel(this._transceive, {this.maxSend = 250, this.maxReceive = 250, this.onClose});

  /// Sends one command and returns the full answer, status bytes included.
  final Future<Uint8List> Function(Uint8List apdu) _transceive;
  final int maxSend, maxReceive;
  final Future<void> Function()? onClose;
  final StreamController<Uint8List> _in = StreamController();
  final BytesBuilder _out = BytesBuilder();
  final List<Completer<void>> _drained = [];
  bool _closed = false, _closing = false;

  static Uint8List selectApdu() =>
      Uint8List.fromList([0x00, 0xA4, 0x04, 0x00, nfcAid.length, ...nfcAid, 0x00]);

  Future<void> start() async {
    final r = await _transceive(selectApdu());
    if (!_ok(r)) throw ChannelClosed('The other phone is not ready to receive by NFC');
    unawaited(_loop());
  }

  static bool _ok(Uint8List r) =>
      r.length >= 2 && r[r.length - 2] == 0x90 && r[r.length - 1] == 0;

  Future<void> _loop() async {
    try {
      while (true) {
        final all = _out.takeBytes();
        final n = min(all.length, maxSend - 2);
        if (n < all.length) _out.add(Uint8List.sublistView(all, n));
        final last = _closing && n == all.length;
        final body = Uint8List(2 + n)
          ..buffer.asByteData().setUint16(0, maxReceive)
          ..setAll(2, Uint8List.sublistView(all, 0, n));
        final ext = body.length > 255 || maxReceive > 255;
        final r = await _transceive(Uint8List.fromList([
          0x80, _ins, last ? 1 : 0, 0,
          if (ext) ...[0, body.length >> 8, body.length & 255] else body.length,
          ...body,
          if (ext) ...[0, 0] else 0,
        ]));
        if (!_ok(r) || r.length < 3) throw ChannelClosed();
        if (_out.isEmpty) {
          for (final c in _drained) {
            c.complete();
          }
          _drained.clear();
        }
        final d = Uint8List.sublistView(r, 1, r.length - 2);
        if (d.isNotEmpty) _in.add(d);
        if (last || r[0] & _flagClosed != 0) break;
        if (n == 0 && d.isEmpty && r[0] & _flagMore == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
      }
    } catch (_) {}
    await _end();
  }

  Future<void> _end() async {
    if (_closed) return;
    _closed = true;
    for (final c in _drained) {
      c.completeError(ChannelClosed('The phones moved apart'));
    }
    _drained.clear();
    unawaited(_in.close());
    await onClose?.call();
  }

  @override
  String get label => 'NFC';
  @override
  bool get physical => true;
  @override
  int get chunkSize => 1024;
  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  Future<void> write(Uint8List data) async {
    if (_closed || _closing) throw ChannelClosed();
    _out.add(data);
    if (_out.length > 4096) {
      final c = Completer<void>();
      _drained.add(c);
      await c.future;
    }
  }

  @override
  Future<void> close() async {
    _closing = true;
    for (var i = 0; !_closed && i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    await _end();
  }
}

/// Phone acting as the NFC card. [handle] answers each command from the reader.
class NfcCardChannel extends ByteChannel {
  NfcCardChannel({this.onClose});
  final Future<void> Function()? onClose;
  final StreamController<Uint8List> _in = StreamController();
  final BytesBuilder _out = BytesBuilder();
  final List<Completer<void>> _drained = [];
  bool _closed = false, _closing = false;

  static bool isSelect(Uint8List a) =>
      a.length >= 5 + nfcAid.length && a[1] == 0xA4 && a[2] == 0x04;

  static final Uint8List selected = Uint8List.fromList([0x90, 0x00]);

  Uint8List handle(Uint8List a) {
    if (a.length < 7 || a[0] != 0x80 || a[1] != _ins || _closed) {
      return Uint8List.fromList([0x6A, 0x82]);
    }
    final ext = a[4] == 0;
    final o = ext ? 7 : 5, len = ext ? a[5] << 8 | a[6] : a[4];
    if (len < 2 || a.length < o + len) return Uint8List.fromList([0x67, 0x00]);
    final room = min(a[o] << 8 | a[o + 1], 60000) - 3;
    if (len > 2) _in.add(Uint8List.fromList(a.sublist(o + 2, o + len)));
    final all = _out.takeBytes();
    final n = min(all.length, room);
    if (n < all.length) {
      _out.add(Uint8List.sublistView(all, n));
    } else {
      for (final c in _drained) {
        c.complete();
      }
      _drained.clear();
    }
    final done = _closing && n == all.length;
    final r = Uint8List(n + 3)
      ..[0] = (n < all.length ? _flagMore : 0) | (done ? _flagClosed : 0)
      ..setAll(1, Uint8List.sublistView(all, 0, n))
      ..[n + 1] = 0x90;
    if (done || a[2] == 1) unawaited(_end());
    return r;
  }

  /// The phones were moved apart.
  void lost() => unawaited(_end());

  Future<void> _end() async {
    if (_closed) return;
    _closed = true;
    for (final c in _drained) {
      c.completeError(ChannelClosed('The phones moved apart'));
    }
    _drained.clear();
    unawaited(_in.close());
    await onClose?.call();
  }

  @override
  String get label => 'NFC';
  @override
  bool get physical => true;
  @override
  int get chunkSize => 1024;
  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  Future<void> write(Uint8List data) async {
    if (_closed || _closing) throw ChannelClosed();
    _out.add(data);
    if (_out.length > 4096) {
      final c = Completer<void>();
      _drained.add(c);
      await c.future;
    }
  }

  @override
  Future<void> close() async {
    _closing = true;
    for (var i = 0; !_closed && i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    await _end();
  }
}
