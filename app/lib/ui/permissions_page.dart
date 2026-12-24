import 'dart:io';

import 'package:flutter/material.dart';

import '../model.dart';
import '../platform.dart';
import 'motion.dart';
import 'shell.dart';

/// Says what the app may be allowed to use and what for, and asks for it.
/// Fills the screen on the first start, and is found in the settings later.
class PermissionsPage extends StatefulWidget {
  const PermissionsPage(this.m, {super.key, this.first = false});
  final AppModel m;
  final bool first;
  @override
  State<PermissionsPage> createState() => _PermissionsPageState();
}

class _PermissionsPageState extends State<PermissionsPage> {
  late final AppLifecycleListener _life;
  List<Permission> _all = const [];
  final Map<String, GlobalKey> _rows = {};

  /// The one the system is asking about right now.
  String? _asking;

  /// The person has been through all of them once.
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    _all = widget.m.permissions;
    _load();
    // The answer may have changed in the system settings meanwhile.
    _life = AppLifecycleListener(onResume: _load);
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final now = await Native.permissions();
    // Android only says after a question that it will not show it again.
    final shut = {for (final p in _all) if (p.state == PermissionState.settings) p.id};
    if (!mounted) return;
    setState(() => _all = [
          for (final p in now)
            p.state == PermissionState.ask && shut.contains(p.id) ? Permission(p.id, PermissionState.settings) : p,
        ]);
  }

  Future<void> _ask(String id) async {
    setState(() => _asking = id);
    // Its explanation stays in view beside the system's question.
    if (_rows[id]?.currentContext case final row?) {
      await Scrollable.ensureVisible(row, alignment: .2, duration: calm(context) ? Duration.zero : quick);
    }
    try {
      final s = await Native.askPermission(id);
      if (mounted) setState(() => _all = [for (final p in _all) p.id == id ? Permission(id, s) : p]);
    } catch (e) {
      if (mounted) toast(context, AppModel.readable(e));
    } finally {
      if (mounted) setState(() => _asking = null);
    }
  }

  Future<void> _askAll() async {
    for (final id in [for (final p in _all) if (p.state == PermissionState.ask) p.id]) {
      await _ask(id);
      if (!mounted) return;
    }
    setState(() => _asked = true);
    if (_all.every((p) => p.state == PermissionState.allowed)) await _done();
  }

  Future<void> _done() => widget.m.finishIntroduction();

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final left = !_asked && _all.any((p) => p.state == PermissionState.ask);
    final body = PageBody(
      title: widget.first ? 'Before you start' : 'Permissions',
      about: 'What this app would like to use, and what for. You can say no to any of them, and the rest still works.',
      children: [
        TileGroup([for (final p in _all) _row(p)]),
        if (Platform.isIOS || Platform.isMacOS)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              'Apple also asks about devices on your local network. That is how others on the same Wi-Fi are found.',
              style: TextStyle(color: c.onSurfaceVariant),
            ),
          ),
      ],
    );
    if (!widget.first) return Scaffold(appBar: AppBar(), body: SafeArea(top: false, child: body));
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          Expanded(child: body),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: 8,
                children: [
                  if (left) TextButton(onPressed: _asking == null ? _done : null, child: const Text('Not now')),
                  FilledButton(
                    onPressed: _asking != null ? null : left ? _askAll : _done,
                    child: Text(left ? 'Allow all' : 'Continue'),
                  ),
                ],
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _row(Permission p) {
    final c = Theme.of(context).colorScheme;
    final (icon, title, note) = _about(p.id);
    return ListTile(
      key: _rows[p.id] ??= GlobalKey(),
      minTileHeight: 72,
      selected: _asking == p.id,
      selectedTileColor: c.secondaryContainer,
      selectedColor: c.onSecondaryContainer,
      leading: Icon(icon, color: c.primary),
      title: Text(title),
      subtitle: Text(note),
      trailing: switch (p.state) {
        PermissionState.allowed => Icon(Icons.check_circle_rounded, color: c.primary, semanticLabel: 'Allowed'),
        PermissionState.ask => TextButton(
            onPressed: _asking == null ? () => _ask(p.id) : null,
            child: Text('Allow', semanticsLabel: 'Allow $title'),
          ),
        PermissionState.settings => TextButton(
            onPressed: _asking == null ? Native.permissionSettings : null,
            child: Text('Settings', semanticsLabel: 'Allow $title in the system settings'),
          ),
      },
    );
  }

  static (IconData, String, String) _about(String id) {
    const nearby = 'Finds other devices and connects to them without a shared network.';
    const place = 'Where you are is only sent when you choose to send it.';
    return switch (id) {
      'nearby' => (Icons.radar_rounded, 'Nearby devices', nearby),
      'bluetooth' => (Icons.bluetooth_rounded, 'Bluetooth', nearby),
      'locationNearby' => (
          Icons.place_outlined,
          'Location',
          'This Android version needs it to find devices over Bluetooth and to create a temporary Wi-Fi network. $place',
        ),
      'locationWifi' => (
          Icons.place_outlined,
          'Location',
          'This Android version needs it to create a temporary Wi-Fi network. $place',
        ),
      'location' => (Icons.place_outlined, 'Location', 'Only to send where you are, when you choose that.'),
      'notifications' => (Icons.notifications_outlined, 'Notifications', 'Shows a running transfer while you use other apps.'),
      'storage' => (Icons.folder_outlined, 'Files', 'Saves what you receive in Downloads, where other apps find it.'),
      'camera' => (Icons.photo_camera_outlined, 'Camera', 'Scans the codes other devices show, and receives by light.'),
      'microphone' => (Icons.mic_none_rounded, 'Microphone', 'Receives by sound, and records voice messages you want to send.'),
      'contacts' => (Icons.person_outline_rounded, 'Contacts', 'Only to send a contact that you pick.'),
      _ => (Icons.shield_outlined, id, ''),
    };
  }
}
