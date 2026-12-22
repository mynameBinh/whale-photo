// Kiểm tra mọi thanh trượt có làm ảnh thay đổi không. Mặc định dùng người vẽ trong test/fixtures;
// muốn thử ảnh khác: set SERENE_FIXTURE=đường_dẫn_không_đuôi  (cần .jpg + .json điểm mặt, dáng người)
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/ai/vision.dart';
import 'package:serene/engine/image_io.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/model/tools.dart';

void main() {
  final fx = Platform.environment['SERENE_FIXTURE'] ?? 'test/fixtures/person';
  test('mọi thanh trượt đều đổi ảnh', () async {
    final png = img.decodeJpg(File('$fx.jpg').readAsBytesSync())!;
    final rgba = png.convert(numChannels: 4);
    final src = RgbaImage(rgba.width, rgba.height, Uint8List.fromList(rgba.getBytes(order: img.ChannelOrder.rgba)));
    final j = jsonDecode(File('$fx.json').readAsStringSync()) as Map<String, dynamic>;
    final faces = [for (final f in j['faces'] as List) FaceInfo(Float32List.fromList([for (final v in f as List) (v as num).toDouble()]), 1)];
    final pj = j['pose'] as Map<String, dynamic>?;
    final pose = pj == null
        ? null
        : PoseInfo(Float32List.fromList([for (final v in pj['pts'] as List) (v as num).toDouble()]), Float32List.fromList([for (final v in pj['mask'] as List) (v as num).toDouble()]), pj['mw'] as int, pj['mh'] as int);
    final ai = Analysis(faces: faces, pose: pose);
    final match = MatchTransfer.from(src, RgbaImage(src.width, src.height, Uint8List.fromList([for (var i = 0; i < src.pixels.length; i++) i % 4 == 0 ? src.pixels[i] ~/ 2 + 90 : src.pixels[i]])));
    Future<RgbaImage> render(ParamMap p, [Extras? x]) => renderFull(src, p, x ?? Extras(), ai);

    /// Số điểm ảnh đổi rõ (quá 2 mức) giữa hai ảnh.
    int changed(RgbaImage a, RgbaImage b) {
      if (a.width != b.width || a.height != b.height) return 1 << 30;
      var n = 0;
      for (var i = 0; i < a.pixels.length; i += 4) {
        final d = (a.pixels[i] - b.pixels[i]).abs() + (a.pixels[i + 1] - b.pixels[i + 1]).abs() + (a.pixels[i + 2] - b.pixels[i + 2]).abs();
        if (d > 2) n++;
      }
      return n;
    }

    // Thanh phụ chỉ có tác dụng khi thanh chính đang bật.
    const partner = <String, ParamMap>{
      'match.keepSkin': {'match.strength': 100},
      'skin.pores': {'skin.smooth': 100},
      'blemish.sensitivity': {'blemish.auto': 1},
      'makeup.autoAmount': {'makeup.look': 3},
      'makeup.natural': {'makeup.look': 3, 'makeup.autoAmount': 100},
      'makeup.gloss': {'makeup.lip': 100},
      'shape.keepBg': {'shape.slim': 100},
      'bokeh.feather': {'bokeh.amount': 80},
      'local.size': {'local.shape': 1, 'local.exposure': -70},
      'local.angle': {'local.exposure': -70, 'local.cy': 50},
      'local.soft': {'local.exposure': -70, 'local.cy': 50},
      'detail.masking': {'detail.sharpen': 150},
      'effects.midpoint': {'effects.vignette': -80},
      'effects.grainSize': {'effects.grain': 100},
      'frame.round': {'frame.size': 20},
    };
    // Không phải thông số vẽ ảnh: cỡ cọ, cách nút "Tự động" đo sáng.
    const notRendered = {'norm.keep', 'erase.grow', 'erase.brush', 'erase.eraser'};

    final dead = <String>[];
    Future<void> check(String name, ParamMap from, ParamMap to, {Extras? x, Extras? y}) async {
      final n = changed(await render(from, x), await render(to, y ?? x));
      // ignore: avoid_print
      print('${n < 25 ? 'KHÔNG ĐỔI' : 'ok'}\t$n\t$name');
      if (n < 25) dead.add(name);
    }

    await check('trang điểm tự động', {}, {'makeup.look': 3, 'makeup.autoAmount': 100});
    await check('xóa mụn tự động', {}, {'blemish.auto': 1, 'blemish.sensitivity': 100});
    for (final t in tools) {
      for (final s in t.allSliders) {
        final id = '${t.id}.${s.id}';
        if (notRendered.contains(id)) continue;
        final v = s.max != s.def ? s.max : s.min;
        final from = <String, double>{...?partner[id]};
        if (t.id == 'makeup' && t.modes[1].sliders.contains(s)) from['makeup.mode'] = 1;
        Extras? x, y;
        if (t.id == 'match') x = Extras(match: match);
        if (t.id == 'mixer') {
          y = Extras();
          for (final band in y.mixer) {
            band[const {'hue': 0, 'sat': 1, 'lum': 2}[s.id]!] = 100;
          }
        } else if (t.id == 'grading') {
          x = Extras(grading: [[220, 90], [120, 60], [40, 90]]);
        }
        await check(id, from, {...from, id: v}, x: x, y: y);
      }
    }
    expect(dead, isEmpty);
    final out = Platform.environment['SERENE_OUT'];
    if (out != null) {
      Future<void> save(String name, ParamMap p) async {
        final r = await render(p);
        final im = img.Image.fromBytes(width: r.width, height: r.height, bytes: r.pixels.buffer, numChannels: 4, order: img.ChannelOrder.rgba);
        File('$out/$name.jpg').writeAsBytesSync(img.encodeJpg(im, quality: 90));
      }
      await save('0_goc', {});
      await save('1_da', {'skin.amount': 100, 'skin.smooth': 100, 'skin.even': 100, 'blemish.auto': 1});
      await save('2_trangdiem', {'makeup.mode': 1, 'makeup.lip': 100, 'makeup.blush': 100, 'makeup.eye': 100, 'makeup.brow': 100, 'makeup.contour': 100});
      await save('3_matto', {'shape.eyes': 100, 'shape.face': 60});
      await save('4_than', {'shape.slim': 100, 'shape.waist': 100});
      await save('5_chan', {'shape.legs': 100});
      await save('6_xoaphong', {'bokeh.amount': 70, 'bokeh.feather': 30});
      await save('7_troi_toi', {'local.exposure': -60, 'local.saturation': 30, 'local.cy': 35});
      await save('8_vung_tron', {'local.shape': 1, 'local.invert': 1, 'local.exposure': -70, 'local.cx': 50, 'local.cy': 55, 'local.size': 45});
    }
  });
}
