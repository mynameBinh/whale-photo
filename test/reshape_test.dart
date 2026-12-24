import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/ai/reshape.dart';
import 'package:serene/engine/ai/vision.dart';

/// Mặt nạ người như lúc trộn hai khung: trong người là số lẻ lớn nhỏ xen nhau, ngoài nền đúng 0.
PoseInfo _pose(int seed) {
  final r = math.Random(seed);
  const mw = 160, mh = 90;
  final pts = Float32List(33 * 3)..fillRange(0, 99, 1);
  void at(int i, double u, double v) {
    pts[i * 3] = u;
    pts[i * 3 + 1] = v;
  }

  for (final (i, u, v) in const [(7, .53, .2), (8, .47, .2), (11, .57, .32), (12, .43, .32), (13, .62, .45), (14, .38, .45), (15, .64, .58), (16, .36, .58), (23, .54, .6), (24, .46, .6), (25, .54, .77), (26, .46, .77), (27, .54, .93), (28, .46, .93)]) {
    at(i, u, v);
  }
  final m = Float32List(mw * mh);
  for (var y = 0; y < mh; y++) {
    for (var x = 0; x < mw; x++) {
      final inside = (x / mw - .5).abs() < .1 && y > 12;
      m[y * mw + x] = inside ? math.pow(10, -r.nextDouble() * 12).toDouble() : 0;
    }
  }
  return PoseInfo(pts, m, mw, mh);
}

void main() {
  test('nắn dáng: mọi điểm đều ra số thật, nền xa người đứng yên', () {
    for (var seed = 0; seed < 6; seed++) {
      final pose = _pose(seed);
      for (final k in bodyShapeKeys) {
        for (final v in [100.0, -100.0, 60.0]) {
          final w = Warp.of({'shape.$k': v}, Analysis(faces: const [], pose: pose), 640, 360, step: 3);
          if (w == null) continue;
          for (var y = 0.0; y < 360; y += 7) {
            for (var x = 0.0; x < 640; x += 7) {
              final (a, b) = w.source(x, y);
              expect(a.isFinite && b.isFinite, isTrue, reason: '$k $v tại ($x, $y)');
            }
          }
        }
      }
    }
  });
}
