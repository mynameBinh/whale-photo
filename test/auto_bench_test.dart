// Đo các nút tự động trên ảnh thật đã bị làm lệch màu (biết trước đáp án).
// Chạy: WHALE_BENCH=thư_mục flutter test test/auto_bench_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/ai/spatial.dart';
import 'package:serene/engine/auto.dart';
import 'package:serene/engine/image_io.dart';
import 'package:serene/engine/measure.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/engine/white_balance.dart';

void main() {
  final dir = Platform.environment['WHALE_BENCH'];
  test('cân bằng trắng và ánh sáng trên ảnh thật', skip: dir == null, timeout: const Timeout(Duration(minutes: 3)), () {
    RgbaImage read(String f) {
      final im = img.decodePng(File('$dir/$f').readAsBytesSync())!.convert(numChannels: 4);
      return RgbaImage(im.width, im.height, im.getBytes(order: img.ChannelOrder.rgba));
    }

    void save(String f, RgbaImage im) => File('$dir/$f').writeAsBytesSync(img.encodeJpg(img.Image.fromBytes(width: im.width, height: im.height, bytes: im.pixels.buffer, numChannels: 4), quality: 90));
    final truth = (jsonDecode(File('$dir/truth.json').readAsStringSync()) as List).cast<Map>();
    final net = LightNet.parse(File('assets/models/light_net.bin').readAsBytesSync());
    double err(ParamMap p, List uv) {
      final c = ColorPipeline(p, Extras());
      // Phần ám còn lại sau khi sửa = hệ số đã dùng / hệ số đúng.
      final v = [c.wbR / c.wbG / math.exp((uv[0] as num).toDouble()), 1.0, c.wbB / c.wbG / math.exp((uv[1] as num).toDouble())];
      final n = math.sqrt(v[0] * v[0] + 1 + v[2] * v[2]) * math.sqrt(3);
      return math.acos(((v[0] + 1 + v[2]) / n).clamp(-1.0, 1.0)) * 180 / math.pi;
    }

    final rows = <String, List<double>>{for (final k in ['không sửa', 'cũ', 'mới', 'ảnh đúng: cũ làm lệch', 'ảnh đúng: mới làm lệch', 'sáng: không sửa', 'sáng: mới']) k: []};
    final sw = Stopwatch();
    // WHALE_PART=0/2, 1/2…: chia phần để chạy song song; số từng ảnh ghi ra đo_<phần>.json.
    final part = (Platform.environment['WHALE_PART'] ?? '0/1').split('/').map(int.parse).toList();
    var done = 0;
    for (var i = part[0]; i < truth.length; i += part[1]) {
      done++;
      final id = i.toString().padLeft(3, '0');
      final bad = read('${id}_am.png'), good = read('${id}_goc.png'), uv = truth[i]['uv'] as List;
      final old = autoWhiteBalance(estimateIlluminant(bad)).map((k, v) => MapEntry('norm.$k', v));
      sw.start();
      final e = net.measure(bad);
      sw.stop();
      final now = autoWhiteBalance(e).map((k, v) => MapEntry('norm.$k', v));
      rows['không sửa']!.add(err({}, uv));
      rows['cũ']!.add(err(old, uv));
      rows['mới']!.add(err(now, uv));
      rows['ảnh đúng: cũ làm lệch']!.add(err(autoWhiteBalance(estimateIlluminant(good)).map((k, v) => MapEntry('norm.$k', v)), [0, 0]));
      rows['ảnh đúng: mới làm lệch']!.add(err(autoWhiteBalance(net.measure(good)).map((k, v) => MapEntry('norm.$k', v)), [0, 0]));
      final full = autoNormalize(bad, light: e).map((k, v) => MapEntry('norm.$k', v));
      double mean(RgbaImage im) {
        var s = 0.0;
        for (var k = 0; k < im.pixels.length; k += 40) {
          s += im.pixels[k] * .21 + im.pixels[k + 1] * .72 + im.pixels[k + 2] * .07;
        }
        return s / (im.pixels.length / 40) / 255;
      }

      final want = mean(good);
      rows['sáng: không sửa']!.add((mean(bad) - want).abs() * 100);
      final out = ColorPipeline(full, Extras()).render(bad);
      rows['sáng: mới']!.add((mean(out) - want).abs() * 100);
      if (i < 24) {
        save('${id}_cu.jpg', ColorPipeline(old, Extras()).render(bad));
        save('${id}_moi.jpg', ColorPipeline(now, Extras()).render(bad));
        save('${id}_full.jpg', out);
        // Vùng xám app nhận ra, phủ lên ảnh như trong app.
        final g = findGray((bad, e)), o = RgbaImage(g.veil.width, g.veil.height, shrink(bad, 420).pixels);
        for (var k = 0; k < o.pixels.length; k += 4) {
          final al = g.veil.pixels[k + 3] / 255;
          for (var c = 0; c < 3; c++) {
            o.pixels[k + c] = (o.pixels[k + c] * (1 - al) + g.veil.pixels[k + c] * al).round();
          }
        }
        save('${id}_xam.jpg', o);
        save('${id}_nguyen.jpg', ColorPipeline(autoNormalize(good, light: net.measure(good)).map((k, v) => MapEntry('norm.$k', v)), Extras()).render(good));
      }
    }
    File('$dir/do_${part[0]}.json').writeAsStringSync(jsonEncode(rows));
    rows.forEach((k, v) {
      v.sort();
      // ignore: avoid_print
      print('${k.padRight(26)} giữa ${v[v.length ~/ 2].toStringAsFixed(2)}  tb ${(v.reduce((a, b) => a + b) / v.length).toStringAsFixed(2)}  90% ${v[(v.length * .9).floor()].toStringAsFixed(2)}');
    });
    // ignore: avoid_print
    print('mỗi ảnh ${sw.elapsedMilliseconds ~/ done} ms');
  });

  test('tự cân ngang trên ảnh thật', skip: dir == null, timeout: const Timeout(Duration(minutes: 3)), () {
    final tilt = (jsonDecode(File('$dir/tilt.json').readAsStringSync()) as List).cast<num>();
    RgbaImage read(String f) {
      final im = img.decodePng(File('$dir/$f').readAsBytesSync())!.convert(numChannels: 4);
      return RgbaImage(im.width, im.height, im.getBytes(order: img.ChannelOrder.rgba));
    }

    var good = 0, none = 0, wrong = 0, moved = 0;
    for (var i = 0; i < tilt.length; i++) {
      final id = i.toString().padLeft(3, '0'), t = estimateTilt(read('${id}_xoay.png')), z = estimateTilt(read('${id}_goc.png'));
      // cv2 xoay ngược chiều kim đồng hồ là dương.
      if (t == 0) {
        none++;
      } else if ((t - tilt[i]).abs() < 1.6 || (t + tilt[i]).abs() < 0) {
        good++;
      } else {
        wrong++;
      }
      if (z.abs() > 1.5) moved++;
      if (i < 6) print('$id thật ${tilt[i].toStringAsFixed(1)} đoán $t gốc $z'); // ignore: avoid_print
    }
    // ignore: avoid_print
    print('đúng $good, để yên $none, sai $wrong; ảnh vốn thẳng bị xoay $moved / ${tilt.length}');
  });

  test('đo nhiễu, độ nét, tối góc', skip: dir == null, timeout: const Timeout(Duration(minutes: 3)), () {
    final r = math.Random(1);
    final rows = <List<double>>[];
    for (var i = 0; i < 40; i++) {
      final im = img.decodePng(File('$dir/${i.toString().padLeft(3, '0')}_goc.png').readAsBytesSync())!.convert(numChannels: 4);
      RgbaImage of(img.Image x) => RgbaImage(x.width, x.height, x.getBytes(order: img.ChannelOrder.rgba));
      final a = of(im), noisy = of(im.clone()), dark = of(im.clone()), blur = of(img.gaussianBlur(im.clone(), radius: 2));
      for (var y = 0; y < a.height; y++) {
        for (var x = 0; x < a.width; x++) {
          final o = (y * a.width + x) * 4;
          final dx = (x - a.width / 2) / a.width * 2, dy = (y - a.height / 2) / a.height * 2, v = 1 - .22 * (dx * dx + dy * dy);
          for (var c = 0; c < 3; c++) {
            final g = math.sqrt(-2 * math.log(r.nextDouble() + 1e-9)) * math.cos(6.2832 * r.nextDouble());
            noisy.pixels[o + c] = (noisy.pixels[o + c] + g * 10).round().clamp(0, 255);
            dark.pixels[o + c] = (dark.pixels[o + c] * v).round();
          }
        }
      }
      rows.add([noiseLevel(a), noiseLevel(noisy), softness(a), softness(blur), vignetteFix(a), vignetteFix(dark)]);
    }
    for (final (k, n) in ['nhiễu gốc', 'nhiễu +10/255', 'mềm gốc', 'mềm sau làm mờ', 'tối góc gốc', 'tối góc thêm'].indexed) {
      final v = [for (final r in rows) r[k]]..sort();
      // ignore: avoid_print
      print('$n: 10% ${v[4].toStringAsFixed(3)} giữa ${v[20].toStringAsFixed(3)} 90% ${v[36].toStringAsFixed(3)}');
    }
  });
}
