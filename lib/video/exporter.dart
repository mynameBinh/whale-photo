import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'beauty.dart';
import 'chip.dart';
import 'composer.dart';
import 'ffmpeg.dart';
import 'frames.dart';
import 'look.dart';
import 'media.dart';
import 'music.dart';
import 'sound.dart';
import 'tone.dart';

class ExportCancelled implements Exception {}

/// Xuất video: vẽ từng khung bằng đúng bộ vẽ của bản xem trước, đưa thẳng vào bộ mã hóa H.264
/// (chip video trên iPhone, x264 trên máy khác), rồi ghép tiếng thành MP4.
Future<String> exportVideo({
  required VideoComposer Function(Map<int, ui.Image> frames) composerFor,
  required double duration,
  required int width,
  required int height,
  required VideoMusic? music,
  List<SoundClip> sounds = const [],
  bool duck = false,
  required void Function(double progress) onProgress,
  bool Function()? isCancelled,
}) async {
  await ensureComposerResources();
  final tmp = await videoTempDir();
  final work = Directory('${tmp.path}/whale_export_${DateTime.now().microsecondsSinceEpoch}');
  await work.create(recursive: true);
  final total = math.max(1, (duration * videoFps).ceil());
  final segments = <String>[];
  // Khung đủ nét của từng clip, tách dần theo chỗ đang vẽ và xóa khi qua rồi.
  final stores = <MediaSource, FrameStore>{};
  Future<ui.Image> exact(MediaSource s, double t) async {
    var fs = stores[s];
    if (fs == null) {
      final dir = await Directory('${work.path}/c${stores.length}').create();
      fs = stores[s] = FrameStore(s.path, dir, short: math.min(1080, math.min(width, height)), quality: 2, cube: await writeLook(dir, s.look ?? const VideoLook(0)), maxChunks: 4);
    }
    await fs.ensure(t, t);
    final p = fs.file(FrameStore.indexOf(t));
    if (p == null) throw const FormatException('Không đọc được một đoạn clip.');
    final im = await decodeFrame(p);
    stampFrame(im, FrameStore.indexOf(t) / videoFps);
    return im;
  }

  /// Vẽ khung thứ [i], trả về điểm ảnh RGBA.
  Future<Uint8List> draw(int i) async {
    if (isCancelled?.call() == true) throw ExportCancelled();
    final t = i / videoFps;
    final base = composerFor(const {});
    final frames = <int, ui.Image>{};
    for (final e in base.needed(t).entries) {
      frames[e.key] = await exact(base.items[e.key].source, e.value);
    }
    final comp = frames.isEmpty ? base : composerFor(frames);
    final rec = ui.PictureRecorder();
    comp.paint(ui.Canvas(rec), ui.Size(width.toDouble(), height.toDouble()), t);
    final pic = rec.endRecording();
    final im = await pic.toImage(width, height);
    pic.dispose();
    final bd = await im.toByteData(format: ui.ImageByteFormat.rawRgba);
    im.dispose();
    for (final f in frames.values) {
      f.dispose();
    }
    return bd!.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
  }

  final chip = await Chip.encoder(width, height);
  List<String> encode(String raw, String out, String? chip) => [
        '-y', '-f', 'rawvideo', '-pixel_format', 'rgba', '-video_size', '${width}x$height', '-framerate', '$videoFps', '-i', raw, '-vf', videoColours(chip != null ? 'nv12' : 'yuv420p'), //
        if (chip != null)
          ...Chip.encode(chip, width * height > 1500000 ? 9000000 : 5000000)
        else ...['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-maxrate', '9M', '-bufsize', '18M', '-pix_fmt', 'yuv420p', '-g', '$videoFps'], //
        '-profile:v', 'high', '-f', 'mpegts', out,
      ];

  /// Đường nhanh: đưa thẳng từng khung vào bộ mã hóa, không ghi dữ liệu thô ra bộ nhớ
  /// (một giây Full HD thô nặng gần 250 MB). Trả về false khi máy không chạy được kiểu này.
  Future<bool> stream(String out, String? chip) async {
    final feed = await Feed.open();
    if (feed == null) return false;
    var ended = false;
    final job = runFFmpeg(encode(feed.url, out, chip)).whenComplete(() => ended = true);
    try {
      if (!await feed.ready(job)) return false;
      for (var i = 0; i < total; i++) {
        final px = await draw(i);
        if (ended) return false;
        await feed.add(px);
        onProgress(.9 * (i + 1) / total);
      }
      await feed.close();
      return (await job).$1;
    } on IOException {
      return false; // bộ mã hóa tắt giữa chừng
    } finally {
      await feed.close();
      if (!ended) await job.timeout(const Duration(seconds: 20), onTimeout: () => (false, '')).catchError((_) => (false, ''));
    }
  }

  /// Đường chậm mà chắc: từng giây một, qua tệp tạm.
  Future<void>? encoding;
  Future<void> pieces() async {
    String? failure;
    Future<void> close(String raw, String out) async {
      final (ok, log) = await runFFmpeg(encode(raw, out, null));
      File(raw).delete().ignore();
      if (!ok) failure = 'Mã hóa video lỗi: $log';
    }

    const seg = videoFps;
    for (var start = 0; start < total; start += seg) {
      final raw = '${work.path}/s${segments.length}.raw';
      final sink = File(raw).openSync(mode: FileMode.write);
      try {
        for (var i = start; i < math.min(start + seg, total); i++) {
          sink.writeFromSync(await draw(i));
          onProgress(.9 * (i + 1) / total);
        }
      } finally {
        sink.closeSync();
      }
      await encoding;
      if (failure != null) throw Exception(failure);
      final out = '${work.path}/s${segments.length}.ts';
      segments.add(out);
      encoding = close(raw, out);
    }
    await encoding;
    if (failure != null) throw Exception(failure);
  }

  try {
    final whole = '${work.path}/hinh.ts';
    if (chip != null && await stream(whole, chip) || await stream(whole, null)) {
      segments.add(whole);
    } else {
      await pieces();
    }
    if (isCancelled?.call() == true) throw ExportCancelled();

    final list = File('${work.path}/list.txt');
    await list.writeAsString(segments.map((p) => "file '${p.replaceAll('\\', '/')}'").join('\n'));
    final stamp = DateTime.now();
    final name = 'WhalePhoto_${stamp.year}${_two(stamp.month)}${_two(stamp.day)}_${_two(stamp.hour)}${_two(stamp.minute)}${_two(stamp.second)}.mp4';
    final out = '${work.path}/$name';
    final args = ['-y', '-f', 'concat', '-safe', '0', '-i', list.path];
    final song = '${work.path}/sound.m4a';
    final hasSound = await mixSound(sounds, music, duration: duration, out: song, duck: duck);
    if (hasSound) args.addAll(['-i', song]);
    args.addAll(['-t', duration.toStringAsFixed(3), '-map', '0:v:0', if (hasSound) ...['-map', '1:a:0', '-c:a', 'copy'], '-c:v', 'copy', '-movflags', '+faststart', out]);
    final (ok, log) = await runFFmpeg(args);
    if (!ok) throw Exception('Ghép tiếng lỗi: $log');
    for (final s in stores.values) {
      s.close();
    }
    // Chỉ giữ lại video đã xong; bảng Xuất xóa nốt khi người dùng rời đi.
    for (final f in work.listSync().whereType<File>()) {
      if (!f.path.endsWith('.mp4')) f.delete().ignore();
    }
    onProgress(1);
    return out;
  } catch (e) {
    await encoding?.catchError((_) {});
    if (e is ExportCancelled) await cancelFFmpeg();
    for (final s in stores.values) {
      s.close();
    }
    work.delete(recursive: true).ignore();
    rethrow;
  }
}

String _two(int v) => v.toString().padLeft(2, '0');
