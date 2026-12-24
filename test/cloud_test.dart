// Tẩy AI và Whale: cắt đúng vùng gửi đi, dán lại đúng chỗ, báo lỗi dễ hiểu. Máy chủ là đồ giả.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/ai/cloud.dart';
import 'package:serene/engine/ai/mask_parts.dart';
import 'package:serene/engine/ai/raster.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/model/tools.dart';
import 'package:serene/state/editor_state.dart';

import 'support.dart';

RgbaImage _scene(int w, int h) {
  final px = Uint8List(w * h * 4);
  for (var y = 0, o = 0; y < h; y++) {
    for (var x = 0; x < w; x++, o += 4) {
      px[o] = 60 + x * 120 ~/ w;
      px[o + 1] = 80 + y * 120 ~/ h;
      px[o + 2] = (110 + 30 * math.sin(x / 40)).round();
      px[o + 3] = 255;
    }
  }
  return RgbaImage(w, h, px);
}

Float32List _box(int w, int h, int x0, int y0, int x1, int y1) => Float32List.fromList([for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) x >= x0 && x < x1 && y >= y0 && y < y1 ? 1 : 0]);

Uint8List _flat(int w, int h, int r, int g, int b) => img.encodePng(img.fill(img.Image(width: w, height: h), color: img.ColorRgb8(r, g, b)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => WhaleCloud.fake = null);

  test('khung gửi đi ôm vùng chọn, nằm trong ảnh, đúng cỡ mô hình nhận', () {
    for (final (w, h, b) in [(1600, 1200, (700, 500, 900, 640)), (1600, 1200, (0, 0, 60, 40)), (1200, 1600, (1100, 1500, 1200, 1600)), (900, 300, (20, 10, 880, 290)), (300, 200, (100, 50, 140, 90))]) {
      final c = CloudCrop.around(_box(w, h, b.$1, b.$2, b.$3, b.$4), w, h)!;
      expect(c.x <= b.$1 && c.y <= b.$2 && c.x + c.w >= b.$3 && c.y + c.h >= b.$4, isTrue);
      expect(c.x >= 0 && c.y >= 0 && c.x + c.w <= w && c.y + c.h <= h, isTrue);
      for (final v in [c.sw, c.sh]) {
        expect(v % 16, 0);
        expect(v, lessThan(512));
      }
      expect(c.outW, greaterThanOrEqualTo(256));
      expect(c.outH, greaterThanOrEqualTo(256));
      expect(c.outW, lessThanOrEqualTo(1024));
    }
    expect(CloudCrop.around(Float32List(100), 10, 10), isNull);
  });

  test('dán lại: chỉ đổi trong vùng chọn, màu lệch cả khung được bù', () {
    const w = 800, h = 600;
    final src = _scene(w, h), mask = _box(w, h, 300, 200, 420, 320), crop = CloudCrop.around(mask, w, h)!;
    // Máy chủ trả đúng ảnh cũ nhưng cả khung sáng hơn 20 mức, riêng giữa vùng chọn có vật màu đỏ.
    final got = img.copyResize(img.copyCrop(img.Image.fromBytes(width: w, height: h, bytes: src.pixels.buffer, numChannels: 4), x: crop.x, y: crop.y, width: crop.w, height: crop.h), width: crop.outW, height: crop.outH, interpolation: img.Interpolation.linear);
    final px = Uint8List(crop.outW * crop.outH * 4);
    for (var y = 0, o = 0; y < crop.outH; y++) {
      for (var x = 0; x < crop.outW; x++, o += 4) {
        final p = got.getPixel(x, y), gx = crop.x + x * crop.w / crop.outW, gy = crop.y + y * crop.h / crop.outH;
        final red = (gx - 360).abs() < 25 && (gy - 260).abs() < 25;
        px[o] = red ? 220 : math.min(255, p.r.toInt() + 20);
        px[o + 1] = red ? 30 : math.min(255, p.g.toInt() + 20);
        px[o + 2] = red ? 30 : math.min(255, p.b.toInt() + 20);
        px[o + 3] = 255;
      }
    }
    final pl = Planes.of(src), old = Planes.of(src);
    crop.patch(src, mask, RgbaImage(crop.outW, crop.outH, px)).applyTo(pl);
    double diff(int x, int y) => [(pl.r, old.r), (pl.g, old.g), (pl.b, old.b)].map<double>((e) => (e.$1[y * w + x] - e.$2[y * w + x]).abs() * 255).reduce(math.max);
    for (final (x, y) in [(280, 260), (440, 260), (360, 180), (360, 340), (10, 10), (790, 590)]) {
      expect(diff(x, y), lessThan(.6), reason: 'ngoài vùng chọn ($x, $y)');
    }
    for (final (x, y) in [(310, 210), (410, 310), (310, 310)]) {
      expect(diff(x, y), lessThan(4), reason: 'nền trong vùng chọn ($x, $y)');
    }
    expect(pl.r[260 * w + 360] * 255, greaterThan(180));
  });

  group('sửa theo mô tả chỉ đổi đúng món', () {
    const w = 800, h = 600;
    final src = _scene(w, h);
    // Ảnh máy chủ trả về: cảnh cũ, cả khung lệch màu nhẹ, thêm các vật (hình tròn) đã đổi.
    RgbaImage reply(CloudCrop c, List<(double, double, double)> things) {
      final px = Uint8List(c.outW * c.outH * 4);
      for (var y = 0, o = 0; y < c.outH; y++) {
        for (var x = 0; x < c.outW; x++, o += 4) {
          final gx = c.x + (x + .5) * c.w / c.outW, gy = c.y + (y + .5) * c.h / c.outH;
          final i = (gy.floor().clamp(0, h - 1) * w + gx.floor().clamp(0, w - 1)) * 4;
          final on = things.any((t) => (gx - t.$1) * (gx - t.$1) + (gy - t.$2) * (gy - t.$2) < t.$3 * t.$3);
          px[o] = on ? 30 : src.pixels[i] + 6;
          px[o + 1] = on ? 60 : src.pixels[i + 1] + 4;
          px[o + 2] = on ? 230 : src.pixels[i + 2] + 5;
          px[o + 3] = 255;
        }
      }
      return RgbaImage(c.outW, c.outH, px);
    }

    double Function(int, int) after(Float32List mask, List<(double, double, double)> things) {
      final c = CloudCrop.around(mask, w, h)!, pl = Planes.of(src), old = Planes.of(src);
      c.patch(src, mask, reply(c, things), only: true).applyTo(pl);
      return (x, y) => [(pl.r, old.r), (pl.g, old.g), (pl.b, old.b)].map<double>((e) => (e.$1[y * w + x] - e.$2[y * w + x]).abs() * 255).reduce(math.max);
    }

    test('ly bên cạnh bị khung cắt ngang thì giữ nguyên cả ly', () {
      // Khung ôm vật ở (300, 300), lấn một phần vật ở (470, 300); mô hình đổi cả hai.
      final d = after(_box(w, h, 230, 220, 440, 380), [(300, 300, 45), (470, 300, 45)]);
      expect(d(300, 300), greaterThan(60));
      expect(d(275, 320), greaterThan(60));
      for (final (x, y) in [(430, 300), (436, 310), (445, 300), (470, 300)]) {
        expect(d(x, y), lessThan(1), reason: 'ly bên cạnh ($x, $y)');
      }
      for (final (x, y) in [(235, 225), (380, 240), (240, 370)]) {
        expect(d(x, y), lessThan(1), reason: 'nền trong khung ($x, $y)');
      }
    });

    test('món mới lấn ra ngoài khung một chút thì lấy trọn', () {
      final d = after(_box(w, h, 250, 240, 400, 360), [(370, 300, 50)]);
      expect(d(370, 300), greaterThan(60));
      expect(d(414, 300), greaterThan(60), reason: 'không cắt cụt theo khung');
      expect(d(450, 300), lessThan(1));
    });

    test('mô hình lan ra xa thì cắt ở vùng chọn', () {
      final d = after(_box(w, h, 0, 0, 800, 160), [(400, -300, 640)]);
      expect(d(400, 80), greaterThan(60));
      expect(d(400, 300), lessThan(1));
    });

    test('đổi rất nhẹ thì vẫn dán cả vùng', () {
      final mask = _box(w, h, 250, 240, 400, 360), c = CloudCrop.around(mask, w, h)!;
      expect(c.changed(src, Float32List(c.w * c.h)..fillRange(0, 5000, 1), reply(c, const [])), isNull);
    });
  });

  test('lỗi mạng và lỗi máy chủ thành lời dễ hiểu', () async {
    final src = _scene(400, 300), mask = _box(400, 300, 100, 100, 160, 160);
    Future<String> say((int, String) Function() r) async {
      WhaleCloud.fake = (_, __) async => r();
      try {
        await WhaleCloud.repaint(src, mask, prompt: 'x');
        return '';
      } on CloudError catch (e) {
        return e.message;
      }
    }

    expect(await say(() => (429, '{"error":"empty"}')), contains('hết'));
    expect(await say(() => (422, '{"error":"refused"}')), contains('mô tả khác'));
    expect(await say(() => (502, '<html>')), contains('bận'));
    expect(await say(() => throw const SocketException('x')), contains('mạng'));
    expect(await say(() => (200, '{"image":"QUJD"}')), contains('hỏng'));
    WhaleCloud.fake = null;
    final was = WhaleCloud.server;
    WhaleCloud.server = '';
    await expectLater(WhaleCloud.repaint(src, mask, prompt: 'x'), throwsA(isA<CloudError>()));
    WhaleCloud.server = was;
  });

  group('trong app', () {
    late Directory dir;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('whale_cloud');
      await fakeDevice(dir);
    });
    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    testWidgets('sửa vùng, từng vùng bỏ riêng, làm lại, hoàn tác', (t) async {
      await t.runAsync(() async {
        final asks = <(String, Map<String, Object?>)>[];
        WhaleCloud.fake = (path, b) async {
          asks.add((path, b));
          return (200, jsonEncode({'image': base64Encode(_flat(b['width'] as int, b['height'] as int, 20, 200, 40))}));
        };
        final s = EditorState();
        await s.addPhotos([samplePhoto(dir, 'a.jpg', w: 800, h: 600)]);
        await settled(s);
        s.openMobileTool(toolById('whale'));
        expect(s.maskTool(desktop: false), 'whale');
        await s.whaleEdit('đổi gì đó');
        expect(s.takeMessage(), contains('Chọn vùng'));
        expect(asks, isEmpty);

        final pv = s.photo!.loaded!.preview;
        double part() => (s.eraseMask ?? Float32List(1)).where((v) => v > .5).length / (pv.width * pv.height);
        final a = MaskPart.box(const Rect.fromLTRB(.4, .3, .6, .7)), b = MaskPart.box(const Rect.fromLTRB(.1, .1, .2, .2));
        s.addMask(a);
        expect(s.hasSelection, isTrue);
        expect(part(), closeTo(.08, .005));
        // Thêm vùng thứ hai, dời nó, rồi bỏ riêng: vùng đầu còn nguyên.
        s.addMask(b);
        expect(part(), closeTo(.09, .005));
        s.moveMask(b, const Rect.fromLTRB(.7, .1, .9, .2));
        expect(part(), closeTo(.1, .005));
        s.removeMask(b);
        expect(part(), closeTo(.08, .005));
        // Nét khoanh kín lấy cả bên trong; nét bớt che hết vùng nào thì vùng đó tự mất.
        final ring = [for (var i = 0; i <= 40; i++) (.2 + .1 * math.cos(i * math.pi / 20), .8 + .1 * math.sin(i * math.pi / 20))];
        s.addMask(MaskPart.stroke(ring, .01, loop: true));
        expect(s.eraseMask![(pv.height * .8).round() * pv.width + (pv.width * .2).round()], 1);
        s.addMask(MaskPart.stroke([(.05, .8), (.35, .8)], .2, less: true));
        expect(s.maskParts.where((p) => !p.less), [a]);
        s.removeMask(a);
        expect(s.maskParts, isEmpty);
        expect(s.hasSelection, isFalse);
        s.addMask(MaskPart.stroke([(.5, .5)], .1, less: true));
        expect(s.maskParts, isEmpty, reason: 'chưa chọn gì thì không có gì để bớt');

        s.addMask(MaskPart.box(const Rect.fromLTRB(.4, .3, .6, .7)));
        await s.whaleEdit('cỏ xanh');
        expect(asks.single.$1, '/edit');
        expect(asks.single.$2['prompt'], 'cỏ xanh');
        expect(s.photo!.extras.patches.length, 1);
        expect(s.hasSelection, isFalse);

        expect(s.canRepaintAgain(whale: true), isTrue);
        expect(s.canRepaintAgain(whale: false), isFalse);
        await s.repaintAgain();
        expect(s.photo!.extras.patches.length, 1);
        expect(asks.last.$2['seed'], isNot(asks.first.$2['seed']));
        s.undo();
        s.undo();
        expect(s.photo!.extras.patches, isEmpty);

        WhaleCloud.fake = (_, __) async => (429, '{"error":"empty"}');
        s.addMask(MaskPart.box(const Rect.fromLTRB(.2, .2, .5, .6)));
        await s.whaleEdit('x');
        expect(s.takeMessage(), contains('miễn phí'));
        expect(s.hasSelection, isTrue, reason: 'lỗi thì giữ vùng đã chọn');
        expect(s.busy, isFalse);
        s.closeMobileTool();
        expect(s.hasSelection, isFalse);

        await closeState(s);
      });
    });
  });
}
