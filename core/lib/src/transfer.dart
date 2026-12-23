import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'channel.dart';
import 'items.dart';
import 'session.dart';
import 'util.dart';

class TransferProgress {
  TransferProgress(this.total);
  final int total;
  int done = 0;
  String current = '';
  final Stopwatch _clock = Stopwatch()..start();
  int _base = 0;
  double get fraction => total == 0 ? 1 : (done / total).clamp(0, 1);
  double get bytesPerSecond => _clock.elapsedMilliseconds < 50
      ? 0
      : (done - _base) * 1000 / _clock.elapsedMilliseconds;
  Duration? get remaining => bytesPerSecond <= 0
      ? null
      : Duration(seconds: ((total - done) / bytesPerSecond).round());
  void resumedAt(int n) {
    done = _base = n;
    _clock.reset();
  }
}

class CancelToken {
  bool cancelled = false;
  final List<void Function()> _hooks = [];
  void onCancel(void Function() f) => cancelled ? f() : _hooks.add(f);
  void cancel() {
    if (cancelled) return;
    cancelled = true;
    for (final f in _hooks) {
      f();
    }
  }

  void check() {
    if (cancelled) throw const TransferStopped('Cancelled');
  }
}

/// Ended on purpose, by either person. Never retried.
class TransferStopped implements Exception {
  const TransferStopped(this.message);
  final String message;
  @override
  String toString() => message;
}

class Offer {
  Offer(this.id, this.items);
  final String id;
  final List<ItemInfo> items;
  int get totalBytes => items.fold(0, (a, b) => a + b.size);
  bool get hasSecret => items.any((i) => i.kind == ItemKind.secret);
}

typedef OnProgress = void Function(TransferProgress p);

Uint8List _dataHead(int i, int off) {
  final h = Uint8List(12);
  ByteData.sublistView(h)
    ..setUint32(0, i)
    ..setUint64(4, off);
  return h;
}

/// Offers [items] and sends whatever the other side still lacks.
Future<void> sendItems(
  SecureSession s,
  List<SendItem> items, {
  OnProgress? onProgress,
  CancelToken? cancel,
}) async {
  final infos = [for (final i in items) i.info];
  final total = infos.fold(0, (int a, b) => a + b.size);
  final prog = TransferProgress(total);
  var stopping = false;
  cancel?.onCancel(() async {
    if (stopping) return;
    try {
      await s.sendJson({'t': 'cancel'}).timeout(const Duration(seconds: 1));
    } catch (_) {}
    await s.close();
  });
  final control = StreamController<Map<String, dynamic>>();
  Object? remoteEnd;
  final reading = () async {
    try {
      while (true) {
        final m = await s.readJson();
        if (m['t'] == 'cancel') {
          remoteEnd = const TransferStopped('Stopped on the other device');
          break;
        }
        control.add(m);
        if (m['t'] == 'done' || m['t'] == 'reject') return;
      }
    } catch (e) {
      remoteEnd = e;
    } finally {
      if (remoteEnd != null) control.addError(remoteEnd!);
      unawaited(control.close());
    }
  }();
  final answers = StreamIterator(control.stream);
  Future<Map<String, dynamic>> answer() async {
    if (!await answers.moveNext()) throw ChannelClosed();
    return answers.current;
  }

  try {
    await s.sendJson({
      't': 'offer',
      'id': transferId(infos, s.initiator ? 'i' : 'r'),
      'items': infos,
    });
    final a = await answer();
    if (a['t'] == 'reject') {
      throw TransferStopped('${a['why'] ?? 'Declined on the other device'}');
    }
    final offsets = (a['have'] as Map).map(
      (k, v) => MapEntry(int.parse(k as String), v as int),
    );
    prog.resumedAt(offsets.values.fold(0, (x, y) => x + y));
    onProgress?.call(prog);

    Future<void> sendOne(int i, int start) async {
      final it = items[i];
      if (it.kind == ItemKind.folder) return;
      prog.current = it.name;
      final sum = XxHash64();
      var off = 0;
      final chunk = s.channel.chunkSize;
      final limit = it.size;
      final hold = BytesBuilder(copy: false);
      Future<void> flush(bool all) async {
        while (hold.length >= chunk || (all && hold.length > 0)) {
          final b = hold.takeBytes();
          var o = 0;
          while (b.length - o >= chunk || (all && o < b.length)) {
            cancel?.check();
            if (remoteEnd != null) throw remoteEnd!;
            final n = b.length - o < chunk ? b.length - o : chunk;
            final part = Uint8List.sublistView(b, o, o + n);
            sum.add(part);
            if (off + n > start) {
              final skip = start > off ? start - off : 0;
              final d = Uint8List.sublistView(part, skip);
              await s.send(FrameType.data, [_dataHead(i, off + skip), d]);
              prog.done += d.length;
              onProgress?.call(prog);
            }
            off += n;
            o += n;
          }
          if (o < b.length) {
            hold.add(Uint8List.sublistView(b, o));
            break;
          }
        }
      }

      await for (final c in it.open(0)) {
        hold.add(c is Uint8List ? c : Uint8List.fromList(c));
        await flush(false);
        if (off + hold.length > limit) break;
      }
      await flush(true);
      if (off != it.size) {
        throw TransferStopped('"${it.name}" changed while it was being sent');
      }
      await s.sendJson({'t': 'end', 'i': i, 'sum': sum.hexDigest()});
    }

    for (var i = 0; i < items.length; i++) {
      await sendOne(i, offsets[i] ?? 0);
    }
    await s.sendJson({'t': 'all'});
    for (var round = 0; ; round++) {
      final r = await answer();
      if (r['t'] == 'done') break;
      final bad = (r['bad'] as List).cast<int>();
      if (round == 3) {
        throw const TransferStopped('Some files kept failing the checksum');
      }
      for (final i in bad) {
        prog.done -= items[i].size;
        await sendOne(i, 0);
      }
      await s.sendJson({'t': 'all'});
    }
    stopping = true;
    prog.done = total;
    onProgress?.call(prog);
    await reading;
  } catch (e) {
    cancel?.check();
    if (remoteEnd is TransferStopped) throw remoteEnd!;
    rethrow;
  } finally {
    stopping = true;
    await answers.cancel();
  }
}

