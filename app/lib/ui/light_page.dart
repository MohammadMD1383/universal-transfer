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
import 'scan_page.dart';
import 'fields.dart';

export 'scan_page.dart' show finishLight;

/// Sends with the screen: one plain code, a still grid, or moving codes.
/// Two-way mode also reads the other screen with the front camera.
class LightPage extends StatefulWidget {
  const LightPage(this.m, {super.key});
  final AppModel m;
  @override
  State<LightPage> createState() => _LightPageState();
}

class _LightPageState extends State<LightPage> {
  late final List<SendItem> _items = List.of(widget.m.tray);
  bool _two = false;
  int _grid = 1;
  double _fps = 12, _size = 600;
  String? _pass, _error;
  Uint8List? _data;
  OpticalSender? _tx;
  List<BarcodeSymbol>? _still;
  bool _plain = false;
  int _build = 0;

  @override
  void initState() {
    super.initState();
    screenOn(true);
    _prepare();
  }

  @override
  void dispose() {
    screenOn(false);
    super.dispose();
  }

  Future<void> _prepare({bool repack = true}) async {
    final me = ++_build;
    try {
      if (repack || _data == null) _data = await Bundle.pack(_items, passphrase: _pass);
      List<BarcodeSymbol>? still;
      var plain = false;
      OpticalSender? tx;
      final only = _items.length == 1 ? _items.first : null;
      if (only != null && _pass == null && only.kind.isInline && !only.kind.isSecret && only.size > 0 && only.size <= 1200) {
        // Readable by any phone's own camera.
        still = [await frameWriter.encode((await only.readAll()).asText)];
        plain = true;
      } else {
        tx = OpticalSender(_data!, blockSize: _size.round());
        if (tx.blocks <= 9) {
          still = await Future.wait([for (final f in tx.still()) frameWriter.encodeBytes(f)]);
        }
      }
      if (!mounted || me != _build) return;
      setState(() {
        _still = still;
        _plain = plain;
        _tx = tx;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = AppModel.readable(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final rate = _size * _grid * _fps * .6;
    final secret = _items.any((i) => i.kind.isSecret);
    return Scaffold(
      appBar: AppBar(title: const Text('Send by light')),
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 32), children: [
        Center(
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('One way')),
              ButtonSegment(value: true, label: Text('Face to face')),
            ],
            selected: {_two},
            onSelectionChanged: (s) => setState(() => _two = s.first),
          ),
        ),
        const SizedBox(height: 12),
        if (_error != null)
          Text(_error!, textAlign: TextAlign.center)
        else if (d == null || (_tx == null && _still == null))
          const SizedBox(height: 240, child: Center(child: CircularProgressIndicator()))
        else if (_two)
          DuplexView(widget.m, d)
        else ...[
          SquareFit(
            child: _still != null
                ? QrGrid(_still!, label: 'Code with your data')
                : QrPlayer(
                    key: ValueKey((_grid, _size, _pass)),
                    next: _tx!.next,
                    perPicture: _grid,
                    fps: _fps,
                    label: 'Moving codes with your data',
                  ),
          ),
          const SizedBox(height: 12),
          Text(
            _plain
                ? 'Any phone camera can read this.'
                : _still != null
                ? 'Open Receive, then Scan a code on the other device.'
                : 'Open Receive, then Scan a code. ${formatBytes(d.length)}, about ${(d.length / rate).ceil()} s. It repeats until you close it.',
            textAlign: TextAlign.center,
          ),
          if (secret && _pass == null)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Any camera that sees this screen can read the password. Add a passphrase, or use face to face.',
                  textAlign: TextAlign.center),
            ),
          Center(
            child: TextButton.icon(
              icon: Icon(_pass == null ? Icons.lock_open_rounded : Icons.lock_rounded),
              onPressed: () async {
                if (_pass != null) {
                  _pass = null;
                  return _prepare();
                }
                final p = await askText(context, title: 'Passphrase', label: 'The other device will ask for it', action: 'Lock');
                if (p == null || p.isEmpty) return;
                _pass = p;
                await _prepare();
              },
              label: Text(_pass == null ? 'Lock with a passphrase' : 'Remove passphrase'),
            ),
          ),
          if (_still == null)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(children: [
                  _row('Codes at once', SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 1, label: Text('1')),
                      ButtonSegment(value: 2, label: Text('2')),
                      ButtonSegment(value: 4, label: Text('4')),
                    ],
                    selected: {_grid},
                    onSelectionChanged: (s) => setState(() => _grid = s.first),
                  )),
                  _row('Speed', Slider(value: _fps, min: 4, max: 30, divisions: 13, label: '${_fps.round()} per second',
                      onChanged: (v) => setState(() => _fps = v))),
                  _row('Detail', Slider(value: _size, min: 200, max: 1400, divisions: 12, label: '${_size.round()} bytes per code',
                      onChanged: (v) => setState(() => _size = v), onChangeEnd: (_) => _prepare(repack: false))),
                  const Text('If the other camera makes no progress, lower Detail first.'),
                ]),
              ),
            ),
        ],
      ]),
    );
  }

  Widget _row(String t, Widget w) => Row(children: [SizedBox(width: 120, child: Text(t)), Expanded(child: w)]);
}

extension on Uint8List {
  String get asText => ReceivedItem(ItemKind.text, '', length, bytes: this).text;
}

