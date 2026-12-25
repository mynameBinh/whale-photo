import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'patch_fill.dart';
import 'raster.dart';
import 'select.dart';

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

/// Phần vẽ thêm đôi khi có đốm sáng không đâu ra. So với màu nền thật loang từ ngoài lỗ [hole] vào:
/// chỗ nào sáng hơn hẳn thì đưa về màu loang ấy, phần còn lại giữ nguyên nét.
List<ErasePatch> calmFill(RgbaImage im, Float32List hole, List<ErasePatch> drawn) {
  final k = math.min(1.0, 160 / math.max(im.width, im.height));
  final int w = math.max(4, (im.width * k).round()), h = math.max(4, (im.height * k).round());
  final sum = [for (var c = 0; c < 4; c++) Float32List(w * h)];
  for (var y = 0; y < im.height; y++) {
    final int row = math.min(h - 1, y * h ~/ im.height);
    for (var x = 0; x < im.width; x++) {
      final i = y * im.width + x;
      if (hole[i] > .5) continue;
      final int col = math.min(w - 1, x * w ~/ im.width), o = row * w + col;
      for (var c = 0; c < 3; c++) {
        sum[c][o] += im.pixels[i * 4 + c] / 255;
      }
      sum[3][o]++;
    }
  }
  final most = im.width * im.height / (w * h), base = [for (var c = 0; c < 3; c++) Float32List(w * h)], got = Float32List(w * h);
  // Từ gần ra xa: gần có nền thật thì lấy gần, chưa đủ mới nhìn xa hơn.
  for (var s = .6; got.any((v) => v < .98) && s < math.max(w, h); s *= 1.9) {
    final b = [for (final p in sum) gaussBlur(p, w, h, s)];
    for (var i = 0; i < got.length; i++) {
      final a = b[3][i];
      if (a <= 1e-5 * most || got[i] >= .98) continue;
      final t = (1 - got[i]) * math.min(1, a / (most * .12));
      for (var c = 0; c < 3; c++) {
        base[c][i] += b[c][i] / a * t;
      }
      got[i] += t;
    }
  }
  for (final p in drawn) {
    final n = p.pw * p.ph, lit = Float32List(n), like = [for (var c = 0; c < 3; c++) Float32List(n)];
    var any = false;
    for (var y = 0, i = 0; y < p.ph; y++) {
      final v = (p.y + (y + .5) / p.ph * p.h) * h - .5;
      for (var x = 0; x < p.pw; x++, i++) {
        final u = (p.x + (x + .5) / p.pw * p.w) * w - .5, g = sampleBilinear(got, w, h, u, v), o = i * 4;
        if (p.rgba[o + 3] == 0 || g < .1) continue;
        for (var c = 0; c < 3; c++) {
          like[c][i] = sampleBilinear(base[c], w, h, u, v) / g * 255;
        }
        final over = (.3 * (p.rgba[o] - like[0][i]) + .59 * (p.rgba[o + 1] - like[1][i]) + .11 * (p.rgba[o + 2] - like[2][i])) / 255;
        lit[i] = smoothstep(.09, .22, over);
        any = any || lit[i] > 0;
      }
    }
    if (!any) continue;
    // Nới ra một chút rồi cho tan dần, kẻo quanh đốm còn một đường viền.
    final wide = boxBlur(lit, p.pw, p.ph, math.max(2, p.pw ~/ 90));
    for (var i = 0; i < n; i++) {
      final t = math.max(lit[i], smoothstep(.02, .3, wide[i]));
      if (t <= 0 || p.rgba[i * 4 + 3] == 0 || like[0][i] + like[1][i] + like[2][i] == 0) continue;
      for (var c = 0; c < 3; c++) {
        final o = i * 4 + c;
        p.rgba[o] = (p.rgba[o] + (like[c][i] - p.rgba[o]) * t).round().clamp(0, 255);
      }
    }
  }
  return drawn;
}

/// Một lượt vẽ lại: khung vuông (x0, y0, side) của ảnh đưa vào ô 512×512.
class InpaintJob {
  InpaintJob(this.x0, this.y0, this.side, this.input);
  final double x0, y0, side;
  final Float32List input;
}

/// Một phần việc: các điểm có nhãn [labels] nằm trong khung [box] (x0, y0, x1, y1, tính cả mép).
class _Task {
  _Task(this.labels, this.box);
  final Set<int> labels;
  final (int, int, int, int) box;
}

const _n = 512;

/// Xóa vật nhiều bước: mỗi vật rời nhau một khung riêng (nét hơn), vật dài mảnh (dây điện, cột)
/// chia thành nhiều đoạn ở đúng độ nét gốc. Bước sau nhìn thấy kết quả của bước trước.
class InpaintWork {
  InpaintWork._(this.img, this.lab, this.hole, this.pending);

