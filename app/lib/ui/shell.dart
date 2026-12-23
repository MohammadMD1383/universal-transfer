import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import 'activity_page.dart';
import 'arrived.dart';
import 'receive_page.dart';
import 'scan_page.dart' show registerTabs;
import 'send_page.dart';
import 'settings_page.dart';

class Shell extends StatefulWidget {
  const Shell(this.model, {super.key});
  final AppModel model;
  static ShellState? of(BuildContext c) => c.findAncestorStateOfType<ShellState>();
  @override
  State<Shell> createState() => ShellState();
}

class ShellState extends State<Shell> {
  int _i = 0;
  bool _over = false;
  void go(int i) => setState(() => _i = i);

  @override
  void initState() {
    super.initState();
    registerTabs((i) {
      if (mounted) go(i);
    });
    // Text is shown the moment it arrives, wherever the person is in the app.
    widget.model.onArrived = (a) {
      if (mounted) showArrived(context, widget.model, a);
    };
  }

  @override
  void dispose() {
    widget.model.onArrived = null;
    super.dispose();
  }

  static const _tabs = [
    (Icons.arrow_upward_rounded, 'Send'),
    (Icons.arrow_downward_rounded, 'Receive'),
    (Icons.swap_vert_rounded, 'Activity'),
    (Icons.tune_rounded, 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final m = widget.model;
    final body = ListenableBuilder(
      listenable: m,
      builder: (context, _) => switch (_i) {
        0 => SendPage(m),
        1 => ReceivePage(m),
        2 => ActivityPage(m),
        _ => SettingsPage(m),
      },
    );
    return DropTarget(
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: (d) {
        setState(() {
          _over = false;
          _i = 0;
        });
        m.addPaths(d.files.map((f) => f.path)).catchError((Object e) {
          if (context.mounted) toast(context, AppModel.readable(e));
        });
      },
      child: Stack(children: [
        Scaffold(
          body: SafeArea(
            child: wide
                ? Row(children: [
                    NavigationRail(
                      selectedIndex: _i,
                      onDestinationSelected: go,
                      labelType: NavigationRailLabelType.all,
                      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
                      destinations: [
                        for (final (icon, t) in _tabs)
                          NavigationRailDestination(icon: Icon(icon), label: Text(t)),
                      ],
                    ),
                    Expanded(child: body),
                  ])
                : body,
          ),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  selectedIndex: _i,
                  onDestinationSelected: go,
                  destinations: [
                    for (final (icon, t) in _tabs) NavigationDestination(icon: Icon(icon), label: t),
                  ],
                ),
        ),
        if (_over)
          IgnorePointer(
            child: Container(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: .9),
              alignment: Alignment.center,
              child: Text('Drop to add',
                  style: Theme.of(context).textTheme.headlineMedium!
                      .copyWith(color: Theme.of(context).colorScheme.onPrimary)),
            ),
          ),
      ]),
    );
  }
}

class CodeText extends StatelessWidget {
  const CodeText(this.code, {super.key});
  final String code;
  @override
  Widget build(BuildContext context) => Text(code,
      semanticsLabel: code.split('').join(' '),
      style: Theme.of(context).textTheme.displaySmall!.copyWith(
          letterSpacing: 10, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]));
}

String kindLabel(ItemKind k) => switch (k) {
  ItemKind.text => 'Text',
  ItemKind.link => 'Link',
  ItemKind.secret => 'Password',
  ItemKind.login => 'Login',
  ItemKind.contact => 'Contact',
  ItemKind.wifi => 'Wi-Fi network',
  ItemKind.event => 'Event',
  ItemKind.location => 'Location',
  ItemKind.image => 'Photo',
  ItemKind.video => 'Video',
  ItemKind.audio => 'Audio',
  ItemKind.file => 'File',
  ItemKind.folder => 'Folder',
  ItemKind.app => 'App',
};

IconData kindIcon(ItemKind k) => switch (k) {
  ItemKind.text => Icons.notes_rounded,
  ItemKind.link => Icons.link_rounded,
  ItemKind.secret => Icons.key_rounded,
  ItemKind.login => Icons.password_rounded,
  ItemKind.contact => Icons.person_outline_rounded,
  ItemKind.wifi => Icons.wifi_password_rounded,
  ItemKind.event => Icons.event_rounded,
  ItemKind.location => Icons.place_outlined,
  ItemKind.image => Icons.image_outlined,
  ItemKind.video => Icons.movie_outlined,
  ItemKind.audio => Icons.audiotrack_outlined,
  ItemKind.file => Icons.insert_drive_file_outlined,
  ItemKind.folder => Icons.folder_outlined,
  ItemKind.app => Icons.apps_rounded,
};

IconData osIcon(String os) => switch (os) {
  'android' => Icons.phone_android_rounded,
  'ios' => Icons.phone_iphone_rounded,
  'macos' => Icons.laptop_mac_rounded,
  'windows' => Icons.laptop_windows_rounded,
  _ => Icons.computer_rounded,
};

String describe(List<ItemInfo> l) {
  final top = l.where((i) => !i.name.contains('/')).toList();
  return top.length == 1 ? _one(top.first.kind) : '${top.length} items';
}

String describeReceived(ReceivedItem r) => _one(r.kind);

String _one(ItemKind k) => switch (k) {
  ItemKind.text => 'text',
  ItemKind.audio => 'an audio file',
  ItemKind.app => 'an app',
  ItemKind.event => 'an event',
  _ => 'a ${kindLabel(k)[0].toLowerCase()}${kindLabel(k).substring(1)}',
};

/// Page body with a readable width and one title.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.title, required this.children, this.maxWidth = 680});
  final String title;
  final List<Widget> children;
  final double maxWidth;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 20, 16, 32), children: [
            Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.headlineMedium)),
            const SizedBox(height: 16),
            ...children,
          ]),
        ),
      );
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 8),
        child: SizedBox(
          width: double.infinity,
          // With large text the button goes below instead of over the edge.
          child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.titleMedium)),
            ?trailing,
          ]),
        ),
      );
}

/// A full-width way to connect.
class WayTile extends StatelessWidget {
  const WayTile({super.key, required this.icon, required this.title, required this.note, this.onTap, this.best});
  final IconData icon;
  final String title, note;
  final VoidCallback? onTap;

  /// A short reason to take this one first.
  final String? best;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return ListTile(
      enabled: onTap != null,
      onTap: onTap,
      minTileHeight: 64,
      leading: Icon(icon, color: onTap == null ? null : c.primary),
      title: Text(title),
      subtitle: Text(note),
      trailing: best != null
          ? Text(best!, style: Theme.of(context).textTheme.labelMedium!.copyWith(color: c.primary))
          : null,
    );
  }
}

class TileGroup extends StatelessWidget {
  const TileGroup(this.children, {super.key});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Card(
        child: Column(children: [
          for (final (i, w) in children.indexed) ...[if (i > 0) const Divider(height: 1, indent: 56), w],
        ]),
      );
}

void toast(BuildContext c, String t) => ScaffoldMessenger.of(c)
  ..clearSnackBars()
  ..showSnackBar(SnackBar(content: Text(t)));
