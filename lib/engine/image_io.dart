import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'ai/heal.dart';
import 'ai/inpaint.dart';
import 'ai/makeup.dart';
import 'ai/spatial.dart';
import 'ai/vision.dart';
import 'exif.dart';
import 'frame.dart';
import 'parallel.dart';
import 'pipeline.dart';

const previewMaxSide = 1600;
const thumbMaxSide = 240;

/// Thu ảnh cho cạnh dài nhất ≤ [maxSide], lấy trung bình vùng (không răng cưa).
RgbaImage shrink(RgbaImage src, int maxSide) {
  final side = math.max(src.width, src.height);
  if (side <= maxSide) return src;
  final ow = math.max(1, (src.width * maxSide / side).round()), oh = math.max(1, (src.height * maxSide / side).round());
  final out = Uint8List(ow * oh * 4);
  shrinkRows(src.pixels, src.width, src.height, out, ow, oh, 0, oh);
  return RgbaImage(ow, oh, out);
}

/// Các hàng [y0]..[y1) của ảnh thu nhỏ; mỗi điểm là trung bình có trọng số phủ của vùng nguồn.
void shrinkRows(Uint8List px, int w, int h, Uint8List out, int ow, int oh, int y0, int y1) {
  final kx = w / ow, ky = h / oh;
  final acc = Float64List(ow * 3);
  final xa = Int32List(ow), xb = Int32List(ow);
  final wa = Float64List(ow), wb = Float64List(ow);
  for (var x = 0; x < ow; x++) {
    final a = x * kx, b = math.min(w.toDouble(), (x + 1) * kx);
    xa[x] = a.toInt();
    xb[x] = math.min(w - 1, (b - 1e-9).toInt());
    wa[x] = xa[x] + 1 - a;
    wb[x] = b - xb[x];
  }
  for (var y = y0; y < y1; y++) {
    acc.fillRange(0, acc.length, 0);
    final a = y * ky, b = math.min(h.toDouble(), (y + 1) * ky);
    final ya = a.toInt(), yb = math.min(h - 1, (b - 1e-9).toInt());
    for (var yy = ya; yy <= yb; yy++) {
      final wy = ya == yb ? b - a : (yy == ya ? ya + 1 - a : (yy == yb ? b - yb : 1.0));
      final row = yy * w * 4;
      for (var x = 0; x < ow; x++) {
        final p = xa[x], q = xb[x];
        double r, g, bl;
        var o = row + p * 4;
        if (p == q) {
          r = px[o] * kx;
          g = px[o + 1] * kx;
          bl = px[o + 2] * kx;
        } else {
          final f = wa[x];
          r = px[o] * f;
          g = px[o + 1] * f;
          bl = px[o + 2] * f;
          var ir = 0, ig = 0, ib = 0;
          for (o += 4; o < row + q * 4; o += 4) {
            ir += px[o];
            ig += px[o + 1];
            ib += px[o + 2];
          }
          final e = wb[x];
          r += ir + px[o] * e;
          g += ig + px[o + 1] * e;
          bl += ib + px[o + 2] * e;
        }
        acc[x * 3] += r * wy;
        acc[x * 3 + 1] += g * wy;
        acc[x * 3 + 2] += bl * wy;
      }
    }
    final k = 1 / (kx * (b - a));
    for (var x = 0, o = y * ow * 4; x < ow; x++, o += 4) {
      out[o] = math.min(255, (acc[x * 3] * k + .5).toInt());
      out[o + 1] = math.min(255, (acc[x * 3 + 1] * k + .5).toInt());
      out[o + 2] = math.min(255, (acc[x * 3 + 2] * k + .5).toInt());
      out[o + 3] = 255;
    }
  }
}

/// Đọc ảnh bằng thư viện Dart (chậm hơn bộ giải mã của máy; dùng khi máy không đọc được, vd. TIFF).
RgbaImage decodeWithDart(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw const FormatException('Không đọc được ảnh này.');
  final rgba = img.bakeOrientation(decoded).convert(format: img.Format.uint8, numChannels: 4);
  final px = Uint8List.fromList(rgba.getBytes(order: img.ChannelOrder.rgba));
  _onWhite(px, straight: true);
  return RgbaImage(rgba.width, rgba.height, px);
}

/// Ảnh có nền trong suốt: đặt lên nền trắng (JPEG không có trong suốt). [straight] = màu chưa nhân alpha.
void _onWhite(Uint8List px, {bool straight = false}) {
  for (var o = 0; o < px.length; o += 4) {
    final a = px[o + 3];
    if (a == 255) continue;
    for (var c = 0; c < 3; c++) {
      px[o + c] = math.min(255, (straight ? px[o + c] * a ~/ 255 : px[o + c]) + 255 - a);
    }
    px[o + 3] = 255;
  }
}

/// Như [_onWhite] cho ảnh máy giải mã (màu đã nhân alpha).
void flattenOnWhite(Uint8List px) => _onWhite(px);

// ── Vẽ lại ──

