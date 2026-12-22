// Đo tốc độ bộ xử lý ảnh (AOT, giống trong app):
//   dart compile exe tool/bench.dart -o build/bench/bench.exe && build/bench/bench.exe ảnh.jpg
import 'dart:io';
import 'package:serene/engine/filters.dart';
import 'package:serene/engine/image_io.dart';
import 'package:serene/engine/pipeline.dart';

Future<T> time<T>(String name, Future<T> Function() f) async {
  final w = Stopwatch()..start();
  final r = await f();
  stdout.writeln('${name.padRight(34)} ${w.elapsedMilliseconds} ms');
  return r;
}

Future<void> main(List<String> a) async {
  final path = a[0];
  final bytes = File(path).readAsBytesSync();
  final full = await time('giải mã (Dart)', () async => decodeWithDart(bytes));
  final pv = await time('thu nhỏ', () async => shrink(full, previewMaxSide));
  stdout.writeln('  xem trước ${pv.width}x${pv.height}');
  final simple = <String, double>{'basic.exposure': .3, 'basic.contrast': 12, 'basic.vibrance': 10};
  final heavy = <String, double>{...simple, 'norm.temp': 300, 'effects.vignette': -20, 'effects.grain': 20, 'preset.amount': 80};
  final x = Extras(lut: filterLut(5), mixer: List.generate(8, (_) => [5.0, 5.0, 0.0]), grading: [[200, 20], [0, 0], [40, 20]]);
  final sp = await time('chi tiết (mặc định)', () => renderDetail(pv, {}, const [], null));
  await time('chi tiết + độ rõ + khử sương', () => renderDetail(pv, {'basic.clarity': 30, 'basic.dehaze': 20}, const [], null));
  await time('xoay thẳng 3 độ', () => renderGeometry(sp, {'crop.angle': 3}));
  for (var i = 0; i < 2; i++) {
    await time('màu: cơ bản', () => renderPreview(sp, simple, Extras()));
    await time('màu: đủ thứ + bộ lọc', () => renderPreview(sp, heavy, x));
  }
  final out = await time('vẽ đủ cỡ', () => renderFull(full, heavy, x, null));
  await time('nén JPEG', () async => File('build/bench/out.jpg').writeAsBytesSync(encodePhoto(out, exifFrom: bytes)));
  stdout.writeln('RAM đỉnh ${ProcessInfo.maxRss ~/ (1 << 20)} MB');
}
