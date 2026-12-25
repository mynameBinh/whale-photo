import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'head.dart';
import 'inpaint.dart';
import 'matte.dart';
import 'people.dart';
import 'raster.dart';
import 'spatial.dart';
import 'vision.dart';

/// Nắn dáng người và khuôn mặt.
/// Mọi thanh kéo cộng dồn vào một trường dịch chuyển thưa (mỗi ô vài điểm ảnh), rồi ảnh chỉ lấy mẫu
/// lại một lần, nên kéo nhiều thanh cùng lúc vẫn nét và nhanh.

const faceShapeKeys = ['face', 'headSlim', 'head', 'jaw', 'cheek', 'chin', 'forehead', 'eyes', 'eyeGap', 'eyeTilt', 'brow', 'nose', 'noseLen', 'mouth', 'lips', 'smile'];
const bodyShapeKeys = ['slim', 'shoulder', 'trap', 'neck', 'chest', 'arms', 'forearm', 'waist', 'belly', 'hips', 'thigh', 'calf', 'legs'];

double _p(ParamMap m, String k, [double d = 0]) => m[k] ?? d;

bool faceShapeOn(ParamMap p) => anyParam(p, 'shape', (id, v) => v != 0 && faceShapeKeys.contains(id));
/// Những món làm đổi viền ngoài của đầu: cần biết đâu là người, đâu là nền.
/// Những món dời viền của thân người (chân dài thì giãn cả hình).
bool outlineShapeOn(ParamMap p) => anyParam(p, 'shape', (id, v) => v != 0 && id != 'legs' && bodyShapeKeys.contains(id));
const edgeShapeKeys = ['face', 'headSlim', 'head', 'jaw', 'cheek', 'chin', 'forehead'];
bool edgeShapeOn(ParamMap p) => anyParam(p, 'shape', (id, v) => v != 0 && edgeShapeKeys.contains(id));
bool bodyShapeOn(ParamMap p) => anyParam(p, 'shape', (id, v) => v != 0 && bodyShapeKeys.contains(id));

class Warp {
  Warp._(this.w, this.h, this._gw, this._gh, this._dx, this._dy, this._legs, this._shift, {this.heads = const [], this.base, this.backdrop, this.matte});

  /// Những cái đầu được nắn thành lớp riêng. Trong lớp thì dời theo [inside], nền phía sau chỉ dời theo [base].
  final List<HeadLayer> heads;

  /// Phần nắn áp cho nền (chỉ có dáng người). Chỉ dùng khi có [heads]; null = nền đứng yên.
  final Warp? base;

  /// Nền thật phía sau đầu nếu đã vẽ lại; chưa có thì kéo giãn nền sát viền.
  final List<ErasePatch>? backdrop;

  /// Người tách khỏi nền: thân dời theo [base], nền đứng yên hẳn. Null = thân và nền uốn chung.
  final Matte? matte;

  /// Cỡ ảnh vào.
  final int w, h, _gw, _gh;

  /// Điểm (x, y) của ảnh ra lấy màu ở (x + dx, y + dy) của ảnh vào; đơn vị: điểm ảnh.
  final Float32List? _dx, _dy;

  /// Kéo dài chân: (hông, độ dài đoạn chân, hệ số giãn).
  final (double, double, double)? _legs;

  /// Khung hình giữ nguyên chiều cao (video): cảnh nhích lên chừng này điểm ảnh để nhường chỗ cho chân dài ra.
  final double _shift;

  int get outH => _legs == null ? h : (h + _legs.$2 * (_legs.$3 - 1)).round();

  /// [step]: cỡ ô của lưới dịch chuyển (điểm ảnh), null = đủ mịn cho ảnh tĩnh.
  /// [room]: phần của đoạn chân dài thêm được đẩy lên trên đầu (0..1), chỉ dùng khi khung hình giữ nguyên cỡ.
  static Warp? of(ParamMap p, Analysis? ai, int w, int h, {double? step, double room = 0}) {
    if (ai == null) return null;
    final pose = ai.pose;
    final doFace = ai.faces.isNotEmpty && faceShapeOn(p), doBody = pose != null && bodyShapeOn(p);
    if (!doFace && !doBody) return null;
    // Đã có nền vẽ lại thì đầu là lớp riêng, nền không dời chút nào. Chưa có thì nắn liền một mạch như thường.
    final f = _Field(w, h, step), heads = <HeadLayer>[], drawn = _p(p, 'bokeh.amount') == 0 && _p(p, 'bokeh.bgLight') == 0 ? ai.backdrop : null;
    // Nền đã vẽ sau cả người thì phải tách cả người, dù chỉ nắn đầu.
    final matte = drawn == null ? null : ai.matte;
    if (doFace) {
      for (final (i, face) in ai.faces.indexed) {
        if (face.presence <= 0) continue;
        final own = paramsFor(p, 'shape', i), edge = face.edge;
        final head = edge == null || !edgeShapeOn(own) ? null : HeadLayer(edge, HeadFrame(face, w.toDouble(), h.toDouble()), face, w.toDouble(), h.toDouble());
        if (matte != null) head?.lean((x, y) => matte.at(x, y, w, h));
        if (drawn == null || head == null || !head.any || head.m.fs < 12) {
          _face(f, face, own, ai.faces, null);
        } else {
          heads.add(head);
          _face(f, face, own, ai.faces, head);
        }
      }
    }
    if (doBody) {
      _bodies(f, ai, p, matte != null);
    }
    (double, double, double)? legs;
    final leg = _p(p, 'shape.legs') / 100;
    if (doBody && leg != 0) {
      final hy = (pose.v(23) + pose.v(24)) / 2 * h, fy = math.min(h - 1.0, math.max(pose.v(27), pose.v(28)) * h);
      if (fy > hy + 8) legs = (hy, fy - hy, 1 + leg * .12);
    }
    if (!f.used && legs == null) return null;
    final shift = legs == null ? 0.0 : legs.$2 * (legs.$3 - 1) * room;
    Warp? base;
    if (heads.isEmpty && matte != null) {
      base = Warp._(w, h, f.gw, f.gh, f.dx, f.dy, legs, shift);
    } else if (heads.isNotEmpty) {
      // Phần còn lại: như trên nhưng không có những cái đầu đã tách lớp.
      final b = _Field(w, h, step);
      for (final (i, face) in ai.faces.indexed) {
        if (face.presence <= 0) continue;
        final own = paramsFor(p, 'shape', i);
        if (faceShapeOn(own) && (face.edge == null || !edgeShapeOn(own))) _face(b, face, own, ai.faces, null);
      }
      if (doBody) _bodies(b, ai, p, matte != null);
      if (b.used || legs != null) base = Warp._(w, h, b.gw, b.gh, b.used ? b.dx : null, b.used ? b.dy : null, legs, shift);
    }
    return Warp._(w, h, f.gw, f.gh, f.used ? f.dx : null, f.used ? f.dy : null, legs, shift, heads: heads, base: base, backdrop: drawn, matte: matte);
  }

