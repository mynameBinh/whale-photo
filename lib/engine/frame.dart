import 'dart:math' as math;
import 'dart:typed_data';

import 'pipeline.dart';

/// Tỉ lệ khung (frame.ratio): 0 = giữ tỉ lệ ảnh.
const frameRatios = <double?>[null, 1, 4 / 5, 9 / 16, 16 / 9];
const frameRatioNames = ['Giữ tỉ lệ', '1:1', '4:5', '9:16', '16:9'];

/// Màu nền khung (frame.color). Mục cuối = nền là chính ảnh làm mờ.
const frameColors = <int?>[0xFFFAFAF7, 0xFF141414, 0xFFF0E7D8, 0xFFE9C9C4, null];
const frameColorNames = ['Trắng', 'Đen', 'Kem', 'Hồng', 'Ảnh mờ'];

bool frameActive(ParamMap p) => (p['frame.size'] ?? 0) > 0 || (p['frame.ratio'] ?? 0) >= 1 || (p['frame.round'] ?? 0) > 0;

/// Đặt ảnh vào khung: viền đều quanh ảnh, nới thêm để đúng tỉ lệ (vd. ảnh dọc vào khung vuông Instagram),
/// bo góc ảnh. Chạy sau bước màu nên màu khung không bị bộ lọc làm đổi.
RgbaImage applyFrame(RgbaImage im, ParamMap p) {
  if (!frameActive(p)) return im;
  final w = im.width, h = im.height;
  final margin = ((p['frame.size'] ?? 0) / 100 * math.max(w, h)).round();
  final ratio = frameRatios[(p['frame.ratio'] ?? 0).round().clamp(0, frameRatios.length - 1)];
  var cw = w + margin * 2, ch = h + margin * 2;
  if (ratio != null) {
    if (cw / ch < ratio) {
      cw = (ch * ratio).round();
    } else {
      ch = (cw / ratio).round();
    }
  }
  final out = Uint8List(cw * ch * 4);
  final color = frameColors[(p['frame.color'] ?? 0).round().clamp(0, frameColors.length - 1)];
  if (color != null) {
    final r = (color >> 16) & 255, g = (color >> 8) & 255, b = color & 255;
    for (var i = 0; i < out.length; i += 4) {
      out[i] = r;
      out[i + 1] = g;
      out[i + 2] = b;
      out[i + 3] = 255;
    }
  } else {
    _blurredBackdrop(im, out, cw, ch);
  }
  // Ảnh ở giữa, bo góc có khử răng cưa.
  final ox = (cw - w) ~/ 2, oy = (ch - h) ~/ 2;
  final rad = (p['frame.round'] ?? 0) / 100 * math.min(w, h) * .2;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var a = 1.0;
      if (rad > 0) {
        final dx = x < rad ? rad - x - .5 : (x > w - rad ? x + .5 - (w - rad) : 0.0);
        final dy = y < rad ? rad - y - .5 : (y > h - rad ? y + .5 - (h - rad) : 0.0);
        if (dx > 0 && dy > 0) a = (rad - math.sqrt(dx * dx + dy * dy) + .5).clamp(0.0, 1.0);
      }
      if (a <= 0) continue;
      final si = (y * w + x) * 4, di = ((oy + y) * cw + ox + x) * 4;
      for (var c = 0; c < 3; c++) {
        out[di + c] = a >= 1 ? im.pixels[si + c] : (out[di + c] + (im.pixels[si + c] - out[di + c]) * a).round();
      }
    }
  }
  return RgbaImage(cw, ch, out);
}

/// Nền là ảnh phóng to phủ khung, rất mờ và tối đi một chút.
void _blurredBackdrop(RgbaImage im, Uint8List out, int cw, int ch) {
  const sw = 24;
  final sh = math.max(1, (sw * ch / cw).round());
  // Lấy mẫu trung bình vùng (phủ kín, cắt giữa) xuống lưới nhỏ.
  final scale = math.max(cw / im.width, ch / im.height);
  final vw = cw / scale, vh = ch / scale;
  final x0 = (im.width - vw) / 2, y0 = (im.height - vh) / 2;
  final small = Float32List(sw * sh * 3);
  for (var j = 0; j < sh; j++) {
    for (var i = 0; i < sw; i++) {
      final ax = (x0 + i * vw / sw).floor().clamp(0, im.width - 1), bx = (x0 + (i + 1) * vw / sw).ceil().clamp(ax + 1, im.width);
      final ay = (y0 + j * vh / sh).floor().clamp(0, im.height - 1), by = (y0 + (j + 1) * vh / sh).ceil().clamp(ay + 1, im.height);
      var r = 0.0, g = 0.0, b = 0.0, n = 0;
      final step = math.max(1, (bx - ax) ~/ 8);
      for (var y = ay; y < by; y += step) {
        for (var x = ax; x < bx; x += step) {
          final k = (y * im.width + x) * 4;
          r += im.pixels[k];
          g += im.pixels[k + 1];
          b += im.pixels[k + 2];
          n++;
        }
      }
      final o = (j * sw + i) * 3;
      small[o] = r / n * .82;
      small[o + 1] = g / n * .82;
      small[o + 2] = b / n * .82;
    }
  }
  for (var y = 0; y < ch; y++) {
    final fy = ((y + .5) / ch * sh - .5).clamp(0.0, sh - 1.0);
    final j0 = fy.floor(), j1 = math.min(j0 + 1, sh - 1);
    final ty = fy - j0;
    for (var x = 0; x < cw; x++) {
      final fx = ((x + .5) / cw * sw - .5).clamp(0.0, sw - 1.0);
      final i0 = fx.floor(), i1 = math.min(i0 + 1, sw - 1);
      final tx = fx - i0;
      final o = (y * cw + x) * 4;
      for (var c = 0; c < 3; c++) {
        final a = small[(j0 * sw + i0) * 3 + c] * (1 - tx) + small[(j0 * sw + i1) * 3 + c] * tx;
        final b = small[(j1 * sw + i0) * 3 + c] * (1 - tx) + small[(j1 * sw + i1) * 3 + c] * tx;
        out[o + c] = (a * (1 - ty) + b * ty).round().clamp(0, 255);
      }
      out[o + 3] = 255;
    }
  }
}
