import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../engine/filters.dart';
import '../engine/image_io.dart';
import '../engine/photo_file.dart';
import '../engine/pipeline.dart';
import '../widgets/text_layer.dart';
import 'ffmpeg.dart';

const videoExtensions = {'mp4', 'mov', 'm4v', '3gp', 'webm', 'mkv', 'avi'};
bool isVideoPath(String p) => videoExtensions.contains(p.split('.').last.toLowerCase());

/// Thời lượng tối đa lấy từ mỗi clip.
const maxClipSeconds = 8.0;
const videoFps = 30;

/// Một ảnh hoặc clip trong video, đã chuẩn bị sẵn theo bộ lọc của mẫu.
class MediaItem {
  MediaItem(this.path) : isVideo = isVideoPath(path);
  final String path;
  final bool isVideo;

  // Người dùng chỉnh cho riêng ảnh / clip này.
  String caption = '';
  int? beats; // độ dài cảnh (số phách); null = theo mẫu
  double focusX = 0, focusY = 0; // điểm lấy khung, -1..1
  double start = 0; // giây bắt đầu trong clip

  /// Độ dài dùng được của clip sau khi bỏ đoạn đầu.
  double get usable => isVideo ? math.max(0, seconds - start) : 0;

  int filter = -1;
  bool ready = false;
  String? error;

  // Ảnh tĩnh.
  ui.Image? image;

  // Clip: các khung đã tách ra JPEG.
  String? framesDir;
  int frameCount = 0;
  ui.Image? poster;
  final _cache = <int, ui.Image>{};
  final _loading = <int>{};
  void Function()? onFrame;

  double get seconds => isVideo ? frameCount / videoFps : 0;
  ui.Image? get cover => isVideo ? poster : image;

  int get width => cover?.width ?? 1;
  int get height => cover?.height ?? 1;

  /// Khung xem trước gần nhất với thời điểm [t] (giây tính từ đầu clip). Tự nạp trước vài khung kế tiếp.
  ui.Image? previewFrame(double t) {
    if (!isVideo) return image;
    if (frameCount == 0) return poster;
    final i = (t * videoFps).floor().clamp(0, frameCount - 1);
    for (var k = 0; k < 4; k++) {
      _request(math.min(frameCount - 1, i + k));
    }
    final hit = _cache[i];
    if (hit != null) return hit;
    // Lấy khung gần nhất đã có, tránh nháy.
    ui.Image? best;
    var bestD = 1 << 30;
    for (final e in _cache.entries) {
      final d = (e.key - i).abs();
      if (d < bestD) {
        bestD = d;
        best = e.value;
      }
    }
    return best ?? poster;
  }

  void _request(int i) {
    if (_cache.containsKey(i) || _loading.contains(i) || framesDir == null) return;
    _loading.add(i);
    _decode(_framePath(i), 640).then((im) {
      _loading.remove(i);
      _cache[i] = im;
      while (_cache.length > 24) {
        final k = _cache.keys.first;
        _cache.remove(k)?.dispose();
      }
      onFrame?.call();
    }).catchError((_) {
      _loading.remove(i);
    });
  }

  /// Khung đủ nét cho xuất video.
  Future<ui.Image> exactFrame(double t) {
    final i = (t * videoFps).floor().clamp(0, math.max(0, frameCount - 1)).toInt();
    return _decode(_framePath(i), null);
  }

  String _framePath(int i) => '$framesDir/f_${(i + 1).toString().padLeft(5, '0')}.jpg';

  void dispose() {
    image?.dispose();
    poster?.dispose();
    for (final im in _cache.values) {
      im.dispose();
    }
    _cache.clear();
    final d = framesDir;
    if (d != null) Directory(d).delete(recursive: true).ignore();
  }

  /// Chuẩn bị theo bộ lọc [filterIndex]: ảnh thì giải mã + áp lọc; clip thì tách khung bằng FFmpeg (lọc bằng lut3d).
  Future<void> prepare(int filterIndex) async {
    if (ready && filter == filterIndex) return;
    error = null;
    try {
      if (isVideo) {
        await _prepareVideo(filterIndex);
      } else {
        final im = await _loadPhoto(path, filterIndex);
        image?.dispose();
        image = im;
      }
      filter = filterIndex;
      ready = true;
    } catch (e) {
      error = '$e';
      rethrow;
    }
  }

  Future<void> _prepareVideo(int filterIndex) async {
    final tmp = await videoTempDir();
    final dir = Directory('${tmp.path}/whale_clip_${DateTime.now().microsecondsSinceEpoch}');
    await dir.create(recursive: true);
    final vf = ['fps=$videoFps', 'scale=1080:1080:force_original_aspect_ratio=increase:force_divisible_by=2'];
    if (filterIndex > 0) {
      final f = filters[filterIndex];
      final cube = File('${dir.path}/look.cube');
      await cube.writeAsString(ColorPipeline(f.params, f.extras).toCube(size: 25));
      final p = cube.path.replaceAll('\\', '/').replaceAll(':', r'\:');
      vf.add("lut3d=file='$p'");
    }
    final (ok, _) = await runFFmpeg([
      '-y', '-t', '$maxClipSeconds', '-i', path, '-an', //
      '-vf', vf.join(','), '-q:v', '3', '${dir.path}/f_%05d.jpg',
    ]);
    if (!ok) {
      await dir.delete(recursive: true);
      throw const FormatException('Không đọc được clip này.');
    }
    final n = dir.listSync().where((e) => e.path.endsWith('.jpg')).length;
    if (n == 0) throw const FormatException('Clip không có hình.');
    // Bỏ khung cũ.
    for (final im in _cache.values) {
      im.dispose();
    }
    _cache.clear();
    final old = framesDir;
    if (old != null) Directory(old).delete(recursive: true).ignore();
    framesDir = dir.path;
    frameCount = n;
    poster?.dispose();
    poster = await _decode(_framePath(0), 640);
  }
}

Future<ui.Image> _decode(String path, int? targetWidth) async {
  final bytes = await File(path).readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: targetWidth);
  final f = await codec.getNextFrame();
  codec.dispose();
  return f.image;
}

/// Đọc ảnh, xoay đúng chiều, thu về cạnh ngắn ~1200 px, áp bộ lọc.
Future<ui.Image> _loadPhoto(String path, int filterIndex) async {
  final (im, _, _) = await decodePhoto(await readPhotoBytes(path), maxSide: 2400);
  return toUiImage(await _filtered(im, filterIndex));
}

Future<RgbaImage> _filtered(RgbaImage src, int filterIndex) => Isolate.run(() {
      const short = 1200;
      final s = math.min(src.width, src.height);
      final im = s > short ? shrink(src, (math.max(src.width, src.height) * short / s).round()) : src;
      final lut = filterLut(filterIndex);
      if (lut == null) return im;
      final px = im.pixels;
      for (var i = 0; i < px.length; i += 4) {
        final o = lut.apply(px[i] / 255, px[i + 1] / 255, px[i + 2] / 255);
        px[i] = (o[0] * 255).round().clamp(0, 255);
        px[i + 1] = (o[1] * 255).round().clamp(0, 255);
        px[i + 2] = (o[2] * 255).round().clamp(0, 255);
      }
      return im;
    });
