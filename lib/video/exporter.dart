import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;


import 'composer.dart';
import 'ffmpeg.dart';
import 'frames.dart';
import 'media.dart';
import 'music.dart';

class ExportCancelled implements Exception {}

/// Xuất video: vẽ từng khung bằng đúng bộ vẽ của bản xem trước, ghi RGBA thô theo từng đoạn 1 giây,
/// mã hóa mỗi đoạn H.264 (x264) song song với lúc vẽ đoạn sau, rồi ghép đoạn + nhạc thành MP4.
Future<String> exportVideo({
  required VideoComposer Function(Map<int, ui.Image> frames) composerFor,
  required double duration,
  required int width,
  required int height,
  required VideoMusic? music,
  required void Function(double progress) onProgress,
  bool Function()? isCancelled,
}) async {
  await ensureComposerResources();
  final tmp = await videoTempDir();
  final work = Directory('${tmp.path}/whale_export_${DateTime.now().microsecondsSinceEpoch}');
  await work.create(recursive: true);
  final total = math.max(1, (duration * videoFps).ceil());
  const seg = videoFps;
  final segments = <String>[];
  // Khung đủ nét của từng clip, tách dần theo chỗ đang vẽ và xóa khi qua rồi.
  final stores = <MediaSource, FrameStore>{};
  Future<ui.Image> exact(MediaSource s, double t) async {
    var fs = stores[s];
    if (fs == null) {
      final dir = await Directory('${work.path}/c${stores.length}').create();
      fs = stores[s] = FrameStore(s.path, dir, short: math.min(1080, math.min(width, height)), quality: 2, cube: await writeLook(dir, s.filter), maxChunks: 4);
    }
    await fs.ensure(t, t);
    final p = fs.file(FrameStore.indexOf(t));
    if (p == null) throw const FormatException('Không đọc được một đoạn clip.');
    return decodeFrame(p);
  }

  Future<void>? encoding;
  String? failure;

  Future<void> encode(String raw, String out) async {
    final (ok, log) = await runFFmpeg([
      '-y', '-f', 'rawvideo', '-pixel_format', 'rgba', '-video_size', '${width}x$height', '-framerate', '$videoFps', '-i', raw, //
      '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-maxrate', '9M', '-bufsize', '18M', '-pix_fmt', 'yuv420p', '-profile:v', 'high', '-g', '$videoFps', //
      '-f', 'mpegts', out,
    ]);
    File(raw).delete().ignore();
    if (!ok) failure = 'Mã hóa video lỗi: $log';
  }

  try {
    for (var start = 0; start < total; start += seg) {
      final n = math.min(seg, total - start);
      final raw = '${work.path}/s${segments.length}.raw';
      final sink = File(raw).openSync(mode: FileMode.write);
      for (var i = start; i < start + n; i++) {
        if (isCancelled?.call() == true) throw ExportCancelled();
        final t = i / videoFps;
        final base = composerFor(const {});
        final frames = <int, ui.Image>{};
        for (final e in base.needed(t).entries) {
          frames[e.key] = await exact(base.items[e.key].source, e.value);
        }
        final comp = frames.isEmpty ? base : composerFor(frames);
        final rec = ui.PictureRecorder();
        final canvas = ui.Canvas(rec);
        comp.paint(canvas, ui.Size(width.toDouble(), height.toDouble()), t);
        final pic = rec.endRecording();
        final im = await pic.toImage(width, height);
        pic.dispose();
        final bd = await im.toByteData(format: ui.ImageByteFormat.rawRgba);
        im.dispose();
        for (final f in frames.values) {
          f.dispose();
        }
        sink.writeFromSync(bd!.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes));
        onProgress(.9 * (i + 1) / total);
      }
      sink.closeSync();
      await encoding;
      if (failure != null) throw Exception(failure);
      final out = '${work.path}/s${segments.length}.ts';
      segments.add(out);
      encoding = encode(raw, out);
    }
    await encoding;
    if (failure != null) throw Exception(failure);
    if (isCancelled?.call() == true) throw ExportCancelled();

    final list = File('${work.path}/list.txt');
    await list.writeAsString(segments.map((p) => "file '${p.replaceAll('\\', '/')}'").join('\n'));
    final stamp = DateTime.now();
    final name = 'WhalePhoto_${stamp.year}${_two(stamp.month)}${_two(stamp.day)}_${_two(stamp.hour)}${_two(stamp.minute)}${_two(stamp.second)}.mp4';
    final out = '${work.path}/$name';
    final d = duration.toStringAsFixed(3);
    final args = ['-y', '-f', 'concat', '-safe', '0', '-i', list.path];
    if (music != null) {
      // Cắt lấy phần nhạc từ chỗ người dùng chọn, video dài hơn thì lặp lại đúng phần đó.
      final cut = '${work.path}/music.m4a';
      final (ok, log) = await runFFmpeg(['-y', '-ss', music.offset.toStringAsFixed(3), '-i', music.path, '-vn', '-t', math.min(duration, music.span).toStringAsFixed(3), '-c:a', 'aac', '-b:a', '192k', cut]);
      if (!ok) throw Exception('Cắt nhạc lỗi: $log');
      args.addAll(['-stream_loop', '-1', '-i', cut]);
    }
    args.addAll(['-t', d, '-map', '0:v:0']);
    if (music != null) {
      final fadeAt = math.max(0, duration - 1.2).toStringAsFixed(3);
      args.addAll(['-map', '1:a:0', '-c:a', 'aac', '-b:a', '192k', '-af', 'volume=${music.volume.toStringAsFixed(2)},afade=t=in:d=0.05,afade=t=out:st=$fadeAt:d=1.2']);
    }
    args.addAll(['-c:v', 'copy', '-movflags', '+faststart', out]);
    final (ok, log) = await runFFmpeg(args);
    if (!ok) throw Exception('Ghép nhạc lỗi: $log');
    for (final p in segments) {
      File(p).delete().ignore();
    }
    for (final s in stores.values) {
      s.close();
    }
    onProgress(1);
    return out;
  } catch (e) {
    await encoding?.catchError((_) {});
    if (e is ExportCancelled) {
      await cancelFFmpeg();
      work.delete(recursive: true).ignore();
    }
    rethrow;
  }
}

String _two(int v) => v.toString().padLeft(2, '0');
