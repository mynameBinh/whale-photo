import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'tokens.dart';

ThemeData buildSereneTheme({required bool dark, required ThemePreset preset}) {
  final tk = SereneTokens.of(preset, dark: dark);
  const box = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(kRadius)));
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
    dialogTheme: DialogThemeData(backgroundColor: tk.panel, shape: box),
    appBarTheme: AppBarTheme(backgroundColor: tk.panel, foregroundColor: tk.text, surfaceTintColor: Colors.transparent),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: tk.panel, shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(kRadius)))),
    snackBarTheme: SnackBarThemeData(shape: box, backgroundColor: tk.text, contentTextStyle: TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w600, fontSize: 13.5, height: 1.4, color: tk.panel), actionTextColor: tk.accent),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: box)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(shape: box, side: BorderSide(color: tk.border))),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: box)),
    popupMenuTheme: PopupMenuThemeData(shape: box, color: tk.panel),
    cardTheme: CardThemeData(shape: box),
    datePickerTheme: DatePickerThemeData(shape: box),
    timePickerTheme: const TimePickerThemeData(shape: box),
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
