import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect, Size;

import 'select.dart';

/// Một vùng người dùng đã chọn trên ảnh: khung chữ nhật, nét vuốt, nét bớt, hoặc vật app tự tách.
/// Mỗi vùng đứng riêng nên dời khung hay bỏ cái nào cũng được. Toạ độ đều trong 0..1.
class MaskPart {
  MaskPart.box(Rect this.rect)
      : pts = const [],
        radius = 0,
        less = false,
        loop = false;

  /// [radius] theo bề ngang ảnh. [loop]: nét khoanh kín, lấy cả bên trong.
  MaskPart.stroke(this.pts, this.radius, {this.less = false, this.loop = false});

  /// Vật app tự tách.
  MaskPart.pick(Float32List mask, int w, int h)
      : pts = const [],
        radius = 0,
        less = false,
        loop = false {
    setPick(mask, w, h);
  }

  Rect? rect;
  final List<(double, double)> pts;
  final double radius;
  final bool less, loop;

  /// Vật tự tách: phần ảnh [area] phủ, mỗi điểm 0 hoặc 1.
  Uint8List? bits;
  int bw = 0, bh = 0, bx = 0, by = 0;
  Rect area = Rect.zero;

  void setPick(Float32List m, int w, int h) {
    var x0 = w, y0 = h, x1 = 0, y1 = 0;
    for (var y = 0, i = 0; y < h; y++) {
      for (var x = 0; x < w; x++, i++) {
        if (m[i] <= .5) continue;
        x0 = math.min(x0, x);
        x1 = math.max(x1, x + 1);
        y0 = math.min(y0, y);
        y1 = math.max(y1, y + 1);
      }
    }
    if (x1 <= x0) (x0, y0, x1, y1) = (0, 0, 1, 1);
    bx = x0;
    by = y0;
    bw = x1 - x0;
    bh = y1 - y0;
    bits = Uint8List(bw * bh);
    for (var y = 0; y < bh; y++) {
      for (var x = 0; x < bw; x++) {
        if (m[(y0 + y) * w + x0 + x] > .5) bits![y * bw + x] = 1;
      }
    }
    area = Rect.fromLTRB(x0 / w, y0 / h, x1 / w, y1 / h);
  }

  /// Tâm nút bỏ chọn trên ảnh cỡ [size] điểm màn hình: nằm ngoài vùng, cách mép [gap].
  /// Khung và vật: ngoài một góc. Nét vuốt: ngay sau điểm cuối. Sát mép ảnh thì sang chỗ khác còn trống.
  /// [taken]: các nút đã đặt, tránh nằm đè lên nhau.
  Offset crossAt(Size size, double gap, [Iterable<Offset> taken = const []]) {
    final spots = <Offset>[];
    if (pts.isEmpty) {
      final r = rect ?? area, a = gap * .8;
      final l = r.left * size.width, t = r.top * size.height, e = r.right * size.width, b = r.bottom * size.height;
      spots.addAll([Offset(e + a, t - a), Offset(l - a, t - a), Offset(e + a, b + a), Offset(l - a, b + a)]);
    } else {
      Offset at((double, double) p) => Offset(p.$1 * size.width, p.$2 * size.height);
      final end = at(pts.last), far = radius * size.width + gap;
      var from = at(pts.first);
      if (loop) {
        // Nét khoanh kín: hướng ra xa tâm.
        from = pts.fold(Offset.zero, (s, p) => s + at(p)) / pts.length.toDouble();
      } else {
        for (final p in pts.reversed) {
          from = at(p);
          if ((end - from).distance > gap * 1.5) break;
        }
      }
      final d = end - from, u = d.distance < 1 ? const Offset(.7, -.7) : d / d.distance;
      spots.addAll([for (final v in [u, Offset(u.dy, -u.dx), Offset(-u.dy, u.dx), -u]) end + v * far]);
    }
    bool fits(Offset o) => o.dx >= gap && o.dy >= gap && o.dx <= size.width - gap && o.dy <= size.height - gap;
    final m = math.min(gap, size.shortestSide / 2);
    Offset inside(Offset o) => Offset(o.dx.clamp(m, size.width - m), o.dy.clamp(m, size.height - m));
    bool free(Offset o) => taken.every((q) => (q - o).distance >= gap * 1.9);
    final ok = spots.where(fits).toList();
    if (ok.where(free).firstOrNull ?? spots.map(inside).where(free).firstOrNull case final o?) return o;
    // Chỗ nào cũng vướng: nhích dần ra tới khi trống.
    final base = inside(ok.firstOrNull ?? spots.first);
    for (var ring = 2; ring < 12; ring += 2) {
      for (var i = 0; i < 8; i++) {
        final o = inside(base + Offset.fromDirection(i * math.pi / 4, gap * ring));
        if (free(o)) return o;
      }
    }
    return base;
  }

