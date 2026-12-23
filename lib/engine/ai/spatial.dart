import 'dart:math' as math;
import 'dart:typed_data';

import '../parallel.dart';
import '../pipeline.dart';
import 'inpaint.dart';
import 'raster.dart';
import 'skin.dart';
import 'vision.dart';

/// Các bước xử lý theo vùng (trước bước màu): xóa vật, da, khuyết điểm, trang điểm,
/// nắn dáng, chi tiết, ống kính, biến đổi, cắt xoay.
/// Chạy được ở mọi độ phân giải vì điểm mốc AI ở dạng chuẩn hóa.

// Chỉ số điểm mặt MediaPipe.
const faceOval = [10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365, 379, 378, 400, 377, 152, 148, 176, 149, 150, 136, 172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109];
const lipsOuter = [61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 409, 270, 269, 267, 0, 37, 39, 40, 185];
const lipsInner = [78, 95, 88, 178, 87, 14, 317, 402, 318, 324, 308, 415, 310, 311, 312, 13, 82, 81, 80, 191];
const eyeLeft = [263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466];
const eyeRight = [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246];
const browRight = [70, 63, 105, 66, 107, 55, 65, 52, 53, 46];
const browLeft = [300, 293, 334, 296, 336, 285, 295, 282, 283, 276];
const lidUpperRight = [33, 246, 161, 160, 159, 158, 157, 173, 133];
const lidUpperLeft = [263, 466, 388, 387, 386, 385, 384, 398, 362];
const lidLowerRight = [33, 7, 163, 144, 145, 153, 154, 155, 133];
const lidLowerLeft = [263, 249, 390, 373, 374, 380, 381, 382, 362];
const jawRight = [132, 58, 172, 136, 150, 149, 176];
const jawLeft = [361, 288, 397, 365, 379, 378, 400];

/// Bảng màu chọn tay (Tự chỉnh) và các kiểu trang điểm (Tự động).
const makeupSwatches = [0xFFA8453A, 0xFFB8676B, 0xFFD98A6C, 0xFF7E2D3C, 0xFFC79C86];
const makeupParts = ['lip', 'blush', 'brow', 'eye', 'contour'];

/// Kiểu: màu son, độ đậm son, màu má, độ đậm má, mày, màu mắt, độ đậm mắt, tạo khối.
const makeupLooks = [
  (0xFFC98A7A, .45, 0xFFE8A090, .25, .25, 0xFFB08A78, .20, .20),
  (0xFFE3A2A6, .50, 0xFFF0A8B0, .35, .20, 0xFFD9A0A0, .25, .10),
  (0xFFC4566A, .65, 0xFFE08F98, .35, .35, 0xFFA0707A, .35, .30),
  (0xFF8E2F45, .75, 0xFFC9707A, .30, .45, 0xFF5E3A48, .50, .40),
];

/// Các khóa thông số ảnh hưởng tới bước theo vùng (đổi các khóa khác thì không cần chạy lại bước này).
bool isSpatialKey(String k) {
  final t = k.split('.').first;
  return const {'skin', 'blemish', 'makeup', 'shape', 'detail', 'lens', 'transform', 'crop', 'erase', 'bokeh'}.contains(t) ||
      k == 'basic.texture' ||
      k == 'basic.clarity' ||
      k == 'basic.dehaze';
}

double _p(ParamMap m, String k, [double d = 0]) => m[k] ?? d;

/// Khóa chỉ đổi hình học (cắt, xoay, ống kính, biến đổi): không phải làm lại da / chi tiết.
bool isGeometryKey(String k) => k.startsWith('crop.') || k.startsWith('transform.') || k.startsWith('lens.');

/// Có bước nào phải chạy trên cả ảnh dạng số thực không (vá, mặt, xóa phông, nắn dáng)?
bool needsRetouch(ParamMap p, List<ErasePatch> patches, Analysis? ai) {
  if (patches.isNotEmpty) return true;
  // Da chỉnh được cả khi không thấy mặt (tìm theo màu da).
  if (skinToneOn(p) || skinSmoothOn(p)) return true;
  bool on(List<String> keys) => keys.any((k) => _p(p, k) != 0);
  if ((ai?.hasFace ?? false) &&
      (_beautyOn(p) || on(const ['shape.face', 'shape.jaw', 'shape.eyes']))) {
    return true;
  }
  return ai?.pose != null && on(const ['bokeh.amount', 'bokeh.bgLight', 'shape.slim', 'shape.waist', 'shape.legs']);
}

bool _beautyOn(ParamMap p) =>
    _p(p, 'blemish.auto') > 0 ||
    const ['skin.amount', 'skin.smooth', 'skin.even', 'blemish.wrinkles', 'blemish.eyeBags'].any((k) => _p(p, k) > 0) ||
    p.containsKey('makeup.look') ||
    (_p(p, 'makeup.mode') > 0 && makeupParts.any((k) => _p(p, 'makeup.$k') > 0));

/// Bước 1: vá vùng đã xóa, da, trang điểm, xóa phông, nắn dáng.
RgbaImage applyRetouch(RgbaImage src, ParamMap p, List<ErasePatch> patches, Analysis? ai) {
  if (!needsRetouch(p, patches, ai)) return src;
  var im = Planes.of(src);
  for (final pt in patches) {
    pt.applyTo(im);
  }
  final aspect = src.width / src.height;
  final faces = ai?.faces ?? const <FaceInfo>[];
  if (_beautyOn(p)) {
    for (final f in faces) {
      _beautyFace(im, f, p, aspect);
    }
  }
  applySkin(im, p, faces, ai?.pose);
  _bokeh(im, p, ai?.pose);
  im = _reshape(im, p, faces, ai?.pose, aspect);
  return im.toImage();
}

/// Bước 2: chi tiết (giảm nhiễu, nét, kết cấu, khử sương), chạy theo dải trên nhiều nhân.
/// Mỗi dải đọc dư ra hai phía đúng bằng tầm của các phép làm mờ nên không có vết nối.
Future<void> detailInto(ImageRef src, ImageRef dst, ParamMap params) async {
  final p = {for (final e in params.entries) if (e.key.startsWith('detail.') || e.key.startsWith('basic.')) e.key: e.value};
  final w = src.width, h = src.height;
  final scale = math.max(w, h) / 1600;
  final margin = _detailReach(p, scale);
  final maxRows = math.max(64, 1200000 ~/ w);
  double? air;
  if (_p(p, 'basic.dehaze') > 0 || _p(p, 'basic.dehaze') < 0) {
    final tops = await forRows(h, maxRows, _airJob(src, scale));
    air = tops.fold<double>(.5, (a, b) => math.max(a, b));
  }
  await forRows(h, maxRows, _detailJob(src, dst, p, scale, margin, air));
}

