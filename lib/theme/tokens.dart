import 'package:flutter/material.dart';

/// Màu nền, chữ, viền của SERENE ("Tiệm ảnh tô màu"). Xem DESIGN.md.
@immutable
class SereneTokens extends ThemeExtension<SereneTokens> {
  const SereneTokens({
    required this.bg,
    required this.panel,
    required this.sunk,
    required this.chip,
    required this.border,
    required this.text,
    required this.muted,
    required this.photo,
    required this.track,
    required this.danger,
    required this.accent,
    required this.onAccent,
    required this.isDark,
  });

  final Color bg, panel, sunk, chip, border, text, muted, photo, track, danger, accent, onAccent;
  final bool isDark;

  /// Bảng màu đầy đủ của một bộ theme ở chế độ sáng / tối.
  static SereneTokens of(ThemePreset t, {required bool dark}) {
    final c = dark ? t.dark : t.light;
    return SereneTokens(
      bg: Color(c[0]),
      panel: Color(c[1]),
      sunk: Color(c[2]),
      chip: Color(c[3]),
      border: Color(c[4]),
      text: Color(c[5]),
      muted: Color(c[6]),
      photo: Color(c[7]),
      track: Color(c[8]),
      danger: dark ? const Color(0xFFF28B82) : const Color(0xFFB3261E),
      accent: Color(c[9]),
      onAccent: Color(c[10]),
      isDark: dark,
    );
  }

  @override
  SereneTokens copyWith() => this;

  @override
  SereneTokens lerp(ThemeExtension<SereneTokens>? other, double t) =>
      (other is SereneTokens && t > .5) ? other : this;
}

extension SereneContext on BuildContext {
  SereneTokens get tk => Theme.of(this).extension<SereneTokens>()!;
}

/// Mỗi bảng: nền, bảng, lõm, chip, viền, chữ, chữ phụ, nền ảnh, rãnh trượt, màu nhấn, chữ trên màu nhấn.
class ThemePreset {
  const ThemePreset(this.key, this.name, this.light, this.dark);

  /// Khóa màu (ocean, pink…): chọn avatar cá voi và icon app cùng màu.
  final String key;
  final String name;
  final List<int> light, dark;

  String get avatar => 'assets/brand/avatar_$key.png';
  Color get swatch => Color(light[9]);
}

/// 6 màu chủ đạo giống Whale check-in: nền sáng / tối được pha cùng tông với màu nhấn.
const themePresets = <ThemePreset>[
  ThemePreset('ocean', 'Đại dương',
      [0xFFF0F9FF, 0xFFFFFFFF, 0xFFE0F1FC, 0xFFE0F4FE, 0xFFD9EEFB, 0xFF0C2A3E, 0xFF5B7A8F, 0xFFE4F4FD, 0xFFBAD1E0, 0xFF0EA5E9, 0xFFFFFFFF],
      [0xFF0A1822, 0xFF122636, 0xFF08121A, 0xFF1A3347, 0xFF1F3B52, 0xFFE6F4FB, 0xFF8FB3C9, 0xFF061016, 0xFF35536A, 0xFF67D8F5, 0xFF060E14]),
  ThemePreset('pink', 'Hồng',
      [0xFFFFF1F7, 0xFFFFFFFF, 0xFFFCE2EE, 0xFFFDE9F5, 0xFFFBDCEA, 0xFF3B0A24, 0xFF98677F, 0xFFFDE6F0, 0xFFE2BFCF, 0xFFEC4899, 0xFFFFFFFF],
      [0xFF1C0E17, 0xFF2B1724, 0xFF150A11, 0xFF3C2132, 0xFF47283C, 0xFFFDF2F8, 0xFFC79BB6, 0xFF12090F, 0xFF613F54, 0xFFF9A8D4, 0xFF11080E]),
  ThemePreset('yellow', 'Vàng',
      [0xFFFFFAEB, 0xFFFFFFFF, 0xFFFAF0D0, 0xFFFEF4CA, 0xFFF8EBC4, 0xFF3A2A07, 0xFF8A6D2F, 0xFFFCF2D8, 0xFFDCCC9F, 0xFFF59E0B, 0xFFFFFFFF],
      [0xFF19140A, 0xFF272010, 0xFF130F08, 0xFF382E14, 0xFF433717, 0xFFFFFBEB, 0xFFC9B27A, 0xFF100D06, 0xFF5E502B, 0xFFFCD34D, 0xFF0F0C06]),
  ThemePreset('green', 'Xanh lá',
      [0xFFF0FDF4, 0xFFFFFFFF, 0xFFDEF6E5, 0xFFE0FBEA, 0xFFD6F3DF, 0xFF0B2E1A, 0xFF5F8A70, 0xFFE3F8EA, 0xFFB8D9C3, 0xFF22C55E, 0xFFFFFFFF],
      [0xFF09170F, 0xFF112619, 0xFF07110B, 0xFF193725, 0xFF1E422D, 0xFFECFDF5, 0xFF8FBFA3, 0xFF060F0A, 0xFF355B45, 0xFF86EFAC, 0xFF050E09]),
  ThemePreset('purple', 'Tím',
      [0xFFF6F3FF, 0xFFFFFFFF, 0xFFEBE5FC, 0xFFF0EDFF, 0xFFE6DFFB, 0xFF1E1245, 0xFF7C6FA3, 0xFFEEE9FD, 0xFFCCC3E5, 0xFF8B5CF6, 0xFFFFFFFF],
      [0xFF110D20, 0xFF1C1632, 0xFF0D0A18, 0xFF29214A, 0xFF32295A, 0xFFF5F3FF, 0xFFA99BD6, 0xFF0B0815, 0xFF4A4073, 0xFFC4B5FD, 0xFF0A0813]),
  ThemePreset('orange', 'Cam',
      [0xFFFFF6ED, 0xFFFFFFFF, 0xFFFEE9D5, 0xFFFFEDD9, 0xFFFDE4CB, 0xFF361A07, 0xFF9A6C4A, 0xFFFEEDDC, 0xFFE4C6AB, 0xFFF97316, 0xFFFFFFFF],
      [0xFF1A0F08, 0xFF2A190D, 0xFF140B06, 0xFF3B2715, 0xFF47301B, 0xFFFFF7ED, 0xFFD0A583, 0xFF110A05, 0xFF624730, 0xFFFDBA74, 0xFF100905]),
];

/// Một cặp màu (sáng / tối) cho từng công cụ AI.
class Hue {
  const Hue(this.light, this.dark);
  final Color light, dark;
  Color of(BuildContext c) => c.tk.isDark ? dark : light;
}

const hueNormalize = Hue(Color(0xFF9A6C1C), Color(0xFFC4933A));
const hueMatch = Hue(Color(0xFF46698F), Color(0xFF6F93BD));
const hueSkin = Hue(Color(0xFFA84F5A), Color(0xFFCF7A84));
const hueBlemish = Hue(Color(0xFF8A5A3C), Color(0xFFC08A63));
const hueMakeup = Hue(Color(0xFFA3416F), Color(0xFFDE7FA6));
const hueShape = Hue(Color(0xFF3F7F6C), Color(0xFF5FA58E));
const hueErase = Hue(Color(0xFF6E5A91), Color(0xFF957FC0));
const hueNeutral = Hue(Color(0xFF6B5E4F), Color(0xFF8A7D6C));