  final RgbaImage img;
  final Int32List lab;

  /// 1 = còn phải vẽ lại.
  final Uint8List hole;
  final List<_Task> pending;

  static InpaintWork plan(RgbaImage src, Float32List mask) {
    final w = src.width, h = src.height;
    // Nới vùng xóa vài điểm ảnh để không còn viền vật.
    final grown = boxBlur(mask, w, h, math.max(2, (math.max(w, h) / 500).round()));
    final hole = Uint8List(w * h);
    for (var i = 0; i < hole.length; i++) {
      hole[i] = grown[i] > .04 ? 1 : 0;
    }
    final (lab, sizes) = components(w, h, (i) => hole[i] > 0);
    final boxes = List.generate(sizes.length, (_) => [w, h, -1, -1]);
    for (var i = 0; i < lab.length; i++) {
      if (lab[i] == 0) continue;
      final b = boxes[lab[i] - 1], x = i % w, y = i ~/ w;
      if (x < b[0]) b[0] = x;
      if (y < b[1]) b[1] = y;
      if (x > b[2]) b[2] = x;
      if (y > b[3]) b[3] = y;
    }
    var groups = [for (var i = 0; i < sizes.length; i++) _Task({i + 1}, (boxes[i][0], boxes[i][1], boxes[i][2], boxes[i][3]))];
    // Các mảnh nằm sát nhau thì xóa chung một lượt.
    for (var again = true; again;) {
      again = false;
      outer:
      for (var i = 0; i < groups.length; i++) {
        for (var j = i + 1; j < groups.length; j++) {
          final a = groups[i].box, b = groups[j].box;
          final u = (math.min(a.$1, b.$1), math.min(a.$2, b.$2), math.max(a.$3, b.$3), math.max(a.$4, b.$4));
          if (_side(u) > math.max(math.max(_side(a), _side(b)) * 1.15, 300)) continue;
          groups[i] = _Task({...groups[i].labels, ...groups[j].labels}, u);
          groups.removeAt(j);
          again = true;
          break outer;
        }
      }
    }
    // Vật nhỏ trước: khung của vật lớn sẽ có thêm nền sạch để nhìn.
    groups.sort((a, b) => _side(a.box).compareTo(_side(b.box)));

    final tasks = <_Task>[];
    for (final g in groups) {
      if (_side(g.box) <= 700 || !_thin(lab, g, w, h)) {
        tasks.add(g);
        continue;
      }
      const step = 300;
      final (x0, y0, x1, y1) = g.box;
      for (var y = y0; y <= y1; y += step) {
        for (var x = x0; x <= x1; x += step) {
          final b = [w, h, -1, -1];
          for (var yy = y; yy < math.min(y + step, y1 + 1); yy++) {
            for (var xx = x; xx < math.min(x + step, x1 + 1); xx++) {
              if (!g.labels.contains(lab[yy * w + xx])) continue;
              if (xx < b[0]) b[0] = xx;
              if (yy < b[1]) b[1] = yy;
              if (xx > b[2]) b[2] = xx;
              if (yy > b[3]) b[3] = yy;
            }
          }
          if (b[2] >= 0) tasks.add(_Task(g.labels, (b[0], b[1], b[2], b[3])));
        }
      }
    }
    return InpaintWork._(RgbaImage(w, h, Uint8List.fromList(src.pixels)), lab, hole, tasks);
  }

  static double _side((int, int, int, int) b) => math.max(256.0, math.max(b.$3 - b.$1 + 1, b.$4 - b.$2 + 1) * 2.2);

  /// Vật không có chỗ nào dày quá ~90 điểm ảnh.
  static bool _thin(Int32List lab, _Task t, int w, int h) {
    final (x0, y0, x1, y1) = t.box;
    final bw = x1 - x0 + 1, bh = y1 - y0 + 1;
    final m = Float32List(bw * bh);
    for (var y = 0; y < bh; y++) {
      for (var x = 0; x < bw; x++) {
        if (t.labels.contains(lab[(y0 + y) * w + x0 + x])) m[y * bw + x] = 1;
      }
    }
    final b = boxBlur(m, bw, bh, 45);
    return !b.any((v) => v > .8);
  }

  /// Phần kế tiếp lớn tới mức mô hình 512 px sẽ nhòe: nên lấp bằng chất liệu thật quanh đó.
  bool get nextIsLarge => _side(pending.first.box) > 512 * 1.35;

