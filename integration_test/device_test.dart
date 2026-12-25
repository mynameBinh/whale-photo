// Chạy ngay trên máy (máy ảo iPhone lúc build, hoặc: flutter test integration_test -d windows):
// mô hình và FFmpeg thật trong app, không giả lập gì.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gal/gal.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:serene/engine/ai/models.dart';
import 'package:serene/engine/ai/raster.dart';
import 'package:serene/engine/ai/select.dart';
import 'package:serene/engine/auto.dart';
import 'package:serene/engine/color_science.dart';
import 'package:serene/engine/image_io.dart';
import 'package:serene/engine/photo_file.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/engine/white_balance.dart';
import 'package:serene/video/camera_roll.dart';
import 'package:serene/video/chip.dart';
import 'package:serene/video/effects.dart';
import 'package:serene/video/exporter.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/video/frames.dart';
import 'package:serene/video/notes.dart';
import 'package:serene/video/project_store.dart';
import 'package:serene/video/tone.dart';
import 'package:serene/video/transitions.dart';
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

  testWidgets('nhận ánh sáng: ảnh ám vàng được đưa về trắng, tìm ra vùng xám', (t) async {
    final net = await LightNet.load();
    expect(net, isNotNull, reason: 'phải nạp được light_net.bin trong app');
    // Phòng tường xám, tủ gỗ, chậu cây dưới đèn vàng.
    const refl = [[.45, .45, .45], [.75, .75, .75], [.28, .14, .06], [.06, .13, .03]], lamp = [1.0, .78, .5];
    final px = Uint8List(400 * 300 * 4);
    for (var y = 0; y < 300; y++) {
      for (var x = 0; x < 400; x++) {
        final c = refl[y < 200 ? (x < 280 ? 0 : 1) : (x < 200 ? 2 : 3)], shade = .8 + .2 * x / 400, o = (y * 400 + x) * 4;
        for (var k = 0; k < 3; k++) {
          px[o + k] = (toSrgb(c[k] * lamp[k] * shade) * 255).round();
        }
        px[o + 3] = 255;
      }
    }
    final room = RgbaImage(400, 300, px);
    final sw = Stopwatch()..start();
    final e = await compute(measureLight, (room, net));
    debugPrint('đo ánh sáng ${sw.elapsedMilliseconds} ms: ${autoWhiteBalance(e)}');
    final out = ColorPipeline(autoWhiteBalance(e).map((k, v) => MapEntry('norm.$k', v)), Extras()).render(room);
    int cast(RgbaImage im) => (im.pixels[(100 * 400 + 100) * 4] - im.pixels[(100 * 400 + 100) * 4 + 2]).abs();
    debugPrint('tường lệch đỏ–lam: trước ${cast(room)}, sau ${cast(out)}');
    expect(cast(out), lessThan(cast(room) * .4));
    final g = findGray((room, e));
    debugPrint('vùng xám ${(g.share * 100).round()}% ảnh');
    expect(g.share, inInclusiveRange(.4, .8)); // tường là hai phần ba ảnh
  });

  testWidgets('mọi chuyển cảnh, hiệu ứng, kiểu chữ vẽ được bằng card đồ họa của máy', (t) async {
    final tmp = await getTemporaryDirectory();
    final a = File('${tmp.path}/a.jpg')..writeAsBytesSync(img.encodeJpg(_picture()));
    final b = File('${tmp.path}/b.jpg')..writeAsBytesSync(img.encodeJpg(img.adjustColor(_picture(), hue: 120)));
    await Future.wait([TransitionPainter.load(), EffectPainter.load()]);
    expect(TransitionPainter.ready && EffectPainter.ready, isTrue, reason: 'phải nạp được shader trong app');
    final s = VideoState();
    await s.addMedia([a.path, b.path]);
    expect(s.message, isNull);
    s.setMotion(ClipMotion.none);
    final cut = s.timeline.shots[1].start;
    final before = await _frame(s, cut - .4), after = await _frame(s, cut + .4);
    expect(_apart(before, after), greaterThan(8));
    for (final x in VideoTransition.values) {
      if (x == VideoTransition.cut) continue;
      s.setTransition(x);
      // Đầu và cuối phải là đúng hai cảnh, không lật ngược, không đen.
      expect(_apart(await _frame(s, cut - .6), before), lessThan(3), reason: '${x.label}: trước khi chuyển');
      expect(_apart(await _frame(s, cut + .6), after), lessThan(3), reason: '${x.label}: sau khi chuyển');
      final mid = await _frame(s, cut + .02);
      if (x != VideoTransition.black) expect(_bright(mid), greaterThan(70), reason: '${x.label}: giữa chừng bị đen');
      expect(_apart(mid, before) + _apart(mid, after), greaterThan(4), reason: x.label);
    }
    s.setTransition(VideoTransition.cut);
    for (final x in ClipEffect.values) {
      s.setEffect(x);
      final f = await _frame(s, .3);
      expect(_bright(f), greaterThan(70), reason: '${x.label} bị đen');
    }
    s.setEffect(ClipEffect.none);
    for (final x in NoteLook.values) {
      final n = s.addNote(x, 0);
      expect(_apart(await _frame(s, .8), before), greaterThan(.03), reason: '${x.label} không hiện');
      s.removeNote(n);
    }
    final id = s.id!;
    s.dispose();
    await Future<void>.delayed(const Duration(seconds: 1));
    await VideoProjects.delete(id);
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
    // Đường xuất không ghi khung thô ra máy phải chạy được, chip video thì tùy máy.
    debugPrint('chip mã hóa: ${await Chip.encoder(360, 640)}');
    final feed = (await Feed.open())!;
    final job = runFFmpeg(['-y', '-f', 'rawvideo', '-pixel_format', 'rgba', '-video_size', '64x64', '-framerate', '30', '-i', feed.url, '-c:v', 'libx264', '${tmp.path}/ong.mp4']);
    expect(await feed.ready(job), isTrue, reason: 'FFmpeg phải nối được vào app');
    for (var i = 0; i < 30; i++) {
      await feed.add(Uint8List(64 * 64 * 4));
    }
    await feed.close();
    expect((await job).$1, isTrue);
    expect((await probeMedia('${tmp.path}/ong.mp4'))!.seconds, closeTo(1, .1));
    z.dispose();
    await Future<void>.delayed(const Duration(seconds: 1));
    await VideoProjects.delete(id);
  });

  testWidgets('clip HDR như camera iPhone quay: vào app không bị nhạt màu', (t) async {
    final tmp = await getTemporaryDirectory(), p = '${tmp.path}/hdr.mp4';
    // Một màu da viết theo HLG / BT.2020.
    final (ok, log) = await runFFmpeg([
      '-y', '-f', 'lavfi', '-i', 'color=c=0xA19283:s=720x1280:r=30:d=2', //
      '-vf', 'format=gbrp,scale=out_color_matrix=bt2020:out_range=tv,format=yuv420p10le,setparams=range=tv:color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc', //
      '-c:v', 'libx265', '-preset', 'ultrafast', '-crf', '8', '-tag:v', 'hvc1', p,
    ]);
    expect(ok, isTrue, reason: log);
    expect((await probeMedia(p))!.hdr, Hdr.hlg);
    final fs = FrameStore(p, await Directory('${tmp.path}/hdr').create(), short: 540, quality: 2);
    await fs.ensure(0, 1);
    final c = img.decodeJpg(File(fs.file(3)!).readAsBytesSync())!.getPixel(200, 200);
    final (r, g, b) = hdrToSrgb(Hdr.hlg, 0xA1 / 255, 0x92 / 255, 0x83 / 255);
    debugPrint('HDR ra (${c.r}, ${c.g}, ${c.b}), đúng ra (${(r * 255).round()}, ${(g * 255).round()}, ${(b * 255).round()})');
    expect([(c.r - r * 255).abs(), (c.g - g * 255).abs(), (c.b - b * 255).abs()].every((d) => d < 9), isTrue);
    fs.close();
    if (!Platform.isIOS) return;

    // Bộ đổi màu của iPhone: ra clip thường, màu gần với cách tự tính ở trên.
    final own = await const CameraRoll().plain(p);
    expect(own, isNotNull, reason: 'máy phải đổi được clip HDR');
    final now = (await probeMedia(own!))!;
    debugPrint('iPhone đổi: ${now.codec} ${now.width}x${now.height} "${now.transfer}" "${now.space}" ${now.seconds} giây');
    expect((now.hdr, now.deep), (null, false));
    expect(now.seconds, closeTo(2, .2));
    final fs2 = FrameStore(own, await Directory('${tmp.path}/hdr2').create(), short: 540, quality: 2);
    await fs2.ensure(0, 1);
    final d = img.decodeJpg(File(fs2.file(3)!).readAsBytesSync())!.getPixel(200, 200);
    debugPrint('iPhone ra (${d.r}, ${d.g}, ${d.b})');
    // Máy ảo đổi ra hình tối: app phải nhận ra và không dùng bản đó.
    final same = await sameColours(p, own, 2), off = [(d.r - c.r).abs(), (d.g - c.g).abs(), (d.b - c.b).abs()].reduce((a, b) => a > b ? a : b);
    debugPrint('lệch nhiều nhất $off, dùng bản của máy: $same');
    if (off > 20) expect(same, isFalse);
    if (off < 8) expect(same, isTrue);
    fs2.close();
    File(own).deleteSync();
  });

  // Máy ảo không có camera: lưu vào Ảnh một video mang tên máy quay như camera ghi, và một video "tải về".
  testWidgets('Daily tự lấy video quay bằng camera trong thư viện của máy', skip: !Platform.isIOS, (t) async {
    const roll = CameraRoll();
    final access = await roll.access();
    debugPrint('quyền thư viện: ${access.name}');
    if (access != RollAccess.all) {
      markTestSkipped('máy ảo chưa cấp quyền thư viện');
      return;
    }
    final tmp = await getTemporaryDirectory(), start = DateTime.now().subtract(const Duration(minutes: 1));
    for (final (name, tags) in [
      ('taive', const <String>[]),
      ('quay', const ['-movflags', 'use_metadata_tags', '-metadata', 'com.apple.quicktime.make=Apple']),
    ]) {
      final p = '${tmp.path}/$name.mov';
      final (ok, log) = await runFFmpeg(['-y', '-f', 'lavfi', '-i', 'testsrc=s=360x640:r=30:d=2', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', ...tags, p]);
      expect(ok, isTrue, reason: log);
      await Gal.putVideo(p);
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    final clips = await roll.since(start);
    debugPrint('thư viện có ${clips.length} video: ${clips.map((c) => '${c.at} ${c.seconds}').join(', ')}');
    expect(clips.length, 2);
    final before = (await VideoProjects.list()).length;
    expect(await RollSync().run(), 1, reason: 'chỉ lấy video có tên máy quay');
    final all = await VideoProjects.list();
    expect(all.length, before + 1);
    final day = all.firstWhere((p) => p.daily != null);
    expect((day.count, day.cover != null), (1, true));
    expect(day.seconds, closeTo(2, .2));
    expect(await RollSync().run(), 0, reason: 'lần sau không thêm trùng');
    expect(tmp.listSync().where((f) => f.path.contains('whale_roll_')), isEmpty);
    await VideoProjects.delete(day.id);
  });
}

Future<Uint8List> _frame(VideoState s, double t) async {
  final rec = ui.PictureRecorder();
  s.composer().paint(ui.Canvas(rec), const ui.Size(180, 320), t);
  final im = await rec.endRecording().toImage(180, 320);
  final d = (await im.toByteData())!.buffer.asUint8List();
  im.dispose();
  return d;
}

/// Độ lệch màu trung bình (0..255).
double _apart(Uint8List a, Uint8List b) {
  var sum = 0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / a.length;
}

double _bright(Uint8List a) => a.fold(0, (x, v) => x + v) / a.length;

Future<List<VideoProjectInfo>> _after() async {
  await Future<void>.delayed(const Duration(seconds: 1));
  return VideoProjects.list();
}
