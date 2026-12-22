import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';

/// Kết quả AI cho một ảnh (tọa độ chuẩn hóa 0..1 theo ảnh, nên dùng được cho mọi độ phân giải).
class Analysis {
  Analysis({this.faces = const [], this.pose, this.problem});
  final List<FaceInfo> faces;
  final PoseInfo? pose;

  /// Lỗi khi chạy bộ nhận diện (khác với việc ảnh không có người). Lần dùng sau sẽ thử lại.
  final String? problem;

  bool get hasFace => faces.isNotEmpty;
}

/// 478 điểm mặt MediaPipe Face Mesh V2.
class FaceInfo {
  FaceInfo(this.pts, this.presence);
  final Float32List pts; // u0, v0, u1, v1, …
  final double presence;

  double u(int i) => pts[i * 2];
  double v(int i) => pts[i * 2 + 1];

  /// Độ quay ngang ước lượng: 0 = nhìn thẳng, ±1 = nghiêng hẳn.
  double yaw(double aspect) {
    final nose = u(1) * aspect, l = u(454) * aspect, r = u(234) * aspect;
    final dl = (l - nose).abs(), dr = (nose - r).abs();
    return (dl - dr) / math.max(1e-6, dl + dr);
  }

  /// Mặt đủ thẳng để trang điểm / nắn mặt cho chuẩn.
  bool frontal(double aspect) => yaw(aspect).abs() < .6;
}

/// 33 điểm khung người + mặt nạ người.
class PoseInfo {
  PoseInfo(this.pts, this.mask, this.mw, this.mh);
  final Float32List pts; // u, v, độ tin cậy
  final Float32List mask; // 0..1, kích thước mw×mh phủ toàn ảnh
  final int mw, mh;

  double u(int i) => pts[i * 3];
  double v(int i) => pts[i * 3 + 1];
  double vis(int i) => pts[i * 3 + 2];
}

// ── Hình học ──

/// Biến đổi affine 2×3: đích = [a b; c d]·nguồn + (tx, ty).
class Affine {
  const Affine(this.a, this.b, this.c, this.d, this.tx, this.ty);

  /// Khung cắt vuông [out]×[out] quanh (cx, cy) cạnh [size], xoay [angle] (radian).
  factory Affine.roi(double cx, double cy, double size, double angle, int out) {
    final k = out / size, co = math.cos(angle), si = math.sin(angle);
    final a = k * co, b = k * si, c = -k * si, d = k * co;
    return Affine(a, b, c, d, out / 2 - (a * cx + b * cy), out / 2 - (c * cx + d * cy));
  }

  /// Thu ảnh w×h vào ô vuông [size] giữ tỉ lệ, đặt giữa.
  factory Affine.letterbox(int w, int h, int size) {
    final s = size / math.max(w, h);
    return Affine(s, 0, 0, s, (size - w * s) / 2, (size - h * s) / 2);
  }

  final double a, b, c, d, tx, ty;

  Affine inverse() {
    final det = a * d - b * c;
    final ia = d / det, ib = -b / det, ic = -c / det, id = a / det;
    return Affine(ia, ib, ic, id, -(ia * tx + ib * ty), -(ic * tx + id * ty));
  }

  Affine then(Affine o) => Affine(
        o.a * a + o.b * c,
        o.a * b + o.b * d,
        o.c * a + o.d * c,
        o.c * b + o.d * d,
        o.a * tx + o.b * ty + o.tx,
        o.c * tx + o.d * ty + o.ty,
      );

  (double, double) apply(double x, double y) => (a * x + b * y + tx, c * x + d * y + ty);
}

/// Cắt ảnh theo [m] (nguồn → đích) ra tensor NHWC [size]×[size]×3.
/// [signed]: true → giá trị −1..1, false → 0..1. Ngoài ảnh = 0 (đen).
Float32List cropTensor(RgbaImage src, Affine m, int size, {bool signed = false}) {
  final inv = m.inverse();
  final out = Float32List(size * size * 3);
  final w = src.width, h = src.height, px = src.pixels;
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final (sx, sy) = inv.apply(x + .5, y + .5);
      final fx = sx - .5, fy = sy - .5;
      final o = (y * size + x) * 3;
      if (fx < -1 || fy < -1 || fx > w || fy > h) {
        if (signed) out[o] = out[o + 1] = out[o + 2] = -1;
        continue;
      }
      final x0 = fx.floor().clamp(0, w - 1), y0 = fy.floor().clamp(0, h - 1);
      final x1 = (x0 + 1).clamp(0, w - 1), y1 = (y0 + 1).clamp(0, h - 1);
      final ax = (fx - x0).clamp(0.0, 1.0), ay = (fy - y0).clamp(0.0, 1.0);
      for (var k = 0; k < 3; k++) {
        final p00 = px[(y0 * w + x0) * 4 + k], p10 = px[(y0 * w + x1) * 4 + k];
        final p01 = px[(y1 * w + x0) * 4 + k], p11 = px[(y1 * w + x1) * 4 + k];
        final v = (p00 + (p10 - p00) * ax) * (1 - ay) + (p01 + (p11 - p01) * ax) * ay;
        out[o + k] = signed ? v / 127.5 - 1 : v / 255;
      }
    }
  }
  return out;
}

