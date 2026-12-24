// Chạy các bước nhận diện, chọn vật, xóa vật bằng mô hình THẬT trên ảnh thật (chỉ trên máy có Python + onnxruntime).
//   WHALE_REAL=thư_mục_kết_quả  flutter test test/real_models_test.dart
// Danh sách việc cần thử nằm ở <thư_mục_kết_quả>/cases.json:
//   [{"name":"xe","image":"C:/a.jpg","tap":[[.5,.6]],"erase":true},{"name":"mat","image":"...","params":{"skin.light":60}}]
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/ai/models.dart';
import 'package:serene/engine/ai/raster.dart';
import 'package:serene/engine/ai/select.dart';
import 'package:serene/engine/ai/skin.dart';
import 'package:serene/engine/image_io.dart';
import 'package:serene/engine/photo_file.dart';
import 'package:serene/engine/pipeline.dart';

class PyModels {
  PyModels(this._p, this._dir) {
    _lines = StreamIterator(_p.stdout.transform(utf8.decoder).transform(const LineSplitter()));
  }
  final Process _p;
  final Directory _dir;
  late final StreamIterator<String> _lines;
  int _n = 0;
  final times = <String, int>{};

  static Future<PyModels> start(Directory dir) async => PyModels(await Process.start('python', ['tool/onnx_server.py', 'assets/models']), dir);

  // Mỗi lúc một yêu cầu: đường ống trả lời theo thứ tự.
  Future<void> _tail = Future.value();
  Future<Map<String, Float32List>> run(String model, ModelInputs inputs, Set<String>? want) {
    final r = _tail.then((_) => _run(model, inputs, want));
    _tail = r.then((_) {}, onError: (_) {});
    return r;
  }

  Future<Map<String, Float32List>> _run(String model, ModelInputs inputs, Set<String>? want) async {
    final id = _n++;
    final sw = Stopwatch()..start();
    final q = <Map<String, Object>>[];
    for (final e in inputs.entries) {
      final f = File('${_dir.path}/i${id}_${q.length}.f32');
      final d = e.value.$1;
      f.writeAsBytesSync(d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes));
      q.add({'name': e.key, 'shape': e.value.$2, 'file': f.path});
    }
    _p.stdin.writeln(jsonEncode({'model': model, 'inputs': q, 'out': '${_dir.path}/o$id'}));
    await _p.stdin.flush();
    await _lines.moveNext();
    final r = jsonDecode(_lines.current) as Map;
    if (r['error'] != null) throw Exception(r['error']);
    times[model] = (times[model] ?? 0) + sw.elapsedMilliseconds;
    return {
      for (final o in (r['ok'] as List).cast<Map>())
        if (want == null || want.contains(o['name'])) o['name'] as String: Float32List.sublistView(File(o['file'] as String).readAsBytesSync()),
    };
  }

  void stop() => _p.kill();
}

