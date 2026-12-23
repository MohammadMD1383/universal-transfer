import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'lane.dart';
import 'look.dart';
import 'motion.dart';
import 'scan_page.dart' show goToSend;
import 'scenes.dart';
import 'shell.dart';
import 'thumb.dart';

class ActivityPage extends StatelessWidget {
  const ActivityPage(this.m, {super.key});
  final AppModel m;
  @override
  Widget build(BuildContext context) => MotionItems(
        items: m.activity,
        item: (context, a, _) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: ListenableBuilder(listenable: a, builder: (_, _) => ActivityCard(m, a)),
        ),
        builder: (context, rows) => PageBody(title: 'Activity', children: [
          Fold(open: m.activity.isEmpty, child: const _Quiet()),
          Fold(
            open: m.activity.any((a) => !a.active),
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(onPressed: m.clearActivity, child: const Text('Clear finished')),
            ),
          ),
          ...rows,
        ]),
      );
}

/// Nothing has been sent yet.
class _Quiet extends StatelessWidget {
  const _Quiet();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 40),
        child: Column(children: [
          SizedBox(
            width: 260,
            child: Moving(height: 90, until: 7.2, still: 1.2, paint: (c, s, t, l) {
              for (final (y, way, color) in [(28.0, 1.0, l.out), (62.0, -1.0, l.into)]) {
                final a = Offset(20, y), b = Offset(s.width - 20, y);
                dots(c, a, b, l.track);
                final q = Curves.easeInOutCubic.transform((t % 2.4 / 2.4).clamp(0, 1));
                final x = way > 0 ? q : 1 - q;
                c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.lerp(a, b, x)!, width: 26, height: 26), const Radius.circular(9)), Paint()..color = color);
              }
            }),
          ),
          const SizedBox(height: 16),
          Text('Transfers appear here while they run and after they finish.',
              textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]),
      );
}

class ActivityCard extends StatefulWidget {
  const ActivityCard(this.m, this.a, {super.key});
  final AppModel m;
  final Activity a;
  @override
  State<ActivityCard> createState() => _ActivityCardState();
}

class _ActivityCardState extends State<ActivityCard> {
  static const _linger = Duration(milliseconds: 2200);
  AppModel get m => widget.m;
  Activity get a => widget.a;

  /// The picture of the way stays a moment, so that the arrival is seen.
  late bool _lane = a.active || a.ended != null && DateTime.now().difference(a.ended!) < const Duration(milliseconds: 1500);
  Timer? _close;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  @override
  void didUpdateWidget(ActivityCard old) {
    super.didUpdateWidget(old);
    _watch();
  }

  void _watch() {
    if (a.active) {
      _lane = true;
      _close?.cancel();
      _close = null;
    } else if (_lane) {
      _close ??= Timer(_linger, () {
        if (mounted) setState(() => _lane = false);
      });
    }
  }

  @override
  void dispose() {
    _close?.cancel();
    super.dispose();
  }