/// Bước theo vùng, chưa cắt xoay: da, vá, chi tiết. Kết quả được giữ lại giữa các lần kéo.
Future<RgbaImage> renderDetail(RgbaImage src, ParamMap params, List<ErasePatch> patches, Analysis? ai, {List<HealSpot> heals = const [], List<PaintStroke> paints = const []}) async {
  final base = needsRetouch(params, patches, ai, heals: heals, paints: paints) ? await _retouch(src, params, patches, ai, heals, paints) : src;
  final a = SharedImage.from(base), b = SharedImage(base.width, base.height);
  try {
    await detailInto(a.ref, b.ref, params);
    return b.toImage();
  } finally {
    a.free();
    b.free();
  }
}

Future<RgbaImage> _retouch(RgbaImage src, ParamMap params, List<ErasePatch> patches, Analysis? ai, List<HealSpot> heals, List<PaintStroke> paints) =>
    Isolate.run(() => applyRetouch(src, params, patches, ai, heals: heals, paints: paints));

/// Cắt, xoay, ống kính. Trả về chính [src] nếu không đổi gì.
Future<RgbaImage> renderGeometry(RgbaImage src, ParamMap params) async {
  final g = geometryOf(params, src.width, src.height);
  if (g == null) return src;
  final a = SharedImage.from(src), b = SharedImage(g.outW, g.outH);
  try {
    await geometryInto(g, a.ref, b.ref);
    return b.toImage();
  } finally {
    a.free();
    b.free();
  }
}

/// Bước màu + khung cho ảnh xem trước.
Future<RgbaImage> renderPreview(RgbaImage src, ParamMap params, Extras extras) async {
  final a = SharedImage.from(src);
  try {
    await _colorInto(a.ref, params, extras);
    final out = a.toImage();
    return frameActive(params) ? await _framed(out, params) : out;
  } finally {
    a.free();
  }
}

Future<RgbaImage> _framed(RgbaImage im, ParamMap params) => Isolate.run(() => applyFrame(im, params));

Future<void> _colorInto(ImageRef im, ParamMap params, Extras extras) {
  // Nướng LUT khớp màu một lần ở đây, các luồng nhận bản đã nướng.
  if ((params['match.strength'] ?? 0) > 0) extras.match?.lut((params['match.keepSkin'] ?? 50) / 100);
  return forRows(im.height, math.max(64, 4000000 ~/ im.width), _colorJob(im, params, extras.forColor()));
}

void Function(int, int) _colorJob(ImageRef im, ParamMap params, Extras extras) {
  ColorPipeline? pipe; // mỗi luồng dựng bảng một lần
  return (y0, y1) {
    final p = pipe ??= ColorPipeline(params, extras);
    final px = im.pixels;
    p.renderRows(px, px, im.width, im.height, y0, y1);
  };
}

/// Ảnh lớn hơn mức này mà có sửa da / xóa phông / nắn dáng thì thu về mức này trước khi xuất,
/// để không hết bộ nhớ trên điện thoại.
const maxRetouchPixels = 26000000;

/// Vẽ ảnh đủ độ phân giải với mọi chỉnh sửa. [full] được giải phóng sau khi dùng.
Future<RgbaImage> renderFull(RgbaImage full, ParamMap params, Extras extras, Analysis? ai) async {
  var base = full;
  if (needsRetouch(params, extras.patches, ai, heals: extras.heals, paints: extras.paints)) {
    final n = base.width * base.height;
    if (n > maxRetouchPixels) {
      base = await _shrinkBg(base, (math.max(base.width, base.height) * math.sqrt(maxRetouchPixels / n)).floor());
    }
    base = await _retouch(base, params, extras.patches, ai, extras.heals, extras.paints);
  }
  SharedImage? a = SharedImage.from(base), b;
  try {
    b = SharedImage(a.width, a.height);
    await detailInto(a.ref, b.ref, params);
    a.free();
    a = null;
    final g = geometryOf(params, b.width, b.height);
    if (g != null) {
      a = b;
      b = SharedImage(g.outW, g.outH);
      await geometryInto(g, a.ref, b.ref);
      a.free();
      a = null;
    }
    await _colorInto(b.ref, params, extras);
    final out = b.toImage();
    return frameActive(params) ? await _framed(out, params) : out;
  } finally {
    a?.free();
    b?.free();
  }
}

Future<RgbaImage> _shrinkBg(RgbaImage im, int side) => Isolate.run(() => shrink(im, side));

/// Nén JPEG, thu nhỏ nếu [maxEdge] > 0, giữ ngày chụp / máy ảnh / vị trí từ [exifFrom] (byte JPEG gốc).
Uint8List encodePhoto(RgbaImage image, {int quality = 95, int maxEdge = 0, Uint8List? exifFrom, bool keepPlace = true}) {
  final o = maxEdge > 0 ? shrink(image, maxEdge) : image;
  final im = img.Image.fromBytes(width: o.width, height: o.height, bytes: o.pixels.buffer, bytesOffset: o.pixels.offsetInBytes, numChannels: 4, order: img.ChannelOrder.rgba);
  final jpg = img.encodeJpg(im, quality: quality);
  return exifFrom == null ? jpg : copyExif(exifFrom, jpg, keepPlace: keepPlace);
}
