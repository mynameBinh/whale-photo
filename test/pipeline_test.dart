import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/auto.dart';
import 'package:serene/engine/color_science.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/model/tools.dart';

RgbaImage solid(int r, int g, int b, {int w = 32, int h = 24}) {
  final px = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    px[i * 4] = r;
    px[i * 4 + 1] = g;
    px[i * 4 + 2] = b;
    px[i * 4 + 3] = 255;
  }
  return RgbaImage(w, h, px);
}

void main() {
  test('thông số mặc định giữ nguyên ảnh', () {
    final src = solid(120, 90, 60);
    final out = ColorPipeline({}, Extras()).render(src);
    expect((out.pixels[0] - 120).abs() <= 1, isTrue);
    expect((out.pixels[2] - 60).abs() <= 1, isTrue);
  });

  test('tự chuẩn hóa làm lạnh ảnh ám vàng (cảnh có xám, trắng, cây, trời)', () {
    // Cảnh dưới đèn vàng (một nguồn sáng): độ phản xạ xám, trắng, lá cây, trời nhân với màu đèn
    // trên ánh sáng tuyến tính rồi đổi sang sRGB.
    const light = [1.0, .82, .52];
    const refl = [[.2, .2, .2], [.75, .75, .75], [.06, .13, .03], [.3, .4, .55]];
    final px = Uint8List(80 * 80 * 4);
    for (var y = 0; y < 80; y++) {
      for (var x = 0; x < 80; x++) {
        final t = refl[(y ~/ 40) * 2 + x ~/ 40];
        final o = (y * 80 + x) * 4;
        final shade = .85 + .15 * ((x * 7 + y * 3) % 11) / 10;
        for (var c = 0; c < 3; c++) {
          px[o + c] = (toSrgb(t[c] * light[c] * shade) * 255).round().clamp(0, 255);
        }
        px[o + 3] = 255;
      }
    }
    final src = RgbaImage(80, 80, px);
    final r = autoNormalize(src, keep: 0);
    expect(r['temp']!, lessThan(0));
    final out = ColorPipeline({'norm.temp': r['temp']!, 'norm.tint': r['tint']!}, Extras()).render(src);
    final o = (10 * 80 + 10) * 4; // giữa mảng xám
    final before = (px[o] - px[o + 2]).abs(), after = (out.pixels[o] - out.pixels[o + 2]).abs();
    expect(after, lessThan(before * .5));
  });

  test('chấm điểm xám đưa màu đã chấm về trung tính', () {
    final n = neutralize(200 / 255, 180 / 255, 140 / 255);
    final out = ColorPipeline({'norm.temp': n['temp']!, 'norm.tint': n['tint']!}, Extras()).render(solid(200, 180, 140));
    final r = out.pixels[0], g = out.pixels[1], b = out.pixels[2];
    expect((r - b).abs(), lessThan(6));
    expect((g - (r + b) / 2).abs(), lessThan(8));
  });

  test('LUT .cube: đọc, áp, xuất lại', () {
    final cube = ColorPipeline({'basic.exposure': .5}, Extras()).toCube(size: 5);
    final lut = CubeLut.parse(cube);
    expect(lut.size, 5);
    final out = ColorPipeline({}, Extras(lut: lut)).render(solid(100, 100, 100));
    expect(out.pixels[0], greaterThan(110));
  });

  test('đường cong đồng nhất không đổi giá trị', () {
    final l = buildCurveLut(Extras.identityCurve());
    expect(l[512], closeTo(512 / 1023, .002));
  });

  test('mỗi tab mobile có ít nhất một công cụ (trừ Preset)', () {
    for (final g in ToolGroup.values.where((g) => g != ToolGroup.preset)) {
      expect(toolsIn(g), isNotEmpty, reason: g.label);
    }
  });

  test('định dạng giá trị', () {
    expect(const SliderDef('x', 'x').format(-12), '−12');
    expect(const SliderDef('e', 'e', fmt: ValueFormat.ev).format(.35), '+0.35');
  });
}