  double _srcY(double y) {
    final l = _legs;
    if (l == null) return y;
    y += _shift;
    final (hy, span, k) = l;
    if (y < hy) return y;
    return y < hy + span * k ? hy + (y - hy) / k : y - span * (k - 1);
  }

  /// Chỗ sát mép khung: chỉ dời trong phần hình thật có, kẻo mép bị kéo thành vệt sọc.
  static double _inside(double at, double d, int size) {
    final room = d < 0 ? at : size - 1 - at, a = d.abs();
    if (room <= 0) return at;
    if (a < room * .3) return at + d;
    final q = a / room;
    return at + d / math.pow(1 + q * q * q * q, .25);
  }

  /// Nền ở điểm (x, y) của ảnh ra nằm ở đâu trên ảnh vào khi chỉ có người được nắn: chân dài thì cả cảnh giãn, còn lại đứng yên.
  (double, double) still(double x, double y) => (x, _srcY(y));

  /// Điểm trên ảnh ra (điểm ảnh) → điểm trên ảnh vào.
  (double, double) source(double x, double y) {
    if (heads.isEmpty && matte == null) return inside(x, y);
    final (a, b) = inside(x, y);
    if (heads.any((l) => l.cover(a, b) > .5)) return (a, b);
    final (u, v) = base?.inside(x, y) ?? (x, _srcY(y));
    return matte == null || matte!.at(u, v, w, h) > .5 ? (u, v) : (x, _srcY(y));
  }

  /// Điểm (x, y) của ảnh vào (thuộc người) nằm ở đâu trên ảnh ra; tọa độ tính từ mép ảnh.
  (double, double) placed(double x, double y) {
    var a = x, b = y;
    for (var i = 0; i < 5; i++) {
      final (sx, sy) = inside(a - .5, b - .5);
      a += x - sx - .5;
      b += y - sy - .5;
    }
    return (a, b);
  }

  /// Như [source] nhưng luôn coi điểm đó thuộc lớp đầu.
  (double, double) inside(double x, double y) {
    final yy = _srcY(y), dx = _dx, dy = _dy;
    if (dx == null || dy == null) return (x, yy);
    final gx = (x + .5) * _gw / w - .5, gy = (yy + .5) * _gh / h - .5;
    final u = sampleBilinear(dx, _gw, _gh, gx, gy), v = sampleBilinear(dy, _gw, _gh, gx, gy), a = _inside(x, u, w), b = _inside(yy, v, h);
    if (heads.isEmpty || a == x + u && b == yy + v) return (a, b);
    // Đầu đã tách lớp thì không có mép nào để giữ: dời trọn, kẻo đỉnh tóc sát mép bị níu lại thành chỏm nhọn.
    var k = 0.0;
    for (final l in heads) {
      final (angle, r) = l.m.polar(x + u, yy + v);
      if (r < l.m.fs * 1.7) k = math.max(k, l.edge(angle).$2 * (1 - smoothstep(l.m.fs * 1.4, l.m.fs * 1.7, r)));
    }
    return (a + (x + u - a) * k, b + (yy + v - b) * k);
  }

