import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'raster.dart';
import 'vision.dart';

/// Người cùng mọi thứ mang trên người: balo, túi, mũ, giáp vai, tóc bay.
/// Bộ dò dáng chỉ thấy thân thể; bộ tách người thì thấy cả đồ đeo nhưng hay hụt khi người nhỏ xíu ở xa. Ghép hai bên lại.
class Attached {
  Attached(this.a, this.w, this.h, [this.im]);
  final Float32List a;

  /// Ảnh đã đưa vào bộ tách người, xem [input].
  final Float32List? im;
  final int w, h;

  static const side = 512;

  /// Vùng người chốt lại ở khung này, độ chắc của từng ô đồ đeo, và màu của khung: khung sau dựa vào đó.
  Float32List? _held, _worn;
  List<Float32List>? _tint;

  /// Ô vừa bị cãi là cảnh: đã mấy khung liền. Bộ tách người nói mãi thì nghe nó.
  Uint8List? _doubt;

  /// Cỡ ảnh đưa vào bộ tách người: cạnh dài [side], chia chẵn cho 32.
  static (int, int) sizeFor(int iw, int ih) {
    int fit(int v) => math.max(64, (v * side / math.max(iw, ih) / 32).round() * 32);
    return (fit(iw), fit(ih));
  }

  /// Ảnh thu nhỏ, màu trong khoảng -1..1, xếp theo từng kênh.
  static Float32List input(RgbaImage im, int w, int h) {
    final out = Float32List(w * h * 3), px = im.pixels;
    for (var y = 0, i = 0; y < h; y++) {
      final y0 = y * im.height ~/ h, y1 = math.max(y0 + 1, (y + 1) * im.height ~/ h);
      for (var x = 0; x < w; x++, i++) {
        final x0 = x * im.width ~/ w, x1 = math.max(x0 + 1, (x + 1) * im.width ~/ w);
        var r = 0, g = 0, b = 0;
        for (var yy = y0; yy < y1; yy++) {
          for (var xx = x0, o = (yy * im.width + x0) * 4; xx < x1; xx++, o += 4) {
            r += px[o];
            g += px[o + 1];
            b += px[o + 2];
          }
        }
        final k = 1 / (127.5 * (y1 - y0) * (x1 - x0));
        out[i] = r * k - 1;
        out[i + w * h] = g * k - 1;
        out[i + w * h * 2] = b * k - 1;
      }
    }
    return out;
  }