  /// Nút x của từng vùng trong [parts] (nét bớt thì không có).
  static Map<MaskPart, Offset> crosses(List<MaskPart> parts, Size size, double gap) {
    final m = <MaskPart, Offset>{};
    for (final p in parts) {
      if (!p.less) m[p] = p.crossAt(size, gap, m.values);
    }
    return m;
  }

  /// Điểm (u, v) có nằm trong vùng không. [aspect] là rộng chia cao của ảnh; [slop] nới thêm, theo bề ngang.
  bool hit(double u, double v, double aspect, [double slop = 0]) {
    final p = Offset(u, v / aspect);
    if (rect case final r?) return Rect.fromLTRB(r.left, r.top / aspect, r.right, r.bottom / aspect).inflate(slop).contains(p);
    if (bits case final b?) {
      if (!area.contains(Offset(u, v))) return false;
      final x = ((u - area.left) / area.width * bw).floor().clamp(0, bw - 1), y = ((v - area.top) / area.height * bh).floor().clamp(0, bh - 1);
      return b[y * bw + x] == 1;
    }
    final q = [for (final (a, b) in pts) Offset(a, b / aspect)];
    if ((q.first - p).distance <= radius + slop) return true;
    var inside = false;
    for (var i = 0; i < q.length; i++) {
      final a = q[i], b = q[(i + 1) % q.length], d = b - a;
      if (i < q.length - 1) {
        final t = d == Offset.zero ? 0.0 : (((p - a).dx * d.dx + (p - a).dy * d.dy) / d.distanceSquared).clamp(0.0, 1.0);
        if ((a + d * t - p).distance <= radius + slop) return true;
      }
      if ((a.dy > p.dy) != (b.dy > p.dy) && p.dx < a.dx + (p.dy - a.dy) / d.dy * d.dx) inside = !inside;
    }
    return loop && inside;
  }

  /// Nhập vùng này vào mặt nạ [m] cỡ [w]×[h].
  void into(Float32List m, int w, int h) {
    if (rect case final r?) {
      final x0 = (r.left * w).round().clamp(0, w - 1), x1 = (r.right * w).round().clamp(x0 + 1, w);
      final y0 = (r.top * h).round().clamp(0, h - 1), y1 = (r.bottom * h).round().clamp(y0 + 1, h);
      for (var y = y0; y < y1; y++) {
        m.fillRange(y * w + x0, y * w + x1, 1);
      }
      return;
    }
    if (bits case final b?) {
      for (var y = 0; y < bh; y++) {
        for (var x = 0; x < bw; x++) {
          if (b[y * bw + x] == 1) m[(by + y) * w + bx + x] = 1;
        }
      }
      return;
    }
    final s = Stroke([for (final (u, v) in pts) (u * w, v * h)], radius * w).fill(w, h, close: loop);
    for (var i = 0; i < m.length; i++) {
      if (s[i] > 0) m[i] = less ? math.min(m[i], 1 - s[i]) : math.max(m[i], s[i]);
    }
  }

  /// Mặt nạ chung của các vùng theo thứ tự đã chọn; null khi chưa chọn gì.
  static Float32List? all(List<MaskPart> parts, int w, int h) {
    if (!parts.any((p) => !p.less)) return null;
    final m = Float32List(w * h);
    for (final p in parts) {
      p.into(m, w, h);
    }
    return m;
  }
}
