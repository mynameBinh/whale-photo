import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import 'ai/raster.dart';
import 'auto.dart';
import 'color_science.dart';
import 'image_io.dart';
import 'pipeline.dart';

/// Bộ nhận ánh sáng (tool/light_net), học từ hàng nghìn ảnh đời thường. Gồm hai mạng nhỏ:
///  • Màu: nhìn phân bố màu của ảnh. Ánh đèn vàng làm cả phân bố trượt sang vàng, nên chỉ cần tìm
///    phân bố đã trượt bao xa; một nhánh nhìn chính bức ảnh để biết chỗ nào đáng tin (tường, giấy, mây…).
///  • Dáng ánh sáng: độ sáng, tương phản, độ đậm màu lệch bao nhiêu so với ảnh thường của cảnh đó.
/// Chạy bằng Dart nên không cần thư viện ngoài.
class LightNet {
  LightNet._(this._sem, this._map, this._look);

  /// Nhánh nhìn ảnh, phần đọc phân bố màu (a, b, c, d, d2, uc, ub, ua, o), mạng dáng ánh sáng.
  final List<_Conv> _sem, _map, _look;

  static Future<LightNet?>? _one;

  /// Nạp một lần; null nếu thiếu tệp (khi đó dùng cách đo theo công thức).
  static Future<LightNet?> load() => _one ??= () async {
        try {
          final d = await rootBundle.load('assets/models/light_net.bin');
          return parse(Uint8List.sublistView(d));
        } catch (_) {
          return null;
        }
      }();

  /// Tệp: 'WLN2', số lớp của ba phần; mỗi lớp: vào, ra, cỡ nhân, bước, thang từng kênh ra (f32),
  /// trọng số (i16), độ lệch (f32). Little-endian.
  static LightNet parse(Uint8List bytes) {
    final b = ByteData.sublistView(Uint8List.fromList(bytes));
    if (b.getUint32(0, Endian.little) != 0x324E4C57) throw const FormatException('light_net');
    var o = 4;
    int i32() => b.getInt32((o += 4) - 4, Endian.little);
    double f32() => b.getFloat32((o += 4) - 4, Endian.little);
    final counts = [i32(), i32(), i32()];
    List<_Conv> part(int n) => [
          for (var l = 0; l < n; l++)
            () {
              final ci = i32(), co = i32(), k = i32(), s = i32(), per = ci * k * k;
              final scale = [for (var i = 0; i < co; i++) f32()];
              final w = Float32List(co * per);
              for (var i = 0; i < w.length; i++) {
                w[i] = b.getInt16((o += 2) - 2, Endian.little) * scale[i ~/ per];
              }
              return _Conv(ci, co, k, s, w, Float32List.fromList([for (var i = 0; i < co; i++) f32()]));
            }(),
        ];
    return LightNet._(part(counts[0]), part(counts[1]), part(counts[2]));
  }

  // ── Màu ánh sáng ──
  static const _side = 80, _bins = 64, _step = 1 / 16;

