import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';

/// Colours with a meaning. What leaves this device is blue, what comes to it
/// is amber, everywhere in the app.
class Look extends ThemeExtension<Look> {
  const Look({required this.out, required this.onOut, required this.into, required this.onInto, required this.intoText, required this.track});
  final Color out, onOut, into, onInto;

  /// Amber dark enough to read as text.
  final Color intoText;

  /// Unlit paths, rings and rails.
  final Color track;

  static Look of(BuildContext c) => Theme.of(c).extension<Look>() ?? _light;
  Color way(bool sending) => sending ? out : into;
  Color onWay(bool sending) => sending ? onOut : onInto;
  Color wayText(bool sending) => sending ? out : intoText;

  static const _light = Look(
    out: Color(0xFF00587A),
    onOut: Colors.white,
    into: Color(0xFFF5AB23),
    onInto: Color(0xFF2B1B00),
    intoText: Color(0xFF7A4B00),
    track: Color(0xFFC6D5DC),
  );
  static const _dark = Look(
    out: Color(0xFF7FD0F7),
    onOut: Color(0xFF00344A),
    into: Color(0xFFFFC25C),
    onInto: Color(0xFF2B1B00),
    intoText: Color(0xFFFFC25C),
    track: Color(0xFF30464F),
  );

  @override
  Look copyWith() => this;
  @override
  Look lerp(Look? o, double t) => o == null
      ? this
      : Look(
          out: Color.lerp(out, o.out, t)!,
          onOut: Color.lerp(onOut, o.onOut, t)!,
          into: Color.lerp(into, o.into, t)!,
          onInto: Color.lerp(onInto, o.onInto, t)!,
          intoText: Color.lerp(intoText, o.intoText, t)!,
          track: Color.lerp(track, o.track, t)!,
        );

  static ThemeData theme(Brightness b) {
    final dark = b == Brightness.dark, l = dark ? _dark : _light;
    final bg = dark ? const Color(0xFF0B161B) : const Color(0xFFEDF3F5);
    final card = dark ? const Color(0xFF14232A) : Colors.white;
    final c = ColorScheme.fromSeed(seedColor: const Color(0xFF00658A), brightness: b).copyWith(
      primary: l.out,
      onPrimary: l.onOut,
      secondaryContainer: dark ? const Color(0xFF1F4456) : const Color(0xFFCFE6F1),
      onSecondaryContainer: dark ? const Color(0xFFD3EDFA) : const Color(0xFF00344A),
      surface: card,
      onSurface: dark ? const Color(0xFFE4EDF1) : const Color(0xFF10212A),
      onSurfaceVariant: dark ? const Color(0xFFA3B7C1) : const Color(0xFF475B66),
      surfaceContainerLow: bg,
      surfaceContainer: dark ? const Color(0xFF101E25) : const Color(0xFFF6FAFB),
      surfaceContainerHigh: card,
      outlineVariant: dark ? const Color(0xFF263942) : const Color(0xFFD5E0E5),
      surfaceTint: Colors.transparent,
    );
    final base = ThemeData(colorScheme: c, fontFamily: 'Rubik', extensions: [l]);
    final t = base.textTheme;
    TextStyle head(TextStyle? s, double gap) => s!.copyWith(fontWeight: FontWeight.w600, letterSpacing: gap, color: c.onSurface);
    return base.copyWith(
      textTheme: t.copyWith(
        displaySmall: head(t.displaySmall, 0),
        headlineMedium: head(t.headlineMedium, -.6).copyWith(fontSize: 32),
        headlineSmall: head(t.headlineSmall, -.3),
        titleLarge: head(t.titleLarge, -.2),
        bodyLarge: t.bodyLarge!.copyWith(letterSpacing: 0),
        bodyMedium: t.bodyMedium!.copyWith(letterSpacing: 0),
        bodySmall: t.bodySmall!.copyWith(letterSpacing: .1),
        titleMedium: head(t.titleMedium, 0).copyWith(fontWeight: FontWeight.w500),
      ),
      scaffoldBackgroundColor: bg,
      appBarTheme: AppBarTheme(backgroundColor: bg, scrolledUnderElevation: 0),
      navigationBarTheme: NavigationBarThemeData(backgroundColor: c.surfaceContainer, elevation: 0),
      dividerTheme: DividerThemeData(color: c.outlineVariant, thickness: 1, space: 1),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: card,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      dialogTheme: DialogThemeData(backgroundColor: card, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28))),
      bottomSheetTheme: BottomSheetThemeData(backgroundColor: card),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      // Every system keeps the movement its people know.
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
      }),
    );
  }
}