double Function(int, int) _airJob(ImageRef src, double scale) => (y0, y1) {
      final m = (36 * scale).ceil() + 3;
      final a = math.max(0, y0 - m), b = math.min(src.height, y1 + m);
      final w = src.width, px = src.pixels, n = w * (b - a);
      final dark = Float32List(n);
      for (var i = 0, o = a * w * 4; i < n; i++, o += 4) {
        dark[i] = math.min(px[o], math.min(px[o + 1], px[o + 2])) / 255;
      }
      final db = gaussBlur(dark, w, b - a, 12 * scale);
      var top = 0.0;
      for (var i = (y0 - a) * w; i < (y1 - a) * w; i++) {
        if (db[i] > top) top = db[i];
      }
      return top;
    };

void Function(int, int) _detailJob(ImageRef src, ImageRef dst, ParamMap p, double scale, int margin, double? air) => (y0, y1) {
      final w = src.width;
      final a = math.max(0, y0 - margin), b = math.min(src.height, y1 + margin);
      final from = src.pixels, to = dst.pixels;
      final im = Planes.of(RgbaImage(w, b - a, Uint8List.sublistView(from, a * w * 4, b * w * 4)));
      _detail(im, p, scale, air: air);
      final r = im.r, g = im.g, bl = im.b;
      for (var i = (y0 - a) * w, o = y0 * w * 4, end = y1 * w * 4; o < end; i++, o += 4) {
        to[o] = _byte(r[i]);
        to[o + 1] = _byte(g[i]);
        to[o + 2] = _byte(bl[i]);
        to[o + 3] = 255;
      }
    };

int _byte(double v) => v <= 0 ? 0 : (v >= 1 ? 255 : (v * 255 + .5).toInt());

const _minSharp = .6;

/// Tầm ảnh hưởng (số hàng) của các phép làm mờ trong [_detail] với thông số [p].
int _detailReach(ParamMap p, double scale) {
  int g(double sigma) => 3 * gaussRadius(sigma);
  var m = 1;
  final cn = _p(p, 'detail.colorNoise', 25) / 100;
  if (cn > 0) m += g((.6 + cn * 2.4) * scale);
  if (_p(p, 'detail.noise') > 0) m += 2 * math.max(1, (1.5 * scale).round());
  if (_p(p, 'basic.dehaze') != 0) m += g(12 * scale);
  if (_p(p, 'basic.texture') != 0) m += g(3 * scale);
  if (_p(p, 'basic.clarity') != 0) m += g(22 * scale);
  if (_p(p, 'detail.sharpen', 40) > 0) m += fineReach(math.max(_minSharp, math.max(_p(p, 'detail.radius', 1), 2) * scale));
  return m;
}

/// Bước 3: ống kính, biến đổi, cắt xoay. Trả về null nếu không đổi gì.
Geometry? geometryOf(ParamMap p, int w, int h) => Geometry._of(p, w, h);

Future<void> geometryInto(Geometry g, ImageRef src, ImageRef dst) => forRows(dst.height, math.max(64, 4000000 ~/ dst.width), _geometryJob(g, src, dst));

void Function(int, int) _geometryJob(Geometry g, ImageRef src, ImageRef dst) => (y0, y1) => g.rows(src.pixels, dst.pixels, y0, y1);

/// Cả ba bước, chạy tuần tự trên một luồng (test, công cụ dòng lệnh).
RgbaImage applySpatial(RgbaImage src, ParamMap p, List<ErasePatch> patches, Analysis? ai) {
  final a = applyRetouch(src, p, patches, ai);
  final im = Planes.of(a);
  _detail(im, p, math.max(a.width, a.height) / 1600);
  final b = im.toImage();
  final g = geometryOf(p, b.width, b.height);
  if (g == null) return b;
  final out = Uint8List(g.outW * g.outH * 4);
  g.rows(b.pixels, out, 0, g.outH);
  return RgbaImage(g.outW, g.outH, out);
}

// ── Xóa phông ──

/// Làm mờ hậu cảnh theo mặt nạ người. Mờ có trọng số (1 − mặt nạ) để màu người không loang ra nền.
void _bokeh(Planes im, ParamMap p, PoseInfo? pose) {
  final amount = _p(p, 'bokeh.amount') / 100;
  final light = _p(p, 'bokeh.bgLight') / 100;
  if (pose == null || (amount <= 0 && light == 0)) return;
  final W = im.w, H = im.h, n = W * H;
  var m = Float32List(n);
  final sx = pose.mw / W, sy = pose.mh / H;
  for (var y = 0; y < H; y++) {
    for (var x = 0; x < W; x++) {
      final v = sampleBilinear(pose.mask, pose.mw, pose.mh, (x + .5) * sx - .5, (y + .5) * sy - .5);
      m[y * W + x] = smoothstep(.3, .7, v);
    }
  }
  final edge = math.max(W, H) * (.002 + _p(p, 'bokeh.feather', 30) / 100 * .012);
  m = gaussBlur(m, W, H, edge);
  final bgw = Float32List(n);
  for (var i = 0; i < n; i++) {
    bgw[i] = 1 - m[i];
  }
  final sigma = math.max(W, H) * .02 * amount;
  final wb = sigma >= .5 ? gaussBlur(bgw, W, H, sigma) : bgw;
  final gain = math.pow(2, light * .8).toDouble();
  for (final c in [im.r, im.g, im.b]) {
    Float32List bl = c;
    if (sigma >= .5) {
      final t = Float32List(n);
      for (var i = 0; i < n; i++) {
        t[i] = c[i] * bgw[i];
      }
      bl = gaussBlur(t, W, H, sigma);
      for (var i = 0; i < n; i++) {
        bl[i] = wb[i] > 1e-3 ? bl[i] / wb[i] : c[i];
      }
    }
    for (var i = 0; i < n; i++) {
      final b = (bl[i] * gain).clamp(0.0, 1.0);
      c[i] = c[i] * m[i] + b * (1 - m[i]);
    }
  }
}

// ── Da, khuyết điểm, trang điểm ──

class _Region {
  _Region(this.x0, this.y0, this.w, this.h);
  final int x0, y0, w, h;
}

double _fx(FaceInfo f, int i, int W) => f.u(i) * W;
double _fy(FaceInfo f, int i, int H) => f.v(i) * H;

