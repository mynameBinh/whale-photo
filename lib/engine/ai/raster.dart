import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';

/// Ảnh tách kênh dạng số thực 0..1 (r, g, b), dùng cho các bước xử lý theo vùng.
class Planes {
  Planes(this.w, this.h, this.r, this.g, this.b);

  factory Planes.of(RgbaImage im) {
    final n = im.width * im.height;
    final r = Float32List(n), g = Float32List(n), b = Float32List(n);
    final px = im.pixels;
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      r[i] = px[o] / 255;
      g[i] = px[o + 1] / 255;
      b[i] = px[o + 2] / 255;
    }
    return Planes(im.width, im.height, r, g, b);
  }

  final int w, h;
  final Float32List r, g, b;

  int get n => w * h;
  List<Float32List> get ch => [r, g, b];

  RgbaImage toImage() {
    final out = Uint8List(n * 4);
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      out[o] = _byte(r[i]);
      out[o + 1] = _byte(g[i]);
      out[o + 2] = _byte(b[i]);
      out[o + 3] = 255;
    }
    return RgbaImage(w, h, out);
  }

  Float32List luma() {
    final y = Float32List(n);
    for (var i = 0; i < n; i++) {
      y[i] = .299 * r[i] + .587 * g[i] + .114 * b[i];
    }
    return y;
  }
}

int _byte(double v) => v <= 0 ? 0 : (v >= 1 ? 255 : (v * 255 + .5).toInt());

/// Làm mờ hộp bán kính [rad] (ngang rồi dọc), O(n) bất kể bán kính.
Float32List boxBlur(Float32List src, int w, int h, int rad) {
  if (rad < 1) return Float32List.fromList(src);
  final tmp = Float32List(w * h), out = Float32List(w * h);
  _boxH(src, tmp, w, h, rad);
  _boxV(tmp, out, w, h, rad);
  return out;
}

void _boxH(Float32List s, Float32List d, int w, int h, int r) {
  final inv = 1 / (2 * r + 1);
  // Đoạn giữa không chạm mép: bỏ phép phản chiếu cho nhanh.
  final a = math.min(r, w), b = math.max(a, w - r - 1);
  for (var y = 0; y < h; y++) {
    final row = y * w;
    var acc = 0.0;
    for (var k = -r; k <= r; k++) {
      acc += s[row + _refl(k, w)];
    }
    var x = 0;
    for (; x < a; x++) {
      d[row + x] = acc * inv;
      acc += s[row + _refl(x + r + 1, w)] - s[row + _refl(x - r, w)];
    }
    for (; x < b; x++) {
      d[row + x] = acc * inv;
      acc += s[row + x + r + 1] - s[row + x - r];
    }
    for (; x < w; x++) {
      d[row + x] = acc * inv;
      acc += s[row + _refl(x + r + 1, w)] - s[row + _refl(x - r, w)];
    }
  }
}

/// Chiều dọc: cộng dồn cả hàng một lượt (đọc bộ nhớ liền mạch, nhanh hơn nhiều so với đi từng cột).
void _boxV(Float32List s, Float32List d, int w, int h, int r) {
  final inv = 1 / (2 * r + 1);
  final acc = Float64List(w);
  for (var k = -r; k <= r; k++) {
    final o = _refl(k, h) * w;
    for (var x = 0; x < w; x++) {
      acc[x] += s[o + x];
    }
  }
  for (var y = 0; y < h; y++) {
    final o = y * w, a = _refl(y + r + 1, h) * w, b = _refl(y - r, h) * w;
    for (var x = 0; x < w; x++) {
      final v = acc[x];
      d[o + x] = v * inv;
      acc[x] = v + s[a + x] - s[b + x];
    }
  }
}

int _refl(int i, int n) {
  if (n == 1) return 0;
  while (i < 0 || i >= n) {
    if (i < 0) i = -i - 1;
    if (i >= n) i = 2 * n - i - 1;
  }
  return i;
}

