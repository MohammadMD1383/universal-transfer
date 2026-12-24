import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_zxing/scanner.dart' hide Barcode;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'code_page.dart';
import 'motion.dart';
import 'qr.dart';
import 'shell.dart';

/// Always the newest release. The file names are set in build.yml.
const appDownloads = 'https://github.com/MohammadMD1383/universal-transfer/releases/latest';
const androidDownload = '$appDownloads/download/universal-transfer-android-arm64-v8a.apk';

/// The way to [ShareAppPage], wherever another device may turn out not to have
/// the app.
class ShareAppTile extends StatelessWidget {
  const ShareAppTile(this.m, {super.key});
  final AppModel m;
  @override
  Widget build(BuildContext context) => ListTile(
        leading: const Icon(Icons.install_mobile_rounded),
        title: const Text('Share this app'),
        subtitle: const Text('Install it on another device'),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ShareAppPage(m))),
      );
}

/// Brings the app to a device that does not have it: from this phone itself,
/// or from the internet.
class ShareAppPage extends StatefulWidget {
  const ShareAppPage(this.m, {super.key, @visibleForTesting this.apk});
  final AppModel m;

  /// Stands in for the phone's own copy of the app.
  final String? apk;
  @override
  State<ShareAppPage> createState() => _ShareAppPageState();
}

class _ShareAppPageState extends State<ShareAppPage> {
  BarcodeSymbol? _qr;

  /// This app's own APK. Null where there is none that can be passed on.
  String? _apk;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final qr = await const BarcodeWriter(BarcodeFormat.qrCode, errorCorrection: ErrorCorrection.medium).encode(androidDownload);
    var apk = widget.apk;
    if (Platform.isAndroid) {
      try {
        apk = await Native.call<String>('ownApp');
      } catch (_) {
        // The download below still works.
      }
    }
    if (mounted) {
      setState(() {
        _qr = qr;
        _apk = apk;
      });
    }
  }

  Future<void> _try(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      if (mounted) toast(context, AppModel.readable(e));
    }
  }

  static const _name = 'Universal Transfer.apk';

  Future<void> _direct() => _try(() async {
        final item = await SendItem.file(File(_apk!), name: _name);
        if (mounted) await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => CodePage(widget.m, sending: [item], pair: false)));
      });

  Future<void> _throughApp() => _try(() async {
        // Android calls every installed app base.apk, and that is the name the
        // other person would see.
        final f = await File(_apk!).copy(p.join((await getTemporaryDirectory()).path, _name));
        await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'application/vnd.android.package-archive')]));
      });

  Future<void> _copy() => _try(() async {
        await copyText(appDownloads);
        if (mounted) toast(context, 'Link copied');
      });

  Future<void> _shareLink(BuildContext button) => _try(() async {
        final box = button.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(ShareParams(
          uri: Uri.parse(appDownloads),
          // An iPad points at what was pressed.
          sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
        ));
      });

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Share this app')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
            if (_apk != null) ...[
              const SectionTitle('From this phone, without internet'),
              TileGroup([
                WayTile(
                  icon: Icons.wifi_rounded,
                  title: 'Show a code',
                  note: 'The other Android phone scans it and gets the app from this one',
                  onTap: _direct,
                ),
                WayTile(
                  icon: Icons.share_rounded,
                  title: 'Send the app file',
                  note: 'With Quick Share, Bluetooth or a messenger',
                  onTap: _throughApp,
                ),
              ]),
            ],
            const SectionTitle('Download on an Android phone'),
            if (_qr == null)
              const SizedBox(height: 240, child: Center(child: CircularProgressIndicator()))
            else
              SquareFit(max: 260, child: Reveal(child: QrGrid([_qr!], label: 'Download code for Android'))),
            const SizedBox(height: 12),
            const Text('Scan it with the camera of the other phone. When the file has arrived, open it. '
                'Android may first ask to allow installing.', textAlign: TextAlign.center),
            const SectionTitle('Windows, Mac and Linux'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Open this page on the computer and choose its system:'),
                  const SizedBox(height: 8),
                  SelectableText(appDownloads.replaceFirst('https://', ''), style: t.textTheme.titleMedium),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton(onPressed: _copy, child: const Text('Copy link')),
                    // Linux and Windows have no such menu worth the name.
                    if (Native.isPhone || Platform.isMacOS)
                      Builder(builder: (c) => OutlinedButton(onPressed: () => _shareLink(c), child: const Text('Share link'))),
                  ]),
                ]),
              ),
            ),
            const SectionTitle('iPhone'),
            const Text('There is no iPhone app to download yet. An iPhone can still exchange files in its browser: '
                'choose something on Send, then Show a code.'),
          ]),
        ),
      ),
    );
  }
}
