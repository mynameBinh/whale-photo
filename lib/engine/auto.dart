import 'dart:math' as math;

import 'dart:typed_data';

import 'color_science.dart';
import 'pipeline.dart';

/// Kết quả đọc ánh sáng của ảnh (hiện trong thẻ "Ánh sáng ≈ …K").
class LightReading {
  const LightReading(this.kelvin, this.confidence, this.description);
  final int kelvin;
  final double confidence;
  final String description;
}

class _Sample {
  _Sample(this.r, this.g, this.b);
  final double r, g, b;
  double get l => 0.2126 * r + 0.7152 * g + 0.0722 * b;
  double get sat {
    final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
    return mx <= 0 ? 0 : (mx - mn) / mx;
  }
}

List<_Sample> _samples(RgbaImage img, [int target = 60000]) {
  final n = img.width * img.height, step = math.max(1, n ~/ target), px = img.pixels;
  return [for (var i = 0; i < n; i += step) _Sample(px[i * 4] / 255, px[i * 4 + 1] / 255, px[i * 4 + 2] / 255)];
}

double _percentile(List<double> sorted, double q) => sorted[((sorted.length - 1) * q).round()];

/// Thông số {temp, tint} đưa màu [r,g,b] (sRGB 0..1) về trung tính.
/// Khớp với bộ xử lý: hệ số cân trắng nhân trên ánh sáng tuyến tính, gR = (1 + temp/4000)^2.2,
/// gB = (1 − temp/4000)^2.2, gG = (1 − tint/100·0.25)^2.2.
Map<String, double> neutralize(double r, double g, double b) => neutralizeLinear(toLinear(r), toLinear(g), toLinear(b));

Map<String, double> neutralizeLinear(double r, double g, double b) {
  r = math.max(r, 1e-5);
  g = math.max(g, 1e-5);
  b = math.max(b, 1e-5);
  final q = math.pow(b / r, 1 / 2.2).toDouble();
  final t = ((q - 1) / (q + 1)).clamp(-.5, .5);
  final gr = math.pow(1 + t, 2.2), gb = math.pow(1 - t, 2.2);
  final rb = (r * gr + b * gb) / 2;
  final gg = rb / g;
  final tint = ((1 - math.pow(gg, 1 / 2.2)) / .25 * 100).clamp(-100.0, 100.0);
  return {'temp': t * 4000, 'tint': tint.toDouble()};
}

/// Màu ánh sáng ước lượng (RGB tuyến tính, chuẩn hóa) và độ tin cậy 0..1.
class Illuminant {
  const Illuminant(this.r, this.g, this.b, this.confidence, {this.look});
  final double r, g, b, confidence;

  /// Ảnh lệch bao nhiêu về sáng, tương phản, độ đậm so với ảnh thường của cảnh đó (null = chưa biết).
  final LookGap? look;
}

/// Lượng cần sửa để ảnh trông "đúng" theo loại cảnh: ảnh đêm vẫn là đêm, tuyết vẫn trắng.
class LookGap {
  const LookGap(this.ev, this.contrast, this.saturation);

  /// Số stop cần thêm; hệ số tương phản; hệ số độ đậm màu.
  final double ev, contrast, saturation;
}

List<double> _norm(List<double> v) {
  final s = math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
  return s <= 0 ? [1 / math.sqrt(3), 1 / math.sqrt(3), 1 / math.sqrt(3)] : [v[0] / s, v[1] / s, v[2] / s];
}

double _angle(List<double> a, List<double> b) {
  final x = _norm(a), y = _norm(b);
  return math.acos((x[0] * y[0] + x[1] * y[1] + x[2] * y[2]).clamp(-1.0, 1.0)) * 180 / math.pi;
}

