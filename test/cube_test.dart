import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/pipeline.dart';

/// Các kiểu tệp .cube hay gặp ngoài đời (Resolve, Photoshop, Lightroom, app điện thoại).
void main() {
  String rows(int n, List<double> Function(double r, double g, double b) f, {String gap = ' '}) => [
        for (var b = 0; b < n; b++)
          for (var g = 0; g < n; g++)
            for (var r = 0; r < n; r++) f(r / (n - 1), g / (n - 1), b / (n - 1)).map((v) => v.toStringAsFixed(6)).join(gap),
      ].join('\n');
  List<double> warm(double r, double g, double b) => [r, g * .9, b * .5];
  void isWarm(CubeLut l) {
    final o = l.apply(.6, .5, .8);
    expect(o[0], closeTo(.6, .02));
    expect(o[1], closeTo(.45, .02));
    expect(o[2], closeTo(.4, .02));
  }

  Uint8List by(String s) => utf8.encode(s);
  final body = rows(4, warm);

  test('dòng Windows, BOM, ghi chú, từ khóa chữ thường, tab', () {
    isWarm(CubeLut.parseBytes(Uint8List.fromList([0xEF, 0xBB, 0xBF, ...by('TITLE "Phim #1"\r\n# ghi chú\r\nlut_3d_size 4\r\nDOMAIN_MIN 0.0 0.0 0.0\r\nDOMAIN_MAX 1.0 1.0 1.0\r\n\r\n${rows(4, warm, gap: '\t').replaceAll('\n', '\r\n')}\r\n')])));
  });
  test('UTF-16, chữ Latin-1 trong tên, dòng kiểu Mac cũ', () {
    final t = 'LUT_3D_SIZE 4\n$body';
    isWarm(CubeLut.parseBytes(Uint8List.fromList([0xFF, 0xFE, for (final c in t.codeUnits) ...[c & 255, c >> 8]])));
    isWarm(CubeLut.parseBytes(Uint8List.fromList(latin1.encode('TITLE "Été"\r${t.replaceAll('\n', '\r')}'))));
  });
  test('thiếu kích thước thì tự suy ra; số dạng 1e-05', () {
    isWarm(CubeLut.parse(body.replaceFirst('0.000000 0.000000 0.000000', '1e-05 0 0')));
  });
  test('khoảng đầu vào riêng (LUT_3D_INPUT_RANGE)', () {
    // Lưới phủ 0..2: đầu vào 0,5 nằm ở 1/4 lưới.
    final l = CubeLut.parse('LUT_3D_SIZE 5\nLUT_3D_INPUT_RANGE 0.0 2.0\n${rows(5, (r, g, b) => [r * 2, g * 2, b * 2])}');
    expect(l.apply(.5, .25, .75)[0], closeTo(.5, .01));
    expect(l.apply(.5, .25, .75)[1], closeTo(.25, .01));
  });
  test('LUT 1D, và tệp Resolve có cả 1D lẫn 3D', () {
    final one = [for (var i = 0; i < 16; i++) '${i / 15 * .5} ${i / 15} ${i / 15}'].join('\n');
    expect(CubeLut.parse('LUT_1D_SIZE 16\n$one').apply(.8, .3, .3)[0], closeTo(.4, .01));
    final both = CubeLut.parse('LUT_1D_SIZE 16\nLUT_3D_SIZE 4\n$one\n$body').apply(.8, .5, .8);
    expect(both[0], closeTo(.4, .02));
    expect(both[2], closeTo(.4, .02));
  });
  test('tệp hỏng thì báo rõ', () {
    expect(() => CubeLut.parse('LUT_3D_SIZE 33\n$body'), throwsA(isA<FormatException>().having((e) => e.message, 'lời', contains('thiếu dữ liệu'))));
    expect(() => CubeLut.parseBytes(Uint8List.fromList([0x50, 0x4B, 3, 4])), throwsA(isA<FormatException>().having((e) => e.message, 'lời', contains('.zip'))));
  });
  test('vùng cháy sáng vẫn trắng sau khi cân trắng, màu thường vẫn đổi', () {
    final p = ColorPipeline({'norm.temp': -900, 'norm.tint': 10}, Extras());
    final w = p.apply(1, 1, 1), m = p.apply(.6, .6, .6);
    expect((w[0] - w[2]).abs(), lessThan(.01));
    expect(m[2] - m[0], greaterThan(.1));
    final im = p.render(RgbaImage(1, 1, Uint8List.fromList([254, 254, 254, 255])));
    expect((im.pixels[0] - im.pixels[2]).abs(), lessThan(4));
  });
}
