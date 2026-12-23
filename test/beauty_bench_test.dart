// Đo và xem các công cụ làm đẹp trên mặt thật (chỉ trên máy có sẵn ảnh + điểm mặt đã dò).
//   WHALE_BEAUTY=thư_mục  flutter test test/beauty_bench_test.dart
// Thư mục có cases.json: [{"name","image","dump","params"?:{...},"spots"?:true,"scale"?:2}]
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/ai/heal.dart';
import 'package:serene/engine/ai/raster.dart';
import 'package:serene/engine/ai/region.dart';
import 'package:serene/engine/ai/spatial.dart';
import 'package:serene/engine/ai/vision.dart';
import 'package:serene/engine/pipeline.dart';

void main() {
  final dir = Platform.environment['WHALE_BEAUTY'];
  test('làm đẹp trên mặt thật', () {
    var planted = 0, hit = 0, extra = 0, ms = 0;
    for (final c in (jsonDecode(File('$dir/cases.json').readAsStringSync()) as List).cast<Map>()) {
      var im0 = img.decodeImage(File(c['image'] as String).readAsBytesSync())!;
      final k = (c['scale'] as num?) ?? 1;
      if (k != 1) im0 = img.copyResize(im0, width: (im0.width * k).round(), interpolation: img.Interpolation.cubic);
      final rgba = im0.convert(numChannels: 4);
      var src = RgbaImage(rgba.width, rgba.height, Uint8List.fromList(rgba.getBytes(order: img.ChannelOrder.rgba)));
      final j = jsonDecode(File(c['dump'] as String).readAsStringSync()) as Map;
      Float32List fl(List l) => Float32List.fromList([for (final v in l) (v as num).toDouble()]);
      final faces = [for (final f in j['faces'] as List) FaceInfo(fl(f as List), 1)];
      final pj = j['pose'] as Map?;
      final ai = Analysis(faces: faces, pose: pj == null ? null : PoseInfo(fl(pj['pts'] as List), fl(pj['mask'] as List), pj['mw'] as int, pj['mh'] as int));
      final f = faces.reduce((a, b) => faceSize(b, src.width, src.height) > faceSize(a, src.width, src.height) ? b : a), fs = faceSize(f, src.width, src.height);
      final whole = c['whole'] == true;
      final reg = whole ? Region(0, 0, src.width, src.height) : Region.of(f, faceOval, src.width, src.height, fs * .18)!;
      void save(String name, RgbaImage im) {
        final all = img.Image.fromBytes(width: im.width, height: im.height, bytes: im.pixels.buffer, bytesOffset: im.pixels.offsetInBytes, numChannels: 4).convert(numChannels: 3);
        File('$dir/$name.jpg').writeAsBytesSync(img.encodeJpg(whole ? all : img.copyCrop(all, x: reg.x0, y: reg.y0, width: reg.w, height: reg.h), quality: 92));
      }

      final rnd = math.Random(7), pl = Planes.of(src);
      // Nhiễu như ảnh điện thoại: ảnh phóng to mịn quá thì phép đo thành dễ dãi.
      for (var i = 0; i < pl.n; i++) {
        final e = (rnd.nextDouble() + rnd.nextDouble() - 1) * .016;
        for (final ch in pl.ch) {
          ch[i] = (ch[i] + e).clamp(0.0, 1.0);
        }
      }
      if (c['spots'] == true) {
        final before = findSpots(pl, [f]);
        final truth = <(double, double, double)>[];
        // Trồng mụn đỏ, thâm, nốt ruồi vào má, trán, cằm.
        for (final (n, at) in const [50, 280, 205, 425, 151, 108, 337, 199, 187, 411, 69, 299].indexed) {
          final px = f.u(at) * src.width + (rnd.nextDouble() - .5) * fs * .05, py = f.v(at) * src.height + (rnd.nextDouble() - .5) * fs * .05;
          final r = fs * (.008 + rnd.nextDouble() * .012), kind = n % 3, deep = .5 + rnd.nextDouble() * .5;
          if (before.any((s) => math.sqrt(math.pow(s.u * src.width - px, 2) + math.pow(s.v * src.height - py, 2)) < fs * .04)) continue;
          truth.add((px, py, r));
          for (var y = (py - r * 2).floor(); y <= py + r * 2; y++) {
            for (var x = (px - r * 2).floor(); x <= px + r * 2; x++) {
              if (x < 0 || y < 0 || x >= src.width || y >= src.height) continue;
              final a = math.exp(-((x - px) * (x - px) + (y - py) * (y - py)) / (2 * r * r * .3)) * deep, i = y * src.width + x;
              final m = switch (kind) { 0 => const [.93, .66, .66], 1 => const [.74, .66, .62], _ => const [.38, .3, .28] };
              for (var q = 0; q < 3; q++) {
                pl.ch[q][i] *= 1 + (m[q] - 1) * a;
              }
            }
          }
        }
        final sw = Stopwatch()..start();
        final found = findSpots(pl, [f]);
        final plan = planHeals(pl, [for (final s in found) (u: s.u, v: s.v, r: s.r, kind: s.mole ? 2 : 1)]);
        ms = math.max(ms, sw.elapsedMilliseconds);
        final ok = truth.where((t) => found.any((s) => math.sqrt(math.pow(s.u * src.width - t.$1, 2) + math.pow(s.v * src.height - t.$2, 2)) < math.max(t.$3 * 1.5, 3))).length;
        planted += truth.length;
        hit += ok;
        extra += before.length;
        // ignore: avoid_print
        print('${c['name']}: mặt ${fs.round()} px, trồng ${truth.length}, thấy $ok; ảnh gốc có sẵn ${before.length} đốm; ${sw.elapsedMilliseconds} ms; nốt ruồi ${found.where((s) => s.mole).length}');
        src = pl.toImage();
        save('${c['name']}_a', src);
        final ring = Uint8List.fromList(src.pixels);
        for (final s in found) {
          for (var a = 0; a < 90; a++) {
            final r = s.r * math.max(src.width, src.height) * 1.2;
            final x = (s.u * src.width + math.cos(a / 14.3) * r).round().clamp(0, src.width - 1), y = (s.v * src.height + math.sin(a / 14.3) * r).round().clamp(0, src.height - 1);
            final o = (y * src.width + x) * 4;
            ring[o] = s.mole ? 40 : 0;
            ring[o + 1] = s.mole ? 90 : 255;
            ring[o + 2] = s.mole ? 255 : 90;
          }
        }
        save('${c['name']}_b', RgbaImage(src.width, src.height, ring));
        save('${c['name']}_c', applyFixes(src, const [], plan));
        continue;
      }
      src = pl.toImage();
      save('${c['name']}_a', src);
      for (final e in (c['sets'] as Map).entries) {
        final sw = Stopwatch()..start();
        final r = applyRetouch(src, {for (final p in (e.value as Map).entries) p.key as String: (p.value as num).toDouble()}, const [], ai);
        print('${c['name']}_${e.key}: ${sw.elapsedMilliseconds} ms'); // ignore: avoid_print
        save('${c['name']}_${e.key}', r);
      }
    }
    if (planted > 0) print('TỔNG: thấy $hit/$planted đốm trồng, $extra đốm trên ảnh gốc, lâu nhất $ms ms'); // ignore: avoid_print
  }, skip: dir == null ? 'cần WHALE_BEAUTY' : false, timeout: const Timeout(Duration(minutes: 3)));
}
