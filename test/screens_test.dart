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
import 'package:serene/screens/record_screen.dart';
import 'package:serene/screens/settings_screen.dart';
import 'package:serene/screens/video_editor.dart';
import 'package:serene/state/editor_state.dart';
import 'package:serene/state/theme_controller.dart';
import 'package:serene/theme/serene_theme.dart';
import 'package:serene/theme/tokens.dart';
import 'package:serene/video/capture.dart';
import 'package:serene/video/project_store.dart';
import 'package:serene/video/transitions.dart';
import 'package:serene/video/video_state.dart';
import 'package:serene/widgets/common.dart';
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

  testWidgets('quay video: nhiều đoạn, xóa đoạn cuối, vào thẳng timeline', skip: !hasFFmpeg, (t) async {
    final report = FlutterError.onError!;
    quietPlayer(t);
    final s = await state(t);
    final cam = FakeCapture(dir);
    newCapture = () => cam;
    addTearDown(() => newCapture = CameraCapture.new);
    await t.runAsync(() async {
      useLocalFFmpeg(dir);
      await sampleClip(dir, 'goc.mp4');
    });
    for (final (size, tag) in [(small, '_nho'), (phone, '')]) {
      await show(t, s, HomeScreen(key: UniqueKey()), size);
      await t.tap(find.byTooltip('Quay video'));
      await t.pump();
      await waitFor(t, () => t.any(find.byTooltip('Lưới')));
      await shoot(t, 'quay$tag');
      if (tag != '') {
        // Đổi ống kính: tele, rồi về ống kính chính.
        await t.tap(find.byKey(const ValueKey('zoom3.0')));
        await waitFor(t, () => cam.lens == 2 && t.any(find.text('3x')));
        await t.tap(find.byKey(const ValueKey('zoom2.0')));
        await waitFor(t, () => cam.lens == 1 && cam.at == 2 && t.any(find.text('2x')));
        // Xoay ngang máy: đủ nút, không tràn.
        for (final (wideSize, name) in const [(Size(844, 390), 'quay_ngang'), (Size(568, 320), 'quay_ngang_nho')]) {
          await t.pumpWidget(const SizedBox());
          await show(t, s, const RecordScreen(), wideSize);
          await waitFor(t, () => t.any(find.byTooltip('Lưới')));
          await shoot(t, name);
          expect(find.byTooltip('Đổi camera'), findsOneWidget);
        }
        await t.pumpWidget(const SizedBox());
        await show(t, s, HomeScreen(key: UniqueKey()), size);
        await t.tap(find.byTooltip('Quay video'));
        await t.pump();
        await waitFor(t, () => t.any(find.byTooltip('Lưới')));
        await t.tap(find.byTooltip('Đóng'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        await t.pumpWidget(const SizedBox());
      }
    }
    final button = find.bySemanticsLabel(RegExp('Quay\$|Dừng quay'));

    // Chạm để quay, chạm lần nữa để dừng.
    Future<void> take() async {
      await t.tap(button);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
      await t.pump(const Duration(milliseconds: 100));
      expect(cam.rolling, isTrue);
      await shoot(t, 'quay_dang');
      await t.tap(button);
      await waitFor(t, () => !cam.rolling && t.any(find.text('Tiếp')));
    }

    await take();
    await take();
    await waitFor(t, () => t.any(find.byTooltip('Khớp cảnh')));
    await shoot(t, 'quay_xong');
    expect(cam.files.length, 2);
    await t.tap(find.byTooltip('Xóa đoạn'));
    await t.pump();
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    expect(File(cam.files.last).existsSync(), isFalse);
    await t.tap(find.text('Tiếp'));
    await waitFor(t, () => t.any(find.byType(VideoTimeline)));
    await waitFor(t, () => t.any(find.textContaining('tự lưu')));
    final v = Provider.of<VideoState>(t.element(find.byType(VideoTimeline)), listen: false);
    expect(v.items.length, 1);
    expect(v.items.single.shotAt, isNotNull);
    expect(v.duration, closeTo(6, .1));
    expect(File(cam.files.first).existsSync(), isFalse, reason: 'chuyển hẳn vào dự án, không để hai bản');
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
    VideoProjects.reset();

    // Quay thêm trong ngày: nối vào đúng daily đó, tên giữ nguyên.
    await t.runAsync(() async {
      final clip = File('${dir.path}/goc.mp4').copySync('${dir.path}/them.mp4');
      final id = await VideoProjects.dailyOf(now);
      expect(id, first);
      expect(await VideoProjects.dailyOf(now.add(const Duration(days: 1))), isNull);
      expect(await VideoProjects.dailyOf(now, more: 60), isNull, reason: 'đầy thì sang daily khác');
      final w = VideoState();
      await w.record([(path: clip.path, at: now, seconds: 6.0)], projectId: id);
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
    await waitFor(t, () => cam.isOpen && t.any(find.text('Tiếp')));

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
      for (final tab in ['Kiểu ghép', 'Màu', 'Tỉ lệ', 'Mẫu']) {
        await t.tap(find.text(tab).last);
        await t.pump(const Duration(milliseconds: 1300));
        // Ô xem trước bộ màu phải hiện hình thật.
        if (tab == 'Màu') await waitFor(t, () => t.widgetList(find.descendant(of: find.byType(ColorPanel), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null))).length >= 4);
        await shoot(t, 'video_$tab$tag');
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
  int lens = 1;
  static int _of(double z) => z < 1 ? 0 : (z < 3 ? 1 : 2);
  @override
  (double, double) get zoomRange => const [(.5, 1.0), (1.0, 10.0), (3.0, 10.0)][lens];
  @override
  bool otherLens(double z) => _of(z) != lens;
  @override
  Future<void> useLens(double z) async {
    lens = _of(z);
    at = z;
  }

  @override
  Future<void> setZoom(double z) async => at = z;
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
