import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'raster.dart';

/// Người ở đâu trong hình (1 = người, 0 = nền), để nắn dáng mà nền phía sau đứng yên.
class Matte {
  Matte(this.a, this.w, this.h);
  final Float32List a;
  final int w, h;

  /// Độ chắc là người ở điểm (x, y) của hình cỡ [iw]×[ih].
  double at(double x, double y, int iw, int ih) => sampleBilinear(a, w, h, (x + .5) * w / iw - .5, (y + .5) * h / ih - .5);

  /// Nắn mặt nạ thô [mask] cho bám đúng mép người theo màu của ảnh. [reach]: mép thật cách mép thô xa nhất bao nhiêu ô.
  static Matte fit(RgbaImage im, Float32List mask, int mw, int mh, {int side = 720, int? reach}) {
    final k = math.min(1.0, side / math.max(im.width, im.height)), w = math.max(8, (im.width * k).round()), h = math.max(8, (im.height * k).round()), n = w * h;
    final p = Float32List(n), g = [for (var c = 0; c < 3; c++) Float32List(n)];
    for (var y = 0, i = 0; y < h; y++) {
      final y0 = y * im.height ~/ h, y1 = math.max(y0 + 1, (y + 1) * im.height ~/ h);
      for (var x = 0; x < w; x++, i++) {
        p[i] = sampleBilinear(mask, mw, mh, (x + .5) * mw / w - .5, (y + .5) * mh / h - .5);
        final x0 = x * im.width ~/ w, x1 = math.max(x0 + 1, (x + 1) * im.width ~/ w);
        for (var yy = y0; yy < y1; yy++) {
          for (var xx = x0, o = (yy * im.width + x0) * 4; xx < x1; xx++, o += 4) {
            for (var c = 0; c < 3; c++) {
              g[c][i] += im.pixels[o + c];
            }
          }
        }
        for (var c = 0; c < 3; c++) {
          g[c][i] /= 255 * (y1 - y0) * (x1 - x0);
        }
      }
    }
    // Lọc dẫn hướng theo màu: mép của mặt nạ dời về chỗ màu đổi.
    final r = reach ?? math.max(2, (1.6 * w / mw).round());
    Float32List mean(double Function(int i) f) {
      final v = Float32List(n);
      for (var i = 0; i < n; i++) {
        v[i] = f(i);
      }
      return boxBlur(v, w, h, r);
    }

    final mg = [for (final c in g) boxBlur(c, w, h, r)], mp = boxBlur(p, w, h, r);
    final gp = [for (final c in g) mean((i) => c[i] * p[i])];
    final [rr, rg, rb, gg, gb, bb] = [for (final (a, b) in const [(0, 0), (0, 1), (0, 2), (1, 1), (1, 2), (2, 2)]) mean((i) => g[a][i] * g[b][i])];
    final co = [for (var c = 0; c < 4; c++) Float32List(n)];
    const eps = 4e-4;
    for (var i = 0; i < n; i++) {
      final r = mg[0][i], q = mg[1][i], b = mg[2][i], m = mp[i];
      final a = rr[i] - r * r + eps, d = rg[i] - r * q, e = rb[i] - r * b, f = gg[i] - q * q + eps, k = gb[i] - q * b, l = bb[i] - b * b + eps;
      final x = gp[0][i] - r * m, y = gp[1][i] - q * m, z = gp[2][i] - b * m;
      final c0 = f * l - k * k, c1 = e * k - d * l, c2 = d * k - e * f, det = a * c0 + d * c1 + e * c2;
      final u = (c0 * x + c1 * y + c2 * z) / det, v = (c1 * x + (a * l - e * e) * y + (d * e - a * k) * z) / det, t = (c2 * x + (d * e - a * k) * y + (a * f - d * d) * z) / det;
      co[0][i] = u;
      co[1][i] = v;
      co[2][i] = t;
      co[3][i] = m - u * r - v * q - t * b;
    }
    final [ma, mb, mc, md] = [for (final c in co) boxBlur(c, w, h, r)];
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = smoothstep(.2, .8, ma[i] * g[0][i] + mb[i] * g[1][i] + mc[i] * g[2][i] + md[i]);
    }
    return Matte(out, w, h);
  }

  /// Chỗ cần vẽ lại nền: cả người, nới thêm một dải cho hết màu áo màu tóc lem ra.
  void hide(Float32List hole, int iw, int ih) {
    final wide = boxBlur(a, w, h, math.max(1, (math.max(w, h) * .006).round()));
    for (var y = 0; y < ih; y++) {
      for (var x = 0; x < iw; x++) {
        if (sampleBilinear(wide, w, h, (x + .5) * w / iw - .5, (y + .5) * h / ih - .5) > .06) hole[y * iw + x] = 1;
      }
    }
  }
}