  /// Cộng đồ mang theo vào vùng của từng người. Mỗi mảnh thuộc về người chạm tới nó trước.
  /// [before]: kết quả ở khung liền trước cùng cảnh. Thứ chỉ hiện ra đúng một khung là nhìn nhầm.
  void giveTo(Iterable<PoseInfo> people, [Attached? before]) {
    final all = people.where((p) => p.mask.isNotEmpty).toList();
    if (all.isEmpty) return;
    final mw = all.first.mw, mh = all.first.mh, n = mw * mh, me = Float32List(n);
    if (all.any((p) => p.mw != mw || p.mh != mh)) return;
    for (var y = 0, o = 0; y < mh; y++) {
      for (var x = 0; x < mw; x++, o++) {
        me[o] = sampleBilinear(a, w, h, (x + .5) * w / mw - .5, (y + .5) * h / mh - .5);
      }
    }
    final tint = _tint = im == null
        ? null
        : [
            for (var c = 0; c < 3; c++)
              () {
                final one = Float32List.sublistView(im!, w * h * c, w * h * (c + 1));
                return Float32List.fromList([
                  for (var y = 0; y < mh; y++)
                    for (var x = 0; x < mw; x++) sampleBilinear(one, w, h, (x + .5) * w / mw - .5, (y + .5) * h / mh - .5),
                ]);
              }(),
          ];
    // Hai bộ dò cãi nhau, hay cùng hụt, thì hỏi khung trước: đồ đeo dời theo người, cảnh thì gần như đứng yên. Ô này giống bên nào hơn?
    final kept = Float32List(n), doubt = _doubt = Uint8List(n);
    if ((before?._held, before?._worn, before?._tint, tint) case (final held?, final worn?, final old?, final now?) when held.length == n) {
      final (sx, sy) = _moved(old, now, held, mw, mh);
      // Gần nhất về màu trong các ô quanh (x, y) của khung trước, chỉ tính ô là người hay ô là cảnh.
      (double, double) like(int o, int x, int y, int r, bool body) {
        var best = double.infinity, sure = 0.0;
        for (var v = math.max(0, y - r); v <= math.min(mh - 1, y + r); v++) {
          for (var u = math.max(0, x - r); u <= math.min(mw - 1, x + r); u++) {
            final q = v * mw + u;
            if (body != held[q] >= .5) continue;
            var off = 0.0;
            for (var c = 0; c < 3; c++) {
              off = math.max(off, (now[c][o] - old[c][q]).abs());
            }
            if (off < best) (best, sure) = (off, worn[q]);
          }
        }
        return (best, sure);
      }

      for (var y = 0, o = 0; y < mh; y++) {
        for (var x = 0; x < mw; x++, o++) {
          final said = me[o] >= .5;
          // Giữa vùng người của khung trước thì khỏi cãi.
          if (said && x >= sx && y >= sy && x - sx < mw && y - sy < mh && held[(y - sy) * mw + x - sx] >= .5) continue;
          final (d, sure) = like(o, x - sx, y - sy, 1, true);
          final still = like(o, x, y, said ? 1 : 2, false).$1;
          if (said) {
            final times = before!._doubt?[o] ?? 0;
            if (still < .1 && still + .06 < d && times < 5) {
              me[o] = 0;
              doubt[o] = times + 1;
            }
          } else if (d < .2 && d + .06 < still) {
            kept[o] = sure * .95;
          }
        }
      }
    }
    if (before != null) {
      final was = Float32List(n);
      var now = 0, then = 0;
      for (var y = 0, o = 0; y < mh; y++) {
        for (var x = 0; x < mw; x++, o++) {
          was[o] = sampleBilinear(before.a, before.w, before.h, (x + .5) * before.w / mw - .5, (y + .5) * before.h / mh - .5);
          if (me[o] > .5) now++;
          if (was[o] > .5) then++;
        }
      }
      // Người có dời đi giữa hai khung nên nới ra một chút. Khung trước hụt nhiều thì không dùng làm chuẩn.
      if (then > now * .7) {
        final near = _around(mw, mh, 6, (o) => was[o] > .5 || (before._held?.length == n && before._held![o] > .5));
        for (var o = 0; o < n; o++) {
          if (near[o] == 0) me[o] = 0;
        }
      }
    }
    final seen = Float32List.fromList(me);
    for (var o = 0; o < n; o++) {
      if (kept[o] > me[o]) me[o] = kept[o];
    }
    _worn = me;
    // Người mà bộ tách người gần như không thấy thì đừng nghe nó.
    final mine = <PoseInfo>[];
    for (final p in all) {
      var core = 0, both = 0;
      for (var o = 0; o < n; o++) {
        if (p.mask[o] < .85) continue;
        core++;
        if (me[o] > .5) both++;
      }
      if (core > 20 && both > core * .7) mine.add(p);
    }
    if (mine.isEmpty) return;
    // Khe hẹp kẹp giữa hai phần của người (mặt trong giáp vai, quai túi) cũng là người.
    // Chỉ tính trên phần thấy ở chính khung này, không thì mỗi khung lại lấn thêm ra cảnh.
    final wide = _around(mw, mh, 5, (o) => seen[o] > .5), gap = _around(mw, mh, 5, (o) => wide[o] == 0), sure = Float32List(n);
    for (var o = 0; o < n; o++) {
      sure[o] = gap[o] == 0 ? 1 : me[o];
    }
    final owner = Int8List(n)..fillRange(0, n, -1), far = Int16List(n), line = <int>[], reach = <int>[];
    for (final (k, p) in all.indexed) {
      for (var o = 0; o < n; o++) {
        if (p.mask[o] > .5) owner[o] = k;
      }
    }
    for (final p in all) {
      final dx = (p.u(11) - p.u(12)) * mw, dy = (p.v(11) - p.v(12)) * mh, tx = (p.u(11) + p.u(12) - p.u(23) - p.u(24)) / 2 * mw, ty = (p.v(11) + p.v(12) - p.v(23) - p.v(24)) / 2 * mh;
      reach.add(math.max(3, (math.max(math.sqrt(dx * dx + dy * dy), math.sqrt(tx * tx + ty * ty) * .6) * .6).round()));
    }
    for (var o = 0; o < n; o++) {
      if (owner[o] >= 0 && mine.contains(all[owner[o]])) line.add(o);
    }
    for (var at = 0; at < line.length; at++) {
      final o = line[at], x = o % mw, who = owner[o];
      if (far[o] >= reach[who]) continue;
      for (final (q, ok) in [(o - 1, x > 0), (o + 1, x < mw - 1), (o - mw, o >= mw), (o + mw, o < n - mw)]) {
        if (!ok || owner[q] >= 0 || me[q] < .5) continue;
        owner[q] = who;
        far[q] = far[o] + 1;
        line.add(q);
      }
    }
    for (final (k, p) in all.indexed) {
      if (!mine.contains(p)) continue;
      for (var o = 0; o < n; o++) {
        if (me[o] <= p.mask[o]) continue;
        // Mép mờ của mảnh vừa nhận thì lấy theo ô bên cạnh.
        final x = o % mw;
        final near = owner[o] == k || owner[o] < 0 && (x > 0 && owner[o - 1] == k || x < mw - 1 && owner[o + 1] == k || o >= mw && owner[o - mw] == k || o < n - mw && owner[o + mw] == k);
        if (near) p.mask[o] = me[o];
      }
      _trim(p, sure);
    }
    final last = _held = Float32List(n);
    for (final p in all) {
      for (var o = 0; o < n; o++) {
        if (p.mask[o] > last[o]) last[o] = p.mask[o];
        if (last[o] > me[o]) me[o] = last[o];
      }
    }
  }

