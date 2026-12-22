// Làm một video thật từ đầu tới cuối bằng FFmpeg của máy: cắt đoạn, lấy nhạc, lưu, mở lại, xuất.
// Máy không có ffmpeg thì bỏ qua.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/video/exporter.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/video/media.dart';
import 'package:serene/video/project_store.dart';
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
      await until(() => m.previewFrame(.5)!.width == 640, what: 'khung xem trước');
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
      expect(s.music!.span, closeTo(5, .2));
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
      expect(z.music!.offset, 1);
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
      expect(r2, lessThan(90));
      z.dispose();

      await VideoProjects.rename(id, 'Tên khác');
      expect((await _listed()).single.name, 'Tên khác');
      await VideoProjects.delete(id);
      expect(await _listed(), isEmpty);
    });
  });
}

Future<List<VideoProjectInfo>> _listed() async {
  await Future<void>.delayed(const Duration(milliseconds: 100));
  return VideoProjects.list();
}