  /// Ảnh tĩnh có tách lớp đầu: nền giữ nguyên, chỗ đầu vừa rời đi được bù, rồi đặt đầu đã nắn lên.
  Planes _layered(Planes im) {
    var out = Planes(w, h, Float32List.fromList(im.r), Float32List.fromList(im.g), Float32List.fromList(im.b));
    final drawn = backdrop ?? const [];
    for (final b in drawn) {
      b.applyTo(out);
    }
    out = base?.apply(out) ?? out;
    final near = Uint8List(w * out.h);
    for (final l in heads) {
      final far = l.m.fs * 1.9, x0 = math.max(0, (l.m.cx - far).floor()), x1 = math.min(w - 1, (l.m.cx + far).ceil());
      for (var y = 0; y < out.h && x1 >= x0; y++) {
        if ((_srcY(y.toDouble()) - l.m.cy).abs() <= far) near.fillRange(y * w + x0, y * w + x1 + 1, 1);
      }
    }
    for (var i = 0; i < near.length; i++) {
      if (near[i] == 0) continue;
      final x = (i % w).toDouble(), y = (i ~/ w).toDouble();
      final (bx, by) = base?.inside(x, y) ?? (x, y);
      final (sx, sy) = inside(x, y);
      var a = 0.0, fill = 0.0, tx = bx, ty = by;
      for (final l in heads) {
        a = math.max(a, l.cover(sx, sy));
        if (drawn.isNotEmpty) continue;
        final (u, v, k) = l.behind(bx, by, w, h);
        if (k > fill) (tx, ty, fill) = (u, v, k);
      }
      if (a <= 0 && fill <= 0) continue;
      for (final (src, dst) in [(im.r, out.r), (im.g, out.g), (im.b, out.b)]) {
        var v = dst[i];
        if (fill > 0 && a < 1) v = v * (1 - fill) + sampleBilinear(src, w, h, tx, ty) * fill;
        if (a > 0) v = v * (1 - a) + sampleBilinear(src, w, h, sx, sy) * a;
        dst[i] = v;
      }
    }
    return out;
  }

  /// Ảnh tĩnh có tách cả người: nền đứng yên, đặt thân đã nắn lên, rồi tới đầu.
  Planes _people(Planes im, Matte who) {
    final back = Planes(w, h, Float32List.fromList(im.r), Float32List.fromList(im.g), Float32List.fromList(im.b));
    for (final b in backdrop ?? const <ErasePatch>[]) {
      b.applyTo(back);
    }
    final oh = outH, n = w * oh, out = Planes(w, oh, Float32List(n), Float32List(n), Float32List(n));
    final from = [im.r, im.g, im.b], far = [back.r, back.g, back.b], to = [out.r, out.g, out.b];
    for (var y = 0, i = 0; y < oh; y++) {
      final uy = _srcY(y.toDouble());
      for (var x = 0; x < w; x++, i++) {
        final ux = x.toDouble();
        final (sx, sy) = base?.inside(ux, y.toDouble()) ?? (ux, uy);
        // Chỗ không dời gì thì giữ nguyên điểm ảnh, khỏi đi qua mép tách.
        var part = smoothstep(.1, 1, math.max((sx - ux).abs(), (sy - uy).abs())), body = 1.0, a = 0.0, hx = 0.0, hy = 0.0;
        for (final l in heads) {
          if ((ux - l.m.cx).abs() > l.m.fs * 2 || (uy - l.m.cy).abs() > l.m.fs * 2) continue;
          if (hx == 0 && hy == 0) (hx, hy) = inside(ux, y.toDouble());
          a = math.max(a, l.cover(hx, hy));
          part = math.max(part, l.gone(ux, uy));
          body *= 1 - l.gone(sx, sy);
        }
        if (part > 0) body *= who.at(sx, sy, w, h);
        for (var c = 0; c < 3; c++) {
          var v = sampleBilinear(from[c], w, h, ux, uy);
          if (part > 0) {
            final own = body > 0 ? sampleBilinear(from[c], w, h, sx, sy) : 0.0, wall = body < 1 ? sampleBilinear(far[c], w, h, ux, uy) : 0.0;
            v += (own * body + wall * (1 - body) - v) * part;
          }
          if (a > 0) v += (sampleBilinear(from[c], w, h, hx, hy) - v) * a;
          to[c][i] = v;
        }
      }
    }
    return out;
  }

  Planes apply(Planes im) {
    if (matte case final m?) return _people(im, m);
    if (heads.isNotEmpty) return _layered(im);
    final oh = outH, n = w * oh, dx = _dx, dy = _dy;
    final out = Planes(w, oh, Float32List(n), Float32List(n), Float32List(n));
    final kx = _gw / w, ky = _gh / h;
    for (var y = 0; y < oh; y++) {
      final sy0 = _srcY(y.toDouble()), whole = sy0 == sy0.floorToDouble() && sy0 < h;
      final gy = ((sy0 + .5) * ky - .5).clamp(0.0, _gh - 1.0), j0 = gy.floor(), j1 = math.min(_gh - 1, j0 + 1), fy = gy - j0;
      for (var x = 0; x < w; x++) {
        final i = y * w + x;
        var sx = x.toDouble(), sy = sy0;
        if (dx != null && dy != null) {
          final gx = ((x + .5) * kx - .5).clamp(0.0, _gw - 1.0), i0 = gx.floor(), i1 = math.min(_gw - 1, i0 + 1), fx = gx - i0;
          final a = j0 * _gw + i0, b = j0 * _gw + i1, c = j1 * _gw + i0, d = j1 * _gw + i1;
          final w0 = (1 - fx) * (1 - fy), w1 = fx * (1 - fy), w2 = (1 - fx) * fy, w3 = fx * fy;
          sx = _inside(sx, dx[a] * w0 + dx[b] * w1 + dx[c] * w2 + dx[d] * w3, w);
          sy = _inside(sy, dy[a] * w0 + dy[b] * w1 + dy[c] * w2 + dy[d] * w3, h);
        }
        if (whole && sx == x && sy == sy0) {
          final o = sy0.toInt() * w + x;
          out.r[i] = im.r[o];
          out.g[i] = im.g[o];
          out.b[i] = im.b[o];
          continue;
        }
        out.r[i] = sampleBilinear(im.r, w, h, sx, sy);
        out.g[i] = sampleBilinear(im.g, w, h, sx, sy);
        out.b[i] = sampleBilinear(im.b, w, h, sx, sy);
      }
    }
    return out;
  }
}