  /// log(đỏ/lục), log(lam/lục) của ánh sáng, và độ phân tán của dự đoán.
  (double, double, double) _tint(Float32List x) {
    const n = _side * _side, m = _bins;
    // Nhánh nhìn ảnh → bản đồ trọng số.
    var y = Float32List(x.length);
    for (var i = 0; i < x.length; i++) {
      y[i] = (x[i] - .45) / .25;
    }
    var w = _side, h = _side;
    for (final (i, l) in _sem.indexed) {
      (y, w, h) = l.run(y, w, h, relu: i < _sem.length - 1);
    }
    final k = _sem.last.co, up = _side ~/ w;

    final lum = Float32List(n);
    for (var i = 0; i < n; i++) {
      lum[i] = .2126 * x[i * 3] + .7152 * x[i * 3 + 1] + .0722 * x[i * 3 + 2];
    }
    final sorted = Float32List.fromList(lum)..sort();
    double quant(double q) {
      final p = q * (n - 1), i = p.floor();
      return sorted[i] + (sorted[math.min(n - 1, i + 1)] - sorted[i]) * (p - i);
    }

    final q5 = quant(.5), span = quant(.9) - q5 + .05;
    final ch = 5 + k, cc = ch + 2;
    final hist = Float64List(m * m * ch), total = Float64List(ch), v = Float64List(ch);
    final table = Float64List(1025);
    for (var i = 0; i <= 1024; i++) {
      table[i] = math.log(math.max(1e-4, toLinear(i / 1024)));
    }
    double lg(double s) {
      final p = s * 1024, i = p.floor().clamp(0, 1023);
      return s < .06 ? math.log(math.max(1e-4, toLinear(s))) : table[i] + (table[i + 1] - table[i]) * (p - i);
    }

    for (var yy = 0; yy < _side; yy++) {
      for (var xx = 0; xx < _side; xx++) {
        final i = yy * _side + xx, o = i * 3;
        final r = x[o], g = x[o + 1], b = x[o + 2];
        final ok = ((.985 - math.max(r, math.max(g, b))) / .03).clamp(0.0, 1.0) * ((math.min(r, math.min(g, b)) - .03) / .04).clamp(0.0, 1.0);
        if (ok <= 0) continue;
        final lgg = lg(g);
        final u = ((lg(r) - lgg) / _step + m / 2 - .5).clamp(0.0, m - 1.001), t = ((lg(b) - lgg) / _step + m / 2 - .5).clamp(0.0, m - 1.001);
        var e = 0.0;
        for (var c = 0; c < 3; c++) {
          if (xx < _side - 1) e += (x[o + 3 + c] - x[o + c]).abs();
          if (yy < _side - 1) e += (x[o + _side * 3 + c] - x[o + c]).abs();
        }
        final hi = ((lum[i] - q5) / span).clamp(0.0, 1.3);
        v[0] = ok;
        v[1] = ok * hi * hi;
        v[2] = ok * (1 - math.min(hi, 1.0));
        v[3] = ok * math.min(e, .6);
        v[4] = ok * yy / (_side - 1);
        final so = ((yy ~/ up) * w + xx ~/ up) * k;
        for (var c = 0; c < k; c++) {
          v[5 + c] = ok / (1 + math.exp(-y[so + c]));
        }
        final iu = u.floor(), iv = t.floor(), fu = u - iu, fv = t - iv;
        final p = (iv * m + iu) * ch;
        for (var c = 0; c < ch; c++) {
          final z = v[c];
          total[c] += z;
          hist[p + c] += z * (1 - fu) * (1 - fv);
          hist[p + ch + c] += z * fu * (1 - fv);
          hist[p + m * ch + c] += z * (1 - fu) * fv;
          hist[p + (m + 1) * ch + c] += z * fu * fv;
        }
      }
    }
    final inp = Float32List(m * m * cc);
    for (var i = 0; i < m * m; i++) {
      for (var c = 0; c < ch; c++) {
        inp[i * cc + c] = math.sqrt(hist[i * ch + c] / (total[c] + 1e-3) + 1e-7) * 8;
      }
      inp[i * cc + ch] = (i % m + .5 - m / 2) * _step;
      inp[i * cc + ch + 1] = (i ~/ m + .5 - m / 2) * _step;
    }
    // Thu nhỏ dần rồi phóng lại, mỗi tầng ghép với tầng cùng cỡ.
    Float32List run(int i, Float32List x, int side) => _map[i].run(x, side, side, relu: i < 8).$1;
    Float32List join(Float32List small, int cs, Float32List big, int cb, int side) {
      final out = Float32List(side * side * (cs + cb));
      for (var i = 0; i < side * side; i++) {
        final o = i * (cs + cb), p = ((i ~/ side ~/ 2) * (side ~/ 2) + i % side ~/ 2) * cs;
        for (var c = 0; c < cs; c++) {
          out[o + c] = small[p + c];
        }
        for (var c = 0; c < cb; c++) {
          out[o + cs + c] = big[i * cb + c];
        }
      }
      return out;
    }

    final a = run(0, inp, m), b = run(1, a, m), c = run(2, b, m ~/ 2), d = run(4, run(3, c, m ~/ 4), m ~/ 8);
    var z = run(5, join(d, _map[4].co, c, _map[2].co, m ~/ 4), m ~/ 4);
    z = run(6, join(z, _map[5].co, b, _map[1].co, m ~/ 2), m ~/ 2);
    z = run(8, run(7, join(z, _map[6].co, a, _map[0].co, m), m), m);
    final top = z.reduce(math.max);
    var sum = 0.0, su = 0.0, sv = 0.0, sq = 0.0;
    for (var i = 0; i < m * m; i++) {
      final p = math.exp(z[i] - top), u = (i % m + .5 - m / 2) * _step, t = (i ~/ m + .5 - m / 2) * _step;
      sum += p;
      su += p * u;
      sv += p * t;
      sq += p * (u * u + t * t);
    }
    su /= sum;
    sv /= sum;
    return (su, sv, math.sqrt(math.max(0, sq / sum - su * su - sv * sv)));
  }