/// Ước lượng màu nguồn sáng trên ánh sáng tuyến tính, kết hợp ba cách:
/// Shades-of-Gray (p = 6), Gray-Edge (đạo hàm bậc 1, p = 6) và lọc lặp các điểm gần xám.
/// Bỏ điểm cháy sáng và quá tối. Không phải cả ảnh đều được coi là xám, nên ảnh biển,
/// cỏ hay da không bị kéo về màu ngược lại.
Illuminant estimateIlluminant(RgbaImage img) {
  const grid = 160;
  final gw = math.min(grid, img.width), gh = math.max(1, (img.height * gw / img.width).round());
  final lin = Float32List(gw * gh * 3);
  final ok = Uint8List(gw * gh);
  for (var y = 0; y < gh; y++) {
    final sy = (y * img.height / gh).floor();
    for (var x = 0; x < gw; x++) {
      final sx = (x * img.width / gw).floor();
      final o = (sy * img.width + sx) * 4, k = y * gw + x;
      final r = toLinear(img.pixels[o] / 255), g = toLinear(img.pixels[o + 1] / 255), b = toLinear(img.pixels[o + 2] / 255);
      lin[k * 3] = r;
      lin[k * 3 + 1] = g;
      lin[k * 3 + 2] = b;
      final mx = math.max(r, math.max(g, b));
      final l = .2126 * r + .7152 * g + .0722 * b;
      ok[k] = mx < .92 && l > .006 ? 1 : 0;
    }
  }
  const p = 6.0;
  // Shades-of-Gray.
  final sg = [0.0, 0.0, 0.0];
  var cnt = 0;
  for (var k = 0; k < gw * gh; k++) {
    if (ok[k] == 0) continue;
    for (var c = 0; c < 3; c++) {
      sg[c] += math.pow(lin[k * 3 + c], p);
    }
    cnt++;
  }
  if (cnt < 50) return const Illuminant(1, 1, 1, 0);
  final e1 = _norm([for (final v in sg) math.pow(v / cnt, 1 / p).toDouble()]);
  // Gray-Edge.
  final ge = [0.0, 0.0, 0.0];
  var ce = 0;
  for (var y = 0; y < gh - 1; y++) {
    for (var x = 0; x < gw - 1; x++) {
      final k = y * gw + x, kr = k + 1, kd = k + gw;
      if (ok[k] == 0 || ok[kr] == 0 || ok[kd] == 0) continue;
      for (var c = 0; c < 3; c++) {
        final dx = lin[kr * 3 + c] - lin[k * 3 + c], dy = lin[kd * 3 + c] - lin[k * 3 + c];
        ge[c] += math.pow(math.sqrt(dx * dx + dy * dy), p);
      }
      ce++;
    }
  }
  final e2 = ce > 50 ? _norm([for (final v in ge) math.pow(v / ce, 1 / p).toDouble()]) : e1;
  var e = _norm([e1[0] + e2[0], e1[1] + e2[1], e1[2] + e2[2]]);
  // Lọc lặp điểm gần xám: sau khi bù theo ước lượng hiện tại, điểm nào gần trung tính thì góp vào.
  var frac = 0.0;
  for (var it = 0; it < 4; it++) {
    final acc = [0.0, 0.0, 0.0];
    var used = 0;
    final tol = it == 0 ? 9.0 : 5.0;
    for (var k = 0; k < gw * gh; k++) {
      if (ok[k] == 0) continue;
      final r = lin[k * 3], g = lin[k * 3 + 1], b = lin[k * 3 + 2];
      final l = .2126 * r + .7152 * g + .0722 * b;
      if (l < .02) continue;
      if (_angle([r / e[0], g / e[1], b / e[2]], [1, 1, 1]) > tol) continue;
      acc[0] += r;
      acc[1] += g;
      acc[2] += b;
      used++;
    }
    frac = used / cnt;
    if (used < cnt * .01) break;
    e = _norm(acc);
  }
  // Độ tin cậy: có đủ điểm gần xám và ba cách ước lượng không cãi nhau.
  final agree = 1 - (_angle(e1, e2) / 12).clamp(0.0, 1.0);
  final conf = (math.min(1.0, frac / .08) * .7 + agree * .3).clamp(0.0, 1.0);
  return Illuminant(e[0], e[1], e[2], conf);
}

/// Mô tả ánh sáng cho người dùng.
LightReading describeLight(Illuminant e) {
  // Tỉ lệ lam/đỏ tuyến tính: ≈0.45 đèn sợi đốt 3000K, 1.0 ≈ 6500K, 1.3 ≈ 9000K.
  final ratio = e.b / math.max(e.r, 1e-4);
  final k = (6500 * math.pow(ratio, .75)).clamp(2500, 10000).round();
  final rounded = (k / 100).round() * 100;
  final desc = rounded < 4000
      ? 'ấm, đèn vàng'
      : rounded < 5200
          ? 'hơi ấm, nắng chiều'
          : rounded < 7000
              ? 'trung tính, nắng trưa'
              : 'lạnh, bóng râm';
  return LightReading(rounded, e.confidence, desc);
}

/// Thông số cân trắng cho màu ánh sáng [e]; [k] = sửa bao nhiêu phần.
Map<String, double> _balance(Illuminant e, double k) {
  final wb = neutralizeLinear(e.r, e.g, e.b);
  return {
    'temp': (wb['temp']! * k).clamp(-1900.0, 1900.0).roundToDouble(),
    'tint': (wb['tint']! * k).clamp(-70.0, 70.0).roundToDouble(),
  };
}

/// Riêng phần cân bằng trắng (nhiệt độ, tint).
/// Bộ nhận ánh sáng đã học ảnh nào vốn ấm (hoàng hôn, nến) nên sửa gần trọn phần lệch.
/// Đo theo công thức thì dè dặt hơn.
Map<String, double> autoWhiteBalance(Illuminant e) => _balance(e, e.look != null ? .96 : .88 * (.4 + .6 * e.confidence));

