import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'fields.dart';
import 'shell.dart';

/// Everything that can be put on the tray, and how to get it there.
class AddItems {
  AddItems(this.m, this.c);
  final AppModel m;
  final BuildContext c;

  late final List<(IconData, String, Future<void> Function())> common = [
    (Icons.insert_drive_file_outlined, 'Files', () => _pick(FileType.any)),
    (Icons.image_outlined, 'Photos', () => _pick(FileType.media)),
    (Icons.folder_outlined, 'Folder', _folder),
    (Icons.notes_rounded, 'Text or link', _text),
    (Icons.content_paste_rounded, 'Paste', paste),
    (Icons.key_rounded, 'Password', _secret),
  ];

  late final List<(IconData, String, Future<void> Function())> more = [
    if (Native.isPhone) (Icons.photo_camera_outlined, 'Take a photo', () => _camera(false)),
    if (Native.isPhone) (Icons.videocam_outlined, 'Record a video', () => _camera(true)),
    (Icons.mic_none_rounded, 'Record voice', _voice),
    (Icons.person_outline_rounded, 'Contact', _contact),
    (Icons.place_outlined, 'Location', _location),
    (Icons.event_rounded, 'Calendar event', _event),
    (Icons.wifi_password_rounded, 'Wi-Fi network', _wifi),
    if (m.caps.apps) (Icons.apps_rounded, 'Installed app', _app),
  ];

  Future<void> _pick(FileType t) async {
    for (final f in await FilePicker.pickFiles(type: t)) {
      final path = f.path;
      if (path != null) {
        m.add([await SendItem.file(File(path), name: f.name)]);
      } else {
        final size = f.lengthSync() ?? await f.length() ?? (await f.readAsBytes()).length;
        m.add([
          SendItem(kind: kindForFile(f.name), name: f.name, size: size, open: (start) => _skip(f.readAsByteStream(), start)),
        ]);
      }
    }
  }

  static Stream<List<int>> _skip(Stream<Uint8List> s, int n) async* {
    await for (final c in s) {
      if (n >= c.length) {
        n -= c.length;
        continue;
      }
      yield n == 0 ? c : Uint8List.sublistView(c, n);
      n = 0;
    }
  }

  Future<void> _folder() async {
    if (Native.isPhone) {
      final l = await Native.call<List<Object?>>('pickFolder') ?? const [];
      m.add([for (final x in l) Native.contentItem(x! as Map<Object?, Object?>)]);
      return;
    }
    final d = (await FilePicker.pickDirectory())?.toFilePath();
    if (d != null) m.add(await SendItem.folder(Directory(d)));
  }

  Future<void> _camera(bool video) async {
    final x = ImagePicker();
    final f = await (video ? x.pickVideo(source: ImageSource.camera) : x.pickImage(source: ImageSource.camera));
    if (f != null) m.add([await SendItem.file(File(f.path), name: _stamped(video ? 'Video' : 'Photo', p.extension(f.path)))]);
  }

  static String _stamped(String what, String ext) {
    final t = DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-').replaceAll('T', ' ');
    return '$what $t$ext';
  }

  Future<void> _voice() async {
    final f = await showDialog<File>(context: c, barrierDismissible: false, builder: (_) => const _Recorder());
    if (f != null) m.add([await SendItem.file(f, name: _stamped('Voice', p.extension(f.path)))]);
  }

  Future<void> _text() async {
    final t = await askText(c, title: 'Text or link', label: 'Write or paste', action: 'Add', lines: 5);
    if (t != null && t.isNotEmpty) m.add([SendItem.text(t)]);
  }