void _poly(Float32List m, _Region r, FaceInfo f, List<int> idx, int W, int H, {double value = 1}) {
  fillPolygon(m, r.w, r.h, [for (final i in idx) _fx(f, i, W) - r.x0], [for (final i in idx) _fy(f, i, H) - r.y0], value: value);
}

Float32List _crop(Float32List c, int W, _Region r) {
  final out = Float32List(r.w * r.h);
  for (var y = 0; y < r.h; y++) {
    out.setRange(y * r.w, (y + 1) * r.w, c, (r.y0 + y) * W + r.x0);
  }
  return out;
}

void _blendBack(Float32List dst, int W, _Region r, Float32List v, Float32List alpha) {
  for (var y = 0; y < r.h; y++) {
    for (var x = 0; x < r.w; x++) {
      final a = alpha[y * r.w + x];
      if (a <= 0) continue;
      final i = (r.y0 + y) * W + r.x0 + x;
      dst[i] += (v[y * r.w + x] - dst[i]) * a.clamp(0.0, 1.0);
    }
  }
}

void _beautyFace(Planes im, FaceInfo f, ParamMap p, double aspect) {
  final W = im.w, H = im.h;
  final fs = math.sqrt(math.pow(_fx(f, 454, W) - _fx(f, 234, W), 2) + math.pow(_fy(f, 454, H) - _fy(f, 234, H), 2));
  if (fs < 24) return;
  final frontal = f.frontal(aspect);

  // Khung làm việc quanh mặt.
  var x0 = W.toDouble(), y0 = H.toDouble(), x1 = 0.0, y1 = 0.0;
  for (final i in faceOval) {
    x0 = math.min(x0, _fx(f, i, W));
    x1 = math.max(x1, _fx(f, i, W));
    y0 = math.min(y0, _fy(f, i, H));
    y1 = math.max(y1, _fy(f, i, H));
  }
  final pad = fs * .25;
  final r = _Region((x0 - pad).floor().clamp(0, W - 1), (y0 - pad).floor().clamp(0, H - 1), 0, 0);
  final rw = ((x1 + pad).ceil().clamp(0, W) - r.x0), rh = ((y1 + pad).ceil().clamp(0, H) - r.y0);
  if (rw < 8 || rh < 8) return;
  final reg = _Region(r.x0, r.y0, rw, rh);
  final n = rw * rh;

  // Mặt nạ da: hình mặt trừ mắt, mày, môi.
  final skin = Float32List(n);
  _poly(skin, reg, f, faceOval, W, H);
  final holes = Float32List(n);
  for (final part in [eyeLeft, eyeRight, browLeft, browRight, lipsOuter]) {
    _poly(holes, reg, f, part, W, H);
  }
  final holesGrown = boxBlur(holes, rw, rh, math.max(1, (fs * .02).round()));
  for (var i = 0; i < n; i++) {
    skin[i] *= holesGrown[i] > .02 ? 0 : 1;
  }
  final ch = [_crop(im.r, W, reg), _crop(im.g, W, reg), _crop(im.b, W, reg)];
  // Chỉ giữ điểm có màu gần màu da (loại kính, tóc, râu, bóng tối gắt).
  _skinColorGate(skin, ch, n);
  final skinSoft = gaussBlur(skin, rw, rh, fs * .02);

  // 1. Khuyết điểm tự động.
  if (_p(p, 'blemish.auto') > 0) {
    final sens = _p(p, 'blemish.sensitivity', 50) / 100;
    final y = Float32List(n);
    for (var i = 0; i < n; i++) {
      y[i] = .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
    }
    final yb = gaussBlur(y, rw, rh, fs * .03);
    final rb = gaussBlur(ch[0], rw, rh, fs * .03);
    final spot = Float32List(n);
    final darkThr = .055 - .035 * sens, redThr = .07 - .045 * sens;
    final dark = _p(p, 'blemish.acne', 1) > 0 || _p(p, 'blemish.marks', 1) > 0;
    final red = _p(p, 'blemish.red', 1) > 0 || _p(p, 'blemish.acne', 1) > 0;
    for (var i = 0; i < n; i++) {
      if (skin[i] < .5) continue;
      var s = 0.0;
      if (dark) s = math.max(s, smoothstep(darkThr, darkThr * 1.8, yb[i] - y[i]));
      if (red) {
        final redness = (ch[0][i] - (ch[1][i] + ch[2][i]) / 2) - (rb[i] - yb[i]);
        s = math.max(s, smoothstep(redThr, redThr * 1.8, redness));
      }
      spot[i] = s;
    }
    final spotGrown = gaussBlur(boxBlur(spot, rw, rh, math.max(1, (fs * .012).round())), rw, rh, fs * .006);
    for (var i = 0; i < n; i++) {
      spotGrown[i] = (spotGrown[i] * 3).clamp(0.0, 1.0) * skinSoft[i];
    }
    for (var c = 0; c < 3; c++) {
      final base = gaussBlur(ch[c], rw, rh, fs * .03), fine = gaussBlur(ch[c], rw, rh, math.max(.8, fs * .003));
      final healed = Float32List(n);
      for (var i = 0; i < n; i++) {
        healed[i] = base[i] + (ch[c][i] - fine[i]);
      }
      for (var i = 0; i < n; i++) {
        ch[c][i] += (healed[i] - ch[c][i]) * spotGrown[i];
      }
    }
  }

  // 2. Làm mịn và đều màu da.
  final smooth = _p(p, 'skin.smooth') / 100, pores = _p(p, 'skin.pores') / 100, even = _p(p, 'skin.even') / 100;
  // Kéo riêng Làm mịn / Làm đều màu (Cường độ = 0) vẫn có tác dụng.
  final amount = math.max(_p(p, 'skin.amount') / 100, math.max(smooth, even * .8)), wrinkles = _p(p, 'blemish.wrinkles') / 100;
  if (amount > 0 || wrinkles > 0) {
    final rad = math.max(2, (fs * .018 * (.5 + smooth * 1.3 + wrinkles * .5)).round());
    final eps = math.pow(.015 + .1 * smooth + .03 * wrinkles, 2).toDouble();
    final keep = (.35 - .15 * smooth + pores * .45).clamp(0.0, 1.0);
    final a = math.min(1.0, amount + wrinkles * .6);
    final alpha = Float32List(n);
    for (var i = 0; i < n; i++) {
      alpha[i] = skinSoft[i] * a;
    }
    var sw = 0.0;
    final mean = [0.0, 0.0, 0.0];
    for (var i = 0; i < n; i++) {
      sw += skin[i];
    }
    for (var c = 0; c < 3; c++) {
      final sm = guidedFilter(ch[c], rw, rh, rad, eps);
      final fine = gaussBlur(ch[c], rw, rh, math.max(1.0, fs * .004));
      for (var i = 0; i < n; i++) {
        sm[i] += (ch[c][i] - fine[i]) * keep;
      }
      if (even > 0 && sw > 0) {
        for (var i = 0; i < n; i++) {
          mean[c] += sm[i] * skin[i];
        }
        mean[c] /= sw;
        final low = gaussBlur(sm, rw, rh, fs * .08);
        for (var i = 0; i < n; i++) {
          sm[i] += (mean[c] - low[i]) * .35 * even * skinSoft[i];
        }
      }
      for (var i = 0; i < n; i++) {
        ch[c][i] += (sm[i] - ch[c][i]) * alpha[i];
      }
    }
  }

  // 3. Quầng thâm mắt: nâng sáng vùng dưới mắt về độ sáng của má.
  final bags = _p(p, 'blemish.eyeBags') / 100;
  if (bags > 0 && frontal) {
    final under = Float32List(n);
    for (final lid in [lidLowerRight, lidLowerLeft]) {
      final xs = [for (final i in lid) _fx(f, i, W) - reg.x0];
      final ys = [for (final i in lid) _fy(f, i, H) - reg.y0];
      fillPolygon(under, rw, rh, [...xs, ...xs.reversed], [...ys, ...ys.reversed.map((v) => v + fs * .07)]);
    }
    final m = gaussBlur(under, rw, rh, fs * .025);
    var cheek = [0.0, 0.0, 0.0];
    var cn = 0;
    for (final ci in [205, 425]) {
      final cx = (_fx(f, ci, W) - reg.x0).round(), cy = (_fy(f, ci, H) - reg.y0).round();
      for (var dy = -3; dy <= 3; dy++) {
        for (var dx = -3; dx <= 3; dx++) {
          final xx = (cx + dx).clamp(0, rw - 1), yy = (cy + dy).clamp(0, rh - 1);
          for (var c = 0; c < 3; c++) {
            cheek[c] += ch[c][yy * rw + xx];
          }
          cn++;
        }
      }
    }
    cheek = [for (final v in cheek) v / cn];
    final cy = .299 * cheek[0] + .587 * cheek[1] + .114 * cheek[2];
    for (var i = 0; i < n; i++) {
      final a = m[i] * bags * .8;
      if (a <= 0) continue;
      final y = .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
      final lift = math.max(0.0, cy - y);
      for (var c = 0; c < 3; c++) {
        ch[c][i] += (lift + (cheek[c] - cy) - (ch[c][i] - y)) * a * .7;
      }
    }
  }

  // 4. Trang điểm (chỉ khi mặt đủ thẳng).
  if (frontal) _makeup(ch, reg, f, p, W, H, fs, skinSoft);

  final ones = Float32List(n)..fillRange(0, n, 1);
  _blendBack(im.r, W, reg, ch[0], ones);
  _blendBack(im.g, W, reg, ch[1], ones);
  _blendBack(im.b, W, reg, ch[2], ones);
}

