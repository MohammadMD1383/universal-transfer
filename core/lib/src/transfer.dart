import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'channel.dart';
import 'items.dart';
import 'lanes.dart';
import 'ranges.dart';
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
  Offer(this.id, this.items, [this.lanes]);
  final String id;
  final ({Uint8List salt, int count, List<int>? ports})? lanes;
  final List<ItemInfo> items;
  int get totalBytes => items.fold(0, (a, b) => a + b.size);
  bool get hasSecret => items.any((i) => i.kind.isSecret);
}

typedef OnProgress = void Function(TransferProgress p);

const int _head = 13;

/// Offers [items] and sends whatever the other side still lacks. Large files
/// use several connections side by side when the link is a network.
Future<void> sendItems(
  SecureSession s,
  List<SendItem> items, {
  OnProgress? onProgress,
  CancelToken? cancel,
}) async {
  final infos = [for (final i in items) i.info];
  final prog = TransferProgress(infos.fold(0, (a, b) => a + b.size));
  var stopping = false;
  LanePool? pool;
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
          remoteEnd = _stoppedThere(m);
          break;
        }
        control.add(m);
        if (m['t'] == 'done' || m['t'] == 'reject') return;
      }
    } catch (e) {
      remoteEnd = e;
    } finally {
      if (remoteEnd != null) control.addError(remoteEnd!);
      unawaited(pool?.close());
      unawaited(control.close());
    }
  }();
  final answers = StreamIterator(control.stream);
  Future<Map<String, dynamic>> answer() async {
    if (!await answers.moveNext()) throw ChannelClosed();
    return answers.current;
  }

  void check() {
    cancel?.check();
    if (remoteEnd != null) throw remoteEnd!;
  }

  void moved(int n) {
    prog.done += n;
    onProgress?.call(prog);
  }

  /// One stretch of one item over the main connection, in pieces that each
  /// carry their own checksum.
  final chunk = s.channel.chunkSize, unit = (chunk * 16).clamp(1024, kUnit);
  Future<void> stretch(int i, int from, int to) async {
    final it = items[i];
    prog.current = it.name;
    var at = from, start = from;
    var sum = XxHash64();
    final changed = TransferStopped('"${it.name}" changed while it was being sent');
    await for (final d in _cut(it.open(from), to - from, chunk)) {
      check();
      final end = at + d.length;
      if (end > to) throw changed;
      final last = end == to || end - start >= unit;
      final head = Uint8List(_head);
      writeHead(head, 0, (at == start ? kFirst : 0) | (last ? kLast : 0), i, at);
      sum.add(d);
      await s.send(FrameType.data, [head, d, if (last) sumBytes(sum)]);
      if (last) {
        start = end;
        sum = XxHash64();
      }
      at = end;
      moved(d.length);
    }
    if (at != to) throw changed;
  }

  try {
    // The side that was connected to is known to be reachable, so it listens.
    final fit = [for (final i in items) i.lane != null && i.size > 0];
    var heavy = 0, many = 0;
    for (var i = 0; i < items.length; i++) {
      if (fit[i]) {
        heavy += items[i].size;
        many++;
      }
    }
    final salt = randomBytes(16);
    var lanes = s.channel.host != null && (heavy >= kUnit || many >= 50) ? laneCount() : 0;
    if (lanes > 0 && !s.initiator) {
      pool = await LanePool.start(sending: true, secret: s.secret(salt), count: lanes);
      if (pool.ports.isEmpty) lanes = 0;
    }
    await s.sendJson({
      't': 'offer',
      'id': transferId(infos),
      'items': infos,
      if (lanes > 0) 'lanes': {'salt': hex(salt), 'n': lanes, 'ports': ?pool?.ports},
    });
    final a = await answer();
    if (a['t'] == 'reject') {
      throw TransferStopped('${a['why'] ?? 'Declined on the other device'}');
    }
    Map<int, Ranges> need(Object? j) => {
      for (final e in (j! as Map<String, dynamic>).entries)
        if (int.parse(e.key) case final i when i >= 0 && i < items.length && items[i].kind != ItemKind.folder)
          i: Ranges((e.value as List).cast<int>()),
    };
    final have = need(a['have']);
    prog.resumedAt(have.entries.fold(0, (x, e) => x + min(e.value.covered, items[e.key].size)));
    onProgress?.call(prog);

    if (a['lanes'] case final Map<String, dynamic> l when lanes > 0) {
      if (s.initiator) {
        final ports = (l['ports'] as List).cast<int>().take(8).toList();
        pool = await LanePool.start(
            sending: true, secret: s.secret(salt), count: ports.length, host: s.channel.host, ports: ports);
      }
      lanes = await pool!.connected();
    } else {
      lanes = 0;
    }

    final side = <Unit>[], main = <Unit>[];
    for (var i = 0; i < items.length; i++) {
      if (items[i].kind == ItemKind.folder) continue;
      final gaps = (have[i] ?? Ranges()).missing(items[i].size).toList();
      for (var g = 0; g < gaps.length; g += 2) {
        if (lanes == 0 || !fit[i]) {
          main.add(Unit(i, gaps[g], gaps[g + 1]));
          continue;
        }
        for (var at = gaps[g]; at < gaps[g + 1]; at += kUnit) {
          side.add(Unit(i, at, min(at + kUnit, gaps[g + 1])));
        }
      }
    }

    Future<List<Unit>> onLanes() async {
      if (side.isEmpty) return const [];
      final left = <int, int>{}, opened = <int, Future<LaneFile>>{};
      for (final u in side) {
        left[u.item] = (left[u.item] ?? 0) + 1;
      }
      Future<void> release(int i) async {
        final f = opened.remove(i);
        if (f != null) items[i].lane!.close((await f).fd);
      }

      pool!
        ..onBytes = moved
        ..onUnit = (u, _) {
          prog.current = items[u.item].name;
          if ((left[u.item] = left[u.item]! - 1) == 0) release(u.item).ignore();
        };
      try {
        return await pool.send(side, (i) => opened[i] ??= items[i].lane!.open());
      } finally {
        for (final i in opened.keys.toList()) {
          release(i).ignore();
        }
      }
    }

    Future<void> onMain(List<Unit> l) async {
      for (final u in l) {
        await stretch(u.item, u.from, u.to);
      }
    }

    final rest = onLanes();
    await Future.wait([rest, onMain(main)], eagerError: true);
    await onMain(await rest);
    for (final i in items) {
      if (await i.changed()) throw TransferStopped('"${i.name}" changed while it was being sent');
    }
    await s.sendJson({'t': 'all'});
    for (var round = 0; ; round++) {
      final r = await answer();
      if (r['t'] == 'done') break;
      if (round == 3) {
        throw const TransferStopped('Some files kept failing the checksum');
      }
      for (final e in need(r['need']).entries) {
        prog.done -= e.value.covered;
        final l = e.value.toList();
        for (var g = 0; g < l.length; g += 2) {
          await stretch(e.key, l[g], min(l[g + 1], items[e.key].size));
        }
      }
      await s.sendJson({'t': 'all'});
    }
    stopping = true;
    prog.done = prog.total;
    onProgress?.call(prog);
    await reading;
  } catch (e) {
    cancel?.check();
    if (remoteEnd is TransferStopped) throw remoteEnd!;
    rethrow;
  } finally {
    stopping = true;
    unawaited(pool?.close());
    await answers.cancel();
  }
}

