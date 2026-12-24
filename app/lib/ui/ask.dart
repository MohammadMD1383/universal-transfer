import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import '../platform.dart';
import 'look.dart';
import 'motion.dart';
import 'qr.dart';
import 'scan_page.dart' show goToActivity;
import 'scenes.dart';
import 'shell.dart';

/// Puts the questions of [AppModel] on the screen.
class DialogAsker implements Asker {
  DialogAsker(this.nav, this.m);
  final GlobalKey<NavigatorState> nav;
  final AppModel m;

  /// Requests from others come one at a time. A second one popping up under a
  /// finger that is about to press Accept would be accepted unread.
  Future<void> _turn = Future.value();
  int _waiting = 0;

  Future<bool> _inTurn(WidgetBuilder b, {bool Function()? gone}) {
    if (_waiting >= 5) return Future.value(false); // somebody is flooding us
    _waiting++;
    final r = _turn.then<bool>((_) => gone?.call() ?? false ? Future.value(false) : _ask(b)).whenComplete(() => _waiting--);
    _turn = r.then((_) {}, onError: (_) {});
    return r;
  }

  @override
  Future<bool> accept(Future<Offer> offer, SecureSession s, {required bool showCode}) async {
    var gone = false;
    s.ended.then((_) => gone = true);
    final yes = await _inTurn((c) => _AcceptDialog(m, offer, s, showCode), gone: () => gone);
    // Whoever says yes wants to see it come in, unless they were busy
    // choosing something to send.
    if (yes && m.tray.isEmpty) goToActivity(m);
    return yes;
  }

  @override
  Future<bool> sameDevice(SecureSession s) => _ask((c) => _SameDialog(m, s));

  @override
  Future<bool> acceptWeb(String from, List<WebFile> files) => _inTurn((c) => AlertDialog(
        title: Text('A browser wants to send ${files.length == 1 ? 'a file' : '${files.length} files'}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final f in files.take(5))
            Text('${f.name}  ${formatBytes(f.size)}', maxLines: 1, overflow: TextOverflow.ellipsis),
          if (files.length > 5) Text('and ${files.length - 5} more'),
          const SizedBox(height: 12),
          Text('It opened your page from $from.'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Decline')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Accept')),
        ],
      ));

  Future<bool> _ask(WidgetBuilder b) async =>
      await showDialog<bool>(context: nav.currentContext!, barrierDismissible: false, builder: (c) => Reveal(pop: true, child: Builder(builder: b))) ?? false;
}

/// Answers a touch from the other phone for as long as a question is open.
mixin _Touchable<T extends StatefulWidget> on State<T> {
  AppModel get m;
  SecureSession get s;
  void touched(bool same);

  /// Answers this question and no other, whatever is on top of it.
  void answer(bool yes) {
    final r = ModalRoute.of(context);
    if (!mounted || r == null || !r.isActive) return;
    r.isCurrent ? Navigator.pop(context, yes) : Navigator.of(context).removeRoute(r, yes);
  }

  @override
  void initState() {
    super.initState();
    // The other person cancelled or walked away: nothing left to ask.
    s.ended.then((_) {
      if (mounted) answer(false);
    });
  }

  /// The turn at NFC that this question took, if any.
  int? turn;

  void waitForTouch() {
    if (!mounted || !m.caps.nfcCard || s.channel.label == 'NFC') return;
    final wait = proveByTouch(s.proof, reader: false);
    turn = nfcTurn;
    wait.then((same) {
      if (mounted) touched(same);
    }, onError: (_) {
      // At once would never rest while NFC is switched off.
      Timer(const Duration(seconds: 1), waitForTouch);
    });
  }

  @override
  void dispose() {
    if (turn != null) cancelNfc(turn: turn);
    super.dispose();
  }
}

class _AcceptDialog extends StatefulWidget {
  const _AcceptDialog(this.m, this.offer, this.s, this.showCode);
  final AppModel m;
  final Future<Offer> offer;
  final SecureSession s;
  final bool showCode;
  @override
  State<_AcceptDialog> createState() => _AcceptDialogState();
}

class _AcceptDialogState extends State<_AcceptDialog> with _Touchable {
  Offer? o;
  bool agreed = false, proven = false;
  late bool _qr = widget.m.confirm == Confirm.qr;
  late final Future<BarcodeSymbol> _code = frameWriter.encode(s.proofText);

  @override
  AppModel get m => widget.m;
  @override
  SecureSession get s => widget.s;

  @override
  void initState() {
    super.initState();
    if (widget.showCode) waitForTouch();
    widget.offer.then((x) {
      if (!mounted) return;
      if (agreed) return answer(true);
      setState(() => o = x);
    }, onError: (_) {
      if (mounted) answer(true); // The caller sees the error itself.
    });
  }

  @override
  void touched(bool same) {
    if (!same) return answer(false);
    HapticFeedback.mediumImpact();
    setState(() => proven = true);
  }