  /// Files, a picture or text, whichever was copied last.
  Future<void> paste() async {
    if (Platform.isAndroid) {
      final l = await Native.call<List<Object?>>('clipboard') ?? const [];
      if (l.isNotEmpty) return m.addShared(l);
    } else {
      try {
        if (!Platform.isIOS) {
          final files = (await Pasteboard.files()).where((x) => FileSystemEntity.typeSync(x) != FileSystemEntityType.notFound).toList();
          if (files.isNotEmpty) return await m.addPaths(files);
        }
      } catch (_) {} // Linux without a clipboard for files
    }
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    if (d?.text?.isNotEmpty ?? false) return m.add([SendItem.text(d!.text!)]);
    if (!Platform.isAndroid) {
      try {
        final i = await Pasteboard.image;
        if (i != null && i.isNotEmpty) {
          return m.add([SendItem.bytes(i, kind: ItemKind.image, name: _stamped('Picture', _picture(i)))]);
        }
      } catch (_) {}
    }
    if (c.mounted) toast(c, 'The clipboard is empty.');
  }

  static String _picture(Uint8List b) => b[0] == 0xFF
      ? '.jpg'
      : b[0] == 0x42
      ? '.bmp'
      : b[0] == 0x49 || b[0] == 0x4D
      ? '.tiff'
      : '.png';

  Future<void> _secret() async {
    final r = await askFields(c,
        title: 'Password',
        fields: const [Ask('What it is for'), Ask('User name, if it should go along'), Ask('Password', secret: true)],
        action: 'Add');
    if (r == null || r[2].isEmpty) return;
    final title = r[0].isEmpty ? 'Password' : r[0];
    m.add([
      r[1].isEmpty
          ? SendItem.text(r[2], kind: ItemKind.secret, title: title)
          : SendItem.text(Login(site: r[0], user: r[1], password: r[2]).text, kind: ItemKind.login, title: title),
    ]);
  }

  Future<void> _wifi() async {
    final r = await askFields(c, title: 'Wi-Fi network', fields: const [Ask('Network name'), Ask('Password', secret: true)], action: 'Add');
    if (r == null || r[0].isEmpty) return;
    m.add([SendItem.text(wifiQr(r[0], r[1]), kind: ItemKind.wifi, title: r[0])]);
  }

