import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'shell.dart';

class ActivityPage extends StatelessWidget {
  const ActivityPage(this.m, {super.key});
  final AppModel m;
  @override
  Widget build(BuildContext context) => PageBody(title: 'Activity', children: [
        if (m.activity.isEmpty)
          Text('Transfers appear here while they run and after they finish.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        for (final a in m.activity)
          Padding(
            key: ObjectKey(a),
            padding: const EdgeInsets.only(bottom: 12),
            child: ListenableBuilder(listenable: a, builder: (_, _) => ActivityCard(m, a)),
          ),
      ]);
}

class ActivityCard extends StatelessWidget {
  const ActivityCard(this.m, this.a, {super.key});
  final AppModel m;
  final Activity a;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    final p = a.progress;
    final running = a.state == TransferState.running && p != null;
    final left = p?.remaining;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(a.sending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, color: c.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${a.sending ? 'To' : 'From'} ${a.peer}', style: t.textTheme.titleMedium),
                Semantics(
                  liveRegion: !running,
                  child: Text(
                    running ? '${a.status}, ${(p.fraction * 100).floor()}%' : a.status,
                    style: TextStyle(color: a.state == TransferState.failed ? c.error : c.onSurfaceVariant),
                  ),
                ),
              ]),
            ),
            if (a.active) TextButton(onPressed: a.cancel.cancel, child: const Text('Cancel')),
          ]),
          if (a.active) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: LinearProgressIndicator(value: running ? p.fraction : null, minHeight: 6, borderRadius: BorderRadius.circular(3)),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            [
              if (running) '${formatBytes(p.done)} of ${formatBytes(p.total)}' else formatBytes(a.bytes),
              if (running && p.bytesPerSecond > 0) '${formatBytes(p.bytesPerSecond)}/s',
              if (running && left != null && left.inSeconds > 2)
                left.inMinutes > 0 ? '${left.inMinutes} min left' : '${left.inSeconds} s left',
              a.via,
            ].join('   '),
            style: t.textTheme.bodySmall!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          for (final r in a.received.take(30)) ReceivedView(m, r),
          if (a.received.length > 30) Text('and ${a.received.length - 30} more in ${m.saveDir.path}'),
        ]),
      ),
    );
  }
}

class ReceivedView extends StatefulWidget {
  const ReceivedView(this.m, this.r, {super.key});
  final AppModel m;
  final ReceivedItem r;
  @override
  State<ReceivedView> createState() => _ReceivedViewState();
}

class _ReceivedViewState extends State<ReceivedView> {
  bool _show = false;

  Future<void> _copy(String t, bool secret) async {
    await Clipboard.setData(ClipboardData(text: t));
    if (mounted) toast(context, secret ? 'Copied. It leaves the clipboard in 45 seconds.' : 'Copied');
    if (!secret) return;
    Timer(const Duration(seconds: 45), () async {
      // Only if it is still ours: never wipe something copied since.
      if ((await Clipboard.getData(Clipboard.kTextPlain))?.text == t) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    });
  }

  Future<void> _open(String target) async {
    if (target.startsWith('content:')) {
      try {
        await Native.call<void>('openLink', {'url': target});
      } catch (e) {
        if (mounted) toast(context, AppModel.readable(e));
      }
      return;
    }
    final r = await OpenFilex.open(target);
    if (r.type != ResultType.done && mounted) toast(context, 'No app here can open this.');
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    if (!r.kind.isInline) {
      return ListTile(
        contentPadding: const EdgeInsets.only(right: 8),
        leading: Icon(kindIcon(r.kind)),
        title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: r.size > 0 ? Text(formatBytes(r.size)) : null,
        trailing: r.path == null ? null : TextButton(onPressed: () => _open(r.path!), child: const Text('Open')),
      );
    }
    final secret = r.kind == ItemKind.secret;
    final wifi = r.kind == ItemKind.wifi ? parseWifiQr(r.text) : null;
    final text = wifi != null ? 'Network: ${wifi.$1}\nPassword: ${wifi.$2}' : r.text;
    final hide = (secret || wifi != null) && !_show;
    return Padding(
      padding: const EdgeInsets.only(top: 12, right: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (r.name != r.kind.name) Text(r.name, style: Theme.of(context).textTheme.labelLarge),
        SelectableText(
          hide ? (wifi != null ? 'Network: ${wifi.$1}' : '••••••••') : text.length > 4000 ? '${text.substring(0, 4000)}…' : text,
          textDirection: _rtl(text) ? TextDirection.rtl : TextDirection.ltr,
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          FilledButton.tonal(onPressed: () => _copy(wifi?.$2 ?? r.text, secret || wifi != null), child: Text(wifi != null ? 'Copy password' : 'Copy')),
          if (secret || wifi != null)
            TextButton(onPressed: () => setState(() => _show = !_show), child: Text(_show ? 'Hide' : 'Show')),
          if (r.kind == ItemKind.link) TextButton(onPressed: () => openLink(context, r.text), child: const Text('Open')),
          if (wifi != null)
            TextButton(
              onPressed: () async {
                try {
                  await widget.m.saveWifi(wifi.$1, wifi.$2);
                } catch (e) {
                  if (context.mounted) toast(context, 'Could not join: ${AppModel.readable(e)}');
                }
              },
              child: const Text('Join'),
            ),
          if (r.kind == ItemKind.contact) TextButton(onPressed: () => _saveAs(r, 'contact.vcf'), child: const Text('Save contact')),
        ]),
      ]),
    );
  }

  Future<void> _saveAs(ReceivedItem r, String name) async {
    final f = File('${widget.m.saveDir.path}/${safeRelativePath('${r.name}-$name')}');
    await f.writeAsBytes(r.bytes!);
    await _open(f.path);
  }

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
