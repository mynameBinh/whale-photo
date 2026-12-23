import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'raster.dart';
import 'region.dart';
import 'spatial.dart';
import 'vision.dart';

/// Chấm khuyết điểm: mỗi đốm là một vòng tròn được thay bằng miếng da lành gần đó.
/// Miếng da giữ nguyên lỗ chân lông, còn màu và độ sáng nối liền với da quanh đốm nên không để lại vết.
class HealSpot {
  const HealSpot(this.u, this.v, this.r, this.du, this.dv, {this.kind = 0});

  /// Tâm (0..1 theo hai cạnh ảnh), bán kính và độ lệch tới miếng da lành (theo phần của cạnh dài).
  final double u, v, r, du, dv;

  /// 0 = tự chấm, 1 = mụn / thâm app tìm thấy, 2 = nốt ruồi / tàn nhang app tìm thấy.
  final int kind;

  List<double> toJson() => [u, v, r, du, dv, kind.toDouble()];
  static HealSpot fromJson(List l) {
    double n(int i) => (l[i] as num).toDouble();
    return HealSpot(n(0), n(1), n(2), n(3), n(4), kind: n(5).round());
  }
}

/// Đốm app tìm thấy, chưa chọn miếng da thay.
typedef Spot = ({double u, double v, double r, bool mole, double score});

void applyHeals(Planes im, Iterable<HealSpot> spots) {
  for (final s in spots) {
    healAt(im, s);
  }
}

const _ring = 36;

void healAt(Planes im, HealSpot s) {
  final side = math.max(im.w, im.h);
  final cx = s.u * im.w - .5, cy = s.v * im.h - .5, r = math.max(1.2, s.r * side);
  final ox = s.du * side, oy = s.dv * side, copy = ox != 0 || oy != 0;
  // Hai vòng quanh đốm: chênh lệch màu ở đây được nối vào trong bằng nội suy.
  final far = r * 1.22;
  final px = Float64List(_ring), py = Float64List(_ring);
  final dc = [Float64List(_ring), Float64List(_ring), Float64List(_ring)];
  final soft = math.max(.6, r * .1);
  for (var k = 0; k < _ring; k++) {
    final a = k * 2 * math.pi / _ring;
    px[k] = cx + math.cos(a) * far;
    py[k] = cy + math.sin(a) * far;
    for (var c = 0; c < 3; c++) {
      final ch = im.ch[c];
      dc[c][k] = _avg(ch, im.w, im.h, px[k], py[k], soft) - (copy ? _avg(ch, im.w, im.h, px[k] + ox, py[k] + oy, soft) : 0);
    }
  }
  // Sợi tóc hay đốm khác cắt ngang vòng: kéo về mức chung để không loang màu lạ vào trong.
  for (final d in dc) {
    final v = Float64List.fromList(d)..sort();
    final mid = (v[_ring ~/ 2] + v[_ring ~/ 2 - 1]) / 2;
    final dev = Float64List.fromList([for (final x in d) (x - mid).abs()])..sort();
    final lim = math.max(.012, dev[_ring ~/ 2] * 2.6);
    for (var k = 0; k < _ring; k++) {
      d[k] = d[k].clamp(mid - lim, mid + lim);
    }
  }
  final x0 = (cx - far).floor().clamp(0, im.w - 1), x1 = (cx + far).ceil().clamp(0, im.w - 1);
  final y0 = (cy - far).floor().clamp(0, im.h - 1), y1 = (cy + far).ceil().clamp(0, im.h - 1);
  final out = [for (var c = 0; c < 3; c++) Float32List((x1 - x0 + 1) * (y1 - y0 + 1))];
  final al = Float32List((x1 - x0 + 1) * (y1 - y0 + 1));
  var o = 0;
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++, o++) {
      final d = math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy));
      final a = 1 - smoothstep(r * .82, far, d);
      if (a <= 0) continue;
      al[o] = a;
      var sum = 0.0, e0 = 0.0, e1 = 0.0, e2 = 0.0;
      for (var k = 0; k < _ring; k++) {
        final w = 1 / (.25 + (x - px[k]) * (x - px[k]) + (y - py[k]) * (y - py[k]));
        sum += w;
        e0 += dc[0][k] * w;
        e1 += dc[1][k] * w;
        e2 += dc[2][k] * w;
      }
      final e = [e0, e1, e2];
      for (var c = 0; c < 3; c++) {
        out[c][o] = e[c] / sum + (copy ? sampleBilinear(im.ch[c], im.w, im.h, x + ox, y + oy) : 0);
      }
    }
  }
  o = 0;
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++, o++) {
      if (al[o] <= 0) continue;
      final i = y * im.w + x;
      for (var c = 0; c < 3; c++) {
        im.ch[c][i] = (im.ch[c][i] + (out[c][o] - im.ch[c][i]) * al[o]).clamp(0.0, 1.0);
      }
    }
  }
}

