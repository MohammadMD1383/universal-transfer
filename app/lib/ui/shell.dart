import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import 'activity_page.dart';
import 'arrived.dart';
import 'look.dart';
import 'motion.dart';
import 'receive_page.dart';
import 'scan_page.dart' show registerTabs;
import 'send_page.dart';
import 'scenes.dart';
import 'settings_page.dart';

class Shell extends StatefulWidget {
  const Shell(this.model, {super.key});
  final AppModel model;
  static ShellState? of(BuildContext c) => c.findAncestorStateOfType<ShellState>();
  @override
  State<Shell> createState() => ShellState();
}

class ShellState extends State<Shell> {
  int _i = 0, _from = 0;
  bool _over = false;
  int get tab => _i;
  void go(int i) => setState(() {
        _from = _i;
        _i = i;
      });

  @override
  void initState() {
    super.initState();
    Pace.watch();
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
    final m = widget.model, still = calm(context), c = Theme.of(context).colorScheme;
    final body = ListenableBuilder(
      listenable: m,
      builder: (context, _) => AnimatedSwitcher(
        duration: still ? Duration.zero : const Duration(milliseconds: 300),
        reverseDuration: still ? Duration.zero : const Duration(milliseconds: 90),
        switchInCurve: ease,
        // The new page comes from the side its tab is on.
        transitionBuilder: (w, a) {
          final side = w.key == ValueKey(_i) ? (_i > _from ? .05 : -.05) : 0.0;
          return FadeTransition(
            opacity: a,
            child: SlideTransition(
              position: a.drive(Tween(begin: wide ? Offset(0, side) : Offset(side * 2, 0), end: Offset.zero)),
              child: w,
            ),
          );
        },
        layoutBuilder: (now, old) => Stack(fit: StackFit.expand, children: [
          for (final w in old) IgnorePointer(child: ExcludeSemantics(child: w)),
          ?now,
        ]),
        child: KeyedSubtree(
          key: ValueKey(_i),
          child: switch (_i) {
            0 => SendPage(m),
            1 => ReceivePage(m),
            2 => ActivityPage(m),
            _ => SettingsPage(m),
          },
        ),
      ),
    );
    Widget icon(int i, bool on) => i == 2 ? _Running(m, child: _TabIcon(i, _tabs[i].$1, on)) : _TabIcon(i, _tabs[i].$1, on);
    return DropTarget(
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: (d) {
        setState(() => _over = false);
        go(0);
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
                      backgroundColor: c.surfaceContainerLow,
                      minWidth: 88,
                      groupAlignment: -.94,
                      destinations: [
                        for (final (i, (_, t)) in _tabs.indexed)
                          NavigationRailDestination(
                            icon: icon(i, false),
                            selectedIcon: icon(i, true),
                            label: Text(t),
                            padding: const EdgeInsets.symmetric(vertical: 6),
                          ),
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
                    for (final (i, (_, t)) in _tabs.indexed)
                      NavigationDestination(icon: icon(i, false), selectedIcon: icon(i, true), label: t),
                  ],
                ),
        ),
        Positioned.fill(child: IgnorePointer(child: _DropHere(_over))),
      ]),
    );
  }
}

/// Moves the way its page does when it is chosen: up, down, round.
class _TabIcon extends StatelessWidget {
  const _TabIcon(this.tab, this.icon, this.on);
  final int tab;
  final IconData icon;
  final bool on;
  @override
  Widget build(BuildContext context) {
    final i = Icon(icon);
    if (!on || calm(context)) return i;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: 0),
      duration: const Duration(milliseconds: 420),
      curve: const Springy(),
      child: i,
      builder: (_, v, child) => switch (tab) {
        0 => Transform.translate(offset: Offset(0, 14 * v), child: child),
        1 => Transform.translate(offset: Offset(0, -14 * v), child: child),
        2 => Transform.rotate(angle: 3.14159 * v, child: child),
        _ => Transform.scale(scaleX: 1 - v * 1.6, child: child),
      },
    );
  }
}