  IconData get _thing {
    final now = a.progress?.current ?? '';
    final sent = now.isEmpty ? null : a.outgoing.where((i) => i.name == now).firstOrNull;
    if (sent != null) return kindIcon(sent.kind);
    if (a.outgoing.isNotEmpty) return kindIcon(a.outgoing.first.kind);
    if (now.isNotEmpty) return kindIcon(kindForFile(now));
    return a.received.isEmpty ? Icons.insert_drive_file_outlined : kindIcon(a.received.first.kind);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme, l = Look.of(context);
    final p = a.progress;
    final running = a.state == TransferState.running && p != null;
    final left = p?.remaining, all = a.arrived;
    const digits = [FontFeature.tabularFigures()];
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(a.sending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, color: l.wayText(a.sending)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${a.sending ? 'To' : 'From'} ${a.peer}', style: t.textTheme.titleMedium),
                Semantics(
                  liveRegion: !running,
                  child: SwapText(a.status, style: TextStyle(color: a.state == TransferState.failed ? c.error : c.onSurfaceVariant)),
                ),
              ]),
            ),
            if (running)
              Text('${(p.fraction * 100).floor()}%',
                  style: t.textTheme.headlineSmall!.copyWith(fontWeight: FontWeight.w600, color: l.wayText(a.sending), fontFeatures: digits)),
            if (a.active) TextButton(onPressed: a.cancel.cancel, child: const Text('Cancel')),
          ]),
          Fold(
            open: _lane,
            child: Padding(
              padding: const EdgeInsets.only(right: 8, top: 4),
              child: Lane(a: a, icon: _thing, mine: m.me.device.os),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            [
              if (running) '${formatBytes(p.done)} of ${formatBytes(p.total)}' else formatBytes(a.bytes),
              if (running && p.bytesPerSecond > 0) '${formatBytes(p.bytesPerSecond)}/s',
              if (running && left != null && left.inSeconds > 2)
                left.inMinutes > 0 ? '${left.inMinutes} min left' : '${left.inSeconds} s left',
              // The address of the other device says little to most people.
              InternetAddress.tryParse(a.via) == null ? a.via : 'Local network',
              if (!a.active) _when(context, a.started),
            ].join('   '),
            style: t.textTheme.bodySmall!.copyWith(fontFeatures: digits, color: c.onSurfaceVariant),
          ),
          if (a.unfinished && a.outgoing.isNotEmpty)
            Reveal(child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 8, children: [
                if (a.again != null) FilledButton.tonal(onPressed: () => m.tryAgain(a), child: const Text('Try again')),
                TextButton(
                  onPressed: () {
                    m.reuse(a);
                    m.removeActivity(a);
                    goToSend();
                  },
                  child: const Text('Send another way'),
                ),
              ]),
            )),
          if (a.state == TransferState.done && a.sending && a.outgoing.isNotEmpty)
            Reveal(child: TextButton(
              style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12), alignment: AlignmentDirectional.centerStart),
              onPressed: () {
                m.reuse(a);
                goToSend();
              },
              child: const Text('Send to someone else'),
            )),
          for (final (i, (r, inside)) in all.take(30).indexed) Reveal(key: ValueKey(i), index: i, child: ReceivedView(m, r, inside: inside)),
          if (all.length > 30) Text('and ${all.length - 30} more in ${m.saveDir.path}'),
        ]),
      ),
    );
  }
}

String _when(BuildContext c, DateTime t) {
  final n = DateTime.now(), l = MaterialLocalizations.of(c);
  final time = l.formatTimeOfDay(TimeOfDay.fromDateTime(t));
  return t.year == n.year && t.month == n.month && t.day == n.day ? time : '${l.formatShortMonthDay(t)}, $time';
}

class ReceivedView extends StatefulWidget {
  const ReceivedView(this.m, this.r, {super.key, this.inside = const []});
  final AppModel m;
  final ReceivedItem r;

  /// The files of a folder.
  final List<ReceivedItem> inside;
  @override
  State<ReceivedView> createState() => _ReceivedViewState();
}

class _ReceivedViewState extends State<ReceivedView> {
  bool _show = false, _opened = false;

  Future<void> _copy(String t, bool secret) async {
    await copyText(t, secret: secret);
    if (mounted) toast(context, secret ? 'Copied. It leaves the clipboard in 45 seconds.' : 'Copied');
    if (!secret || Platform.isIOS) return; // An iPhone forgets it by itself.
    Timer(const Duration(seconds: 45), () async {
      // Only if it is still ours: never wipe something copied since.
      if ((await Clipboard.getData(Clipboard.kTextPlain))?.text == t) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    });
  }

