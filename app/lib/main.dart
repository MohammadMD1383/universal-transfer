import 'package:flutter/material.dart';

import 'model.dart';
import 'ui/ask.dart';
import 'ui/look.dart';
import 'ui/motion.dart';
import 'ui/permissions_page.dart';
import 'ui/scenes.dart';
import 'ui/shell.dart';

final navigator = GlobalKey<NavigatorState>();

/// [args] are files to send, from "Open with" on a computer.
void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(TransferApp(model: AppModel(opened: args.where((a) => !a.startsWith('-')).toList())));
}

class TransferApp extends StatefulWidget {
  const TransferApp({super.key, required this.model});
  final AppModel model;
  @override
  State<TransferApp> createState() => _TransferAppState();
}

class _TransferAppState extends State<TransferApp> {
  late final Future<void> _ready;
  @override
  void initState() {
    super.initState();
    widget.model.asker = DialogAsker(navigator, widget.model);
    _ready = widget.model.start();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.model.looks,
    builder: (context, looks, _) => MaterialApp(
      title: 'Universal Transfer',
      navigatorKey: navigator,
      debugShowCheckedModeBanner: false,
      theme: _light,
      darkTheme: _dark,
      themeMode: switch (looks.$1) {
        Shade.system => ThemeMode.system,
        Shade.light => ThemeMode.light,
        Shade.dark => ThemeMode.dark,
      },
      builder: (context, child) {
        final q = MediaQuery.of(context);
        return MediaQuery(data: q.copyWith(disableAnimations: q.disableAnimations || looks.$2), child: child!);
      },
      home: FutureBuilder(
        future: _ready,
        builder: (context, s) => ValueListenableBuilder(
          valueListenable: widget.model.introducing,
          builder: (context, introducing, _) => AnimatedSwitcher(
            duration: calm(context) ? Duration.zero : normal,
            child: s.hasError
                ? Scaffold(body: Center(child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('The app could not start.\n${s.error}', textAlign: TextAlign.center),
                  )))
                : s.connectionState != ConnectionState.done
                ? const Scaffold(body: Opening())
                : introducing
                ? PermissionsPage(widget.model, first: true)
                : Shell(widget.model),
          ),
        ),
      ),
    ),
  );

  static final _light = Look.theme(Brightness.light), _dark = Look.theme(Brightness.dark);
}