void _skinColorGate(Float32List skin, List<Float32List> ch, int n) {
  // Màu da trung vị (theo Y, Cb, Cr) trong vùng mặt.
  final ys = <double>[], cbs = <double>[], crs = <double>[];
  for (var i = 0; i < n; i += 3) {
    if (skin[i] < .5) continue;
    final r = ch[0][i], g = ch[1][i], b = ch[2][i];
    final y = .299 * r + .587 * g + .114 * b;
    ys.add(y);
    cbs.add(b - y);
    crs.add(r - y);
  }
  if (ys.length < 20) return;
  double med(List<double> v) => (v..sort())[v.length ~/ 2];
  final my = med(ys), mcb = med(cbs), mcr = med(crs);
  for (var i = 0; i < n; i++) {
    if (skin[i] <= 0) continue;
    final r = ch[0][i], g = ch[1][i], b = ch[2][i];
    final y = .299 * r + .587 * g + .114 * b;
    final dc = math.sqrt(math.pow(b - y - mcb, 2) + math.pow(r - y - mcr, 2));
    final dy = (y - my) / math.max(.08, my);
    final w = math.exp(-dc * dc / (2 * .045 * .045)) * math.exp(-math.max(0.0, -dy - .35) * 6);
    skin[i] *= w.clamp(0.0, 1.0);
  }
}

List<double> _rgb(int c) => [((c >> 16) & 255) / 255, ((c >> 8) & 255) / 255, (c & 255) / 255];

