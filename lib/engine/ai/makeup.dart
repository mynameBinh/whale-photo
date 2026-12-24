import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'people.dart';
import 'raster.dart';
import 'region.dart';
import 'spatial.dart';
import 'vision.dart';

/// Trang điểm từng phần theo điểm mốc khuôn mặt, và nét cọ người dùng tự vẽ.
/// Màu luôn được pha theo độ sáng của da tại chỗ nên nếp môi, lỗ chân lông, bóng đổ vẫn còn.

/// Một phần trang điểm: màu mặc định và các kiểu.
class MakeupPart {
  const MakeupPart(this.id, this.color, {this.styles = const []});
  final String id;
  final int color;
  final List<String> styles;
}

const makeupPartList = [
  MakeupPart('lip', 0xB8505A, styles: ['Lì', 'Bóng', 'Lòng môi']),
  MakeupPart('blush', 0xE58C88, styles: ['Má tròn', 'Xếch', 'Ngang mũi']),
  MakeupPart('eye', 0xA8705E, styles: ['Phủ mí', 'Khói', 'Đuôi mắt']),
  MakeupPart('liner', 0x1C1614, styles: ['Mảnh', 'Mắt mèo', 'Đậm']),
  MakeupPart('lash', 0x1A1412, styles: ['Tự nhiên', 'Cong dài', 'Cả mi dưới']),
  MakeupPart('brow', 0x5A4034),
  MakeupPart('lens', 0x7A5A3C),
  MakeupPart('contour', 0x8A5F4A),
  MakeupPart('glow', 0xFFE9D2),
  MakeupPart('base', 0xE8C3A6),
  MakeupPart('bright', 0xFFFFFF),
  MakeupPart('teeth', 0xFFFFFF),
];

MakeupPart makeupPart(String id) => makeupPartList.firstWhere((p) => p.id == id);

/// Màu đang chọn của một phần (0xRRGGBB). Bản cũ lưu số thứ tự màu 0..4.
int makeupColor(ParamMap p, String id) {
  final v = p['makeup.c_$id'];
  if (v == null) return makeupPart(id).color;
  if (v < 5) return const [0xA8453A, 0xB8676B, 0xD98A6C, 0x7E2D3C, 0xC79C86][v.round().clamp(0, 4)];
  return v.round() & 0xFFFFFF;
}

/// Có ai trong ảnh đang được trang điểm không.
bool makeupOn(ParamMap p) => anyParam(p, 'makeup', (id, v) => v > 0 && makeupPartList.any((m) => m.id == id));

/// Một nét cọ. Tọa độ 0..1 theo hai cạnh ảnh gốc, cỡ cọ theo phần của cạnh dài.
class PaintStroke {
  PaintStroke({required this.kind, required this.color, required this.size, required this.opacity, List<double>? pts}) : pts = pts ?? [];

  /// 0 = phấn (tan mềm), 1 = son (đều, gọn), 2 = kẻ (nét sắc), 3 = tẩy.
  final int kind;
  final int color;
  final double size, opacity;

  /// u0, v0, u1, v1, …
  final List<double> pts;

  static const eraser = 3;
  double get soft => const [1.0, .4, .22, .5][kind];

  Map<String, Object> toJson() => {'k': kind, 'c': color, 's': size, 'o': opacity, 'p': [for (final v in pts) double.parse(v.toStringAsFixed(5))]};
  static PaintStroke fromJson(Map j) => PaintStroke(
        kind: (j['k'] as num).round().clamp(0, 3),
        color: (j['c'] as num).round(),
        size: (j['s'] as num).toDouble(),
        opacity: (j['o'] as num).toDouble(),
        pts: [for (final v in j['p'] as List) (v as num).toDouble()],
      );

  /// Độ phủ của nét trong khung [r] của ảnh [w]×[h]; null nếu nét không chạm khung.
  Float32List? mask(Region r, int w, int h) {
    final rad = math.max(.7, size * math.max(w, h) / 2);
    final xs = <double>[], ys = <double>[];
    for (var i = 0; i + 1 < pts.length; i += 2) {
      xs.add(pts[i] * w - r.x0);
      ys.add(pts[i + 1] * h - r.y0);
    }
    if (xs.isEmpty || xs.reduce(math.max) < -rad || ys.reduce(math.max) < -rad || xs.reduce(math.min) > r.w + rad || ys.reduce(math.min) > r.h + rad) return null;
    final m = Float32List(r.n);
    strokePath(m, r.w, r.h, xs, ys, List.filled(xs.length, rad), soft: soft);
    return m;
  }