double _avg(Float32List c, int w, int h, double x, double y, double s) =>
    (sampleBilinear(c, w, h, x, y) * 2 + sampleBilinear(c, w, h, x - s, y) + sampleBilinear(c, w, h, x + s, y) + sampleBilinear(c, w, h, x, y - s) + sampleBilinear(c, w, h, x, y + s)) / 6;

/// Chấm ngay lên ảnh đang xem (chỉ đọc và sửa vài trăm điểm ảnh) để ngón tay thấy kết quả tức thì.
RgbaImage healPreview(RgbaImage im, HealSpot s) {
  final side = math.max(im.width, im.height);
  final cx = s.u * im.width, cy = s.v * im.height, reach = s.r * side * 1.6 + 3;
  final sx = cx + s.du * side, sy = cy + s.dv * side;
  final reg = Region.box(math.min(cx, sx) - reach, math.min(cy, sy) - reach, math.max(cx, sx) + reach, math.max(cy, sy) + reach, im.width, im.height);
  if (reg == null) return im;
  final part = Uint8List(reg.n * 4);
  for (var y = 0; y < reg.h; y++) {
    part.setRange(y * reg.w * 4, (y + 1) * reg.w * 4, im.pixels, ((reg.y0 + y) * im.width + reg.x0) * 4);
  }
  final pl = Planes.of(RgbaImage(reg.w, reg.h, part));
  final k = side / math.max(reg.w, reg.h);
  healAt(pl, HealSpot((cx - reg.x0) / reg.w, (cy - reg.y0) / reg.h, s.r * k, s.du * k, s.dv * k));
  final done = pl.toImage().pixels;
  final out = Uint8List.fromList(im.pixels);
  for (var y = 0; y < reg.h; y++) {
    out.setRange(((reg.y0 + y) * im.width + reg.x0) * 4, ((reg.y0 + y) * im.width + reg.x0 + reg.w) * 4, done, y * reg.w * 4);
  }
  return RgbaImage(im.width, im.height, out);
}

