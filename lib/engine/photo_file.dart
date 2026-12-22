import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'ai/vision.dart';
import 'image_io.dart';
import 'pipeline.dart';
import 'raw_preview.dart';

const rawExtensions = {'cr2', 'cr3', 'nef', 'arw', 'raf', 'orf', 'rw2', 'dng', 'pef', 'srw'};

bool isRaw(String path) => rawExtensions.contains(path.split('.').last.toLowerCase());

/// Ảnh đang chỉnh: bản xem trước 1600 px và cỡ thật của tệp gốc.
class LoadedPhoto {
  LoadedPhoto(this.preview, this.fullWidth, this.fullHeight);
  final RgbaImage preview;
  final int fullWidth, fullHeight;
}

/// Byte của tệp ảnh. Tệp RAW: lấy bản JPEG nhúng trong tệp.
Future<Uint8List> readPhotoBytes(String path) => Isolate.run(() {
      final bytes = File(path).readAsBytesSync();
      if (!isRaw(path)) return bytes;
      final jpg = embeddedJpeg(bytes);
      if (jpg == null) throw UnsupportedError('Tệp RAW này không kèm bản xem trước đủ lớn nên chưa mở được.');
      return jpg;
    });

/// Giải mã ảnh bằng bộ giải mã của hệ máy (nhanh, đọc được HEIC, đổi Display P3 về sRGB, xoay đúng chiều).
/// [maxSide] > 0 = giải mã thẳng về cỡ nhỏ. Máy không đọc được thì dùng bộ giải mã Dart.
/// Trả về ảnh và cỡ thật.
Future<(RgbaImage, int, int)> decodePhoto(Uint8List bytes, {int maxSide = 0}) async {
  try {
    final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    final desc = await ui.ImageDescriptor.encoded(buf);
    final w = desc.width, h = desc.height, side = math.max(w, h);
    ui.Image? im;
    try {
      // Lấy cỡ gấp đôi rồi trung bình vùng xuống: nét và không răng cưa.
      final k = maxSide > 0 && side > maxSide * 2 ? maxSide * 2 / side : 1.0;
      final codec = await desc.instantiateCodec(targetWidth: k < 1 ? (w * k).round() : null, targetHeight: k < 1 ? (h * k).round() : null);
      im = (await codec.getNextFrame()).image;
      codec.dispose();
      if (k == 1 && im.width * im.height < w * h * .98) throw const FormatException('Ảnh vượt cỡ máy vẽ được.');
      final iw = im.width, ih = im.height;
      final data = await im.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) throw const FormatException('Không đọc được điểm ảnh.');
      var out = RgbaImage(iw, ih, data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      final jpeg = bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
      if (!jpeg || (maxSide > 0 && math.max(iw, ih) > maxSide)) out = await _finish(out, maxSide, !jpeg);
      return (out, w, h);
    } finally {
      im?.dispose();
      desc.dispose();
      buf.dispose();
    }
  } catch (_) {
    return Isolate.run(() {
      final full = decodeWithDart(bytes);
      return (maxSide > 0 ? shrink(full, maxSide) : full, full.width, full.height);
    });
  }
}

Future<RgbaImage> _finish(RgbaImage im, int maxSide, bool flatten) => Isolate.run(() {
      if (flatten) flattenOnWhite(im.pixels);
      return maxSide > 0 ? shrink(im, maxSide) : im;
    });

/// Mở ảnh để chỉnh.
Future<LoadedPhoto> loadPhoto(String path) async {
  final (im, w, h) = await decodePhoto(await readPhotoBytes(path), maxSide: previewMaxSide);
  return LoadedPhoto(im, w, h);
}

/// Ảnh nhỏ cho danh sách.
Future<RgbaImage> loadThumb(String path) async => (await decodePhoto(await readPhotoBytes(path), maxSide: thumbMaxSide)).$1;

/// Xuất ảnh đầy đủ độ phân giải ra JPEG.
/// [maxEdge] > 0 = thu nhỏ để cạnh dài nhất không vượt quá giá trị này.
/// [post] chạy ở luồng chính trước khi nén (vẽ chữ bằng dart:ui).
Future<void> exportJpeg(String srcPath, String outPath, ParamMap params, Extras extras,
    {int quality = 95, Analysis? ai, int maxEdge = 0, bool keepPlace = true, Future<RgbaImage> Function(RgbaImage)? post}) async {
  final bytes = await readPhotoBytes(srcPath);
  var out = await renderFull((await decodePhoto(bytes)).$1, params, extras, ai);
  if (post != null) out = await post(out);
  await _write(out, outPath, bytes, quality, maxEdge, keepPlace);
}

Future<void> _write(RgbaImage im, String outPath, Uint8List src, int quality, int maxEdge, bool keepPlace) =>
    Isolate.run(() => File(outPath).writeAsBytesSync(encodePhoto(im, quality: quality, maxEdge: maxEdge, exifFrom: src, keepPlace: keepPlace)));
