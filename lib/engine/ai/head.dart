import 'dart:math' as math;
import 'dart:typed_data';

import 'raster.dart';
import 'vision.dart';

/// Khối đầu trên hình: trục ngang, tâm và cỡ, tính bằng điểm ảnh của khung w×h.
/// Quay ngang thì gáy nằm về phía sau mặt nên tâm lùi theo.
class HeadFrame {
  factory HeadFrame(FaceInfo f, double w, double h) {
    double x(int i) => f.u(i) * w;
    double y(int i) => f.v(i) * h;
    final turn = f.turn(w / h), fs = f.span(w / h) * h;
    // Đầu nghiêng thì trục nghiêng theo. Quay ngang thì hai tai gần trùng nhau: dựa vào trục trán → cằm.
    final ax = x(454) - x(234), ay = y(454) - y(234), dx = x(152) - x(10), dy = y(152) - y(10);
    final a = math.max(1e-6, math.sqrt(ax * ax + ay * ay)), d = math.max(1e-6, math.sqrt(dx * dx + dy * dy)), side = smoothstep(.35, .8, turn.abs());
    final px = ax / a * (1 - side) + dy / d * side, py = ay / a * (1 - side) - dx / d * side, l = math.max(1e-6, math.sqrt(px * px + py * py));
    final ux = px / l, uy = py / l, back = -math.sin(turn) * .65 * fs;
    final hx = x(152) + ux * back, hy = y(152) + uy * back;
    final tall = math.max(fs * .9, (x(10) - x(152)) * uy - (y(10) - y(152)) * ux), half = (tall + fs * .42) / 2;
    return HeadFrame._(turn, fs, ux, uy, hx, hy, tall, half, hx + uy * half, hy - ux * half);
  }
  HeadFrame._(this.turn, this.fs, this.ux, this.uy, this.hx, this.hy, this.tall, this.half, this.cx, this.cy);

  /// Góc quay ngang (radian) và bề rộng thật của khuôn mặt.
  final double turn, fs;

  /// Trục ngang của mặt; trục từ cằm lên đỉnh đầu là (uy, -ux).
  final double ux, uy;

  /// Chân đầu (ngang cằm), chiều cao từ cằm tới trán, nửa chiều cao cả khối đầu, tâm khối đầu.
  final double hx, hy, tall, half, cx, cy;

  (double, double) at(double angle, double r) {
    final a = math.cos(angle) * r, up = math.sin(angle) * r;
    return (cx + a * ux + up * uy, cy + a * uy - up * ux);
  }

  /// Từ tâm đầu đi theo hướng [angle] bao xa thì ra khỏi khung hình.
  double away(double angle, double w, double h) {
    final (x, y) = at(angle, 1);
    final dx = x - cx, dy = y - cy;
    final a = dx.abs() < 1e-9 ? double.infinity : ((dx > 0 ? w : 0) - cx) / dx, b = dy.abs() < 1e-9 ? double.infinity : ((dy > 0 ? h : 0) - cy) / dy;
    return math.max(0, math.min(a, b));
  }

  /// Góc (radian) và khoảng cách tới tâm đầu.
  (double, double) polar(double x, double y) {
    final ox = x - cx, oy = y - cy;
    return (math.atan2(ox * uy - oy * ux, ox * ux + oy * uy), math.sqrt(ox * ox + oy * oy));
  }
}

/// Viền đầu (kể cả tóc) nhìn từ tâm đầu ra mọi hướng: người hết ở đâu thì nền bắt đầu ở đó.
/// Nhờ vậy khi nắn chỉ người bị nắn, nền giữ nguyên.
class HeadEdge {
  HeadEdge(this.raw);

  static const rays = 96, bytes = rays * 2 + 1;
  static const _far = 1.6, _none = 255;

  /// Nửa đầu: mỗi hướng một khoảng cách theo bề rộng mặt (0..254 ứng với 0..1,6), 255 = không gặp nền (cổ, vai, người bên cạnh, mép khung).
  /// Nửa sau: từ viền ra bao xa vẫn còn là nền, để phần bù không lấy nhầm vai áo.
  /// Số cuối: 0 = viền bám sát, 255 = viền trơn ôm rộng vì hình không cho thấy rõ.
  final Uint8List raw;