/// Một cú chạm tại (u, v) với cỡ cọ [r]: tự hít vào đúng tâm đốm gần nhất trong vòng cọ rồi chọn da thay.
/// Chỉ đọc vùng nhỏ quanh chỗ chạm nên xong trong vài phần nghìn giây.
HealSpot healTap(RgbaImage im, double u, double v, double r, {List<HealSpot> taken = const [], int skip = 0, bool snap = true}) {
  final side = math.max(im.width, im.height), rad = math.max(1.5, r * side), cx = u * im.width, cy = v * im.height;
  final far = rad * 8 + 6;
  final reg = Region.box(cx - far, cy - far, cx + far, cy + far, im.width, im.height);
  if (reg == null) return HealSpot(u, v, r, 0, 0);
  final part = Uint8List(reg.n * 4);
  for (var y = 0; y < reg.h; y++) {
    part.setRange(y * reg.w * 4, (y + 1) * reg.w * 4, im.pixels, ((reg.y0 + y) * im.width + reg.x0) * 4);
  }
  final pl = Planes.of(RgbaImage(reg.w, reg.h, part)), big = math.max(reg.w, reg.h);
  var px = cx - reg.x0, py = cy - reg.y0, pr = rad;
  if (snap && rad > 3) {
    final y = pl.luma(), red = Float32List(reg.n);
    for (var i = 0; i < reg.n; i++) {
      red[i] = (pl.r[i] - pl.g[i]) / (y[i] + .12);
    }
    var best = .035;
    for (final part in const [.2, .33, .5]) {
      final s = math.max(.8, rad * part);
      final a = fineBlur(y, reg.w, reg.h, s), b = fineBlur(y, reg.w, reg.h, s * 2.4), c = fineBlur(red, reg.w, reg.h, s), d = fineBlur(red, reg.w, reg.h, s * 2.4);
      for (var yy = math.max(0, (py - rad).floor()); yy <= math.min(reg.h - 1, py + rad); yy++) {
        for (var xx = math.max(0, (px - rad).floor()); xx <= math.min(reg.w - 1, px + rad); xx++) {
          final off = math.sqrt(math.pow(xx + .5 - (cx - reg.x0), 2) + math.pow(yy + .5 - (cy - reg.y0), 2)) / rad;
          if (off > .9) continue;
          final i = yy * reg.w + xx;
          // Đốm sẫm, đỏ hay trắng (mụn mủ, vảy) đều tính; gần đầu ngón tay thì được ưu tiên.
          final v = math.max((b[i] - a[i]).abs() / math.max(.12, b[i]), (c[i] - d[i]) * .8) * (1 - off * .5);
          if (v > best) {
            best = v;
            px = xx + .5;
            py = yy + .5;
            pr = (s * 2.1 + 1).clamp(rad * .5, rad * 1.05);
          }
        }
      }
    }
  }
  final near = [
    for (final t in taken)
      if ((t.u * im.width - cx).abs() < far && (t.v * im.height - cy).abs() < far)
        HealSpot((t.u * im.width - reg.x0) / reg.w, (t.v * im.height - reg.y0) / reg.h, t.r * side / big, 0, 0),
  ];
  final s = planHeals(pl, [(u: px / reg.w, v: py / reg.h, r: pr / big, kind: 0)], taken: near, skip: skip).first;
  return HealSpot((px + reg.x0) / im.width, (py + reg.y0) / im.height, pr / side, s.du * big / side, s.dv * big / side);
}