Future<Offer> readOffer(SecureSession s) async {
  final m = await s.readJson();
  if (m['t'] == 'cancel') {
    throw const TransferStopped('Stopped on the other device');
  }
  if (m['t'] != 'offer') throw const FormatException('Expected an offer');
  final items = [
    for (final j in m['items'] as List)
      ItemInfo.fromJson(j as Map<String, dynamic>),
  ];
  final id = m['id'] as String;
  if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) {
    throw const FormatException('Bad transfer id');
  }
  for (final i in items) {
    if (i.kind.isInline && i.size > 16 << 20) {
      throw const FormatException('Text item too large');
    }
  }
  return Offer(id, items);
}

Future<void> rejectOffer(SecureSession s, [String? why]) =>
    s.sendJson({'t': 'reject', if (why != null) 'why': why});

/// Accepts [offer] into [folder]. Unfinished files stay in a hidden folder and
/// continue from where they stopped when the same transfer is offered again.
Future<List<ReceivedItem>> receiveItems(
  SecureSession s,
  Offer offer,
  Directory folder, {
  OnProgress? onProgress,
  CancelToken? cancel,
}) async {
  var over = false;
  cancel?.onCancel(() async {
    if (over) return;
    try {
      await s.sendJson({'t': 'cancel'}).timeout(const Duration(seconds: 1));
    } catch (_) {}
    await s.close();
  });
  final tmp = Directory(
    p.join(folder.path, '.universal-transfer', '${s.peerId.substring(0, 16)}-${offer.id}'),
  );
  final items = offer.items;
  final have = <String, int>{};
  final sums = <int, XxHash64>{};
  final memory = <int, BytesBuilder>{};
  final got = <int, int>{};
  File part(int i) => File(p.join(tmp.path, '$i.part'));
  RandomAccessFile? out;
  var openIndex = -1;
  final verified = <int>{};

  try {
    await tmp.create(recursive: true);
    for (var i = 0; i < items.length; i++) {
      got[i] = 0;
      sums[i] = XxHash64();
      if (items[i].kind.isInline) {
        memory[i] = BytesBuilder(copy: false);
      } else if (items[i].kind != ItemKind.folder && await part(i).exists()) {
        final n = await part(i).length();
        if (n > items[i].size) {
          await part(i).delete();
        } else {
          if (n > 0) have['$i'] = n;
          got[i] = n;
          await for (final c in part(i).openRead()) {
            sums[i]!.add(c is Uint8List ? c : Uint8List.fromList(c));
          }
        }
      }
    }
    final prog = TransferProgress(offer.totalBytes)
      ..resumedAt(have.values.fold(0, (a, b) => a + b));
    onProgress?.call(prog);
    await s.sendJson({'t': 'accept', 'have': have});

    final bad = <int>{};
    loop:
    while (true) {
      cancel?.check();
      final (type, b) = await s.read();
      if (type == FrameType.data) {
        if (b.length < 12) throw const FormatException('Bad data frame');
        final v = ByteData.sublistView(b);
        final i = v.getUint32(0), off = v.getUint64(4);
        final d = Uint8List.sublistView(b, 12);
        if (i >= items.length ||
            off != got[i] ||
            off + d.length > items[i].size) {
          throw const FormatException('Data out of order');
        }
        prog.current = items[i].name;
        if (memory[i] != null) {
          memory[i]!.add(Uint8List.fromList(d));
        } else {
          if (openIndex != i) {
            await out?.close();
            out = await part(i).open(mode: FileMode.append);
            openIndex = i;
          }
          await out!.writeFrom(d);
        }
        sums[i]!.add(d);
        got[i] = off + d.length;
        prog.done += d.length;
        onProgress?.call(prog);
        continue;
      }
      final m = jsonDecode(utf8.decode(b)) as Map<String, dynamic>;
      switch (m['t']) {
        case 'end':
          final i = m['i'] as int;
          if (openIndex == i) {
            await out?.close();
            out = null;
            openIndex = -1;
          }
          if (got[i] == items[i].size && sums[i]!.hexDigest() == m['sum']) {
            verified.add(i);
          } else {
            bad.add(i);
            prog.done -= got[i]!;
            got[i] = 0;
            sums[i] = XxHash64();
            memory[i]?.clear();
            if (memory[i] == null && await part(i).exists()) {
              await part(i).delete();
            }
          }
        case 'all':
          if (bad.isNotEmpty) {
            await s.sendJson({'t': 'again', 'bad': bad.toList()});
            bad.clear();
            continue;
          }
          for (var i = 0; i < items.length; i++) {
            if (items[i].kind != ItemKind.folder && !verified.contains(i)) {
              throw const FormatException('Transfer ended early');
            }
          }
          break loop;
        case 'cancel':
          throw const TransferStopped('Stopped on the other device');
        default:
          throw const FormatException('Unexpected message');
      }
    }

    // Everything is verified: move it into place. Top-level names that already
    // exist get " (1)", and all entries of one folder follow the same rename.
    final renamed = <String, String>{};
    final result = <ReceivedItem>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (memory[i] != null) {
        result.add(ReceivedItem(it.kind, it.name, it.size, bytes: memory[i]!.toBytes()));
        continue;
      }
      final rel = safeRelativePath(it.name).split('/');
      final String target;
      if (rel.length == 1 && it.kind != ItemKind.folder) {
        target = await _free(folder.path, rel.first);
      } else {
        final root = renamed[rel.first] ??= p.basename(await _free(folder.path, rel.first));
        target = p.joinAll([folder.path, root, ...rel.skip(1)]);
      }
      if (it.kind == ItemKind.folder) {
        await Directory(target).create(recursive: true);
        if (rel.length == 1) {
          result.add(ReceivedItem(it.kind, p.basename(target), 0, path: target));
        }
        continue;
      }
      await Directory(p.dirname(target)).create(recursive: true);
      if (it.size == 0 && !await part(i).exists()) await part(i).create();
      await part(i).rename(target);
      if (it.modifiedMs != null) {
        try {
          await File(target).setLastModified(
            DateTime.fromMillisecondsSinceEpoch(it.modifiedMs!),
          );
        } catch (_) {}
      }
      result.add(ReceivedItem(it.kind, rel.join('/'), it.size, path: target));
    }
    await tmp.delete(recursive: true);
    over = true;
    await s.sendJson({'t': 'done'});
    prog.done = prog.total;
    onProgress?.call(prog);
    return result;
  } catch (e) {
    await out?.close();
    if (cancel?.cancelled ?? false) {
      over = true;
      if (await tmp.exists()) await tmp.delete(recursive: true);
      throw const TransferStopped('Cancelled');
    }
    rethrow;
  } finally {
    over = true;
  }
}

Future<String> _free(String dir, String name) async {
  final ext = p.extension(name), stem = p.basenameWithoutExtension(name);
  var path = p.join(dir, name);
  for (
    var n = 1;
    await FileSystemEntity.type(path) != FileSystemEntityType.notFound;
    n++
  ) {
    path = p.join(dir, '$stem ($n)$ext');
  }
  return path;
}

/// Sends with automatic reconnects. [connect] opens a fresh session each time;
/// the receiver keeps what it has, so nothing is sent twice.
Future<void> sendWithRetry(
  Future<SecureSession> Function() connect,
  List<SendItem> items, {
  OnProgress? onProgress,
  CancelToken? cancel,
  int attempts = 5,
  Duration pause = const Duration(seconds: 2),
  void Function(int attempt)? onRetry,
}) async {
  for (var n = 1; ; n++) {
    SecureSession? s;
    try {
      s = await connect();
      await sendItems(s, items, onProgress: onProgress, cancel: cancel);
      return;
    } on TransferStopped {
      rethrow;
    } catch (_) {
      cancel?.check();
      if (n >= attempts) rethrow;
      onRetry?.call(n);
      await Future<void>.delayed(pause * n);
    } finally {
      await s?.close();
    }
  }
}