  /// Dò viền: đi từ tâm đầu ra, gặp nền thì dừng, gặp quần áo thì coi như không giáp nền.
  /// [look] cho độ chắc của nền và của quần áo (0..1) ở một điểm ảnh, null = ngoài tầm nhìn.
  /// Ranh giới mập mờ hoặc gãy khúc thì trả về viền trơn ôm rộng quanh đầu, để không cắt nhầm tóc, tai.
  static HeadEdge find(FaceInfo f, int w, int h, (double, double)? Function(double x, double y) look, [Uint8List? pixels]) {
    final m = HeadFrame(f, w.toDouble(), h.toDouble()), at = Float64List(rays), gap = Float64List(rays), step = m.fs * .012;
    var clear = 0.0, seen = 0;
    for (var k = 0; k < rays; k++) {
      final angle = k * 2 * math.pi / rays;
      var was = 0.0, cloth = 0, back = 0, solid = 0;
      double? edge;
      var end = 0.0;
      for (var r = m.fs * .3; r < m.fs * 1.7; r += step) {
        final (x, y) = m.at(angle, r);
        final out = x < 1 || y < 1 || x > w - 2 || y > h - 2, v = out ? null : look(x, y);
        if (v == null) {
          // Hết tầm nhìn khi đang là nền: phía trên đầu thì sau đó vẫn là nền, không phải người.
          if (!out && solid == 0 && back >= 2 && math.sin(angle) > 0) end += m.fs * .4;
          break;
        }
        final (b, c) = v;
        if (b >= .5) {
          edge ??= r - step * (b - .5) / math.max(1e-6, b - was);
          back++;
          solid = 0;
          end = r;
        } else if (edge != null && ++solid >= 3) {
          // Vài điểm nền lẻ giữa tóc chưa phải là viền.
          if (back >= 6) break;
          edge = null;
          back = solid = 0;
        } else if (edge == null) {
          cloth = c > .5 ? cloth + 1 : 0;
          if (cloth >= 4) break;
        }
        was = b;
      }
      at[k] = edge == null || back < 2 ? -1 : edge / m.fs;
      if (at[k] > 0) {
        // Ngay ngoài viền phải rõ ràng là nền.
        var s = 0.0, n = 0;
        for (var r = edge! + m.fs * .05; r < edge + m.fs * .17; r += step) {
          final (x, y) = m.at(angle, r);
          if (look(x, y) case (final b, _)) {
            s += b;
            n++;
          }
        }
        if (n > 0) {
          clear += s / n;
          seen++;
        }
      }
      gap[k] = at[k] < 0 ? 0 : end / m.fs - at[k];
    }
    // Một hai hướng lạc hẳn hai bên thường là do nhận nhầm.
    final out = Uint8List(bytes);
    for (var k = 0; k < rays; k++) {
      final near = [for (var d = -2; d <= 2; d++) at[(k + d + rays) % rays]], hit = [for (final v in near) if (v >= 0) v]..sort();
      final v = hit.length < 3 ? -1.0 : at[k] < 0 ? hit[hit.length ~/ 2] : at[k].clamp(hit[hit.length ~/ 2] * .9, hit[hit.length ~/ 2] * 1.35);
      out[k] = v < 0 ? _none : (v / _far * 254).round().clamp(0, 254);
      out[rays + k] = ([for (var d = -1; d <= 1; d++) gap[(k + d + rays) % rays]].reduce(math.min) * 255).round().clamp(0, 255);
    }
    final edge = HeadEdge(out);
    return seen > 0 && clear / seen > .83 && edge.rough < .34 ? edge : _loose(m, at, gap)._snug(m, w, h, look, pixels);
  }