  /// Người dời bao nhiêu ô từ khung [old] sang khung [now], đo bằng màu của vùng [body] ở khung cũ. Điểm vai của bộ dò dáng rung quá nhiều.
  static (int, int) _moved(List<Float32List> old, List<Float32List> now, Float32List body, int w, int h) {
    const far = 8;
    final at = <int>[];
    for (var y = 1; y < h; y += 3) {
      for (var x = 1; x < w; x += 3) {
        if (body[y * w + x] >= .5) at.add(y * w + x);
      }
    }
    var best = double.infinity, move = (0, 0);
    for (var sy = -far; sy <= far; sy++) {
      for (var sx = -far; sx <= far; sx++) {
        var sum = 0.0, count = 0;
        for (final o in at) {
          final x = o % w + sx, y = o ~/ w + sy;
          if (x < 0 || y < 0 || x >= w || y >= h) continue;
          final q = y * w + x;
          for (var c = 0; c < 3; c++) {
            sum += (now[c][q] - old[c][o]).abs();
          }
          count++;
        }
        if (count < 12 || count < at.length * .6) continue;
        // Ngang nhau thì coi như đứng yên.
        final cost = sum / count + (sx * sx + sy * sy) * 2e-4;
        if (cost < best) (best, move) = (cost, (sx, sy));
      }
    }
    return move;
  }

  /// Những ô cách vùng [from] không quá [far] ô.
  static Uint8List _around(int w, int h, int far, bool Function(int o) from) {
    var a = Uint8List(w * h);
    for (var o = 0; o < a.length; o++) {
      if (from(o)) a[o] = 1;
    }
    for (var n = 0; n < far; n++) {
      final b = Uint8List.fromList(a);
      for (var y = 0, o = 0; y < h; y++) {
        for (var x = 0; x < w; x++, o++) {
          if (a[o] == 0 && (x > 0 && a[o - 1] == 1 || x < w - 1 && a[o + 1] == 1 || y > 0 && a[o - w] == 1 || y < h - 1 && a[o + w] == 1)) b[o] = 1;
        }
      }
      a = b;
    }
    return a;
  }