/// Repacks [src] into pieces of [size] and stops after [limit] bytes. Anything
/// beyond the limit comes out as one byte too many, so that it is noticed.
Stream<Uint8List> _cut(Stream<List<int>> src, int limit, int size) async* {
  var hold = Uint8List(min(size, limit));
  var n = 0, left = limit;
  await for (final c in src) {
    for (var o = 0; o < c.length;) {
      if (left == 0) return;
      final k = min(c.length - o, hold.length - n);
      hold.setRange(n, n + k, c, o);
      n += k;
      o += k;
      if (n == hold.length) {
        yield hold;
        left -= n;
        hold = Uint8List(min(size, left));
        n = 0;
      }
    }
    if (left == 0) return;
  }
  if (n > 0) yield Uint8List.sublistView(hold, 0, n);
}

TransferStopped _stoppedThere(Map<String, dynamic> m) {
  final why = '${m['why'] ?? ''}'.replaceAll(RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'), ' ');
  return TransferStopped(why.isEmpty ? 'Stopped on the other device' : why.length > 200 ? why.substring(0, 200) : why);
}

Future<Offer> readOffer(SecureSession s) async {
  final m = await s.readJson();
  try {
    return _parseOffer(m);
  } on TypeError {
    throw const FormatException('Bad offer');
  }
}

Offer _parseOffer(Map<String, dynamic> m) {
  if (m['t'] == 'cancel') throw _stoppedThere(m);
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
  final l = m['lanes'] as Map<String, dynamic>?;
  final ports = (l?['ports'] as List?)?.cast<int>().take(8).toList();
  return Offer(id, items, l == null
      ? null
      : (salt: unhex(l['salt'] as String), count: ports?.length ?? (l['n'] as int).clamp(1, 8), ports: ports));
}

Future<void> rejectOffer(SecureSession s, [String? why]) =>
    s.sendJson({'t': 'reject', if (why != null) 'why': why});

/// Transfers being received, by the folder of their unfinished files.
final Map<String, (SecureSession, Completer<void>)> _busy = {};

/// Accepts [offer] into [folder]. Unfinished files stay in a hidden folder and
/// continue from where they stopped when the same transfer is offered again,
/// also over another kind of connection.
Future<List<ReceivedItem>> receiveItems(
  SecureSession s,
  Offer offer,
  Directory folder, {
  OnProgress? onProgress,
  CancelToken? cancel,
}) async {
  var over = false;
  LanePool? pool;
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
  // The sender starts again when its connection broke, perhaps before this side
  // has noticed. The new connection takes over, and two never write at once.
  for (var other = _busy[tmp.path]; other != null; other = _busy[tmp.path]) {
    unawaited(other.$1.close());
    await other.$2.future;
  }
  final mine = _busy[tmp.path] = (s, Completer<void>());
  Future<void> clear() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
    try {
      await tmp.parent.delete(); // stays while another transfer uses it
    } catch (_) {}
  }

  final items = offer.items;
  final memory = <int, Uint8List>{};
  final got = [for (final _ in items) Ranges()];
  File part(int i) => File(p.join(tmp.path, '$i.part'));
  final journal = File(p.join(tmp.path, 'arrived'));
  RandomAccessFile? log, out;
  var openIndex = -1;

  try {
    await tmp.create(recursive: true);
    // Every piece that arrived and passed its checksum is one line here.
    if (await journal.exists()) {
      for (final l in await journal.readAsLines()) {
        final v = l.split(' ').map(int.tryParse).toList();
        if (v.length != 3 || v.contains(null)) continue; // cut off mid-line
        final (i, from, to) = (v[0]!, v[1]!, v[2]!);
        if (i < items.length && from >= 0 && from < to && to <= items[i].size) got[i].add(from, to);
      }
    }
    for (var i = 0; i < items.length; i++) {
      if (items[i].kind.isInline) {
        memory[i] = Uint8List(items[i].size);
      } else if (!got[i].isEmpty && (!await part(i).exists() || await part(i).length() < got[i].toList().last)) {
        got[i] = Ranges();
      }
    }
    log = await journal.open(mode: FileMode.append);
    log.writeStringSync('\n');
    final prog = TransferProgress(offer.totalBytes)
      ..resumedAt(got.fold(0, (a, r) => a + r.covered));
    onProgress?.call(prog);
    void moved(int n) {
      prog.done += n;
      onProgress?.call(prog);
    }

    void arrived(int i, int from, int to) {
      got[i].add(from, to);
      if (memory[i] == null) log!.writeStringSync('$i $from $to\n');
    }

    final l = offer.lanes;
    if (l != null && s.channel.host != null) {
      pool = await LanePool.start(
        sending: false,
        secret: s.secret(l.salt),
        count: min(laneCount(), l.count),
        host: s.initiator ? s.channel.host : null,
        ports: s.initiator ? l.ports : null,
        partFolder: tmp.path,
      )
        ..onBytes = moved
        ..onUnit = (u, good) {
          if (u.item >= items.length || memory[u.item] != null || u.to > items[u.item].size) return;
          prog.current = items[u.item].name;
          good ? arrived(u.item, u.from, u.to) : moved(u.from - u.to);
        };
    }
    await s.sendJson({
      't': 'accept',
      'have': {
        for (var i = 0; i < items.length; i++)
          if (!got[i].isEmpty) '$i': got[i].toList(),
      },
      if (pool != null) 'lanes': {if (!s.initiator) 'ports': pool.ports},
    });

    var item = -1, from = 0, next = 0;
    var sum = XxHash64();
    loop:
    while (true) {
      cancel?.check();
      final (type, b) = await s.read();
      if (type == FrameType.data) {
        if (b.length < _head) throw const FormatException('Bad data frame');
        final v = ByteData.sublistView(b);
        final flags = v.getUint8(0), i = v.getUint32(1), off = v.getUint64(5);
        final last = flags & kLast != 0;
        final end = b.length - (last ? 8 : 0);
        if (end < _head || i >= items.length || items[i].kind == ItemKind.folder) {
          throw const FormatException('Bad data frame');
        }
        if (flags & kFirst != 0) {
          item = i;
          from = next = off;
          sum = XxHash64();
        }
        final d = Uint8List.sublistView(b, _head, end);
        if (i != item || off != next || off + d.length > items[i].size) {
          throw const FormatException('Data out of order');
        }
        prog.current = items[i].name;
        if (memory[i] case final m?) {
          m.setAll(off, d);
        } else {
          if (openIndex != i) {
            await out?.close();
            out = await part(i).open(mode: FileMode.append);
            openIndex = i;
          }
          await out!.setPosition(off);
          await out.writeFrom(d);
        }
        sum.add(d);
        next = off + d.length;
        moved(d.length);
        if (last) {
          v.getUint64(end) == sum.digest() ? arrived(i, from, next) : moved(from - next);
          item = -1;
        }
        continue;
      }
      final m = jsonDecode(utf8.decode(b)) as Map<String, dynamic>;
      switch (m['t']) {
        case 'all':
          await pool?.drained().timeout(const Duration(seconds: 20), onTimeout: () {});
          final need = {
            for (var i = 0; i < items.length; i++)
              if (items[i].kind != ItemKind.folder && got[i].covered < items[i].size)
                '$i': got[i].missing(items[i].size).toList(),
          };
          if (need.isEmpty) break loop;
          await s.sendJson({'t': 'again', 'need': need});
        case 'cancel':
          throw _stoppedThere(m);
        default:
          throw const FormatException('Unexpected message');
      }
    }
    await out?.close();
    await pool?.close();
    await log.close();

    // Everything is verified: move it into place. Top-level names that already
    // exist get " (1)", and all entries of one folder follow the same rename.
    // Within them nothing is replaced either: two folders of the same name, or
    // names that only differ in what this system cannot store, may meet there.
    final dirs = <String, Future<String>>{'': Future.value(folder.path)};
    Future<String> dir(List<String> parts) => dirs[parts.join('/')] ??= () async {
      final up = await dir(parts.sublist(0, parts.length - 1));
      final at = p.join(up, parts.last);
      if (parts.length == 1 || await FileSystemEntity.isFile(at)) {
        return _take(up, parts.last, (at) => Directory(at).create(recursive: true));
      }
      await Directory(at).create(recursive: true);
      return at;
    }();
    final result = <ReceivedItem>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (memory[i] != null) {
        result.add(ReceivedItem(it.kind, it.name, it.size, bytes: memory[i]));
        continue;
      }
      final rel = safeRelativePath(it.name).split('/');
      if (it.kind == ItemKind.folder) {
        final known = dirs.containsKey(rel.join('/'));
        final at = await dir(rel);
        if (rel.length == 1 && !(known && result.any((r) => r.path == at))) {
          result.add(ReceivedItem(it.kind, p.basename(at), 0, path: at));
        }
        continue;
      }
      if (it.size == 0 && !await part(i).exists()) await part(i).create();
      final target = await _take(await dir(rel.sublist(0, rel.length - 1)), rel.last, (at) => part(i).rename(at));
      if (it.modifiedMs != null) {
        try {
          await File(target).setLastModified(
            DateTime.fromMillisecondsSinceEpoch(it.modifiedMs!),
          );
        } catch (_) {}
      }
      // The name it was saved under, which can differ from the one it had.
      result.add(ReceivedItem(it.kind, p.split(p.relative(target, from: folder.path)).join('/'), it.size, path: target));
    }
    await clear();
    over = true;
    await s.sendJson({'t': 'done'});
    prog.done = prog.total;
    onProgress?.call(prog);
    return result;
  } catch (e) {
    try {
      await pool?.close();
      await out?.close();
      await log?.close();
    } catch (_) {} // already closed
    if (cancel?.cancelled ?? false) {
      over = true;
      await clear();
      throw const TransferStopped('Cancelled');
    }
    if (e is FileSystemException) {
      // Trying again would end the same way, so the sender should hear why.
      final full = const {28, 112, 122}.contains(e.osError?.errorCode);
      try {
        await s.sendJson({
          't': 'cancel',
          'why': full ? 'The other device has no space left to save it' : 'The other device could not save it',
        }).timeout(const Duration(seconds: 1));
      } catch (_) {}
    }
    rethrow;
  } finally {
    over = true;
    _busy.remove(tmp.path);
    mine.$2.complete();
  }
}

Future<void> _taking = Future.value();

/// Finds a free name and has [fill] put something there. One at a time, or two
/// transfers that end together would take the same name and one file be lost.
Future<String> _take(String dir, String name, Future<Object?> Function(String path) fill) {
  final mine = _taking.then((_) async {
    final at = await _free(dir, name);
    await fill(at);
    return at;
  });
  _taking = mine.then((_) {}, onError: (_) {});
  return mine;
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