void _makeup(List<Float32List> ch, _Region reg, FaceInfo f, ParamMap p, int W, int H, double fs, Float32List skinSoft) {
  final rw = reg.w, rh = reg.h, n = rw * rh;
  final manual = _p(p, 'makeup.mode') > 0;
  double amt(String part) => _p(p, 'makeup.$part') / 100;
  List<double> col(String part) => _rgb(makeupSwatches[_p(p, 'makeup.c_$part', 1).round().clamp(0, makeupSwatches.length - 1)]);

  late double lipA, blushA, browA, eyeA, contourA;
  late List<double> lipC, blushC, eyeC;
  var gloss = _p(p, 'makeup.gloss', 30) / 100, natural = .5;
  if (manual) {
    lipA = amt('lip');
    blushA = amt('blush');
    browA = amt('brow');
    eyeA = amt('eye');
    contourA = amt('contour');
    lipC = col('lip');
    blushC = col('blush');
    eyeC = col('eye');
  } else {
    if (!p.containsKey('makeup.look')) return;
    final k = _p(p, 'makeup.autoAmount', 50) / 50;
    natural = _p(p, 'makeup.natural', 70) / 100;
    final l = makeupLooks[_p(p, 'makeup.look').round().clamp(0, makeupLooks.length - 1)];
    lipC = _rgb(l.$1);
    lipA = l.$2 * k;
    blushC = _rgb(l.$3);
    blushA = l.$4 * k;
    browA = l.$5 * k;
    eyeC = _rgb(l.$6);
    eyeA = l.$7 * k;
    contourA = l.$8 * k;
    gloss = .3;
  }

  // Son môi: giữ độ sáng (nếp môi), thay sắc màu.
  if (lipA > 0) {
    final m = Float32List(n);
    _poly(m, reg, f, lipsOuter, W, H);
    _poly(m, reg, f, lipsInner, W, H, value: 0);
    final ms = gaussBlur(m, rw, rh, math.max(.8, fs * .006));
    final ty = .299 * lipC[0] + .587 * lipC[1] + .114 * lipC[2];
    final y = Float32List(n);
    for (var i = 0; i < n; i++) {
      y[i] = .299 * ch[0][i] + .587 * ch[1][i] + .114 * ch[2][i];
    }
    final yb = gaussBlur(y, rw, rh, fs * .01);
    for (var i = 0; i < n; i++) {
      final a = ms[i] * lipA.clamp(0.0, 1.0);
      if (a <= 0) continue;
      final keepY = natural * .6 + .4;
      final ny = y[i] * keepY + ty * (1 - keepY);
      final hi = math.max(0.0, y[i] - yb[i]) * gloss * 2.5;
      for (var c = 0; c < 3; c++) {
        final target = (lipC[c] - ty) + ny + hi;
        ch[c][i] += (target - ch[c][i]) * a;
      }
    }
  }

  // Má hồng.
  if (blushA > 0) {
    final m = Float32List(n);
    for (final ci in [205, 425]) {
      stampCircle(m, rw, rh, _fx(f, ci, W) - reg.x0, _fy(f, ci, H) - reg.y0, fs * .11, soft: 1);
    }
    final ms = gaussBlur(m, rw, rh, fs * .04);
    for (var i = 0; i < n; i++) {
      final a = ms[i] * skinSoft[i] * blushA * .9;
      if (a <= 0) continue;
      for (var c = 0; c < 3; c++) {
        final v = ch[c][i];
        ch[c][i] = v + (v * blushC[c] * 1.15 - v) * a + (blushC[c] - v) * a * .2;
      }
    }
  }

  // Kẻ mày: tô đậm phần mày (giữ sợi lông nhờ hòa theo độ tối gốc).
  if (browA > 0) {
    final m = Float32List(n);
    _poly(m, reg, f, browLeft, W, H);
    _poly(m, reg, f, browRight, W, H);
    final ms = gaussBlur(m, rw, rh, math.max(.8, fs * .008));
    const brow = [.23, .17, .14];
    for (var i = 0; i < n; i++) {
      final a = ms[i] * browA * .6;
      if (a <= 0) continue;
      for (var c = 0; c < 3; c++) {
        ch[c][i] += (ch[c][i] * brow[c] / .2 * .6 - ch[c][i]) * a;
      }
    }
  }

  // Phấn mắt: vùng mí trên, kéo lên về phía mày.
  if (eyeA > 0) {
    final m = Float32List(n);
    for (final lid in [lidUpperRight, lidUpperLeft]) {
      final xs = [for (final i in lid) _fx(f, i, W) - reg.x0];
      final ys = [for (final i in lid) _fy(f, i, H) - reg.y0];
      fillPolygon(m, rw, rh, [...xs, ...xs.reversed], [...ys, ...ys.reversed.map((v) => v - fs * .06)]);
    }
    for (final e in [eyeLeft, eyeRight]) {
      _poly(m, reg, f, e, W, H, value: 0);
    }
    final ms = gaussBlur(m, rw, rh, fs * .015);
    for (var i = 0; i < n; i++) {
      final a = ms[i] * eyeA * .6;
      if (a <= 0) continue;
      for (var c = 0; c < 3; c++) {
        ch[c][i] += (ch[c][i] * eyeC[c] * 1.1 - ch[c][i]) * a;
      }
    }
  }

  // Tạo khối: tối nhẹ dưới gò má và hai bên hàm.
  if (contourA > 0) {
    final m = Float32List(n);
    for (final ci in [147, 376, 136, 365]) {
      stampCircle(m, rw, rh, _fx(f, ci, W) - reg.x0, _fy(f, ci, H) - reg.y0, fs * .09, soft: 1);
    }
    final ms = gaussBlur(m, rw, rh, fs * .04);
    for (var i = 0; i < n; i++) {
      final a = ms[i] * skinSoft[i] * contourA * .25;
      if (a <= 0) continue;
      ch[0][i] *= 1 - a * .9;
      ch[1][i] *= 1 - a;
      ch[2][i] *= 1 - a * 1.05;
    }
  }
}

// ── Nắn dáng ──