  /// Lấp phần kế tiếp bằng chất liệu của ảnh. Null khi quanh đó không đủ nền để lấy mẫu.
  (ErasePatch, InpaintWork)? copyNext({int seed = 1}) {
    final w = img.width, h = img.height, px = img.pixels;
    final b = pending.first.box;
    final m = math.max(60, (math.max(b.$3 - b.$1, b.$4 - b.$2) * .75).round());
    final x0 = math.max(0, b.$1 - m), y0 = math.max(0, b.$2 - m);
    final rw = math.min(w, b.$3 + m + 1) - x0, rh = math.min(h, b.$4 + m + 1) - y0;
    final rgb = Float32List(rw * rh * 3), hl = Uint8List(rw * rh);
    for (var y = 0; y < rh; y++) {
      for (var x = 0; x < rw; x++) {
        final i = (y0 + y) * w + x0 + x, k = y * rw + x;
        hl[k] = hole[i];
        rgb[k * 3] = px[i * 4].toDouble();
        rgb[k * 3 + 1] = px[i * 4 + 1].toDouble();
        rgb[k * 3 + 2] = px[i * 4 + 2].toDouble();
      }
    }
    final r = patchFill(rgb, hl, rw, rh, seed: seed);
    if (r == null) return null;
    return _place((c, gx, gy) => r[((gy - y0) * rw + gx - x0) * 3 + c] / 255, grain: false);
  }

  InpaintJob next() {
    final w = img.width, h = img.height, px = img.pixels;
    final b = pending.first.box;
    final side = _side(b);
    // Đẩy khung vào trong ảnh nếu được: nền thật tốt hơn phần lặp ngoài mép.
    double place(double c, int size) => side >= size ? (size - side) / 2 : (c - side / 2).clamp(0.0, size - side);
    final x0 = place((b.$1 + b.$3 + 1) / 2, w), y0 = place((b.$2 + b.$4 + 1) / 2, h);
    final input = Float32List(4 * _n * _n);
    const plane = _n * _n;
    final s = side / _n;
    int refl(int i, int n) {
      while (i < 0 || i >= n) {
        i = i < 0 ? -i - 1 : 2 * n - i - 1;
      }
      return i;
    }

    for (var y = 0; y < _n; y++) {
      final ya = (y0 + y * s).floor(), yb = math.max(ya + 1, (y0 + (y + 1) * s).floor());
      for (var x = 0; x < _n; x++) {
        final xa = (x0 + x * s).floor(), xb = math.max(xa + 1, (x0 + (x + 1) * s).floor());
        // Trung bình các điểm nền trong ô (không lẫn màu của vật).
        var r = 0, g = 0, bl = 0, c = 0, holes = 0;
        for (var yy = ya; yy < yb; yy++) {
          for (var xx = xa; xx < xb; xx++) {
            final i = refl(yy, h) * w + refl(xx, w);
            if (hole[i] > 0) {
              holes++;
              continue;
            }
            r += px[i * 4];
            g += px[i * 4 + 1];
            bl += px[i * 4 + 2];
            c++;
          }
        }
        final i = y * _n + x;
        if (holes > 0 || c == 0) {
          input[i] = -.5;
          continue;
        }
        input[i] = .5;
        input[plane + i] = r / c / 127.5 - 1;
        input[2 * plane + i] = g / c / 127.5 - 1;
        input[3 * plane + i] = bl / c / 127.5 - 1;
      }
    }
    return InpaintJob(x0, y0, side, input);
  }

  (ErasePatch, InpaintWork) finish(InpaintJob job, Float32List out) {
    const plane = _n * _n;
    // Mô hình chỉ đáng tin bên trong vùng xóa; ngoài vùng đó lấy lại nền thật để mép không lẫn màu lạ.
    final o = [
      for (var c = 0; c < 3; c++)
        Float32List.fromList([for (var i = 0; i < plane; i++) job.input[i] < 0 ? out[c * plane + i] : job.input[(c + 1) * plane + i]]),
    ];
    final k = _n / job.side;
    return _place((c, gx, gy) => (sampleBilinear(o[c], _n, _n, (gx + .5 - job.x0) * k - .5, (gy + .5 - job.y0) * k - .5) + 1) / 2, grain: true);
  }

