import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'raster.dart';
import 'spatial.dart';
import 'vision.dart';

/// Chỉnh da trên cả người (mặt, cổ, tay, vai…), không chỉ trong hình mặt.
/// Không thấy mặt vẫn chạy được: vùng da được tìm theo màu.

double _p(ParamMap m, String k, [double d = 0]) => m[k] ?? d;

bool skinToneOn(ParamMap p) => const ['skin.light', 'skin.rosy', 'skin.warm'].any((k) => _p(p, k) != 0);
bool skinSmoothOn(ParamMap p) => const ['skin.amount', 'skin.smooth', 'skin.even'].any((k) => _p(p, k) > 0);

/// Màu da so theo tỉ lệ kênh / độ sáng nên không phụ thuộc chỗ sáng, chỗ tối.
class _Tone {
  _Tone(this.r, this.b, this.sr, this.sb);
  final double r, b, sr, sb;

  double score(double y, double red, double blue) {
    if (y < .06) return 0;
    final a = (red / y - r) / sr, c = (blue / y - b) / sb;
    return math.exp(-(a * a + c * c) / 2) * smoothstep(.06, .16, y);
  }
}

/// Màu da người nói chung (da sáng tới da sẫm nằm quanh một đường thẳng trong mặt phẳng r/y, b/y).
double _anySkin(double y, double red, double blue) {
  if (y < .1) return 0;
  final r = red / y, b = blue / y;
  final off = (b - (.91 - .9 * (r - 1.083))).abs();
  return smoothstep(1.04, 1.1, r) * (1 - smoothstep(1.42, 1.55, r)) * (1 - smoothstep(.06, .13, off)) * smoothstep(.1, .2, y);
}

class SkinMap {
  SkinMap(this.w, this.h, this.all, this.body, this._tones, this.unit);
  final int w, h;

  /// [all]: mọi vùng da; [body]: da ngoài hình mặt (mặt đã có bước làm mịn riêng).
  final Float32List all, body;
  final List<_Tone> _tones;

  /// Cỡ mặt ước lượng, theo phần của cạnh dài ảnh (bán kính làm mịn tính theo nó).
  final double unit;

  double gate(double y, double r, double b) {
    var best = 0.0;
    for (final t in _tones) {
      best = math.max(best, t.score(y, r, b));
    }
    return best;
  }

  /// Phần ảnh là da, 0..1.
  double get coverage => all.fold<double>(0, (a, v) => a + v) / all.length;
}