Planes _reshape(Planes im, ParamMap p, List<FaceInfo> faces, PoseInfo? pose, double aspect) {
  final faceK = _p(p, 'shape.face') / 100, jawK = _p(p, 'shape.jaw') / 100, eyeK = _p(p, 'shape.eyes') / 100;
  final slim = _p(p, 'shape.slim') / 100, waist = _p(p, 'shape.waist') / 100, legs = _p(p, 'shape.legs') / 100;
  final keepBg = _p(p, 'shape.keepBg', 40) / 100;
  final W = im.w, H = im.h;
  final hasFace = faces.isNotEmpty && (faceK != 0 || jawK != 0 || eyeK != 0);
  final hasBody = pose != null && (slim != 0 || waist != 0);
  if (!hasFace && !hasBody && (pose == null || legs == 0)) return im;

  final dx = Float32List(W * H), dy = Float32List(W * H);

  // Mặt: kéo hàm/má vào tâm, phóng to mắt.
  if (hasFace) {
    for (final f in faces) {
      if (!f.frontal(aspect)) continue;
      final fs = math.sqrt(math.pow((f.u(454) - f.u(234)) * W, 2) + math.pow((f.v(454) - f.v(234)) * H, 2));
      final cx = (f.u(1) + f.u(152)) / 2 * W, cy = (f.v(1) + f.v(152)) / 2 * H;
      final rad = fs * .2;
      void push(double px, double py, double k) {
        final vx = cx - px, vy = cy - py, len = math.sqrt(vx * vx + vy * vy) + 1e-6;
        final mx = vx / len * fs * .06 * k, my = vy / len * fs * .06 * k;
        final x0 = (px - rad * 3).floor().clamp(0, W - 1), x1 = (px + rad * 3).ceil().clamp(0, W - 1);
        final y0 = (py - rad * 3).floor().clamp(0, H - 1), y1 = (py + rad * 3).ceil().clamp(0, H - 1);
        for (var y = y0; y <= y1; y++) {
          for (var x = x0; x <= x1; x++) {
            final d2 = (x - px) * (x - px) + (y - py) * (y - py);
            final wgt = math.exp(-d2 / (2 * rad * rad));
            dx[y * W + x] -= mx * wgt;
            dy[y * W + x] -= my * wgt;
          }
        }
      }

      for (final i in [...jawRight, ...jawLeft, 93, 323]) {
        push(f.u(i) * W, f.v(i) * H, faceK * .7);
      }
      for (final i in [172, 136, 150, 149, 397, 365, 379, 378]) {
        push(f.u(i) * W, f.v(i) * H, jawK * .8);
      }
      if (eyeK != 0) {
        for (final e in [eyeLeft, eyeRight]) {
          var ex = 0.0, ey = 0.0;
          for (final i in e) {
            ex += f.u(i) * W;
            ey += f.v(i) * H;
          }
          ex /= e.length;
          ey /= e.length;
          final r = fs * .12;
          final x0 = (ex - r).floor().clamp(0, W - 1), x1 = (ex + r).ceil().clamp(0, W - 1);
          final y0 = (ey - r).floor().clamp(0, H - 1), y1 = (ey + r).ceil().clamp(0, H - 1);
          for (var y = y0; y <= y1; y++) {
            for (var x = x0; x <= x1; x++) {
              final ox = x - ex, oy = y - ey, d = math.sqrt(ox * ox + oy * oy);
              final k = math.pow((1 - d / r).clamp(0.0, 1.0), 2) * eyeK * .3;
              dx[y * W + x] -= ox * k;
              dy[y * W + x] -= oy * k;
            }
          }
        }
      }
    }
  }

  // Thân: co ngang về trục người, mạnh ở eo.
  if (hasBody) {
    final sx = (pose.u(11) + pose.u(12)) / 2 * W, sy = (pose.v(11) + pose.v(12)) / 2 * H;
    final hx = (pose.u(23) + pose.u(24)) / 2 * W, hy = (pose.v(23) + pose.v(24)) / 2 * H;
    final ax = (pose.u(27) + pose.u(28)) / 2 * W, ay = (pose.v(27) + pose.v(28)) / 2 * H;
    final torso = math.max(8.0, hy - sy), waistY = sy + torso * .65;
    final bodyW = math.max(8.0, (pose.u(11) - pose.u(12)).abs() * W);
    final mask = gaussBlur(pose.mask, pose.mw, pose.mh, math.max(1.0, bodyW / 4 * (1 - keepBg * .7) * pose.mw / W));
    final top = sy - torso * .3, bottom = math.max(ay, hy) + torso * .2;
    for (var y = 0; y < H; y++) {
      if (y < top || y > bottom) continue;
      double cx;
      if (y < hy) {
        cx = sx + (hx - sx) * ((y - sy) / torso).clamp(0.0, 1.0);
      } else {
        cx = hx + (ax - hx) * ((y - hy) / math.max(1.0, ay - hy)).clamp(0.0, 1.0);
      }
      final edge = smoothstep(top, top + torso * .3, y.toDouble()) * (1 - smoothstep(bottom - torso * .3, bottom, y.toDouble()));
      final wy = math.exp(-math.pow((y - waistY) / (torso * .2), 2));
      final k = (slim * .14 + waist * .26 * wy) * edge;
      if (k == 0) continue;
      for (var x = 0; x < W; x++) {
        final mv = sampleBilinear(mask, pose.mw, pose.mh, x / W * pose.mw - .5, y / H * pose.mh - .5);
        final wgt = math.pow(mv, 1 + keepBg * 2).toDouble();
        if (wgt < .01) continue;
        dx[y * W + x] += (x - cx) * k * wgt;
      }
    }
  }

  var out = hasFace || hasBody ? remap(im, W, H, (x, y, o) {
    final i = y * W + x;
    o[0] = x + dx[i];
    o[1] = y + dy[i];
  }) : im;

  // Kéo dài chân: giãn đoạn từ hông xuống mắt cá, ảnh cao thêm.
  if (pose != null && legs != 0) {
    final hy = (pose.v(23) + pose.v(24)) / 2 * H;
    final fy = math.min(H - 1.0, math.max(pose.v(27), pose.v(28)) * H);
    if (fy > hy + 8) {
      final f = 1 + legs * .12;
      final span = fy - hy, delta = span * (f - 1);
      final oh = (H + delta).round();
      out = remap(out, W, oh, (x, y, o) {
        o[0] = x.toDouble();
        if (y < hy) {
          o[1] = y.toDouble();
        } else if (y < hy + span * f) {
          o[1] = hy + (y - hy) / f;
        } else {
          o[1] = y - delta;
        }
      });
    }
  }
  return out;
}

// ── Chi tiết: giảm nhiễu, làm nét, kết cấu, độ rõ, khử sương ──