  Future<void> _try(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      if (mounted) toast(context, AppModel.readable(e));
    }
  }

  Future<void> _open(String target) => _try(() async {
        final r = widget.r;
        if (r.name.toLowerCase().endsWith('.apks') && Platform.isAndroid) {
          return Native.call<void>('installApp', {'uri': target});
        }
        if (target.startsWith('content:')) return Native.call<void>('openLink', {'url': target});
        // Android keeps no address for a whole folder in Downloads.
        if (r.kind == ItemKind.folder && Platform.isAndroid) return Native.call<void>('openDownloads');
        final x = await OpenFilex.open(target);
        if (x.type != ResultType.done) throw ChannelClosed('No app here can open this.');
      });

  Future<void> _share(String target) => _try(() async {
        if (target.startsWith('content:')) return Native.call<void>('shareFile', {'uri': target});
        final box = context.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(ShareParams(
          files: [XFile(target)],
          // An iPad points at what was pressed.
          sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
        ));
      });

  @override
  Widget build(BuildContext context) {
    final r = widget.r, m = widget.m, inside = widget.inside;
    if (inside.isNotEmpty) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: ItemPicture(r.kind, path: r.path, size: r.size, incoming: true),
          title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${inside.length == 1 ? '1 file' : '${inside.length} files'}, ${formatBytes(inside.fold(0, (n, f) => n + f.size))}'),
          onTap: () => setState(() {
            _show = !_show;
            _opened = true;
          }),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            AnimatedRotation(
              turns: _show ? .5 : 0,
              duration: calm(context) ? Duration.zero : normal,
              curve: ease,
              child: Icon(Icons.expand_more_rounded, semanticLabel: _show ? 'Hide files' : 'Show files'),
            ),
            const SizedBox(width: 8),
            if (r.path != null) TextButton(onPressed: () => _open(r.path!), child: const Text('Open')),
          ]),
        ),
        Fold(
          open: _show,
          child: !_show && !_opened ? const SizedBox() : Padding(
            padding: const EdgeInsetsDirectional.only(start: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final f in inside.take(100)) ReceivedView(m, f),
              if (inside.length > 100) Text('and ${inside.length - 100} more'),
            ]),
          ),
        ),
      ]);
    }
    if (!r.kind.isInline) {
      final share = r.path != null && r.kind != ItemKind.folder && !Platform.isLinux;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: ItemPicture(r.kind, path: r.path, size: r.size, incoming: true),
        title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: r.size > 0 ? Text(formatBytes(r.size)) : null,
        trailing: r.path == null
            ? null
            : Row(mainAxisSize: MainAxisSize.min, children: [
                if (share)
                  IconButton(
                    tooltip: Platform.isIOS ? 'Save or share' : 'Share',
                    icon: Icon(Platform.isIOS ? Icons.ios_share_rounded : Icons.share_rounded),
                    onPressed: () => _share(r.path!),
                  ),
                TextButton(onPressed: () => _open(r.path!), child: Text(r.kind == ItemKind.app && Platform.isAndroid ? 'Install' : 'Open')),
              ]),
      );
    }
    final secret = r.kind.isSecret;
    final wifi = r.kind == ItemKind.wifi ? parseWifiQr(r.text) : null;
    final login = r.kind == ItemKind.login ? Login.parse(r.text) : null;
    final event = r.kind == ItemKind.event ? readEvent(r.text) : null;
    final place = r.kind == ItemKind.location ? readGeo(r.text) : null;
    final key = wifi?.$2 ?? login?.password ?? r.text;
    final dots = _show ? key : '••••••••';
    final l = MaterialLocalizations.of(context);
    final text = wifi != null
        ? 'Network: ${wifi.$1}\nPassword: $dots'
        : login != null
        ? 'User name: ${login.user}\nPassword: $dots'
        : secret
        ? dots
        : event != null
        ? [
            event.title,
            if (event.start case final t?) '${l.formatFullDate(t)}, ${l.formatTimeOfDay(TimeOfDay.fromDateTime(t))}',
            if (event.place.isNotEmpty) event.place,
          ].join('\n')
        : place != null
        ? [if (place.label.isNotEmpty) place.label, _ltr('${place.lat}, ${place.lon}')].join('\n')
        : r.kind == ItemKind.contact
        ? _card(r.text)
        : r.text;
    return Padding(
      padding: const EdgeInsets.only(top: 12, right: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (r.name != r.kind.name && event == null) Text(r.name, style: Theme.of(context).textTheme.labelLarge),
        SelectableText(
          style: Theme.of(context).textTheme.bodyLarge,
          text.length > 4000 ? '${text.substring(0, 4000)}…' : text,
          textDirection: _rtl(text) ? TextDirection.rtl : TextDirection.ltr,
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          if (login != null && login.user.isNotEmpty)
            FilledButton.tonal(onPressed: () => _copy(login.user, false), child: const Text('Copy user name')),
          if (event == null && r.kind != ItemKind.contact)
            FilledButton.tonal(
              onPressed: () => _copy(place != null ? '${place.lat}, ${place.lon}' : key, secret),
              child: Text(wifi != null || login != null ? 'Copy password' : 'Copy'),
            ),
          if (secret) TextButton(onPressed: () => setState(() => _show = !_show), child: Text(_show ? 'Hide' : 'Show')),
          if (r.kind == ItemKind.link) TextButton(onPressed: () => openLink(context, r.text), child: const Text('Open')),
          if (wifi != null) TextButton(onPressed: () => _try(() => m.saveWifi(wifi.$1, wifi.$2)), child: const Text('Join')),
          if (r.kind == ItemKind.contact)
            FilledButton.tonal(onPressed: () => _saveAs(r, 'contact.vcf'), child: const Text('Save contact')),
          if (event != null) FilledButton.tonal(onPressed: () => _saveAs(r, 'event.ics'), child: const Text('Add to calendar')),
          if (place != null)
            TextButton(
              onPressed: () => _try(() => Platform.isAndroid
                  ? Native.call<void>('openMap', {'url': geoUri(place.lat, place.lon, place.label)})
                  : openLink(context, Platform.isIOS || Platform.isMacOS
                      ? 'https://maps.apple.com/?ll=${place.lat},${place.lon}&q=${Uri.encodeComponent(place.label.isEmpty ? 'Shared place' : place.label)}'
                      : 'https://www.openstreetmap.org/?mlat=${place.lat}&mlon=${place.lon}#map=16/${place.lat}/${place.lon}')),
              child: const Text('Open in maps'),
            ),
        ]),
      ]),
    );
  }

  /// Name, numbers and addresses from a contact card.
  static String _card(String s) {
    final out = <String>[];
    for (final line in s.replaceAll(RegExp(r'\r?\n[ \t]'), '').split(RegExp(r'\r?\n'))) {
      final x = RegExp(r'^(?:item\d+\.)?(FN|TEL|EMAIL|ORG|URL)[^:]*:(.*)$').firstMatch(line);
      if (x == null || x[2]!.trim().isEmpty) continue;
      final v = x[2]!.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!).trim();
      x[1] == 'FN' ? out.insert(0, v) : out.add(x[1] == 'ORG' ? v : _ltr(v));
    }
    return out.take(8).join('\n');
  }

  Future<void> _saveAs(ReceivedItem r, String name) => _try(() async {
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/${safeRelativePath('${r.name.replaceAll('/', '_')}-$name')}');
        await f.writeAsBytes(r.bytes!);
        final x = await OpenFilex.open(f.path);
        if (x.type != ResultType.done) throw ChannelClosed('No app here can open this.');
      });

  /// Keeps numbers in order next to a name written from right to left.
  static String _ltr(String s) => '\u2066$s\u2069';

  static bool _rtl(String s) => RegExp(r'^[^A-Za-z]*[\u0590-\u08FF\uFB1D-\uFEFC]').hasMatch(s);
}

/// Opens web links only, never other schemes a sender might slip in.
Future<void> openLink(BuildContext context, String raw) async {
  var s = raw.trim();
  if (s.toLowerCase().startsWith('www.')) s = 'https://$s';
  final u = Uri.tryParse(s);
  if (u == null || !(u.scheme == 'http' || u.scheme == 'https') || u.host.isEmpty) {
    return toast(context, 'This is not a web link.');
  }
  try {
    if (Platform.isLinux) await Process.run('xdg-open', ['$u']);
    if (Platform.isWindows) await Process.run('rundll32', ['url.dll,FileProtocolHandler', '$u']);
    if (Platform.isMacOS) await Process.run('open', ['$u']);
    if (Native.isPhone) await Native.call<void>('openLink', {'url': '$u'});
  } catch (_) {
    if (context.mounted) toast(context, 'No browser could open this link.');
  }
}
