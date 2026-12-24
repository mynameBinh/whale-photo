import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'raster.dart';

/// Chọn vật bằng một cú chạm hoặc một nét khoanh (bộ tách vật MobileSAM).

/// Gợi ý của người dùng tại (u, v) 0..1. kind: 1 = thuộc vật, 0 = không thuộc,
/// 2 / 3 = góc trên trái / dưới phải của khung bao vật.
class Hint {
  const Hint(this.u, this.v, [this.kind = 1]);
  final double u, v;
  final int kind;
}

/// Ảnh đã được mô hình "đọc" (dùng lại cho mọi lần chạm trên ảnh đó).
class SeenImage {
  SeenImage(this.embedding, this.w, this.h);
  final Float32List embedding;
  final int w, h;
}

/// Một phương án vùng chọn: độ chắc (logit) trên lưới nhỏ [w]×[h] phủ toàn ảnh.
class ObjectMask {
  ObjectMask(this.logits, this.w, this.h, this.gridW, this.gridH, this.score, this.fraction);
  final Float32List logits;
  final int w, h;

  /// Cỡ ảnh tính theo ô lưới (có thể lẻ).
  final double gridW, gridH, score, fraction;

  /// Mặt nạ 0/1 ở cỡ ảnh [ow]×[oh].
  Float32List at(int ow, int oh) {
    final out = Float32List(ow * oh);
    for (var y = 0; y < oh; y++) {
      final gy = (y + .5) * gridH / oh - .5;
      for (var x = 0; x < ow; x++) {
        // Lấy rộng tay một chút: sót mép vật lộ hơn là lấn vài điểm nền.
        if (sampleBilinear(logits, w, h, (x + .5) * gridW / ow - .5, gy) > -.8) out[y * ow + x] = 1;
      }
    }
    return out;
  }
}

/// Ảnh thu về cạnh dài 1024, kênh cuối, 0..255.
(Float32List, int, int) samInput(RgbaImage img) {
  final k = 1024 / math.max(img.width, img.height);
  final w = (img.width * k).round(), h = (img.height * k).round();
  final out = Float32List(w * h * 3);
  final p = Planes.of(img);
  final rad = k < 1 ? (.5 / k).floor() : 0;
  for (var c = 0; c < 3; c++) {
    final s = rad > 0 ? boxBlur(p.ch[c], p.w, p.h, rad) : p.ch[c];
    final q = resizePlane(s, p.w, p.h, w, h);
    for (var i = 0; i < q.length; i++) {
      out[i * 3 + c] = q[i] * 255;
    }
  }
  return (out, w, h);
}

/// Đọc 4 mặt nạ 256×256 của mô hình thành các phương án sạch, xếp từ hẹp đến rộng.
List<ObjectMask> decodeObjects(Float32List low, Float32List iou, int w, int h, List<Hint> hints) {
  const g = 256;
  final gw = w / 4, gh = h / 4;
  final lw = gw.ceil().clamp(1, g), lh = gh.ceil().clamp(1, g), n = lw * lh;
  final found = <ObjectMask>[];
  for (var k = 0; k < iou.length; k++) {
    final m = Float32List(n);
    var hi = 0, lo = 0;
    for (var y = 0; y < lh; y++) {
      for (var x = 0; x < lw; x++) {
        final v = low[k * g * g + y * g + x];
        m[y * lw + x] = v;
        if (v > 1) hi++;
        if (v > -1) lo++;
      }
    }
    final area = _tidy(m, lw, lh, hints);
    if (area < 6) continue;
    final frac = area / n;
    var edges = 0;
    bool side(Iterable<int> idx) {
      var c = 0, t = 0;
      for (final i in idx) {
        t++;
        if (m[i] > 0) c++;
      }
      return c > t * .5;
    }

    if (side([for (var x = 0; x < lw; x++) x])) edges++;
    if (side([for (var x = 0; x < lw; x++) (lh - 1) * lw + x])) edges++;
    if (side([for (var y = 0; y < lh; y++) y * lw])) edges++;
    if (side([for (var y = 0; y < lh; y++) y * lw + lw - 1])) edges++;
    // Vật cần xóa hiếm khi chiếm nửa ảnh hay ôm hết mép ảnh: đó thường là nền.
    final score = iou[k] * .7 + (lo == 0 ? 0 : hi / lo) * .5 - math.max(0, frac - .35) * 1.2 - (edges >= 2 ? .25 * edges : 0);
    found.add(ObjectMask(m, lw, lh, gw, gh, score, frac));
  }
  found.sort((a, b) => b.score.compareTo(a.score));
  final keep = <ObjectMask>[];
  for (final m in found) {
    if (keep.every((o) => overlap(o.logits, m.logits) < .86)) keep.add(m);
  }
  keep.sort((a, b) => a.fraction.compareTo(b.fraction));
  return keep;
}

