// Tẩy AI và Whale: cắt đúng vùng gửi đi, dán lại đúng chỗ, báo lỗi dễ hiểu. Máy chủ là đồ giả.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/ai/cloud.dart';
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
    await expectLater(WhaleCloud.create('x', width: 512, height: 512), throwsA(isA<CloudError>()));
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

    testWidgets('sửa vùng, làm lại, hoàn tác, tạo ảnh', (t) async {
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

        s.addShape(1, [(.6, .7), (.4, .3)]);
        expect(s.hasSelection, isTrue);
        final m = s.eraseMask!, pv = s.photo!.loaded!.preview;
        expect(m.where((v) => v > .5).length / m.length, closeTo(.08, .005));
        s.clearSelection();
        s.addShape(2, [(.4, .3), (.6, .7)]);
        expect(s.eraseMask!.where((v) => v > .5).length / m.length, closeTo(.08 * math.pi / 4, .005));
        await s.whaleEdit('cỏ xanh');
        expect(asks.single.$1, '/edit');
        expect(asks.single.$2['prompt'], 'cỏ xanh');
        expect(s.photo!.extras.patches.length, 1);
        expect(s.hasSelection, isFalse);
        expect(pv.width, greaterThan(0));

        expect(s.canRepaintAgain(whale: true), isTrue);
        expect(s.canRepaintAgain(whale: false), isFalse);
        await s.repaintAgain();
        expect(s.photo!.extras.patches.length, 1);
        expect(asks.last.$2['seed'], isNot(asks.first.$2['seed']));
        s.undo();
        s.undo();
        expect(s.photo!.extras.patches, isEmpty);

        WhaleCloud.fake = (_, __) async => (429, '{"error":"empty"}');
        s.addShape(3, [(.2, .2), (.5, .2), (.4, .6)]);
        await s.whaleEdit('x');
        expect(s.takeMessage(), contains('miễn phí'));
        expect(s.hasSelection, isTrue, reason: 'lỗi thì giữ vùng đã chọn');
        expect(s.busy, isFalse);
        s.closeMobileTool();
        expect(s.hasSelection, isFalse);

        WhaleCloud.fake = (path, b) async => (200, jsonEncode({'image': base64Encode(_flat(b['width'] as int, b['height'] as int, 200, 100, 40))}));
        await s.whaleCreate('cá voi', (720, 1280));
        await settled(s);
        expect(s.photos.length, 2);
        expect((s.photo!.loaded!.fullWidth, s.photo!.loaded!.fullHeight), (720, 1280));
        await closeState(s);
      });
    });
  });
}