/// Receives with both screens and front cameras, with nothing to send back.
class FaceToFacePage extends StatefulWidget {
  const FaceToFacePage(this.m, {super.key});
  final AppModel m;
  @override
  State<FaceToFacePage> createState() => _FaceToFacePageState();
}

class _FaceToFacePageState extends State<FaceToFacePage> {
  static final _nothing = Uint8List(0);

  @override
  void initState() {
    super.initState();
    screenOn(true);
  }

  @override
  void dispose() {
    screenOn(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Receive face to face')),
        body: ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 32), children: [DuplexView(widget.m, _nothing)]),
      );
}

/// Both screens show codes and both front cameras read them.
class DuplexView extends StatefulWidget {
  const DuplexView(this.m, this.outgoing, {super.key});
  final AppModel m;

  /// Empty on a device that only receives.
  final Uint8List outgoing;
  @override
  State<DuplexView> createState() => _DuplexViewState();
}

class _DuplexViewState extends State<DuplexView> {
  final _camera = ScannerController(
    formats: {BarcodeFormat.qrCode},
    detection: DetectionMode.continuous,
    scanWindow: const ScanWindow.full(),
    facing: CameraFacing.front,
    maxBarcodes: null,
    resolution: CameraResolution.fullHd,
  );
  DuplexLink? _link;
  bool _saved = false, _locked = false, _over = false;
  Timer? _linger;

  @override
  void initState() {
    super.initState();
    DuplexLink.create(widget.outgoing).then((l) {
      if (mounted) setState(() => _link = l);
    });
  }

  @override
  void dispose() {
    _linger?.cancel();
    _camera.dispose();
    // Closed before it was opened: what arrived is kept all the same.
    final m = widget.m, data = _link?.received;
    if (!_saved && data != null && data.isNotEmpty && !Bundle.needsPassphrase(data)) {
      Bundle.unpack(data).then((items) => m.keep(items, _via)).ignore();
    }
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture c) async {
    final l = _link;
    if (l == null) return;
    for (final b in c.barcodes) {
      await l.onFrame(b.bytes);
    }
    if (!mounted) return;
    setState(() {});
    if (l.stage == DuplexStage.finished && _linger == null) {
      HapticFeedback.mediumImpact();
      // The other camera still has to read here that everything arrived.
      // What arrived opens on top of the codes, so it waits for that.
      _linger = Timer(const Duration(seconds: 3), () {
        setState(() => _over = true);
        if (l.received!.isNotEmpty) _keep(l.received!);
      });
    }
  }

  static const _via = 'Light, face to face';

  Future<void> _keep(Uint8List data) async {
    final m = widget.m, locked = Bundle.needsPassphrase(data);
    _saved = !locked;
    final items = await openLight(context, data);
    if (mounted) setState(() => _locked = locked && items == null);
    if (items != null) await m.keep(items, _via);
  }

  @override
  Widget build(BuildContext context) {
    final l = _link;
    if (l == null) return const SizedBox(height: 240, child: Center(child: CircularProgressIndicator()));
    final sends = widget.outgoing.isNotEmpty;
    return Column(children: [
      SquareFit(
        // Six codes stand upright, like the screen.
        reserve: l.level.codes == 6 ? 250 : 330,
        shape: l.level.codes == 6 ? 2 / 3 : 1,
        child: QrPlayer(next: l.next, perPicture: l.level.codes, fps: 15, label: 'Codes for the other screen'),
      ),
      const SizedBox(height: 12),
      Row(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 96,
            height: 128,
            child: BarcodeScanner(controller: _camera, onDetect: _onDetect, overlayBuilder: (_, _) => const SizedBox.shrink()),
          ),
        ),
        const SizedBox(width: 16),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SwapText(switch (l.stage) {
                DuplexStage.searching => sends
                    ? 'On the other device, open Receive, then Face to face. Hold the two screens facing each other, a hand apart.'
                    : 'On the other device, open Send, then Light, and choose Face to face. Hold the two screens facing each other, a hand apart.',
                DuplexStage.exchanging => 'Connected and encrypted. Keep both still.',
                DuplexStage.finished when !_over => 'Almost done. Hold both still a moment longer.',
                DuplexStage.finished => !l.peerSends
                    ? (sends ? 'Everything was sent.' : 'Neither device had anything to send.')
                    : sends ? 'Finished in both directions.' : 'Everything arrived.',
              }),
              if (l.stage != DuplexStage.searching) ...[
                if (sends) ...[
                  const SizedBox(height: 12),
                  Text('Sent ${((l.peerHasAll ? 1 : l.peerProgress) * 100).floor()}%'),
                  SmoothBar(l.peerHasAll ? 1 : l.peerProgress),
                ],
                if (l.peerSends) ...[
                  const SizedBox(height: 8),
                  Text('Received ${(l.progress * 100).floor()}%'),
                  SmoothBar(l.progress, color: Look.of(context).into),
                ],
              ],
              if (_locked)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: FilledButton.tonal(onPressed: () => _keep(l.received!), child: const Text('Open with passphrase')),
                ),
              if (_over)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: FilledButton(
                    onPressed: () {
                      Navigator.pop(context);
                      goToActivity(widget.m);
                    },
                    child: const Text('Done'),
                  ),
                ),
            ]),
          ),
        ),
      ]),
    ]);
  }
}