/// A ring round the Activity icon while something is on its way, so that it
/// can be followed from any page.
class _Running extends StatelessWidget {
  const _Running(this.m, {required this.child});
  final AppModel m;
  final Widget child;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: m,
        builder: (context, _) {
          final now = m.activity.where((a) => a.active).toList();
          return ListenableBuilder(
            listenable: Listenable.merge(now),
            builder: (context, _) {
              final on = now.where((a) => a.active).toList();
              final a = on.where((a) => a.state == TransferState.running).firstOrNull ?? on.firstOrNull;
              final l = Look.of(context);
              return Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
                child,
                if (a != null)
                  Positioned(
                    right: -9,
                    top: -5,
                    child: Reveal(pop: true, child: SizedBox.square(
                      dimension: 13,
                      child: CircularProgressIndicator(
                        value: a.state == TransferState.running ? a.progress?.fraction ?? 0 : calm(context) ? 0 : null,
                        strokeWidth: 3.5,
                        color: l.way(a.sending),
                        backgroundColor: l.track,
                        semanticsLabel: 'Transfer running',
                      ),
                    )),
                  ),
              ]);
            },
          );
        },
      );
}

/// Shown over everything while files are held above the window.
class _DropHere extends StatelessWidget {
  const _DropHere(this.on);
  final bool on;
  @override
  Widget build(BuildContext context) {
    final l = Look.of(context), d = calm(context) ? Duration.zero : normal;
    return AnimatedOpacity(
      opacity: on ? 1 : 0,
      duration: d,
      curve: ease,
      child: ColoredBox(
        color: l.out,
        child: AnimatedScale(
          scale: on ? 1 : 1.12,
          duration: d,
          curve: ease,
          child: Center(
            child: !on ? null : Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                width: 160,
                height: 130,
                child: Moving(paint: (c, s, t, l) {
                  final q = (t * .9) % 1, y = Curves.easeInOut.transform(q < .5 ? q * 2 : 2 - q * 2);
                  final p = Paint()
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = 5
                    ..strokeCap = StrokeCap.round
                    ..strokeJoin = StrokeJoin.round
                    ..color = l.onOut;
                  c.drawPath(
                      Path()
                        ..moveTo(20, 82)
                        ..lineTo(20, 116)
                        ..lineTo(140, 116)
                        ..lineTo(140, 82),
                      p);
                  glyph(c, Icons.arrow_downward_rounded, Offset(80, 42 + y * 24), 64, l.into);
                }),
              ),
              const SizedBox(height: 16),
              Text('Drop to add', style: Theme.of(context).textTheme.headlineMedium!.copyWith(color: l.onOut)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The four digits both screens show, each on its own card so that they are
/// compared one by one.
class CodeText extends StatelessWidget {
  const CodeText(this.code, {super.key});
  final String code;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    return Semantics(
      label: code.split('').join(' '),
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Row(mainAxisSize: MainAxisSize.min, textDirection: TextDirection.ltr, children: [
          for (final (i, d) in code.split('').indexed)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Reveal(
                index: i * 3 + 2,
                pop: true,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 56),
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: c.secondaryContainer, borderRadius: BorderRadius.circular(14)),
                  child: Text(d, style: t.textTheme.displaySmall!.copyWith(color: c.onSecondaryContainer, height: 1.1)),
                ),
              ),
            ),
        ]),
      ),
    );
  }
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
  '' => Icons.devices_rounded,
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
  const PageBody({super.key, required this.title, this.about, required this.children, this.maxWidth = 680});
  final String title;

  /// One line under the title.
  final String? about;
  final List<Widget> children;
  final double maxWidth;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 20, 16, 32), children: [
            Semantics(header: true, child: SwapText(title, style: Theme.of(context).textTheme.headlineMedium)),
            if (about != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: SwapText(about!, style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ),
            const SizedBox(height: 18),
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
        padding: const EdgeInsets.fromLTRB(0, 28, 0, 10),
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
  const TileGroup(this.children, {super.key, this.indent = 56});
  final double indent;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Card(
        child: Column(children: [
          for (final (i, w) in children.indexed) ...[if (i > 0) Divider(height: 1, indent: indent), w],
        ]),
      );
}

void toast(BuildContext c, String t) => ScaffoldMessenger.of(c)
  ..clearSnackBars()
  ..showSnackBar(SnackBar(content: Text(t)));