  /// Dán màu mới (theo tọa độ ảnh) vào phần đang làm, mép mềm; trả về miếng vá và phần việc còn lại.
  (ErasePatch, InpaintWork) _place(double Function(int c, int gx, int gy) color, {required bool grain}) {
    final w = img.width, h = img.height, px = img.pixels;
    final t = pending.first;
    const pad = 40;
    final x0 = math.max(0, t.box.$1 - pad), y0 = math.max(0, t.box.$2 - pad);
    final x1 = math.min(w - 1, t.box.$3 + pad), y1 = math.min(h - 1, t.box.$4 + pad);
    final pw = x1 - x0 + 1, ph = y1 - y0 + 1, n = pw * ph;

    final own = Float32List(n), known = Float32List(n);
    for (var y = 0; y < ph; y++) {
      for (var x = 0; x < pw; x++) {
        final gx = x0 + x, gy = y0 + y, i = gy * w + gx;
        known[y * pw + x] = hole[i] > 0 ? 0 : 1;
        // Lấn sang đoạn kế vài điểm để chỗ nối không lộ.
        if (t.labels.contains(lab[i]) && gx >= t.box.$1 - 10 && gx <= t.box.$3 + 10 && gy >= t.box.$2 - 10 && gy <= t.box.$4 + 10) own[y * pw + x] = 1;
      }
    }
    final soft = gaussBlur(own, pw, ph, 1.6);
    final fill = [for (var c = 0; c < 3; c++) Float32List(n)];
    for (var y = 0; y < ph; y++) {
      for (var x = 0; x < pw; x++) {
        final k = y * pw + x;
        // Xa vùng xóa thì khỏi tính (miếng vá trong suốt ở đó).
        if (soft[k] <= 0) continue;
        for (var c = 0; c < 3; c++) {
          fill[c][k] = color(c, x0 + x, y0 + y).clamp(0.0, 1.0);
        }
      }
    }
    if (grain) _addGrain(fill, known, own, x0, y0, pw, ph);

    final rgba = Uint8List(n * 4);
    for (var y = 0; y < ph; y++) {
      for (var x = 0; x < pw; x++) {
        final k = y * pw + x, gx = x0 + x, gy = y0 + y, i = gy * w + gx;
        final a = soft[k].clamp(0.0, 1.0);
        for (var c = 0; c < 3; c++) {
          final v = a > 0 ? (fill[c][k] * 255).round().clamp(0, 255) : px[i * 4 + c];
          rgba[k * 4 + c] = v;
          px[i * 4 + c] = (px[i * 4 + c] + (v - px[i * 4 + c]) * a).round();
        }
        rgba[k * 4 + 3] = (a * 255).round();
        if (own[k] > 0 && gx >= t.box.$1 && gx <= t.box.$3 && gy >= t.box.$2 && gy <= t.box.$4) hole[i] = 0;
      }
    }
    return (ErasePatch(x0 / w, y0 / h, pw / w, ph / h, pw, ph, rgba), InpaintWork._(img, lab, hole, pending.sublist(1)));
  }

  /// Thêm hạt nhiễu bằng đúng mức của nền quanh đó (phần vẽ lại vốn quá trơn).
  void _addGrain(List<Float32List> fill, Float32List known, Float32List own, int x0, int y0, int pw, int ph) {
    final n = pw * ph, w = img.width, px = img.pixels;
    final a = Float32List(n), f = Float32List(n);
    for (var y = 0; y < ph; y++) {
      for (var x = 0; x < pw; x++) {
        final k = y * pw + x, o = ((y0 + y) * w + x0 + x) * 4;
        a[k] = (.299 * px[o] + .587 * px[o + 1] + .114 * px[o + 2]) / 255;
        f[k] = .299 * fill[0][k] + .587 * fill[1][k] + .114 * fill[2][k];
      }
    }
    final ab = boxBlur(a, pw, ph, 1), fb = boxBlur(f, pw, ph, 1), near = boxBlur(known, pw, ph, 2);
    final da = <double>[], df = <double>[];
    for (var i = 0; i < n; i++) {
      if (near[i] > .999) da.add((a[i] - ab[i]).abs());
      if (own[i] > 0) df.add((f[i] - fb[i]).abs());
    }
    if (da.length < 50 || df.length < 50) return;
    // Lấy phần tư thấp: mức nhiễu của vùng phẳng, không tính chi tiết thật.
    double q(List<double> v) => (v..sort())[v.length ~/ 4] / .3186 * 1.06;
    final sn = q(da), sf = q(df);
    final s = math.sqrt(math.max(0, sn * sn - sf * sf)).clamp(0.0, .03);
    if (s < .0015) return;
    final r = math.Random(7);
    for (var i = 0; i < n; i++) {
      final g = math.sqrt(-2 * math.log(1 - r.nextDouble())) * math.cos(2 * math.pi * r.nextDouble()) * s;
      for (var c = 0; c < 3; c++) {
        fill[c][i] = (fill[c][i] + g).clamp(0.0, 1.0);
      }
    }
  }
}
