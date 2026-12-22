import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/image_io.dart';
import 'package:serene/engine/photo_file.dart';
import 'package:serene/engine/pipeline.dart';

/// Ảnh ngang 800×600: góc trên trái đỏ, còn lại xám; EXIF có ngày chụp, vị trí và chiều xoay.
Uint8List sampleJpeg({int orientation = 1}) {
  final im = img.Image(width: 800, height: 600);
  img.fill(im, color: img.ColorRgb8(120, 120, 120));
  img.fillRect(im, x1: 0, y1: 0, x2: 199, y2: 149, color: img.ColorRgb8(200, 30, 30));
  return withExif(img.encodeJpg(im, quality: 95), orientation);
}

/// EXIF viết tay (little endian): Make, Orientation, thư mục Exif (DateTimeOriginal), thư mục GPS (LatitudeRef, Latitude).
Uint8List withExif(Uint8List jpg, int orientation) {
  final b = ByteData(200);
  void entry(int at, int tag, int type, int count, int value) {
    b.setUint16(at, tag, Endian.little);
    b.setUint16(at + 2, type, Endian.little);
    b.setUint32(at + 4, count, Endian.little);
    b.setUint32(at + 8, value, Endian.little);
  }

  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  b.setUint16(0, 0x4949);
  b.setUint16(2, 42, Endian.little);
  b.setUint32(4, 8, Endian.little);
  b.setUint16(8, 4, Endian.little);
  entry(10, 0x010F, 2, 9, 64);
  entry(22, 0x0112, 3, 1, orientation);
  entry(34, 0x8769, 4, 1, 76);
  entry(46, 0x8825, 4, 1, 120);
  text(64, 'WhaleCam');
  b.setUint16(76, 1, Endian.little);
  entry(78, 0x9003, 2, 20, 94);
  text(94, '2026:05:01 08:30:00');
  b.setUint16(120, 2, Endian.little);
  entry(122, 1, 2, 2, 0x4E);
  entry(134, 2, 5, 3, 152);
  for (var i = 0; i < 3; i++) {
    b.setUint32(152 + i * 8, 10 + i, Endian.little);
    b.setUint32(156 + i * 8, 1, Endian.little);
  }
  final body = [0x45, 0x78, 0x69, 0x66, 0, 0, ...b.buffer.asUint8List()];
  final len = body.length + 2;
  return Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE1, len >> 8, len & 255, ...body, ...jpg.skip(2)]);
}

List<int> at(RgbaImage im, double u, double v) {
  final o = ((v * (im.height - 1)).round() * im.width + (u * (im.width - 1)).round()) * 4;
  return im.pixels.sublist(o, o + 3);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('whale_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  testWidgets('đọc đúng chiều theo EXIF, thu về cỡ xem trước', (t) async {
    await t.runAsync(() async {
      final (im, w, h) = await decodePhoto(sampleJpeg(orientation: 6), maxSide: 300);
      expect((w, h), (600, 800));
      expect((im.width, im.height), (225, 300));
      // Xoay 90° theo chiều kim đồng hồ: góc đỏ sang trên phải.
      expect(at(im, .95, .05)[0], greaterThan(150));
      expect(at(im, .05, .05)[0], lessThan(140));
    });
  });

  testWidgets('PNG nền trong suốt thành nền trắng', (t) async {
    await t.runAsync(() async {
      final im = img.Image(width: 40, height: 40, numChannels: 4);
      final (out, _, _) = await decodePhoto(img.encodePng(im));
      expect(at(out, .5, .5), [255, 255, 255]);
    });
  });

  testWidgets('RAW: mở được bản JPEG nhúng, theo chiều xoay của tệp', (t) async {
    await t.runAsync(() async {
      final plain = img.Image(width: 900, height: 600);
      img.fill(plain, color: img.ColorRgb8(90, 90, 90));
      final small = img.encodeJpg(img.copyResize(plain, width: 160)), big = img.encodeJpg(plain);
      // TIFF: thư mục có đúng một thẻ Orientation = 8.
      final head = [0x49, 0x49, 0x2A, 0, 8, 0, 0, 0, 1, 0, 0x12, 0x01, 3, 0, 1, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0];
      final f = File('${dir.path}/a.nef')..writeAsBytesSync([...head, ...small, ...List.filled(500, 7), ...big, ...List.filled(500, 9)]);
      final p = await loadPhoto(f.path);
      expect((p.fullWidth, p.fullHeight), (600, 900));
    });
  });

  testWidgets('xuất ảnh: giữ ngày chụp và máy ảnh, bỏ chiều xoay cũ, bỏ vị trí khi chia sẻ', (t) async {
    await t.runAsync(() async {
      final src = File('${dir.path}/a.jpg')..writeAsBytesSync(sampleJpeg(orientation: 6));
      for (final keep in [true, false]) {
        final out = '${dir.path}/out_$keep.jpg';
        await exportJpeg(src.path, out, {'basic.exposure': .2}, Extras(), maxEdge: 400, keepPlace: keep);
        final bytes = File(out).readAsBytesSync();
        final im = img.decodeJpg(bytes)!;
        expect((im.width, im.height), (300, 400));
        final e = img.decodeJpgExif(bytes)!;
        expect(e.imageIfd.make, 'WhaleCam');
        expect(e.imageIfd.orientation, 1);
        expect(e.exifIfd['DateTimeOriginal'].toString(), contains('2026:05:01'));
        expect(e.imageIfd.sub.containsKey('gps') && e.gpsIfd.containsKey(2), keep);
      }
    });
  });

  test('thu nhỏ giữ đúng độ sáng trung bình', () {
    final px = Uint8List(101 * 67 * 4);
    for (var i = 0; i < px.length; i += 4) {
      px.fillRange(i, i + 3, (i ~/ 4).isEven ? 40 : 200);
      px[i + 3] = 255;
    }
    final s = shrink(RgbaImage(101, 67, px), 20);
    expect((s.width, s.height), (20, 13));
    for (final u in [0.0, .3, .7, 1.0]) {
      expect(at(s, u, u)[0], closeTo(120, 14));
    }
  });
}