  // ── Độ sáng, tương phản, độ đậm ──
  static const _lookSide = 96;

  List<double> _shape(Float32List rgb) {
    var x = Float32List(rgb.length);
    for (var i = 0; i < x.length; i++) {
      x[i] = (rgb[i] - .45) / .25;
    }
    var w = _lookSide, h = _lookSide;
    for (final (i, l) in _look.indexed) {
      (x, w, h) = l.run(x, w, h, relu: i < _look.length - 1);
    }
    // Gộp các ô theo trọng số: chỗ nào "nói" rõ thì nặng hơn.
    final sum = Float64List(5);
    var tw = 0.0;
    for (var i = 0; i < w * h; i++) {
      final o = i * 6;
      final k = (x[o + 5] > 30 ? x[o + 5] : math.log(1 + math.exp(x[o + 5]))) + 1e-4;
      tw += k;
      for (var c = 0; c < 5; c++) {
        sum[c] += x[o + c] * k;
      }
    }
    return [for (final s in sum) s / tw];
  }

  Illuminant measure(RgbaImage img) {
    final (u, v, spread) = _tint(_squash(img, _side, skipWhite: true));
    // Đã bù màu ánh sáng rồi mới xét sáng tối; đoán hai lượt, lượt sau nhìn ảnh đã sửa theo lượt trước.
    final src = _squash(img, _lookSide), t = [-u, -v, 0.0, 0.0, 0.0];
    for (var it = 0; it < 2; it++) {
      final g = _shape(_apply(src, t));
      for (var i = 2; i < 5; i++) {
        t[i] += g[i];
      }
    }
    final r = math.exp(u), b = math.exp(v), n = math.sqrt(r * r + 1 + b * b);
    return Illuminant(r / n, 1 / n, b / n, (1 - spread / .6).clamp(.15, .98), look: LookGap(t[2], math.exp(t[3]), math.exp(t[4])));
  }

  /// Thu ảnh về n × n. [skipWhite]: bỏ các điểm cháy trắng, vì chúng luôn trắng dù đèn màu gì, trộn vào
  /// sẽ làm ảnh trông ít ám màu hơn thật; ô nào hầu hết là điểm cháy thì để trắng hẳn.
  static Float32List _squash(RgbaImage im, int n, {bool skipWhite = false}) {
    final out = Float32List(n * n * 3), px = im.pixels;
    for (var y = 0; y < n; y++) {
      final y0 = y * im.height ~/ n, y1 = math.max(y0 + 1, (y + 1) * im.height ~/ n);
      for (var x = 0; x < n; x++) {
        final x0 = x * im.width ~/ n, x1 = math.max(x0 + 1, (x + 1) * im.width ~/ n);
        var r = 0, g = 0, b = 0, c = 0;
        for (var yy = y0; yy < y1; yy++) {
          for (var xx = x0; xx < x1; xx++) {
            final o = (yy * im.width + xx) * 4, pr = px[o], pg = px[o + 1], pb = px[o + 2];
            if (skipWhite && (math.max(pr, math.max(pg, pb)) >= 252 || math.min(pr, math.min(pg, pb)) >= 243)) continue;
            r += pr;
            g += pg;
            b += pb;
            c++;
          }
        }
        final o = (y * n + x) * 3;
        if (c <= (y1 - y0) * (x1 - x0) * .2) {
          out[o] = out[o + 1] = out[o + 2] = 1;
          continue;
        }
        out[o] = r / c / 255;
        out[o + 1] = g / c / 255;
        out[o + 2] = b / c / 255;
      }
    }
    return out;
  }

