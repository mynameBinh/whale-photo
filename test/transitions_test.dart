// Mọi chuyển cảnh: bắt đầu đúng bằng cảnh trước, kết thúc đúng bằng cảnh sau, ở giữa có thay đổi.
// WHALE_SHOTS=thư_mục WHALE_A=ảnh WHALE_B=ảnh: lưu bảng hình để xem bằng mắt.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:serene/video/effects.dart';
import 'package:serene/video/transitions.dart';

import 'support.dart';

Future<ui.Image> _open(String p, int w, int h) async {
  final codec = await ui.instantiateImageCodec(File(p).readAsBytesSync());
  final im = (await codec.getNextFrame()).image;
  final rec = ui.PictureRecorder();
  final fit = applyBoxFit(BoxFit.cover, Size(im.width.toDouble(), im.height.toDouble()), Size(w.toDouble(), h.toDouble()));
  ui.Canvas(rec).drawImageRect(im, Alignment.center.inscribe(fit.source, Offset.zero & Size(im.width.toDouble(), im.height.toDouble())), Offset.zero & Size(w.toDouble(), h.toDouble()), Paint()..filterQuality = FilterQuality.medium);
  return rec.endRecording().toImage(w, h);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('chuyển cảnh nối liền hai đầu', (t) async {
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('whale_tr');
      await fakeDevice(dir);
      await TransitionPainter.load();
      // Shader chỉ chạy khi thử bằng: flutter test --enable-impeller test/transitions_test.dart
      if (!TransitionPainter.ready) return markTestSkipped('Máy thử không chạy shader');
      const w = 180, h = 320;
      final env = Platform.environment;
      final a = await _open(env['WHALE_A'] ?? samplePhoto(dir, 'a.jpg', w: 360, h: 640), w, h);
      final b = await _open(env['WHALE_B'] ?? samplePhoto(dir, 'b.jpg', w: 360, h: 640, tone: 60), w, h);
      Future<Uint8List> frame(VideoTransition k, double p) async {
        final rec = ui.PictureRecorder();
        TransitionPainter.paint(ui.Canvas(rec), Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), a, b, k, p);
        final im = await rec.endRecording().toImage(w, h);
        return (await im.toByteData())!.buffer.asUint8List();
      }

      double gap(Uint8List x, Uint8List y) {
        var s = 0;
        for (var i = 0; i < x.length; i++) {
          s += (x[i] - y[i]).abs();
        }
        return s / x.length;
      }

      final from = (await a.toByteData())!.buffer.asUint8List(), to = (await b.toByteData())!.buffer.asUint8List();
      for (final k in VideoTransition.values) {
        final d0 = gap(await frame(k, 0), from), d1 = gap(await frame(k, 1), to);
        expect(d0, lessThan(3), reason: '${k.name} lệch lúc bắt đầu');
        expect(d1, lessThan(3), reason: '${k.name} lệch lúc kết thúc');
        if (k != VideoTransition.cut) {
          final mid = await frame(k, .45);
          expect(gap(mid, from), greaterThan(1), reason: '${k.name} không thấy gì ở giữa');
        }
      }

      final out = env['WHALE_SHOTS'];
      if (out != null) {
        const ps = [.15, .3, .42, .5, .58, .7, .85];
        for (final (n, part) in [VideoTransition.values.sublist(1, 9), VideoTransition.values.sublist(9, 17), VideoTransition.values.sublist(17)].indexed) {
          final rec = ui.PictureRecorder();
          final c = ui.Canvas(rec);
          for (final (row, k) in part.indexed) {
            for (final (col, p) in ps.indexed) {
              TransitionPainter.paint(c, Rect.fromLTWH((col + row ~/ 4 * 7.3) * 126.0, (row % 4) * 224.0, 122, 217), a, b, k, p);
            }
            final tp = TextPainter(text: TextSpan(text: k.label, style: const TextStyle(fontFamily: 'WhaleSans', fontSize: 16, color: Color(0xFFFFFF00), backgroundColor: Color(0xFF000000))), textDirection: TextDirection.ltr)..layout();
            tp.paint(c, Offset(row ~/ 4 * 7.3 * 126 + 4, (row % 4) * 224 + 4));
          }
          final im = await rec.endRecording().toImage(1810, 896);
          File('$out/chuyen$n.png').writeAsBytesSync((await im.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
        }
      }
      dir.deleteSync(recursive: true);
    });
  });

  testWidgets('hiệu ứng: chỉnh hình thật, mức 0 thì giữ nguyên', (t) async {
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('whale_fx');
      await fakeDevice(dir);
      await EffectPainter.load();
      if (!EffectPainter.ready) return markTestSkipped('Máy thử không chạy shader');
      const w = 270, h = 480;
      final env = Platform.environment;
      final a = await _open(env['WHALE_B'] ?? samplePhoto(dir, 'a.jpg', w: 360, h: 640), w, h);
      final from = (await a.toByteData())!.buffer.asUint8List();
      Future<double> gap(ClipEffect k, double amount) async {
        final rec = ui.PictureRecorder();
        EffectPainter.paint(ui.Canvas(rec), Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), a, k, 1.3, .8, amount);
        final d = (await (await rec.endRecording().toImage(w, h)).toByteData())!.buffer.asUint8List();
        var s = 0;
        for (var i = 0; i < d.length; i++) {
          s += (d[i] - from[i]).abs();
        }
        return s / d.length;
      }

      for (final k in ClipEffect.values.skip(1)) {
        expect(await gap(k, 1), greaterThan(.8), reason: '${k.name} không thấy gì');
        if (k != ClipEffect.triple) expect(await gap(k, 0), lessThan(2.5), reason: '${k.name} ở mức 0 vẫn đổi ảnh');
      }
      if (env['WHALE_SHOTS'] case final out?) {
        final rec = ui.PictureRecorder();
        final c = ui.Canvas(rec);
        for (final (i, k) in ClipEffect.values.skip(1).indexed) {
          final o = Offset((i % 9) * 206.0, (i ~/ 9) * 366.0);
          EffectPainter.paint(c, o & const Size(202, 359), a, k, 1.3, .8, 1);
          (TextPainter(text: TextSpan(text: k.label, style: const TextStyle(fontFamily: 'WhaleSans', fontSize: 15, color: Color(0xFFFFFF00), backgroundColor: Color(0xFF000000))), textDirection: TextDirection.ltr)..layout()).paint(c, o + const Offset(4, 4));
        }
        final im = await rec.endRecording().toImage(1850, 730);
        File('$out/hieuung.png').writeAsBytesSync((await im.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      }
      dir.deleteSync(recursive: true);
    });
  });
}
