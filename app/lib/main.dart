import 'package:flutter/material.dart';

import 'model.dart';
import 'ui/ask.dart';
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
  Widget build(BuildContext context) => MaterialApp(
    title: 'Universal Transfer',
    navigatorKey: navigator,
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: FutureBuilder(
      future: _ready,
      builder: (context, s) => s.hasError
          ? Scaffold(body: Center(child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('The app could not start.\n${s.error}', textAlign: TextAlign.center),
            )))
          : s.connectionState != ConnectionState.done
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : Shell(widget.model),
    ),
  );

  static ThemeData _theme(Brightness b) {
    final c = ColorScheme.fromSeed(
      seedColor: const Color(0xFF00658A),
      brightness: b,
      dynamicSchemeVariant: DynamicSchemeVariant.neutral,
    ).copyWith(
      primary: b == Brightness.light ? const Color(0xFF00587A) : const Color(0xFF7FD0F7),
      onPrimary: b == Brightness.light ? Colors.white : const Color(0xFF00344A),
    );
    return ThemeData(
      colorScheme: c,
      scaffoldBackgroundColor: c.surfaceContainerLow,
      appBarTheme: AppBarTheme(backgroundColor: c.surfaceContainerLow, scrolledUnderElevation: 0),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: c.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.outlineVariant),
        ),
      ),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );
  }
}
