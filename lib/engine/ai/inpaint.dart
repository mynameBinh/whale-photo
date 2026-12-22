import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'raster.dart';

/// Miếng vá sau khi xóa vật: ảnh RGBA (alpha = độ phủ) đặt tại khung chuẩn hóa (x, y, w, h).
class ErasePatch {
  ErasePatch(this.x, this.y, this.w, this.h, this.pw, this.ph, this.rgba);
  final double x, y, w, h;
  final int pw, ph;
  final Uint8List rgba;

  /// Dán miếng vá lên ảnh [p] (mọi độ phân giải).
  void applyTo(Planes p) {
    final x0 = (x * p.w).floor().clamp(0, p.w - 1), y0 = (y * p.h).floor().clamp(0, p.h - 1);
    final x1 = ((x + w) * p.w).ceil().clamp(0, p.w), y1 = ((y + h) * p.h).ceil().clamp(0, p.h);
    final sx = pw / (w * p.w), sy = ph / (h * p.h);
    for (var yy = y0; yy < y1; yy++) {
      for (var xx = x0; xx < x1; xx++) {
        final u = ((xx + .5) - x * p.w) * sx - .5, v = ((yy + .5) - y * p.h) * sy - .5;
        if (u < -1 || v < -1 || u > pw || v > ph) continue;
        final px = u.clamp(0.0, pw - 1.0), py = v.clamp(0.0, ph - 1.0);
        final ix = px.floor(), iy = py.floor();
        final jx = math.min(ix + 1, pw - 1), jy = math.min(iy + 1, ph - 1);
        final fx = px - ix, fy = py - iy;
        double s(int k) {
          final a = rgba[(iy * pw + ix) * 4 + k], b = rgba[(iy * pw + jx) * 4 + k];
          final c = rgba[(jy * pw + ix) * 4 + k], d = rgba[(jy * pw + jx) * 4 + k];
          return ((a + (b - a) * fx) * (1 - fy) + (c + (d - c) * fx) * fy) / 255;
        }

        final al = s(3);
        if (al <= 0.002) continue;
        final i = yy * p.w + xx;
        p.r[i] += (s(0) - p.r[i]) * al;
        p.g[i] += (s(1) - p.g[i]) * al;
        p.b[i] += (s(2) - p.b[i]) * al;
      }
    }
  }
}

/// Chuẩn bị đầu vào MI-GAN 512 và ghép kết quả.
class InpaintJob {
  InpaintJob(this.cx, this.cy, this.side, this.input, this.soft, this.bx0, this.by0, this.bx1, this.by1);
  final double cx, cy, side;
  final Float32List input, soft;
  final int bx0, by0, bx1, by1;

  static InpaintJob? prepare(RgbaImage img, Float32List mask) {
    final w = img.width, h = img.height;
    // Nới vùng xóa vài pixel để không còn viền vật.
    final grown = boxBlur(mask, w, h, 3);
    for (var i = 0; i < grown.length; i++) {
      grown[i] = grown[i] > .04 ? 1 : 0;
    }
    var x0 = w, y0 = h, x1 = -1, y1 = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (grown[y * w + x] > .5) {
          if (x < x0) x0 = x;
          if (x > x1) x1 = x;
          if (y < y0) y0 = y;
          if (y > y1) y1 = y;
        }
      }
    }
    if (x1 < 0) return null;
    final side = math.max(256.0, math.max(x1 - x0 + 1, y1 - y0 + 1) * 2.2);
    final cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
    final input = Float32List(4 * 512 * 512);
    const plane = 512 * 512;
    final px = img.pixels;
    for (var y = 0; y < 512; y++) {
      for (var x = 0; x < 512; x++) {
        final sx = (cx - side / 2 + (x + .5) * side / 512).floor(), sy = (cy - side / 2 + (y + .5) * side / 512).floor();
        final inside = sx >= 0 && sy >= 0 && sx < w && sy < h;
        final ix = sx.clamp(0, w - 1), iy = sy.clamp(0, h - 1);
        final keep = inside && grown[iy * w + ix] > .5 ? 0.0 : 1.0;
        final i = y * 512 + x;
        input[i] = keep - .5;
        final o = (iy * w + ix) * 4;
        input[plane + i] = (px[o] / 127.5 - 1) * keep;
        input[2 * plane + i] = (px[o + 1] / 127.5 - 1) * keep;
        input[3 * plane + i] = (px[o + 2] / 127.5 - 1) * keep;
      }
    }
    final soft = gaussBlur(grown, w, h, 2);
    return InpaintJob(cx, cy, side, input, soft, math.max(0, x0 - 8), math.max(0, y0 - 8), math.min(w - 1, x1 + 8), math.min(h - 1, y1 + 8));
  }

  ErasePatch finish(RgbaImage img, Float32List mask, Float32List out) {
    final w = img.width, h = img.height;
    const plane = 512 * 512;
    final pw = bx1 - bx0 + 1, ph = by1 - by0 + 1;
    final rgba = Uint8List(pw * ph * 4);
    for (var y = 0; y < ph; y++) {
      for (var x = 0; x < pw; x++) {
        final gx = bx0 + x, gy = by0 + y;
        final u = ((gx + .5) - (cx - side / 2)) * 512 / side - .5, v = ((gy + .5) - (cy - side / 2)) * 512 / side - .5;
        final o = (y * pw + x) * 4;
        for (var k = 0; k < 3; k++) {
          final val = sampleBilinear(Float32List.sublistView(out, (k * plane), (k + 1) * plane), 512, 512, u, v);
          rgba[o + k] = ((val + 1) * 127.5).round().clamp(0, 255);
        }
        rgba[o + 3] = (soft[gy * w + gx] * 255).round().clamp(0, 255);
      }
    }
    return ErasePatch(bx0 / w, by0 / h, pw / w, ph / h, pw, ph, rgba);
  }
}