  static HeadEdge _loose(HeadFrame m, Float64List at, Float64List gap) {
    final r = Float64List(rays), out = Uint8List(bytes)..[rays * 2] = 255;
    for (var k = 0; k < rays; k++) {
      final angle = k * 2 * math.pi / rays, a = math.cos(angle) / .74, b = math.sin(angle) / (m.half / m.fs * 1.08), like = 1 / math.sqrt(a * a + b * b);
      final hit = [for (var d = -6; d <= 6; d++) if (at[(k + d + rays) % rays] case final v when v >= 0) v]..sort();
      r[k] = hit.isEmpty ? like : hit[hit.length ~/ 2].clamp(like * .97, like * 1.25);
      out[k] = hit.length < 7 ? _none : 0;
      out[rays + k] = ([for (var d = -3; d <= 3; d++) gap[(k + d + rays) % rays]].reduce(math.min) * 255).round().clamp(0, 255);
    }
    for (var k = 0; k < rays; k++) {
      var s = 0.0;
      for (var d = -5; d <= 5; d++) {
        s += r[(k + d + rays) % rays] / 11;
      }
      if (out[k] != _none) out[k] = (s / _far * 254).round().clamp(0, 254);
    }
    return HeadEdge(out);
  }

  /// Viền ôm rộng cuốn theo cả một vành nền: thu đầu lại là vành ấy hiện thành cái vòng quanh đầu.
  /// Kéo viền sát vào: đi dọc từng hướng, so màu với phần chắc là đầu và phần chắc là nền ở gần đó, rồi chọn đường viền
  /// liền mạch hợp nhất. Chỗ tóc trùng màu nền thì không phân được, nhưng ở đó có lệch cũng không ai thấy.
  HeadEdge _snug(HeadFrame m, int w, int h, (double, double)? Function(double x, double y) look, Uint8List? px) {
    if (px == null || m.fs < 12) return this;
    const n = rays, steps = 30, low = .68, high = 1.04;
    (double, double, double)? color(int k, double r) {
      final (x, y) = m.at((k % n) * 2 * math.pi / n, r);
      final a = x.round(), b = y.round();
      if (a < 1 || b < 1 || a >= w - 1 || b >= h - 1) return null;
      var s0 = 0, s1 = 0, s2 = 0;
      for (final o in [(b * w + a) * 4, (b * w + a - 1) * 4, (b * w + a + 1) * 4, ((b - 1) * w + a) * 4, ((b + 1) * w + a) * 4]) {
        s0 += px[o];
        s1 += px[o + 1];
        s2 += px[o + 2];
      }
      return (s0 / 5, s1 / 5, s2 / 5);
    }

    final rim = [for (var k = 0; k < n; k++) raw[k] == _none ? -1.0 : raw[k] / 254 * _far * m.fs];
    final inside = <List<(double, double, double)>>[], outside = <List<(double, double, double)>>[];
    for (var k = 0; k < n; k++) {
      final r = rim[k];
      inside.add([
        if (r > 0)
          for (final q in const [.4, .5, .6, .68, .75])
            if (color(k, r * q) case final c?) c,
      ]);
      outside.add([
        if (r > 0)
          for (final q in const [1.06, 1.12, 1.2, 1.3])
            if ((look(m.at(k * 2 * math.pi / n, r * q).$1, m.at(k * 2 * math.pi / n, r * q).$2)?.$1 ?? 0) > .6)
              if (color(k, r * q) case final c?) c,
      ]);
    }
    double apart((double, double, double) c, List<(double, double, double)> set) {
      var a = 1e9, b = 1e9;
      for (final s in set) {
        final d = (c.$1 - s.$1) * (c.$1 - s.$1) + (c.$2 - s.$2) * (c.$2 - s.$2) + (c.$3 - s.$3) * (c.$3 - s.$3);
        if (d < a) {
          b = a;
          a = d;
        } else if (d < b) {
          b = d;
        }
      }
      return a + b;
    }

    // Giá phải trả nếu viền ở hướng k nằm tại nấc j.
    final cost = [for (var k = 0; k < n; k++) Float64List(steps)];
    for (var k = 0; k < n; k++) {
      if (rim[k] < 0) continue;
      final head = [for (var d = -8; d <= 8; d += 2) ...inside[(k + d + n) % n]], wall = [for (var d = -10; d <= 10; d += 2) ...outside[(k + d + n) % n]];
      if (head.length < 8 || wall.length < 8) continue;
      final like = Float64List(steps);
      for (var j = 0; j < steps; j++) {
        final r = rim[k] * (low + (high - low) * (j + .5) / steps);
        final c = color(k, r);
        if (c == null) continue;
        final a = apart(c, head) + 60, b = apart(c, wall) + 60;
        final (x, y) = m.at(k * 2 * math.pi / n, r);
        // Trên 0 = giống nền.
        like[j] = (a - b) / (a + b) + .5 * ((look(x, y)?.$1 ?? .5) - .5);
      }
      var s = 0.0;
      for (var j = steps - 1; j >= 0; j--) {
        s -= like[j];
        cost[k][j] = s;
      }
    }
    // Đường khép kín rẻ nhất, hai hướng kề nhau không lệch nhiều.
    var sum = Float64List(steps);
    final from = <Int32List>[];
    for (var t = 0; t < n * 2; t++) {
      final next = Float64List(steps), way = Int32List(steps);
      for (var j = 0; j < steps; j++) {
        var best = double.infinity;
        for (var d = -3; d <= 3; d++) {
          final i = j + d;
          if (i < 0 || i >= steps) continue;
          final v = sum[i] + .22 * d * d;
          if (v < best) {
            best = v;
            way[j] = i;
          }
        }
        next[j] = best + cost[t % n][j];
      }
      sum = next;
      from.add(way);
    }
    var j = 0;
    for (var i = 1; i < steps; i++) {
      if (sum[i] < sum[j]) j = i;
    }
    final out = Uint8List.fromList(raw)..[n * 2] = 110;
    for (var t = n * 2 - 1; t >= n ~/ 2; t--) {
      final k = t % n;
      if (t < n + n ~/ 2 && rim[k] >= 0) {
        final r = rim[k] * (low + (high - low) * j / steps);
        out[k] = (r / m.fs / _far * 254).round().clamp(0, 254);
        out[n + k] = (raw[n + k] + (rim[k] - r) / m.fs * 255).round().clamp(0, 255);
      }
      j = from[t][j];
    }
    return HeadEdge(out);
  }

