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
  login,
  contact,
  wifi,
  event,
  location,
  image,
  video,
  audio,
  file,
  folder,
  app;

  /// Shown on screen with a Copy button instead of being saved as a file.
  bool get isInline => index <= location.index;

  /// Never shown, spoken or previewed before the person asks for it.
  bool get isSecret => this == secret || this == login || this == wifi;
}

/// A user name and password together, so that neither has to be typed.
class Login {
  const Login({this.site = '', this.user = '', required this.password});
  final String site, user, password;
  String get text => jsonEncode({'site': site, 'user': user, 'password': password});
  static Login? parse(String s) {
    try {
      final j = jsonDecode(s) as Map<String, dynamic>;
      return Login(site: '${j['site'] ?? ''}', user: '${j['user'] ?? ''}', password: j['password'] as String);
    } catch (_) {
      return null;
    }
  }
}

/// One appointment in the format that every calendar opens (RFC 5545).
String calendarEvent({required String title, required DateTime start, required DateTime end, String place = '', String notes = ''}) {
  String two(int n) => n.toString().padLeft(2, '0');
  String at(DateTime t) {
    final u = t.toUtc();
    return '${u.year.toString().padLeft(4, '0')}${two(u.month)}${two(u.day)}T${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
  }

  String e(String s) => s.replaceAllMapped(RegExp(r'[\\;,]'), (m) => '\\${m[0]}').replaceAll(RegExp(r'\r?\n'), r'\n');
  return [
    'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Universal Transfer//EN', 'BEGIN:VEVENT',
    'UID:${hex(randomBytes(12))}@universal-transfer', 'DTSTAMP:${at(DateTime.now())}',
    'DTSTART:${at(start)}', 'DTEND:${at(end)}', 'SUMMARY:${e(title)}',
    if (place.isNotEmpty) 'LOCATION:${e(place)}',
    if (notes.isNotEmpty) 'DESCRIPTION:${e(notes)}',
    'END:VEVENT', 'END:VCALENDAR', '',
  ].join('\r\n');
}

/// Title and start of a received appointment, for showing it.
({String title, DateTime? start, String place}) readEvent(String ics) {
  String? field(String k) => RegExp('^$k[^:\\r\\n]*:(.*)\$', multiLine: true).firstMatch(ics.replaceAll(RegExp(r'\r?\n[ \t]'), ''))?[1]?.trim();
  String plain(String? s) => (s ?? '').replaceAll(r'\n', '\n').replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);
  DateTime? start;
  if (RegExp(r'^(\d{4})(\d\d)(\d\d)(?:T(\d\d)(\d\d)(\d\d)(Z?))?$').firstMatch(field('DTSTART') ?? '') case final m?) {
    final v = [for (var i = 1; i <= 6; i++) int.parse(m[i] ?? '0')];
    start = m[7] == 'Z' ? DateTime.utc(v[0], v[1], v[2], v[3], v[4], v[5]).toLocal() : DateTime(v[0], v[1], v[2], v[3], v[4], v[5]);
  }
  return (title: plain(field('SUMMARY')), start: start, place: plain(field('LOCATION')));
}

/// A place as `geo:latitude,longitude?q=label`, which phones understand.
String geoUri(double lat, double lon, [String label = '']) {
  final at = '${lat.toStringAsFixed(6)},${lon.toStringAsFixed(6)}';
  return 'geo:$at${label.isEmpty ? '' : '?q=$at(${Uri.encodeComponent(label)})'}';
}

({double lat, double lon, String label})? readGeo(String s) {
  final m = RegExp(r'^geo:(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)', caseSensitive: false).firstMatch(s.trim());
  if (m == null) return null;
  final lat = double.parse(m[1]!), lon = double.parse(m[2]!);
  if (lat.abs() > 90 || lon.abs() > 180) return null;
  final q = RegExp(r'\((.*)\)\s*$').firstMatch(s)?[1] ?? '';
  try {
    return (lat: lat, lon: lon, label: Uri.decodeComponent(q));
  } catch (_) {
    return (lat: lat, lon: lon, label: q);
  }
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
    case '.apk' || '.apks':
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
  if (s.startsWith('BEGIN:VCALENDAR')) return ItemKind.event;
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
      preview: k.isSecret || k == ItemKind.event || k == ItemKind.contact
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
    if (st.type == FileSystemEntityType.notFound) {
      throw FileSystemException('"${p.basename(f.path)}" is no longer there', f.path);
    }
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

  /// The same file as it is on disk now. It may have been edited after it was
  /// picked, which is no reason to refuse to send it.
  Future<SendItem> refreshed() async => await changed() ? file(File(localPath!), name: name) : this;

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