  Future<void> _contact() async {
    if (m.caps.contacts) {
      final pick = await showDialog<bool>(
        context: c,
        builder: (c) => SimpleDialog(title: const Text('Contact'), children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(c, true), child: const Text('Choose from my contacts')),
          SimpleDialogOption(onPressed: () => Navigator.pop(c, false), child: const Text('Type it in')),
        ]),
      );
      if (pick == null) return;
      if (pick) {
        final r = await Native.call<Map<Object?, Object?>>('pickContact');
        if (r != null) m.add([SendItem.text(r['card']! as String, kind: ItemKind.contact, title: r['name']! as String)]);
        return;
      }
      if (!c.mounted) return;
    }
    final r = await askFields(c, title: 'Contact', fields: const [Ask('Name'), Ask('Phone'), Ask('Email')], action: 'Add');
    if (r == null || r[0].isEmpty) return;
    String e(String s) => s.replaceAllMapped(RegExp(r'[\\;,]'), (x) => '\\${x[0]}').replaceAll('\n', ' ');
    m.add([
      SendItem.text(
        'BEGIN:VCARD\r\nVERSION:3.0\r\nN:;${e(r[0])};;;\r\nFN:${e(r[0])}\r\n'
        '${r[1].isEmpty ? '' : 'TEL;TYPE=CELL:${e(r[1])}\r\n'}${r[2].isEmpty ? '' : 'EMAIL:${e(r[2])}\r\n'}END:VCARD\r\n',
        kind: ItemKind.contact,
        title: r[0],
      ),
    ]);
  }

  Future<void> _location() async {
    final r = await askFields(c,
        title: 'Location',
        fields: const [Ask('Name, such as Home'), Ask('Latitude and longitude, or a map link')],
        action: 'Add',
        fill: ('Use where I am now', 1, _here));
    if (r == null || r[1].trim().isEmpty) return;
    final at = readPlace(r[1]);
    if (at == null) throw const FormatException('No place was found in that. Write it like 35.6892, 51.3890');
    m.add([SendItem.text(geoUri(at.$1, at.$2, r[0]), kind: ItemKind.location, title: r[0].isEmpty ? 'Location' : r[0])]);
  }

  static Future<String> _here() async {
    if (!await Geolocator.isLocationServiceEnabled()) throw ChannelClosed('Turn on location in the system settings');
    var ok = await Geolocator.checkPermission();
    if (ok == LocationPermission.denied) ok = await Geolocator.requestPermission();
    if (ok == LocationPermission.denied || ok == LocationPermission.deniedForever) {
      throw ChannelClosed('Allow location for this app, or type the place in');
    }
    final x = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(timeLimit: Duration(seconds: 30)));
    return '${x.latitude.toStringAsFixed(6)}, ${x.longitude.toStringAsFixed(6)}';
  }

  Future<void> _event() async {
    final e = await showDialog<SendItem>(context: c, barrierDismissible: false, builder: (_) => const _EventForm());
    if (e != null) m.add([e]);
  }

  Future<void> _app() async {
    final apps = (await Native.call<List<Object?>>('listApps') ?? const []).cast<Map<Object?, Object?>>();
    if (!c.mounted) return;
    final a = await showModalBottomSheet<Map<Object?, Object?>>(
      context: c,
      showDragHandle: true,
      builder: (c) => ListView.builder(
        itemCount: apps.length,
        itemBuilder: (c, i) => ListTile(
          title: Text(apps[i]['name']! as String),
          subtitle: Text(formatBytes(apps[i]['size']! as int)),
          onTap: () => Navigator.pop(c, apps[i]),
        ),
      ),
    );
    if (a == null) return;
    // An app in several parts has to travel, and be installed, as one.
    final parts = (a['parts'] as int? ?? 1) > 1;
    final path = parts ? await Native.call<String>('packApp', {'package': a['package']}) : a['path'] as String?;
    if (path != null) m.add([await SendItem.file(File(path), name: '${a['name']}${parts ? '.apks' : '.apk'}'.replaceAll('/', '_'))]);
  }
}

/// Latitude and longitude from plain numbers, a `geo:` address or the links
/// that Google, Apple and OpenStreetMap make.
(double, double)? readPlace(String s) {
  if (readGeo(s) case final g?) return (g.lat, g.lon);
  const n = r'(-?\d{1,3}(?:\.\d+)?)';
  for (final r in [
    RegExp('mlat=$n&mlon=$n'),
    RegExp('!3d$n!4d$n'),
    RegExp('[@=]$n,(?:%20)?$n'),
    RegExp('^\\s*$n\\s*[,;\\s]\\s*$n\\s*\$'),
  ]) {
    final x = r.firstMatch(s);
    if (x == null) continue;
    final a = double.parse(x[1]!), b = double.parse(x[2]!);
    if (a.abs() <= 90 && b.abs() <= 180) return (a, b);
  }
  return null;
}

class _EventForm extends StatefulWidget {
  const _EventForm();
  @override
  State<_EventForm> createState() => _EventFormState();
}

class _EventFormState extends State<_EventForm> {
  final _title = TextEditingController(), _place = TextEditingController();
  late DateTime _at;
  int _minutes = 60;