  /// Kéo viền ở từng hướng vào còn [keep] phần (1 = giữ nguyên), khi đã biết chắc vành ngoài là nền.
  void pull(List<double> keep) {
    for (var k = 0; k < rays; k++) {
      if (raw[k] == _none) continue;
      final v = (raw[k] * keep[k]).round();
      raw[rays + k] = math.min(255, raw[rays + k] + ((raw[k] - v) / 254 * _far * 255).round());
      raw[k] = v;
    }
  }

  /// Chỗ gãy lớn nhất của viền (theo bề rộng mặt) giữa hai hướng gần nhau đều giáp nền.
  double get rough {
    var most = 0.0;
    for (var k = 0; k < rays; k++) {
      final a = raw[k], b = raw[(k + 2) % rays];
      if (a != _none && b != _none) most = math.max(most, (a - b).abs() / 254 * _far);
    }
    return most;
  }

  /// Cùng một cái đầu, chỉ khác chỗ đặt tâm và cỡ: viền này phải nới [a], dời ([b], [c]) (theo hai trục của đầu) thì trùng với [o].
  /// Tâm lấy theo khuôn mặt, mà mặt quay ngang hay khuất bóng thì dò được lúc này lúc khác; so thẳng là tưởng đầu đổi hình.
  (double, double, double) fit(HeadEdge o) {
    final at = [for (var k = 0; k < rays; k++) if (raw[k] != _none && o.raw[k] != _none) (k * 2 * math.pi / rays, (o.raw[k] - raw[k]) / 254 * _far)];
    if (at.length < rays / 3) return (0, 0, 0);
    var a = 0.0, b = 0.0, c = 0.0;
    for (var pass = 0; pass < 5; pass++) {
      final m = Float64List(9), v = Float64List(3);
      for (final (angle, d) in at) {
        final f = [1.0, math.cos(angle), math.sin(angle)], w = 1 / math.max(.015, (d - a - b * f[1] - c * f[2]).abs());
        for (var i = 0; i < 3; i++) {
          v[i] += w * f[i] * d;
          for (var j = 0; j < 3; j++) {
            m[i * 3 + j] += w * f[i] * f[j];
          }
        }
      }
      for (var i = 0; i < 3; i++) {
        m[i * 4] += at.length * .4;
      }
      double det(double p, double q, double r, double s, double t, double u, double x, double y, double z) => p * (t * z - u * y) - q * (s * z - u * x) + r * (s * y - t * x);
      final all = det(m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8]);
      a = (det(v[0], m[1], m[2], v[1], m[4], m[5], v[2], m[7], m[8]) / all).clamp(-.2, .2);
      b = (det(m[0], v[0], m[2], m[3], v[1], m[5], m[6], v[2], m[8]) / all).clamp(-.35, .35);
      c = (det(m[0], m[1], v[0], m[3], m[4], v[1], m[6], m[7], v[2]) / all).clamp(-.35, .35);
    }
    return (a, b, c);
  }

  /// Nới [a], dời ([b], [c]), rồi nhân cỡ với [k].
  HeadEdge moved(double a, double b, double c, [double k = 1]) {
    final out = Uint8List.fromList(raw);
    for (var i = 0; i < rays; i++) {
      if (raw[i] == _none) continue;
      final angle = i * 2 * math.pi / rays, r = (raw[i] / 254 * _far + a + b * math.cos(angle) + c * math.sin(angle)) * k;
      out[i] = (r / _far * 254).round().clamp(0, 254);
      out[rays + i] = (raw[rays + i] * k).round().clamp(0, 255);
    }
    return HeadEdge(out);
  }

  /// Khác [o] bao nhiêu (trung bình theo hướng, tính bằng phần của bán kính). 1 = không so được.
  double unlike(HeadEdge o) {
    var s = 0.0, n = 0;
    for (var k = 0; k < rays; k++) {
      if (raw[k] == _none || o.raw[k] == _none) continue;
      s += (raw[k] - o.raw[k]).abs() / math.max(1, o.raw[k]);
      n++;
    }
    return n < rays / 4 ? 1 : s / n;
  }

  /// Lấy mức ở giữa của vài khung liền nhau, theo từng hướng: khung nào nhận nhầm thì bị bỏ qua.
  static HeadEdge middle(List<HeadEdge> all) {
    if (all.length < 3) return all.first;
    final out = Uint8List(bytes);
    for (var k = 0; k < rays; k++) {
      final v = [for (final e in all) e.raw[k]]..sort(), m = v[v.length ~/ 2];
      out[k] = m;
      final g = [for (final e in all) if (e.raw[k] != _none) e.raw[rays + k]]..sort();
      out[rays + k] = m == _none || g.isEmpty ? 0 : g[g.length ~/ 2];
    }
    final loose = [for (final e in all) e.raw[rays * 2]]..sort();
    out[rays * 2] = loose[loose.length ~/ 2];
    return HeadEdge(out);
  }

  /// Trộn viền của vài khung gần nhau, để viền không rung.
  static HeadEdge mix(List<(HeadEdge, double)> all) {
    if (all.length == 1) return all.first.$1;
    final out = Uint8List(bytes);
    for (var k = 0; k < rays; k++) {
      var s = 0.0, n = 0.0, none = 0.0, g = 0.0;
      for (final (e, w) in all) {
        e.raw[k] == _none ? none += w : s += e.raw[k] * w;
        if (e.raw[k] == _none) continue;
        n += w;
        g += e.raw[rays + k] * w;
      }
      out[k] = none > n ? _none : (s / n).round().clamp(0, 254);
      out[rays + k] = none > n ? 0 : (g / n).round().clamp(0, 255);
    }
    out[rays * 2] = (all.fold(0.0, (s, e) => s + e.$1.raw[rays * 2] * e.$2) / all.fold(0.0, (s, e) => s + e.$2)).round().clamp(0, 255);
    return HeadEdge(out);
  }
}