  Region? bounds(int w, int h) {
    final rad = size * math.max(w, h) / 2 + 2;
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (var i = 0; i + 1 < pts.length; i += 2) {
      x0 = math.min(x0, pts[i] * w);
      x1 = math.max(x1, pts[i] * w);
      y0 = math.min(y0, pts[i + 1] * h);
      y1 = math.max(y1, pts[i + 1] * h);
    }
    return x1 < x0 ? null : Region.box(x0 - rad, y0 - rad, x1 + rad, y1 + rad, w, h);
  }
}

/// Vẽ các nét cọ lên ảnh. Nét tẩy chỉ xóa những nét vẽ trước nó.
void applyPaint(Planes im, List<PaintStroke> strokes) {
  for (var i = 0; i < strokes.length; i++) {
    final s = strokes[i];
    if (s.kind == PaintStroke.eraser) continue;
    final reg = s.bounds(im.w, im.h);
    if (reg == null) continue;
    final m = s.mask(reg, im.w, im.h);
    if (m == null) continue;
    for (final e in strokes.skip(i + 1).where((e) => e.kind == PaintStroke.eraser)) {
      final k = e.mask(reg, im.w, im.h);
      if (k == null) continue;
      for (var j = 0; j < m.length; j++) {
        m[j] *= 1 - k[j];
      }
    }
    final ch = [for (final c in im.ch) reg.crop(c, im.w)];
    final col = _rgb(s.color);
    if (s.kind == 0) {
      _pigment(ch, m, col, s.opacity * .85, keep: 1);
    } else if (s.kind == 1) {
      _pigment(ch, m, col, s.opacity, keep: .8);
    } else {
      _pigment(ch, m, col, s.opacity, keep: .25);
    }
    for (var c = 0; c < 3; c++) {
      reg.put(im.ch[c], im.w, ch[c]);
    }
  }
}

List<double> _rgb(int c) => [((c >> 16) & 255) / 255, ((c >> 8) & 255) / 255, (c & 255) / 255];
double _lum(List<double> c) => .299 * c[0] + .587 * c[1] + .114 * c[2];

/// Phủ màu [col] theo mặt nạ [m]. [keep]: 1 = giữ trọn sáng tối của da (như phấn), 0 = phủ kín (như mực kẻ).
/// [light] < 1 kéo màu về độ sáng của cảnh, để son phấn không sáng rực trong ảnh tối.
void _pigment(List<Float32List> ch, Float32List m, List<double> col, double amount, {double keep = 1, double light = .5}) {
  final n = m.length;
  // Độ sáng chung của vùng được phủ.
  var sum = 0.0, wt = 0.0;
  for (var i = 0; i < n; i++) {
    if (m[i] <= 0) continue;
    sum += (.299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i]) * m[i];
    wt += m[i];
  }
  if (wt <= 0) return;
  final base = math.max(.04, sum / wt), tone = math.max(.04, _lum(col));
  // Màu nhạt hơn da thì sáng lên có chừng; màu đậm hơn thì tối xuống theo da.
  final gain = math.pow(base / tone, light * (tone > base ? 1 : .45)).toDouble();
  for (var i = 0; i < n; i++) {
    final a = m[i] * amount;
    if (a <= 0) continue;
    final y = .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
    final shade = math.pow((y / base).clamp(.12, 2.4), keep).toDouble() * gain;
    for (var c = 0; c < 3; c++) {
      ch[c][i] += ((col[c] * shade).clamp(0.0, 1.0) - ch[c][i]) * a;
    }
  }
}

double _p(ParamMap m, String k, [double d = 0]) => m[k] ?? d;

