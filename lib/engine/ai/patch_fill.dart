import 'dart:math' as math;
import 'dart:typed_data';

/// Lấp vùng trống bằng chính chất liệu của ảnh (PatchMatch nhiều cỡ, kiểu Wexler):
/// từ bản thu nhỏ tới bản đủ nét, mỗi chỗ trống tìm mảnh nền thật giống nhất rồi trộn lại.
/// Hợp với vật lớn trên cỏ, nước, tường, trời, đá: kết quả nét như ảnh gốc.
class _Level {
  _Level(this.w, this.h, this.px, this.hole);
  final int w, h;
  final Float32List px; // rgb xen kẽ, 0..255
  final Uint8List hole;
}

const _r = 3; // mảnh 7×7

/// [rgb] xen kẽ 0..255 cỡ [w]×[h]; [hole] = 1 là chỗ phải lấp. Trả về ảnh đã lấp (cùng dạng),
/// hoặc null khi nền quanh đó quá ít để lấy mẫu.
Float32List? patchFill(Float32List rgb, Uint8List hole, int w, int h, {int seed = 1}) {
  final levels = <_Level>[_Level(w, h, Float32List.fromList(rgb), hole)];
  while (true) {
    final l = levels.last;
    var x0 = l.w, x1 = -1, y0 = l.h, y1 = -1;
    for (var i = 0; i < l.hole.length; i++) {
      if (l.hole[i] == 0) continue;
      x0 = math.min(x0, i % l.w);
      x1 = math.max(x1, i % l.w);
      y0 = math.min(y0, i ~/ l.w);
      y1 = math.max(y1, i ~/ l.w);
    }
    if (x1 < 0) return levels.first.px;
    if (math.min(x1 - x0, y1 - y0) < 9 || math.min(l.w, l.h) < 48) break;
    levels.add(_half(l));
  }
  final rnd = math.Random(seed);
  Int32List? nn;
  for (var k = levels.length - 1; k >= 0; k--) {
    final l = levels[k];
    final src = _sources(l);
    if (src.length < 60) {
      if (k == 0) return null;
      nn = null;
      _diffuse(l);
      if (k > 0) _raise(l, levels[k - 1]);
      continue;
    }
    if (k == levels.length - 1) _diffuse(l);
    final targets = _targets(l);
    final field = Int32List(l.w * l.h)..fillRange(0, l.w * l.h, -1);
    final ok = Uint8List(l.w * l.h);
    for (final s in src) {
      ok[s] = 1;
    }
    for (final t in targets) {
      var s = -1;
      if (nn != null) {
        // Kế thừa chỗ lấy mẫu từ bản nhỏ hơn.
        final c = levels[k + 1];
        final x = t % l.w, y = t ~/ l.w;
        final q = nn[math.min(c.h - 1, y ~/ 2) * c.w + math.min(c.w - 1, x ~/ 2)];
        if (q >= 0) {
          final sx = (q % c.w) * 2 + (x & 1), sy = (q ~/ c.w) * 2 + (y & 1);
          if (sx < l.w && sy < l.h && ok[sy * l.w + sx] == 1) s = sy * l.w + sx;
        }
      }
      field[t] = s >= 0 ? s : src[rnd.nextInt(src.length)];
    }
    final cost = Float32List(l.w * l.h);
    final rounds = k == 0 ? 2 : (k == levels.length - 1 ? 8 : 4);
    for (var it = 0; it < rounds; it++) {
      _search(l, targets, ok, field, cost, rnd, sweeps: k == 0 ? 2 : 3);
      _vote(l, targets, field, cost, sharp: k == 0 && it == rounds - 1);
    }
    nn = field;
    if (k > 0) _raise(l, levels[k - 1]);
  }
  return levels.first.px;
}

