import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/filters.dart';
import 'package:serene/engine/frame.dart';
import 'package:serene/engine/pipeline.dart';

void main() {
  test('mọi bộ lọc nướng được LUT và làm đổi màu', () {
    final px = Uint8List(16 * 16 * 4);
    for (var i = 0; i < px.length; i += 4) {
      px[i] = (i * 7) % 256;
      px[i + 1] = (i * 3) % 256;
      px[i + 2] = (i * 11) % 256;
      px[i + 3] = 255;
    }
    final thumbs = filterThumbs(RgbaImage(16, 16, px), edge: 16);
    expect(thumbs.length, filters.length);
    expect(filterOrder.toSet().length, filters.length, reason: 'LUT nào cũng thuộc một nhóm đang hiện');
    // Dự án cũ nhớ theo số thứ tự.
    expect([filters[1].name, filters[14].name, filters[19].name], ['Trong trẻo', 'Cam lam', 'Nâu xưa']);
    for (var i = 1; i < filters.length; i++) {
      var diff = 0;
      for (var j = 0; j < px.length; j++) {
        diff += (thumbs[i].pixels[j] - thumbs[0].pixels[j]).abs();
      }
      expect(diff, greaterThan(500), reason: filters[i].name);
    }
  });

  test('khung: ảnh dọc vào khung vuông có viền, nền ảnh mờ', () {
    final px = Uint8List(90 * 160 * 4)..fillRange(0, 90 * 160 * 4, 200);
    final src = RgbaImage(90, 160, px);
    final sq = applyFrame(src, {'frame.ratio': 1, 'frame.size': 5});
    expect(sq.width, sq.height);
    expect(sq.height, 160 + 16);
    expect(sq.pixels[0], 250); // góc là viền trắng
    final blur = applyFrame(src, {'frame.ratio': 2, 'frame.color': 4});
    expect((blur.width / blur.height - .8).abs() < .02, true);
    expect(applyFrame(src, {}), same(src));
  });
}
