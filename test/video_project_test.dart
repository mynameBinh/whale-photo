// Làm một video thật từ đầu tới cuối bằng FFmpeg của máy: cắt đoạn, lấy nhạc, lưu, mở lại, xuất.
// Máy không có ffmpeg thì bỏ qua.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/video/effects.dart';
import 'package:serene/video/exporter.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/engine/pipeline.dart' show CubeLut;
import 'package:serene/video/look.dart';
import 'package:serene/video/media.dart';
import 'package:serene/video/music.dart';
import 'package:serene/video/notes.dart';
import 'package:serene/video/project_store.dart';
import 'package:serene/video/speed.dart';
import 'package:serene/video/templates.dart';
import 'package:serene/video/video_state.dart';

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = !hasFFmpeg;
  late Directory dir;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('whale_video');
    await fakeDevice(dir);
    useLocalFFmpeg(dir);
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<(int, int, int)> pixel(ui.Image im) async {
    final d = (await im.toByteData())!;
    final o = ((im.height ~/ 2) * im.width + im.width ~/ 2) * 4;
    return (d.getUint8(o), d.getUint8(o + 1), d.getUint8(o + 2));
  }

  testWidgets('cắt đoạn, lấy nhạc từ video, lưu, mở lại và xuất ra đúng', skip: skip, (t) async {
    await t.runAsync(() async {
      final path = await sampleClip(dir, 'a.mp4');
      final photo = samplePhoto(dir, 'anh.jpg', w: 300, h: 400);
      final s = VideoState();
      await s.addMedia([path, photo]);
      expect(s.message, isNull);
      final m = s.items.first;
      expect(m.source.total, closeTo(6, .1));

      // Chọn đoạn 3,5 đến 5: phải ra phần xanh, đúng 1,5 giây.
      s.setRange(m, 3.5, 5);
      expect(s.timeline.shots.first.length, closeTo(1.5, 1e-6));
      await until(() => m.source.frames!.has(3.5), what: 'tách khung đoạn đã chọn');
      m.previewFrame(.5);
      await until(() => m.previewFrame(.5)!.width == 540, what: 'khung xem trước');
      final (r, _, b) = await pixel(m.previewFrame(.5)!);
      expect(b, greaterThan(200));
      expect(r, lessThan(60));

      // Tách đôi rồi hoàn tác, làm lại.
      expect(s.splitAt(.6), isTrue);
      expect(s.items.length, 3);
      expect(s.items[1].start, closeTo(4.1, 1e-6));
      expect(s.timeline.shots[1].length, closeTo(.9, 1e-6));
      s.undo();
      expect(s.items.length, 2);
      expect(s.items.first.length, closeTo(1.5, 1e-6));
      s.redo();
      expect(s.items.length, 3);
      expect(s.splitAt(.01), isFalse);

      // Nhạc lấy từ video.
      await s.musicFrom(path, 'gõ nhịp');
      expect(s.message, isNull);
      expect(s.music!.bpm, closeTo(120, 4));
      s.setMusicOffset(1);
      // Nhạc vào đúng đầu ô nhịp gần chỗ chọn nhất.
      final at = s.music!.offset;
      expect((at - 1).abs(), lessThan(s.music!.bar * .5));
      expect(s.music!.grid.isDownbeat(0), isTrue);
      expect(s.music!.span, closeTo(6 - at, .2));
      final mute = await sampleClip(dir, 'cam.mp4', sound: false);
      final had = s.music;
      await s.musicFrom(mute, 'câm');
      expect(s.message, contains('không có tiếng'));
      expect(s.music, same(had));
      s.message = null;

      s.setTitle('Đà Lạt');
      s.setAspect(VideoAspect.square);
      final want = [for (final x in s.timeline.shots) x.end];
      final id = s.id!;
      s.dispose();

      final list = await _listed();
      expect(list.single.name, 'Đà Lạt');
      expect(list.single.count, 3);
      expect(list.single.cover, isNotNull);

      final z = VideoState();
      await z.open(id);
      expect(z.message, isNull);
      expect(z.title, 'Đà Lạt');
      expect(z.aspect, VideoAspect.square);
      expect(z.music!.offset, closeTo(at, .001));
      for (final (i, x) in z.timeline.shots.indexed) {
        expect(x.end, closeTo(want[i], .01));
      }

      final out = await exportVideo(
        composerFor: (f) => z.composer(frames: f.isEmpty ? null : f),
        duration: z.duration,
        width: 360,
        height: 360,
        music: z.music,
        onProgress: (_) {},
      );
      final info = (await probeMedia(out))!;
      expect(info.seconds, closeTo(z.duration, .15));
      expect(info.hasAudio, isTrue);
      // Khung ở giây 1,0 của video xuất: cảnh thứ hai, vẫn là phần xanh.
      final still = '${dir.path}/still.png';
      await runFFmpeg(['-y', '-ss', '1.0', '-i', out, '-frames:v', '1', still]);
      final (r2, _, b2) = await pixel(await decodeFrame(still));
      expect(b2, greaterThan(150));

      // LUT riêng đổi xanh thành đỏ: hình trong clip lúc xem trước và lúc xuất cùng đổi, dự án mở lại vẫn còn.
      z.setLook(VideoLook(0, own: CubeLut.parse('LUT_3D_SIZE 2\n${[for (var i = 0; i < 8; i++) '${i >> 2} ${i >> 1 & 1} ${i & 1}'].join('\n')}'), name: 'Đổi màu'));
      await until(() => !z.preparing, what: 'áp LUT');
      final red = await exportVideo(composerFor: (f) => z.composer(frames: f.isEmpty ? null : f), duration: z.duration, width: 360, height: 360, music: null, onProgress: (_) {});
      await runFFmpeg(['-y', '-ss', '1.0', '-i', red, '-frames:v', '1', still]);
      final (r3, _, b3) = await pixel(await decodeFrame(still));
      expect(r3, greaterThan(b3 + 60));
      expect(r2, lessThan(90));
      z.dispose();

      await VideoProjects.rename(id, 'Tên khác');
      expect((await _listed()).single.name, 'Tên khác');
      await VideoProjects.delete(id);
      expect(await _listed(), isEmpty);
    });
  });

  testWidgets('tiếng gốc, tốc độ, chữ, hiệu ứng, chuyển cảnh: lưu, mở lại, xuất; đóng rồi không để lại rác', skip: skip, (t) async {
    await t.runAsync(() async {
      final path = await sampleClip(dir, 'a.mp4');
      final photo = samplePhoto(dir, 'anh.jpg', w: 300, h: 400);
      final s = VideoState();
      await s.addMedia([path, photo, path, photo]);
      s.setRange(s.items.first, 0, s.items.first.source.total);
      expect(s.items.first.length, closeTo(6, .1));
      // Tốc độ gấp đôi rồi đường cong: vẫn đúng đoạn hình ấy.
      s.setSpeed(s.items.first, speed: 2);
      expect(s.items.first.length, closeTo(3, .1));
      s.setSpeed(s.items.first, curve: SpeedCurve.hero);
      final a = s.items.first;
      expect(a.length! * a.rate, closeTo(6, .1));
      expect(a.clipTime(a.length!), closeTo(6 - 1 / 30, .06));
      // Tách giữa đường cong: hai nửa nối liền nhau.
      final whole = a.length!;
      expect(s.splitAt(whole / 2), isTrue);
      expect(s.items[1].start, closeTo(3, .1));
      expect(s.items[1].start + s.items[1].length! * s.items[1].rate, closeTo(6, .12));

      s.setTransition(VideoTransition.zoom);
      s.setTransition(VideoTransition.burn, into: s.items[2]);
      s.setEffect(ClipEffect.vhs, scene: s.items[2]);
      s.setMotion(ClipMotion.bounce);
      s.setLayout(SceneLayout.split, scene: s.items[3]);
      expect(s.items[4].joined, isTrue);
      final n = s.addNote(NoteLook.clock, .5);
      n.at = DateTime(2026, 12, 23, 7, 5);
      final startOfPhoto = s.timeline.shots[2].start;
      final m = s.addNote(NoteLook.tag, startOfPhoto + .1);
      // Cắt ngắn cảnh đầu: chữ của cảnh sau đi theo cảnh của nó.
      s.setLength(s.items.first, s.items.first.length! - 1);
      expect(m.start - s.timeline.shots[2].start, closeTo(.1, 1e-6));
      s.undo();
      expect(s.timeline.shots[2].start, closeTo(startOfPhoto, 1e-6));
      expect(s.notes.last.start, closeTo(startOfPhoto + .1, 1e-6));

      expect(s.sounds.length, greaterThanOrEqualTo(3));
      await until(() => s.mix != null, what: 'trộn tiếng xem trước');
      expect((await probeMedia(s.mix!))!.seconds, closeTo(s.duration, .15));
      final id = s.id!, shots = [for (final x in s.timeline.shots) x.end];
      s.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      final z = VideoState();
      await z.open(id);
      expect([for (final x in z.timeline.shots) x.end], [for (final e in shots) closeTo(e, .02)]);
      expect(z.notes.length, 2);
      expect(z.notes.first.at.hour, 7);
      expect(z.items[2].effect, ClipEffect.vhs);
      expect(z.items[2].enter, VideoTransition.burn);
      final sw = Stopwatch()..start();
      final out = await exportVideo(composerFor: (f) => z.composer(frames: f.isEmpty ? null : f), duration: z.duration, width: 180, height: 320, music: z.music, sounds: z.sounds, onProgress: (_) {});
      // ignore: avoid_print
      print('xuất ${z.duration.toStringAsFixed(1)} giây hết ${sw.elapsedMilliseconds} ms');
      final info = (await probeMedia(out))!;
      expect(info.seconds, closeTo(z.duration, .15));
      expect(info.hasAudio, isTrue);
      final (_, _, peaks) = await analyzeMusic(out);
      expect(peaks.where((p) => p > .3).length, greaterThan(6));
      // Xuất xong chỉ còn đúng tệp video.
      expect(File(out).parent.listSync().length, 1);
      await File(out).parent.delete(recursive: true);
      if (Platform.environment['WHALE_SHOTS'] case final o?) {
        for (final (i, at) in [.9, z.timeline.shots[1].end + .05, z.timeline.shots[2].start + .8, z.timeline.shots[3].end - .2].indexed) {
          final rec = ui.PictureRecorder();
          z.composer().paint(ui.Canvas(rec), const ui.Size(540, 960), at);
          final im = await rec.endRecording().toImage(540, 960);
          File('$o/khung$i.png').writeAsBytesSync((await im.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
        }
      }
      z.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final left = [for (final f in (await videoTempDir()).listSync()) if (f.path.split(RegExp(r'[/\\]')).last.startsWith('whale_')) f.path];
      expect(left, isEmpty);

      // Dọn kho: bỏ thư mục dở dang, giữ dự án thật.
      final junk = await VideoProjects.folder('dodang');
      File('${junk.path}/x.mp4').writeAsBytesSync(List.filled(1000, 1));
      await VideoProjects.tidy();
      expect(junk.existsSync(), isFalse);
      final list = await _listed();
      expect(list.single.id, id);
      expect(list.single.bytes, greaterThan(100));
    });
  });
}

Future<List<VideoProjectInfo>> _listed() async {
  await Future<void>.delayed(const Duration(milliseconds: 100));
  return VideoProjects.list();
}
