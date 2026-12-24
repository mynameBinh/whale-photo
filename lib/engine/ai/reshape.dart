import 'dart:math' as math;
import 'dart:typed_data';

import '../pipeline.dart';
import 'people.dart';
import 'raster.dart';
import 'spatial.dart';
import 'vision.dart';

/// Nắn dáng người và khuôn mặt.
/// Mọi thanh kéo cộng dồn vào một trường dịch chuyển thưa (mỗi ô vài điểm ảnh), rồi ảnh chỉ lấy mẫu
/// lại một lần, nên kéo nhiều thanh cùng lúc vẫn nét và nhanh.

const faceShapeKeys = ['face', 'jaw', 'cheek', 'chin', 'forehead', 'head', 'eyes', 'eyeGap', 'eyeTilt', 'brow', 'nose', 'noseLen', 'mouth', 'lips', 'smile'];
const bodyShapeKeys = ['slim', 'shoulder', 'trap', 'neck', 'chest', 'arms', 'forearm', 'waist', 'belly', 'hips', 'thigh', 'calf', 'legs'];

double _p(ParamMap m, String k, [double d = 0]) => m[k] ?? d;

bool faceShapeOn(ParamMap p) => anyParam(p, 'shape', (id, v) => v != 0 && faceShapeKeys.contains(id));
bool bodyShapeOn(ParamMap p) => anyParam(p, 'shape', (id, v) => v != 0 && bodyShapeKeys.contains(id));

class Warp {
  Warp._(this.w, this.h, this._gw, this._gh, this._dx, this._dy, this._legs, this._shift);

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
    final f = _Field(w, h, step);
    if (doFace) {
      for (final (i, face) in ai.faces.indexed) {
        if (face.presence > 0) _face(f, face, paramsFor(p, 'shape', i));
      }
    }
    // Chỉ có khung người mà không thấy mặt thì "Đầu nhỏ" dựa vào hai tai.
    if (doBody) {
      ai.bodies.isEmpty ? _body(f, pose, p, ai.faces) : ai.bodies.forEach((who, b) => _body(f, b, paramsFor(p, 'shape', who), ai.faces));
    }
    (double, double, double)? legs;
    final leg = _p(p, 'shape.legs') / 100;
    if (doBody && leg != 0) {
      final hy = (pose.v(23) + pose.v(24)) / 2 * h, fy = math.min(h - 1.0, math.max(pose.v(27), pose.v(28)) * h);
      if (fy > hy + 8) legs = (hy, fy - hy, 1 + leg * .12);
    }
    if (!f.used && legs == null) return null;
    return Warp._(w, h, f.gw, f.gh, f.used ? f.dx : null, f.used ? f.dy : null, legs, legs == null ? 0 : legs.$2 * (legs.$3 - 1) * room);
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

  /// Điểm trên ảnh ra (điểm ảnh) → điểm trên ảnh vào.
  (double, double) source(double x, double y) {
    final yy = _srcY(y), dx = _dx, dy = _dy;
    if (dx == null || dy == null) return (x, yy);
    final gx = (x + .5) * _gw / w - .5, gy = (yy + .5) * _gh / h - .5;
    return (_inside(x, sampleBilinear(dx, _gw, _gh, gx, gy), w), _inside(yy, sampleBilinear(dy, _gw, _gh, gx, gy), h));
  }

  Planes apply(Planes im) {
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

void _face(_Field fd, FaceInfo f, ParamMap p) {
  double v(String k) => _p(p, 'shape.$k') / 100;
  final w = fd.w, h = fd.h, turn = f.turn(w / h), fs = f.span(w / h) * h;
  // Quay tới đâu hiệu ứng chuyển dần tới đó, không tắt bật: nửa mặt khuất nhường dần, nửa mặt thấy vẫn giữ.
  final all = 1 - smoothstep(1.4, 1.75, turn.abs());
  if (all <= 0 || fs < 2) return;
  double x(int i) => f.u(i) * w;
  double y(int i) => f.v(i) * h;
  // Trục ngang, dọc của khuôn mặt (đầu nghiêng thì nghiêng theo). Quay ngang thì hai tai gần trùng nhau: dựa vào trục trán → cằm.
  final (ux, uy) = () {
    final ax = x(454) - x(234), ay = y(454) - y(234), dx = x(152) - x(10), dy = y(152) - y(10);
    final a = math.sqrt(ax * ax + ay * ay), d = math.max(1e-6, math.sqrt(dx * dx + dy * dy)), side = smoothstep(.35, .8, turn.abs());
    final px = ax / math.max(1e-6, a) * (1 - side) + dy / d * side, py = ay / math.max(1e-6, a) * (1 - side) - dx / d * side, l = math.max(1e-6, math.sqrt(px * px + py * py));
    return (px / l, py / l);
  }();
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
  if (v('head') != 0) {
    // Tâm hơi thấp hơn giữa mặt để cổ và vai đứng yên.
    final hx = (x(168) + x(10)) / 2 * .5 + x(152) * .5, hy = (y(168) + y(10)) / 2 * .5 + y(152) * .5;
    fd.scale(hx, hy, fs * 1.9, -v('head') * .16 * all, flat: .42);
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

void _body(_Field fd, PoseInfo pose, ParamMap p, List<FaceInfo> faces) {
  double v(String k) => _p(p, 'shape.$k') / 100;
  final w = fd.w, h = fd.h, keepBg = _p(p, 'shape.keepBg', 40) / 100;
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
    final sharp = gaussBlur(pose.mask, pose.mw, pose.mh, math.max(1.0, bodyW / 4 * (1 - keepBg * .7) * pose.mw / w));
    final wide = gaussBlur(pose.mask, pose.mw, pose.mh, math.max(1.5, bodyW / 4 * pose.mw / w));
    final top = sy - torso * .3, bottom = math.max(ay, hy) + torso * .2;
    // Eo, bụng, hông: chỉ kéo phần thân, tay buông hai bên không bị lôi vào theo.
    final half = math.max(math.max(sw, (x(23) - x(24)).abs() * 1.5) * .5, torso * .3);
    double bell(double yy, double at, double s) => math.exp(-math.pow((yy - at) / (torso * s), 2));
    fd.each(0, top, w.toDouble(), bottom, (i, xx, yy) {
      final edge = smoothstep(top, top + torso * .3, yy) * (1 - smoothstep(bottom - torso * .3, bottom, yy));
      final own = 1 - smoothstep(half * 1.02, half * 1.5, (xx - axis(yy)).abs());
      final k = (slim * .14 + (waist * .26 * bell(yy, sy + torso * .65, .2) + belly * .2 * bell(yy, sy + torso * .86, .17) - hips * .2 * bell(yy, hy + torso * .14, .24)) * own) * edge;
      if (k == 0) return;
      final mx = (xx + .5) * pose.mw / w - .5, my = (yy + .5) * pose.mh / h - .5;
      // Thu vào thì chỉ phần thân bị kéo, nền giữ thẳng. Nở ra thì vùng sát mép cũng phải nhường chỗ.
      // Phép làm mờ cộng trừ dồn có thể ra số âm li ti; lũy thừa lẻ của số âm là NaN và hỏng cả hình.
      final wgt = k > 0 ? math.pow(math.max(0.0, sampleBilinear(sharp, pose.mw, pose.mh, mx, my)), 1 + keepBg * 2).toDouble() : math.min(1.0, sampleBilinear(wide, pose.mw, pose.mh, mx, my) * 1.7);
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
  ('Sắc nét', {'jaw': -18, 'chin': 16, 'nose': 24, 'brow': -14, 'eyeTilt': 18}),
];
