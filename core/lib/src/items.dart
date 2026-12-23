import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'util.dart';

/// What the user picked. The receiver uses it to choose how to show the item.
enum ItemKind {
  text,
  link,
  secret,
  contact,
  wifi,
  location,
  image,
  video,
  audio,
  file,
  folder,
  app;

  /// Shown on screen with a Copy button instead of being saved as a file.
  bool get isInline => index <= location.index;
}

ItemKind kindForFile(String name) {
  switch (p.extension(name).toLowerCase()) {
    case '.jpg' || '.jpeg' || '.png' || '.gif' || '.webp' || '.heic' ||
        '.heif' || '.bmp' || '.tif' || '.tiff' || '.avif' || '.svg' || '.dng':
      return ItemKind.image;
    case '.mp4' || '.mov' || '.mkv' || '.webm' || '.avi' || '.m4v' || '.3gp':
      return ItemKind.video;
    case '.mp3' || '.m4a' || '.wav' || '.flac' || '.ogg' || '.opus' || '.aac':
      return ItemKind.audio;
    case '.apk':
      return ItemKind.app;
    default:
      return ItemKind.file;
  }
}

ItemKind kindForText(String t) {
  final s = t.trim();
  if (RegExp(r'^(https?://|www\.)\S+$', caseSensitive: false).hasMatch(s)) {
    return ItemKind.link;
  }
  if (RegExp(r'^geo:-?\d', caseSensitive: false).hasMatch(s)) {
    return ItemKind.location;
  }
  if (s.startsWith('BEGIN:VCARD')) return ItemKind.contact;
  if (s.startsWith('WIFI:')) return ItemKind.wifi;
  return ItemKind.text;
}

/// Where a lane can read a file: by path, or by the number of a file that the
/// system has already opened for us (Android).
class LaneSource {
  LaneSource(this.open, [this._close]);
  LaneSource.path(String path) : open = (() async => (path: path, fd: null)), _close = null;
  final Future<({String? path, int? fd})> Function() open;
  final void Function(int fd)? _close;
  void close(int? fd) {
    if (fd != null) _close?.call(fd);
  }
}

/// One entry of an outgoing transfer. A folder is expanded into its files plus
/// one `folder` entry per directory, so empty folders survive.
class SendItem {
  SendItem({
    required this.kind,
    required this.name,
    required this.size,
    required this.open,
    this.modified,
    this.localPath,
    this.preview,
    LaneSource? lane,
  }) : lane = lane ?? (localPath == null ? null : LaneSource.path(localPath));

  factory SendItem.text(String text, {ItemKind? kind, String? title}) {
    final b = utf8.encode(text);
    final k = kind ?? kindForText(text);
    return SendItem.bytes(
      b,
      kind: k,
      name: title ?? k.name,
      preview: k == ItemKind.secret || k == ItemKind.wifi
          ? null
          : String.fromCharCodes(text.runes.take(200)).replaceAll(RegExp(r'\s+'), ' ').trim(),
    );
  }

  factory SendItem.bytes(
    Uint8List b, {
    required ItemKind kind,
    required String name,
    String? preview,
  }) => SendItem(
    preview: preview,
    kind: kind,
    name: name,
    size: b.length,
    open: (start) => Stream.value(Uint8List.sublistView(b, start)),
  );

  static Future<SendItem> file(File f, {String? name}) async {
    final st = await f.stat();
    final n = name ?? p.basename(f.path);
    return SendItem(
      kind: kindForFile(n),
      name: n,
      size: st.size,
      modified: st.modified,
      localPath: f.path,
      open: (start) => f.openRead(start),
    );
  }

  static Future<List<SendItem>> folder(Directory d) async {
    final root = p.basename(p.normalize(d.absolute.path));
    final out = [_dir(root)];
    await for (final e in d.list(recursive: true, followLinks: false)) {
      final rel = p.posix.joinAll([
        root,
        ...p.split(p.relative(e.path, from: d.path)),
      ]);
      if (e is File) out.add(await file(e, name: rel));
      if (e is Directory) out.add(_dir(rel));
    }
    return out;
  }

  static Future<List<SendItem>> path(String path) async =>
      await FileSystemEntity.isDirectory(path)
      ? folder(Directory(path))
      : [await file(File(path))];

  static SendItem _dir(String name) => SendItem(
    kind: ItemKind.folder,
    name: name,
    size: 0,
    open: (_) => const Stream.empty(),
  );

  final ItemKind kind;
  final String name;
  final int size;
  final DateTime? modified;
  final String? localPath;

  /// First words of a text, for the list of things to send.
  final String? preview;
  final Stream<List<int>> Function(int start) open;

  /// Lets another isolate read the bytes, which is much faster for large files.
  final LaneSource? lane;

  /// The file on disk is no longer the one that was offered.
  Future<bool> changed() async {
    if (localPath == null || kind == ItemKind.folder) return false;
    final st = await File(localPath!).stat();
    return st.size != size || (modified != null && st.modified != modified);
  }

  Future<Uint8List> readAll() async {
    final b = BytesBuilder();
    await for (final c in open(0)) {
      b.add(c);
    }
    return b.toBytes();
  }

  ItemInfo get info => ItemInfo(
    kind,
    name,
    size,
    modified?.millisecondsSinceEpoch,
  );
}

class ItemInfo {
  const ItemInfo(this.kind, this.name, this.size, [this.modifiedMs]);

  factory ItemInfo.fromJson(Map<String, dynamic> j) {
    final size = j['s'] as int;
    if (size < 0) throw const FormatException('Negative size');
    return ItemInfo(
      ItemKind.values.asNameMap()[j['k']] ?? ItemKind.file,
      j['n'] as String,
      size,
      j['m'] as int?,
    );
  }

  final ItemKind kind;
  final String name;
  final int size;
  final int? modifiedMs;
  Map<String, dynamic> toJson() => {
    'k': kind.name,
    'n': name,
    's': size,
    if (modifiedMs != null) 'm': modifiedMs,
  };
}

/// An item that arrived.
class ReceivedItem {
  ReceivedItem(this.kind, this.name, this.size, {this.bytes, this.path});
  final ItemKind kind;
  final String name;
  final int size;
  final Uint8List? bytes;
  final String? path;
  String get text => utf8.decode(bytes ?? const [], allowMalformed: true);
}

String transferId(List<ItemInfo> items) => XxHash64.of(utf8.encode(jsonEncode(items)));