_Level _half(_Level a) {
  final w = (a.w + 1) ~/ 2, h = (a.h + 1) ~/ 2;
  final px = Float32List(w * h * 3), hole = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 0.0, g = 0.0, b = 0.0, n = 0, bad = 0;
      for (var yy = y * 2; yy < math.min(a.h, y * 2 + 2); yy++) {
        for (var xx = x * 2; xx < math.min(a.w, x * 2 + 2); xx++) {
          final i = yy * a.w + xx;
          if (a.hole[i] > 0) {
            bad++;
            continue;
          }
          r += a.px[i * 3];
          g += a.px[i * 3 + 1];
          b += a.px[i * 3 + 2];
          n++;
        }
      }
      final o = y * w + x;
      if (bad > 0) hole[o] = 1;
      if (n > 0) {
        px[o * 3] = r / n;
        px[o * 3 + 1] = g / n;
        px[o * 3 + 2] = b / n;
      }
    }
  }
  return _Level(w, h, px, hole);
}

/// Tâm các mảnh nền nằm trọn trong phần không bị xóa.
List<int> _sources(_Level l) {
  final w = l.w, h = l.h;
  final sum = Int32List((w + 1) * (h + 1));
  for (var y = 0; y < h; y++) {
    var row = 0;
    for (var x = 0; x < w; x++) {
      row += l.hole[y * w + x];
      sum[(y + 1) * (w + 1) + x + 1] = sum[y * (w + 1) + x + 1] + row;
    }
  }
  final out = <int>[];
  for (var y = _r; y < h - _r; y++) {
    for (var x = _r; x < w - _r; x++) {
      final a = (y - _r) * (w + 1) + x - _r, b = (y + _r + 1) * (w + 1) + x - _r;
      if (sum[b + 2 * _r + 1] - sum[b] - sum[a + 2 * _r + 1] + sum[a] == 0) out.add(y * w + x);
    }
  }
  return out;
}

/// Điểm có mảnh chạm vào chỗ trống, theo thứ tự quét.
List<int> _targets(_Level l) {
  final w = l.w, h = l.h;
  final m = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (l.hole[y * w + x] == 0) continue;
      for (var yy = math.max(0, y - _r); yy <= math.min(h - 1, y + _r); yy++) {
        final a = math.max<int>(0, x - _r), b = math.min<int>(w - 1, x + _r);
        m.fillRange(yy * w + a, yy * w + b + 1, 1);
      }
    }
  }
  return [for (var i = 0; i < m.length; i++) if (m[i] == 1) i];
}

/// Khởi đầu: màu nền loang dần từ mép vào.
void _diffuse(_Level l) {
  final w = l.w, h = l.h;
  final known = Uint8List.fromList([for (final v in l.hole) 1 - v]);
  for (var left = true; left;) {
    left = false;
    final add = <int>[];
    for (var i = 0; i < known.length; i++) {
      if (known[i] == 1) continue;
      final x = i % w, y = i ~/ w;
      var r = 0.0, g = 0.0, b = 0.0, n = 0;
      for (var yy = math.max(0, y - 1); yy <= math.min(h - 1, y + 1); yy++) {
        for (var xx = math.max(0, x - 1); xx <= math.min(w - 1, x + 1); xx++) {
          final j = yy * w + xx;
          if (known[j] == 0) continue;
          r += l.px[j * 3];
          g += l.px[j * 3 + 1];
          b += l.px[j * 3 + 2];
          n++;
        }
      }
      if (n == 0) continue;
      l.px[i * 3] = r / n;
      l.px[i * 3 + 1] = g / n;
      l.px[i * 3 + 2] = b / n;
      add.add(i);
    }
    for (final i in add) {
      known[i] = 1;
    }
    left = add.isNotEmpty;
  }
}

void _raise(_Level from, _Level to) {
  for (var y = 0; y < to.h; y++) {
    for (var x = 0; x < to.w; x++) {
      final i = y * to.w + x;
      if (to.hole[i] == 0) continue;
      final j = (y ~/ 2) * from.w + x ~/ 2;
      for (var c = 0; c < 3; c++) {
        to.px[i * 3 + c] = from.px[j * 3 + c];
      }
    }
  }
}