/// Phương án nên chọn trước. Ưu tiên cả vật hơn một phần của vật khi hai bên chắc gần bằng nhau;
/// nếu biết dáng người ([person], cùng lưới) và một phương án trùng khớp thì chọn cả người.
int bestObject(List<ObjectMask> m, {Float32List? person}) {
  if (person != null) {
    var bi = -1, bv = .55;
    for (var i = 0; i < m.length; i++) {
      final v = overlap(m[i].logits, person);
      if (v > bv) {
        bv = v;
        bi = i;
      }
    }
    if (bi >= 0) return bi;
  }
  var best = 0;
  for (var i = 1; i < m.length; i++) {
    if (m[i].score > m[best].score - .06) best = i;
  }
  return best;
}

/// Tỉ lệ phần chung / phần gộp của hai vùng (điểm > 0 là thuộc vùng).
double overlap(Float32List a, Float32List b) {
  var i = 0, u = 0;
  for (var k = 0; k < a.length; k++) {
    final x = a[k] > 0, y = b[k] > 0;
    if (x && y) i++;
    if (x || y) u++;
  }
  return u == 0 ? 0 : i / u;
}

/// Bỏ mảnh vụn, lấp lỗ nhỏ. Trả về diện tích còn lại.
int _tidy(Float32List m, int w, int h, List<Hint> hints) {
  final (lab, sizes) = components(w, h, (i) => m[i] > 0);
  if (sizes.isEmpty) return 0;
  final main = sizes.reduce(math.max);
  final asked = <int>{};
  for (final t in hints.where((t) => t.kind == 1)) {
    final cx = (t.u * w).floor(), cy = (t.v * h).floor();
    for (var dy = -2; dy <= 2; dy++) {
      for (var dx = -2; dx <= 2; dx++) {
        final x = cx + dx, y = cy + dy;
        if (x >= 0 && y >= 0 && x < w && y < h && lab[y * w + x] > 0) asked.add(lab[y * w + x]);
      }
    }
  }
  final base = asked.isEmpty ? main : asked.map((l) => sizes[l - 1]).reduce(math.max);
  var area = 0;
  for (var i = 0; i < m.length; i++) {
    final l = lab[i];
    if (l == 0) continue;
    if (asked.contains(l) || sizes[l - 1] > base * .15) {
      area++;
    } else {
      m[i] = -20;
    }
  }
  final (hl, hs) = components(w, h, (i) => m[i] <= 0);
  final open = <int>{for (var x = 0; x < w; x++) ...[hl[x], hl[(h - 1) * w + x]], for (var y = 0; y < h; y++) ...[hl[y * w], hl[y * w + w - 1]]};
  for (var i = 0; i < m.length; i++) {
    final l = hl[i];
    if (l > 0 && !open.contains(l) && hs[l - 1] < area * .06) {
      m[i] = 1;
      area++;
    }
  }
  return area;
}

/// Đánh số các vùng liền nhau (từ 1), kèm số điểm của từng vùng.
(Int32List, List<int>) components(int w, int h, bool Function(int i) on) {
  final lab = Int32List(w * h);
  final sizes = <int>[];
  final stack = <int>[];
  for (var s = 0; s < lab.length; s++) {
    if (lab[s] != 0 || !on(s)) continue;
    final id = sizes.length + 1;
    var c = 0;
    lab[s] = id;
    stack.add(s);
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      c++;
      final x = i % w;
      void go(int j) {
        if (lab[j] == 0 && on(j)) {
          lab[j] = id;
          stack.add(j);
        }
      }

      if (x > 0) go(i - 1);
      if (x < w - 1) go(i + 1);
      if (i >= w) go(i - w);
      if (i < w * (h - 1)) go(i + w);
    }
    sizes.add(c);
  }
  return (lab, sizes);
}

