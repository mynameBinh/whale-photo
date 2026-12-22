// Chạy ngay trên máy (máy ảo iPhone lúc build, hoặc: flutter test integration_test -d windows):
// mô hình và FFmpeg thật trong app, không giả lập gì.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:serene/engine/ai/models.dart';
import 'package:serene/engine/ai/raster.dart';
import 'package:serene/engine/ai/select.dart';
import 'package:serene/engine/image_io.dart';
import 'package:serene/engine/photo_file.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/video/exporter.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/video/project_store.dart';
import 'package:serene/video/video_state.dart';

/// Tường màu da, một quả bóng xanh ở giữa.
img.Image _picture() {
  final im = img.Image(width: 640, height: 640);
  for (var y = 0; y < 640; y++) {
    for (var x = 0; x < 640; x++) {
      final v = ((x * 7 + y * 13) % 17) - 8;
      im.setPixelRgb(x, y, 214 + v, 164 + v, 138 + v);
    }
  }
  img.fillCircle(im, x: 320, y: 320, radius: 90, color: img.ColorRgb8(30, 90, 200), antialias: true);
  return im;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('mô hình tìm mặt, dáng, chọn vật và xóa vật chạy được', (t) async {
    final (pv, _, _) = await decodePhoto(Uint8List.fromList(img.encodePng(_picture())), maxSide: 1600);
    final ai = await AiModels.instance.analyze(pv);
    expect(ai.problem, isNull);

    final found = await AiModels.instance.objectsAt(pv, const [Hint(.5, .5)]);
    expect(found, isNotEmpty);
    final m = found[bestObject(found)].at(pv.width, pv.height);
    final area = m.where((v) => v > .5).length / m.length;
    debugPrint('bóng chiếm ${(area * 100).toStringAsFixed(1)}% (đúng ra 6,2%)');
    expect(area, inInclusiveRange(.05, .08));

    final patches = await AiModels.instance.inpaint(pv, Float32List.fromList([for (final v in boxBlur(m, pv.width, pv.height, 8)) v > .02 ? 1 : 0]));
    expect(patches, isNotEmpty);
    final p = patches.first;
    final c = ((p.ph ~/ 2) * p.pw + p.pw ~/ 2) * 4;
    debugPrint('màu giữa vùng đã xóa: ${p.rgba.sublist(c, c + 4)}');
    expect(p.rgba[c], greaterThan(p.rgba[c + 2]), reason: 'phải ra màu tường, không còn xanh');

    // Màu da có tác dụng cả khi ảnh không có mặt.
    final out = await renderFull(pv, {'skin.light': 60, 'skin.rosy': 40}, Extras(), ai);
    var diff = 0;
    for (var i = 0; i < 640 * 60 * 4; i++) {
      diff += (out.pixels[i] - pv.pixels[i]).abs();
    }
    expect(diff / (640 * 60 * 4), greaterThan(2));
  });

  testWidgets('làm video: cắt đoạn, lấy nhạc từ video, lưu, mở lại, xuất', (t) async {
    final tmp = await getTemporaryDirectory();
    final clip = '${tmp.path}/mau.mp4';
    final (ok, log) = await runFFmpeg([
      '-y', '-f', 'lavfi', '-i', 'testsrc=s=320x568:r=30:d=5', '-f', 'lavfi', '-i', r"aevalsrc='0.8*sin(2*PI*90*t)*exp(-30*mod(t\,0.5))':d=5:s=44100", //
      '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest', clip,
    ]);
    expect(ok, isTrue, reason: log);
    final photo = File('${tmp.path}/anh.jpg')..writeAsBytesSync(img.encodeJpg(_picture()));

    final s = VideoState();
    await s.addMedia([clip, photo.path]);
    expect(s.message, isNull);
    final m = s.items.first;
    s.setRange(m, 2, 3.5);
    await s.musicFrom(m.path, 'nhạc');
    expect(s.message, isNull);
    expect(s.music!.bpm, inInclusiveRange(114, 126));
    final id = s.id!, want = s.duration;
    s.dispose();
    expect((await _after()).any((p) => p.id == id), isTrue);

    final z = VideoState();
    await z.open(id);
    expect(z.message, isNull);
    expect(z.duration, closeTo(want, .01));
    final out = await exportVideo(composerFor: (f) => z.composer(frames: f.isEmpty ? null : f), duration: z.duration, width: 360, height: 640, music: z.music, onProgress: (_) {});
    final info = (await probeMedia(out))!;
    expect(info.seconds, closeTo(want, .2));
    expect(info.hasAudio && info.hasVideo, isTrue);
    z.dispose();
    await Future<void>.delayed(const Duration(seconds: 1));
    await VideoProjects.delete(id);
  });
}

Future<List<VideoProjectInfo>> _after() async {
  await Future<void>.delayed(const Duration(seconds: 1));
  return VideoProjects.list();
}