/// Chọn miếng da lành hợp nhất cho mỗi đốm trong [want]. [taken] = các đốm khác (không lấy da ở đó).
/// [skip] bỏ qua vài lựa chọn tốt nhất: chấm lại cùng chỗ thì được miếng da khác.
List<HealSpot> planHeals(Planes im, List<({double u, double v, double r, int kind})> want, {List<HealSpot> taken = const [], int skip = 0}) {
  final side = math.max(im.w, im.h).toDouble();
  final y = im.luma();
  final busy = <(double, double, double)>[for (final t in taken) (t.u * im.w, t.v * im.h, t.r * side), for (final t in want) (t.u * im.w, t.v * im.h, t.r * side)];
  final out = <HealSpot>[];
  for (final w in want) {
    final cx = w.u * im.w - .5, cy = w.v * im.h - .5, r = math.max(1.2, w.r * side);
    // Da ngay quanh đốm: màu từng chỗ trên vòng và độ sần.
    const n = 20;
    final rim = [for (var k = 0; k < n; k++) (math.cos(k * 2 * math.pi / n) * r * 1.3, math.sin(k * 2 * math.pi / n) * r * 1.3)];
    final around = [for (final (a, b) in rim) [for (final c in im.ch) _avg(c, im.w, im.h, cx + a, cy + b, math.max(.6, r * .12))]];
    final rough = _rough(y, im.w, im.h, cx, cy, r * 1.25, r * 1.7);
    final list = <(double, double, double)>[];
    for (final dist in [2.5, 3.3, 4.4, 6.0]) {
      for (var k = 0; k < 20; k++) {
        final a = (k + dist) * 2 * math.pi / 20, step = math.max(r * dist, r * 2.2 + 2);
        final sx = cx + math.cos(a) * step, sy = cy + math.sin(a) * step;
        if (sx < r * 1.35 || sy < r * 1.35 || sx > im.w - 1 - r * 1.35 || sy > im.h - 1 - r * 1.35) continue;
        // Không lấy da ngay trên một đốm khác.
        var near = 0.0;
        for (final (bx, by, br) in busy) {
          final d = math.sqrt((bx - sx) * (bx - sx) + (by - sy) * (by - sy));
          if (d < r + br) near = math.max(near, 1 - d / (r + br));
        }
        // Chênh lệch màu trên vòng: chênh đều thì bù được, chênh lộn xộn (mép môi, tóc) thì không.
        var mean = 0.0, vari = 0.0, abs = 0.0;
        for (var c = 0; c < 3; c++) {
          var m = 0.0, q = 0.0;
          for (var j = 0; j < n; j++) {
            final d = around[j][c] - sampleBilinear(im.ch[c], im.w, im.h, sx + rim[j].$1, sy + rim[j].$2);
            m += d;
            q += d * d;
          }
          m /= n;
          mean += m.abs();
          vari += math.max(0, q / n - m * m);
        }
        abs = mean / 3;
        final inside = _rough(y, im.w, im.h, sx, sy, 0, r * 1.15);
        final cost = math.sqrt(vari / 3) * 5 + abs * 1.1 + (inside - rough).abs() * (inside > rough ? 9 : 3) + near * .6 + dist * .003;
        list.add((cost, sx - cx, sy - cy));
      }
    }
    list.sort((a, b) => a.$1.compareTo(b.$1));
    if (list.isEmpty) {
      out.add(HealSpot(w.u, w.v, w.r, 0, 0, kind: w.kind));
      continue;
    }
    // Chấm lại: đi tiếp danh sách nhưng bỏ các chỗ gần như trùng nhau.
    final far = <(double, double, double)>[];
    for (final c in list) {
      if (far.every((f) => math.sqrt(math.pow(f.$2 - c.$2, 2) + math.pow(f.$3 - c.$3, 2)) > r * 1.2)) far.add(c);
      if (far.length > skip) break;
    }
    final best = far[skip % far.length];
    out.add(HealSpot(w.u, w.v, w.r, best.$2 / side, best.$3 / side, kind: w.kind));
  }
  return out;
}

/// Độ sần (độ lệch chuẩn của độ sáng) trong vành từ [r0] tới [r1], đã bỏ phần nghiêng sáng tối.
double _rough(Float32List y, int w, int h, double cx, double cy, double r0, double r1) {
  final step = math.max(1.0, r1 / 7);
  var n = 0, s = 0.0, q = 0.0, sx = 0.0, sy = 0.0, xx = 0.0, yy = 0.0;
  for (var b = -r1; b <= r1; b += step) {
    for (var a = -r1; a <= r1; a += step) {
      final d = a * a + b * b;
      if (d > r1 * r1 || d < r0 * r0) continue;
      final v = sampleBilinear(y, w, h, cx + a, cy + b);
      n++;
      s += v;
      q += v * v;
      sx += v * a;
      sy += v * b;
      xx += a * a;
      yy += b * b;
    }
  }
  if (n < 4) return 0;
  final m = s / n;
  return math.sqrt(math.max(0, (q - n * m * m - sx * sx / math.max(1e-9, xx) - sy * sy / math.max(1e-9, yy)) / n));
}

