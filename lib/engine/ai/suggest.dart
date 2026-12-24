import 'dart:math' as math;

import '../pipeline.dart';
import 'region.dart' show faceSize;
import 'vision.dart';

/// "Tự động" của Trang điểm và Dáng: đo người thật trong hình rồi mới chọn, dùng chung cho ảnh và video.

/// Màu giữa của vài mảng da quanh các điểm mốc, bỏ chỗ bóng loáng và chỗ tối.
(double, double, double) _tone(RgbaImage im, FaceInfo f, List<int> at, double rad) {
  final px = <(double, int)>[];
  final r = math.max(1, rad.round()), hop = math.max(1, r ~/ 4);
  for (final i in at) {
    final cx = (f.u(i) * im.width).round(), cy = (f.v(i) * im.height).round();
    for (var dy = -r; dy <= r; dy += hop) {
      for (var dx = -r; dx <= r; dx += hop) {
        final x = cx + dx, y = cy + dy;
        if (x < 0 || y < 0 || x >= im.width || y >= im.height) continue;
        final o = (y * im.width + x) * 4;
        px.add((.299 * im.pixels[o] + .587 * im.pixels[o + 1] + .114 * im.pixels[o + 2], o));
      }
    }
  }
  if (px.isEmpty) return (.6, .5, .4);
  px.sort((a, b) => a.$1.compareTo(b.$1));
  final mid = px.sublist(px.length ~/ 4, math.max(px.length ~/ 4 + 1, px.length * 3 ~/ 4));
  var a = 0.0, b = 0.0, c = 0.0;
  for (final (_, o) in mid) {
    a += im.pixels[o];
    b += im.pixels[o + 1];
    c += im.pixels[o + 2];
  }
  final k = 1 / (255 * mid.length);
  return (a * k, b * k, c * k);
}

double _light((double, double, double) c) => .299 * c.$1 + .587 * c.$2 + .114 * c.$3;