double _distance(_Level l, int t, int s, double limit) {
  final w = l.w, h = l.h, px = l.px;
  final tx = t % w, ty = t ~/ w, sx = s % w, sy = s ~/ w;
  // Ưu tiên nhẹ nền ở gần, nhất là cùng độ cao: cảnh thật thường thay đổi theo chiều dọc.
  final dy = (ty - sy) / h, dx = (tx - sx) / w;
  var d = (dy * dy * 5 + dx * dx * .6) * 9000;
  for (var oy = -_r; oy <= _r; oy++) {
    final yy = ty + oy;
    if (yy < 0 || yy >= h) continue;
    var a = (yy * w + tx - _r) * 3, b = ((sy + oy) * w + sx - _r) * 3;
    for (var ox = -_r; ox <= _r; ox++, a += 3, b += 3) {
      final xx = tx + ox;
      if (xx < 0 || xx >= w) continue;
      final r = px[a] - px[b], g = px[a + 1] - px[b + 1], bl = px[a + 2] - px[b + 2];
      d += r * r + g * g + bl * bl;
    }
    if (d >= limit) return d;
  }
  return d;
}

void _search(_Level l, List<int> targets, Uint8List ok, Int32List field, Float32List cost, math.Random rnd, {required int sweeps}) {
  final w = l.w, h = l.h;
  for (final t in targets) {
    cost[t] = _distance(l, t, field[t], double.infinity);
  }
  for (var it = 0; it < sweeps; it++) {
    final fwd = it.isEven, step = fwd ? -1 : 1;
    for (var n = 0; n < targets.length; n++) {
      final t = targets[fwd ? n : targets.length - 1 - n];
      final x = t % w, y = t ~/ w;
      var best = field[t];
      double bc = cost[t];
      void attempt(int sx, int sy) {
        if (sx < _r || sy < _r || sx >= w - _r || sy >= h - _r) return;
        final s = sy * w + sx;
        if (s == best || ok[s] == 0) return;
        final d = _distance(l, t, s, bc);
        if (d < bc) {
          bc = d;
          best = s;
        }
      }

      final xn = x + step, yn = y + step;
      if (xn >= 0 && xn < w && field[t + step] >= 0) attempt(field[t + step] % w - step, field[t + step] ~/ w);
      if (yn >= 0 && yn < h && field[t + step * w] >= 0) attempt(field[t + step * w] % w, field[t + step * w] ~/ w - step);
      for (var rad = math.max(w, h) ~/ 2; rad >= 1; rad ~/= 2) {
        attempt(best % w + rnd.nextInt(2 * rad + 1) - rad, best ~/ w + rnd.nextInt(2 * rad + 1) - rad);
      }
      field[t] = best;
      cost[t] = bc;
    }
  }
}

/// Mỗi điểm trống lấy trung bình có trọng số của các mảnh phủ lên nó.
/// [sharp]: lượt cuối, chỉ tin mảnh khớp nhất để không bị nhòe.
void _vote(_Level l, List<int> targets, Int32List field, Float32List cost, {required bool sharp}) {
  final w = l.w, h = l.h, px = l.px;
  final sorted = Float32List.fromList([for (final t in targets) cost[t]])..sort();
  final sigma = math.max(60.0, sorted[(sorted.length * .75).floor()] * (sharp ? .12 : .5));
  final acc = Float32List(w * h * 3), wt = Float32List(w * h);
  for (final t in targets) {
    final s = field[t];
    final tx = t % w, ty = t ~/ w;
    final base = math.exp(-math.min(60.0, cost[t] / (2 * sigma))) + 1e-9;
    for (var oy = -_r; oy <= _r; oy++) {
      final yy = ty + oy;
      if (yy < 0 || yy >= h) continue;
      for (var ox = -_r; ox <= _r; ox++) {
        final xx = tx + ox;
        if (xx < 0 || xx >= w) continue;
        final i = yy * w + xx;
        if (l.hole[i] == 0) continue;
        final k = sharp ? base * math.exp(-(ox * ox + oy * oy) / 1.6) : base;
        final j = (s + oy * w + ox) * 3;
        acc[i * 3] += px[j] * k;
        acc[i * 3 + 1] += px[j + 1] * k;
        acc[i * 3 + 2] += px[j + 2] * k;
        wt[i] += k;
      }
    }
  }
  for (var i = 0; i < wt.length; i++) {
    if (l.hole[i] == 0 || wt[i] <= 0) continue;
    px[i * 3] = acc[i * 3] / wt[i];
    px[i * 3 + 1] = acc[i * 3 + 1] / wt[i];
    px[i * 3 + 2] = acc[i * 3 + 2] / wt[i];
  }
}
