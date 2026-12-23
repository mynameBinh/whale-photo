import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/ai/inpaint.dart';
import 'package:serene/engine/ai/raster.dart';
import 'package:serene/engine/ai/spatial.dart';
import 'package:serene/engine/ai/vision.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/engine/xmp.dart';

RgbaImage _flat(int w, int h, int v) {
  final px = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    px[i * 4] = px[i * 4 + 1] = px[i * 4 + 2] = v;
    px[i * 4 + 3] = 255;
  }
  return RgbaImage(w, h, px);
}

/// Ảnh có một đường ngang nghiêng [deg] độ (trên tối, dưới sáng).
RgbaImage _tilted(int w, int h, double deg) {
  final px = Uint8List(w * h * 4);
  final t = math.tan(deg * math.pi / 180);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final line = h / 2 + (x - w / 2) * t;
      final v = y < line ? 60 : 200;
      final o = (y * w + x) * 4;
      px[o] = px[o + 1] = px[o + 2] = v;
      px[o + 3] = 255;
    }
  }
  return RgbaImage(w, h, px);
}

void main() {
  test('điểm neo SSD đúng số lượng', () {
    expect(ssdAnchors(128, [8, 16, 16, 16]).length ~/ 2, 896);
    expect(ssdAnchors(224, [8, 16, 32, 32, 32]).length ~/ 2, 2254);
  });

  test('affine: nghịch đảo và khung cắt', () {
    final m = Affine.roi(100, 50, 40, .3, 256);
    final (x, y) = m.apply(100, 50);
    expect(x, closeTo(128, 1e-6));
    expect(y, closeTo(128, 1e-6));
    final (a, b) = m.inverse().apply(x, y);
    expect(a, closeTo(100, 1e-6));
    expect(b, closeTo(50, 1e-6));
    final lb = Affine.letterbox(400, 200, 128);
    final (cx, cy) = lb.apply(200, 100);
    expect(cx, closeTo(64, 1e-6));
    expect(cy, closeTo(64, 1e-6));
  });

  test('giải mã SSD + gộp trùng', () {
    final anchors = ssdAnchors(128, [8, 16, 16, 16]);
    final n = anchors.length ~/ 2;
    final reg = List<double>.filled(n * 16, 0), cls = List<double>.filled(n, -10);
    for (final k in [10, 11]) {
      cls[k] = 5;
      reg[k * 16 + 2] = 20;
      reg[k * 16 + 3] = 20;
    }
    final d = decodeSsd(reg, cls, anchors, 128, 6);
    expect(d.length, 1);
    expect(d.first.w, closeTo(20, 1e-6));
  });

  test('các ô quét phủ cả ảnh', () {
    final t = scanTiles(1600, 900);
    expect(t.first, (0, 0, 1600, 900));
    expect(t.any((e) => e.$3 == 450), isTrue);
    for (final (x, y, w, h) in t) {
      expect(x + w <= 1600 && y + h <= 900, isTrue);
    }
  });

  test('tô đa giác và làm mờ giữ tổng', () {
    final m = Float32List(100 * 100);
    fillPolygon(m, 100, 100, [10, 90, 90, 10], [10, 10, 90, 90]);
    final area = m.fold<double>(0, (a, b) => a + b);
    expect(area, closeTo(6400, 200));
    final b = gaussBlur(m, 100, 100, 3);
    expect(b.fold<double>(0, (a, v) => a + v), closeTo(area, 80));
  });

  test('bước theo vùng: không chỉnh gì thì ảnh gần như giữ nguyên', () {
    final src = _flat(64, 48, 120);
    final out = applySpatial(src, {'detail.sharpen': 0, 'detail.colorNoise': 0}, const [], null);
    expect(out.width, 64);
    expect(out.height, 48);
    for (var i = 0; i < out.pixels.length; i += 4) {
      expect((out.pixels[i] - 120).abs() <= 1, isTrue);
    }
  });

  test('cắt 1:1 và xoay 90° đổi kích thước đúng', () {
    final src = _flat(80, 40, 100);
    final sq = applySpatial(src, {'crop.ratio': 1}, const [], null);
    expect(sq.width, sq.height);
    final rot = applySpatial(src, {'crop.rot90': 1}, const [], null);
    expect(rot.width, 40);
    expect(rot.height, 80);
  });

  test('tự cân ngang: đo đúng góc và xoay xong thì thẳng', () {
    final img = _tilted(400, 300, 4);
    final a = estimateTilt(img);
    expect(a.abs(), closeTo(4, .8));
    final fixed = applySpatial(img, {'crop.angle': a, 'detail.sharpen': 0, 'detail.colorNoise': 0}, const [], null);
    expect(estimateTilt(fixed).abs(), lessThan(.8));
  });

  test('miếng vá dán đúng chỗ', () {
    final rgba = Uint8List(4 * 4 * 4);
    for (var i = 0; i < 16; i++) {
      rgba[i * 4] = 255;
      rgba[i * 4 + 3] = 255;
    }
    final patch = ErasePatch(.25, .25, .5, .5, 4, 4, rgba);
    final pl = Planes.of(_flat(8, 8, 0));
    patch.applyTo(pl);
    expect(pl.r[4 * 8 + 4], closeTo(1, .01));
    expect(pl.r[0], 0);
  });

  test('chuẩn bị xóa vật: đầu vào 4×512×512, vùng xóa bị che', () {
    final img = _flat(300, 200, 128);
    final mask = Float32List(300 * 200);
    for (var y = 90; y < 110; y++) {
      for (var x = 140; x < 160; x++) {
        mask[y * 300 + x] = 1;
      }
    }
    var work = InpaintWork.plan(img, mask);
    expect(work.pending.length, 1);
    final job = work.next();
    expect(job.input.length, 4 * 512 * 512);
    expect(job.input[256 * 512 + 256], -.5); // giữa vùng xóa: mask giữ = 0
    expect(job.input[10 * 512 + 10], .5); // nền: giữ lại
    final out = Float32List(3 * 512 * 512)..fillRange(0, 3 * 512 * 512, 1);
    final (patch, rest) = work.finish(job, out);
    expect(rest.pending, isEmpty);
    final pl = Planes.of(img);
    patch.applyTo(pl);
    expect(pl.r[100 * 300 + 150], closeTo(1, .02));
    expect(pl.r[10 * 300 + 10], closeTo(128 / 255, .01));
  });

  test('nắn dáng mặt và trang điểm chạy được với điểm mặt giả', () {
    final src = _flat(200, 200, 150);
    // Điểm mặt giả: vòng tròn quanh tâm, đủ để các bước chạy không lỗi.
    final pts = Float32List(478 * 2);
    for (var i = 0; i < 478; i++) {
      final a = i / 478 * 2 * math.pi;
      pts[i * 2] = .5 + .2 * math.cos(a);
      pts[i * 2 + 1] = .5 + .25 * math.sin(a);
    }
    pts[454 * 2] = .7;
    pts[234 * 2] = .3;
    pts[1 * 2] = .5;
    final ai = Analysis(faces: [FaceInfo(pts, 1)]);
    final out = applySpatial(src, {'skin.amount': 60, 'skin.smooth': 50, 'blemish.wrinkles': 60, 'blemish.shine': 60, 'blemish.eyeBags': 60, 'makeup.lip': 80, 'makeup.blush': 50, 'shape.face': 40, 'shape.eyes': 30}, const [], ai);
    expect(out.width, 200);
  });

  test('đọc preset Lightroom .xmp', () {
    const x = '''<x:xmpmeta><rdf:RDF><rdf:Description crs:Exposure2012="+0.50" crs:Contrast2012="+20" crs:HueAdjustmentRed="-10" crs:SaturationAdjustmentBlue="-30" crs:ColorGradeShadowHue="220" crs:ColorGradeShadowSat="25" crs:RedHue="+15">
<crs:Name><rdf:Alt><rdf:li xml:lang="x-default">Phim ấm</rdf:li></rdf:Alt></crs:Name>
<crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 20</rdf:li><rdf:li>128, 128</rdf:li><rdf:li>255, 240</rdf:li></rdf:Seq></crs:ToneCurvePV2012>
</rdf:Description></rdf:RDF></x:xmpmeta>''';
    final p = XmpPreset.parse(x);
    expect(p.name, 'Phim ấm');
    expect(p.params['basic.exposure'], .5);
    expect(p.params['basic.contrast'], 20);
    expect(p.params['calib.redHue'], 15);
    expect(p.extras.mixer[0][0], -10);
    expect(p.extras.mixer[5][1], -30);
    expect(p.extras.grading[0], [220, 25]);
    expect(p.extras.curveRgb.first[1], closeTo(20 / 255, 1e-6));
  });

  test('màu gốc và màu theo vùng có tác dụng', () {
    final src = _flat(8, 8, 150);
    final base = ColorPipeline({}, Extras()).render(src).pixels[0];
    expect(ColorPipeline({'calib.redHue': 100, 'calib.redSat': 100}, Extras()).render(_tiltedColor()).pixels[1], isNot(_tiltedColor().pixels[1]));
    final g = Extras()..grading[1] = [200, 100];
    final a = ColorPipeline({'grading.balance': 0}, g).render(src).pixels[2];
    final b = ColorPipeline({'grading.balance': 100}, g).render(src).pixels[2];
    expect(a == b, isFalse);
    expect(base, 150);
  });

  test('fineBlur: giữ tổng, độ rộng đúng và đổi liên tục theo bán kính', () {
    double spread(double sigma) {
      const n = 41;
      final src = Float32List(n * n)..[20 * n + 20] = 1;
      final b = fineBlur(src, n, n, sigma);
      var sum = 0.0, m2 = 0.0;
      for (var y = 0; y < n; y++) {
        for (var x = 0; x < n; x++) {
          sum += b[y * n + x];
          m2 += b[y * n + x] * (x - 20) * (x - 20);
        }
      }
      expect(sum, closeTo(1, 1e-3));
      return math.sqrt(m2);
    }

    var last = 0.0;
    for (final s in [.6, .8, 1.0, 1.4, 2.0, 2.4, 3.0]) {
      final got = spread(s);
      // Từ 2.5 trở lên dùng làm mờ hộp: nhanh nhưng chỉ gần đúng.
      expect(got, closeTo(s, s * (s < 2.5 ? .08 : .2)));
      expect(got, greaterThan(last));
      last = got;
    }
  });
}

RgbaImage _tiltedColor() => RgbaImage(1, 1, Uint8List.fromList([200, 60, 60, 255]));