/// Trường dịch chuyển trên lưới thưa. Mọi phép tính ở đây dùng tọa độ điểm ảnh của ảnh lớn.
class _Field {
  _Field(this.w, this.h, [double? cell]) : step = cell ?? math.max(1.0, math.max(w, h) / 800) {
    gw = math.max(2, (w / step).ceil());
    gh = math.max(2, (h / step).ceil());
    dx = Float32List(gw * gh);
    dy = Float32List(gw * gh);
  }

  final int w, h;
  final double step;
  late final int gw, gh;
  late final Float32List dx, dy;
  bool used = false;

  /// Cộng thêm phần nắn [t] của người [who]: trong người giữ trọn, ra khỏi mép thì tắt hẳn trong khoảng [band] lần quãng dời.
  void join(_Field t, PoseInfo who, double band) {
    final mw = who.mw, mh = who.mh, cell = math.max(w / mw, h / mh), far = Float32List(mw * mh);
    for (var i = 0; i < far.length; i++) {
      far[i] = who.mask[i] >= .5 ? .5 - who.mask[i] : 1e6;
    }
    // Cách mép người bao xa, tính bằng ô của mặt nạ.
    void step(int o, int x, int y, int ox, int oy) {
      final u = x + ox, v = y + oy;
      if (u >= 0 && v >= 0 && u < mw && v < mh) far[o] = math.min(far[o], far[v * mw + u] + (ox != 0 && oy != 0 ? math.sqrt2 : 1));
    }

    for (var y = 0; y < mh; y++) {
      for (var x = 0; x < mw; x++) {
        for (final (ox, oy) in const [(-1, 0), (0, -1), (-1, -1), (1, -1)]) {
          step(y * mw + x, x, y, ox, oy);
        }
      }
    }
    for (var y = mh - 1; y >= 0; y--) {
      for (var x = mw - 1; x >= 0; x--) {
        for (final (ox, oy) in const [(1, 0), (0, 1), (1, 1), (-1, 1)]) {
          step(y * mw + x, x, y, ox, oy);
        }
      }
    }
    for (var i = 0; i < far.length; i++) {
      far[i] = math.min(far[i], 200);
    }
    final soft = boxBlur(far, mw, mh, 1);
    for (var y = 0, i = 0; y < gh; y++) {
      for (var x = 0; x < gw; x++, i++) {
        final d = math.sqrt(t.dx[i] * t.dx[i] + t.dy[i] * t.dy[i]);
        if (d < .01) continue;
        final off = sampleBilinear(soft, mw, mh, (x + .5) * mw / gw - .5, (y + .5) * mh / gh - .5) * cell, k = 1 - smoothstep(0, 1, off / (d * band + cell));
        dx[i] += t.dx[i] * k;
        dy[i] += t.dy[i] * k;
      }
    }
    used = true;
  }

  /// Chạy [f] cho mọi ô trong hộp; f nhận chỉ số ô và tọa độ điểm ảnh.
  void each(double x0, double y0, double x1, double y1, void Function(int i, double x, double y) f) {
    used = true;
    final kx = w / gw, ky = h / gh;
    final a = (x0 / kx - .5).floor().clamp(0, gw), b = (x1 / kx).ceil().clamp(-1, gw - 1);
    final c = (y0 / ky - .5).floor().clamp(0, gh), d = (y1 / ky).ceil().clamp(-1, gh - 1);
    for (var j = c; j <= d; j++) {
      for (var i = a; i <= b; i++) {
        f(j * gw + i, (i + .5) * kx - .5, (j + .5) * ky - .5);
      }
    }
  }

  /// Dời phần ảnh quanh (px, py) đi một đoạn (mx, my).
  void push(double px, double py, double mx, double my, double rad) => each(px - rad * 3, py - rad * 3, px + rad * 3, py + rad * 3, (i, x, y) {
        final g = math.exp(-((x - px) * (x - px) + (y - py) * (y - py)) / (2 * rad * rad));
        dx[i] -= mx * g;
        dy[i] -= my * g;
      });

  /// Phóng to (k > 0) hay thu nhỏ quanh một tâm. [ax], [ay]: mức theo từng trục của hệ (ux, uy).
  /// [flat]: phần giữa được phóng đều, ngoài đó tan dần về 0.
  void scale(double cx, double cy, double rad, double k, {double ax = 1, double ay = 1, double ux = 1, double uy = 0, double flat = 0}) => each(cx - rad, cy - rad, cx + rad, cy + rad, (i, x, y) {
        final ox = x - cx, oy = y - cy, d = math.sqrt(ox * ox + oy * oy) / rad;
        if (d >= 1) return;
        final t = d <= flat ? 1.0 : 1 - (d - flat) / (1 - flat);
        final g = (flat > 0 ? t * t * (3 - 2 * t) : t * t) * k;
        final a = (ox * ux + oy * uy) * ax * g, b = (-ox * uy + oy * ux) * ay * g;
        dx[i] -= a * ux - b * uy;
        dy[i] -= a * uy + b * ux;
      });