void _detail(Planes im, ParamMap p, double scale, {double? air}) {
  final W = im.w, H = im.h, n = W * H;
  final noise = _p(p, 'detail.noise') / 100, colorNoise = _p(p, 'detail.colorNoise', 25) / 100;
  final sharpen = _p(p, 'detail.sharpen', 40) / 100, radius = _p(p, 'detail.radius', 1), masking = _p(p, 'detail.masking') / 100;
  final texture = _p(p, 'basic.texture') / 100, clarity = _p(p, 'basic.clarity') / 100, dehaze = _p(p, 'basic.dehaze') / 100;

  if (colorNoise > 0) {
    final y = im.luma();
    final cb = Float32List(n), cr = Float32List(n);
    for (var i = 0; i < n; i++) {
      cb[i] = im.b[i] - y[i];
      cr[i] = im.r[i] - y[i];
    }
    final s = (.6 + colorNoise * 2.4) * scale;
    final cb2 = gaussBlur(cb, W, H, s), cr2 = gaussBlur(cr, W, H, s);
    for (var i = 0; i < n; i++) {
      final r = y[i] + cr2[i], b = y[i] + cb2[i];
      final g = (y[i] - .299 * r - .114 * b) / .587;
      im.r[i] = r;
      im.g[i] = g;
      im.b[i] = b;
    }
  }
  if (noise > 0) {
    final y = im.luma();
    final ys = guidedFilter(y, W, H, math.max(1, (1.5 * scale).round()), math.pow(.012 + .05 * noise, 2).toDouble());
    for (var i = 0; i < n; i++) {
      final d = (ys[i] - y[i]) * noise.clamp(0.0, 1.0);
      im.r[i] += d;
      im.g[i] += d;
      im.b[i] += d;
    }
  }
  if (dehaze != 0) {
    // Kênh tối làm mờ → độ truyền; ánh sáng nền = sáng nhất của kênh tối.
    final dark = Float32List(n);
    var a = air ?? 0.0;
    for (var i = 0; i < n; i++) {
      dark[i] = math.min(im.r[i], math.min(im.g[i], im.b[i]));
    }
    final db = gaussBlur(dark, W, H, 12 * scale);
    if (air == null) {
      for (var i = 0; i < n; i++) {
        if (db[i] > a) a = db[i];
      }
    }
    a = math.max(a, .5);
    for (var i = 0; i < n; i++) {
      if (dehaze > 0) {
        final t = math.max(.25, 1 - dehaze * .85 * db[i] / a);
        for (final c in im.ch) {
          c[i] = (c[i] - a) / t + a;
        }
      } else {
        final k = -dehaze * .5;
        for (final c in im.ch) {
          c[i] += (a * .9 - c[i]) * k;
        }
      }
    }
  }
  void localContrast(double sigma, double amt, {bool mid = false}) {
    if (amt == 0) return;
    final y = im.luma();
    final yb = gaussBlur(y, W, H, sigma);
    for (var i = 0; i < n; i++) {
      var d = (y[i] - yb[i]) * amt;
      if (mid) {
        final e = 2 * y[i] - 1;
        d *= 1 - math.min(1.0, e * e) * .6;
      }
      im.r[i] += d;
      im.g[i] += d;
      im.b[i] += d;
    }
  }

  localContrast(3 * scale, texture * .9);
  localContrast(22 * scale, clarity * .6, mid: true);
  if (sharpen > 0) {
    final y = im.luma();
    // Ảnh nhỏ (vd. ảnh từ tin nhắn): bán kính không xuống dưới nửa điểm ảnh, nếu không làm nét mất tác dụng.
    final yb = fineBlur(y, W, H, math.max(_minSharp, radius * scale));
    final yb2 = masking > 0 ? fineBlur(y, W, H, math.max(_minSharp, 2 * scale)) : null;
    for (var i = 0; i < n; i++) {
      var d = (y[i] - yb[i]) * sharpen * 1.2;
      if (yb2 != null) d *= smoothstep(masking * .02, masking * .06 + .001, (y[i] - yb2[i]).abs());
      im.r[i] += d;
      im.g[i] += d;
      im.b[i] += d;
    }
  }
}

// ── Ống kính, biến đổi, cắt xoay ──

/// Tỉ lệ cắt (crop.ratio). Thứ tự được lưu trong dự án: chỉ thêm vào cuối.
const cropRatios = <double?>[null, 1, 4 / 5, 2 / 3, 9 / 16, 16 / 9, 3 / 4, 4 / 3, 3 / 2, 5 / 4];

/// Khung cắt tự do (crop.l, t, r, b trong 0..1 của khung đã xoay). Null = chưa kéo khung.
({double l, double t, double r, double b})? cropRect(ParamMap p) {
  if (!p.containsKey('crop.r')) return null;
  final l = _p(p, 'crop.l').clamp(0.0, .98), t = _p(p, 'crop.t').clamp(0.0, .98);
  return (l: l, t: t, r: _p(p, 'crop.r', 1).clamp(l + .02, 1.0), b: _p(p, 'crop.b', 1).clamp(t + .02, 1.0));
}

/// Phép biến hình ngược: điểm trên ảnh ra → điểm trên ảnh vào.
class Geometry {
  Geometry._(this.w, this.h, this.outW, this.outH, this._x0, this._y0, this._zoom, this._co, this._si, this._rot90, this._flip, this._vert, this._horiz, this._sc, this._dist);

  final int w, h, outW, outH;
  final double _x0, _y0, _zoom, _co, _si, _vert, _horiz, _sc, _dist;
  final int _rot90;
  final bool _flip;

  static Geometry? _of(ParamMap p, int iw, int ih) {
    final dist = _p(p, 'lens.distortion') / 100;
    final vert = _p(p, 'transform.vertical') / 100, horiz = _p(p, 'transform.horizontal') / 100;
    final rotT = _p(p, 'transform.rotate') * math.pi / 180, sc = _p(p, 'transform.scale', 100) / 100;
    final angle = _p(p, 'crop.angle') * math.pi / 180 + rotT;
    final ratio = cropRatios[_p(p, 'crop.ratio').round().clamp(0, cropRatios.length - 1)];
    final rect = cropRect(p);
    final rot90 = _p(p, 'crop.rot90').round() % 4, flip = _p(p, 'crop.flip') > 0;
    final full = rect == null || (rect.l <= 0 && rect.t <= 0 && rect.r >= 1 && rect.b >= 1);
    if (dist == 0 && vert == 0 && horiz == 0 && angle == 0 && sc == 1 && full && (rect != null || ratio == null) && rot90 == 0 && !flip) return null;

    // Khung sau khi xoay 90°.
    final swap = rot90 % 2 == 1;
    final fw = (swap ? ih : iw).toDouble(), fh = (swap ? iw : ih).toDouble();
    // Phóng to để xoay thẳng không lộ góc trống.
    final ca = math.cos(angle).abs(), sa = math.sin(angle).abs();
    final zoom = angle == 0 ? 1.0 : math.max((fw * ca + fh * sa) / fw, (fw * sa + fh * ca) / fh);
    var x0 = 0.0, y0 = 0.0, ow = fw, oh = fh;
    if (rect != null) {
      x0 = rect.l * fw;
      y0 = rect.t * fh;
      ow = (rect.r - rect.l) * fw;
      oh = (rect.b - rect.t) * fh;
    } else if (ratio != null) {
      // Chưa kéo khung: lấy khung lớn nhất ở giữa theo tỉ lệ.
      if (fw / fh > ratio) {
        ow = fh * ratio;
      } else {
        oh = fw / ratio;
      }
      x0 = (fw - ow) / 2;
      y0 = (fh - oh) / 2;
    }
    final outW = ow.round().clamp(1, 100000), outH = oh.round().clamp(1, 100000);
    return Geometry._(iw, ih, outW, outH, x0 - fw / 2, y0 - fh / 2, zoom, math.cos(-angle), math.sin(-angle), rot90, flip, vert, horiz, sc, dist);
  }

