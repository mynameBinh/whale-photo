import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/ai/inpaint.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/model/tools.dart';
import 'package:serene/state/editor_state.dart';

import 'support.dart';

List<int> at(RgbaImage im, double u, double v) {
  final o = ((v * (im.height - 1)).round() * im.width + (u * (im.width - 1)).round()) * 4;
  return im.pixels.sublist(o, o + 3);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('whale_state');
    await fakeDevice(dir);
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('mở ảnh, chỉnh, hoàn tác', (t) async {
    await t.runAsync(() async {
      final s = EditorState();
      await s.addPhotos([samplePhoto(dir, 'a.jpg')]);
      await settled(s);
      final before = at(s.photo!.rendered!, .5, .8);
      expect(s.edited, isFalse);
      s.beginEdit();
      for (var i = 1; i <= 10; i++) {
        s.setValue('norm', 'exposure', i / 10);
      }
      await settled(s);
      expect(at(s.photo!.rendered!, .5, .8)[0], greaterThan(before[0] + 25));
      expect(s.photo!.rendered!.height, 1200);
      s.undo();
      await settled(s);
      expect(at(s.photo!.rendered!, .5, .8), before);
      await closeState(s);
    });
  });

  testWidgets('cắt tự do: xuất đúng phần đã chọn, xoay và lật thì khung đi theo ảnh', (t) async {
    await t.runAsync(() async {
      final s = EditorState();
      await s.addPhotos([samplePhoto(dir, 'a.jpg')]);
      await settled(s);
      s.openMobileTool(toolById('crop'));
      // Nửa trên bên phải: có mặt trời.
      s.setCrop(.5, 0, 1, .5, record: true);
      await settled(s);
      expect((s.photo!.rendered!.width, s.photo!.rendered!.height), (900, 1200), reason: 'đang cắt thì thấy cả ảnh');
      s.closeMobileTool();
      await settled(s);
      var im = s.photo!.rendered!;
      expect((im.width, im.height), (450, 600));
      expect(at(im, .5, .4)[0], greaterThan(240));
      final out = '${dir.path}/out.jpg';
      await s.exportCurrent(out);
      final file = img.decodeJpg(File(out).readAsBytesSync())!;
      expect((file.width, file.height), (450, 600));
      s.rotateCrop(right: true);
      await settled(s);
      im = s.photo!.rendered!;
      expect((im.width, im.height), (600, 450));
      expect(at(im, .6, .5)[0], greaterThan(240), reason: 'mặt trời xoay theo chiều kim đồng hồ');
      s.flipCrop();
      await settled(s);
      expect(at(s.photo!.rendered!, .4, .5)[0], greaterThan(240));
      s.rotateCrop(right: false);
      await settled(s);
      im = s.photo!.rendered!;
      expect((im.width, im.height), (450, 600));
      // Xoay phải, lật ngang rồi xoay trái = ảnh lật dọc.
      expect(at(im, .5, .6)[0], greaterThan(240));
      await closeState(s);
    });
  });

  testWidgets('tỉ lệ khóa đúng và "Cả ảnh" trả lại nguyên khung', (t) async {
    await t.runAsync(() async {
      final s = EditorState();
      await s.addPhotos([samplePhoto(dir, 'a.jpg')]);
      await settled(s);
      s.setCropRatio(1);
      await settled(s);
      expect(s.photo!.rendered!.width, s.photo!.rendered!.height);
      s.setCropRatio(-1);
      await settled(s);
      expect(s.photo!.rendered!.height, 1200);
      await closeState(s);
    });
  });

  testWidgets('nhiều ảnh: áp cho cả lô trừ phần cắt, chỉ giữ 3 ảnh trong bộ nhớ', (t) async {
    await t.runAsync(() async {
      final s = EditorState();
      await s.addPhotos([for (var i = 0; i < 5; i++) samplePhoto(dir, 'p$i.jpg', w: 400, h: 300, tone: i * 8)]);
      await settled(s);
      s.setValue('basic', 'contrast', 30, record: true);
      s.setCrop(0, 0, .5, .5, record: true);
      s.applyToAll();
      for (final ph in s.photos.skip(1)) {
        expect(ph.params['basic.contrast'], 30);
        expect(ph.params.containsKey('crop.r'), isFalse);
      }
      for (var i = 0; i < 5; i++) {
        await s.open(i);
      }
      expect(s.photos.where((p) => p.loaded != null).length, lessThanOrEqualTo(3));
      await until(() => s.photos.every((p) => p.thumb != null), what: 'ảnh nhỏ');
      final out = Directory('${dir.path}/out')..createSync();
      final (ok, bad) = await s.exportAll(out.path);
      expect((ok, bad), (5, 0));
      expect(out.listSync().length, 5);
      await closeState(s);
    });
  });

  testWidgets('mở lại app: còn nguyên ảnh, chỉnh sửa, miếng vá, chữ, LUT và preset', (t) async {
    await t.runAsync(() async {
      final path = samplePhoto(dir, 'a.jpg');
      final s = EditorState();
      await s.addPhotos([path]);
      await settled(s);
      s.setValue('basic', 'contrast', 22, record: true);
      s.saveLook('Của tôi');
      final said = await s.importPresets([
        ('phim.cube', Uint8List.fromList('LUT_3D_SIZE 2\n${List.generate(8, (i) => '${(i & 1) * .9} ${(i >> 1 & 1) * .8} ${(i >> 2) * .7}').join('\n')}'.codeUnits)),
        ('hong.cube', Uint8List.fromList('xin chào'.codeUnits)),
      ]);
      expect(said, contains('Đã nhập "phim"'));
      expect(s.photo!.params['basic.contrast'], 22, reason: 'LUT không xóa phần đã chỉnh');
      expect(s.presets.where(s.isUsing).map((p) => p.name), ['phim']);
      expect(said, contains('hong.cube: Tệp này không phải LUT .cube.'));
      s.addText('Chào');
      s.updateExtras((x) => x.patches = [ErasePatch(.1, .1, .2, .2, 4, 4, Uint8List.fromList(List.filled(64, 200)))]);
      await settled(s);
      final want = s.photo!.rendered!;
      await s.flush();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await closeState(s);
      final s2 = EditorState();
      await s2.restore();
      expect(s2.photos.length, 1);
      expect(s2.presets.where((p) => p.mine).map((p) => p.name), containsAll(['Của tôi', 'phim']));
      await s2.open(0);
      await settled(s2);
      expect(s2.presets.where(s2.isUsing).map((p) => p.name), ['phim'], reason: 'mở lại vẫn nhận ra LUT đang dùng');
      final x = s2.photo!.extras;
      expect(x.texts.single.text, 'Chào');
      expect(x.patches.single.rgba, everyElement(200));
      expect(x.lut, isNotNull);
      expect(s2.photo!.rendered!.pixels, want.pixels);
      // Tệp dự án mang đi máy khác cũng đủ dữ liệu.
      final s3 = EditorState();
      await s3.loadProject(s2.projectJson());
      expect(s3.photos.single.extras.patches.length, 1);
      expect(s3.photos.single.extras.lut, isNotNull);
      await closeState(s2);
      await closeState(s3);
    });
  });

  testWidgets('nút Tự động: chuẩn hóa màu và sáng, không đụng da, hoàn tác được', (t) async {
    await t.runAsync(() async {
      final s = EditorState();
      await s.addPhotos([samplePhoto(dir, 'td.jpg')]);
      await settled(s);
      expect(s.photo!.params.keys.where((k) => k.startsWith('norm.')), isEmpty, reason: 'mở ảnh không được tự chỉnh');
      await s.autoAll();
      await settled(s);
      final p = Map.of(s.photo!.params);
      expect(p.keys.where((k) => k.startsWith('norm.')), isNotEmpty);
      expect(p.keys.where((k) => k.startsWith('skin.') || k.startsWith('shape.') || k.startsWith('makeup.')), isEmpty);
      // Bấm lần nữa ra đúng như cũ, không cộng dồn.
      await s.autoAll();
      await settled(s);
      expect(s.photo!.params, p);
      await closeState(s);
    });
  });

  testWidgets('ảnh hỏng: báo lỗi, không làm dừng ảnh khác', (t) async {
    await t.runAsync(() async {
      final bad = File('${dir.path}/bad.jpg')..writeAsBytesSync([1, 2, 3, 4]);
      final s = EditorState();
      await s.addPhotos([bad.path, samplePhoto(dir, 'ok.jpg', w: 300, h: 200)]);
      await until(() => s.photos[0].error != null && s.photos[1].thumb != null, what: 'đọc ảnh');
      await s.open(1);
      expect(s.photo!.rendered, isNotNull);
      await closeState(s);
    });
  });
}