  /// Thon (k > 0) hay nở một đoạn tay / chân: co theo chiều vuông góc với xương, đầu khớp tan dần.
  void limb(double ax, double ay, double bx, double by, double half, double k, {double Function(double t)? along}) {
    final vx = bx - ax, vy = by - ay, len2 = vx * vx + vy * vy;
    if (len2 < 16) return;
    final far = half * 2.3, pad = far;
    each(math.min(ax, bx) - pad, math.min(ay, by) - pad, math.max(ax, bx) + pad, math.max(ay, by) + pad, (i, x, y) {
      final t = ((x - ax) * vx + (y - ay) * vy) / len2;
      if (t <= -.15 || t >= 1.15) return;
      final ox = x - ax - vx * t, oy = y - ay - vy * t, d = math.sqrt(ox * ox + oy * oy);
      if (d >= far) return;
      final edge = smoothstep(-.15, .3, t) * (1 - smoothstep(.7, 1.15, t)) * (along?.call(t) ?? 1);
      final g = k * edge * (1 - smoothstep(half * .9, far, d));
      dx[i] += ox * g;
      dy[i] += oy * g;
    });
  }
}

/// Đường viền hàm của nửa mặt nằm bên phải hình.
final _leftHalf = {...jawLeft, 323, 397, 365, 379, 378};

