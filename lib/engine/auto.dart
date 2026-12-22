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
  const Illuminant(this.r, this.g, this.b, this.confidence);
  final double r, g, b, confidence;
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

/// Ước lượng nhiệt độ màu (K) từ màu nguồn sáng.
LightReading readLight(RgbaImage img) {
  final e = estimateIlluminant(img);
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

/// "Tự động" của Chuẩn hóa: cân bằng trắng theo nguồn sáng ước lượng, phơi sáng và điểm trắng/đen.
/// [keep] 0..100: giữ lại bao nhiêu không khí ánh sáng gốc.
Map<String, double> autoNormalize(RgbaImage img, {double keep = 100}) {
  final ill = estimateIlluminant(img);
  final wb = neutralizeLinear(ill.r, ill.g, ill.b);
  // Ít tin cậy thì sửa ít; luôn để lại một phần không khí ánh sáng (hoàng hôn vẫn ấm).
  final strength = (1 - keep / 100 * .35) * (.45 + .55 * ill.confidence);
  final temp = (wb['temp']! * strength).clamp(-1400.0, 1400.0);
  final tint = (wb['tint']! * strength).clamp(-40.0, 40.0);

  final s = _samples(img);
  final lums = s.map((p) => p.l).toList()..sort();
  // Phơi sáng tính trên ánh sáng tuyến tính: kéo trung vị về xám 18% một phần, không làm cháy vùng sáng.
  final medLin = math.max(toLinear(_percentile(lums, .5)), 1e-4);
  var ev = (math.log(.18 / medLin) / math.ln2 * .5).clamp(-1.0, 1.2);
  final hiLin = toLinear(_percentile(lums, .995));
  if (hiLin > 0) ev = math.min(ev, math.log(.98 / hiLin) / math.ln2 + .4);
  final gain = math.pow(2, ev).toDouble();
  double after(double v) => toSrgb(toLinear(v) * gain);
  final hi = after(_percentile(lums, .995)), lo = after(_percentile(lums, .005));
  final whites = ((.97 - hi) * 120).clamp(-25.0, 25.0);
  final blacks = ((.025 - lo) * 160).clamp(-20.0, 20.0);
  final spread = after(_percentile(lums, .9)) - after(_percentile(lums, .1));
  final contrast = ((.55 - spread) * 25).clamp(-10.0, 12.0);

  return {
    'temp': temp.roundToDouble(),
    'tint': tint.roundToDouble(),
    'exposure': double.parse(ev.toStringAsFixed(2)),
    'contrast': contrast.roundToDouble(),
    'highlights': hi > .97 ? -10.0 : 0.0,
    'shadows': lo < .03 ? 6.0 : 0.0,
    'whites': whites.roundToDouble(),
    'blacks': blacks.roundToDouble(),
    'vibrance': 0.0,
  };
}

/// Nút "Tự động" chung: chỉ cân bằng trắng (nhiệt độ, tint), không đụng sáng tối hay da.
/// Ít tin cậy thì sửa ít, và luôn để lại một chút không khí ánh sáng (hoàng hôn vẫn ấm).
Map<String, double> autoWhiteBalance(RgbaImage img) {
  final ill = estimateIlluminant(img);
  final wb = neutralizeLinear(ill.r, ill.g, ill.b);
  final k = .88 * (.4 + .6 * ill.confidence);
  return {
    'temp': (wb['temp']! * k).clamp(-1600.0, 1600.0).roundToDouble(),
    'tint': (wb['tint']! * k).clamp(-45.0, 45.0).roundToDouble(),
  };
}

/// "Tự động" của Cơ bản: chỉ chỉnh ánh sáng, không đụng cân bằng trắng.
Map<String, double> autoBasic(RgbaImage img) {
  final n = autoNormalize(img);
  return {
    'exposure': n['exposure']! * .5,
    'contrast': n['contrast']!,
    'highlights': n['highlights']!,
    'shadows': n['shadows']!,
    'whites': n['whites']!,
    'blacks': n['blacks']!,
    'vibrance': 0.0,
  };
}