/// Tìm da trên cả ảnh. Trả về null nếu gần như không có.
SkinMap? findSkin(Planes im, List<FaceInfo> faces, PoseInfo? pose) {
  final W = im.w, H = im.h;
  final k = math.min(1.0, 560 / math.max(W, H));
  final w = math.max(8, (W * k).round()), h = math.max(8, (H * k).round());
  final rad = (.5 / k).floor();
  Float32List small(Float32List c) => resizePlane(rad > 0 ? boxBlur(c, W, H, rad) : c, W, H, w, h);
  final r = small(im.r), g = small(im.g), b = small(im.b);
  final n = w * h;
  final y = Float32List(n);
  for (var i = 0; i < n; i++) {
    y[i] = .299 * r[i] + .587 * g[i] + .114 * b[i];
  }

  final oval = Float32List(n), holes = Float32List(n);
  void poly(Float32List m, FaceInfo f, List<int> idx) => fillPolygon(m, w, h, [for (final i in idx) f.u(i) * w], [for (final i in idx) f.v(i) * h]);
  final centers = <(double, double, double)>[];
  for (final f in faces) {
    poly(oval, f, faceOval);
    for (final part in [eyeLeft, eyeRight, browLeft, browRight, lipsOuter]) {
      poly(holes, f, part);
    }
    final fs = math.sqrt(math.pow((f.u(454) - f.u(234)) * w, 2) + math.pow((f.v(454) - f.v(234)) * h, 2));
    centers.add((f.u(1) * w, f.v(1) * h, math.max(4, fs)));
  }

  final person = Float32List(n);
  if (pose != null) {
    for (var yy = 0; yy < h; yy++) {
      for (var x = 0; x < w; x++) {
        person[yy * w + x] = smoothstep(.25, .6, sampleBilinear(pose.mask, pose.mw, pose.mh, (x + .5) * pose.mw / w - .5, (yy + .5) * pose.mh / h - .5));
      }
    }
  }

  // Màu da của chính người trong ảnh: lấy từ mặt; không có mặt thì từ các điểm giống màu da.
  _Tone? learn(bool Function(int i) use) {
    final rs = <double>[], bs = <double>[];
    for (var i = 0; i < n; i++) {
      if (y[i] < .1 || !use(i)) continue;
      rs.add(r[i] / y[i]);
      bs.add(b[i] / y[i]);
    }
    if (rs.length < 24) return null;
    double med(List<double> v) => (v..sort())[v.length ~/ 2];
    final mr = med(rs), mb = med(bs);
    final dr = med([for (final v in rs) (v - mr).abs()]), db = med([for (final v in bs) (v - mb).abs()]);
    return _Tone(mr, mb, (dr * 2.6).clamp(.05, .11), (db * 2.6).clamp(.05, .12));
  }

  final tones = <_Tone>[];
  for (final f in faces) {
    final one = Float32List(n);
    poly(one, f, faceOval);
    final t = learn((i) => one[i] > .5 && holes[i] < .5 && _anySkin(y[i], r[i], b[i]) > .15) ?? learn((i) => one[i] > .5 && holes[i] < .5);
    if (t != null) tones.add(t);
  }
  if (tones.isEmpty) {
    final t = learn((i) => _anySkin(y[i], r[i], b[i]) > .6 && (pose == null || person[i] > .5));
    if (t == null) return null;
    tones.add(t);
  }

  final all = Float32List(n);
  for (var yy = 0; yy < h; yy++) {
    for (var x = 0; x < w; x++) {
      final i = yy * w + x;
      if (holes[i] > .5) continue;
      // Vùng cho phép: trong dáng người, hoặc gần một khuôn mặt. Không biết gì về người thì cả ảnh.
      var area = pose == null && centers.isEmpty ? 1.0 : person[i];
      for (final (cx, cy, fs) in centers) {
        final d = math.sqrt((x - cx) * (x - cx) + (yy - cy) * (yy - cy)) / fs;
        area = math.max(area, pose == null ? 1 - smoothstep(3, 7, d) : 1 - smoothstep(1.1, 2, d));
      }
      if (area <= 0) continue;
      var s = 0.0;
      for (final t in tones) {
        s = math.max(s, t.score(y[i], r[i], b[i]));
      }
      all[i] = smoothstep(.2, .65, s) * area;
    }
  }
  // Bỏ đốm lẻ, lấp lỗ nhỏ (bóng, nếp gấp) bằng cách nhìn vùng quanh điểm ảnh.
  final near = gaussBlur(all, w, h, 2.2);
  var sum = 0.0;
  for (var i = 0; i < n; i++) {
    all[i] = holes[i] > .5 ? 0 : math.max(all[i], smoothstep(.55, .8, near[i])) * smoothstep(.18, .42, near[i]);
    sum += all[i];
  }
  if (sum < math.max(30, n * .0008)) return null;
  final soft = gaussBlur(all, w, h, .9);
  final face = gaussBlur(oval, w, h, 1.2);
  final body = Float32List(n);
  for (var i = 0; i < n; i++) {
    body[i] = soft[i] * (1 - face[i].clamp(0.0, 1.0));
  }
  final unit = centers.isEmpty ? .16 : centers.map((c) => c.$3).reduce(math.max) / math.max(w, h);
  return SkinMap(w, h, soft, body, tones, unit.clamp(.04, .6));
}

/// Làm mịn, đều màu (da ngoài mặt) rồi chỉnh sáng, hồng hào, ấm lạnh (mọi vùng da).
void applySkin(Planes im, ParamMap p, List<FaceInfo> faces, PoseInfo? pose) {
  final tone = skinToneOn(p), smoothing = skinSmoothOn(p);
  if (!tone && !smoothing) return;
  final map = findSkin(im, faces, pose);
  if (map == null) return;
  if (smoothing) _smoothBody(im, p, map);
  if (tone) _tone(im, p, map);
}