/// Lớp đầu đặt lên một khung hình cụ thể.
class HeadLayer {
  HeadLayer(HeadEdge edge, this.m, [this.face, this._w = 0, this._h = 0])
      : loose = edge.raw[HeadEdge.rays * 2] / 255 {
    const n = HeadEdge.rays;
    final w = _w, h = _h, hit = [for (var k = 0; k < n; k++) edge.raw[k] != HeadEdge._none];
    final far = [for (var k = 0; k < n; k++) w > 0 ? m.away(k * 2 * math.pi / n, w, h) : double.infinity];
    for (var k = 0; k < n; k++) {
      // Chỗ không gặp nền: mượn khoảng cách của hướng gần nhất để viền không gãy.
      var r = double.nan;
      for (var d = 0; d <= n ~/ 2 && r.isNaN; d++) {
        for (final j in {(k + d) % n, (k - d + n) % n}) {
          if (hit[j]) r = edge.raw[j] / 254 * HeadEdge._far;
        }
      }
      _r[k] = (r.isNaN ? 1.0 : r) * m.fs;
      _gap[k] = edge.raw[n + k] / 255 * m.fs;
    }
    // Đỉnh tóc chạm hay bị mép khung xén một chút: phía sau vẫn là nền, phần bị xén tự nối theo màu tóc sát mép.
    // Xén nhiều quá thì thôi, để đầu liền với mép.
    final cut = [for (var k = 0; k < n; k++) !hit[k] && math.sin(k * 2 * math.pi / n) > .25 && far[k] < _r[k] + soft * 2 + m.fs * .15 ? 1 - smoothstep(.22, .36, (_r[k] - far[k]) / m.fs) : 0.0];
    for (var k = 0; k < n; k++) {
      if (cut[k] > 0) {
        // Tóc còn kéo tới tận mép. Nối tròn giữa hai hướng còn thấy viền ở hai bên, mép khung hình thẳng nên theo sát nó thì đỉnh đầu lòi góc.
        final a = [for (var d = 1; d < n; d++) if (hit[(k - d + n) % n]) d].firstOrNull, b = [for (var d = 1; d < n; d++) if (hit[(k + d) % n]) d].firstOrNull;
        if (a != null && b != null) {
          double at(int j) => edge.raw[j % n] / 254 * HeadEdge._far * m.fs;
          _r[k] = (at(k - a + n) * b + at(k + b) * a) / (a + b);
        }
        _r[k] = math.min(math.max(_r[k], far[k] + soft), _r[k] + m.fs * .04);
      }
      var s = 0.0;
      for (var d = -2; d <= 2; d++) {
        final j = (k + d + n) % n;
        s += const [.4, .25, .05][d.abs()] * (hit[j] ? 1 : cut[j]);
      }
      _open[k] = hit[k] || cut[k] > 0 ? smoothstep(.35, .95, s) : 0;
    }
    // Khuôn mặt (cả chóp mũi) luôn nằm trong lớp đầu.
    if (this.face case final face?) {
      for (final i in _rim) {
        final (angle, r) = m.polar(face.u(i) * w, face.v(i) * h);
        final x = angle / (2 * math.pi) % 1 * n, k = x.floor() % n;
        for (final j in [k, (k + 1) % n]) {
          _r[j] = math.max(_r[j], r + m.fs * .015);
        }
      }
    }
    // Vá chỗ lõm hẹp: hụt vào trong là cắt mất tóc, dư ra một chút nền thì không ai thấy.
    final was = Float32List.fromList(_r);
    double top(int k, int dir) => [for (var d = 0; d <= 6; d++) was[(k + d * dir + n) % n]].reduce(math.max);
    final full = [for (var k = 0; k < n; k++) math.max(was[k], math.min(top(k, 1), top(k, -1)))];
    for (var k = 0; k < n; k++) {
      _r[k] = math.max(was[k], full[k] * .5 + (full[(k + 1) % n] + full[(k - 1 + n) % n]) * .25);
      _gap[k] = math.max(0, _gap[k] - (_r[k] - was[k]));
    }
    // Khoảng trống dừng ở mép khung hình thì sau đó vẫn là nền, không phải người.
    if (w > 0) {
      for (var k = 0; k < n; k++) {
        final end = [for (var d = -3; d <= 3; d++) far[(k + d + n) % n]].reduce(math.min);
        if (cut[k] > 0 || hit[k] && _r[k] + _gap[k] > end - m.fs * .14) _gap[k] = m.fs;
      }
    }
    // Sát vai, sát người khác: phía sau tóc là vai chứ không phải tường. Ở đó đầu và thân đi liền nhau, không tách lớp.
    // Mấy hướng bên cạnh chạm vai thì hướng này cũng coi là sát vai, kẻo vai áo bị khuyết một góc.
    double room(int k) => [for (var d = -4; d <= 4; d++) _open[(k + d + n) % n] > 0 ? _gap[(k + d + n) % n] + d.abs() * m.fs * .05 : m.fs * .1 * d.abs()].reduce(math.min);
    final near = [for (var k = 0; k < n; k++) _open[k] * smoothstep(m.fs * .1, m.fs * .38, room(k))];
    for (var k = 0; k < n; k++) {
      _open[k] = 0;
      for (var d = -3; d <= 3; d++) {
        _open[k] += near[(k + d + n) % n] * const [.22, .19, .13, .07][d.abs()];
      }
      _open[k] = smoothstep(.4, .65, _open[k]);
    }
    if (face?.free case final free?) {
      for (var k = 0; k < n; k++) {
        _open[k] *= free[k];
      }
    }
  }