  /// Sửa ảnh nhỏ theo [t], cùng thứ tự với bộ xử lý thật.
  static Float32List _apply(Float32List x, List<double> t) {
    var gr = math.exp(t[0]), gg = 1.0, gb = math.exp(t[1]);
    final y = .2126 * gr + .7152 * gg + .0722 * gb, e = math.pow(2, t[2]).toDouble();
    gr /= y;
    gg /= y;
    gb /= y;
    final k = math.exp(t[3]), s = math.exp(t[4]);
    final out = Float32List(x.length);
    double tone(double v) => (.5 + (toSrgb(v).clamp(0.0, 1.0) - .5) * k).clamp(0.0, 1.0);
    for (var i = 0; i < x.length; i += 3) {
      var w = ((math.min(x[i], math.min(x[i + 1], x[i + 2])) - .9) / .085).clamp(0.0, 1.0);
      w = w * w * (3 - 2 * w);
      double one(int c, double g) {
        final l = toLinear(x[i + c]) * e;
        return tone(l * g * (1 - w) + l * w);
      }

      final r = one(0, gr), g = one(1, gg), b = one(2, gb);
      final l = .2126 * r + .7152 * g + .0722 * b;
      out[i] = (l + (r - l) * s).clamp(0.0, 1.0);
      out[i + 1] = (l + (g - l) * s).clamp(0.0, 1.0);
      out[i + 2] = (l + (b - l) * s).clamp(0.0, 1.0);
    }
    return out;
  }
}

/// Tích chập 2D, dữ liệu xếp theo điểm ảnh (h, w, kênh).
class _Conv {
  _Conv(this.ci, this.co, this.k, this.s, Float32List w, this.bias) : _w = _byPixel(w, ci, co, k);
  final int ci, co, k, s;
  final Float32List _w, bias;

  /// Đổi thứ tự trọng số (ra, vào, y, x) → (y, x, vào, ra) để vòng trong chạy liền mạch.
  static Float32List _byPixel(Float32List w, int ci, int co, int k) {
    final out = Float32List(w.length);
    for (var o = 0; o < co; o++) {
      for (var i = 0; i < ci; i++) {
        for (var y = 0; y < k; y++) {
          for (var x = 0; x < k; x++) {
            out[((y * k + x) * ci + i) * co + o] = w[((o * ci + i) * k + y) * k + x];
          }
        }
      }
    }
    return out;
  }

  (Float32List, int, int) run(Float32List x, int w, int h, {required bool relu}) {
    final p = k ~/ 2, ow = (w + 2 * p - k) ~/ s + 1, oh = (h + 2 * p - k) ~/ s + 1;
    final out = Float32List(ow * oh * co), acc = Float32List(co), wt = _w;
    for (var y = 0; y < oh; y++) {
      for (var xx = 0; xx < ow; xx++) {
        acc.setAll(0, bias);
        for (var ky = 0; ky < k; ky++) {
          final sy = y * s - p + ky;
          if (sy < 0 || sy >= h) continue;
          for (var kx = 0; kx < k; kx++) {
            final sx = xx * s - p + kx;
            if (sx < 0 || sx >= w) continue;
            final si = (sy * w + sx) * ci, wi = (ky * k + kx) * ci;
            for (var i = 0; i < ci; i++) {
              final v = x[si + i];
              if (v == 0) continue;
              final q = (wi + i) * co;
              for (var o = 0; o < co; o++) {
                acc[o] += v * wt[q + o];
              }
            }
          }
        }
        final d = (y * ow + xx) * co;
        for (var o = 0; o < co; o++) {
          final v = acc[o];
          out[d + o] = relu && v < 0 ? 0 : v;
        }
      }
    }
    return (out, ow, oh);
  }
}

/// Màu ánh sáng của ảnh: bộ nhận ánh sáng nếu nạp được, không thì đo theo công thức.
Illuminant measureLight((RgbaImage, LightNet?) a) => a.$2?.measure(a.$1) ?? estimateIlluminant(a.$1);

// ── Chấm điểm xám ──

/// Vùng lẽ ra màu xám hoặc trắng trong ảnh.
class GrayMap {
  GrayMap(this.veil, this.share);

  /// Lớp phủ: tối ở chỗ có màu, trong suốt ở vùng xám, viền sáng quanh vùng xám.
  final RgbaImage veil;