/// Điểm neo SSD của MediaPipe (BlazeFace 128: [8,16,16,16] → 896; BlazePose 224: [8,16,32,32,32] → 2254).
Float32List ssdAnchors(int inputSize, List<int> strides) {
  final out = <double>[];
  var i = 0;
  while (i < strides.length) {
    final s = strides[i];
    var n = 0;
    while (i < strides.length && strides[i] == s) {
      n += 2;
      i++;
    }
    final g = (inputSize / s).ceil();
    for (var y = 0; y < g; y++) {
      for (var x = 0; x < g; x++) {
        for (var k = 0; k < n; k++) {
          out
            ..add((x + .5) / g)
            ..add((y + .5) / g);
        }
      }
    }
  }
  return Float32List.fromList(out);
}

class Detection {
  Detection(this.score, this.cx, this.cy, this.w, this.h, this.kps);
  final double score, cx, cy, w, h;
  final List<(double, double)> kps;

  Detection map(Affine m) {
    final (x, y) = m.apply(cx, cy);
    final sc = math.sqrt((m.a * m.d - m.b * m.c).abs());
    return Detection(score, x, y, w * sc, h * sc, [for (final (a, b) in kps) m.apply(a, b)]);
  }
}

double _sigmoid(double x) => 1 / (1 + math.exp(-x.clamp(-80.0, 80.0)));

/// Giải mã đầu ra bộ dò SSD ra tọa độ pixel trong ô [inputSize], rồi gộp trùng.
List<Detection> decodeSsd(List<double> reg, List<double> cls, Float32List anchors, int inputSize, int numKps, {double threshold = .6}) {
  final stride = 4 + numKps * 2;
  final n = anchors.length ~/ 2;
  final raw = <Detection>[];
  for (var i = 0; i < n; i++) {
    final s = _sigmoid(cls[i]);
    if (s < threshold) continue;
    final ax = anchors[i * 2], ay = anchors[i * 2 + 1], o = i * stride;
    final cx = reg[o] + ax * inputSize, cy = reg[o + 1] + ay * inputSize;
    raw.add(Detection(s, cx, cy, reg[o + 2], reg[o + 3], [
      for (var k = 0; k < numKps; k++) (reg[o + 4 + k * 2] + ax * inputSize, reg[o + 5 + k * 2] + ay * inputSize),
    ]));
  }
  return weightedNms(raw, .3);
}

double _iou(Detection a, Detection b) {
  final ix = math.max(0.0, math.min(a.cx + a.w / 2, b.cx + b.w / 2) - math.max(a.cx - a.w / 2, b.cx - b.w / 2));
  final iy = math.max(0.0, math.min(a.cy + a.h / 2, b.cy + b.h / 2) - math.max(a.cy - a.h / 2, b.cy - b.h / 2));
  final inter = ix * iy;
  return inter / (a.w * a.h + b.w * b.h - inter + 1e-9);
}

/// Gộp các khung trùng (trung bình có trọng số theo điểm tin cậy).
List<Detection> weightedNms(List<Detection> dets, double iouThr) {
  final list = [...dets]..sort((a, b) => b.score.compareTo(a.score));
  final used = List<bool>.filled(list.length, false);
  final out = <Detection>[];
  for (var i = 0; i < list.length; i++) {
    if (used[i]) continue;
    final group = <Detection>[];
    for (var j = i; j < list.length; j++) {
      if (!used[j] && _iou(list[i], list[j]) > iouThr) {
        used[j] = true;
        group.add(list[j]);
      }
    }
    var ws = 0.0, cx = 0.0, cy = 0.0, w = 0.0, h = 0.0;
    final kps = List.generate(list[i].kps.length, (_) => [0.0, 0.0]);
    for (final g in group) {
      ws += g.score;
      cx += g.cx * g.score;
      cy += g.cy * g.score;
      w += g.w * g.score;
      h += g.h * g.score;
      for (var k = 0; k < kps.length; k++) {
        kps[k][0] += g.kps[k].$1 * g.score;
        kps[k][1] += g.kps[k].$2 * g.score;
      }
    }
    out.add(Detection(list[i].score, cx / ws, cy / ws, w / ws, h / ws, [for (final k in kps) (k[0] / ws, k[1] / ws)]));
  }
  return out;
}

/// Các ô quét (x, y, cạnh) để bắt mặt nhỏ: cả ảnh + lưới ô vuông 2 cấp chồng nửa ô.
List<(int, int, int, int)> scanTiles(int w, int h) {
  final tiles = <(int, int, int, int)>{(0, 0, w, h)};
  final side = math.min(w, h);
  for (final t in [side, side ~/ 2]) {
    if (t < 160) continue;
    final step = t ~/ 2;
    final ys = <int>{for (var y = 0; y <= h - t; y += step) y, h - t};
    final xs = <int>{for (var x = 0; x <= w - t; x += step) x, w - t};
    for (final y in ys) {
      for (final x in xs) {
        tiles.add((x, y, t, t));
      }
    }
  }
  return tiles.toList();
}

/// Bỏ khung trùng giữa các ô quét.
List<Detection> mergeTiles(List<Detection> found) {
  final list = [...found]..sort((a, b) => b.score.compareTo(a.score));
  final out = <Detection>[];
  for (final d in list) {
    if (out.every((o) => (d.cx - o.cx).abs() > (d.w + o.w) / 3 || (d.cy - o.cy).abs() > (d.h + o.h) / 3)) out.add(d);
  }
  return out;
}