void main() {
  final out = Platform.environment['WHALE_REAL'];
  test('mô hình thật', () async {
    final tmp = Directory.systemTemp.createTempSync('whale_onnx');
    final py = await PyModels.start(tmp);
    modelRunner = py.run;
    void save(String name, RgbaImage im) => File('$out/$name.jpg').writeAsBytesSync(img.encodeJpg(img.Image.fromBytes(width: im.width, height: im.height, bytes: im.pixels.buffer, bytesOffset: im.pixels.offsetInBytes, numChannels: 4).convert(numChannels: 3), quality: 90));
    for (final c in (jsonDecode(File('$out/cases.json').readAsStringSync()) as List).cast<Map>()) {
      final name = c['name'] as String;
      final (pv, _, _) = await decodePhoto(File(c['image'] as String).readAsBytesSync(), maxSide: previewMaxSide);
      py.times.clear();
      if (c['params'] != null) {
        final ai = await AiModels.instance.analyze(pv);
        // ignore: avoid_print
        print('$name: ${pv.width}x${pv.height}, ${ai.faces.length} mặt, dáng ${ai.pose != null}, lỗi ${ai.problem}');
        // "dump": ghi điểm mặt, dáng người ra tệp để các bài thử khác dùng lại mà không cần chạy mô hình.
        if (c['dump'] case final String path) {
          File(path).writeAsStringSync(jsonEncode({
            'faces': [for (final f in ai.faces) f.pts],
            if (ai.pose case final p?) 'pose': {'pts': p.pts, 'mask': p.mask, 'mw': p.mw, 'mh': p.mh},
          }));
          continue;
        }
        if (c['auto'] != null) {
          // "auto": đo và chọn mức như nút Tự động của Màu da, Nắn dáng. "minFace": bỏ qua ảnh mặt nhỏ.
          final big = ai.faces.fold<double>(0, (m, f) => math.max(m, (f.u(454) - f.u(234)).abs()));
          if (big < ((c['minFace'] as num?) ?? 0)) continue;
          final skin = autoSkin(pv, ai), shape = ai.hasFace ? suggestShape(ai, pv.width / pv.height) : null;
          print('  sáng mặt ${faceLight(pv, ai)?.toStringAsFixed(2)}  $skin  $shape'); // ignore: avoid_print
          if (skin != null) save('${name}_da', await renderFull(pv, skin, Extras(), ai));
          if (shape != null) save('${name}_nan', await renderFull(pv, shape, Extras(), ai));
          save('${name}_goc', pv);
          continue;
        }
        final sw = Stopwatch()..start();
        final r = await renderFull(pv, {for (final e in (c['params'] as Map).entries) e.key as String: (e.value as num).toDouble()}, Extras(), ai);
        // ignore: avoid_print
        print('  vẽ ${sw.elapsedMilliseconds} ms');
        save(name, r);
        continue;
      }
      final mask = Float32List(pv.width * pv.height);
      for (final t in (c['tap'] as List? ?? const []).cast<List>()) {
        final found = await AiModels.instance.objectsAt(pv, [Hint((t[0] as num).toDouble(), (t[1] as num).toDouble())]);
        final b = bestObject(found);
        // ignore: avoid_print
        print('$name $t: ${[for (final f in found) '${(f.fraction * 100).toStringAsFixed(1)}% (${f.score.toStringAsFixed(2)})']} chọn $b');
        final g = boxBlur(found[b].at(pv.width, pv.height), pv.width, pv.height, 8);
        for (var i = 0; i < g.length; i++) {
          if (g[i] > .02) mask[i] = 1;
        }
      }
      for (final l in (c['lines'] as List? ?? const []).cast<List>()) {
        final n = [for (final v in l) (v as num).toDouble()];
        mask.setAll(0, [
          for (final (i, v) in Stroke([(n[0] * pv.width, n[1] * pv.height), (n[2] * pv.width, n[3] * pv.height)], n[4]).fill(pv.width, pv.height).indexed) math.max(v, mask[i]),
        ]);
      }
      final shown = Uint8List.fromList(pv.pixels);
      for (var i = 0; i < mask.length; i++) {
        if (mask[i] > .5) {
          shown[i * 4] = (shown[i * 4] * .5 + 120).round();
          shown[i * 4 + 1] = shown[i * 4 + 1] ~/ 2;
        }
      }
      save('${name}_chon', RgbaImage(pv.width, pv.height, shown));
      final sw = Stopwatch()..start();
      final patches = await AiModels.instance.inpaint(pv, mask, other: c['other'] as int? ?? 0);
      final pl = Planes.of(pv);
      for (final p in patches) {
        p.applyTo(pl);
      }
      save('${name}_xoa', pl.toImage());
      // ignore: avoid_print
      print('  xóa ${patches.length} phần, ${sw.elapsedMilliseconds} ms, mô hình ${py.times}');
    }
    modelRunner = null;
    py.stop();
    tmp.deleteSync(recursive: true);
  }, skip: out == null ? 'cần WHALE_REAL' : false, timeout: const Timeout(Duration(minutes: 5)));
}
