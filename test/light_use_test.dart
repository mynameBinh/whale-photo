import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/image_io.dart';
import 'package:serene/engine/live_look.dart';
import 'package:serene/engine/photo_file.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/video/capture.dart';
import 'package:serene/video/chip.dart';
import 'package:serene/video/daily.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/video/frames.dart';
import 'package:serene/video/media.dart';
import 'package:serene/video/slim.dart';

import 'support.dart';

/// Các chỗ giữ cho app nhẹ máy, nhẹ dung lượng.
void main() {
  test('mốc zoom theo ống kính của từng đời máy', () {
    expect(zoomStops([.5, 1, 3], .5, 60), [.5, 1, 2, 3]); // 15 Pro
    expect(zoomStops([.5, 1, 5], .5, 60), [.5, 1, 2, 5]); // 16 Pro Max
    expect(zoomStops([.5, 1, 2.5], .5, 60), [.5, 1, 2.5]); // 12 Pro Max
    expect(zoomStops([.5, 1], .5, 60), [.5, 1, 2]); // 16
    expect(zoomStops([1, 2], 1, 60), [1, 2]); // XS
    expect(zoomStops([], 1, 16), [1, 2, 5]); // SE, Android một ống kính
    expect(zoomLimits(.5, 60, [.5, 1, 5]), (.5, 15));
    expect(zoomLimits(1, 4, []), (1, 4));
  });

  final hasFFmpeg = Process.runSync('where', ['ffmpeg'], runInShell: true).exitCode == 0;

  testWidgets('kéo thanh màu bằng GPU cho ra đúng màu của bản vẽ thường', (t) async {
    await t.runAsync(() async {
      await LiveLook.load();
      expect(LiveLook.ready, isTrue);
      const w = 64, h = 64;
      final px = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        px[i * 4] = (i % w) * 4;
        px[i * 4 + 1] = (i ~/ w) * 4;
        px[i * 4 + 2] = ((i % w + i ~/ w) * 2) % 256;
        px[i * 4 + 3] = 255;
      }
      final p = {'basic.exposure': .3, 'basic.contrast': 25.0, 'basic.vibrance': 30.0, 'norm.temp': 400.0};
      expect(LiveLook.fits(p), isTrue);
      expect(LiveLook.fits({...p, 'effects.vignette': -20}), isFalse);
      final want = await renderPreview(RgbaImage(w, h, px), p, Extras());
      final look = LiveLook(await LiveLook.upload(px, w, h), await LiveLook.upload(LiveLook.bake(ColorPipeline(p, Extras())), 33 * 33, 33));
      final rec = ui.PictureRecorder();
      LiveLookPainter(look).paint(ui.Canvas(rec), const ui.Size(64, 64));
      final got = (await (await rec.endRecording().toImage(w, h)).toByteData())!.buffer.asUint8List();
      var sum = 0, worst = 0;
      for (var i = 0; i < got.length; i++) {
        final d = (got[i] - want.pixels[i]).abs();
        sum += d;
        worst = math.max(worst, d);
      }
      expect(sum / got.length, lessThan(1.2));
      expect(worst, lessThan(16));
    });
  });

  group('clip', skip: !hasFFmpeg, () {
    late Directory dir;
    setUp(() => useLocalFFmpeg(dir = Directory.systemTemp.createTempSync('whale_nhe')));
    tearDown(() {
      slimCodec = null;
      dir.deleteSync(recursive: true);
    });

    test('khung xem trước không vượt trần, khúc bị bỏ thì tách lại được', () async {
      final clip = await sampleClip(dir, 'a.mp4');
      final budget = FrameBudget(2);
      final at = Directory('${dir.path}/f')..createSync();
      final fs = FrameStore(clip, at, short: 90, quality: 9, budget: budget);
      await fs.ensure(0, 6);
      expect([fs.has(1), fs.has(3), fs.has(5)], [false, true, true]);
      expect(at.listSync().length, lessThanOrEqualTo(2 * 2 * videoFps));
      await fs.ensure(0, 1);
      expect(fs.has(1), isTrue);
      expect(File(fs.file(10)!).existsSync(), isTrue);
    });

    test('quay ngang: hình đứng thẳng khi mở ra, không mã hóa lại', () async {
      // Camera thu theo chiều đứng. Đầu máy quay sang trái thì phía trên của cảnh nằm ở mép phải khung.
      for (final (turns, x) in const [(1, 80), (3, 0)]) {
        final p = '${dir.path}/ngang$turns.mp4';
        final (ok, log) = await runFFmpeg(['-y', '-f', 'lavfi', '-i', 'color=c=blue:s=90x160:r=30:d=1', '-vf', 'drawbox=x=$x:y=0:w=10:h=160:c=red:t=fill', '-pix_fmt', 'yuv420p', p]);
        expect(ok, isTrue, reason: log);
        final out = await turnClip(p, turns);
        expect(File(p).existsSync(), isFalse);
        final raw = '${dir.path}/r.raw';
        await runFFmpeg(['-y', '-i', out, '-frames:v', '1', '-pix_fmt', 'rgb24', '-f', 'rawvideo', raw]);
        final px = File(raw).readAsBytesSync();
        expect(px.length, 160 * 90 * 3);
        int red(int x, int y) => px[(y * 160 + x) * 3];
        expect([red(80, 3) > 180, red(80, 86) > 180], [true, false], reason: 'dải đỏ phải nằm trên cùng');
        final r = await Process.run('ffprobe', ['-v', 'error', '-select_streams', 'v', '-show_entries', 'stream=width,height', '-of', 'csv=p=0', out]);
        expect('${r.stdout}'.trim(), startsWith('90,160'), reason: 'chỉ ghi chiều xoay, không nén lại');
      }
    });

    test('chip video lỗi hay ra hình sai thì tự về CPU và nhớ', () async {
      addTearDown(() {
        Chip.kind = ChipKind.none;
        Chip.reset();
      });
      final clip = await sampleClip(dir, 'c.mp4'), info = MediaInfo(6, hasVideo: true, hasAudio: true, codec: 'h264');
      final real = runFFmpeg;
      addTearDown(() => runFFmpeg = real);
      for (final wrong in [false, true]) {
        Chip.reset();
        Chip.kind = ChipKind.android;
        Chip.know(clip, info);
        var byChip = 0;
        runFFmpeg = (a) async {
          final k = a.indexOf('h264_mediacodec');
          if (k < 0) return real(a);
          byChip++;
          if (!wrong) return (false, 'không mở được chip');
          // Chip trả về hình đảo màu.
          final plain = [...a.take(k - 1), ...a.skip(k + 1)], v = plain.indexOf('-vf') + 1;
          return real(plain..[v] = '${plain[v]},negate');
        };
        final at = Directory('${dir.path}/chip$wrong')..createSync();
        final fs = FrameStore(clip, at, short: 90, quality: 9);
        await fs.ensure(0, 2);
        await fs.ensure(2, 6);
        expect((fs.has(1), fs.has(5), byChip), (true, true, 1), reason: 'thử chip đúng một lần');
      }
    });

    test('clip nặng được thu gọn, clip nhẹ để yên', () async {
      slimCodec = (_) => ['-c:v', 'libx264', '-preset', 'ultrafast', '-b:v', '4M'];
      final light = await sampleClip(dir, 'nhe.mp4');
      expect(await slimClip(light, (await probeMedia(light))!), isNull);
      final heavy = '${dir.path}/nang.mp4';
      final (ok, log) = await runFFmpeg([
        '-y', '-f', 'lavfi', '-i', 'testsrc2=s=1440x2560:r=60:d=4', '-f', 'lavfi', '-i', 'sine=d=4', '-vf', 'noise=alls=40:allf=t', //
        '-c:v', 'libx264', '-preset', 'ultrafast', '-b:v', '90M', '-pix_fmt', 'yuv420p', heavy,
      ]);
      expect(ok, isTrue, reason: log);
      final was = File(heavy).lengthSync(), info = (await probeMedia(heavy))!;
      final out = await slimClip(heavy, info);
      expect(out, isNotNull);
      expect(File(heavy).lengthSync(), was, reason: 'không đụng tệp gốc');
      expect(File(out!).lengthSync(), lessThan(was * .75));
      final r = await Process.run('ffprobe', ['-v', 'error', '-select_streams', 'v', '-show_entries', 'stream=width,height,r_frame_rate', '-of', 'csv=p=0', out]);
      expect('${r.stdout}'.trim(), '1080,1920,30/1');
    });
  });

  test('ảnh nhỏ được cất lại cho lần mở sau', () async {
    final dir = Directory.systemTemp.createTempSync('whale_nho');
    final p = '${dir.path}/a.jpg', keep = Directory('${dir.path}/thumbs');
    File(p).writeAsBytesSync(encodePhoto(RgbaImage(800, 600, Uint8List(800 * 600 * 4)..fillRange(0, 800 * 600 * 4, 200))));
    final a = await loadThumb(p, keep: keep);
    for (var i = 0; i < 50 && !(keep.existsSync() && keep.listSync().isNotEmpty); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(keep.listSync().length, 1);
    final b = await loadThumb(p, keep: keep);
    expect((b.width, b.height), (a.width, a.height));
    dir.deleteSync(recursive: true);
  });
}