/// Trang điểm hợp với khuôn mặt [f]: màu theo độ sáng và sắc da, chân mày theo màu tóc, kiểu theo dáng mắt và dáng mặt.
/// Người để râu thì chỉ chỉnh chu nhẹ: da, mày, mắt.
Map<String, double> smartMakeup(RgbaImage im, FaceInfo f) {
  final w = im.width, h = im.height, fs = faceSize(f, w, h);
  double d(int a, int b) => math.sqrt(math.pow((f.u(a) - f.u(b)) * w, 2) + math.pow((f.v(a) - f.v(b)) * h, 2));
  final skin = _tone(im, f, const [50, 280, 205, 425, 151], fs * .035), l = _light(skin);
  final lip = _tone(im, f, const [17, 84, 314, 181, 405], fs * .012);
  final brow = _tone(im, f, const [105, 334, 52, 282], fs * .01);
  // Râu: cằm và viền hàm vừa tối vừa lấm tấm hơn hẳn má. Không chắc thì coi như không có.
  final chin = [for (final i in const [199, 200, 208, 428, 164, 170, 395]) _light(_tone(im, f, [i], fs * .022)) / math.max(.05, l)]..sort();
  final beard = chin[2] < .7 && _grain(im, f, const [199, 200, 208, 428, 170, 395, 32, 262], fs * .04, fs) > 1.6 * _grain(im, f, const [50, 280, 205, 425, 151], fs * .04, fs);
  // Ấm hay lạnh: da ngả vàng tới đâu so với độ sáng.
  final yellow = ((skin.$1 + skin.$2) / 2 - skin.$3) / math.max(.1, l);
  final hue = yellow > .47 ? 2 : (yellow > .34 ? 1 : 0), depth = l > .62 ? 0 : (l > .4 ? 1 : 2);
  // Hàng: da sáng, vừa, sậm. Cột: lạnh, trung tính, ấm.
  const lips = [
    [0xC45A6C, 0xD26A70, 0xD9806C],
    [0xB8505A, 0xC4625A, 0xC4625A],
    [0x8E2436, 0x9A3A4A, 0xA8473C],
  ];
  const cheeks = [
    [0xE6A0B4, 0xEC8E98, 0xEE9A80],
    [0xEC8E98, 0xE58C88, 0xEE9A80],
    [0xC86C6E, 0xD97A84, 0xD97A84],
  ];
  const lids = [
    [0xC08090, 0xB07C80, 0xC99A6A],
    [0xB07C80, 0xA8705E, 0xB07A5E],
    [0x7A6A78, 0x8A5A4A, 0x8A5A4A],
  ];
  double r(double v, double lo, double hi) => v.clamp(lo, hi).roundToDouble();
  double c(int v) => v.toDouble();

  // Mày: theo màu tóc, tóc nhuộm rực thì về nâu trung tính.
  var hair = f.hair ?? 0x3A2C26;
  final hr = hair >> 16, hg = hair >> 8 & 255, hb = hair & 255, hl = (.299 * hr + .587 * hg + .114 * hb) / 255;
  if (math.max(hr, math.max(hg, hb)) - math.min(hr, math.min(hg, hb)) > 90) {
    hair = 0x5A4034;
  } else if (hl < .24) {
    hair = 0x3A2C26;
  } else {
    int dim(int v) => (v * .72).round();
    hair = dim(hr) << 16 | dim(hg) << 8 | dim(hb);
  }
  final browGap = 1 - _light(brow) / math.max(.05, l);
  final browAmount = r(34 - browGap * 44, 8, 30);

  if (beard) {
    return {'makeup.base': 18, 'makeup.brow': math.min(18, browAmount), 'makeup.c_brow': c(hair), 'makeup.bright': 16};
  }

  final wide = math.max(1e-6, d(234, 454)), front = f.turn(w / h).abs() < .22;
  final round = front ? wide / math.max(1e-6, d(10, 152)) : .84;
  // Môi vốn đã đậm hay đã tô son: chỉ thêm rất nhẹ.
  final painted = ((lip.$1 - lip.$2) - (skin.$1 - skin.$2)) / math.max(.1, l);
  // Đuôi mắt thấp hơn khóe trong thì kẻ hếch lên một chút.
  final ux = (f.u(454) - f.u(234)) * w / fs, uy = (f.v(454) - f.v(234)) * h / fs;
  double drop(int out, int inn) => (-(f.u(out) - f.u(inn)) * w * uy + (f.v(out) - f.v(inn)) * h * ux) / fs;
  final down = (drop(33, 133) + drop(263, 362)) / 2 > .004;
  final open = (d(159, 145) + d(386, 374)) / math.max(1e-6, d(33, 133) + d(263, 362));
  final soft = l < .3 ? .8 : 1.0; // cảnh tối: tay nhẹ hơn
  return {
    'makeup.lip': r((depth == 2 ? 52 : 44) * soft - painted * 60, 16, 54), 'makeup.c_lip': c(lips[depth][hue]), 'makeup.s_lip': 2, //
    'makeup.blush': r(30 * soft, 10, 34), 'makeup.c_blush': c(cheeks[depth][hue]), 'makeup.s_blush': round > .88 ? 1 : 0,
    'makeup.eye': r(26 * soft, 10, 30), 'makeup.c_eye': c(lids[depth][hue]), 'makeup.s_eye': down ? 2 : 0,
    'makeup.liner': r(open < .24 ? 30 : 38, 20, 40), 'makeup.s_liner': down ? 1 : 0,
    'makeup.lash': r(open < .24 ? 38 : 30, 20, 40), 'makeup.s_lash': 0,
    'makeup.brow': browAmount, 'makeup.c_brow': c(hair),
    if (round > .9) 'makeup.contour': r(14 + (round - .9) * 120, 14, 26),
    'makeup.base': 14,
  };
}

/// Bề ngang phần thân ở độ cao [y] (0..1), theo phần của chiều ngang hình; null khi không đo được.
double? _bodyWidth(PoseInfo b, double x, double y) {
  final row = (y * b.mh).floor(), cx = (x * b.mw).floor();
  if (row < 0 || row >= b.mh || cx < 0 || cx >= b.mw || b.mask[row * b.mw + cx] < .5) return null;
  var l = cx, r = cx;
  while (l > 0 && b.mask[row * b.mw + l - 1] >= .5) {
    l--;
  }
  while (r < b.mw - 1 && b.mask[row * b.mw + r + 1] >= .5) {
    r++;
  }
  // Chạm mép hình: người bị cắt mất một bên.
  return l == 0 || r == b.mw - 1 ? null : (r - l + 1) / b.mw;
}

