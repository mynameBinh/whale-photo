import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Góc bo chung của mọi khối, nút, thẻ trong app.
const kRadius = 9.0;

/// Một nhịp chuyển động chung: bảng công cụ, ảnh và thanh nhóm luôn đi cùng nhau.
const kMove = Duration(milliseconds: 280);
const kEase = Curves.easeOutCubic;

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
    required this.second,
    required this.onSecond,
    required this.isDark,
  });

  final Color bg, panel, sunk, chip, border, text, muted, photo, track, danger, accent, onAccent;

  /// Màu phụ của bộ ba màu: dải chữ, dải nhạc, nền nhấn nhẹ. Màu nhấn [accent] chỉ dành cho thứ quan trọng nhất.
  final Color second, onSecond;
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
      second: Color(c[11]),
      onSecond: Color(c[11]).computeLuminance() > .19 ? const Color(0xFF14171A) : const Color(0xFFFFFFFF),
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

/// Mỗi bảng: nền, bảng, lõm, chip, viền, chữ, chữ phụ, nền ảnh, rãnh trượt, màu nhấn, chữ trên màu nhấn, màu phụ.
class ThemePreset {
  const ThemePreset(this.key, this.name, this.light, this.dark, {this.trio});

  /// Bộ ba màu: [base] nền, [second] màu phụ (cũng là tông của chữ và của chế độ tối), [accent] màu nhấn.
  factory ThemePreset.of(String key, String name, int base, int second, int accent, {int? accentDark}) {
    int mix(int a, int b, double t) => Color.lerp(Color(a), Color(b), t)!.toARGB32();
    double lum(int c) => Color(c).computeLuminance();
    double contrast(int a, int b) => (math.max(lum(a), lum(b)) + .05) / (math.min(lum(a), lum(b)) + .05);
    const white = 0xFFFFFFFF, black = 0xFF000000;
    final ink = mix(second, black, .45), night = mix(second, black, .72), glow = accentDark ?? mix(accent, white, .16);
    int on(int c) => contrast(c, white) >= 3.2 ? white : mix(second, black, .6);
    // Màu phụ ở chế độ tối: sáng dần tới khi chữ đen hoặc trắng trên đó đều đọc rõ.
    var lift = .30;
    double best(int c) => math.max(contrast(c, white), contrast(c, 0xFF14171A));
    while (lift < .6 && best(mix(second, white, lift)) < 4.6) {
      lift += .03;
    }
    return ThemePreset(
      key,
      name,
      [base, mix(base, white, .72), mix(base, second, .07), mix(base, second, .10), mix(base, second, .14), ink, mix(ink, base, .30), mix(base, second, .05), mix(base, second, .24), accent, on(accent), second],
      [night, mix(second, black, .55), mix(second, black, .80), mix(second, black, .40), mix(second, black, .32), mix(base, white, .3), mix(base, second, .36), mix(second, black, .84), mix(second, white, .16), glow, on(glow), mix(second, white, lift)],
      trio: [base, second, accent],
    );
  }

  /// Khóa màu (ocean, pink…): chọn avatar cá voi và icon app cùng màu.
  final String key;
  final String name;
  final List<int> light, dark;

  /// Ba màu để vẽ ô chọn trong Cài đặt. Null = bộ một màu.
  final List<int>? trio;

  String get avatar => 'assets/brand/avatar_$key.png';
  Color get swatch => Color(light[9]);
}