  /// Vành mặt, sống mũi, môi, cằm.
  static const _rim = [10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365, 379, 378, 400, 377, 152, 148, 176, 149, 150, 136, 172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109, 1, 4, 5, 6, 9, 151, 0, 17, 164, 200];

  final HeadFrame m;
  final FaceInfo? face;
  final double _w, _h;

  /// 0 = viền bám sát, 1 = viền ôm rộng.
  final double loose;
  Float32List? _was;
  final _r = Float32List(HeadEdge.rays), _open = Float32List(HeadEdge.rays), _gap = Float32List(HeadEdge.rays);

  /// Viền thật nằm trong dải này: trong [inner] chắc chắn là đầu, ngoài [outer] chắc chắn là nền.
  double get soft => m.fs * (.035 + .03 * loose);

  double radius(int k) => _r[k % HeadEdge.rays];
  double open(int k) => _open[k % HeadEdge.rays];

  /// Ở hướng [angle]: viền cách tâm bao xa, và có thật là giáp nền không (0..1).
  (double, double) edge(double angle) {
    final x = (angle / (2 * math.pi) % 1) * HeadEdge.rays, i = x.floor() % HeadEdge.rays, j = (i + 1) % HeadEdge.rays, k = x - x.floor();
    return (_r[i] * (1 - k) + _r[j] * k, _open[i] * (1 - k) + _open[j] * k);
  }

