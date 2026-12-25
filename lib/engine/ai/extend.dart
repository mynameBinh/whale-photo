import 'dart:math' as math;
import 'dart:typed_data';

import 'raster.dart';

/// Kéo nền thật lấn vào chỗ trống [hole] sâu nhất [most] điểm ảnh, sửa thẳng trên [px] (RGBA).
/// Ván gỗ, bóng đổ, mép tường thì nối tiếp theo đúng hướng của nét, từ cả hai đầu; vân thì soi gương qua mép.
/// Nhờ vậy ngay tại mép luôn liền với nền thật và vẫn nét như ảnh gốc, thứ mà vẽ mới không làm được.
/// Trả về phần đã kéo tới (1 = dùng hẳn, nhỏ dần ở phần sâu).
Float32List extendInto(Uint8List px, Float32List hole, int w, int h, double most) {
  final n = w * h, out = Float32List(n), gray = Float32List(n), far = most * 1.6;
  for (var o = 0; o < n; o++) {
    gray[o] = px[o * 4] * .3 + px[o * 4 + 1] * .59 + px[o * 4 + 2] * .11;
  }
  // Hướng ra ngoài: chỗ trống thưa dần về phía nào.
  final deep = gaussBlur(hole, w, h, math.max(3, most * .6));
  // Hướng của nét ở phần nền thật, rồi lan vào chỗ trống.
  final xx = Float32List(n), xy = Float32List(n), yy = Float32List(n), have = Float32List(n);
  bool open(int o) => hole[o] == 0;
  for (var y = 2; y < h - 2; y++) {
    for (var x = 2; x < w - 2; x++) {
      final o = y * w + x;
      if (!open(o) || !open(o - 2) || !open(o + 2) || !open(o - 2 * w) || !open(o + 2 * w)) continue;
      final a = gray[o + 1] - gray[o - 1], b = gray[o + w] - gray[o - w];
      xx[o] = a * a;
      xy[o] = a * b;
      yy[o] = b * b;
      have[o] = 1;
    }
  }
  final s = math.max(3.0, most * .24), jx = gaussBlur(xx, w, h, s), jm = gaussBlur(xy, w, h, s), jy = gaussBlur(yy, w, h, s), wt = gaussBlur(have, w, h, s);
  final src = Uint8List.fromList(px), c = Float64List(3);
  bool known(double x, double y) {
    final i = x.round(), j = y.round();
    return i >= 1 && j >= 1 && i < w - 1 && j < h - 1 && hole[j * w + i] == 0;
  }

  /// Cộng màu nhìn thấy khi đi từ (x, y) theo hướng (ux, uy) ra tới nền thật rồi soi ngược lại. Trả về quãng đường, âm = không tới.
  double look(int x, int y, double ux, double uy, double Function(double d) weigh, Float64List sum) {
    var d = 1.0;
    while (d < far && !known(x + ux * d, y + uy * d)) {
      d++;
    }
    if (d >= far) return -1;
    // Ngay mép còn lẫn màu bên trong, đứng lùi ra một điểm rồi mới soi.
    var more = d * .5 + 1;
    while (more > 1 && !known(x + ux * (d + more), y + uy * (d + more))) {
      more *= .7;
    }
    final u = (x + ux * (d + more)).clamp(0.0, w - 1.001), v = (y + uy * (d + more)).clamp(0.0, h - 1.001), i = u.floor(), j = v.floor(), fx = u - i, fy = v - j, k = weigh(d);
    // Chỉ trộn giữa những điểm là nền thật.
    for (var m = 0; m < 4; m++) {
      final q = (j + (m >> 1)) * w + i + (m & 1), z = k * (m & 1 == 0 ? 1 - fx : fx) * (m >> 1 == 0 ? 1 - fy : fy);
      if (hole[q] > 0) continue;
      for (var e = 0; e < 3; e++) {
        sum[e] += src[q * 4 + e] * z;
      }
      sum[3] += z;
      sum[4] += d * z;
    }
    return d;
  }

  final along = Float64List(5), across = Float64List(5);
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final o = y * w + x;
      if (hole[o] == 0) continue;
      var nx = deep[o - 1] - deep[o + 1], ny = deep[o - w] - deep[o + w];
      final l = math.sqrt(nx * nx + ny * ny);
      if (l < 1e-6) continue;
      nx /= l;
      ny /= l;
      along.fillRange(0, 5, 0);
      across.fillRange(0, 5, 0);
      var k = 0.0;
      // Hỏi hướng của nét ngay ngoài mép gần nhất: những điểm cùng nhìn ra một chỗ thì đi cùng một hướng, nét kéo ra mới thẳng.
      var way = 1.0;
      while (way < far && !known(x + nx * way, y + ny * way)) {
        way++;
      }
      final q = ((y + ny * (way + s)).round().clamp(0, h - 1)) * w + (x + nx * (way + s)).round().clamp(0, w - 1);
      if (way < far && wt[q] > 1e-2) {
        final a = jx[q] / wt[q], b = jm[q] / wt[q], e = jy[q] / wt[q], d = math.sqrt((a - e) * (a - e) + 4 * b * b);
        final turn = .5 * math.atan2(2 * b, a - e) + math.pi / 2, tx = math.cos(turn), ty = math.sin(turn);
        k = smoothstep(.2, .5, d / (a + e + 12));
        if (k > 0) {
          double near(double d) => 1 / (d * d * d);
          look(x, y, tx, ty, near, along);
          look(x, y, -tx, -ty, near, along);
          // Phải đi quá xa mới tới nền thì thà đi thẳng ra mép.
          k *= along[3] <= 0 ? 0 : 1 - smoothstep(most * .8, far, along[4] / along[3]);
        }
      }
      if (k < 1) look(x, y, nx, ny, (_) => 1, across);
      if (across[3] <= 1e-9) k = along[3] > 0 ? 1 : 0;
      if (along[3] <= 0 && across[3] <= 1e-9) continue;
      c.fillRange(0, 3, 0);
      var d = 0.0;
      if (k > 0) {
        for (var e = 0; e < 3; e++) {
          c[e] += along[e] / along[3] * k;
        }
        d += along[4] / along[3] * k;
      }
      if (k < 1) {
        for (var e = 0; e < 3; e++) {
          c[e] += across[e] / across[3] * (1 - k);
        }
        d += across[4] / across[3] * (1 - k);
      }
      for (var e = 0; e < 3; e++) {
        px[o * 4 + e] = c[e].round().clamp(0, 255);
      }
      out[o] = 1 - smoothstep(most, far, d);
    }
  }
  return out;
}