/// Chỗ trên mặt không bao giờ coi là khuyết điểm: mắt, mày, môi, lỗ mũi, khóe miệng, rìa mặt.
const _keepOut = [eyeLeft, eyeRight, browLeft, browRight, lipsOuter];
const _nostrils = [(98, .05), (327, .05), (97, .035), (326, .035), (2, .035), (129, .04), (358, .04), (61, .045), (291, .045)];

/// Tìm mụn, thâm, đốm đỏ, nốt ruồi trên các khuôn mặt.
/// So từng đốm với da ngay quanh nó, ở nhiều cỡ, rồi đo theo độ sần của chính làn da đó:
/// da nhiều lỗ chân lông thì ngưỡng tự cao lên, da mịn thì đốm nhạt cũng thấy.
List<Spot> findSpots(Planes im, List<FaceInfo> faces, {double sensitivity = .5}) {
  final out = <Spot>[];
  for (final f in faces) {
    out.addAll(_spotsOn(im, f, sensitivity));
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  return out.length > 90 ? out.sublist(0, 90) : out;
}

List<Spot> _spotsOn(Planes im, FaceInfo f, double sens) {
  final full = faceSize(f, im.w, im.h);
  if (full < 70) return const []; // mặt quá nhỏ: không phân biệt được đốm với nhiễu
  final reg = Region.of(f, faceOval, im.w, im.h, full * .06);
  if (reg == null) return const [];
  final k = math.min(1.0, 460 / full);
  final w = math.max(16, (reg.w * k).round()), h = math.max(16, (reg.h * k).round()), n = w * h;
  final fs = full * k;
  Float32List small(Float32List c) {
    final a = reg.crop(c, im.w);
    final rad = (.5 / k).floor();
    return k == 1 ? a : resizePlane(rad > 0 ? boxBlur(a, reg.w, reg.h, rad) : a, reg.w, reg.h, w, h);
  }

  final r = small(im.r), g = small(im.g), b = small(im.b);
  double x(int i) => (f.u(i) * im.w - reg.x0) * k;
  double yy(int i) => (f.v(i) * im.h - reg.y0) * k;
  void poly(Float32List m, List<int> idx) => fillPolygon(m, w, h, [for (final i in idx) x(i)], [for (final i in idx) yy(i)]);

  final y = Float32List(n), red = Float32List(n);
  for (var i = 0; i < n; i++) {
    y[i] = .299 * r[i] + .587 * g[i] + .114 * b[i];
    red[i] = (r[i] - g[i]) / (y[i] + .12);
  }
  // Vùng da xét tới.
  final oval = Float32List(n), holes = Float32List(n);
  poly(oval, faceOval);
  for (final p in _keepOut) {
    poly(holes, p);
  }
  final ovalIn = boxBlur(oval, w, h, math.max(1, (fs * .03).round())), grown = boxBlur(holes, w, h, math.max(1, (fs * .028).round()));
  for (final (i, rad) in _nostrils) {
    stampCircle(grown, w, h, x(i), yy(i), fs * rad, soft: 0);
  }
  for (final i in const [98, 327]) {
    stampCircle(grown, w, h, (x(i) + x(2)) / 2, (yy(i) + yy(2)) / 2, fs * .055, soft: 0);
  }
  // Hốc mắt: từ mày xuống hết mí dưới, cả khóe mắt (bóng, nếp mí, chân mi đều giống đốm).
  for (final (brow, low) in const [([70, 63, 105, 66, 107], lidLowerRight), ([300, 293, 334, 296, 336], lidLowerLeft)]) {
    final socket = Float32List(n);
    fillPolygon(socket, w, h, [for (final i in brow) x(i), for (final i in low.reversed) x(i)], [for (final i in brow) yy(i), for (final i in low.reversed) yy(i)]);
    final wide = boxBlur(socket, w, h, math.max(1, (fs * .04).round()));
    for (var i = 0; i < n; i++) {
      if (wide[i] > .02) grown[i] = 1;
    }
  }
  final skin = Float32List(n);
  for (var i = 0; i < n; i++) {
    skin[i] = ovalIn[i] > .97 && grown[i] < .02 ? 1 : 0;
  }
  // Màu da chung của khuôn mặt, để loại tóc mái, kính, râu dày.
  final ys = <double>[], rs = <double>[];
  for (var i = 0; i < n; i += 5) {
    if (skin[i] > 0) {
      ys.add(y[i]);
      rs.add(red[i]);
    }
  }
  if (ys.length < 60) return const [];
  double med(List<double> v) => (v..sort())[v.length ~/ 2];
  final my = med(ys), mr = med(rs);
  final like = Float32List(n);
  for (var i = 0; i < n; i++) {
    like[i] = y[i] > my * .5 && (red[i] - mr).abs() < .32 ? 1 : 0;
  }
  // Xét cả vùng quanh điểm: một đốm sẫm giữa vùng da vẫn là da, một mảng tóc thì không.
  final around = boxBlur(like, w, h, math.max(2, (fs * .035).round()));
  for (var i = 0; i < n; i++) {
    if (around[i] < .72) skin[i] = 0;
  }

  // Làm mờ chỉ trong vùng da: mắt, môi, tóc cạnh bên không kéo lệch nền.
  Float32List inSkin(Float32List c, double sigma) {
    final a = Float32List(n);
    for (var i = 0; i < n; i++) {
      a[i] = c[i] * skin[i];
    }
    final bl = fineBlur(a, w, h, sigma), wt = fineBlur(skin, w, h, sigma);
    for (var i = 0; i < n; i++) {
      bl[i] = wt[i] > .05 ? bl[i] / wt[i] : c[i];
    }
    return bl;
  }

  final best = Float32List(n), size = Float32List(n), dark = Float32List(n), redness = Float32List(n);
  for (final part in const [.0055, .009, .0145, .023]) {
    final sigma = math.max(.8, fs * part);
    final yc = inSkin(y, sigma), ye = inSkin(y, sigma * 2.6), rc = inSkin(red, sigma), re = inSkin(red, sigma * 2.6);
    final dy = Float32List(n), dr = Float32List(n);
    final sy = <double>[], sr = <double>[];
    for (var i = 0; i < n; i++) {
      if (skin[i] == 0) continue;
      dy[i] = (ye[i] - yc[i]) / math.max(.1, ye[i]);
      dr[i] = rc[i] - re[i];
      if (i % 3 == 0) {
        sy.add(dy[i].abs());
        sr.add(dr[i].abs());
      }
    }
    final ny = math.max(.004, med(sy) * 1.48), nr = math.max(.005, med(sr) * 1.48);
    final needY = .062 - .036 * sens, needR = .07 - .042 * sens;
    for (var i = 0; i < n; i++) {
      if (skin[i] == 0) continue;
      // Phải vừa nổi hẳn so với độ sần chung, vừa đủ đậm để mắt nhận ra.
      final a = math.min(dy[i] / (ny * 4.2), dy[i] / needY), c = math.min(dr[i] / (nr * 4.2), dr[i] / needR);
      final v = math.max(a, c);
      if (v > best[i]) {
        best[i] = v;
        size[i] = sigma;
        dark[i] = dy[i];
        redness[i] = dr[i];
      }
    }
  }

  final found = <Spot>[];
  final peaks = <int>[];
  for (var yy = 2; yy < h - 2; yy++) {
    for (var xx = 2; xx < w - 2; xx++) {
      final i = yy * w + xx;
      if (best[i] < 1) continue;
      if (best[i] >= best[i - 1] && best[i] > best[i + 1] && best[i] >= best[i - w] && best[i] > best[i + w] && best[i] >= best[i - w - 1] && best[i] > best[i + w + 1] && best[i] >= best[i - w + 1] && best[i] > best[i + w - 1]) peaks.add(i);
    }
  }
  peaks.sort((a, b) => best[b].compareTo(best[a]));
  for (final i in peaks) {
    final cx = i % w, cy = i ~/ w, s = size[i];
    if (found.any((q) {
      final qx = (q.u * im.w - reg.x0) * k, qy = (q.v * im.h - reg.y0) * k, qr = q.r * math.max(im.w, im.h) * k;
      return (qx - cx) * (qx - cx) + (qy - cy) * (qy - cy) < math.pow(qr + s, 2);
    })) {
      continue;
    }
    // Hình dáng: đốm thì tròn, nếp nhăn / sợi tóc thì dài.
    final useRed = redness[i] / .05 > dark[i] / .045;
    final ref = useRed ? red : y;
    final win = math.max(2, (s * 3.4).round());
    final rim = <double>[];
    for (var a = 0; a < 24; a++) {
      final qx = (cx + math.cos(a * math.pi / 12) * win).round(), qy = (cy + math.sin(a * math.pi / 12) * win).round();
      if (qx < 0 || qy < 0 || qx >= w || qy >= h || skin[qy * w + qx] == 0) continue;
      rim.add(ref[qy * w + qx]);
    }
    if (rim.length < 16) continue; // sát mắt, môi, tóc: bỏ qua cho chắc
    final back = rim.reduce((a, b) => a + b) / rim.length;
    double lift(int j) => useRed ? ref[j] - back : back - ref[j];
    final top = math.max(1e-4, lift(i));
    // Đốm thật nổi hơn da ở MỌI phía. Mép bóng đổ, sống mũi, viền hàm chỉ nổi hơn một phía.
    rim.sort();
    final weak = useRed ? ref[i] - rim[rim.length - 3] : rim[2] - ref[i];
    if (weak < top * .34) continue;
    var m = 0.0, mx = 0.0, my2 = 0.0, xx2 = 0.0, yy2 = 0.0, xy = 0.0, area = 0;
    for (var b2 = -win; b2 <= win; b2++) {
      for (var a = -win; a <= win; a++) {
        if (a * a + b2 * b2 > win * win) continue;
        final qx = cx + a, qy = cy + b2;
        if (qx < 0 || qy < 0 || qx >= w || qy >= h) continue;
        final v = lift(qy * w + qx) / top - .35;
        if (v <= 0) continue;
        area++;
        m += v;
        mx += v * a;
        my2 += v * b2;
        xx2 += v * a * a;
        yy2 += v * b2 * b2;
        xy += v * a * b2;
      }
    }
    if (m <= 0) continue;
    final ax = mx / m, ay = my2 / m;
    final sxx = xx2 / m - ax * ax + .08, syy = yy2 / m - ay * ay + .08, sxy = xy / m - ax * ay;
    final tr = sxx + syy, det = math.sqrt(math.max(0, (sxx - syy) * (sxx - syy) + 4 * sxy * sxy));
    if ((tr + det) / math.max(1e-6, tr - det) > 5) continue;
    // Loang ra cả vùng thì là bóng đổ hay má hồng, không phải đốm.
    if (area > math.pi * win * win * .72) continue;
    final rad = math.max(s * 1.5, math.sqrt(area / math.pi) * 1.25) + math.max(1.2, fs * .004);
    final deep = lift(i);
    final mole = !useRed && deep / math.max(.1, back) > .3 && redness[i] < .13;
    found.add((
      u: (reg.x0 + (cx + .5) / k) / im.w,
      v: (reg.y0 + (cy + .5) / k) / im.h,
      r: math.min(rad, fs * .05) / k / math.max(im.w, im.h),
      mole: mole,
      score: best[i],
    ));
    if (found.length >= 60) break;
  }
  return found;
}