void _face(_Field fd, FaceInfo f, ParamMap p, List<FaceInfo> everyone, HeadLayer? layer) {
  double v(String k) => _p(p, 'shape.$k') / 100;
  final w = fd.w, h = fd.h, m = layer?.m ?? HeadFrame(f, w.toDouble(), h.toDouble());
  final HeadFrame(:turn, :fs, :ux, :uy) = m;
  // Quay tới đâu hiệu ứng chuyển dần tới đó, không tắt bật: nửa mặt khuất nhường dần, nửa mặt thấy vẫn giữ.
  final all = 1 - smoothstep(1.4, 1.75, turn.abs());
  if (all <= 0 || fs < 2) return;
  double x(int i) => f.u(i) * w;
  double y(int i) => f.v(i) * h;
  final cx = (x(1) + x(152)) / 2, cy = (y(1) + y(152)) / 2;

  /// Phần còn thấy của một nửa mặt: 1 = nửa bên phải hình, -1 = bên trái, 0 = giữa. [from]..[to]: góc bắt đầu khuất và khuất hẳn.
  double half(double side, double from, double to) => all * (side == 0 ? 1 : (side * turn > 0 ? 1 - smoothstep(from, to, turn.abs()) : 1 - .45 * smoothstep(.7, 1.3, turn.abs())));
  double sideOf(int i) => f.u(i) == f.u(1) ? 0 : _leftHalf.contains(i) ? 1 : -1;
  void inward(int i, double k, [double rad = .2]) {
    final vx = cx - x(i), vy = cy - y(i), l = math.sqrt(vx * vx + vy * vy) + 1e-6, m = fs * .06 * k * half(sideOf(i), .95, 1.4);
    // Quay ngang thì viền hàm lại gần tâm: đừng đẩy quá nửa đường.
    final a = m.sign * math.min(m.abs(), l * .5);
    fd.push(x(i), y(i), vx / l * a, vy / l * a, fs * rad);
  }

  /// Dời theo trục mặt: [a] sang phải ảnh, [b] xuống cằm (theo phần của bề rộng mặt). [side]: thuộc nửa mặt nào.
  void move(double px, double py, double a, double b, double rad, [double side = 0]) {
    final m = fs * half(side, .7, 1.15);
    fd.push(px, py, (ux * a - uy * b) * m, (uy * a + ux * b) * m, rad * fs);
  }

  if (v('face') != 0) {
    for (final i in [...jawRight, ...jawLeft, 93, 323]) {
      inward(i, v('face') * .7);
    }
  }
  if (v('jaw') != 0) {
    for (final i in [172, 136, 150, 149, 397, 365, 379, 378]) {
      inward(i, v('jaw') * .8);
    }
  }
  if (v('cheek') != 0) {
    move(x(123), y(123), v('cheek') * .055, 0, .15, -1);
    move(x(352), y(352), -v('cheek') * .055, 0, .15, 1);
    move(x(93), y(93), v('cheek') * .03, 0, .15, -1);
    move(x(323), y(323), -v('cheek') * .03, 0, .15, 1);
  }
  if (v('chin') != 0) move(x(152), y(152), 0, v('chin') * .075, .15);
  if (v('forehead') != 0) {
    // Trán cao / thấp: dời đường chân tóc, mày giữ yên.
    move(x(10), y(10), 0, -v('forehead') * .075, .19);
    move(x(103), y(103), 0, -v('forehead') * .04, .15, -1);
    move(x(332), y(332), 0, -v('forehead') * .04, .15, 1);
  }
  if (v('head') != 0 || v('headSlim') != 0) {
    // Cả khối đầu kể cả tóc, đỉnh đầu và gáy, không riêng khuôn mặt. Tựa vào cằm để đầu vẫn liền cổ, vai đứng yên.
    final HeadFrame(:hx, :hy, :tall, half: tallR) = m;
    final wideR = fs * .66;
    final both = v('head') * (v('head') > 0 ? .18 : .16) * all, wide = v('headSlim') * (v('headSlim') > 0 ? .17 : .15) * all;

    /// Từ một điểm đi theo hướng (vx, vy) thì bao xa tới mép khung.
    double toEdge(double px, double py, double vx, double vy) =>
        math.min(vx.abs() < 1e-6 ? double.infinity : ((vx > 0 ? w - 1 : 0) - px) / vx, vy.abs() < 1e-6 ? double.infinity : ((vy > 0 ? h - 1 : 0) - py) / vy);

    /// Khoảng trống cạnh đầu ở một bên: tới mép khung hoặc tới mặt người đứng cạnh, để không kéo cả người đó.
    double beside(double side) {
      var r = math.min(fs * 1.4, toEdge(m.cx, m.cy, ux * side, uy * side));
      for (final o in everyone) {
        if (identical(o, f) || o.presence <= 0) continue;
        final ox = o.u(152) * w - hx, oy = o.v(152) * h - hy, a = (ox * ux + oy * uy) * side;
        if (a > 0 && (oy * ux - ox * uy).abs() < fs * 2) r = math.min(r, a - o.span(w / h) * h * .5);
      }
      return math.max(0, r - wideR);
    }

    // Thiếu chỗ trống thì không có hình để bù vào chỗ đầu vừa nhỏ đi: phía đó thu ít lại, kẻo thành vệt sọc.
    double spare(double left, double need) => need <= 0 ? 1 : smoothstep(0, 1, left / need);
    // Đầu đã tách lớp ở hướng [angle] thì chỉ cần một dải nền mỏng ngoài viền để bù.
    double thin(double angle) {
      final (e, open) = layer?.edge(angle) ?? (0.0, 0.0);
      if (open <= 0) return 0;
      final (dx, dy) = m.at(angle, 1);
      return open * smoothstep(0, fs * .14, toEdge(m.cx, m.cy, dx - m.cx, dy - m.cy) - e - (layer?.soft ?? 0) * 2.5);
    }

    final sky = math.max(0.0, math.min(tallR * 1.2, toEdge(hx, hy, uy, -ux) - tallR * 2)), onRight = beside(1), onLeft = beside(-1);
    final crown = [for (final a in const [1.2, 1.57, 1.94]) thin(a)].reduce(math.min);
    double most(double a, double b) => a > b ? a : b;
    // Thiếu chỗ phía trên thì điểm tựa nhích dần từ cằm lên giữa mặt: cằm nhích lên một chút thay cho đỉnh đầu hạ xuống.
    final pivot = tall * .4 * (1 - most(crown, spare(sky, both * tallR * 4))), upK = both * most(crown, spare(sky, both * (tallR * 2 - pivot) * 2)), lowK = both * .5 + upK * .5;
    final flat = wide + lowK, rightK = flat * most(thin(0), spare(onRight, flat * wideR * 2)), leftK = flat * most(thin(math.pi), spare(onLeft, flat * wideR * 2));
    final rTop = 1 + sky / tallR, rRight = 1 + onRight / wideR, rLeft = 1 + onLeft / wideR, rad = tallR * 3.2;
    fd.each(hx - rad, hy - rad, hx + rad, hy + rad, (i, xx, yy) {
      final ox = xx - hx, oy = yy - hy, a = ox * ux + oy * uy, up = ox * uy - oy * ux; // up: từ cằm lên đỉnh đầu
      // Vùng nắn bầu theo khối đầu rồi tan dần ở phần còn trống quanh đầu, cho nền đỡ cong.
      final p = a / wideR, q = up / tallR - 1, d2 = p * p + q * q, d = math.sqrt(d2), side = a > 0 ? rRight : rLeft;
var g = d <= 1 ? 1.0 : 1 - smoothstep(1, math.max(1.02, side + ((q > 0 ? rTop : 2.2) - side) * q * q / d2), d);
      if (layer != null) {
        // Giáp nền thì dời trọn tới viền; ngoài viền là việc của lớp nền.
        final (angle, r) = m.polar(xx, yy);
        final (e, open) = layer.edge(angle);
        // Giáp vai, giáp người bên cạnh thì tan nhanh ngay sau viền: đầu nhỏ lại mà vai đứng yên.
        final wall = 1 - smoothstep(e * 1.25, e * 1.25 + fs * .6, r), shoulder = math.min(g, 1 - smoothstep(e, e + fs * .4, r));
        g = shoulder + (wall - shoulder) * open;
      }
      g *= smoothstep(-fs * .5, fs * .1, up);
      if (g <= 0) return;
      final da = a * (a > 0 ? rightK : leftK) * g, du = (up - pivot) * (up > pivot ? upK : lowK) * g;
      fd.dx[i] += da * ux + du * uy;
      fd.dy[i] += da * uy - du * ux;
    });
  }
  double midX(List<int> l) => l.map(x).reduce((a, b) => a + b) / l.length;
  double midY(List<int> l) => l.map(y).reduce((a, b) => a + b) / l.length;
  if (v('eyes') != 0) {
    for (final (e, side) in [(eyeLeft, 1.0), (eyeRight, -1.0)]) {
      fd.scale(midX(e), midY(e), fs * .19, v('eyes') * .34 * half(side, .6, 1.05));
    }
  }
  if (v('eyeGap') != 0) {
    move(midX(eyeRight), midY(eyeRight), -v('eyeGap') * .035, 0, .1, -1);
    move(midX(eyeLeft), midY(eyeLeft), v('eyeGap') * .035, 0, .1, 1);
  }
  if (v('eyeTilt') != 0) {
    for (final (o, i, side) in const [(33, 133, -1.0), (263, 362, 1.0)]) {
      move(x(o), y(o), 0, -v('eyeTilt') * .032, .065, side);
      move(x(i), y(i), 0, v('eyeTilt') * .01, .05, side);
    }
  }
  if (v('brow') != 0) {
    for (final (l, side) in [(browLeft, 1.0), (browRight, -1.0)]) {
      for (final i in [l[1], l[2], l[4]]) {
        move(x(i), y(i), 0, -v('brow') * .026, .075, side);
      }
    }
  }
  if (v('nose') != 0) {
    move(x(129), y(129), v('nose') * .034, 0, .055, -1);
    move(x(358), y(358), -v('nose') * .034, 0, .055, 1);
    move(x(217), y(217), v('nose') * .014, 0, .06, -1);
    move(x(437), y(437), -v('nose') * .014, 0, .06, 1);
  }
  if (v('noseLen') != 0) move(x(4) * .5 + x(2) * .5, y(4) * .5 + y(2) * .5, 0, v('noseLen') * .045, .085);
  final mx = (x(61) + x(291)) / 2, my = (y(61) + y(291)) / 2;
  if (v('mouth') != 0) fd.scale(mx, my, fs * .34, v('mouth') * .26 * half(1, 1.1, 1.6) * half(-1, 1.1, 1.6), ux: ux, uy: uy, ay: .75, flat: .35);
  if (v('lips') != 0) fd.scale(x(13) * .5 + x(14) * .5, y(13) * .5 + y(14) * .5, fs * .27, v('lips') * .42 * half(1, 1.1, 1.6) * half(-1, 1.1, 1.6), ux: ux, uy: uy, ax: .06, flat: .1);
  if (v('smile') != 0) {
    move(x(61), y(61), -v('smile') * .014, -v('smile') * .036, .062, -1);
    move(x(291), y(291), v('smile') * .014, -v('smile') * .036, .062, 1);
  }
}