/// Bán kính hộp tương ứng với [sigma] khi làm mờ hộp 3 lần.
int gaussRadius(double sigma) => sigma < .5 ? 0 : math.max(1, (math.sqrt(12 * sigma * sigma / 3 + 1) - 1) / 2).round();

/// Làm mờ Gauss gần đúng bằng 3 lần làm mờ hộp.
Float32List gaussBlur(Float32List src, int w, int h, double sigma) {
  if (sigma < .5) return Float32List.fromList(src);
  final r = gaussRadius(sigma);
  return boxBlur(boxBlur(boxBlur(src, w, h, r), w, h, r), w, h, r);
}

/// Tầm (số điểm ảnh) mà [fineBlur] đọc tới.
int fineReach(double sigma) => sigma >= 2.5 ? 3 * gaussRadius(sigma) : (2.5 * sigma).ceil();

/// Làm mờ Gauss đúng độ rộng cả khi [sigma] nhỏ (làm mờ hộp chỉ nhận bán kính nguyên).
Float32List fineBlur(Float32List src, int w, int h, double sigma) {
  if (sigma >= 2.5) return gaussBlur(src, w, h, sigma);
  final r = fineReach(sigma);
  final k = Float64List(r + 1);
  var sum = 0.0;
  for (var i = 0; i <= r; i++) {
    k[i] = math.exp(-i * i / (2 * sigma * sigma));
    sum += i == 0 ? k[i] : 2 * k[i];
  }
  for (var i = 0; i <= r; i++) {
    k[i] /= sum;
  }
  final tmp = Float32List(w * h), out = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    final row = y * w;
    for (var x = 0; x < w; x++) {
      var v = src[row + x] * k[0];
      if (x >= r && x < w - r) {
        for (var i = 1; i <= r; i++) {
          v += (src[row + x - i] + src[row + x + i]) * k[i];
        }
      } else {
        for (var i = 1; i <= r; i++) {
          v += (src[row + _refl(x - i, w)] + src[row + _refl(x + i, w)]) * k[i];
        }
      }
      tmp[row + x] = v;
    }
  }
  for (var y = 0; y < h; y++) {
    final row = y * w;
    for (var x = 0; x < w; x++) {
      out[row + x] = tmp[row + x] * k[0];
    }
    for (var i = 1; i <= r; i++) {
      final a = _refl(y - i, h) * w, b = _refl(y + i, h) * w, ki = k[i];
      for (var x = 0; x < w; x++) {
        out[row + x] += (tmp[a + x] + tmp[b + x]) * ki;
      }
    }
  }
  return out;
}

/// Bộ lọc dẫn hướng (He và cộng sự), tự dẫn: làm mịn mà giữ cạnh.
Float32List guidedFilter(Float32List p, int w, int h, int r, double eps) {
  final n = w * h;
  final pp = Float32List(n);
  for (var i = 0; i < n; i++) {
    pp[i] = p[i] * p[i];
  }
  final m = boxBlur(p, w, h, r), m2 = boxBlur(pp, w, h, r);
  final a = Float32List(n), b = Float32List(n);
  for (var i = 0; i < n; i++) {
    final v = m2[i] - m[i] * m[i];
    final ai = v / (v + eps);
    a[i] = ai;
    b[i] = m[i] - ai * m[i];
  }
  final ma = boxBlur(a, w, h, r), mb = boxBlur(b, w, h, r);
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = ma[i] * p[i] + mb[i];
  }
  return out;
}