  double _bare(double angle) {
    final x = (angle / (2 * math.pi) % 1) * HeadEdge.rays, i = x.floor() % HeadEdge.rays, k = x - x.floor();
    return _gap[i] * (1 - k) + _gap[(i + 1) % HeadEdge.rays] * k;
  }

  /// Ở tia [k], ngoài viền còn bao nhiêu điểm ảnh nền trống trước khi chạm người hay mép khung.
  double gap(int k) => _gap[k % HeadEdge.rays];

  bool get any => _open.any((v) => v > 0);

  /// Phần của lớp đầu ở điểm (x, y) của hình gốc: 1 = đầu, 0 = nền.
  double cover(double x, double y) {
    final (angle, r) = m.polar(x, y);
    if (r > m.fs * 1.7) return 0;
    final (e, open) = edge(angle);
    return (1 - open * smoothstep(e, e + soft * 2, r)) * (1 - smoothstep(m.fs * 1.4, m.fs * 1.7, r));
  }

  /// Biết chắc người ở đâu ([who]: 1 = người): hướng nào ngay ngoài viền là vai, là tay thì ở đó không tách đầu ra.
  void lean(double Function(double x, double y) who) {
    const n = HeadEdge.rays;
    _was = Float32List.fromList(_open);
    final free = [
      for (var k = 0; k < n; k++)
        () {
          var top = 0.0;
          for (final d in const [.06, .12, .18, .24]) {
            final (x, y) = m.at(k * 2 * math.pi / n, _r[k] + soft * 2 + m.fs * d);
            if (_w <= 0 || x >= 0 && y >= 0 && x < _w && y < _h) top = math.max(top, who(x, y));
          }
          return 1 - smoothstep(.25, .7, top);
        }(),
    ];
    for (var k = 0; k < n; k++) {
      var low = 1.0;
      for (var d = -3; d <= 3; d++) {
        low = math.min(low, free[(k + d + n) % n] + d.abs() * .25);
      }
      _open[k] *= math.max(0, low);
    }
  }