/// Nắn dáng từng người. [split]: người đã tách khỏi nền. Chưa tách thì chỉ một dải nền hẹp sát mép nhường chỗ, ngoài đó đứng yên.
void _bodies(_Field fd, Analysis ai, ParamMap p, bool split) {
  void one(PoseInfo b, ParamMap own) {
    if (split) return _body(fd, b, own);
    final t = _Field(fd.w, fd.h, fd.step);
    _body(t, b, own);
    if (t.used) fd.join(t, b, 1.8 + 1.4 * (1 - _p(own, 'shape.keepBg', 40) / 100));
  }

  if (ai.bodies.isEmpty) {
    one(ai.pose!, p);
  } else {
    ai.bodies.forEach((who, b) => one(b, paramsFor(p, 'shape', who)));
  }
}

void _body(_Field fd, PoseInfo pose, ParamMap p) {
  double v(String k) => _p(p, 'shape.$k') / 100;
  final w = fd.w, h = fd.h;
  double x(int i) => pose.u(i) * w;
  double y(int i) => pose.v(i) * h;
  final sx = (x(11) + x(12)) / 2, sy = (y(11) + y(12)) / 2, hx = (x(23) + x(24)) / 2, hy = (y(23) + y(24)) / 2;
  final ax = (x(27) + x(28)) / 2, ay = (y(27) + y(28)) / 2;
  final torso = math.max(8.0, hy - sy), sw = math.sqrt(math.pow(x(11) - x(12), 2) + math.pow(y(11) - y(12), 2));
  final bodyW = math.max(8.0, (x(11) - x(12)).abs());
  // Bề ngang tay chân ước theo thân, đứng nghiêng thì theo chiều cao thân.
  final size = math.max(sw, torso * .62);
  final up = [for (final i in [11, 12]) (x(i) - sx, y(i) - sy)];

  double axis(double yy) => yy < hy ? sx + (hx - sx) * ((yy - sy) / torso).clamp(0.0, 1.0) : hx + (ax - hx) * ((yy - hy) / math.max(1.0, ay - hy)).clamp(0.0, 1.0);

  final slim = v('slim'), waist = v('waist'), belly = v('belly'), hips = v('hips');
  if (slim != 0 || waist != 0 || belly != 0 || hips != 0) {
    final wide = gaussBlur(pose.mask, pose.mw, pose.mh, math.max(1.5, bodyW / 4 * pose.mw / w));
    final top = sy - torso * .3, bottom = math.max(ay, hy) + torso * .2;
    // Eo, bụng, hông: chỉ kéo phần thân, tay buông hai bên không bị lôi vào theo.
    final half = math.max(math.max(sw, (x(23) - x(24)).abs() * 1.5) * .5, torso * .3);
    double bell(double yy, double at, double s) => math.exp(-math.pow((yy - at) / (torso * s), 2));
    fd.each(0, top, w.toDouble(), bottom, (i, xx, yy) {
      final edge = smoothstep(top, top + torso * .3, yy) * (1 - smoothstep(bottom - torso * .3, bottom, yy));
      final own = 1 - smoothstep(half * 1.02, half * 1.5, (xx - axis(yy)).abs());
      // Tay chân dang ra xa thân thì không kéo cả đoạn vào giữa: chúng tự thon theo xương ở dưới.
      final near = 1 - smoothstep(half * 1.3, half * 2.4, (xx - axis(yy)).abs());
      final k = (slim * .1 * near + (waist * .18 * bell(yy, sy + torso * .65, .2) + belly * .15 * bell(yy, sy + torso * .86, .17) - hips * .17 * bell(yy, hy + torso * .14, .24)) * own) * edge;
      if (k == 0) return;
      final mx = (xx + .5) * pose.mw / w - .5, my = (yy + .5) * pose.mh / h - .5;
      final wgt = math.min(1.0, sampleBilinear(wide, pose.mw, pose.mh, mx, my) * 2.2);
      if (wgt < .01) return;
      fd.dx[i] += (xx - axis(yy)) * k * wgt;
    });
  }
  if (v('shoulder') != 0) {
    for (final (ox, oy) in up) {
      final l = math.max(1e-6, math.sqrt(ox * ox + oy * oy)), m = size * .1 * v('shoulder');
      fd.push(sx + ox * 1.12, sy + oy * 1.12 + size * .02, ox / l * m, oy / l * m, size * .2);
    }
  }
  if (v('trap') != 0) {
    // Giữa cổ và vai: hạ xuống thì vai xuôi, cổ thanh; nâng lên thì vai vuông.
    for (final (ox, oy) in up) {
      fd.push(sx + ox * .56, sy + oy * .56 - size * .13, 0, size * .075 * v('trap'), size * .13);
    }
  }
  if (v('neck') != 0) {
    // Cổ dài: cả đầu nhích lên, vai hạ nhẹ.
    final ex = (x(7) + x(8)) / 2, ey = (y(7) + y(8)) / 2, neck = math.max(size * .2, sy - ey);
    fd.each(0, ey - neck * 2.4, w.toDouble(), sy + neck * .5, (i, xx, yy) {
      final a = math.exp(-math.pow((xx - ex) / (neck * 1.15), 2)), b = smoothstep(ey - neck * 2.4, ey - neck * 1.2, yy) * (1 - smoothstep(ey + neck * .3, sy + neck * .1, yy));
      fd.dy[i] += neck * .16 * v('neck') * a * b;
    });
    for (final (ox, oy) in up) {
      fd.push(sx + ox * .5, sy + oy * .5 - size * .08, 0, neck * .06 * v('neck'), size * .16);
    }
  }
  if (v('chest') != 0) {
    final front = (bodyW / size).clamp(0.0, 1.0);
    for (final (ox, _) in up) {
      final cx = axis(sy + torso * .3) + ox * .46, cy = sy + torso * .29;
      fd.scale(cx, cy, size * (.36 + .1 * (1 - front)), v('chest') * .24, flat: .15);
    }
  }
  double along(double t) => .55 + .45 * math.sin(math.pi * t.clamp(0.0, 1.0));
  bool seen(int i) => pose.vis(i) > .3 && x(i) > -w * .1 && x(i) < w * 1.1 && y(i) < h * 1.1;
  void both(String key, List<(int, int)> bones, double half, double k) {
    if (v(key) == 0) return;
    for (final (a, b) in bones) {
      if (seen(a) && seen(b)) fd.limb(x(a), y(a), x(b), y(b), size * half, v(key) * k, along: along);
    }
  }

  both('arms', const [(11, 13), (12, 14)], .15, .3);
  both('forearm', const [(13, 15), (14, 16)], .11, .28);
  both('thigh', const [(23, 25), (24, 26)], .2, .24);
  both('calf', const [(25, 27), (26, 28)], .14, .26);
  if (v('slim') != 0) {
    // Thon người thì tay cũng thon theo cho cân.
    for (final (a, b) in const [(11, 13), (12, 14), (13, 15), (14, 16)]) {
      if (seen(a) && seen(b)) fd.limb(x(a), y(a), x(b), y(b), size * .13, v('slim') * .08);
    }
  }
}

