import 'head.dart';
import 'inpaint.dart';
import 'matte.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';

/// Kết quả AI cho một ảnh (tọa độ chuẩn hóa 0..1 theo ảnh, nên dùng được cho mọi độ phân giải).
class Analysis {
  Analysis({this.faces = const [], this.pose, this.bodies = const {}, this.problem});
  final List<FaceInfo> faces;
  final PoseInfo? pose;

  /// Video: dáng của từng người, cùng số thứ tự với [faces]. Rỗng = chỉ có [pose], chỉnh theo bộ chung.
  final Map<int, PoseInfo> bodies;

  /// Nền phía sau các khối đầu, AI vẽ lại một lần khi bắt đầu nắn (ảnh tĩnh). Null = chưa vẽ.
  List<ErasePatch>? backdrop;

  /// Mọi người trong hình tách khỏi nền, để nắn dáng mà nền đứng yên. Chỉ có khi [backdrop] đã vẽ cả phần sau người.
  Matte? matte;

  /// Lỗi khi chạy bộ nhận diện (khác với việc ảnh không có người). Lần dùng sau sẽ thử lại.
  final String? problem;

  bool get hasFace => faces.isNotEmpty;

  /// Người ở ngay điểm (u, v); không trúng ai thì là khung chung.
  PoseInfo? at(double u, double v) {
    PoseInfo? best;
    var top = .5;
    for (final b in bodies.values) {
      final m = b.mask[(v * b.mh).floor().clamp(0, b.mh - 1) * b.mw + (u * b.mw).floor().clamp(0, b.mw - 1)];
      if (m > top) {
        top = m;
        best = b;
      }
    }
    return best ?? pose;
  }
}

/// 478 điểm mặt MediaPipe Face Mesh V2.
class FaceInfo {
  FaceInfo(this.pts, this.presence);
  final Float32List pts; // u0, v0, u1, v1, …
  final double presence;

  /// Tóc, tay, đồ vật che mặt ở đâu. Null = không bị che.
  FaceCover? cover;

  /// Viền đầu kể cả tóc, để nắn đầu mà nền đứng yên. Null = chưa dò.
  HeadEdge? edge;

  /// Mỗi hướng quanh đầu có nên tách đầu khỏi nền không (0..1). Null = hướng nào cũng nên.
  Float32List? free;

  /// Màu tóc (0xRRGGBB), null khi không thấy.
  int? hair;

  double u(int i) => pts[i * 2];
  double v(int i) => pts[i * 2 + 1];

  /// Góc quay ngang (radian): 0 = nhìn thẳng, dương = mũi hướng sang phải hình, quay hẳn sang bên ≈ ±1,57.
  /// Đo mũi nhô ra khỏi giữa hai tai theo trục ngang của đầu, nên đầu nghiêng hay cúi vẫn đúng.
  double turn(double aspect) {
    final dx = (u(152) - u(10)) * aspect, dy = v(152) - v(10), l = math.max(1e-9, math.sqrt(dx * dx + dy * dy));
    double at(int i) => (u(i) * aspect * dy - v(i) * dx) / l;
    return math.atan2((at(1) - (at(234) + at(454)) / 2) / 1.15, (at(454) - at(234)) / 2);
  }

  /// Bề rộng thật của khuôn mặt (theo chiều cao hình): quay ngang hay cúi xuống cũng không bị hẹp lại.
  double span(double aspect) {
    double d(int a, int b) => math.sqrt(math.pow((u(a) - u(b)) * aspect, 2) + math.pow(v(a) - v(b), 2));
    return math.max(d(454, 234), d(10, 152) * .76);
  }

  /// Mặt đủ thẳng để trang điểm cho chuẩn.
  bool frontal(double aspect) => turn(aspect).abs() < .7;
}

/// Phần khuôn mặt còn nhìn thấy, trên một lưới vuông nhỏ quanh mặt.
class FaceCover {
  FaceCover(this.side, this.seen, this.at01);
  final int side;
  final Uint8List seen; // 0..255

  /// Từ tọa độ 0..1 của ảnh sang ô của lưới.
  final Affine at01;

  double at(double u, double v) {
    final (a, b) = at01.apply(u, v);
    final x = (a - .5).clamp(0.0, side - 1.001), y = (b - .5).clamp(0.0, side - 1.001);
    final x0 = x.floor(), y0 = y.floor(), fx = x - x0, fy = y - y0, i = y0 * side + x0;
    return ((seen[i] * (1 - fx) + seen[i + 1] * fx) * (1 - fy) + (seen[i + side] * (1 - fx) + seen[i + side + 1] * fx) * fy) / 255;
  }
}

/// 33 điểm khung người + mặt nạ người.
class PoseInfo {
  PoseInfo(this.pts, this.mask, this.mw, this.mh, {this.roi});
  final Float32List pts; // u, v, độ tin cậy
  final Float32List mask; // 0..1, kích thước mw×mh phủ toàn ảnh
  final int mw, mh;

  /// Tâm và một điểm trên vòng tròn quanh người (điểm ảnh): khung để tìm tiếp ở hình kế.
  final (double, double, double, double)? roi;

  double u(int i) => pts[i * 3];
  double v(int i) => pts[i * 3 + 1];
  double vis(int i) => pts[i * 3 + 2];
}

/// Gộp mọi người trong hình: khung của người lớn nhất, mặt nạ của tất cả. Dùng cho việc cần biết đâu là người, đâu là nền.
PoseInfo? everybody(Iterable<PoseInfo> all) {
  if (all.isEmpty) return null;
  double tall(PoseInfo p) => (p.v(23) + p.v(24) - p.v(11) - p.v(12)).abs();
  final main = all.reduce((a, b) => tall(b) > tall(a) ? b : a);
  if (all.length == 1) return main;
  final mask = Float32List.fromList(main.mask);
  for (final p in all) {
    if (identical(p, main) || p.mask.length != mask.length) continue;
    for (var i = 0; i < mask.length; i++) {
      if (p.mask[i] > mask[i]) mask[i] = p.mask[i];
    }
  }
  return PoseInfo(main.pts, mask, main.mw, main.mh, roi: main.roi);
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