/// Nắn dáng nhẹ theo số đo của chính người đó: eo so với hông, vai; cổ ngắn; chân so với thân.
/// [legs]: có gợi ý kéo dài chân không (video thì không, vì kéo cả khung hình).
Map<String, double> smartBody(PoseInfo b, double aspect, {bool legs = true}) {
  double r(double v, double lo, double hi) => v.clamp(lo, hi).roundToDouble();
  final sx = (b.u(11) + b.u(12)) / 2, sy = (b.v(11) + b.v(12)) / 2, hx = (b.u(23) + b.u(24)) / 2, hy = (b.v(23) + b.v(24)) / 2;
  final torso = hy - sy, sw = (b.u(11) - b.u(12)).abs() * aspect;
  final ear = (b.v(7) + b.v(8)) / 2, size = math.max(sw, torso * .62);
  final out = <String, double>{};
  // Cổ ngắn, vai dày.
  final neck = (sy - ear) / math.max(1e-6, size);
  if (neck < .62) out['shape.trap'] = r((.62 - neck) * 110, 6, 26);
  final hipsSeen = b.vis(23) > .5 && b.vis(24) > .5 && hy < .98;
  if (torso <= .04 || !hipsSeen) return out..['shape.slim'] = 8;
  final front = sw / torso > .5; // đứng nghiêng thì số đo ngang không nói lên gì
  double at(double k) => sx + (hx - sx) * k;
  // Tay buông sát người thì đo cả tay: chỉ tin khi khuỷu và cổ tay ở xa eo.
  bool clear(double y) => [13, 14, 15, 16].every((i) => (b.v(i) - y).abs() > torso * .16 || (b.u(i) - sx).abs() * aspect > sw * 1.05);
  final wy = sy + torso * .65, py = hy + torso * .08;
  final waist = front && clear(wy) ? _bodyWidth(b, at(.65), wy) : null, hip = front && clear(py) ? _bodyWidth(b, at(1), py) : null;
  if (waist != null && hip != null && hip > 0) {
    out['shape.waist'] = r(14 + (waist / hip - .8) * 110, 6, 30);
    out['shape.slim'] = r(8 + (waist * aspect / torso - .6) * 50, 3, 18);
    if (hip * aspect / math.max(1e-6, sw) < 1) out['shape.hips'] = r((1 - hip * aspect / math.max(1e-6, sw)) * 60, 0, 12);
  } else {
    out['shape.slim'] = 10;
    out['shape.waist'] = 14;
  }
  if ((out['shape.slim'] ?? 0) > 10) out['shape.arms'] = r(out['shape.slim']!, 6, 16);
  final foot = math.max(b.v(27), b.v(28));
  if (legs && b.vis(27) > .5 && b.vis(28) > .5 && foot < .99) {
    final k = (foot - hy) / torso;
    // Ngồi thì đừng kéo.
    if (k > 1.2) out['shape.legs'] = r(10 + (1.75 - k) * 50, 0, 28);
  }
  return out..removeWhere((_, v) => v == 0);
}

/// Độ lấm tấm của da quanh các điểm mốc: chênh lệch giữa các điểm sát nhau so với độ sáng ở đó.
double _grain(RgbaImage im, FaceInfo f, List<int> at, double rad, double fs) {
  final r = math.max(3, rad.round()), hop = math.max(1, (fs / 90).round());
  double y(int px, int py) {
    final o = (py * im.width + px) * 4;
    return .299 * im.pixels[o] + .587 * im.pixels[o + 1] + .114 * im.pixels[o + 2];
  }

  final all = <double>[];
  for (final i in at) {
    final cx = (f.u(i) * im.width).round(), cy = (f.v(i) * im.height).round();
    if (cx < r + hop || cy < r + hop || cx >= im.width - r - hop || cy >= im.height - r - hop) continue;
    var s = 0.0, m = 0.0;
    for (var dy = -r; dy <= r; dy += hop) {
      for (var dx = -r; dx <= r; dx += hop) {
        final a = y(cx + dx, cy + dy);
        s += (4 * a - y(cx + dx - hop, cy + dy) - y(cx + dx + hop, cy + dy) - y(cx + dx, cy + dy - hop) - y(cx + dx, cy + dy + hop)).abs();
        m += a;
      }
    }
    all.add(s / math.max(1, m) / 4);
  }
  all.sort();
  return all.isEmpty ? 0 : all[all.length ~/ 2];
}