/// Dáng gợi ý một chạm.
const bodyLooks = <(String, Map<String, double>)>[
  ('Thon gọn', {'slim': 34, 'waist': 26, 'arms': 26, 'thigh': 20}),
  ('Đồng hồ cát', {'waist': 48, 'hips': 26, 'chest': 16, 'shoulder': 6}),
  ('Săn chắc', {'shoulder': 34, 'chest': 26, 'arms': -30, 'waist': 26, 'trap': -14}),
  ('Chân dài', {'legs': 44, 'calf': 22, 'thigh': 18, 'waist': 14}),
  ('Cổ thiên nga', {'neck': 40, 'trap': 42, 'shoulder': 8}),
];
const faceLooks = <(String, Map<String, double>)>[
  ('V-line', {'face': 26, 'jaw': 38, 'chin': 14, 'cheek': 14}),
  ('Trẻ trung', {'eyes': 26, 'face': 14, 'chin': -14, 'noseLen': -18, 'lips': 12}),
  ('Thanh tú', {'nose': 32, 'cheek': 18, 'eyes': 14, 'eyeTilt': 12, 'jaw': 16}),
  ('Gọn đầu', {'head': 46, 'headSlim': 30, 'face': 12}),
  ('Sắc nét', {'jaw': -18, 'chin': 16, 'nose': 24, 'brow': -14, 'eyeTilt': 18}),
];

/// Chỗ cần vẽ lại nền trước khi nắn: sau cả người, để đầu hay thân dời đi đều có sẵn nền. Null khi không có chỗ nào.
(Float32List, Matte?)? behindPeople(Analysis ai, RgbaImage im) {
  final w = im.width, h = im.height, pose = ai.pose, matte = pose != null ? Matte.fit(im, pose.mask, pose.mw, pose.mh) : null;
  final hole = _headHole(ai, w, h) ?? (matte == null ? null : Float32List(w * h));
  if (hole == null) return null;
  matte?.hide(hole, w, h);
  return (hole, matte);
}

Float32List? _headHole(Analysis ai, int w, int h) {
  Float32List? out;
  for (final f in ai.faces) {
    if (f.edge case final e?) {
      final l = HeadLayer(e, HeadFrame(f, w.toDouble(), h.toDouble()), f, w.toDouble(), h.toDouble());
      if (l.any && l.m.fs >= 12) l.hide(out ??= Float32List(w * h), w, h, wide: true);
    }
  }
  return out;
}