  /// Bộ dò dáng hay phình ra ngoài mép vai, ôm luôn cảnh sát đó; bộ tách người bám mép kỹ hơn nên nghe nó: gọt từ ngoài vào tới chỗ nó thấy người.
  /// Tay, chân mà nó hụt hẳn thì giữ như bộ dò dáng, chỉ gọt vành mỏng.
  static void _trim(PoseInfo p, Float32List me) {
    final w = p.mw, h = p.mh, mask = p.mask, limb = Uint8List(w * h);
    final dx = (p.u(11) - p.u(12)) * w, dy = (p.v(11) - p.v(12)) * h, tx = (p.u(11) + p.u(12) - p.u(23) - p.u(24)) / 2 * w, ty = (p.v(11) + p.v(12) - p.v(23) - p.v(24)) / 2 * h;
    final thick = math.max(2.0, math.max(math.sqrt(dx * dx + dy * dy), math.sqrt(tx * tx + ty * ty) * .6) * .3);
    for (final (a, b) in const [(11, 13), (13, 15), (12, 14), (14, 16), (23, 25), (25, 27), (24, 26), (26, 28)]) {
      if (math.min(p.vis(a), p.vis(b)) < .3) continue;
      final ax = p.u(a) * w, ay = p.v(a) * h, bx = p.u(b) * w, by = p.v(b) * h;
      var on = 0, seen = 0;
      for (var k = 0; k <= 10; k++) {
        final x = (ax + (bx - ax) * k / 10).floor(), y = (ay + (by - ay) * k / 10).floor();
        if (x < 0 || y < 0 || x >= w || y >= h) continue;
        on++;
        if (me[y * w + x] > .5) seen++;
      }
      if (on == 0 || seen > on * .7) continue;
      final len = math.max(1e-6, (bx - ax) * (bx - ax) + (by - ay) * (by - ay));
      for (var y = math.max(0, (math.min(ay, by) - thick).floor()); y < math.min(h, math.max(ay, by) + thick); y++) {
        for (var x = math.max(0, (math.min(ax, bx) - thick).floor()); x < math.min(w, math.max(ax, bx) + thick); x++) {
          final t = (((x - ax) * (bx - ax) + (y - ay) * (by - ay)) / len).clamp(0.0, 1.0), ex = x - ax - (bx - ax) * t, ey = y - ay - (by - ay) * t;
          if (ex * ex + ey * ey < thick * thick) limb[y * w + x] = 1;
        }
      }
    }
    final body = _around(w, h, 5, (o) => me[o] > .5), rim = _around(w, h, 5, (o) => mask[o] < .5);
    final open = Uint8List(w * h), line = <int>[];
    void enter(int o) {
      if (open[o] == 1 || mask[o] >= .5 && (me[o] >= .5 || limb[o] == 1 && (body[o] == 0 || rim[o] == 0))) return;
      open[o] = 1;
      line.add(o);
    }

    for (var o = 0; o < mask.length; o++) {
      if (mask[o] < .5) enter(o);
    }
    for (var at = 0; at < line.length; at++) {
      final o = line[at], x = o % w;
      if (x > 0) enter(o - 1);
      if (x < w - 1) enter(o + 1);
      if (o >= w) enter(o - w);
      if (o < mask.length - w) enter(o + w);
    }
    final edge = _around(w, h, 2, (o) => open[o] == 1);
    for (var o = 0; o < mask.length; o++) {
      if (me[o] < mask[o] && (open[o] == 1 ? limb[o] == 0 || body[o] == 1 : edge[o] == 1 && me[o] >= .5)) mask[o] = me[o];
    }
  }
}
