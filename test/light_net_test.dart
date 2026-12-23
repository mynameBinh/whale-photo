// Bản Dart của bộ nhận ánh sáng phải ra đúng số như bản Python (tool/light_net/parity.py).
//   WHALE_PARITY=thư_mục  WHALE_NET=tệp.bin  flutter test test/light_net_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/auto.dart';
import 'package:serene/engine/color_science.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/engine/white_balance.dart';

/// Phòng tường xám, tủ gỗ, chậu cây dưới một màu đèn.
RgbaImage room(List<double> lamp) {
  const refl = [[.45, .45, .45], [.75, .75, .75], [.28, .14, .06], [.06, .13, .03]];
  final px = Uint8List(400 * 300 * 4);
  for (var y = 0; y < 300; y++) {
    for (var x = 0; x < 400; x++) {
      final c = refl[y < 200 ? (x < 280 ? 0 : 1) : (x < 200 ? 2 : 3)], shade = .8 + .2 * x / 400, o = (y * 400 + x) * 4;
      for (var k = 0; k < 3; k++) {
        px[o + k] = (toSrgb(c[k] * lamp[k] * shade) * 255).round();
      }
      px[o + 3] = 255;
    }
  }
  return RgbaImage(400, 300, px);
}

void main() {
  final dir = Platform.environment['WHALE_PARITY'];
  test('Dart khớp Python', skip: dir == null, () {
    final net = LightNet.parse(File(Platform.environment['WHALE_NET'] ?? 'assets/models/light_net.bin').readAsBytesSync());
    final want = (jsonDecode(File('$dir/parity.json').readAsStringSync()) as List).cast<List>();
    for (var i = 0; i < want.length; i++) {
      final im = img.decodePng(File('$dir/p$i.png').readAsBytesSync())!.convert(numChannels: 4);
      final e = net.measure(RgbaImage(im.width, im.height, im.getBytes(order: img.ChannelOrder.rgba)));
      final got = [-math.log(e.r / e.g), -math.log(e.b / e.g), e.look!.ev, math.log(e.look!.contrast), math.log(e.look!.saturation)];
      for (var k = 0; k < 5; k++) {
        expect(got[k], closeTo((want[i][k] as num).toDouble(), .004), reason: 'ảnh $i số $k');
      }
    }
  });

  test('phòng dưới đèn vàng, đèn lạnh, đèn chuẩn: tường về xám, vùng xám đúng chỗ', () {
    final net = LightNet.parse(File('assets/models/light_net.bin').readAsBytesSync());
    const wall = (100 * 400 + 100) * 4;
    for (final (name, lamp) in [('vàng', [1.0, .78, .5]), ('lạnh', [.72, .85, 1.0]), ('chuẩn', [.9, .9, .9])]) {
      final im = room(lamp), e = net.measure(im);
      final out = ColorPipeline(autoWhiteBalance(e).map((k, v) => MapEntry('norm.$k', v)), Extras()).render(im);
      int cast(RgbaImage p) => (p.pixels[wall] - p.pixels[wall + 2]).abs();
      final g = findGray((im, e));
      // ignore: avoid_print
      print('$name: lệch ${cast(im)} → ${cast(out)}, vùng xám ${(g.share * 100).round()}%');
      expect(cast(out), lessThan(math.max(14, cast(im) * .4)));
      expect(g.share, inInclusiveRange(.4, .8));
      // Tường để sáng, tủ gỗ và cây bị phủ tối.
      int veil(double u, double v) => g.veil.pixels[((v * g.veil.height).floor() * g.veil.width + (u * g.veil.width).floor()) * 4 + 3];
      expect(veil(.3, .3), 0);
      expect(veil(.2, .85), greaterThan(100));
      expect(veil(.8, .85), greaterThan(100));
    }
  });
}