  /// Phần ảnh là vùng xám.
  final double share;
}

/// Tìm vùng xám: bù màu ánh sáng đã đoán, chỗ nào gần như hết màu thì đó là vật xám / trắng thật.
/// Ảnh ít vật xám thì nới dần: hiện những chỗ gần xám nhất thay vì không hiện gì.
GrayMap findGray((RgbaImage, Illuminant) a) {
  var g = _grayWithin(a, 5.5);
  for (final loose in const [8.0, 11.0]) {
    if (g.share >= .012) break;
    g = _grayWithin(a, loose);
  }
  return g;
}

GrayMap _grayWithin((RgbaImage, Illuminant) a, double chroma) {
  final im = shrink(a.$1, 420), e = a.$2;
  final w = im.width, h = im.height, n = w * h, px = im.pixels;
  final lum = .2126 * e.r + .7152 * e.g + .0722 * e.b;
  final kr = lum / math.max(e.r, 1e-4), kg = lum / math.max(e.g, 1e-4), kb = lum / math.max(e.b, 1e-4);
  final score = Float32List(n);
  for (var i = 0; i < n; i++) {
    final o = i * 4, r = px[o], g = px[o + 1], b = px[o + 2];
    final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
    final lab = linToLab(toLinear(r / 255) * kr, toLinear(g / 255) * kg, toLinear(b / 255) * kb);
    // Cháy sáng hay quá tối thì không còn màu để đo.
    if (mn >= 247 || mx >= 254) continue;
    final c = math.sqrt(lab[1] * lab[1] + lab[2] * lab[2]);
    score[i] = math.exp(-math.pow(c / chroma, 2)) * smooth01(16, 34, lab[0]);
  }
  final soft = boxBlur(score, w, h, 2);
  // Bỏ các đốm lẻ: vùng xám phải đủ rộng để chấm trúng.
  final wide = boxBlur(score, w, h, math.max(3, w ~/ 70));
  final m = Float32List(n);
  var on = 0;
  for (var i = 0; i < n; i++) {
    if (soft[i] > .5 && wide[i] > .42) {
      m[i] = 1;
      on++;
    }
  }
  final edge = boxBlur(m, w, h, 1), veil = Uint8List(n * 4);
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    if (edge[i] > .15 && edge[i] < .85) {
      veil[o] = veil[o + 1] = veil[o + 2] = 255;
      veil[o + 3] = 235;
    } else if (m[i] < .5) {
      veil[o + 3] = 150;
    }
  }
  return GrayMap(RgbaImage(w, h, veil), on / n);
}

/// Màu trung bình (tuyến tính) quanh chỗ chấm, bỏ điểm nhiễu và điểm cháy. null = không đo được.
(double, double, double)? grayColorAt(RgbaImage im, double u, double v) {
  final cx = (u * (im.width - 1)).round(), cy = (v * (im.height - 1)).round();
  final r = math.max(3, math.max(im.width, im.height) ~/ 200);
  final pts = <(double, double, double)>[];
  var seen = 0;
  for (var y = math.max(0, cy - r); y <= math.min(im.height - 1, cy + r); y++) {
    for (var x = math.max(0, cx - r); x <= math.min(im.width - 1, cx + r); x++) {
      final o = (y * im.width + x) * 4, a = im.pixels[o], b = im.pixels[o + 1], c = im.pixels[o + 2];
      seen++;
      if (math.max(a, math.max(b, c)) >= 253 || math.max(a, math.max(b, c)) < 10) continue;
      pts.add((toLinear(a / 255), toLinear(b / 255), toLinear(c / 255)));
    }
  }
  if (pts.length < seen * .3) return null;
  double mid(double Function((double, double, double)) f) {
    final s = [for (final p in pts) f(p)]..sort();
    // Trung bình của nửa giữa: bớt nhiễu mà không bị một hạt lạ kéo lệch.
    final q = s.sublist(s.length ~/ 4, math.max(s.length ~/ 4 + 1, s.length - s.length ~/ 4));
    return q.reduce((x, y) => x + y) / q.length;
  }

  return (mid((p) => p.$1), mid((p) => p.$2), mid((p) => p.$3));
}
