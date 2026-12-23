import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:transfer_core/transfer_core.dart';

enum TransferState { connecting, waiting, running, done, stopped, failed }

/// One row in the activity list.
class Activity extends ChangeNotifier {
  Activity(this.peer, {required this.sending, required this.via, this.outgoing = const [], DateTime? at}) : started = at ?? DateTime.now() {
    count(outgoing.length, outgoing.fold(0, (x, y) => x + y.size));
  }

  String peer, via;

  /// The other device's system, once it is known.
  String os = '';
  bool sending;
  TransferState state = TransferState.connecting;
  String status = 'Connecting';
  TransferProgress? progress;
  List<ReceivedItem> received = const [];
  int items = 0, bytes = 0;

  /// What arrived, with the files of a folder kept together under it.
  List<(ReceivedItem, List<ReceivedItem>)> get arrived {
    final folders = {for (final r in received) if (r.kind == ItemKind.folder) r.name: <ReceivedItem>[]};
    final out = <(ReceivedItem, List<ReceivedItem>)>[];
    for (final r in received) {
      final cut = r.name.indexOf('/');
      final f = cut < 0 || r.kind.isInline ? null : folders[r.name.substring(0, cut)];
      f == null ? out.add((r, folders[r.name] ?? const [])) : f.add(r);
    }
    return out;
  }

  /// What this row sends, kept so that a failed one can be tried again.
  List<SendItem> outgoing;
  Future<void> Function()? again;

  /// Which transfer from which device, so that one that continues later does
  /// not become a second row.
  String? key;

  /// To which device and which transfer, when this side started it.
  (String, String?)? to;
  final CancelToken cancel = CancelToken();
  final DateTime started;

  /// When it ended, if that was while the app was open.
  DateTime? ended;
  bool get active => state.index < TransferState.done.index;
  bool get unfinished => state == TransferState.failed || state == TransferState.stopped;
  DateTime _last = DateTime(0);

  /// Milliseconds between two reports of progress. More where drawing takes
  /// the processor away from the transfer itself.
  static int beat = 80;

  void count(int n, int size) {
    items = n;
    bytes = size;
  }

  void set(TransferState s, String text) {
    if (active && s.index >= TransferState.done.index) ended = DateTime.now();
    state = s;
    status = text;
    notifyListeners();
  }

  void onProgress(TransferProgress x) {
    progress = x;
    if (state != TransferState.running) return set(TransferState.running, sending ? 'Sending' : 'Receiving');
    final now = DateTime.now();
    if (now.difference(_last).inMilliseconds < beat && x.done < x.total) return;
    _last = now;
    notifyListeners();
  }
}

/// Finished transfers, kept on this device only. Text, passwords and the like
/// are never written here, just that they arrived.
class History {
  History(this._f);
  final File _f;
  static const _max = 100;

  Future<List<Activity>> load() async {
    try {
      return [
        for (final j in (jsonDecode(await _f.readAsString()) as List).cast<Map<String, dynamic>>())
          Activity(j['peer'] as String,
              sending: j['sending'] as bool, via: j['via'] as String, at: DateTime.fromMillisecondsSinceEpoch(j['at'] as int))
            ..count(j['items'] as int, j['bytes'] as int)
            ..received = [
              for (final r in (j['got'] as List).cast<Map<String, dynamic>>())
                ReceivedItem(ItemKind.values.byName(r['k'] as String), r['n'] as String, r['s'] as int, path: r['p'] as String?),
            ]
            ..os = j['os'] as String? ?? ''
            ..set(TransferState.values.byName(j['state'] as String), j['status'] as String)
            ..ended = null,
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> _writing = Future.value();
  Future<void> save(List<Activity> l) => _writing = _writing.then((_) async {
        final tmp = File('${_f.path}.new');
        await tmp.writeAsString(jsonEncode([
          for (final a in l.where((a) => !a.active).take(_max))
            {
              'peer': a.peer,
              'os': a.os,
              'sending': a.sending,
              'via': a.via,
              'at': a.started.millisecondsSinceEpoch,
              'items': a.items,
              'bytes': a.bytes,
              'state': a.state.name,
              'status': a.status,
              'got': [
                for (final r in a.received.where((r) => r.path != null).take(30))
                  {'k': r.kind.name, 'n': r.name, 's': r.size, 'p': r.path},
              ],
            },
        ]));
        await tmp.rename(_f.path);
      }).catchError((_) {});

  Future<void> clear() => _writing = _writing.then((_) async {
        if (await _f.exists()) await _f.delete();
      }).catchError((_) {});
}
