// Làm đẹp trong video: chỉnh riêng từng người, cho cả video, lưu, mở lại, xuất.
// Vị trí mặt lấy từ tệp mẫu nên không cần chạy mô hình.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:serene/engine/ai/people.dart';
import 'package:serene/engine/ai/vision.dart';
import 'package:serene/screens/video_editor.dart';
import 'package:serene/state/theme_controller.dart';
import 'package:serene/theme/serene_theme.dart';
import 'package:serene/video/beauty.dart';
import 'package:serene/video/exporter.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/video/media.dart';
import 'package:serene/video/project_store.dart';
import 'package:serene/video/video_state.dart';
import 'package:serene/widgets/video_beauty_panel.dart';
import 'package:serene/widgets/video_timeline.dart';

import 'support.dart';

final _face = () {
  final j = jsonDecode(File('test/fixtures/person.json').readAsStringSync()) as Map;
  return Float32List.fromList([for (final v in (j['faces'] as List).first as List) (v as num).toDouble()]);
}();

/// Khung 720×1280: người thứ nhất ở nửa trên, người thứ hai ở nửa dưới, lệch sang phải.
Float32List _half(int side) => Float32List.fromList([for (var i = 0; i < _face.length; i++) i.isEven ? (120 + side * 80 + 400 * _face[i]) / 720 : (_face[i] + side) / 2]);

