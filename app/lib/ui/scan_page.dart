import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import 'fields.dart';
import 'light_page.dart';
import 'look.dart';
import 'motion.dart';
import 'pair.dart';
import 'shell.dart';

/// Reads everything the app can show: pairing codes, single codes, grids and
/// moving codes, and says what it found. Whoever shows a pairing code can also
/// be touched, heard or picked from a list instead.
class ScanPage extends StatefulWidget {
  const ScanPage(this.m, {super.key, required this.sending});
  final AppModel m;
  final bool sending;
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  final _scanner = ScannerController(
    formats: {BarcodeFormat.qrCode},
    detection: DetectionMode.continuous,
    scanWindow: const ScanWindow.full(),
    maxBarcodes: null,
    resolution: CameraResolution.fullHd,
  );
  final _light = OpticalReceiver();
  bool _done = false, _faceToFace = false;

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture c) async {
    if (_done) return;
    var moved = false;
    for (final b in c.barcodes) {
      if (DuplexLink.isFrame(b.bytes)) {
        // Those need an answer from this screen, which a scan cannot give.
        moved = moved || !_faceToFace;
        _faceToFace = true;
        continue;
      }
      if (OpticalReceiver.isFrame(b.bytes)) {
        moved = _light.add(b.bytes) || moved;
        continue;
      }
      if (_light.frames > 0) continue;
      _done = true;
      return _single(b.text);
    }
    if (_light.result != null) {
      _done = true;
      return finishLight(context, widget.m, _light.result!, 'Light');
    }
    if (moved && mounted) setState(() {});
  }

  Future<void> _openFaceToFace() async {
    _done = true;
    // Many phones cannot have both cameras open at once.
    await _scanner.stop();
    if (!mounted) return;
    await Navigator.pushReplacement(context, MaterialPageRoute<void>(builder: (_) => FaceToFacePage(widget.m)));
  }

  Future<void> _single(String text) async {
    if (text.startsWith(proofPrefix)) {
      toast(context, 'This code answers a question on the other screen. Choose "Scan its QR code" there.');
      await Future<void>.delayed(const Duration(seconds: 3));
      _done = false;
      return;
    }
    final t = Ticket.tryParse(text);
    final shell = Navigator.of(context);
    if (t != null) {
      shell.pop();
      goToActivity(widget.m);
      await widget.m.useTicket(t);
      return;
    }
    final item = SendItem.text(text);
    shell.pop();
    await widget.m.keep([
      ReceivedItem(item.kind, item.kind.name, item.size, bytes: await item.readAll()),
    ], 'QR code');
    goToActivity(widget.m);
  }

  void _heard(Uint8List d) {
    if (_done) return;
    _done = true;
    finishLight(context, widget.m, d, 'Sound');
  }

  /// Connected without the camera.
  void _paired() {
    if (_done) return;
    _done = true;
    Navigator.pop(context);
    goToActivity(widget.m);
  }

  @override
  Widget build(BuildContext context) {
    final busy = _light.frames > 0;
    return Scaffold(
      appBar: AppBar(title: const Text('Scan'), actions: [
        TextButton(
          onPressed: () async {
            final t = await askText(context, title: 'Pairing link', label: 'Paste the link', action: 'Connect');
            if (t != null && t.isNotEmpty && mounted) await _single(t);
          },
          child: const Text('Paste link'),
        ),
      ]),
      body: Column(children: [
        Expanded(child: BarcodeScanner(controller: _scanner, onDetect: _onDetect)),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .45),
          child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: Column(children: [
            if (busy) ...[
              SmoothBar(_light.progress, color: Look.of(context).into),
              const SizedBox(height: 8),
              Text('${(_light.progress * 100).floor()}% of ${formatBytes(_light.length)}. Keep the whole code in view.'),
            ] else if (_faceToFace) ...[
              Text(
                widget.sending
                    ? 'The other device is set to face to face. Go back, open Light, and choose Face to face.'
                    : 'The other device is set to face to face. This one has to show codes too.',
                textAlign: TextAlign.center,
              ),
              if (!widget.sending) ...[
                const SizedBox(height: 12),
                FilledButton(onPressed: _openFaceToFace, child: const Text('Open face to face')),
              ],
            ] else ...[
              const Text('Point at the code on the other device.'),
              PairThere(widget.m, sending: widget.sending, onPaired: _paired, onHeard: _heard),
            ],
          ])),
        ),
      ]),
    );
  }
}

/// Set by the shell so that pages on top of it can switch tabs.
void Function(int)? _go;
void registerTabs(void Function(int) f) => _go = f;
void goToActivity(AppModel m) => _go?.call(2);
void goToSend() => _go?.call(0);

/// For what came by light or sound. A pairing code connects, everything else
/// is opened and kept.
Future<void> finishLight(BuildContext c, AppModel m, Uint8List data, String via) async {
  if (Ticket.fromSound(data) case final t?) {
    Navigator.pop(c);
    goToActivity(m);
    await m.useTicket(t);
    return;
  }
  final items = await openLight(c, data);
  if (!c.mounted) return;
  Navigator.pop(c);
  if (items == null) return;
  await m.keep(items, via);
  goToActivity(m);
}

/// Unpacks what arrived, asking for the passphrase if it has one. Null when
/// the person gives up or it cannot be opened, which it says.
Future<List<ReceivedItem>?> openLight(BuildContext c, Uint8List data) async {
  String? pass;
  while (true) {
    try {
      return await Bundle.unpack(data, passphrase: pass);
    } on WrongPassphrase catch (e) {
      if (!c.mounted) return null;
      if (pass != null) toast(c, '$e');
      pass = await askText(c, title: 'Passphrase', label: 'Set on the sending device', action: 'Open');
      if (pass == null || !c.mounted) return null;
    } catch (e) {
      if (c.mounted) toast(c, 'What arrived could not be opened: ${AppModel.readable(e)}');
      return null;
    }
  }
}