/// Nét vẽ của người dùng (tọa độ điểm ảnh): khoanh quanh vật, hay tô lên vật.
class Stroke {
  Stroke(this.points, this.radius);
  final List<(double, double)> points;
  final double radius;

  /// Nét khép kín, bao một vùng lớn hơn hẳn bề dày cọ.
  bool get isLoop {
    if (points.length < 8) return false;
    final (x0, y0, x1, y1) = box;
    final diag = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
    final (ax, ay) = points.first;
    final (bx, by) = points.last;
    final gap = math.sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by));
    return gap < diag * .28 && math.min(x1 - x0, y1 - y0) > radius * 3.2 && _polyArea.abs() > (x1 - x0) * (y1 - y0) * .35;
  }

  double get _polyArea {
    var a = 0.0;
    for (var i = 0, j = points.length - 1; i < points.length; j = i++) {
      a += points[j].$1 * points[i].$2 - points[i].$1 * points[j].$2;
    }
    return a / 2;
  }

  (double, double, double, double) get box {
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (final (x, y) in points) {
      x0 = math.min(x0, x);
      x1 = math.max(x1, x);
      y0 = math.min(y0, y);
      y1 = math.max(y1, y);
    }
    return (x0, y0, x1, y1);
  }

  /// Phần được tô; nét khoanh thì tính cả phần bên trong.
  Float32List fill(int w, int h, {bool close = true}) {
    final m = Float32List(w * h);
    var last = points.first;
    for (final p in points) {
      final d = math.sqrt((p.$1 - last.$1) * (p.$1 - last.$1) + (p.$2 - last.$2) * (p.$2 - last.$2));
      final steps = math.max(1, (d / math.max(1, radius * .4)).ceil());
      for (var i = 1; i <= steps; i++) {
        stampCircle(m, w, h, last.$1 + (p.$1 - last.$1) * i / steps, last.$2 + (p.$2 - last.$2) * i / steps, radius, soft: .05);
      }
      last = p;
    }
    if (close && isLoop) fillPolygon(m, w, h, [for (final p in points) p.$1], [for (final p in points) p.$2]);
    return m;
  }

  /// Gợi ý gửi cho bộ tách vật.
  List<Hint> hints(int w, int h) {
    final (x0, y0, x1, y1) = box;
    final pad = isLoop ? 0 : radius;
    Hint corner(double x, double y, int k) => Hint((x / w).clamp(0.0, 1.0), (y / h).clamp(0.0, 1.0), k);
    final frame = [corner(x0 - pad, y0 - pad, 2), corner(x1 + pad, y1 + pad, 3)];
    if (isLoop) return frame;
    final n = math.min(5, points.length);
    return [
      for (var i = 0; i < n; i++)
        if (points[((i + .5) * points.length / n).floor()] case final p) corner(p.$1, p.$2, 1),
      ...frame,
    ];
  }

  /// Vùng cuối cùng khi đã có phương án [found] của bộ tách vật. Null nếu nó không khớp ý người dùng.
  Float32List? snap(Float32List found, Float32List painted) {
    var both = 0, a = 0, b = 0;
    for (var i = 0; i < found.length; i++) {
      final x = found[i] > .5, y = painted[i] > .5;
      if (x) a++;
      if (y) b++;
      if (x && y) both++;
    }
    if (a == 0 || b == 0) return null;
    if (isLoop) return both > a * .8 && a > b * .12 ? found : null;
    // Tô lên vật: vật phải chứa phần lớn nét tô và không loang ra quá xa.
    if (both < b * .62 || a > b * 7) return null;
    return Float32List.fromList([for (var i = 0; i < found.length; i++) math.max(found[i], painted[i])]);
  }
}