  /// Vẽ các hàng [y0]..[y1) của ảnh ra, lấy mẫu song tuyến từ [src].
  void rows(Uint8List src, Uint8List dst, int y0, int y1) {
    final cx = w / 2, cy = h / 2, diag = cx * cx + cy * cy;
    final maxX = w - 1.0, maxY = h - 1.0, stride = w * 4;
    var o = y0 * outW * 4;
    for (var y = y0; y < y1; y++) {
      final v0 = (y + .5 + _y0) / _zoom;
      for (var x = 0; x < outW; x++, o += 4) {
        // Tọa độ trong khung (gốc ở giữa), bỏ xoay thẳng.
        final u0 = (x + .5 + _x0) / _zoom;
        var u = u0 * _co - v0 * _si;
        final v = u0 * _si + v0 * _co;
        if (_flip) u = -u;
        // Bỏ xoay 90°.
        double sx, sy;
        switch (_rot90) {
          case 1:
            sx = v;
            sy = -u;
          case 2:
            sx = -u;
            sy = -v;
          case 3:
            sx = -v;
            sy = u;
          default:
            sx = u;
            sy = v;
        }
        // Biến đổi phối cảnh và tỉ lệ.
        sx /= _sc;
        sy /= _sc;
        sx *= 1 + _vert * .35 * (sy / h);
        sy *= 1 + _horiz * .35 * (sx / w);
        // Méo ống kính.
        if (_dist != 0) {
          final k = 1 - _dist * .15 * (sx * sx + sy * sy) / diag;
          sx *= k;
          sy *= k;
        }
        sx += cx - .5;
        sy += cy - .5;
        if (sx < 0) sx = 0;
        if (sy < 0) sy = 0;
        if (sx > maxX) sx = maxX;
        if (sy > maxY) sy = maxY;
        final ix = sx.toInt(), iy = sy.toInt();
        final fx = sx - ix, fy = sy - iy;
        final i = iy * stride + ix * 4;
        final dx = ix + 1 < w ? 4 : 0, dy = iy + 1 < h ? stride : 0;
        for (var c = 0; c < 3; c++) {
          final j = i + c;
          final a = src[j] + (src[j + dx] - src[j]) * fx, b = src[j + dy] + (src[j + dy + dx] - src[j + dy]) * fx;
          dst[o + c] = (a + (b - a) * fy + .5).toInt();
        }
        dst[o + 3] = 255;
      }
    }
  }
}

/// Ước lượng góc nghiêng đường chân trời / đường thẳng chính (độ), dùng cho "Tự cân ngang".
/// Dùng tensor cấu trúc (gradient lấy trung bình theo cửa sổ) nên không bị răng cưa đánh lừa.
double estimateTilt(RgbaImage img, {int mode = 0}) {
  final t = measureTilt(img, mode: mode);
  // Không có đường thẳng nào nổi hẳn lên thì để yên, còn hơn xoay sai.
  return t.sure < 1.5 || t.gain < 2 ? 0 : t.degrees;
}

/// Góc nghiêng rõ nhất, kèm độ nổi bật so với mọi góc khác ([sure]) và so với "ảnh vốn đã thẳng" ([gain]).
({double degrees, double sure, double gain}) measureTilt(RgbaImage img, {int mode = 0}) {
  // Thu nhỏ về ~600 px cho nhanh.
  final k = math.max(1, (math.max(img.width, img.height) / 600).ceil());
  final w = img.width ~/ k, h = img.height ~/ k;
  final y = Float32List(w * h);
  for (var yy = 0; yy < h; yy++) {
    for (var xx = 0; xx < w; xx++) {
      final o = ((yy * k) * img.width + xx * k) * 4;
      y[yy * w + xx] = (.299 * img.pixels[o] + .587 * img.pixels[o + 1] + .114 * img.pixels[o + 2]) / 255;
    }
  }
  final ys = gaussBlur(y, w, h, 1);
  final jxx = Float32List(w * h), jyy = Float32List(w * h), jxy = Float32List(w * h);
  for (var yy = 1; yy < h - 1; yy++) {
    for (var xx = 1; xx < w - 1; xx++) {
      final i = yy * w + xx;
      final gx = (ys[i + 1] - ys[i - 1]) / 2, gy = (ys[i + w] - ys[i - w]) / 2;
      jxx[i] = gx * gx;
      jyy[i] = gy * gy;
      jxy[i] = gx * gy;
    }
  }
  final sxx = gaussBlur(jxx, w, h, 6), syy = gaussBlur(jyy, w, h, 6), sxy = gaussBlur(jxy, w, h, 6);
  // Bỏ phiếu riêng cho cạnh ngang và cạnh dọc, −15..15° bước 0,25°.
  const half = 60, bins = half * 2 + 1;
  final hor = Float64List(bins), ver = Float64List(bins);
  for (var i = 0; i < w * h; i++) {
    final a = sxx[i], b = syy[i], c = sxy[i];
    final tr = a + b;
    if (tr < 1e-4) continue;
    final coh = math.sqrt((a - b) * (a - b) + 4 * c * c) / tr;
    if (coh < .75) continue;
    // Hướng gradient chính (độ). Cạnh ngang ⇔ gradient ±90°; cạnh dọc ⇔ gradient 0°.
    final g = .5 * math.atan2(2 * c, a - b) * 180 / math.pi;
    final flat = g.abs() > 45;
    final tilt = flat ? (g > 0 ? g - 90 : g + 90) : g;
    if (tilt.abs() > 15) continue;
    // Căn bậc hai: một cạnh thật gắt không át hết các đường khác.
    (flat ? hor : ver)[(tilt * 4).round() + half] += math.sqrt(tr) * math.pow(coh, 4);
  }
  Float64List smooth(Float64List v) => Float64List.fromList([
        for (var i = 0; i < bins; i++)
          [for (var d = -4; d <= 4; d++) i + d >= 0 && i + d < bins ? v[i + d] * math.exp(-d * d / 6) : 0.0].reduce((a, b) => a + b),
      ]);
  final sh = smooth(hor), sv = smooth(ver);
  final score = Float64List(bins);
  var mean = 0.0;
  for (var i = 0; i < bins; i++) {
    final v = switch (mode) { 1 => sh[i], 2 => sv[i], _ => sh[i] + sv[i] };
    mean += v / bins;
    // Người ta hiếm khi chụp nghiêng nhiều: góc lớn cần bằng chứng rõ hơn.
    final t = (i - half) / 4;
    score[i] = v * (.35 + .65 * math.exp(-t * t / 50));
  }
  var best = half;
  for (var i = 0; i < bins; i++) {
    if (score[i] > score[best]) best = i;
  }
  final deg = (best - half) / 4;
  return (degrees: deg.abs() < .3 ? 0 : -deg, sure: mean <= 0 ? 0 : score[best] / mean, gain: score[best] / math.max(score[half], 1e-9));
}