  @override
  Widget build(BuildContext context) {
    final name = s.peer.name, items = o?.items;
    return AlertDialog(
      scrollable: true,
      icon: _From(s.peer.os),
      title: Text(items == null ? '$name wants to send something' : '$name wants to send ${describe(items)}'),
      content: SizedBox(width: 380, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final i in (items ?? const <ItemInfo>[]).where((i) => !i.name.contains('/')).take(5))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              Icon(kindIcon(i.kind), size: 20, color: Look.of(context).intoText),
              const SizedBox(width: 12),
              Expanded(child: Text(i.kind.isInline ? kindLabel(i.kind) : i.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (i.size > 0 && !i.kind.isInline) Text(formatBytes(i.size), style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        if (widget.showCode) ...[
          const SizedBox(height: 16),
          if (proven)
            const Reveal(pop: true, child: Text('Confirmed by touch.', textAlign: TextAlign.center))
          else ...[
            Center(child: CodeText(s.code)),
            const SizedBox(height: 8),
            if (_qr)
              Center(
                child: SizedBox(
                  width: 200,
                  height: 200,
                  child: FutureBuilder(
                      future: _code,
                      builder: (_, x) => x.data == null ? const SizedBox() : QrGrid([x.data!], label: 'Code that proves this device')),
                ),
              )
            else
              Center(child: TextButton(onPressed: () => setState(() => _qr = true), child: const Text('Show it as a QR code'))),
            const SizedBox(height: 8),
            Text(agreed
                ? 'Now confirm on $name.'
                : 'Accept only if $name shows the same code, or says that it matches after ${m.caps.nfcCard ? 'scanning or a touch' : 'scanning'}.',
                textAlign: TextAlign.center),
          ],
        ],
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Decline')),
        FilledButton(
          onPressed: agreed ? null : () => o == null ? setState(() => agreed = true) : Navigator.pop(context, true),
          child: const Text('Accept'),
        ),
      ],
    );
  }
}

/// The other device, calling.
class _From extends StatelessWidget {
  const _From(this.os);
  final String os;
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 76,
        width: 160,
        child: Moving(until: 6, still: 1.6, paint: (c, s, t, l) {
          final at = s.center(Offset.zero);
          rings(c, at, t, l.into, from: 28, to: 60, gap: .8, count: 2, strength: 1 - ((t - 4.6) / 1.4).clamp(0, 1));
          c.drawCircle(at, 28, Paint()..color = l.into);
          glyph(c, osIcon(os), at, 28, l.onInto);
        }),
      );
}

/// Asked before the first transfer to a device. The person compares four
/// digits, scans the other screen or touches the other phone.
class _SameDialog extends StatefulWidget {
  const _SameDialog(this.m, this.s);
  final AppModel m;
  final SecureSession s;
  @override
  State<_SameDialog> createState() => _SameDialogState();
}

class _SameDialogState extends State<_SameDialog> with _Touchable {
  bool _tapping = false;
  String? _note;

  @override
  AppModel get m => widget.m;
  @override
  SecureSession get s => widget.s;

  @override
  void initState() {
    super.initState();
    switch (m.confirm) {
      case Confirm.qr:
        WidgetsBinding.instance.addPostFrameCallback((_) => _scan());
      case Confirm.tap when m.caps.nfcRead:
        _tap();
      default:
        waitForTouch();
    }
  }

  @override
  void touched(bool same) {
    HapticFeedback.mediumImpact();
    same ? answer(true) : _wrong();
  }

  void _wrong() => setState(() {
        _tapping = false;
        _note = 'That is not ${s.peer.name}, or someone is in between. Do not send.';
      });

  Future<void> _scan() async {
    if (!mounted) return;
    final same = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => ProofScanPage(s)));
    if (!mounted || same == null) return;
    same ? answer(true) : _wrong();
  }

  Future<void> _tap() async {
    setState(() {
      _tapping = true;
      _note = null;
    });
    await cancelNfc();
    try {
      if (!mounted) return;
      final touch = proveByTouch(s.proof, reader: true);
      turn = nfcTurn;
      final same = await touch;
      if (mounted) touched(same);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _tapping = false;
        _note = AppModel.readable(e);
      });
      waitForTouch();
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: Text('Does ${s.peer.name} show this code?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          CodeText(s.code),
          const SizedBox(height: 8),
          Text(_tapping ? 'Hold the phones back to back.' : 'Or let this device check it for you:'),
          Wrap(spacing: 8, children: [
            TextButton.icon(onPressed: _scan, icon: const Icon(Icons.qr_code_scanner_rounded), label: const Text('Scan its QR code')),
            if (m.caps.nfcRead && !_tapping)
              TextButton.icon(onPressed: _tap, icon: const Icon(Icons.contactless_outlined), label: const Text('Touch it')),
          ]),
          if (_note != null) Reveal(key: ValueKey(_note), child: Text(_note!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          const SizedBox(height: 8),
          const Text('You only need to check this once per device.'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No, cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, send')),
        ],
      );
}

/// Reads the code that the other device shows in its question.
class ProofScanPage extends StatefulWidget {
  const ProofScanPage(this.s, {super.key});
  final SecureSession s;
  @override
  State<ProofScanPage> createState() => _ProofScanPageState();
}

class _ProofScanPageState extends State<ProofScanPage> {
  final _scanner = ScannerController(formats: {BarcodeFormat.qrCode}, detection: DetectionMode.continuous, scanWindow: const ScanWindow.full());
  bool _done = false;

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('Check ${widget.s.peer.name}')),
        body: Column(children: [
          Expanded(
            child: BarcodeScanner(
              controller: _scanner,
              onDetect: (c) {
                for (final b in c.barcodes) {
                  if (_done || !b.text.startsWith(proofPrefix)) continue;
                  _done = true;
                  Navigator.pop(context, b.text == widget.s.proofText);
                }
              },
            ),
          ),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('On the other device, choose "Show it as a QR code" in the question and point the camera at it.', textAlign: TextAlign.center),
          ),
        ]),
      );
}
