import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'tokens.dart';

ThemeData buildSereneTheme({required bool dark, required ThemePreset preset}) {
  final tk = SereneTokens.of(preset, dark: dark);
  final base = ThemeData(
    useMaterial3: true,
    brightness: dark ? Brightness.dark : Brightness.light,
    scaffoldBackgroundColor: tk.bg,
    colorScheme: ColorScheme.fromSeed(
      seedColor: tk.accent,
      brightness: dark ? Brightness.dark : Brightness.light,
    ).copyWith(primary: tk.accent, onPrimary: tk.onAccent, surface: tk.panel, onSurface: tk.text),
    dividerColor: tk.border,
    canvasColor: tk.panel,
    cardColor: tk.panel,
    dialogTheme: DialogThemeData(backgroundColor: tk.panel),
    appBarTheme: AppBarTheme(backgroundColor: tk.panel, foregroundColor: tk.text, surfaceTintColor: Colors.transparent),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: tk.panel),
    snackBarTheme: SnackBarThemeData(backgroundColor: tk.text, contentTextStyle: TextStyle(color: tk.panel)),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? tk.onAccent : tk.muted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? tk.accent : tk.track),
    ),
    extensions: [tk],
  );
  final body = GoogleFonts.beVietnamProTextTheme(base.textTheme).apply(bodyColor: tk.text, displayColor: tk.text);
  return base.copyWith(
    textTheme: body.copyWith(
      titleLarge: TextStyle(fontFamily: 'WhaleSerif', fontVariations: const [FontVariation.weight(600)], fontSize: 20, fontWeight: FontWeight.w600, color: tk.text),
      titleMedium: TextStyle(fontFamily: 'WhaleSerif', fontVariations: const [FontVariation.weight(600)], fontSize: 16, fontWeight: FontWeight.w600, color: tk.text),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      activeTrackColor: tk.accent,
      inactiveTrackColor: tk.track,
      thumbColor: tk.accent,
      overlayColor: tk.accent.withValues(alpha: .12),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? tk.accent : null),
    ),
  );
}

TextStyle serifTitle(BuildContext context, {double size = 16}) =>
    TextStyle(fontFamily: 'WhaleSerif', fontVariations: const [FontVariation.weight(600)], fontSize: size, fontWeight: FontWeight.w600, color: context.tk.text);
