import 'dart:math' as math;
import 'dart:typed_data';

import 'raster.dart';
import 'vision.dart';

/// Khung làm việc (hình chữ nhật, tính bằng điểm ảnh) cắt ra từ ảnh lớn.
class Region {
  Region(this.x0, this.y0, this.w, this.h);

  /// Khung chứa các điểm mốc [idx] của mặt [f], nới thêm [pad]; null nếu nằm ngoài ảnh.
  static Region? of(FaceInfo f, List<int> idx, int w, int h, double pad) {
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (final i in idx) {
      x0 = math.min(x0, f.u(i) * w);
      x1 = math.max(x1, f.u(i) * w);
      y0 = math.min(y0, f.v(i) * h);
      y1 = math.max(y1, f.v(i) * h);
    }
    return Region.box(x0 - pad, y0 - pad, x1 + pad, y1 + pad, w, h);
  }

  static Region? box(double x0, double y0, double x1, double y1, int w, int h) {
    final a = x0.floor().clamp(0, w), b = y0.floor().clamp(0, h);
    final rw = x1.ceil().clamp(0, w) - a, rh = y1.ceil().clamp(0, h) - b;
    return rw < 2 || rh < 2 ? null : Region(a, b, rw, rh);
  }

  final int x0, y0, w, h;
  int get n => w * h;

  Float32List crop(Float32List c, int imageW) {
    final out = Float32List(n);
    for (var y = 0; y < h; y++) {
      out.setRange(y * w, (y + 1) * w, c, (y0 + y) * imageW + x0);
    }
    return out;
  }

  void put(Float32List dst, int imageW, Float32List v) {
    for (var y = 0; y < h; y++) {
      dst.setRange((y0 + y) * imageW + x0, (y0 + y) * imageW + x0 + w, v, y * w);
    }
  }
}

/// Khoảng cách hai bên mặt (điểm ảnh): thước đo chung cho mọi bước làm đẹp.
double faceSize(FaceInfo f, int w, int h) => math.sqrt(math.pow((f.u(454) - f.u(234)) * w, 2) + math.pow((f.v(454) - f.v(234)) * h, 2));

/// Tô kín hình tạo bởi các điểm mốc [idx].
void fillFace(Float32List m, Region r, FaceInfo f, List<int> idx, int w, int h, {double value = 1}) =>
    fillPolygon(m, r.w, r.h, [for (final i in idx) f.u(i) * w - r.x0], [for (final i in idx) f.v(i) * h - r.y0], value: value);

/// Nét vẽ mềm qua các điểm [xs], [ys] với bán kính riêng từng điểm (mép khử răng cưa).
/// [soft] 0 = nét gọn, 1 = tan dần từ giữa ra mép. Giá trị lớn nhất thắng nên chỗ nối không bị đậm hơn.
void strokePath(Float32List m, int w, int h, List<double> xs, List<double> ys, List<double> radii, {double soft = 0, double value = 1}) {
  if (xs.isEmpty) return;
  for (var k = 0; k < math.max(1, xs.length - 1); k++) {
    final j = math.min(k + 1, xs.length - 1);
    final ax = xs[k], ay = ys[k], bx = xs[j], by = ys[j], ra = radii[k], rb = radii[j];
    final far = math.max(ra, rb) + 1;
    final x0 = (math.min(ax, bx) - far).floor().clamp(0, w), x1 = (math.max(ax, bx) + far).ceil().clamp(-1, w - 1);
    final y0 = (math.min(ay, by) - far).floor().clamp(0, h), y1 = (math.max(ay, by) + far).ceil().clamp(-1, h - 1);
    final vx = bx - ax, vy = by - ay, len2 = vx * vx + vy * vy;
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        final px = x + .5 - ax, py = y + .5 - ay;
        final t = len2 < 1e-9 ? 0.0 : ((px * vx + py * vy) / len2).clamp(0.0, 1.0);
        final ox = px - vx * t, oy = py - vy * t;
        final d = math.sqrt(ox * ox + oy * oy), r = ra + (rb - ra) * t;
        double a;
        if (soft <= 0) {
          a = (r - d + .5).clamp(0.0, 1.0) * math.min(1, r * 2);
        } else {
          a = 1 - smoothstep(r * (1 - soft), math.max(r, r * (1 - soft) + .75), d);
        }
        a *= value;
        final i = y * w + x;
        if (a > m[i]) m[i] = a;
      }
    }
  }
}

/// Chia đều một đường gấp khúc thành [n] điểm.
(List<double>, List<double>) resamplePath(List<double> xs, List<double> ys, int n) {
  final at = <double>[0];
  for (var i = 1; i < xs.length; i++) {
    at.add(at.last + math.sqrt(math.pow(xs[i] - xs[i - 1], 2) + math.pow(ys[i] - ys[i - 1], 2)));
  }
  final ox = <double>[], oy = <double>[];
  var k = 0;
  for (var i = 0; i < n; i++) {
    final d = at.last * i / math.max(1, n - 1);
    while (k < at.length - 2 && at[k + 1] < d) {
      k++;
    }
    final seg = at[k + 1] - at[k], t = seg < 1e-9 ? 0.0 : ((d - at[k]) / seg).clamp(0.0, 1.0);
    ox.add(xs[k] + (xs[k + 1] - xs[k]) * t);
    oy.add(ys[k] + (ys[k + 1] - ys[k]) * t);
  }
  return (ox, oy);
}
