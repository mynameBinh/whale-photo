import 'dart:math' as math;
import 'dart:typed_data';

/// Chuyển đổi màu dùng chung: sRGB ↔ tuyến tính, tuyến tính ↔ CIE Lab (D65).

double _srgbToLinExact(double v) => v <= .04045 ? v / 12.92 : math.pow((v + .055) / 1.055, 2.4).toDouble();
double _linToSrgbExact(double v) => v <= .0031308 ? v * 12.92 : 1.055 * math.pow(v, 1 / 2.4) - .055;

const _n = 4096;
final Float32List _toLin = Float32List.fromList([for (var i = 0; i <= _n; i++) _srgbToLinExact(i / _n)]);
// Bảng ngược lấy mẫu theo căn bậc hai để vùng tối đủ mịn.
final Float32List _toGam = Float32List.fromList([for (var i = 0; i <= _n; i++) _linToSrgbExact(math.pow(i / _n, 2).toDouble())]);

/// sRGB (0..1) → ánh sáng tuyến tính.
double toLinear(double v) {
  if (v <= 0) return 0;
  if (v >= 1) return v == 1 ? 1 : _srgbToLinExact(v);
  final f = v * _n, i = f.floor();
  return _toLin[i] + (_toLin[i + 1] - _toLin[i]) * (f - i);
}

/// Ánh sáng tuyến tính → sRGB (0..1, có thể > 1 nếu sáng quá).
double toSrgb(double v) {
  if (v <= 0) return 0;
  if (v >= 1) return v == 1 ? 1 : _linToSrgbExact(v);
  final f = math.sqrt(v) * _n, i = f.floor();
  if (i >= _n) return 1;
  return _toGam[i] + (_toGam[i + 1] - _toGam[i]) * (f - i);
}

double _f(double t) => t > 216 / 24389 ? math.pow(t, 1 / 3).toDouble() : (24389 / 27 * t + 16) / 116;
double _fi(double t) => t * t * t > 216 / 24389 ? t * t * t : (116 * t - 16) / (24389 / 27);

/// RGB tuyến tính (sRGB primaries) → Lab D65.
List<double> linToLab(double r, double g, double b) {
  final x = (.4124564 * r + .3575761 * g + .1804375 * b) / .95047;
  final y = .2126729 * r + .7151522 * g + .0721750 * b;
  final z = (.0193339 * r + .1191920 * g + .9503041 * b) / 1.08883;
  final fx = _f(x), fy = _f(y), fz = _f(z);
  return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)];
}

/// Lab D65 → RGB tuyến tính.
List<double> labToLin(double l, double a, double bb) {
  final fy = (l + 16) / 116, fx = fy + a / 500, fz = fy - bb / 200;
  final x = _fi(fx) * .95047, y = _fi(fy), z = _fi(fz) * 1.08883;
  return [
    3.2404542 * x - 1.5371385 * y - .4985314 * z,
    -.9692660 * x + 1.8760108 * y + .0415560 * z,
    .0556434 * x - .2040259 * y + 1.0572252 * z,
  ];
}

double smooth01(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}
