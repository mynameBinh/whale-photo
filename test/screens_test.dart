import 'dart:async';
// Dựng từng màn hình ở cỡ máy thật: tràn khung hay lỗi vẽ đều làm bài này hỏng.
// Đặt WHALE_SHOTS=thư_mục để lưu ảnh chụp các màn hình ra xem.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/ai/cloud.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:serene/engine/filters.dart' show filters;
import 'package:serene/model/tools.dart';
import 'package:serene/screens/desktop_editor.dart';
import 'package:serene/screens/home_screen.dart';
import 'package:serene/screens/mobile_editor.dart';
import 'package:serene/screens/record_screen.dart';
import 'package:serene/screens/settings_screen.dart';
import 'package:serene/screens/video_editor.dart';
import 'package:serene/state/editor_state.dart';
import 'package:serene/state/theme_controller.dart';
import 'package:serene/theme/serene_theme.dart';
import 'package:serene/theme/tokens.dart';
import 'package:serene/video/camera_roll.dart';
import 'package:serene/video/capture.dart';
import 'package:serene/video/daily.dart';
import 'package:serene/video/tilt.dart';
import 'package:serene/video/project_store.dart';
import 'package:serene/video/transitions.dart';
import 'package:serene/video/templates.dart';
import 'package:serene/video/video_state.dart';
import 'package:serene/widgets/common.dart';
import 'package:serene/engine/ai/mask_parts.dart';
import 'package:serene/widgets/mask_layer.dart';
import 'package:serene/widgets/photo_stage.dart';
import 'package:serene/widgets/video_panels.dart';
import 'package:serene/video/notes.dart';
import 'package:serene/widgets/video_timeline.dart';

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final shots = Platform.environment['WHALE_SHOTS'];
  late Directory dir;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('whale_ui');
    await fakeDevice(dir);
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  final key = GlobalKey();

  Future<EditorState> state(WidgetTester t, {int n = 3}) async {
    late EditorState s;
    await t.runAsync(() async {
      s = EditorState();
      await s.addPhotos([for (var i = 0; i < n; i++) samplePhoto(dir, 'anh$i.jpg', w: i.isEven ? 600 : 800, h: i.isEven ? 800 : 600, tone: i * 14)]);
      await settled(s);
      await until(() => s.photos.every((p) => p.thumb != null) && s.photo!.ai != null, what: 'ảnh nhỏ');
    });
    return s;
  }

  Future<void> show(WidgetTester t, EditorState s, Widget screen, Size size, {bool dark = false, int preset = 0}) async {
    t.view.physicalSize = size * 2;
    t.view.devicePixelRatio = 2;
    // iPhone có tai thỏ và vạch dưới đáy.
    if (size.height > 800) t.view.viewPadding = t.view.padding = const FakeViewPadding(top: 47 * 2, bottom: 34 * 2);
    if (size.height <= 800) t.view.viewPadding = t.view.padding = FakeViewPadding.zero;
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
    for (var i = 0; i < 5; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await t.pump(const Duration(milliseconds: 200));
    }
    if (shots == null) return;
    await t.runAsync(() async {
      final im = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
      final png = await im.toByteData(format: ui.ImageByteFormat.png);
      Directory(shots).createSync(recursive: true);
      File('$shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  /// Việc nền (đọc tệp, FFmpeg) chạy ở giờ thật còn màn hình ở giờ giả: xen kẽ hai bên tới khi xong.
  Future<void> waitFor(WidgetTester t, bool Function() ok) async {
    for (var i = 0; i < 1200 && !ok(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(ok(), isTrue);
  }

  Future<void> close(WidgetTester t, EditorState s) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(s.flush);
    await t.runAsync(() => closeState(s));
    await t.pump(const Duration(seconds: 6));
  }

  const phone = Size(390, 844), small = Size(320, 568), pc = Size(1366, 768);

  testWidgets('trang chủ: hai chế độ, không còn Ghép ảnh', (t) async {
    final s = await state(t);
    for (final (size, tag) in [(phone, ''), (small, '_nho')]) {
      await show(t, s, const HomeScreen(), size);
      await shoot(t, 'home$tag');
      expect(find.text('Ghép ảnh'), findsNothing);
      expect(find.byTooltip('Quay video'), findsNothing);
      await t.tap(find.text('Video'));
      await shoot(t, 'home_video$tag');
      await t.tap(find.text('Chỉnh ảnh'));
      await t.pump();
    }
    await t.pumpWidget(const SizedBox());
    await show(t, s, const HomeScreen(), phone, dark: true);
    s.copySettings();
    s.takeMessage();
    await shoot(t, 'home_toi');
    await t.scrollUntilVisible(find.text('Chọn'), 80);
    await t.tap(find.text('Chọn'));
    await t.pump();
    s.selectAll();
    await shoot(t, 'home_chon');
    await close(t, s);
  });

  for (final (size, tag) in [(phone, ''), (small, '_nho')]) {
    testWidgets('chỉnh ảnh trên điện thoại ${size.width.round()}: mọi nhóm, mọi công cụ', (t) async {
      final s = await state(t);
      s.setValue('basic', 'contrast', 12, record: true);
      await show(t, s, const MobileEditor(), size);
      for (final g in mobileTabs) {
        s.setGroup(g);
        await shoot(t, 'sua_${g.name}$tag');
      }
      for (final tool in tools) {
        s.openMobileTool(tool);
        await shoot(t, 'cc_${tool.id}$tag');
        s.closeMobileTool();
        await t.pump();
      }
      await close(t, s);
    });
  }

  testWidgets('tab LUT: chọn, chỉnh độ đậm, LUT của tôi, lưu, xóa', (t) async {
    final s = await state(t);
    s.setValue('basic', 'contrast', 12, record: true);
    await show(t, s, const MobileEditor(), phone);
    s.setGroup(ToolGroup.preset);
    await shoot(t, 'lut_dau');
    expect(find.text('LUT'), findsOneWidget);
    await t.tap(find.text('Bom tấn'));
    await waitFor(t, () => s.photo!.extras.lut != null && !s.busy);
    await t.pump(const Duration(milliseconds: 100));
    expect(s.photo!.params['basic.contrast'], 12);
    final old = Map.of(s.photo!.params);
    await t.drag(find.descendant(of: find.bySemanticsLabel('Độ đậm LUT'), matching: find.byType(Slider)), const Offset(-60, 0));
    await t.pump();
    expect(s.photo!.params['preset.amount'], isNot(old['preset.amount']));
    await shoot(t, 'lut_chon');
    // Nhập một tệp .cube: nằm ở Của tôi, đang được dùng.
    await t.runAsync(() => s.importPresets([('Trưa hè.cube', Uint8List.fromList('LUT_3D_SIZE 2\n${List.generate(8, (i) => '${(i & 1) * .95} ${(i >> 1 & 1) * .85} ${(i >> 2) * .7}').join('\n')}'.codeUnits))]));
    await t.tap(find.text('Của tôi'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await waitFor(t, () => s.presetPreviews.length >= s.presets.length);
    await shoot(t, 'lut_nhap');
    expect(find.byTooltip('Xóa LUT này'), findsOneWidget);
    // Lưu màu đang chỉnh thành LUT mới.
    await t.tap(find.byTooltip('Lưu thành LUT'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('Lưu màu đang chỉnh vào Của tôi'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Lưu')));
    await waitFor(t, () => s.presets.where((p) => p.mine).length == 2);
    expect(s.presets.last.extras.lut!.size, 33);
    // Xóa LUT đang dùng: ảnh giữ nguyên màu.
    await t.tap(find.byTooltip('Xóa LUT này'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('Xóa'));
    await waitFor(t, () => s.presets.where((p) => p.mine).length == 1);
    expect(s.photo!.extras.lut, isNotNull);
    await t.pump(const Duration(milliseconds: 400));
    for (final g in ['Chân dung', 'Film']) {
      await t.tap(find.text(g));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await shoot(t, 'lut_$g');
    }
    // Tìm LUT: gõ không dấu, có bàn phím che nửa dưới, bấm là dùng ngay.
    await t.tap(find.byTooltip('Tìm LUT'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await shoot(t, 'lut_tim');
    await t.enterText(find.byType(TextField), 'teal');
    t.view.viewInsets = FakeViewPadding(bottom: 336 * t.view.devicePixelRatio);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.descendant(of: find.byType(GridView), matching: find.text('Cam lam')), findsOneWidget);
    expect(find.descendant(of: find.byType(GridView), matching: find.text('Sữa')), findsNothing);
    await shoot(t, 'lut_tim_go');
    await t.enterText(find.byType(TextField), 'khong co dau');
    await t.pump();
    expect(find.textContaining('Không có LUT nào'), findsOneWidget);
    await shoot(t, 'lut_tim_trong');
    await t.enterText(find.byType(TextField), 'pho den');
    await t.pump();
    await t.tap(find.descendant(of: find.byType(GridView), matching: find.text('Phố đèn')));
    t.view.resetViewInsets();
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    await waitFor(t, () => !s.busy);
    expect(filters[s.filterIndex].name, 'Phố đèn');
    expect(find.byType(GridView), findsNothing);
    await shoot(t, 'lut_tim_xong');
    // Tệp LUT ghi ở nền: xen kẽ giờ thật, giờ giả tới khi xong.
    for (var i = 0; i < 40; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 10));
    }
    expect(File('${dir.path}/SERENE/presets.json').existsSync() || dir.listSync(recursive: true).any((f) => f.path.endsWith('presets.json')), isTrue);
    await close(t, s);
  });

  testWidgets('mở mọi công cụ vẫn thấy trọn ảnh, chuyển cỡ êm, bảng kín tới đáy', (t) async {
    final s = await state(t);
    await show(t, s, const MobileEditor(), phone);
    await shoot(t, 'yen_dau');
    Rect photo() => t.getRect(find.descendant(of: find.byType(PhotoStage), matching: find.byType(RgbaImageView)).first);
    final at = photo();
    expect(at.width, greaterThan(300));
    Rect panel() => t.getRect(find.byType(MeasureHeight));
    var still = 0;
    for (final tool in tools) {
      s.openMobileTool(tool);
      // Từng khung hình: ảnh không được nhảy cỡ đột ngột.
      var last = photo().height;
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 16));
        final h = photo().height;
        expect((h - last).abs(), lessThan(at.height * .09), reason: '${tool.id} khung $i');
        last = h;
      }
      await shoot(t, 'yen_${tool.id}');
      expect(photo().bottom, lessThanOrEqualTo(panel().top + .5), reason: '${tool.id}: bảng không che ảnh');
      if ((photo().height - at.height).abs() < .6 && (photo().top - at.top).abs() < .6) still++;
      s.closeMobileTool();
      for (var i = 0; i < 50; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(photo().height, closeTo(at.height, .6), reason: '${tool.id}: đóng thì ảnh về cỡ cũ');
    }
    // ignore: avoid_print
    print('đứng yên $still / ${tools.length} công cụ');
    // Phóng to: ảnh trôi dưới bảng, phần sát đáy vẫn là bảng chứ không phải ảnh.
    final v = t.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    v.transformationController!.value = Matrix4.identity()
      ..translateByDouble(-300, -500, 0, 1)
      ..scaleByDouble(3, 3, 1, 1);
    await shoot(t, 'yen_phong_to');
    await close(t, s);
  });

  testWidgets('giữ nút so sánh lâu, tay xê dịch vẫn thấy ảnh gốc', (t) async {
    final s = await state(t);
    s.setValue('basic', 'exposure', 1.5, record: true);
    await show(t, s, const MobileEditor(), phone);
    await shoot(t, 'sosanh_truoc');
    final g = await t.startGesture(t.getCenter(find.byType(CompareButton)));
    await t.pump();
    expect(s.showOriginal, isTrue);
    for (var i = 0; i < 12; i++) {
      await g.moveBy(Offset(i.isEven ? 9 : -4, i.isEven ? -6 : 3));
      await t.pump(const Duration(milliseconds: 250));
      expect(s.showOriginal, isTrue, reason: 'giữ được ${i * 250} ms');
    }
    await shoot(t, 'sosanh_giu');
    expect(s.showOriginal, isTrue);
    await g.up();
    await t.pump();
    expect(s.showOriginal, isFalse);

    // Giữ thẳng trên ảnh cũng vậy.
    final p = await t.startGesture(t.getCenter(find.byType(PhotoStage)) - const Offset(0, 120));
    await t.pump(const Duration(milliseconds: 700));
    expect(s.showOriginal, isTrue);
    for (var i = 0; i < 6; i++) {
      await p.moveBy(const Offset(7, 5));
      await t.pump(const Duration(milliseconds: 300));
      expect(s.showOriginal, isTrue);
    }
    await p.up();
    await t.pump();
    expect(s.showOriginal, isFalse);
    await close(t, s);
  });

  testWidgets('đổi công cụ: bảng cao thấp êm, hàng nút dưới đứng yên, ảnh đi cùng nhịp', (t) async {
    final s = await state(t, n: 1);
    await show(t, s, const MobileEditor(), phone);
    await shoot(t, 'nhip_dau');
    Rect card() => t.getRect(find.byType(AnimatedSize).first);
    for (final id in ['curve', 'crop', 'makeup']) {
      for (final open in [true, false]) {
        open ? s.openMobileTool(toolById(id)) : s.closeMobileTool();
        var last = card().top, most = 0.0;
        for (var i = 0; i < 30; i++) {
          await t.pump(const Duration(milliseconds: 16));
          most = math.max(most, (card().top - last).abs());
          last = card().top;
          expect(card().bottom, closeTo(844, .5));
          if (i == 1 && open) expect(t.getRect(find.byTooltip('Xong')).bottom, greaterThan(780), reason: '$id: nút Xong có mặt đúng chỗ ngay từ đầu');
        }
        expect(most, lessThan(48), reason: '$id: không nhảy nấc');
        final still = card().top;
        await t.pump(const Duration(milliseconds: 100));
        expect(card().top, still);
      }
    }
    await close(t, s);
  });

  testWidgets('chấm điểm xám: hiện vùng app nhận ra, chạm để cân', (t) async {
    final s = await state(t, n: 1);
    await show(t, s, const MobileEditor(), phone);
    s.openMobileTool(toolById('norm'));
    await t.pump(const Duration(milliseconds: 300));
    await t.runAsync(() => s.startGrayPick());
    await shoot(t, 'xam_hien');
    expect(s.gray, isNotNull);
    await t.tapAt(t.getCenter(find.byType(PhotoStage)) - const Offset(0, 160));
    await shoot(t, 'xam_cham');
    expect(s.grayAt, isNotNull);
    expect(s.photo!.params['norm.temp'], isNot(0));
    final g = await t.startGesture(t.getCenter(find.byType(PhotoStage)) - const Offset(0, 40));
    await g.moveBy(const Offset(30, 30));
    await t.pump();
    await shoot(t, 'xam_lup');
    await g.up();
    await t.tap(find.text('Xong'));
    await t.pump();
    expect(s.grayPicking, isFalse);
    await close(t, s);
  });

  testWidgets('bảng Tẩy và Whale: bôi thấy ngay, bỏ từng vùng, dời khung, câu lệnh, hỏi trước khi gửi', (t) async {
    final s = await state(t);
    addTearDown(() => WhaleCloud.fake = null);
    var sent = 0;
    WhaleCloud.fake = (path, b) async {
      sent++;
      final im = img.fill(img.Image(width: b['width'] as int, height: b['height'] as int), color: img.ColorRgb8(90, 140, 190));
      return (200, jsonEncode({'image': base64Encode(img.encodePng(im))}));
    };
    for (final (size, tag) in [(phone, ''), (small, '_nho')]) {
      await show(t, s, const MobileEditor(), size);
      s.setGroup(ToolGroup.erase);
      await shoot(t, 'tay_nhom$tag');
      await t.tap(find.text('Tẩy vật'));
      await shoot(t, 'tay_thuong$tag');
      s.setMode('erase', 1);
      await t.pump();
      final photo = find.byType(PhotoStage), mid = t.getCenter(find.byType(MaskLayer));
      // Đang bôi, chưa thả tay: màu phải hiện ngay dưới ngón tay.
      final before = await pixelAt(t, mid);
      final g = await t.startGesture(mid - const Offset(40, 0));
      for (var i = 0; i < 8; i++) {
        await g.moveBy(const Offset(10, 0));
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(colorGap(before, await pixelAt(t, mid)), greaterThan(40), reason: 'bôi tới đâu hiện tới đó');
      expect(s.hasSelection, isFalse);
      await g.up();
      await t.pump();
      expect(colorGap(before, await pixelAt(t, mid)), greaterThan(40), reason: 'thả tay ra vẫn còn, không chớp');
      expect(s.hasSelection, isTrue);
      expect(photo, findsOneWidget);
      await t.tap(find.text('AI'));
      await shoot(t, 'tay_ai$tag');
      expect(s.cloudErase, isTrue);
      s.setCloudErase(false);
      s.setMode('erase', 0);
      s.closeMobileTool();
      await t.pump(const Duration(milliseconds: 400));

      await t.tap(find.text('Whale'));
      await shoot(t, 'whale_nhom$tag');
      expect(s.activeTool, 'whale', reason: 'vào thẳng công cụ');
      // Một bước: đủ cách chọn, dòng lệnh và vẫn còn hàng nhóm để đi chỗ khác.
      expect(find.text('Vuốt'), findsOneWidget);
      expect(find.text('Sửa vùng'), findsNothing);
      expect(find.byTooltip('Xong'), findsNothing);
      await t.tap(find.text('LUT'));
      await t.pump(const Duration(milliseconds: 400));
      expect((s.activeTool, s.maskTool(desktop: false)), (null, null));
      await t.tap(find.text('Whale'));
      await t.pump(const Duration(milliseconds: 400));
      expect(s.maskTool(desktop: false), 'whale');
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      final at = t.getRect(find.byType(MaskLayer)), o = at.topLeft + Offset(at.width * .2, at.height * .2);
      // Hai khung, dời khung sau, bỏ khung đầu bằng nút x ở góc.
      await t.dragFrom(o, const Offset(80, 70));
      await t.dragFrom(o + const Offset(10, 120), const Offset(110, 100));
      await t.pump();
      expect(s.maskParts.length, 2);
      final second = s.maskParts.last, was = second.rect!;
      await t.dragFrom(o + const Offset(60, 170), const Offset(30, 10));
      await t.pump();
      expect(second.rect!.left, greaterThan(was.left));
      expect(second.rect!.width, closeTo(was.width, 1e-6));
      await shoot(t, 'whale_khung$tag');
      // Vùng nào cũng luôn có nút x riêng; chạm vào vùng thì không có gì xảy ra.
      Offset cross(MaskPart p) => MaskPart.crosses(s.maskParts, at.size, 13)[p]!;
      await t.tapAt(o + const Offset(40, 35));
      await t.pump();
      expect(s.maskParts.length, 2);
      // Kéo góc để đổi cỡ.
      final big = second.rect!;
      await t.dragFrom(at.topLeft + Offset(big.right * at.width - 3, big.bottom * at.height - 3), const Offset(24, 20));
      await t.pump();
      expect(second.rect!.width, greaterThan(big.width));
      expect(second.rect!.left, closeTo(big.left, 1e-6));
      final x0 = cross(s.maskParts.first), r0 = s.maskParts.first.rect!;
      expect(Rect.fromLTRB(r0.left * at.width, r0.top * at.height, r0.right * at.width, r0.bottom * at.height).contains(x0), isFalse, reason: 'nút x nằm ngoài vùng chọn');
      await t.tapAt(at.topLeft + x0);
      await t.pump();
      expect(s.maskParts, [second]);
      // Vuốt hai nét, nút x ở điểm cuối bỏ riêng nét đó.
      await t.tap(find.text('Vuốt'));
      await t.pump();
      await t.dragFrom(o, const Offset(120, 20));
      await t.dragFrom(o + const Offset(0, 60), const Offset(60, 10));
      await t.pump();
      expect(s.maskParts.length, 3);
      await shoot(t, 'whale_vuot$tag');
      expect(MaskPart.crosses(s.maskParts, at.size, 13).length, 3);
      await t.tapAt(o + const Offset(60, 10));
      await t.pump();
      expect(s.maskParts.length, 3, reason: 'chạm vào nét cũ thì không thêm chấm mới');
      await t.tapAt(at.topLeft + cross(s.maskParts[1]));
      await t.pump();
      expect(s.maskParts.length, 2);
      expect(s.maskParts.first, second);
      await t.tap(find.text('Tẩy').first);
      await t.pump();
      expect(s.modeFor('whale'), 2);
      s.setMode('whale', 0);
      await t.tap(find.byType(TextField));
      t.view.viewInsets = FakeViewPadding(bottom: (tag.isEmpty ? 300 : 230) * 2);
      await t.enterText(find.byType(TextField), 'Đổi áo thành màu đỏ');
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Vuốt'), findsNothing, reason: 'đang gõ thì chỉ còn dòng nhập');
      expect(t.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus, isTrue, reason: 'bàn phím không bị đóng');
      await shoot(t, 'whale_mota$tag');
      t.view.viewInsets = FakeViewPadding.zero;
      for (var i = 0; i < 30; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      if (tag.isEmpty) {
        await t.tap(find.bySemanticsLabel('Gửi câu lệnh'));
        await waitFor(t, () => find.text('Đồng ý').evaluate().isNotEmpty);
        await shoot(t, 'whale_hoi');
        expect(sent, 0, reason: 'chưa đồng ý thì chưa gửi gì');
        await t.tap(find.text('Đồng ý'));
        await waitFor(t, () => s.photo!.extras.patches.isNotEmpty && !s.busy);
        expect(sent, 1);
        await shoot(t, 'whale_xong');
        expect(find.byTooltip('Vẽ lại kiểu khác'), findsOneWidget);
      }
      s.closeMobileTool();
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpWidget(const SizedBox());
    }
    await show(t, s, const DesktopEditor(), pc);
    final tools = find.byType(Scrollable).last;
    s.toggleOpen('whale');
    await t.scrollUntilVisible(find.text('Nhập câu lệnh'), 120, scrollable: tools);
    await shoot(t, 'whale_pc');
    s.toggleOpen('erase');
    await t.pump();
    await t.scrollUntilVisible(find.text('AI'), -80, scrollable: tools);
    await shoot(t, 'tay_pc');
    await close(t, s);
  });

  testWidgets('kéo khung cắt và bảng Lưu', (t) async {
    final s = await state(t);
    await show(t, s, const MobileEditor(), phone);
    s.openMobileTool(toolById('crop'));
    await shoot(t, 'cat_truoc');
    final c = find.bySemanticsLabel(RegExp('Khung cắt'));
    final r = t.getRect(c);
    await t.dragFrom(r.topLeft + const Offset(22, 22), const Offset(70, 90));
    await shoot(t, 'cat_sau');
    final n = s.cropNow;
    expect(n.l, greaterThan(.1));
    expect(n.t, greaterThan(.1));
    expect((n.r, n.b), (1.0, 1.0));
    await t.tap(find.text('1:1'));
    await t.pump();
    final (fw, fh) = s.cropFrame;
    final q = s.cropNow;
    expect((q.r - q.l) * fw, closeTo((q.b - q.t) * fh, 1));
    s.closeMobileTool();
    await shoot(t, 'cat_xong');
    await t.tap(find.text('Lưu'));
    await shoot(t, 'luu');
    expect(find.text('Lưu cả 3 ảnh vào Ảnh'), findsOneWidget);
    await close(t, s);
  });

  testWidgets('máy tính và cài đặt', (t) async {
    final s = await state(t);
    await show(t, s, const DesktopEditor(), pc);
    await shoot(t, 'pc');
    s.toggleOpen('crop');
    await shoot(t, 'pc_cat');
    s.toggleOpen('preset');
    await t.pump();
    for (var i = 0; i < 50 && s.presetPreviews.length < s.presets.length; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump();
    }
    expect(s.presetPreviews.length, s.presets.length);
    await shoot(t, 'pc_preset');
    await show(t, s, const SettingsScreen(), phone);
    await shoot(t, 'caidat');
    await show(t, s, SettingsScreen(key: UniqueKey()), small, preset: 8);
    await shoot(t, 'caidat_nho');
    for (var i = trioPresetStart; i < themePresets.length; i++) {
      await show(t, s, HomeScreen(key: UniqueKey()), phone, preset: i, dark: i.isOdd);
      await t.tap(find.text('Video'));
      await shoot(t, 'mau_$i');
    }
    await close(t, s);
  });

  void quietPlayer(WidgetTester t) {
    final m = t.binding.defaultBinaryMessenger;
    for (final c in ['xyz.luan/audioplayers', 'xyz.luan/audioplayers.global']) {
      m.setMockMethodCallHandler(MethodChannel(c), (_) async => null);
    }
    // Máy thử không có trình phát nhạc: bỏ qua riêng lỗi thiếu kênh sự kiện của nó.
    final report = FlutterError.onError!;
    FlutterError.onError = (d) => d.exception is MissingPluginException ? null : report(d);
    addTearDown(() => FlutterError.onError = report);
  }

  testWidgets('Daily tự thêm video quay bằng camera của máy', skip: !hasFFmpeg, (t) async {
    final report = FlutterError.onError!;
    quietPlayer(t);
    final s = await state(t, n: 1);
    late FakeRoll lib;
    await t.runAsync(() async {
      useLocalFFmpeg(dir);
      lib = FakeRoll(dir, await sampleClip(dir, 'goc.mp4'));
    });
    final now = DateTime.now(), day = DateTime(now.year, now.month, now.day);
    for (var i = 0; i < 3; i++) {
      lib.add('v$i', day.add(Duration(minutes: 1 + i)));
    }
    lib
      ..now = RollAccess.unknown
      ..answer = RollAccess.blocked;
    final was = RollSync.instance;
    addTearDown(() => RollSync.instance = was);
    RollSync.instance = RollSync(roll: lib);
    await show(t, s, HomeScreen(key: UniqueKey()), small);
    await t.pump(const Duration(milliseconds: 300));
    expect(lib.asks, 0);
    // Tới Daily mới hỏi quyền. Từ chối thì còn một nút, bấm là tới Cài đặt.
    await t.tap(find.text('Video'));
    await waitFor(t, () => t.any(find.text('Cho phép')));
    expect(lib.asks, 1);
    await shoot(t, 'daily_quyen_nho');
    await t.tap(find.text('Cho phép'));
    await waitFor(t, () => lib.opened == 1);
    // Cho phép xong quay lại app: tự thêm, không bấm gì.
    lib.now = RollAccess.all;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await waitFor(t, () => t.any(find.textContaining('Đang thêm video')));
    expect(find.text('Cho phép'), findsNothing);
    await waitFor(t, () => !RollSync.instance.busy && t.any(find.text(dmy(now))));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Đã thêm 3 video vào Daily.'), findsOneWidget);
    await shoot(t, 'daily_xong_nho');
    // Mở ngày hôm nay: đủ ba cảnh, theo giờ quay.
    await t.tap(find.text(dmy(now)));
    await waitFor(t, () => t.any(find.byType(VideoTimeline)));
    final v = Provider.of<VideoState>(t.element(find.byType(VideoTimeline)), listen: false);
    await waitFor(t, () => v.items.length == 3 && !v.preparing);
    expect([for (final m in v.items) m.shotAt!.minute], [1, 2, 3]);
    // Đang ở màn chỉnh mà quay thêm: chưa đụng tới dự án đang mở, về trang chủ mới thêm.
    lib.add('v9', day.add(const Duration(minutes: 9)));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(milliseconds: 300));
    expect(v.items.length, 3);
    await t.tap(find.byTooltip('Quay lại'));
    await waitFor(t, () => t.any(find.text('Đã thêm 1 video vào Daily.')));
    await t.pumpWidget(const SizedBox());
    await show(t, s, SettingsScreen(key: UniqueKey()), phone);
    await t.scrollUntilVisible(find.text('Tự thêm video quay trong ngày'), 120, scrollable: find.byType(Scrollable).first);
    await shoot(t, 'daily_caidat');
    await t.tap(find.byType(Switch));
    await t.pump(const Duration(milliseconds: 300));
    expect(RollSync.instance.on, isFalse);
    await close(t, s);
    FlutterError.onError = report;
  });

  testWidgets('quay video: nhiều đoạn, xóa đoạn cuối, vào thẳng timeline', skip: !hasFFmpeg, (t) async {
    final report = FlutterError.onError!;
    quietPlayer(t);
    final s = await state(t);
    final cam = FakeCapture(dir);
    newCapture = () => cam;
    addTearDown(() => newCapture = CameraCapture.new);
    final tilt = StreamController<int>.broadcast();
    final wasTurns = deviceTurns;
    deviceTurns = () => tilt.stream;
    addTearDown(() => deviceTurns = wasTurns);
    await t.runAsync(() async {
      useLocalFFmpeg(dir);
      await sampleClip(dir, 'goc.mp4');
    });
    for (final (size, tag) in [(small, '_nho'), (phone, '')]) {
      await show(t, s, Builder(key: UniqueKey(), builder: (c) => Center(child: IconButton(tooltip: 'Quay video', onPressed: () => recordVideo(c), icon: const SizedBox(width: 60, height: 60)))), size);
      await t.tap(find.byTooltip('Quay video'));
      await t.pump();
      await waitFor(t, () => t.any(find.byTooltip('Lưới')));
      await shoot(t, 'quay$tag');
      // Xoay máy: bố cục đứng yên, chỉ các nút xoay tại chỗ.
      final spots = [for (final k in ['Đóng', 'Lưới', 'Đổi camera']) t.getCenter(find.byTooltip(k))];
      for (final (q, turns) in const [(1, .25), (0, .0), (3, -.25), (2, -.5), (1, -.75), (0, -1.0)]) {
        tilt.add(q);
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        expect(t.widget<AnimatedRotation>(find.descendant(of: find.byTooltip('Lưới'), matching: find.byType(AnimatedRotation))).turns, turns);
        expect([for (final k in ['Đóng', 'Lưới', 'Đổi camera']) t.getCenter(find.byTooltip(k))], spots);
        if (turns == .25) await shoot(t, 'quay_ngang$tag');
      }
      if (tag != '') {
        // Đổi ống kính: tele, rồi về ống kính chính.
        await t.tap(find.byKey(const ValueKey('zoom3.0')));
        // Lướt liền mạch: nhiều mức ở giữa, không bước nào nhảy quá 25%, camera không phải mở lại.
        cam.path.clear();
        for (var i = 0; i < 60; i++) {
          await t.pump(const Duration(milliseconds: 16));
          expect(t.any(find.byTooltip('Lưới')), isTrue);
        }
        expect((cam.at, t.any(find.text('3x'))), (3.0, true));
        expect(cam.path.length, greaterThan(12));
        for (var i = 1; i < cam.path.length; i++) {
          expect(cam.path[i] / cam.path[i - 1], inInclusiveRange(1, 1.25));
        }
        await t.tap(find.byKey(const ValueKey('zoom2.0')));
        await waitFor(t, () => cam.at == 2 && t.any(find.text('2x')));
        // Kéo hàng tiêu cự: thành thước zoom, kéo sang trái là phóng xa.
        final pull = await t.startGesture(t.getCenter(find.byKey(const ValueKey('zoom1.0'))));
        for (var i = 0; i < 12; i++) {
          await pull.moveBy(const Offset(-10, 0));
          await t.pump(const Duration(milliseconds: 16));
        }
        await t.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('dial')), findsOneWidget);
        expect(cam.at, inInclusiveRange(3.5, 6));
        await shoot(t, 'quay_thuoc');
        await pull.up();
        await t.pump(const Duration(seconds: 1));
        await t.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('dial')), findsNothing);
        // Chụm hai ngón trên khung ngắm.
        final mid = t.getCenter(find.byTooltip('Lưới')).translate(-120, 120);
        final a = await t.startGesture(mid.translate(-60, 0)), b = await t.startGesture(mid.translate(60, 0));
        for (var i = 0; i < 10; i++) {
          await a.moveBy(const Offset(4, 0));
          await b.moveBy(const Offset(-4, 0));
          await t.pump(const Duration(milliseconds: 16));
        }
        await a.up();
        await b.up();
        await t.pump(const Duration(milliseconds: 300));
        expect(cam.at, lessThan(3));
        await t.tap(find.byTooltip('Đóng'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        await t.pumpWidget(const SizedBox());
      }
    }
    final button = find.bySemanticsLabel(RegExp('Quay\$|Dừng quay'));

    // Chạm để quay, chạm lần nữa để dừng.
    Future<void> take(int n) async {
      await t.tap(button);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
      await t.pump(const Duration(milliseconds: 100));
      expect(cam.rolling, isTrue);
      await shoot(t, 'quay_dang');
      await t.tap(button);
      // Dừng là xong: đoạn tự nằm trong daily hôm nay, vẫn ở màn quay, không phải bấm gì.
      await waitFor(t, () => !cam.rolling && (n == 1 || t.any(find.descendant(of: find.byTooltip('Mở timeline'), matching: find.text('$n')))) && t.widgetList<RawImage>(find.descendant(of: find.byTooltip('Mở timeline'), matching: find.byType(RawImage))).isNotEmpty && !t.any(find.byType(CircularProgressIndicator)));
      final all = (await t.runAsync(VideoProjects.list))!;
      expect((all.single.count, all.single.daily != null, all.single.cover != null), (n, true, true));
    }

    await take(1);
    await take(2);
    await waitFor(t, () => t.any(find.byTooltip('Khớp cảnh')));
    await shoot(t, 'quay_xong');
    expect(cam.files.length, 2);
    await t.tap(find.byTooltip('Xóa đoạn'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('Xóa'));
    await t.pump();
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 40));
    }
    expect((await t.runAsync(VideoProjects.list))!.single.count, 1);
    await t.tap(find.byTooltip('Mở timeline'));
    await waitFor(t, () => t.any(find.byType(VideoTimeline)));
    await waitFor(t, () => t.any(find.textContaining('tự lưu')));
    final v = Provider.of<VideoState>(t.element(find.byType(VideoTimeline)), listen: false);
    expect(v.items.length, 1);
    expect(v.items.single.shotAt, isNotNull);
    expect(v.duration, closeTo(6, .1));
    for (final f in cam.files) {
      expect(File(f).existsSync(), isFalse, reason: 'chuyển hẳn vào dự án, không để hai bản');
    }
    await shoot(t, 'quay_timeline');
    // Vào daily của hôm nay, đặt được tên.
    final now = DateTime.now();
    expect(find.text('Daily ${dmy(now)}'), findsOneWidget);
    v.rename('Đi biển');
    final first = v.id;
    // Đóng màn: dự án tự ghi lần cuối.
    await t.pumpWidget(const SizedBox());
    for (var i = 0; i < 40; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 50));
    }

    // Quay thêm trong ngày: nối vào đúng daily đó, tên giữ nguyên.
    await t.runAsync(() async {
      VideoProjects.reset(); // hàng đợi mới phải thuộc giờ thật
      final clip = File('${dir.path}/goc.mp4').copySync('${dir.path}/them.mp4');
      final id = await VideoProjects.dailyOf(now);
      expect(id, first);
      expect(await VideoProjects.dailyOf(now.add(const Duration(days: 1))), isNull);
      expect(await VideoProjects.dailyOf(now, more: 60), isNull, reason: 'đầy thì sang daily khác');
      final more = (await saveTake(clip.path, now))!;
      expect((more.id, more.index), (first, 1));
      more.last?.dispose();
      final w = VideoState();
      await w.open(first!, at: more.index);
      expect(w.items.length, 2);
      expect(w.label, 'Đi biển');
      expect(w.arrived, w.items.last);
      await w.save();
      w.dispose();
      final info = (await VideoProjects.list()).single;
      expect((info.daily, info.named, info.count), (DateTime(now.year, now.month, now.day), true, 2));
    });
    VideoProjects.reset();
    await show(t, s, HomeScreen(key: UniqueKey()), phone);
    await t.tap(find.text('Video'));
    await waitFor(t, () => t.any(find.text('Đi biển')));
    expect(find.text(dmy(now)), findsOneWidget);
    await shoot(t, 'home_daily');
    await t.tap(find.textContaining('Đang chỉnh'));
    await t.pump(const Duration(milliseconds: 400));
    await shoot(t, 'home_dangchinh');
    expect(find.text('Tạo video mới'), findsOneWidget);

    // Có cuộc gọi giữa lúc quay: giữ đoạn đang quay, trả camera, quay lại thì mở lại.
    await t.pumpWidget(const SizedBox());
    await show(t, s, RecordScreen(key: UniqueKey()), phone);
    await waitFor(t, () => t.any(find.byTooltip('Lưới')) && cam.isOpen);
    await t.tap(button);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await t.pump(const Duration(milliseconds: 100));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await waitFor(t, () => !cam.isOpen && !cam.rolling);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await waitFor(t, () => cam.isOpen && t.widgetList<RawImage>(find.descendant(of: find.byTooltip('Mở timeline'), matching: find.byType(RawImage))).isNotEmpty);

    // Bị từ chối camera: nói rõ lý do, có lối đi khác.
    await t.pumpWidget(const SizedBox());
    cam.problem = 'Whale Photo chưa được phép dùng camera.';
    await show(t, s, RecordScreen(key: UniqueKey()), phone);
    await waitFor(t, () => t.any(find.text('Chọn clip có sẵn')));
    await shoot(t, 'quay_loi');
    await close(t, s);
    FlutterError.onError = report;
  });

  testWidgets('màn làm video: các thẻ, đủ cỡ máy', (t) async {
    final report = FlutterError.onError!;
    quietPlayer(t);
    final s = await state(t);
    for (final (size, tag) in [(phone, ''), (small, '_nho'), (pc, '_pc')]) {
      await show(t, s, VideoEditorScreen(key: UniqueKey(), paths: [for (final p in s.photos) p.path], templateId: 'cut'), size);
      await shoot(t, 'video$tag');
      // Chữ, hiệu ứng, nhạc nằm trong timeline nên không có ở thanh dưới; Mẫu đứng cuối.
      expect(find.text('Hiệu ứng'), findsNothing);
      expect(t.getCenter(find.text('Mẫu')).dx, greaterThan(t.getCenter(find.text('Tỉ lệ')).dx));
      for (final tab in ['Kiểu ghép', 'LUT', 'Tỉ lệ', 'Mẫu']) {
        await t.tap(find.text(tab).last);
        await t.pump(const Duration(milliseconds: 1300));
        // Ô xem trước LUT phải hiện hình thật.
        if (tab == 'LUT') await waitFor(t, () => t.widgetList(find.descendant(of: find.byType(LutPanel), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null))).length >= 3);
        await shoot(t, 'video_$tab$tag');
        // Từng nhóm kiểu ghép, nhóm mẫu đều mở được; bấm vào thì dùng ngay cho video.
        final groups = switch (tab) { 'Kiểu ghép' => [for (final g in LayoutGroup.values) g.label], 'Mẫu' => [for (final g in TemplateGroup.values) g.label], _ => const <String>[] };
        for (final g in groups) {
          await t.ensureVisible(find.text(g));
          await t.tap(find.text(g));
          await t.pump(const Duration(milliseconds: 900));
          expect(t.takeException(), isNull, reason: '$tab $g$tag');
          await shoot(t, 'video_${tab}_$g$tag');
        }
        if (tab == 'Kiểu ghép') {
          // Phần nền nằm dưới các kiểu ghép: chọn kiểu nền, màu nền, rồi hoàn tác.
          final v = Provider.of<VideoState>(t.element(find.byType(LiveStrip<SceneLayout>)), listen: false);
          v.setLayout(SceneLayout.grid);
          await t.pump(const Duration(milliseconds: 300));
          final list = find.descendant(of: find.byType(LayoutPanel), matching: find.byType(Scrollable)).first;
          await t.scrollUntilVisible(find.bySemanticsLabel('Màu khác'), 60, scrollable: list);
          await shoot(t, 'video_nen$tag');
          await t.scrollUntilVisible(find.byType(LiveStrip<VideoBackdrop>), -60, scrollable: list);
          await shoot(t, 'video_kieunen$tag');
          await t.dragUntilVisible(find.bySemanticsLabel('Chấm bi'), find.byType(LiveStrip<VideoBackdrop>), Offset(tag == '_pc' ? 0 : -60, 0));
          await t.pump(const Duration(milliseconds: 100));
          await t.tap(find.bySemanticsLabel('Chấm bi'));
          await t.pump(const Duration(milliseconds: 100));
          expect(v.style.backdrop, VideoBackdrop.dots);
          await t.scrollUntilVisible(find.bySemanticsLabel('Màu fde2e4'), 60, scrollable: list);
          await t.ensureVisible(find.bySemanticsLabel('Màu fde2e4'));
          await t.pump(const Duration(milliseconds: 100));
          await t.tap(find.bySemanticsLabel('Màu fde2e4'));
          await t.pump(const Duration(milliseconds: 100));
          expect(v.style.background, const Color(0xFFFDE2E4));
          await shoot(t, 'video_nen_chon$tag');
          v.undo();
          v.undo();
          expect((v.style.backdrop, v.style.background), (null, const Color(0xFF000000)));
          await t.pump(const Duration(milliseconds: 100));
        }
        if (tab == 'Mẫu') {
          final v = Provider.of<VideoState>(t.element(find.byType(LiveStrip<VideoTemplate>)), listen: false);
          final card = find.bySemanticsLabel(videoTemplates.firstWhere((x) => x.group == TemplateGroup.values.last).name);
          await t.tap(card.first);
          await t.pump(const Duration(milliseconds: 300));
          expect(v.template.group, TemplateGroup.values.last);
        }
        if (tag != '_pc') {
          await t.tap(find.byTooltip('Xong'));
          await t.pump(const Duration(milliseconds: 400));
          expect(find.byType(VideoTimeline), findsOneWidget);
        }
      }
      await t.tap(find.byTooltip('Thêm nhạc'));
      await shoot(t, 'video_Nhạc$tag');
      expect(find.text('Chọn video có nhạc'), findsOneWidget);
      if (tag == '_nho') {
        await t.tap(find.byTooltip('Xong'));
        await t.pump(const Duration(milliseconds: 400));
        await t.tap(find.byTooltip('Thêm chữ'));
        await shoot(t, 'video_Chữ$tag');
        await t.tap(find.text('Xong'));
        await shoot(t, 'video_chonchu$tag');
      }
    }
    await close(t, s);
    FlutterError.onError = report;
  });

  testWidgets('tab LUT của video: tìm, độ đậm, LUT của tôi, lưu rồi mở lại', (t) async {
    final report = FlutterError.onError!;
    quietPlayer(t);
    final s = await state(t);
    await t.runAsync(() => s.importPresets([('Trưa hè.cube', Uint8List.fromList('LUT_3D_SIZE 2\n${List.generate(8, (i) => '${(i & 1) * .95} ${(i >> 1 & 1) * .85} ${(i >> 2) * .7}').join('\n')}'.codeUnits))], apply: false));
    await show(t, s, VideoEditorScreen(key: UniqueKey(), paths: [s.photos[0].path, s.photos[1].path], templateId: 'cut'), small);
    await waitFor(t, () => t.any(find.textContaining('tự lưu')));
    final v = Provider.of<VideoState>(t.element(find.byType(VideoTimeline)), listen: false);
    await t.tap(find.text('LUT'));
    await t.pump(const Duration(milliseconds: 400));
    await waitFor(t, () => t.widgetList(find.descendant(of: find.byType(LutPanel), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null))).length >= 3);
    await t.tap(find.byTooltip('Tìm LUT'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(find.byType(TextField), 'hoang hon');
    await t.pump();
    await shoot(t, 'vlut_tim');
    await t.tap(find.descendant(of: find.byType(GridView), matching: find.text('Hoàng hôn')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    expect(filters[v.look.filter].name, 'Hoàng hôn');
    await waitFor(t, () => !v.preparing && v.items.every((m) => m.source.look == v.look));
    await shoot(t, 'vlut_chon');
    // Kéo độ đậm: thả tay mới áp.
    await t.drag(find.descendant(of: find.bySemanticsLabel('Độ đậm LUT'), matching: find.byType(Slider)), const Offset(-90, 0));
    await t.pump();
    expect(v.look.amount, inExclusiveRange(0, 1));
    final amount = v.look.amount;
    // LUT nhập từ ngoài dùng chung với phần chỉnh ảnh.
    await t.ensureVisible(find.text('Của tôi'));
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(find.text('Của tôi'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('Trưa hè'));
    await waitFor(t, () => v.look.own != null && !v.preparing);
    expect((v.look.name, v.look.amount), ('Trưa hè', amount));
    expect(find.byTooltip('Xóa LUT này'), findsOneWidget);
    await shoot(t, 'vlut_cuatoi');
    v.undo();
    expect(v.look.own, isNull);
    v.redo();
    expect(v.look.own, isNotNull);
    await waitFor(t, () => !v.preparing);
    await t.runAsync(() async {
      VideoProjects.reset();
      await v.save();
      VideoProjects.reset();
      final again = VideoState();
      await again.open(v.id!);
      expect(again.look.own!.sameAs(v.look.own!), isTrue);
      expect((again.look.name, again.look.amount, again.items.length), ('Trưa hè', amount, 2));
      expect(again.items.first.source.look, again.look);
      again.dispose();
    });
    await t.pump(const Duration(milliseconds: 400));
    await close(t, s);
    FlutterError.onError = report;
  });

  testWidgets('timeline: chọn, cắt mép, tách, đổi chỗ, lấy nhạc, mở lại từ danh sách', skip: !hasFFmpeg, (t) async {
    final report = FlutterError.onError!;
    quietPlayer(t);
    final s = await state(t);
    late String clip;
    await t.runAsync(() async {
      useLocalFFmpeg(dir);
      clip = await sampleClip(dir, 'quay.mp4');
    });
    final screen = GlobalKey();
    await show(t, s, VideoEditorScreen(key: screen, paths: [s.photos[0].path, clip, s.photos[1].path]), phone);
    await shoot(t, 'tl_mo');
    await waitFor(t, () => t.any(find.textContaining('tự lưu')));
    final v = Provider.of<VideoState>(t.element(find.byType(VideoTimeline)), listen: false);
    await t.runAsync(() async {
      await v.musicFrom(clip, 'Bài trong clip');
    });
    expect(v.music, isNotNull);
    await shoot(t, 'tl_nhac');
    final box = t.getRect(find.byType(VideoTimeline));
    final y = box.top + 50;

    // Vạch phát ở 0, nằm giữa màn: chạm ngay bên phải vạch là chạm cảnh đầu.
    await t.tapAt(Offset(box.center.dx + 20, y));
    await t.pump(const Duration(milliseconds: 400));
    expect(v.picked, v.items[0]);
    final len = v.secondsOf(v.items[0]);
    // Mép phải phải nằm trong tầm tay, không ở dưới các nút ghim.
    final play = t.widget<VideoTimeline>(find.byType(VideoTimeline)).time;
    play.value = len - 1.5;
    await t.pump();
    await t.dragFrom(Offset(box.center.dx + 1.5 * 56 + 6, y), const Offset(-40, 0));
    await t.pump();
    expect(v.items[0].length, isNotNull);
    expect(v.items[0].length!, lessThan(len));
    expect(play.value, closeTo(len - 1.5, .01), reason: 'kéo mép xong vạch phát vẫn ở chỗ cũ');
    await shoot(t, 'tl_catmep');
    await t.tap(find.byTooltip('Hoàn tác'));
    await t.pump();
    expect(v.items[0].length, isNull);

    // Kéo nền để tua rồi tách.
    await t.drag(find.byType(VideoTimeline), const Offset(300, 0));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    await t.drag(find.byType(VideoTimeline), const Offset(-60, 0));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    await t.tap(find.text('Tách'));
    await t.pump();
    expect(v.items.length, 4);
    await shoot(t, 'tl_tach');

    // Chạm dấu cộng giữa hai cảnh: bảng chuyển cảnh mở ra, chọn một kiểu.
    final time = t.widget<VideoTimeline>(find.byType(VideoTimeline)).time;
    v.pick(null);
    await t.pump();
    final cut = v.timeline.shots.last;
    time.value = cut.start - 1;
    await t.pump();
    await t.tapAt(Offset(box.center.dx + (cut.start - time.value) * 56, y));
    await t.pump(const Duration(milliseconds: 400));
    expect(v.cut, v.items[cut.items.first]);
    await t.pump(const Duration(milliseconds: 1300));
    await shoot(t, 'tl_chuyencanh');
    await t.tap(find.text('Mờ dần').first);
    await t.pump(const Duration(milliseconds: 600));
    expect(v.transitionInto(v.timeline.shots.last).$1, isNot(VideoTransition.cut));
    await t.pump(const Duration(seconds: 3));
    await t.tap(find.byTooltip('Xong'));
    await t.pump(const Duration(milliseconds: 400));
    expect(v.cut, isNull);

    // Thêm chữ daily ở vạch phát, gõ, kéo trên hình.
    await t.tap(find.byTooltip('Thêm chữ'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final card = find.bySemanticsLabel('Kiểu chữ Tiêu đề daily');
    await t.tap(card);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(find.byType(TextField), 'một ngày thảnh thơi');
    await shoot(t, 'tl_gochu');
    await t.tap(find.text('Xong'));
    await t.pump(const Duration(milliseconds: 400));
    expect(v.notes.single.text, 'một ngày thảnh thơi');
    expect(v.note, v.notes.single);
    await shoot(t, 'tl_chu');
    final note = v.notes.single, x0 = note.start;
    await t.dragFrom(Offset(box.center.dx + (note.start + .8 - time.value) * 56, box.top + 100), const Offset(-30, 0));
    await t.pump();
    expect(note.start, isNot(x0));
    // Kéo góc để phóng, xoay; kéo cạnh để đổi bề ngang; chạm dấu xóa.
    Offset grip(NoteGrip g) {
      final r = t.getRect(find.byKey(const ValueKey('hinh')));
      return r.topLeft + noteGrips(note, previewFrame(r.size, v.aspect.ratio), r.size)[g]!;
    }

    time.value = note.start + .5;
    await t.pump();
    final wide0 = noteSize(note, const Size(400, 711));
    await t.dragFrom(grip(NoteGrip.wide), const Offset(50, 0));
    await t.pump();
    expect(note.wide, isNotNull);
    expect(noteSize(note, const Size(400, 711)).height, greaterThan(wide0.height), reason: 'hẹp lại thì xuống hàng');
    final k0 = note.scale;
    await t.dragFrom(grip(NoteGrip.turn), const Offset(26, 60));
    await t.pump();
    expect(note.scale, greaterThan(k0 * 1.15));
    expect(note.angle, isNot(0));
    await shoot(t, 'tl_taynam');
    for (final page in ['Kiểu', 'Màu', 'Chuyển động']) {
      expect(t.getRect(find.text(page).first).right, lessThan(345), reason: 'thấy hết mục, không phải cuộn');
      await t.tap(find.text(page).first);
      await t.pump(const Duration(milliseconds: 1300));
      await shoot(t, 'tl_chu_$page');
      await t.tap(find.byTooltip('Xong'));
      await t.pump(const Duration(milliseconds: 400));
      // Bảng cũ mờ hết rồi mới bấm tiếp.
      await t.pump(const Duration(milliseconds: 400));
    }
    final had = v.notes.length;
    v.copyNote(note);
    time.value = v.note!.start + .1;
    await t.pump();
    final copy = v.note!, r = t.getRect(find.byKey(const ValueKey('hinh')));
    await t.tapAt(r.topLeft + noteGrips(copy, previewFrame(r.size, v.aspect.ratio), r.size)[NoteGrip.remove]!);
    await t.pump(const Duration(milliseconds: 400));
    expect(v.notes.length, had);
    v.pickNote(note);
    await t.pump();
    v.pickNote(null);
    time.value = .7;
    await t.pump();

    // Giữ cảnh rồi kéo sang phải để đổi chỗ.
    final first = v.items.first, at = v.shotOf(0)!;
    final x = box.center.dx + ((at.start + at.end) / 2 - time.value) * 56;
    final g = await t.startGesture(Offset(x, y));
    await t.pump(const Duration(milliseconds: 700));
    await g.moveBy(const Offset(200, 0));
    await t.pump();
    await shoot(t, 'tl_keo');
    await g.up();
    await t.pump();
    expect(v.items.first, isNot(first));

    v.pick(v.items.firstWhere((m) => m.isVideo));
    await t.pump();
    await t.ensureVisible(find.text('Chỉnh'));
    await t.pump();
    await t.tap(find.text('Chỉnh'));
    await shoot(t, 'tl_chinh');
    final trim = t.getRect(find.byType(RangeTrim));
    await t.dragFrom(trim.centerLeft + const Offset(10, 0), const Offset(90, 0));
    await t.pump();
    expect(v.picked!.start, greaterThan(.5));
    await shoot(t, 'tl_doan');
    await t.tap(find.byTooltip('Xong'));
    await t.pump(const Duration(milliseconds: 400));
    await shoot(t, 'tl_sau');
    for (final tool in ['Tốc độ', 'Hiệu ứng', 'Chuyển động', 'Tiếng']) {
      await t.ensureVisible(find.text(tool).first);
      await t.pump();
      await t.tap(find.text(tool).first);
      await t.pump(const Duration(milliseconds: 1300));
      await shoot(t, 'tl_$tool');
      await t.tap(find.byTooltip('Xong'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
    }
    await t.tap(find.byTooltip('Nhạc'));
    await shoot(t, 'tl_tabnhac');
    final n = v.items.length;
    await t.pumpWidget(const SizedBox());
    await waitFor(t, () => Directory('${dir.path}/SERENE/video_projects').listSync(recursive: true).any((f) => f.path.endsWith('cover.png')));

    for (final (size, tag) in [(phone, ''), (small, '_nho'), (pc, '_pc')]) {
      await show(t, s, HomeScreen(key: UniqueKey()), size);
      await t.tap(find.text('Video'));
      await t.pump(const Duration(milliseconds: 400));
      if (tag != '_pc') await t.tap(find.text('Đang chỉnh'));
      await waitFor(t, () => t.any(find.textContaining('$n cảnh')));
      await shoot(t, 'duan$tag');
    }
    await t.tap(find.textContaining('$n cảnh'));
    await waitFor(t, () => t.any(find.byType(VideoTimeline)));
    await waitFor(t, () => t.any(find.textContaining('tự lưu')));
    await shoot(t, 'molai_pc');
    await close(t, s);
    FlutterError.onError = report;
  });
}

/// Máy quay giả: mỗi lần quay là một bản chép của clip mẫu.
class FakeCapture implements Capture {
  FakeCapture(this.dir);
  final Directory dir;
  final files = <String>[];
  bool rolling = false, isOpen = false;
  String? problem;

  @override
  Future<void> open({required bool front}) async {
    if (problem case final p?) throw CaptureProblem(p);
    isOpen = true;
  }

  @override
  Widget preview() => const AspectRatio(aspectRatio: 9 / 16, child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF7FA6D8), Color(0xFFE2C9A4), Color(0xFF5B6B4A)]))));
  @override
  bool get canFlip => true;
  @override
  bool get hasTorch => true;
  @override
  bool get hasSound => true;
  @override
  List<double> get stops => const [.5, 1, 2, 3];
  double at = 1;
  final path = <double>[];
  @override
  (double, double) get zoomRange => (.5, 9);
  @override
  Future<bool> rampZoom(double z, Duration time) async => false;
  @override
  Future<void> setZoom(double z) async => path.add(at = z);
  @override
  Future<void> setTorch(bool on) async {}
  @override
  Future<void> focus(Offset point) async {}
  @override
  Future<void> start() async => rolling = true;
  @override
  Future<String> stop() async {
    rolling = false;
    final p = '${dir.path}/doan${files.length}.mp4';
    File('${dir.path}/goc.mp4').copySync(p);
    files.add(p);
    return p;
  }

  @override
  Future<void> close() async => isOpen = false;
}