/// Sáng tối: phơi sáng và tương phản theo loại cảnh, rồi cứu vùng cháy / bết và đặt điểm đen trắng
/// theo biểu đồ của chính ảnh. [face] = độ sáng (0..1) của mặt người chính, nếu có.
Map<String, double> _autoLight(RgbaImage img, Illuminant e, {double? face}) {
  final s = _samples(img);
  final lums = s.map((p) => p.l).toList()..sort();
  final look = e.look;
  double ev, slope;
  if (look != null) {
    ev = (look.ev * .85).clamp(-1.3, 1.6);
    slope = look.contrast;
  } else {
    // Kéo trung vị về xám 18% một phần.
    final med = math.max(toLinear(_percentile(lums, .5)), 1e-4);
    ev = (math.log(.18 / med) / math.ln2 * .4).clamp(-.8, 1.0);
    slope = 1;
  }
  // Người là chủ thể: mặt đang tối thì sáng thêm, đang cháy thì hạ bớt.
  var lift = 0.0;
  if (face != null) {
    final f = toSrgb(toLinear(face) * math.pow(2, ev).toDouble());
    if (f < .46) {
      final need = math.log(toLinear(.46) / math.max(toLinear(f), .01)) / math.ln2;
      ev += math.min(.6, need * .55);
      lift = math.min(25, need * 22);
    } else if (f > .84) {
      ev -= math.min(.5, math.log(toLinear(f) / toLinear(.84)) / math.ln2);
    }
  }
  if (ev.abs() < .06) ev = 0;
  final gain = math.pow(2, ev).toDouble();
  final after = [for (final v in lums) math.min(1.0, toSrgb(toLinear(v) * gain))];
  double part(bool Function(double v) t) => after.where(t).length / after.length;
  // Vùng sáng gần cháy và vùng tối bết chiếm bao nhiêu ảnh.
  final hot = part((v) => v > .93), burnt = part((v) => v >= .995), dark = part((v) => v < .1);
  final double highlights = -(math.min(1.0, hot / .18) * 38 + math.min(1.0, burnt / .06) * 14 + math.max(0.0, ev) * 14);
  final double shadows = math.min(1.0, dark / .35) * 24 + lift;
  final hi = _percentile(after, .997), lo = _percentile(after, .003);
  final whites = ((.975 - hi) * 210).clamp(-12.0, 34.0), blacks = -((lo - .018) * 230).clamp(-8.0, 40.0);
  // Mở vùng tối và hạ vùng sáng làm ảnh nhạt đi: bù lại một chút tương phản.
  final flat = (highlights.abs() + shadows) * .1;
  final contrast = ((slope - 1) / .6 * 100 * .8 + flat).clamp(-22.0, 30.0);
  double r(double v) => v.abs() < 2 ? 0 : v.roundToDouble();
  return {
    'exposure': double.parse(ev.toStringAsFixed(2)),
    'contrast': r(contrast),
    'highlights': r(highlights.clamp(-60.0, 0.0)),
    'shadows': r(shadows.clamp(0.0, 45.0)),
    'whites': r(whites),
    'blacks': r(blacks),
  };
}

/// Màu nhạt thì tăng Vibrance (nhẹ tay với màu vốn đã đậm và da), gắt quá thì hạ.
double _autoVibrance(RgbaImage img, Illuminant e) {
  final look = e.look;
  if (look != null) {
    final d = (look.saturation - 1) * 100;
    final v = d > 0 ? d * 1.1 : d * .6;
    return v.abs() < 3 ? 0 : v.clamp(-18.0, 32.0).roundToDouble();
  }
  final s = _samples(img, 8000);
  final mean = s.fold<double>(0, (a, p) => a + p.sat) / s.length;
  return ((.3 - mean) * 60).clamp(-8.0, 14.0).roundToDouble();
}

/// "Tự động": đưa ảnh gốc về chuẩn, cân bằng trắng rồi phơi sáng, tương phản, vùng sáng tối.
/// [keep] 0..100: giữ lại bao nhiêu không khí ánh sáng gốc.
Map<String, double> autoNormalize(RgbaImage img, {double keep = 100, Illuminant? light, double? face}) {
  final e = light ?? estimateIlluminant(img);
  final k = e.look != null ? 1.1 - keep / 100 * .18 : (1 - keep / 100 * .35) * (.45 + .55 * e.confidence);
  return {..._balance(e, k), ..._autoLight(img, e, face: face), 'vibrance': _autoVibrance(img, e)};
}

/// "Tự động" của Cơ bản: ánh sáng và độ đậm màu, không đụng cân bằng trắng.
Map<String, double> autoBasic(RgbaImage img, {Illuminant? light, double? face}) {
  final e = light ?? estimateIlluminant(img);
  return {..._autoLight(img, e, face: face), 'vibrance': _autoVibrance(img, e)};
}
