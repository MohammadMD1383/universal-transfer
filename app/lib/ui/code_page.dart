import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_zxing/scanner.dart' hide Barcode;
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import 'activity_page.dart';
import 'motion.dart';
import 'pair.dart';
import 'qr.dart';
import 'shell.dart';

/// Waits for the other device. One QR code for everyone: a device with the app
/// connects directly, any other opens a page in its browser. A device with the
/// app can also touch this one, hear it or pick it over Bluetooth.
class CodePage extends StatefulWidget {
  const CodePage(this.m, {super.key, required this.sending, this.pair = true});
  final AppModel m;

  /// Null when this device wants to receive.
  final List<SendItem>? sending;

  /// Offers NFC, Bluetooth and sound too, which only a device with the app can use.
  final bool pair;
  @override
  State<CodePage> createState() => _CodePageState();
}

class _CodePageState extends State<CodePage> {
  WebShare? _web;
  Ticket? _ticket;
  (String, String)? _wifi;
  BarcodeSymbol? _qr, _wifiCode;
  String? _error, _note;
  String _address = '';
  bool _busy = true;
  StreamSubscription<WebEvent>? _sub;
  late final int _before = widget.m.activity.length;
  final List<ReceivedItem> _back = [];

  bool get _sending => widget.sending != null;

  @override
  void initState() {
    super.initState();
    _before;
    _open(false);
  }

  Future<void> _open(bool ownNetwork) async {
    final m = widget.m;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (ownNetwork) {
        m.holdWifi = true;
        _wifi = await m.startHotspot();
      } else if (_wifi != null) {
        m.holdWifi = false;
        await m.stopWifi();
        _wifi = null;
      }
      await m.saveDir.create(recursive: true);
      final w = _web ??= await WebShare.start(widget.sending ?? const [], deviceName: m.me.device.name, uploads: m.saveDir, allow: m.asker.acceptWeb);
      _sub ??= w.events.listen(_onWeb);
      if (_ticket != null) m.closeTicket(_ticket!);
      final t = _ticket = await m.openTicket(sending: widget.sending, wifi: _wifi);
      if (t.addresses.isEmpty) {
        _qr = null;
        if (m.canHostWifi && !ownNetwork) return await _open(true);
        throw ChannelClosed('This device is not on any network. Connect to Wi-Fi or turn on its hotspot.');
      }
      // A new network's address is the most recent one.
      final host = ownNetwork ? t.addresses.firstWhere((a) => !_known.contains(a), orElse: () => t.addresses.first) : t.addresses.first;
      if (!ownNetwork) _known = t.addresses;
      _address = 'http://$host:${w.port}';
      _qr = await const BarcodeWriter(BarcodeFormat.qrCode, errorCorrection: ErrorCorrection.medium)
          .encode(t.toUri(webBase: w.base(host), webKey: w.keyText));
      _wifiCode = _wifi == null
          ? null
          : await const BarcodeWriter(BarcodeFormat.qrCode, errorCorrection: ErrorCorrection.medium)
              .encode(wifiQr(_wifi!.$1, _wifi!.$2));
    } catch (e) {
      _error = AppModel.readable(e);
      if (_wifi == null) m.holdWifi = false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<String> _known = const [];

  void _onWeb(WebEvent e) {
    if (!mounted) return;
    setState(() {
      switch (e.kind) {
        case 'opened':
          _note = 'A device opened the page';
        case 'sent':
          _note = '${e.text} was downloaded';
        case 'progress':
          _note = 'Receiving ${e.text}, ${formatBytes(e.done)}';
        case 'received':
          _note = null;
          _back.insert(0, e.item!);
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _web?.stop();
    if (_ticket != null) widget.m.closeTicket(_ticket!);
    if (_wifi != null) {
      // Leaving the page must not cut a transfer that is still running.
      final m = widget.m;
      void check() {
        if (m.activity.any((a) => a.active)) {
          Timer(const Duration(seconds: 3), check);
        } else {
          m.holdWifi = false;
          m.stopWifi();
        }
      }

      check();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), m = widget.m;
    return Scaffold(
      appBar: AppBar(title: Text(_sending ? 'Scan to receive' : 'Scan to send to me')),
      body: ListenableBuilder(
        listenable: m,
        builder: (context, _) => ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
          if (_error != null)
            Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: t.colorScheme.error))
          else if (_busy || _qr == null)
            const SizedBox(height: 240, child: Center(child: CircularProgressIndicator()))
          else ...[
            if (_wifiCode != null && !widget.pair)
              Wrap(alignment: WrapAlignment.center, spacing: 24, runSpacing: 24, children: [
                _step('1. Join this Wi-Fi first', _wifiCode!, '${_wifi!.$1}\n${_wifi!.$2}'),
                _step('2. Then scan this', _qr!, _address),
              ])
            else ...[
              SquareFit(max: 380, reserve: 330, child: Reveal(key: ObjectKey(_qr), child: QrGrid([_qr!], label: 'Pairing code'))),
              const SizedBox(height: 16),
              if (_wifiCode == null)
                Text('No camera? Open $_address and type ${_web!.pin}', textAlign: TextAlign.center)
              else
                const Text('Scan it inside the app on the other device. It joins the temporary network by itself.', textAlign: TextAlign.center),
            ],
          ],
          const SizedBox(height: 16),
          if (m.canHostWifi)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Card(
                  child: SwitchListTile(
                    title: const Text('Use a temporary Wi-Fi network'),
                    subtitle: const Text('When the devices are not on the same network. It closes with this page.'),
                    value: _wifi != null,
                    onChanged: _busy ? null : _open,
                  ),
                ),
              ),
            ),
          if (widget.pair) Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: PairHere(m, sending: widget.sending, ready: !_busy && _qr != null))),
          // Last, because the ways above need no second code.
          if (widget.pair && !_busy && _error == null && _wifiCode != null) ...[
            const SectionTitle('If the other device does not have the app'),
            Center(child: _step('1. Join this Wi-Fi with its camera', _wifiCode!, '${_wifi!.$1}\n${_wifi!.$2}')),
            const SizedBox(height: 16),
            Text('2. Then scan the code at the top, or open $_address and type ${_web!.pin}', textAlign: TextAlign.center),
          ],
          if (_note != null) Padding(padding: const EdgeInsets.only(top: 12), child: SwapText(_note!, align: TextAlign.center)),
          for (final r in _back)
            Reveal(key: ObjectKey(r), child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: Card(
              margin: const EdgeInsets.only(top: 12),
              child: Padding(padding: const EdgeInsets.fromLTRB(16, 4, 8, 12), child: ReceivedView(m, r)))))),
          for (final a in m.activity.take((m.activity.length - _before).clamp(0, 5)))
            Reveal(key: ObjectKey(a), child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: ListenableBuilder(listenable: a, builder: (_, _) => ActivityCard(m, a)))))),
        ]),
      ),
    );
  }

  Widget _step(String title, BarcodeSymbol s, String detail) => SizedBox(
        width: 300,
        child: Column(children: [
          Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          QrGrid([s], label: title),
          const SizedBox(height: 8),
          SelectableText(detail, textAlign: TextAlign.center),
        ]),
      );
}
