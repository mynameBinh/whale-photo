// Dựng từng màn hình ở cỡ máy thật: tràn khung hay lỗi vẽ đều làm bài này hỏng.
// Đặt WHALE_SHOTS=thư_mục để lưu ảnh chụp các màn hình ra xem.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:serene/model/tools.dart';
import 'package:serene/screens/desktop_editor.dart';
import 'package:serene/screens/home_screen.dart';
import 'package:serene/screens/mobile_editor.dart';
import 'package:serene/screens/settings_screen.dart';
import 'package:serene/screens/video_editor.dart';
import 'package:serene/state/editor_state.dart';
import 'package:serene/state/theme_controller.dart';
import 'package:serene/theme/serene_theme.dart';
import 'package:serene/video/video_state.dart';
import 'package:serene/widgets/common.dart';
import 'package:serene/widgets/photo_stage.dart';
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

  Future<void> show(WidgetTester t, EditorState s, Widget screen, Size size, {bool dark = false}) async {
    t.view.physicalSize = size * 2;
    t.view.devicePixelRatio = 2;
    // iPhone có tai thỏ và vạch dưới đáy.
    if (size.height > 800) t.view.viewPadding = t.view.padding = const FakeViewPadding(top: 47 * 2, bottom: 34 * 2);
    if (size.height <= 800) t.view.viewPadding = t.view.padding = FakeViewPadding.zero;
    addTearDown(t.view.reset);
    final th = ThemeController();
    await t.pumpWidget(RepaintBoundary(
      key: key,
      child: MultiProvider(
        providers: [ChangeNotifierProvider.value(value: th), ChangeNotifierProvider.value(value: s)],
        child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildSereneTheme(dark: dark, preset: th.preset), home: screen),
      ),
    ));
  }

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
    for (var i = 0; i < 400 && !ok(); i++) {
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

  testWidgets('màn làm video: các thẻ, đủ cỡ máy', (t) async {
    final report = FlutterError.onError!;
    quietPlayer(t);
    final s = await state(t);
    for (final (size, tag) in [(phone, ''), (small, '_nho')]) {
      await show(t, s, VideoEditorScreen(key: UniqueKey(), paths: [for (final p in s.photos) p.path], templateId: 'cut'), size);
      await shoot(t, 'video$tag');
      for (final tab in ['Nhạc', 'Chữ', 'Kiểu ghép', 'Mẫu', 'Timeline']) {
        await t.tap(find.text(tab).last);
        await shoot(t, 'video_$tab$tag');
      }
    }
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
    await t.dragFrom(Offset(box.center.dx + len * 56 + 6, y), const Offset(-40, 0));
    await t.pump();
    expect(v.items[0].length, isNotNull);
    expect(v.items[0].length!, lessThan(len));
    await t.tap(find.text('Hoàn tác'));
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

    // Giữ cảnh rồi kéo sang phải để đổi chỗ.
    final first = v.items.first, at = v.shotOf(0)!;
    final time = t.widget<VideoTimeline>(find.byType(VideoTimeline)).time;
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
    await t.tap(find.text('Chỉnh'));
    await shoot(t, 'tl_chinh');
    final trim = t.getRect(find.byType(RangeTrim));
    await t.dragFrom(trim.centerLeft + const Offset(10, 0), const Offset(90, 0));
    await t.pump();
    expect(v.picked!.start, greaterThan(.5));
    await shoot(t, 'tl_doan');
    await t.tap(find.text('Xong'));
    await shoot(t, 'tl_sau');
    await t.tap(find.text('Nhạc').last);
    await shoot(t, 'tl_tabnhac');
    final n = v.items.length;
    await t.pumpWidget(const SizedBox());
    await waitFor(t, () => Directory('${dir.path}/SERENE/video_projects').listSync(recursive: true).any((f) => f.path.endsWith('cover.png')));

    for (final (size, tag) in [(phone, ''), (small, '_nho'), (pc, '_pc')]) {
      await show(t, s, HomeScreen(key: UniqueKey()), size);
      await t.tap(find.text('Video'));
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