  @override
  void initState() {
    super.initState();
    final n = DateTime.now();
    _at = DateTime(n.year, n.month, n.day, n.hour + 1);
  }

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = MaterialLocalizations.of(context);
    return AlertDialog(
      scrollable: true,
      title: const Text('Calendar event'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: _title, autofocus: true, decoration: const InputDecoration(labelText: 'Title', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          TextField(controller: _place, decoration: const InputDecoration(labelText: 'Place', border: OutlineInputBorder())),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.formatMediumDate(_at)),
            trailing: TextButton(
              onPressed: () async {
                final d = await showDatePicker(context: context, initialDate: _at, firstDate: DateTime(2000), lastDate: DateTime(2100));
                if (d != null) setState(() => _at = DateTime(d.year, d.month, d.day, _at.hour, _at.minute));
              },
              child: const Text('Date'),
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(TimeOfDay.fromDateTime(_at).format(context)),
            trailing: TextButton(
              onPressed: () async {
                final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_at));
                if (t != null) setState(() => _at = DateTime(_at.year, _at.month, _at.day, t.hour, t.minute));
              },
              child: const Text('Time'),
            ),
          ),
          DropdownMenu<int>(
            initialSelection: _minutes,
            label: const Text('Length'),
            expandedInsets: EdgeInsets.zero,
            onSelected: (v) => _minutes = v ?? 60,
            dropdownMenuEntries: const [
              DropdownMenuEntry(value: 15, label: '15 minutes'),
              DropdownMenuEntry(value: 30, label: '30 minutes'),
              DropdownMenuEntry(value: 60, label: '1 hour'),
              DropdownMenuEntry(value: 120, label: '2 hours'),
              DropdownMenuEntry(value: 1440, label: '1 day'),
            ],
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final t = _title.text.trim().isEmpty ? 'Event' : _title.text.trim();
            Navigator.pop(
                context,
                SendItem.text(calendarEvent(title: t, start: _at, end: _at.add(Duration(minutes: _minutes)), place: _place.text.trim()),
                    kind: ItemKind.event, title: t));
          },
          child: const Text('Add'),
        ),
      ],
    );
  }
}

const noMicrophone = 'No sound is coming in. Check that this device has a microphone and that it is on.';

class _Recorder extends StatefulWidget {
  const _Recorder();
  @override
  State<_Recorder> createState() => _RecorderState();
}

class _RecorderState extends State<_Recorder> {
  final _rec = AudioRecorder();
  final _w = Stopwatch();
  Timer? _t;
  String? _error;

  @override
  void initState() {
    super.initState();
    _begin();
  }

  Future<void> _begin() async {
    try {
      if (!await _rec.hasPermission()) throw ChannelClosed('Allow the microphone to record');
      final small = await _rec.isEncoderSupported(AudioEncoder.aacLc);
      final dir = await getTemporaryDirectory();
      final path = p.join(dir.path, 'voice-${DateTime.now().millisecondsSinceEpoch}.${small ? 'm4a' : 'wav'}');
      await _rec.start(RecordConfig(encoder: small ? AudioEncoder.aacLc : AudioEncoder.wav, numChannels: 1), path: path);
      _w.start();
      _t = Timer.periodic(const Duration(milliseconds: 250), (_) async {
        // A computer without a microphone only shows it by stopping again.
        final on = await _rec.isRecording();
        if (!mounted || !_w.isRunning) return;
        setState(() {
          if (!on) _fail();
        });
      });
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = AppModel.readable(e));
    }
  }

  void _fail() {
    _t?.cancel();
    _w.stop();
    _error = noMicrophone;
  }

  @override
  void dispose() {
    _t?.cancel();
    _rec.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Record voice'),
        content: _error != null
            ? Text(_error!)
            : Text('${_w.elapsed.inMinutes}:${(_w.elapsed.inSeconds % 60).toString().padLeft(2, '0')}',
                style: Theme.of(context).textTheme.displaySmall),
        actions: [
          TextButton(
            onPressed: () async {
              await _rec.cancel();
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: !_w.isRunning
                ? null
                : () async {
                    _t?.cancel();
                    final path = await _rec.stop();
                    // 44 bytes is a sound file with a header and no sound.
                    final f = path == null ? null : File(path);
                    final any = f != null && await f.exists() && await f.length() > 44;
                    if (!context.mounted) return;
                    any ? Navigator.pop(context, f) : setState(_fail);
                  },
            child: const Text('Add'),
          ),
        ],
      );
}