void _smoothBody(Planes im, ParamMap p, SkinMap map) {
  if (!map.body.any((v) => v > .05)) return;
  final W = im.w, H = im.h;
  final smooth = _p(p, 'skin.smooth') / 100, even = _p(p, 'skin.even') / 100, pores = _p(p, 'skin.pores') / 100;
  final amount = math.max(_p(p, 'skin.amount') / 100, math.max(smooth, even * .8));
  final fs = map.unit * math.max(W, H);
  // Bộ lọc dẫn hướng tính ở cỡ nhỏ rồi áp hệ số lên ảnh đủ nét: nhanh mà vẫn giữ cạnh.
  final rad = math.max(2.0, fs * .018 * (.5 + smooth * 1.3));
  final s = math.max(1, (rad / 3).floor());
  final w = math.max(4, W ~/ s), h = math.max(4, H ~/ s);
  final lr = math.max(1, (rad / s).round());
  final eps = math.pow(.015 + .1 * smooth, 2).toDouble();
  final keep = (.3 - .12 * smooth + pores * .45).clamp(0.0, 1.0);
  // Độ đậm vùng da ở cỡ nhỏ, để tính màu da trung bình quanh từng chỗ.
  final mw = resizePlane(map.body, map.w, map.h, w, h);
  final evenSigma = math.max(2.0, fs * .12 / s);
  final wide = even > 0 ? gaussBlur(mw, w, h, evenSigma) : mw;
  var total = 0.0;
  for (final v in mw) {
    total += v;
  }
  for (final c in im.ch) {
    final q = s > 1 ? resizePlane(boxBlur(c, W, H, s ~/ 2), W, H, w, h) : c;
    final n = w * h;
    final sq = Float32List(n);
    for (var i = 0; i < n; i++) {
      sq[i] = q[i] * q[i];
    }
    final m = boxBlur(q, w, h, lr), m2 = boxBlur(sq, w, h, lr);
    var a = Float32List(n), b = Float32List(n);
    for (var i = 0; i < n; i++) {
      final v = math.max(0.0, m2[i] - m[i] * m[i]);
      a[i] = v / (v + eps);
      b[i] = m[i] - a[i] * m[i];
    }
    a = boxBlur(a, w, h, lr);
    b = boxBlur(b, w, h, lr);
    Float32List? low;
    var mean = 0.0;
    if (even > 0 && total > 0) {
      final t = Float32List(n);
      for (var i = 0; i < n; i++) {
        t[i] = m[i] * mw[i];
        mean += t[i];
      }
      mean /= total;
      low = gaussBlur(t, w, h, evenSigma);
      for (var i = 0; i < n; i++) {
        low[i] = wide[i] > 1e-3 ? low[i] / wide[i] : mean;
      }
    }
    final fine = fineBlur(c, W, H, math.max(.7, fs * .004));
    for (var y = 0; y < H; y++) {
      final my = (y + .5) * map.h / H - .5, ly = (y + .5) * h / H - .5;
      for (var x = 0; x < W; x++) {
        final al = sampleBilinear(map.body, map.w, map.h, (x + .5) * map.w / W - .5, my) * amount;
        if (al <= .004) continue;
        final i = y * W + x, lx = (x + .5) * w / W - .5;
        final v = c[i];
        var o = sampleBilinear(a, w, h, lx, ly) * v + sampleBilinear(b, w, h, lx, ly) + (v - fine[i]) * keep;
        if (low != null) o += (mean - sampleBilinear(low, w, h, lx, ly)) * .4 * even;
        c[i] = v + (o - v) * al;
      }
    }
  }
}

void _tone(Planes im, ParamMap p, SkinMap map) {
  final light = _p(p, 'skin.light') / 100, rosy = _p(p, 'skin.rosy') / 100, warm = _p(p, 'skin.warm') / 100;
  final W = im.w, H = im.h, r = im.r, g = im.g, b = im.b;
  final kl = light * (light > 0 ? .62 : .5);
  final sat = 1 - math.max(0.0, light) * .14 + math.max(0.0, -light) * .06;
  for (var y = 0; y < H; y++) {
    final my = (y + .5) * map.h / H - .5;
    for (var x = 0; x < W; x++) {
      final m = sampleBilinear(map.all, map.w, map.h, (x + .5) * map.w / W - .5, my);
      if (m <= .01) continue;
      final i = y * W + x;
      final r0 = r[i], g0 = g[i], b0 = b[i];
      final l0 = .299 * r0 + .587 * g0 + .114 * b0;
      // Mép vùng da: từng điểm ảnh còn phải đúng màu da (tóc, áo sát da không bị đổi theo).
      final al = m * smoothstep(.04, .4, map.gate(l0, r0, b0));
      if (al <= .004) continue;
      final mid = 4 * l0 * (1 - l0);
      var r1 = r0 + kl * r0 * (1 - r0), g1 = g0 + kl * g0 * (1 - g0), b1 = b0 + kl * b0 * (1 - b0);
      final l1 = .299 * r1 + .587 * g1 + .114 * b1;
      r1 = l1 + (r1 - l1) * sat + (rosy * .05 + warm * .03) * mid;
      g1 = l1 + (g1 - l1) * sat + (warm * .008 - rosy * .024) * mid;
      b1 = l1 + (b1 - l1) * sat + (rosy * .012 - warm * .06) * mid;
      r[i] = (r0 + (r1 - r0) * al).clamp(0.0, 1.0);
      g[i] = (g0 + (g1 - g0) * al).clamp(0.0, 1.0);
      b[i] = (b0 + (b1 - b0) * al).clamp(0.0, 1.0);
    }
  }
}