/// Trang điểm một khuôn mặt. Nét tẩy trong [strokes] gỡ cả phần trang điểm tự đặt ở đó.
void applyMakeup(Planes im, FaceInfo f, ParamMap p, {List<PaintStroke> strokes = const []}) {
  if (!makeupOn(p)) return;
  final W = im.w, H = im.h, fs = faceSize(f, W, H);
  if (fs < 24) return;
  final reg = Region.of(f, faceOval, W, H, fs * .2);
  if (reg == null) return;
  final w = reg.w, h = reg.h, n = reg.n;
  final ch = [for (final c in im.ch) reg.crop(c, W)];
  final first = [for (final c in ch) Float32List.fromList(c)];
  double x(int i) => f.u(i) * W - reg.x0;
  double y(int i) => f.v(i) * H - reg.y0;
  double amt(String id) => _p(p, 'makeup.$id') / 100;
  int style(String id) => _p(p, 'makeup.s_$id').round();
  // Đèn vàng hay ánh xanh nhuộm cả khuôn mặt thì son phấn cũng phải ngả theo, nếu không son đỏ sẽ thành tím.
  final tint = () {
    final s = [0.0, 0.0, 0.0], r = math.max(1, (fs * .03).round());
    for (final i in const [50, 280, 205, 425]) {
      final cx = x(i).round(), cy = y(i).round();
      for (var yy = math.max(0, cy - r); yy <= math.min(h - 1, cy + r); yy++) {
        for (var xx = math.max(0, cx - r); xx <= math.min(w - 1, cx + r); xx++) {
          for (var c = 0; c < 3; c++) {
            s[c] += ch[c][yy * w + xx];
          }
        }
      }
    }
    double off(double v, double lo, double hi) => math.pow(v < lo ? v / lo : (v > hi ? v / hi : 1), .85).clamp(.35, 1.5).toDouble();
    final red = math.max(1e-6, s[0]);
    return [1.0, off(s[1] / red, .64, .92), off(s[2] / red, .5, .9)];
  }();
  List<double> col(String id) => switch (_rgb(makeupColor(p, id))) { final v => [for (var c = 0; c < 3; c++) math.min(1, v[c] * tint[c])] };
  Float32List mask() => Float32List(n);
  void fill(Float32List m, List<int> idx, [double v = 1]) => fillFace(m, reg, f, idx, W, H, value: v);

  // Da: hình mặt trừ mắt, mày, môi.
  Float32List? skinM;
  Float32List skin() {
    if (skinM != null) return skinM!;
    final m = mask();
    fill(m, faceOval);
    for (final part in [eyeLeft, eyeRight, lipsOuter]) {
      fill(m, part, 0);
    }
    return skinM = gaussBlur(m, w, h, fs * .018);
  }

  /// Vệt phấn mềm qua các điểm mốc.
  Float32List puff(List<List<int>> paths, double rad, {double sigma = .035}) {
    final m = mask();
    for (final path in paths) {
      strokePath(m, w, h, [for (final i in path) x(i)], [for (final i in path) y(i)], List.filled(path.length, fs * rad), soft: 1);
    }
    final s = gaussBlur(m, w, h, fs * sigma), sk = skin();
    final top = math.max(.05, s.reduce(math.max)); // làm mềm xong vẫn đậm đúng mức ở giữa
    for (var i = 0; i < n; i++) {
      s[i] = s[i] / top * sk[i];
    }
    return s;
  }

  // ── Nền ──
  if (amt('base') > 0) {
    final sk = Float32List.fromList(skin());
    final yy = Float32List(n);
    for (var i = 0; i < n; i++) {
      yy[i] = .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
    }
    // Phấn ăn mất bóng dầu trước khi lên màu.
    final wide = gaussBlur(yy, w, h, fs * .07);
    final a = amt('base');
    for (var i = 0; i < n; i++) {
      final over = yy[i] - wide[i] - .02;
      if (over <= 0) continue;
      final k = 1 - over * .6 * a * sk[i] / math.max(.05, yy[i]);
      for (final c in ch) {
        c[i] *= k;
      }
    }
    _pigment(ch, sk, col('base'), a * .34, light: .72);
  }
  if (amt('contour') > 0) {
    final m = puff(const [[177, 147, 187], [401, 376, 411], [172, 136, 150], [397, 365, 379]], .05);
    final nose = puff(const [[193, 236, 198], [417, 456, 420]], .017, sigma: .012);
    for (var i = 0; i < n; i++) {
      m[i] = math.min(1, m[i] + nose[i] * .8);
    }
    // Tạo khối là bóng đổ: nhân tối theo màu da sẵn có, không thay màu da.
    final c = col('contour'), top = math.max(.05, c.reduce(math.max)), a = amt('contour') * .5;
    for (var k = 0; k < 3; k++) {
      final f = .35 + .45 * c[k] / top;
      for (var i = 0; i < n; i++) {
        ch[k][i] *= 1 - (1 - f) * m[i] * a;
      }
    }
  }
  if (amt('blush') > 0) {
    final m = switch (style('blush')) {
      1 => puff(const [[205, 50, 116, 227], [425, 280, 345, 447]], .075),
      2 => puff(const [[117, 118, 196, 419, 347, 346]], .06),
      _ => puff(const [[205, 50], [425, 280]], .11),
    };
    _pigment(ch, m, col('blush'), amt('blush') * .85, light: .7);
  }
  if (amt('glow') > 0) {
    final m = puff(const [[117, 111, 143], [346, 340, 372], [6, 195, 4], [199]], .024, sigma: .018);
    final lipTop = puff(const [[37, 164, 267]], .012, sigma: .01);
    final c = col('glow'), a = amt('glow') * .5;
    for (var i = 0; i < n; i++) {
      final v = math.min(1.0, m[i] + lipTop[i] * .6) * a;
      if (v <= 0) continue;
      for (var k = 0; k < 3; k++) {
        ch[k][i] += (1 - ch[k][i]) * v * c[k] * (.35 + ch[k][i] * .65);
      }
    }
  }

  // ── Mắt ──
  final lids = [(lidUpperRight, lidLowerRight, const [46, 53, 52, 65, 55]), (lidUpperLeft, lidLowerLeft, const [276, 283, 282, 295, 285])];
  if (amt('eye') > 0) {
    final m = mask(), deep = mask();
    final st = style('eye');
    for (final (up, low, brow) in lids) {
      final (lx, ly) = resamplePath([for (final i in up) x(i)], [for (final i in up) y(i)], 9);
      final (bx, by) = resamplePath([for (final i in brow) x(i)], [for (final i in brow) y(i)], 9);
      // Chồng các dải từ mí lên phía mày: đậm ở chân mi, tan dần lên trên.
      for (var k = 1; k <= 6; k++) {
        final t = k / 6 * (st == 1 ? .66 : .56);
        final one = mask();
        final qx = <double>[...lx], qy = <double>[...ly];
        for (var i = 8; i >= 0; i--) {
          // Đuôi mắt kéo ra ngoài một chút.
          final out = i == 0 ? .16 : 0.0;
          qx.add(lx[i] + (bx[i] - lx[i]) * t + (lx[0] - lx[8]) * out);
          qy.add(ly[i] + (by[i] - ly[i]) * t);
        }
        fillPolygon(one, w, h, qx, qy);
        for (var i = 0; i < n; i++) {
          m[i] += one[i] / 6;
        }
      }
      if (st == 1 || st == 2) {
        // Khói: thêm vệt sẫm sát mi trên và dưới. Đuôi mắt: chỉ góc ngoài.
        final pts = st == 1 ? up : up.sublist(0, 4);
        strokePath(deep, w, h, [for (final i in pts) x(i)], [for (final i in pts) y(i)], List.filled(pts.length, fs * .03), soft: 1);
        final lo = st == 1 ? low : low.sublist(0, 4);
        strokePath(deep, w, h, [for (final i in lo) x(i)], [for (final i in lo) y(i) + fs * .008], List.filled(lo.length, fs * .02), soft: 1, value: .8);
      }
    }
    final ms = gaussBlur(m, w, h, fs * .014), ds = gaussBlur(deep, w, h, fs * .008);
    final eyes = mask();
    fill(eyes, eyeLeft);
    fill(eyes, eyeRight);
    final open = gaussBlur(eyes, w, h, math.max(.5, fs * .003));
    for (var i = 0; i < n; i++) {
      ms[i] = (st == 2 ? ms[i] * .55 : ms[i]) * (1 - open[i]);
      ds[i] *= 1 - open[i];
    }
    final c = col('eye');
    _pigment(ch, ms, c, math.min(1, amt('eye') * 1.1), light: .3);
    if (st != 0) _pigment(ch, ds, [for (final v in c) v * .42], amt('eye') * .75, light: .3);
  }
  if (amt('bright') > 0) {
    final eyes = mask();
    fill(eyes, eyeLeft);
    fill(eyes, eyeRight);
    final m = gaussBlur(eyes, w, h, math.max(.5, fs * .004));
    final a = amt('bright');
    for (var i = 0; i < n; i++) {
      final v = m[i] * a;
      if (v <= .01) continue;
      final l = .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
      // Lòng trắng: sáng và bớt đỏ. Tròng đen: đậm và trong hơn.
      final white = smoothstep(.28, .5, l);
      for (final c in ch) {
        final t = c[i] + (l - c[i]) * .45 * white;
        c[i] += ((t + (1 - t) * .24 * white - t * .1 * (1 - white)) - c[i]) * v;
      }
    }
  }
  if (amt('lens') > 0 && f.pts.length >= 478 * 2) {
    final c = col('lens'), tone = math.max(.05, _lum(c)), a = amt('lens');
    for (final (mid, eye) in [(468, eyeRight), (473, eyeLeft)]) {
      final cx = x(mid), cy = y(mid);
      var rad = 0.0;
      for (var k = 1; k <= 4; k++) {
        rad += math.sqrt(math.pow(x(mid + k) - cx, 2) + math.pow(y(mid + k) - cy, 2)) / 4;
      }
      if (rad < 1.5) continue;
      final open = mask();
      fill(open, eye);
      final m = gaussBlur(open, w, h, math.max(.5, rad * .06));
      for (var yy = math.max(0, (cy - rad).floor()); yy <= math.min(h - 1, (cy + rad).ceil()); yy++) {
        for (var xx = math.max(0, (cx - rad).floor()); xx <= math.min(w - 1, (cx + rad).ceil()); xx++) {
          final i = yy * w + xx, d = math.sqrt(math.pow(xx + .5 - cx, 2) + math.pow(yy + .5 - cy, 2)) / rad;
          // Vành màu: chừa đồng tử, viền ngoài đậm.
          final v = m[i] * smoothstep(.28, .5, d) * (1 - smoothstep(.9, 1.02, d)) * a;
          if (v <= .01) continue;
          final l = .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
          if (l > .78) continue; // đốm sáng phản chiếu
          final ray = 1 + .12 * math.sin(math.atan2(yy - cy, xx - cx) * 26);
          final want = (l * .75 + tone * .3) * ray * (1 - .55 * smoothstep(.78, .98, d));
          for (var k = 0; k < 3; k++) {
            ch[k][i] += ((c[k] / tone * want).clamp(0.0, 1.0) - ch[k][i]) * v * .85;
          }
        }
      }
    }
  }
  if (amt('brow') > 0) {
    final m = mask();
    fill(m, browLeft);
    fill(m, browRight);
    final ms = gaussBlur(m, w, h, math.max(.8, fs * .009));
    _pigment(ch, ms, col('brow'), amt('brow') * .8, light: .3);
  }

  // ── Răng, môi ──
  if (amt('teeth') > 0) {
    final m = mask();
    fill(m, lipsInner);
    final ms = gaussBlur(m, w, h, math.max(.5, fs * .003)), a = amt('teeth');
    double lum(int i) => .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
    // Răng là phần sáng nhất trong miệng và ít đỏ; hốc miệng tối, lưỡi và lợi đỏ thì chừa ra.
    final lit = [for (var i = 0; i < n; i++) if (ms[i] > .5) lum(i)]..sort();
    final peak = lit.isEmpty ? 1.0 : lit[(lit.length * .92).floor().clamp(0, lit.length - 1)];
    final tooth = mask();
    for (var i = 0; i < n; i++) {
      if (ms[i] > .01) tooth[i] = smoothstep(.5, .78, lum(i) / math.max(.2, peak)) * (1 - smoothstep(.1, .22, ch[0][i] - ch[1][i]));
    }
    final whole = gaussBlur(tooth, w, h, math.max(.7, fs * .006));
    for (var i = 0; i < n; i++) {
      final v = ms[i] * a * smoothstep(.3, .75, whole[i]);
      if (v <= .01) continue;
      final l = lum(i);
      final up = l + (1 - l) * .3;
      for (var k = 0; k < 3; k++) {
        ch[k][i] += (l + (ch[k][i] - l) * .25 + up - l - ch[k][i]) * v;
      }
    }
  }
  if (amt('lip') > 0) {
    final m = mask();
    fill(m, lipsOuter);
    fill(m, lipsInner, 0);
    final ms = gaussBlur(m, w, h, math.max(.6, fs * .006));
    final st = style('lip'), a = amt('lip');
    if (st == 2) {
      // Lòng môi: đậm ở giữa, tan dần ra viền.
      final mid = mask();
      final loop = [...lipsInner, lipsInner.first];
      strokePath(mid, w, h, [for (final i in loop) x(i)], [for (final i in loop) y(i)], List.filled(loop.length, fs * .055), soft: 1);
      for (var i = 0; i < n; i++) {
        ms[i] *= .22 + .78 * math.min(1, mid[i] * 1.3);
      }
    }
    final yy = Float32List(n);
    for (var i = 0; i < n; i++) {
      yy[i] = .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
    }
    final yb = gaussBlur(yy, w, h, fs * .012);
    if (st == 0) {
      // Lì: dẹp bớt đốm bóng có sẵn trên môi.
      for (var i = 0; i < n; i++) {
        final over = yy[i] - yb[i];
        if (over <= 0 || ms[i] <= 0) continue;
        for (final c in ch) {
          c[i] -= over * .55 * ms[i] * a;
        }
      }
    }
    _pigment(ch, ms, col('lip'), a * .88, keep: .85, light: .5);
    if (st == 1) {
      // Bóng: đốm sáng sẵn có rực hơn, thêm vệt sáng mềm giữa môi dưới.
      final shine = mask();
      strokePath(shine, w, h, [for (final i in const [181, 17, 405]) x(i) * .55 + x(const {181: 178, 17: 14, 405: 402}[i]!) * .45], [for (final i in const [181, 17, 405]) y(i) * .55 + y(const {181: 178, 17: 14, 405: 402}[i]!) * .45], [fs * .004, fs * .013, fs * .004], soft: 1);
      final sh = gaussBlur(shine, w, h, fs * .006);
      for (var i = 0; i < n; i++) {
        final v = ms[i] * a;
        if (v <= 0) continue;
        final add = (math.max(0.0, yy[i] - yb[i]) * 2.6 + sh[i] * .3) * v;
        for (final c in ch) {
          c[i] = math.min(1, c[i] + add * (1 - c[i] * .5));
        }
      }
    }
  }

  // ── Kẻ mắt, mi: nét mảnh, vẽ sau cùng ──
  final eyeW = math.sqrt(math.pow(x(33) - x(133), 2) + math.pow(y(33) - y(133), 2));
  if (amt('liner') > 0) {
    final m = mask();
    final st = style('liner');
    final thick = fs * (st == 2 ? .0125 : (st == 1 ? .0095 : .0065));
    for (final (up, low, _) in lids) {
      final (xs, ys) = resamplePath([for (final i in up) x(i)], [for (final i in up) y(i)], 18);
      final rs = [for (var i = 0; i < 18; i++) math.max(.35, thick * (1 - .72 * i / 17) * .5 + .1)];
      // Nhích lên theo bề dày để không lấn vào lòng mắt.
      strokePath(m, w, h, xs, [for (var i = 0; i < 18; i++) ys[i] - rs[i] * .7], rs);
      if (st == 1) {
        // Đuôi mèo: nối tiếp đường mí dưới, hếch nhẹ lên, nhọn dần.
        final dx = x(up.first) - x(up.last), dy = y(up.first) - y(up.last), len = math.max(1e-6, math.sqrt(dx * dx + dy * dy));
        final ux = dx / len, uy = dy / len, nx = -ux > 0 ? -uy : uy, ny = -ux.abs();
        final wx = <double>[], wy = <double>[];
        for (var k = 0; k <= 5; k++) {
          final t = k / 5, up = eyeW * .17 * t * (.6 + .4 * t);
          wx.add(xs.first + ux * eyeW * .3 * t + nx * up);
          wy.add(ys.first - rs.first * .7 + uy * eyeW * .3 * t + ny * up);
        }
        strokePath(m, w, h, wx, wy, [for (var k = 0; k <= 5; k++) math.max(.25, rs.first * (1.15 - k / 5))]);
      }
      if (st == 2) {
        final lo = low.sublist(0, 6);
        final (ax, ay) = resamplePath([for (final i in lo) x(i)], [for (final i in lo) y(i)], 12);
        strokePath(m, w, h, ax, [for (final v in ay) v + thick * .2], [for (var i = 0; i < 12; i++) math.max(.3, thick * .32 * (1 - i / 14))], value: .8);
      }
    }
    _pigment(ch, m, col('liner'), math.min(1, amt('liner') * 1.05), keep: .15, light: .15);
  }
  if (amt('lash') > 0) {
    final m = mask();
    final st = style('lash');
    final long = eyeW * (st == 1 ? .3 : .22);
    void lashes(List<int> lid, double dir, double len, int count) {
      final (xs, ys) = resamplePath([for (final i in lid) x(i)], [for (final i in lid) y(i)], count);
      final dx = x(lid.first) - x(lid.last), dy = y(lid.first) - y(lid.last), l0 = math.max(1e-6, math.sqrt(dx * dx + dy * dy));
      final ux = dx / l0, uy = dy / l0;
      // Vuông góc với trục mắt, hướng lên trên ảnh.
      var nx = uy, ny = -ux;
      if (ny > 0) {
        nx = -nx;
        ny = -ny;
      }
      for (var i = 0; i < count - 1; i++) {
        final t = i / (count - 1); // 0 = đuôi mắt, 1 = khóe trong
        final size = len * (.45 + .55 * math.sin((1 - t) * math.pi * .62 + .5).abs()) * (i.isOdd ? .82 : 1);
        final lean = .95 - 1.25 * t; // đuôi mắt xòe ra ngoài, khóe trong hơi chụm vào
        final hx = <double>[], hy = <double>[];
        for (var k = 0; k <= 4; k++) {
          final q = k / 4;
          hx.add(xs[i] + (ux * lean * q * (.55 + .45 * q) + nx * dir * q * (1 - .2 * q)) * size);
          hy.add(ys[i] + (uy * lean * q * (.55 + .45 * q) + ny * dir * q * (1 - .2 * q)) * size);
        }
        final r = math.max(.32, fs * .0028);
        strokePath(m, w, h, hx, hy, [for (var k = 0; k <= 4; k++) math.max(.2, r * (1 - k / 5.2))]);
      }
    }

    for (final (up, low, _) in lids) {
      lashes(up, 1, long, st == 1 ? 24 : 20);
      if (st == 2) lashes(low, -1, long * .45, 14);
    }
    _pigment(ch, m, col('lash'), amt('lash') * .92, keep: .2, light: .15);
  }

  // Chỗ người dùng tẩy: trả về như trước khi trang điểm.
  for (final s in strokes) {
    if (s.kind != PaintStroke.eraser) continue;
    final m = s.mask(reg, W, H);
    if (m == null) continue;
    for (var c = 0; c < 3; c++) {
      for (var i = 0; i < n; i++) {
        if (m[i] > 0) ch[c][i] += (first[c][i] - ch[c][i]) * m[i];
      }
    }
  }
  // Tóc rủ, bàn tay, đồ vật che mặt thì giữ nguyên màu của chúng.
  if (f.cover case final cover?) {
    for (var yy = 0, i = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++, i++) {
        if (ch[0][i] == first[0][i] && ch[1][i] == first[1][i] && ch[2][i] == first[2][i]) continue;
        final k = 1 - cover.at((xx + reg.x0 + .5) / W, (yy + reg.y0 + .5) / H);
        if (k <= 0) continue;
        for (var c = 0; c < 3; c++) {
          ch[c][i] += (first[c][i] - ch[c][i]) * k;
        }
      }
    }
  }
  for (var c = 0; c < 3; c++) {
    reg.put(im.ch[c], W, ch[c]);
  }
}