/// Coi như đã dò xong cả clip: hai người đứng yên.
void _known(MediaSource s, {double seconds = 2.2}) {
  final t = s.beauty.track, n = (seconds * BeautyTrack.rate).ceil();
  for (final side in [0, 1]) {
    t.people.add({for (var i = 0; i <= n; i++) i: _half(side)});
    t.bodies.add({});
    t.covers.add({});
    t.tones.add({for (var i = 0; i <= n; i++) i: 150});
  }
  final all = [for (var i = 0; i <= n; i++) i];
  t.seen.addAll(all);
  t.posed.addAll(all);
  t.matted.addAll(all);
  t.covered.addAll(all);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('whale_dep');
    await fakeDevice(dir);
    useLocalFFmpeg(dir);
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<String> twoPeople(String name) async {
    final p = '${dir.path}/$name';
    final (ok, log) = await runFFmpeg(['-y', '-loop', '1', '-t', '2', '-r', '30', '-i', File('test/fixtures/person.jpg').absolute.path, '-filter_complex', '[0:v]split[a][b];[a]pad=720:640:120:0[c];[b]pad=720:640:200:0[d];[c][d]vstack', '-pix_fmt', 'yuv420p', p]);
    expect(ok, isTrue, reason: log);
    return p;
  }

  test('mỗi người một bộ thông số, "Tất cả" áp cho cả người đã chỉnh riêng', () {
    final p = <String, double>{'makeup.lip': 30, 'shape.legs': 10};
    putParam(p, 'makeup', 1, 'lip', 80);
    expect(paramsFor(p, 'makeup', 0)['makeup.lip'], 30);
    expect(paramsFor(p, 'makeup', 1)['makeup.lip'], 80);
    putParam(p, 'makeup', null, 'blush', 40);
    expect(paramsFor(p, 'makeup', 1), containsPair('makeup.blush', 40.0));
    expect(paramsFor(p, 'makeup', 1), containsPair('makeup.lip', 80.0));
    // "Chân dài" kéo cả khung hình nên là chuyện chung.
    putParam(p, 'shape', 1, 'legs', 25);
    expect(p['shape.legs'], 25);
    clearParams(p, 'makeup', 1);
    expect(paramsFor(p, 'makeup', 1), isEmpty);
    expect(paramsFor(p, 'makeup', 0)['makeup.lip'], 30);
  });

  test('kết quả dò: gói lại, mở ra vẫn đúng chỗ; tệp hỏng thì bỏ qua', () {
    final s = MediaSource('x.mp4');
    _known(s);
    final t = s.beauty.track, z = BeautyTrack()..unpack(t.pack());
    expect(z.people.length, 2);
    expect(z.seen, t.seen);
    expect(z.covered, t.covered);
    for (final (i, v) in t.people[1][5]!.indexed) {
      expect(z.people[1][5]![i], closeTo(v, 1e-3));
    }
    expect(z.peopleIn(0, 2, 720 / 1280), [0, 1]);
    expect(z.pack().length, lessThan(40000), reason: 'không làm phình dự án');
  });

  testWidgets('chỉnh, hoàn tác, lưu, mở lại, xuất đúng người', skip: !hasFFmpeg, (t) async {
    await t.runAsync(() async {
      final path = await twoPeople('hai.mp4');
      final s = VideoState();
      await s.addMedia([path, samplePhoto(dir, 'canh.jpg', w: 300, h: 400)]);
      final m = s.items.first;
      _known(m.source);
      s.openBeauty(m);
      expect(s.beautyFound(m), [0, 1]);
      expect(s.beautyPeople(m), [0, 1]);
      expect(s.beautyMissing(m), isNull);

      s.pickBeautyWho(m, 1);
      s.setBeautyColor(m, 'lip', color: 0x2030D0);
      s.setBeauty(m, 'makeup', 'lip', 100);
      expect(m.edited, isTrue);
      expect(s.beautyParams(m, 'makeup')['makeup.lip'], 100);
      s.pickBeautyWho(m, 0);
      expect(s.beautyParams(m, 'makeup')['makeup.lip'] ?? 0, 0);

      // Cả video: mọi cảnh cùng nhận, hoàn tác thì trả lại hết.
      s.openBeauty(m, all: true);
      expect(s.beautyPeople(m), isEmpty);
      s.beginBeauty();
      s.setBeauty(m, 'makeup', 'blush', 35);
      expect(s.items.map((x) => x.beauty['makeup.blush']), everyElement(35.0));
      s.undo();
      expect(s.items.map((x) => x.beauty['makeup.blush']), everyElement(isNull));
      expect(paramsFor(s.items.first.beauty, 'makeup', 1)['makeup.lip'], 100);

      final id = s.id!;
      s.dispose();
      final folder = await VideoProjects.folder(id);
      List<String> kept() => [for (final f in folder.listSync()) f.uri.pathSegments.last].where((n) => n.startsWith('mat_')).toList();
      await until(() => kept().length == 1 && !kept().single.endsWith('.tmp'), what: 'cất kết quả dò');

      final z = VideoState();
      await z.open(id);
      final x = z.items.first;
      expect(x.source.beauty.track.people.length, 2, reason: 'mở lại không phải dò lại');
      expect(paramsFor(x.beauty, 'makeup', 1)['makeup.lip'], 100);

      // Xuất: môi người thứ hai xanh hẳn, môi người thứ nhất giữ nguyên.
      await z.readyBeauty();
      final out = await exportVideo(composerFor: (f) => z.composer(frames: f.isEmpty ? null : f), duration: .4, width: 720, height: 1280, music: null, onProgress: (_) {});
      final (ok, log) = await runFFmpeg(['-y', '-ss', '0.2', '-i', out, '-frames:v', '1', '${dir.path}/ra.png']);
      expect(ok, isTrue, reason: log);
      final im = (await (await ui.instantiateImageCodec(await File('${dir.path}/ra.png').readAsBytes())).getNextFrame()).image;
      final px = (await im.toByteData())!, cover = x.source.cover!, k = [im.width / cover.width, im.height / cover.height].reduce((a, b) => a > b ? a : b);
      num blue(int side) {
        final f = FaceInfo(_half(side), 1);
        // Giữa môi dưới, tính theo khung phủ kín.
        final u = (f.u(14) + f.u(17)) / 2, v = (f.v(14) + f.v(17)) / 2;
        final px0 = im.width / 2 + (u - .5) * cover.width * k, py0 = im.height / 2 + (v - .5) * cover.height * k;
        final o = (py0.round() * im.width + px0.round()) * 4;
        return px.getUint8(o + 2) - px.getUint8(o);
      }

      expect(blue(1) - blue(0), greaterThan(40));
      File(out).parent.deleteSync(recursive: true);

      // Gỡ hết: lần mở sau tệp dò không còn chiếm chỗ.
      z.openBeauty(x, all: true);
      z.clearBeauty(x);
      expect(beautyOn(x.beauty), isFalse);
      z.dispose();
      await until(() => !File('${folder.path}/project.json').readAsStringSync().contains('mat_'), what: 'lưu bản đã gỡ');
      final y = VideoState();
      await y.open(id);
      await until(() => kept().isEmpty, what: 'dọn tệp dò');
      y.dispose();
    });
  });

  testWidgets('bảng Làm đẹp: ba thẻ, chọn người bằng hàng mặt và trên hình', skip: !hasFFmpeg, (t) async {
    for (final n in ['xyz.luan/audioplayers.global', 'xyz.luan/audioplayers']) {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(n), (_) async => null);
    }
    final report = FlutterError.onError!;
    FlutterError.onError = (d) => '${d.exception}'.contains('MissingPlugin') || '${d.context}'.contains('platform stream') ? null : report(d);
    Future<void> waitFor(bool Function() ok) async {
      for (var i = 0; i < 400 && !ok(); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(ok(), isTrue);
    }

    final path = (await t.runAsync(() => twoPeople('hai.mp4')))!;
    for (final size in const [Size(390, 844), Size(320, 568), Size(1366, 768)]) {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final th = ThemeController();
      await t.pumpWidget(ChangeNotifierProvider.value(value: th, child: MaterialApp(theme: buildSereneTheme(dark: false, preset: th.preset), home: VideoEditorScreen(key: UniqueKey(), paths: [path]))));
      await waitFor(() => t.any(find.byType(VideoTimeline)) && t.any(find.textContaining('tự lưu')));
      final v = Provider.of<VideoState>(t.element(find.byType(VideoTimeline)), listen: false), m = v.items.first;
      _known(m.source);
      expect(t.getCenter(find.text('Mẫu')).dx, greaterThan(t.getCenter(find.text('Làm đẹp')).dx), reason: 'Mẫu đứng cuối');
      await t.tap(find.text('Làm đẹp'));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byType(BeautyPanelVideo), findsOneWidget);
      expect(find.text('Cọ vẽ'), findsNothing);
      expect(find.text('Tất cả'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey(('nguoi', 1))));
      await t.pump();
      expect(v.beautyWho(m), 1);
      await t.tap(find.text('Tất cả'));
      await t.pump();
      expect(v.beautyWho(m), isNull);
      // Chạm vào khuôn mặt trên hình.
      final painter = t.widget<CustomPaint>(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is PeopleRingPainter)).painter! as PeopleRingPainter;
      final frame = t.getRect(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is PeopleRingPainter)), rings = peopleRings(v, m, painter.spots);
      expect(rings.length, 2);
      final (who, r) = rings.firstWhere((e) => (Offset.zero & frame.size).contains(e.$2.center));
      await t.tapAt(frame.topLeft + r.center);
      await t.pump(const Duration(milliseconds: 400));
      expect(v.beautyWho(m), who);
      expect(v.picked, isNull);

      await t.tap(find.text('Khuôn mặt'));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Thon mặt'), findsOneWidget);
      await t.tap(find.text('V-line'));
      await t.pump();
      expect(m.beauty.keys.where((k) => k.startsWith('shape.@$who.')), isNotEmpty);
      await t.tap(find.text('Dáng'));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Không thấy dáng người trong cảnh này'), findsOneWidget);
      await t.tap(find.text('Cả video'));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Tất cả'), findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await t.pump(const Duration(seconds: 6));
    }
    FlutterError.onError = report;
  });
}