/// 6 màu chủ đạo giống Whale check-in (nền pha cùng tông với màu nhấn), rồi tới các bộ ba màu.
/// Vị trí trong danh sách được lưu ở máy người dùng: chỉ thêm vào cuối.
final themePresets = <ThemePreset>[
  const ThemePreset('ocean', 'Đại dương',
      [0xFFF0F9FF, 0xFFFFFFFF, 0xFFE0F1FC, 0xFFE0F4FE, 0xFFD9EEFB, 0xFF0C2A3E, 0xFF5A788D, 0xFFE4F4FD, 0xFFBAD1E0, 0xFF0EA5E9, 0xFFFFFFFF, 0xFF0F4C75],
      [0xFF0A1822, 0xFF122636, 0xFF08121A, 0xFF1A3347, 0xFF1F3B52, 0xFFE6F4FB, 0xFF8FB3C9, 0xFF061016, 0xFF35536A, 0xFF67D8F5, 0xFF060E14, 0xFF336F97]),
  const ThemePreset('pink', 'Hồng',
      [0xFFFFF1F7, 0xFFFFFFFF, 0xFFFCE2EE, 0xFFFDE9F5, 0xFFFBDCEA, 0xFF3B0A24, 0xFF926279, 0xFFFDE6F0, 0xFFE2BFCF, 0xFFEC4899, 0xFFFFFFFF, 0xFF7A2E57],
      [0xFF1C0E17, 0xFF2B1724, 0xFF150A11, 0xFF3C2132, 0xFF47283C, 0xFFFDF2F8, 0xFFC79BB6, 0xFF12090F, 0xFF613F54, 0xFFF9A8D4, 0xFF11080E, 0xFF9C5A80]),
  const ThemePreset('yellow', 'Vàng',
      [0xFFFFFAEB, 0xFFFFFFFF, 0xFFFAF0D0, 0xFFFEF4CA, 0xFFF8EBC4, 0xFF3A2A07, 0xFF8A6D2F, 0xFFFCF2D8, 0xFFDCCC9F, 0xFFF59E0B, 0xFFFFFFFF, 0xFF7A5A12],
      [0xFF19140A, 0xFF272010, 0xFF130F08, 0xFF382E14, 0xFF433717, 0xFFFFFBEB, 0xFFC9B27A, 0xFF100D06, 0xFF5E502B, 0xFFFCD34D, 0xFF0F0C06, 0xFF9A7B35]),
  const ThemePreset('green', 'Xanh lá',
      [0xFFF0FDF4, 0xFFFFFFFF, 0xFFDEF6E5, 0xFFE0FBEA, 0xFFD6F3DF, 0xFF0B2E1A, 0xFF587C62, 0xFFE3F8EA, 0xFFB8D9C3, 0xFF22C55E, 0xFFFFFFFF, 0xFF1F6B45],
      [0xFF09170F, 0xFF112619, 0xFF07110B, 0xFF193725, 0xFF1E422D, 0xFFECFDF5, 0xFF8FBFA3, 0xFF060F0A, 0xFF355B45, 0xFF86EFAC, 0xFF050E09, 0xFF4A8F6A]),
  const ThemePreset('purple', 'Tím',
      [0xFFF6F3FF, 0xFFFFFFFF, 0xFFEBE5FC, 0xFFF0EDFF, 0xFFE6DFFB, 0xFF1E1245, 0xFF76699D, 0xFFEEE9FD, 0xFFCCC3E5, 0xFF8B5CF6, 0xFFFFFFFF, 0xFF4C3A94],
      [0xFF110D20, 0xFF1C1632, 0xFF0D0A18, 0xFF29214A, 0xFF32295A, 0xFFF5F3FF, 0xFFA99BD6, 0xFF0B0815, 0xFF4A4073, 0xFFC4B5FD, 0xFF0A0813, 0xFF7566B5]),
  const ThemePreset('orange', 'Cam',
      [0xFFFFF6ED, 0xFFFFFFFF, 0xFFFEE9D5, 0xFFFFEDD9, 0xFFFDE4CB, 0xFF361A07, 0xFF966848, 0xFFFEEDDC, 0xFFE4C6AB, 0xFFF97316, 0xFFFFFFFF, 0xFF7D4318],
      [0xFF1A0F08, 0xFF2A190D, 0xFF140B06, 0xFF3B2715, 0xFF47301B, 0xFFFFF7ED, 0xFFD0A583, 0xFF110A05, 0xFF624730, 0xFFFDBA74, 0xFF100905, 0xFFA0683F]),
  ThemePreset.of('orange', 'Mực san hô', 0xFFF7F2E9, 0xFF1F3A5F, 0xFFF4533C),
  ThemePreset.of('yellow', 'Rừng nắng', 0xFFF3F2E6, 0xFF2F5D50, 0xFFE8960C),
  ThemePreset.of('orange', 'Cà phê sữa', 0xFFF6EFE6, 0xFF5B3A29, 0xFFD9672A),
  ThemePreset.of('pink', 'Mận hồng', 0xFFFBF1F3, 0xFF4A2545, 0xFFDE3576),
  ThemePreset.of('green', 'Than chanh', 0xFFF1F2F2, 0xFF2A2E35, 0xFF4B8F0C, accentDark: 0xFFB9F227),
  ThemePreset.of('ocean', 'Biển chiều', 0xFFF0F6F6, 0xFF0F4C5C, 0xFFF0701A),
];

/// Từ vị trí này trở đi là các bộ ba màu.
const trioPresetStart = 6;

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