/// Tô kín đa giác (tọa độ pixel) vào mặt nạ, giá trị [value].
void fillPolygon(Float32List mask, int w, int h, List<double> xs, List<double> ys, {double value = 1}) {
  final n = xs.length;
  if (n < 3) return;
  var y0 = h, y1 = -1;
  for (final y in ys) {
    y0 = math.min(y0, y.floor());
    y1 = math.max(y1, y.ceil());
  }
  y0 = y0.clamp(0, h - 1);
  y1 = y1.clamp(0, h - 1);
  final cross = <double>[];
  for (var y = y0; y <= y1; y++) {
    final cy = y + .5;
    cross.clear();
    for (var i = 0, j = n - 1; i < n; j = i++) {
      final ya = ys[i], yb = ys[j];
      if ((ya <= cy && yb > cy) || (yb <= cy && ya > cy)) {
        cross.add(xs[i] + (cy - ya) / (yb - ya) * (xs[j] - xs[i]));
      }
    }
    cross.sort();
    for (var k = 0; k + 1 < cross.length; k += 2) {
      final xa = (cross[k] - .5).ceil().clamp(0, w), xb = (cross[k + 1] - .5).floor().clamp(-1, w - 1);
      for (var x = xa; x <= xb; x++) {
        mask[y * w + x] = value;
      }
    }
  }
}

/// Vẽ chấm tròn mềm vào mặt nạ (lấy giá trị lớn nhất).
void stampCircle(Float32List mask, int w, int h, double cx, double cy, double rad, {double soft = .3, double value = 1}) {
  final x0 = (cx - rad).floor().clamp(0, w - 1), x1 = (cx + rad).ceil().clamp(0, w - 1);
  final y0 = (cy - rad).floor().clamp(0, h - 1), y1 = (cy + rad).ceil().clamp(0, h - 1);
  final inner = rad * (1 - soft);
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final d = math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy));
      if (d > rad) continue;
      final v = (d <= inner ? 1.0 : 1 - (d - inner) / math.max(1e-6, rad - inner)) * value;
      final i = y * w + x;
      if (v > mask[i]) mask[i] = v;
    }
  }
}

/// Lấy mẫu song tuyến tại (x, y) pixel, trả về giá trị kênh.
double sampleBilinear(Float32List c, int w, int h, double x, double y) {
  if (x < 0) x = 0;
  if (y < 0) y = 0;
  if (x > w - 1) x = w - 1.0;
  if (y > h - 1) y = h - 1.0;
  final x0 = x.floor(), y0 = y.floor();
  final x1 = x0 + 1 < w ? x0 + 1 : x0, y1 = y0 + 1 < h ? y0 + 1 : y0;
  final fx = x - x0, fy = y - y0;
  final a = c[y0 * w + x0], b = c[y0 * w + x1], cc = c[y1 * w + x0], d = c[y1 * w + x1];
  return (a + (b - a) * fx) + ((cc + (d - cc) * fx) - (a + (b - a) * fx)) * fy;
}

/// Ánh xạ ngược: điểm đích (x, y) lấy màu từ [map] (x, y) → (sx, sy). Kích thước đích [ow]×[oh].
Planes remap(Planes src, int ow, int oh, void Function(int x, int y, Float64List out) map, {List<double>? fill}) {
  final n = ow * oh;
  final r = Float32List(n), g = Float32List(n), b = Float32List(n);
  final s = Float64List(2);
  for (var y = 0; y < oh; y++) {
    for (var x = 0; x < ow; x++) {
      map(x, y, s);
      final i = y * ow + x;
      final sx = s[0], sy = s[1];
      if (fill != null && (sx < -.5 || sy < -.5 || sx > src.w - .5 || sy > src.h - .5)) {
        r[i] = fill[0];
        g[i] = fill[1];
        b[i] = fill[2];
        continue;
      }
      r[i] = sampleBilinear(src.r, src.w, src.h, sx, sy);
      g[i] = sampleBilinear(src.g, src.w, src.h, sx, sy);
      b[i] = sampleBilinear(src.b, src.w, src.h, sx, sy);
    }
  }
  return Planes(ow, oh, r, g, b);
}

/// Đổi cỡ mặt nạ một kênh (song tuyến).
Float32List resizePlane(Float32List src, int w, int h, int ow, int oh) {
  final out = Float32List(ow * oh);
  final sx = w / ow, sy = h / oh;
  for (var y = 0; y < oh; y++) {
    for (var x = 0; x < ow; x++) {
      out[y * ow + x] = sampleBilinear(src, w, h, (x + .5) * sx - .5, (y + .5) * sy - .5);
    }
  }
  return out;
}

double smoothstep(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}
