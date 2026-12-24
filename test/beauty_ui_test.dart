// Bảng làm đẹp trên điện thoại: chấm khuyết điểm, cọ trang điểm, nắn dáng, match màu — chạm thật, xem ảnh đổi thật.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:serene/engine/ai/view_map.dart';
import 'package:serene/engine/ai/vision.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/model/tools.dart';
import 'package:serene/screens/desktop_editor.dart';
import 'package:serene/screens/mobile_editor.dart';
import 'package:serene/state/editor_state.dart';
import 'package:serene/state/theme_controller.dart';
import 'package:serene/theme/serene_theme.dart';
import 'package:serene/widgets/common.dart';
import 'package:serene/widgets/touch_layer.dart';

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final shots = Platform.environment['WHALE_SHOTS'];
  final face = Platform.environment['WHALE_FACE'] ?? 'test/fixtures/person';
  late Directory dir;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('whale_beauty');
    await fakeDevice(dir);
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });
  final key = GlobalKey();

  Analysis person() {
    final j = jsonDecode(File('$face.json').readAsStringSync()) as Map;
    Float32List fl(List l) => Float32List.fromList([for (final v in l) (v as num).toDouble()]);
    final pj = j['pose'] as Map?;
    return Analysis(faces: [for (final f in j['faces'] as List) FaceInfo(fl(f as List), 1)], pose: pj == null ? null : PoseInfo(fl(pj['pts'] as List), fl(pj['mask'] as List), pj['mw'] as int, pj['mh'] as int));
  }

  Future<EditorState> state(WidgetTester t) async {
    late EditorState s;
    await t.runAsync(() async {
      final copy = File('$face.jpg').copySync('${dir.path}${Platform.pathSeparator}nguoi.jpg');
      s = EditorState();
      await s.addPhotos([copy.path, samplePhoto(dir, 'mau.jpg', w: 600, h: 800, tone: 40)]);
      await settled(s);
      await until(() => s.photo!.ai != null && s.photos.every((p) => p.thumb != null), what: 'phân tích');
      s.photo!.ai = person();
    });
    return s;
  }

  Future<void> show(WidgetTester t, EditorState s, Widget screen, Size size, {bool dark = false, int preset = 0}) async {
    t.view.physicalSize = size * 2;
    t.view.devicePixelRatio = 2;
    t.view.viewPadding = t.view.padding = size.height > 800 ? const FakeViewPadding(top: 47 * 2, bottom: 34 * 2) : FakeViewPadding.zero;
    addTearDown(t.view.reset);
    final th = ThemeController()..presetIndex = preset;
    await t.pumpWidget(RepaintBoundary(
      key: key,
      child: MultiProvider(
        providers: [ChangeNotifierProvider.value(value: th), ChangeNotifierProvider.value(value: s)],
        child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildSereneTheme(dark: dark, preset: th.preset), home: screen),
      ),
    ));
  }

  Future<void> rest(WidgetTester t, EditorState s) async {
    // Việc nền chạy ở giờ thật, màn hình ở giờ giả: xen kẽ hai bên tới khi ảnh vẽ xong.
    for (var i = 0, still = 0; i < 300 && still < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 60));
      still = s.photo!.stale ? 0 : still + 1;
    }
    expect(s.photo!.stale, isFalse, reason: 'ảnh phải vẽ xong');
  }

  /// Màu đang hiện trên màn hình tại một điểm, đúng khung hình vừa vẽ.
  Future<(int, int, int)> pixelAt(WidgetTester t, Offset p) async {
    final data = await t.runAsync(() async {
      final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final o = (p.dy.round() * im.width + p.dx.round()) * 4;
      final b = (await im.toByteData())!;
      im.dispose();
      return (b.getUint8(o), b.getUint8(o + 1), b.getUint8(o + 2));
    });
    return data!;
  }

  int colorGap((int, int, int) a, (int, int, int) b) => (a.$1 - b.$1).abs() + (a.$2 - b.$2).abs() + (a.$3 - b.$3).abs();

  Future<void> shoot(WidgetTester t, String name) async {
    if (shots == null) return;
    await t.runAsync(() async {
      final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
      final png = await im.toByteData(format: ui.ImageByteFormat.png);
      File('$shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> close(WidgetTester t, EditorState s) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(s.flush);
    await t.runAsync(() => closeState(s));
    await t.pump(const Duration(seconds: 6));
  }

  int diff(RgbaImage a, RgbaImage b) {
    var n = 0;
    for (var i = 0; i < a.pixels.length; i += 4) {
      if ((a.pixels[i] - b.pixels[i]).abs() + (a.pixels[i + 1] - b.pixels[i + 1]).abs() > 6) n++;
    }
    return n;
  }

  /// Điểm (u, v) của ảnh trên màn hình.
  Offset on(WidgetTester t, double u, double v) {
    final r = t.getRect(find.byType(TouchLayer));
    return Offset(r.left + r.width * u, r.top + r.height * v);
  }

  const phone = Size(390, 844), small = Size(320, 568), pc = Size(1366, 768);

  test('điểm trên ảnh đang xem ↔ ảnh gốc khớp cả khi cắt, xoay, lật, nắn dáng', () {
    final ai = person();
    for (final p in <ParamMap>[
      {'crop.angle': 7},
      {'crop.rot90': 1, 'crop.flip': 1, 'crop.l': .1, 'crop.t': .2, 'crop.r': .8, 'crop.b': .9},
      {'shape.face': 60, 'shape.legs': 60, 'shape.neck': 60, 'crop.angle': -4},
      {'transform.vertical': 40, 'lens.distortion': 30, 'crop.rot90': 3},
    ]) {
      final m = ViewMap(p, ai, 400, 640);
      for (final (u, v) in const [(.3, .3), (.5, .5), (.62, .4), (.45, .7)]) {
        final (a, b) = m.toSource(u, v);
        final (x, y) = m.toView(a, b);
        expect((x - u).abs() + (y - v).abs(), lessThan(.004), reason: '$p tại ($u, $v)');
      }
      expect(m.lengthToView(.5, .5, m.lengthAt(.5, .5, .05)), closeTo(.05, 1e-6));
    }
  });

  testWidgets('khuyết điểm: tự động, chấm, kéo, trả lại, hoàn tác', (t) async {
    final s = await state(t), ph = s.photo!, f = ph.ai!.faces.first;
    await show(t, s, const MobileEditor(), phone);
    s.openMobileTool(toolById('blemish'));
    await rest(t, s);
    await shoot(t, 'dep_khuyetdiem');
    final base = ph.rendered!;
    // Chấm một điểm trên má.
    await t.tapAt(on(t, f.u(50), f.v(50)));
    await rest(t, s);
    expect(ph.extras.heals.length, 1);
    expect((ph.extras.heals.first.u - f.u(50)).abs(), lessThan(.05));
    // Kéo một đường trên trán: chuỗi đốm, một bước hoàn tác.
    final g = await t.startGesture(on(t, f.u(108), f.v(108)));
    for (var i = 1; i <= 6; i++) {
      await g.moveTo(Offset.lerp(on(t, f.u(108), f.v(108)), on(t, f.u(337), f.v(337)), i / 6)!);
    }
    await t.pump();
    await shoot(t, 'dep_khuyetdiem_keo');
    await g.up();
    await rest(t, s);
    expect(ph.extras.heals.length, greaterThan(2));
    s.undo();
    await rest(t, s);
    expect(ph.extras.heals.length, 1);
    // Hai ngón: phóng to, không chấm nhầm.
    final a = await t.startGesture(on(t, .4, .3), pointer: 11), b = await t.startGesture(on(t, .6, .3), pointer: 12);
    await a.moveBy(const Offset(-40, 0));
    await b.moveBy(const Offset(40, 0));
    await a.up();
    await b.up();
    await rest(t, s);
    expect(ph.extras.heals.length, 1);
    // Tự động rồi trả lại từng đốm.
    await t.runAsync(() => s.runPrimary(toolById('blemish')));
    await rest(t, s);
    expect(ph.extras.heals.length, greaterThan(1));
    expect(diff(base, ph.rendered!), greaterThan(40));
    final n = ph.extras.heals.length;
    await t.tap(find.text('Trả lại'));
    await rest(t, s);
    await shoot(t, 'dep_khuyetdiem_tralai');
    final (u, v, _) = s.healRings.last;
    s.touchStart(u, v, .01);
    s.touchEnd();
    await rest(t, s);
    expect(ph.extras.heals.length, lessThan(n));
    await close(t, s);
  });

  testWidgets('trang điểm: tự động, đổi màu, cọ vẽ, tẩy, gỡ hết', (t) async {
    final s = await state(t), ph = s.photo!, f = ph.ai!.faces.first, tool = toolById('makeup');
    await show(t, s, const MobileEditor(), phone);
    s.openMobileTool(tool);
    await rest(t, s);
    final base = ph.rendered!;
    await t.tap(find.text('Lì'));
    await rest(t, s);
    expect(ph.params['makeup.lip'], 50);
    expect(diff(base, ph.rendered!), greaterThan(20));
    await shoot(t, 'dep_trangdiem_son');
    await t.runAsync(() => s.runPrimary(tool));
    await rest(t, s);
    expect(ph.params['makeup.liner'], greaterThan(0));
    await t.tap(find.text('Cọ vẽ'));
    await rest(t, s);
    final before = ph.rendered!;
    final g = await t.startGesture(on(t, f.u(50), f.v(50)));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(4, 1));
    }
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await t.pump();
    }
    expect(s.live.length, 1);
    await shoot(t, 'dep_trangdiem_co');
    await g.up();
    await rest(t, s);
    expect(ph.extras.paints.length, 1);
    expect(s.live, isEmpty, reason: 'nét tạm phải nhường chỗ cho ảnh đã vẽ');
    expect(diff(before, ph.rendered!), greaterThan(10));
    await t.tap(find.text('Tẩy'));
    await t.pump();
    final e = await t.startGesture(on(t, f.u(50), f.v(50)));
    for (var i = 0; i < 6; i++) {
      await e.moveBy(const Offset(4, 1));
    }
    await e.up();
    await rest(t, s);
    expect(ph.extras.paints.length, 2);
    // Lưu rồi mở lại: nét cọ còn nguyên.
    final json = s.projectJson();
    await t.runAsync(() => s.loadProject(json));
    expect(s.photos.first.extras.paints.length, 2);
    expect(s.photos.first.extras.paints.first.pts.length, greaterThan(4));
    s.resetTool(tool);
    expect(s.photo!.extras.paints, isEmpty);
    await close(t, s);
  });

  testWidgets('cọ trang điểm: nét hiện ngay khi đang vẽ, thả tay không chớp', (t) async {
    final s = await state(t), f = s.photo!.ai!.faces.first;
    await show(t, s, const MobileEditor(), phone);
    s.openMobileTool(toolById('makeup'));
    await rest(t, s);
    await t.tap(find.text('Cọ vẽ'));
    await rest(t, s);
    for (var kind = 0; kind < 3; kind++) {
      s.brush.kind = kind;
      s.brush.opacity[kind] = 100;
      final mid = on(t, f.u(50), f.v(50));
      final before = await pixelAt(t, mid);
      final g = await t.startGesture(mid - const Offset(30, 0));
      for (var i = 0; i < 6; i++) {
        await g.moveBy(const Offset(10, 0));
        await t.pump(const Duration(milliseconds: 16));
      }
      final now = colorGap(before, await pixelAt(t, mid));
      if (kind == 0) await shoot(t, 'co_dang_ve');
      await g.up();
      await t.pump();
      final after = colorGap(before, await pixelAt(t, mid));
      print('cọ $kind: $now $after');
      expect(now, greaterThan(9), reason: 'cọ $kind đang vẽ');
      expect(after, greaterThan(9), reason: 'cọ $kind vừa thả');
      await rest(t, s);
      s.undo();
      await rest(t, s);
    }
    await close(t, s);
  });

  testWidgets('đang chọn hay bôi vẫn chụm hai ngón để phóng to và di chuyển, không để lại nét', (t) async {
    final s = await state(t), ph = s.photo!;
    await show(t, s, const MobileEditor(), phone);
    double scale() => t.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!.value.getMaxScaleOnAxis();
    Offset shift() {
      final m = t.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!.value.getTranslation();
      return Offset(m.x, m.y);
    }

    for (final (id, mode, open) in [('whale', 0, ''), ('whale', 1, ''), ('whale', 2, ''), ('erase', 0, ''), ('erase', 1, ''), ('makeup', 0, 'Cọ vẽ'), ('blemish', 0, ''), ('local', 0, ''), ('text', 0, '')]) {
      s.openMobileTool(toolById(id));
      if (toolById(id).modes.length > mode) s.setMode(id, mode);
      await rest(t, s);
      if (open.isNotEmpty) {
        await t.tap(find.text(open));
        await rest(t, s);
      }
      final c = t.getCenter(find.byType(RgbaImageView).first), was = (ph.extras.paints.length, ph.extras.heals.length, ph.params['local.cx'], ph.undo.length);
      final at0 = scale();
      // Một ngón đang bôi dở thì ngón kia chạm vào.
      final a = await t.startGesture(c - const Offset(30, 0), pointer: 11);
      await a.moveBy(const Offset(-9, 0));
      await t.pump();
      final b = await t.startGesture(c + const Offset(30, 0), pointer: 12);
      for (var i = 0; i < 8; i++) {
        await a.moveBy(const Offset(-6, 0));
        await b.moveBy(const Offset(6, 0));
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(scale(), greaterThan(at0 * 1.3), reason: '$id $mode phóng to');
      final from = shift();
      for (var i = 0; i < 6; i++) {
        await a.moveBy(const Offset(6, 5));
        await b.moveBy(const Offset(6, 5));
        await t.pump(const Duration(milliseconds: 16));
      }
      expect((shift() - from).distance, greaterThan(20), reason: '$id $mode di chuyển');
      await b.up();
      await a.moveBy(const Offset(15, 0));
      await a.up();
      await t.pump(const Duration(seconds: 1));
      expect(s.hasSelection, isFalse, reason: '$id $mode không để lại vùng');
      expect(s.live, isEmpty);
      expect((ph.extras.paints.length, ph.extras.heals.length, ph.params['local.cx'], ph.undo.length), was, reason: '$id $mode không để lại nét');
      // Đã phóng to thì bôi tiếp bình thường.
      if (id == 'whale' && mode == 1) {
        await t.dragFrom(c, const Offset(40, 10));
        await t.pump();
        expect(s.maskParts.length, 1);
      }
      t.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!.value = Matrix4.identity();
      s.closeMobileTool(cancel: true);
      await rest(t, s);
    }
    await close(t, s);
  });

  testWidgets('nắn dáng và match màu', (t) async {
    final s = await state(t), ph = s.photo!, tool = toolById('shape');
    await show(t, s, const MobileEditor(), phone);
    s.openMobileTool(tool);
    await rest(t, s);
    final base = ph.rendered!;
    await t.tap(find.text('Đồng hồ cát'));
    await rest(t, s);
    expect(ph.params['shape.waist'], 48);
    expect(diff(base, ph.rendered!), greaterThan(100));
    await shoot(t, 'dep_dang');
    await t.tap(find.text('Đồng hồ cát'));
    await rest(t, s);
    expect(ph.params['shape.waist'], isNull);
    s.setMode('shape', 1);
    await rest(t, s);
    await t.tap(find.text('V-line'));
    await rest(t, s);
    await shoot(t, 'dep_mat');
    s.closeMobileTool();
    s.openMobileTool(toolById('match'));
    await rest(t, s);
    await t.runAsync(() => s.setReference('${dir.path}${Platform.pathSeparator}mau.jpg'));
    await rest(t, s);
    expect(s.refs.length, 1);
    expect(ph.extras.match, isNotNull);
    await t.runAsync(() => until(() => s.refs.first.file!.existsSync(), what: 'ghi ảnh mẫu'));
    await shoot(t, 'dep_match');
    s.clearMatch();
    await rest(t, s);
    expect(ph.extras.match, isNull);
    await close(t, s);
  });

  testWidgets('máy nhỏ, giao diện tối, máy tính', (t) async {
    final s = await state(t);
    await show(t, s, const MobileEditor(), small, dark: true, preset: 7);
    for (final id in ['blemish', 'makeup', 'shape', 'match']) {
      s.openMobileTool(toolById(id));
      await rest(t, s);
      await shoot(t, 'dep_nho_$id');
      s.closeMobileTool();
    }
    await t.pumpWidget(const SizedBox());
    for (final id in ['makeup', 'shape', 'match']) {
      s.openTool = id;
      await show(t, s, const DesktopEditor(), pc);
      await rest(t, s);
      await shoot(t, 'dep_pc_$id');
    }
    await close(t, s);
  });
}