  /// Phần của điểm (x, y) thuộc chỗ đầu đứng lúc đầu mà phía sau là nền trống: đầu dời đi thì chỗ này là nền.
  double gone(double x, double y) {
    final (angle, r) = m.polar(x, y);
    final (e, open) = edge(angle);
    final rim = e + soft * 2, free = math.max(0.0, _bare(angle) - soft * 2);
    var skin = 0.0;
    if (_was case final was? when r < rim) {
      // Trong viền cũ là da, là tóc: đầu dời đi rồi thì không để sót, dù sát vai.
      final x = (angle / (2 * math.pi) % 1) * HeadEdge.rays, i = x.floor() % HeadEdge.rays, k = x - x.floor();
      skin = smoothstep(0, .5, was[i] * (1 - k) + was[(i + 1) % HeadEdge.rays] * k) * (1 - smoothstep(e + soft, rim, r));
    }
    return math.max(skin, open * (1 - smoothstep(rim + math.min(m.fs * .05, free * .2), rim + math.max(soft, math.min(m.fs * .2, free * .6)), r)));
  }

  /// Phần ảnh mà khối đầu (và quầng sát viền) đang che: chỗ cần vẽ lại nền.
  /// [back] = độ chắc của nền ở một điểm: tóc còn thò ra ngoài viền cũng phải bỏ, sót lại thì nền vẽ ra bị ám màu tóc.
  void hide(Float32List mask, int w, int h, {double? Function(double x, double y)? back, bool wide = false}) {
    final far = m.fs * 1.9, hair = <(int, int)>[];
    final int d = math.max(1, (m.fs * .05).round());
    for (var y = math.max(0, (m.cy - far).floor()); y < math.min(h, (m.cy + far).ceil()); y++) {
      for (var x = math.max(0, (m.cx - far).floor()); x < math.min(w, (m.cx + far).ceil()); x++) {
        final (angle, r) = m.polar(x.toDouble(), y.toDouble());
        final (e, open) = edge(angle);
        if (r < e + (soft * 2 + (wide ? math.max(m.fs * .09, math.min(m.fs * .2, _bare(angle) * .6)) : m.fs * .09)) * open) {
          mask[y * w + x] = 1;
        } else if (back != null && open > .5 && r < e + m.fs * .3 && x % d == 0 && y % d == 0 && (back(x.toDouble(), y.toDouble()) ?? 1) < .7) {
          hair.add((x, y));
        }
      }
    }
    for (final (hx, hy) in hair) {
      for (var y = math.max(0, hy - d); y <= math.min(h - 1, hy + d); y++) {
        final int a = math.max(0, hx - d), b = math.min(w - 1, hx + d);
        mask.fillRange(y * w + a, y * w + b + 1, 1);
      }
    }
  }

  /// Phần nền bù phủ quá viền thêm một dải cho tan dần, để quầng sáng quanh đầu cũ không ở lại thành vệt.
  double get fade => m.fs * (.13 - .07 * loose);

  /// Chỗ nền lộ ra khi đầu nhỏ lại: kéo giãn phần nền ngay ngoài viền vào. Trả về điểm lấy màu và mức bù (0..1).
  (double, double, double) behind(double x, double y, int w, int h) {
    final (angle, r) = m.polar(x, y);
    final (e, open) = edge(angle);
    final rim = e + soft * 2;
    if (open <= 0 || r >= rim + fade) return (x, y, 0);
    final (tx, ty) = m.at(angle, reach(angle, rim, r, w, h));
    return (tx, ty, open * (1 - smoothstep(rim, rim + fade, r)));
  }

  /// Khoảng cách để lấy màu bù cho điểm cách tâm [r], không vượt ra ngoài khung hay chạm vai áo.
  double reach(double angle, double rim, double r, int w, int h) {
    final (dx, dy) = m.at(angle, 1);
    final vx = dx - m.cx, vy = dy - m.cy;
    final room = math.min(vx.abs() < 1e-6 ? double.infinity : ((vx > 0 ? w - 1.5 : .5) - m.cx) / vx, vy.abs() < 1e-6 ? double.infinity : ((vy > 0 ? h - 1.5 : .5) - m.cy) / vy) - rim;
    final most = math.max(0.0, math.min(room, _bare(angle) * .85 - soft * 2)), out = rim + fade;
    // Ở mép dải tan dần thì lấy đúng chỗ của nó; càng vào trong càng đi chậm: nền giãn ra, không lặp lại hình.
    final d = fade + (out - r) * .2, want = r >= out ? r - rim : d;
    return rim + (most <= 0 ? 0 : most * (1 - math.exp(-want / most)));
  }
}
