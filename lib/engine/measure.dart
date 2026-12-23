import 'dart:math' as math;

import 'ai/raster.dart';
import 'pipeline.dart';

/// Mức nhiễu 0..~0.05 (độ lệch chuẩn): lọc Laplace 3×3 triệt cạnh và chuyển sắc, rồi chỉ lấy những ô
/// phẳng nhất của ảnh, nên vải, lá cây, tóc không bị tính nhầm là nhiễu.
double noiseLevel(RgbaImage img) {
  final pl = Planes.of(img);
  final y = pl.luma(), w = pl.w, h = pl.h;
  const n = 16;
  final d = <double>[];
  for (var by = 1; by + n < h; by += n) {
    for (var bx = 1; bx + n < w; bx += n) {
      var s = 0.0, m = 0.0;
      for (var yy = by; yy < by + n; yy++) {
        for (var x = bx; x < bx + n; x++) {
          final i = yy * w + x;
          final e = y[i - w - 1] + y[i - w + 1] + y[i + w - 1] + y[i + w + 1] - 2 * (y[i - w] + y[i + w] + y[i - 1] + y[i + 1]) + 4 * y[i];
          s += e * e;
          m += y[i];
        }
      }
      m /= n * n;
      if (m > .04 && m < .95) d.add(math.sqrt(s / (n * n) / 36));
    }
  }
  if (d.isEmpty) return 0;
  d.sort();
  return math.max(0, d[(d.length * .08).floor()] - .0015); // trừ phần làm tròn 8 bit của ảnh sạch
}

/// Ảnh mềm tới đâu: 0 = rất nét, 1 = mờ. So chi tiết mịn nhất với chi tiết vừa tại các mép rõ.
double softness(RgbaImage img) {
  final pl = Planes.of(img), y = pl.luma(), w = pl.w, h = pl.h;
  final a = boxBlur(y, w, h, 1), b = boxBlur(a, w, h, 3);
  final r = <double>[];
  for (var i = 0; i < y.length; i += 3) {
    final m = (a[i] - b[i]).abs();
    if (m > .04) r.add((y[i] - a[i]).abs() / m);
  }
  if (r.length < 50) return .5;
  r.sort();
  return ((.75 - r[r.length ~/ 2]) / .6).clamp(0.0, 1.0);
}

/// Bù tối góc: ống kính làm cả bốn góc cùng tối. Chỉ một hai góc tối là do cảnh, không bù.
double vignetteFix(RgbaImage img) {
  final w = img.width, h = img.height, px = img.pixels;
  double mid(int x0, int y0, int x1, int y1) {
    final v = <int>[];
    for (var y = y0; y < y1; y += 2) {
      for (var x = x0; x < x1; x += 2) {
        final o = (y * w + x) * 4;
        v.add(px[o] * 2 + px[o + 1] * 7 + px[o + 2]);
      }
    }
    v.sort();
    return v.isEmpty ? 1 : math.max(1, v[v.length ~/ 2]).toDouble();
  }

  // So mỗi góc với vùng ngay phía trong nó (cùng loại cảnh), không so với giữa ảnh.
  final cw = w ~/ 10, ch = h ~/ 10;
  double ratio(bool right, bool low) {
    double at(int k) => mid(right ? w - cw * (k + 1) : cw * k, low ? h - ch * (k + 1) : ch * k, right ? w - cw * k : cw * (k + 1), low ? h - ch * k : ch * (k + 1));
    return at(2) / at(0);
  }

  final r = [for (final a in [false, true]) for (final b in [false, true]) ratio(a, b)]..sort();
  // Góc ít tối nhất quyết định; đòi ba góc trở lên cùng tối.
  final fall = math.min(r[1], (r[0] + r[1]) / 2 + .04);
  return r[1] < 1.05 ? 0 : ((fall - 1) * 75).clamp(0.0, 45.0).roundToDouble();
}
