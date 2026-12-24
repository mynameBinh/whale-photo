import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../engine/image_io.dart';
import '../engine/photo_file.dart';
import '../engine/pipeline.dart';
import '../widgets/text_layer.dart';
import 'beauty.dart';
import 'chip.dart';
import 'ffmpeg.dart';
import 'frames.dart';
import 'look.dart';
import 'effects.dart';
import 'scenes.dart';
import 'speed.dart';
import 'transitions.dart';

export 'frames.dart' show videoFps;

const videoExtensions = {'mp4', 'mov', 'm4v', '3gp', 'webm', 'mkv', 'avi'};
bool isVideoPath(String p) => videoExtensions.contains(p.split('.').last.toLowerCase());

/// Cảnh ngắn nhất trên dòng thời gian (giây).
const minShotSeconds = .2;

/// Khung xem trước của mọi clip đang mở: nhiều nhất 24 khúc 2 giây nằm trên bộ nhớ máy, khoảng một phút hình.
final previewFrames = FrameBudget(24);

/// Tệp ảnh / clip gốc cùng những gì đã giải mã. Nhiều cảnh cắt từ một clip dùng chung một nguồn.
class MediaSource {
  MediaSource(this._path) : isVideo = isVideoPath(_path);
  String _path;
  String get path => _path;
  final bool isVideo;

  /// Màu đang áp trên hình đã đọc. Null khi chưa đọc.
  VideoLook? look;
  bool ready = false;
  String? error;

  /// Thời lượng của clip (giây), 0 khi chưa đọc hoặc là ảnh.
  double total = 0;

  /// Những gì đọc được từ tệp clip (null khi chưa đọc).
  MediaInfo? info;

  /// Clip có tiếng.
  bool hasAudio = false;

  ui.Image? _image; // ảnh tĩnh, hoặc khung đầu của clip
  ui.Image? get cover => _image;

  FrameStore? frames;

  /// Mặt, dáng người trong clip và lớp trang điểm đã tính.
  late final beauty = _beauty = BeautyStudio(this);
  BeautyStudio? _beauty;
  final _cache = <int, ui.Image>{};
  final _loading = <int>{};
  bool _closed = false;
  Future<void> _tail = Future.value();

  /// Thay tệp gốc bằng bản gọn của chính nó: hình và thời lượng như cũ nên khung đã tách vẫn dùng được.
  void moveTo(String to) {
    _path = to;
    if (info case final i?) Chip.know(to, MediaInfo(i.seconds, hasVideo: true, hasAudio: i.hasAudio, codec: Platform.isAndroid ? 'h264' : i.codec, deep: i.deep));
    frames?.path = to;
  }

  /// Lần vẽ gần nhất chưa có đúng khung cần: khung mới tới thì phải vẽ lại.
  bool _short = false;

  /// Gọi khi có thêm khung để vẽ lại.
  void Function()? onFrame;

  /// Ảnh nhỏ rải đều suốt clip, cho dải phim trên timeline.
  List<ui.Image?> thumbs = const [];

  bool readyFor(VideoLook want) => ready && look == want;

  /// Khung xem trước gần nhất với thời điểm [t] của clip. Tự nạp trước vài khung kế tiếp.
  /// [step]: mỗi khung hình của video đi mấy khung của clip (tốc độ).
  ui.Image? frame(double t, {double step = 1}) {
    final fs = frames;
    if (!isVideo || fs == null) return _image;
    final i = FrameStore.indexOf(math.min(t, math.max(0, total - 1 / videoFps)));
    _short = true;
    if (!fs.has(i / videoFps)) return thumbAt(t);
    for (var k = 0; k < 4; k++) {
      final j = i + (k * step).round();
      if (fs.has(j / videoFps)) _request(fs, j);
    }
    final hit = _cache[i];
    if (hit != null) {
      _short = false;
      return hit;
    }
    // Lấy khung gần nhất đã có, tránh nháy.
    ui.Image? best;
    var bestD = videoFps; // xa hơn 1 giây thì thà dùng ảnh nhỏ đúng chỗ
    for (final e in _cache.entries) {
      final d = (e.key - i).abs();
      if (d < bestD) {
        bestD = d;
        best = e.value;
      }
    }
    return best ?? thumbAt(t);
  }

  void _request(FrameStore fs, int i) {
    if (_cache.containsKey(i) || _loading.contains(i)) return;
    final p = fs.file(i);
    if (p == null) return;
    _loading.add(i);
    decodeFrame(p).then((im) {
      _loading.remove(i);
      if (_closed || frames != fs) return im.dispose();
      stampFrame(im, i / videoFps);
      _cache[i] = im;
      while (_cache.length > 16) {
        _cache.remove(_cache.keys.first)?.dispose();
      }
      if (_short) onFrame?.call();
    }).catchError((_) {
      _loading.remove(i);
    });
  }

  ui.Image? thumbAt(double t) {
    if (thumbs.isEmpty || total <= 0) return _image;
    final i = (t / total * thumbs.length).floor().clamp(0, thumbs.length - 1);
    for (var d = 0; d < thumbs.length; d++) {
      if (i - d >= 0 && thumbs[i - d] != null) return thumbs[i - d];
      if (i + d < thumbs.length && thumbs[i + d] != null) return thumbs[i + d];
    }
    return _image;
  }

  /// Lấy ảnh nhỏ cho dải phim: mỗi ảnh nhảy thẳng tới khung chính gần đó nên nhanh cả với clip dài.
  Future<void> loadThumbs({bool Function()? stop}) async {
    if (!isVideo || total <= 0) return;
    if (thumbs.isEmpty) thumbs = List.filled(total.ceil().clamp(4, 24), null);
    final tmp = await videoTempDir();
    for (var i = 0; i < thumbs.length; i++) {
      if (_closed || (stop?.call() ?? false)) return;
      if (thumbs[i] != null) continue;
      final im = await _still(tmp, (i + .5) * total / thumbs.length, 120, null, exact: false);
      if (im == null) continue;
      if (_closed) return im.dispose();
      thumbs[i] = im;
      onFrame?.call();
    }
  }

  /// Khung rõ nét ở giây [t], cạnh ngắn [short], đúng màu đang áp.
  Future<ui.Image?> still(double t, int short) async => _still(await videoTempDir(), t, short, frames?.cube);

  Future<ui.Image?> _still(Directory tmp, double t, int short, String? cube, {bool exact = true}) async {
    final f = File('${tmp.path}/whale_still_${DateTime.now().microsecondsSinceEpoch}.jpg');
    List<String> pick(List<String> how) => [
      '-y', ...how, if (!exact) '-noaccurate_seek', '-ss', t.toStringAsFixed(3), '-i', path, '-an', //
      '-frames:v', '1', '-vf', lookFilter(short, cube).replaceFirst('fps=$videoFps,', ''), '-q:v', '4', f.path,
    ];
    final (ok, _) = await Chip.read(path, pick);
    if (!ok || !f.existsSync()) return null;
    try {
      return await decodeFrame(f.path);
    } finally {
      f.delete().ignore();
    }
  }

  /// Chuẩn bị theo màu [want]: ảnh thì giải mã + áp màu; clip thì đọc thời lượng và khung đầu.
  Future<void> prepare(VideoLook want) {
    final next = _tail.catchError((_) {}).then((_) => _prepare(want));
    _tail = next;
    return next;
  }

  Future<void> _prepare(VideoLook want) async {
    if (readyFor(want) || _closed) return;
    error = null;
    try {
      final im = isVideo ? await _openVideo(want) : await _loadPhoto(path, want);
      if (_closed) return im.dispose();
      _image?.dispose();
      stampFrame(im, 0);
      _image = im;
      look = want;
      ready = true;
    } catch (e) {
      error = '$e';
      rethrow;
    }
  }

  Future<ui.Image> _openVideo(VideoLook want) async {
    if (total <= 0) {
      final info = this.info = await probeMedia(path);
      if (info == null || !info.hasVideo || info.seconds <= 0) throw const FormatException('Không đọc được clip này.');
      Chip.know(path, info);
      total = info.seconds;
      hasAudio = info.hasAudio;
    }
    final tmp = await videoTempDir();
    final dir = Directory('${tmp.path}/whale_clip_${DateTime.now().microsecondsSinceEpoch}');
    await dir.create(recursive: true);
    final cube = await writeLook(dir, want);
    final first = await _still(tmp, 0, 720, cube);
    if (first == null) {
      dir.delete(recursive: true).ignore();
      throw const FormatException('Không đọc được clip này.');
    }
    _clearFrames();
    frames = FrameStore(path, dir, short: 540, quality: 5, cube: cube, budget: previewFrames);
    // Màn đã đóng trong lúc mở clip: không giữ lại gì.
    if (_closed) _clearFrames();
    return first;
  }

  void _clearFrames() {
    for (final im in _cache.values) {
      im.dispose();
    }
    _cache.clear();
    _loading.clear();
    frames?.close();
    frames = null;
  }

  void dispose() {
    _closed = true;
    _beauty?.dispose();
    _image?.dispose();
    for (final im in thumbs) {
      im?.dispose();
    }
    thumbs = const [];
    _clearFrames();
  }
}

/// Một cảnh trong video: ảnh hoặc một đoạn của clip, kèm chỉnh riêng của người dùng.
class MediaItem {
  MediaItem(String path, {MediaSource? source}) : source = source ?? MediaSource(path);
  final MediaSource source;

  String caption = '';
  int? beats; // độ dài cảnh theo phách; null = theo mẫu
  double focusX = 0, focusY = 0; // điểm lấy khung, -1..1
  double start = 0; // giây bắt đầu trong clip

  /// Độ dài trên timeline người dùng tự đặt (giây). Null = tự khớp theo nhịp.
  double? length;

  /// Kiểu ghép của cảnh (chỉ ảnh đứng đầu cảnh mang giá trị này) và có chung cảnh với ảnh liền trước không.
  SceneLayout layout = SceneLayout.full;
  bool joined = false;

  /// Chuyển từ cảnh trước vào cảnh này. Null = theo kiểu chung của video.
  VideoTransition? enter;
  double? enterSeconds;

  double speed = 1; // tốc độ đều
  SpeedCurve curve = SpeedCurve.none; // nhấn nhá trong clip

  ClipEffect effect = ClipEffect.none;
  double effectAmount = .8;
  ClipMotion motion = ClipMotion.none;

  double zoom = 1; // phóng thêm trong khung
  bool flip = false;

  double volume = 1; // tiếng gốc của clip
  bool clean = false; // lọc ồn, làm rõ giọng

  /// Trang điểm, nắn mặt, nắn dáng: cùng khóa với chỉnh ảnh ("makeup.lip", "shape.waist", "makeup.@1.lip"…).
  ParamMap beauty = {};

  /// Lúc quay (clip quay trong app), để điền giờ vào chữ.
  DateTime? shotAt;

  String get path => source.path;
  bool get isVideo => source.isVideo;
  bool get ready => source.ready;
  ui.Image? get cover => source.cover;
  int get width => cover?.width ?? 1;
  int get height => cover?.height ?? 1;

  /// Một giây trên timeline ăn trung bình chừng này giây của clip.
  double get rate => isVideo ? speed * curve.mean : 1;

  /// Độ dài còn dùng được (giây trên timeline) của clip kể từ [start].
  double get usable => isVideo ? math.max(0, source.total - start) / rate : double.infinity;

  bool get edited =>
      caption.isNotEmpty || beats != null || length != null || focusX != 0 || focusY != 0 || start > 0 || speed != 1 || curve != SpeedCurve.none || effect != ClipEffect.none || motion != ClipMotion.none || zoom != 1 || flip || clean || volume != 1 || beautyOn(beauty);

  /// Thời điểm trong clip khi cảnh đã chạy [local] giây; hết đoạn chọn thì đứng ở khung cuối.
  /// [slack] giây lấy dư hai đầu, để lúc chuyển cảnh hình vẫn chạy chứ không đứng.
  double clipTime(double local, {double slack = 0}) {
    final len = length ?? usable, end = math.min(source.total, start + len * rate);
    double at;
    if (local <= 0 || len <= 0) {
      at = start + local * rate;
    } else if (local >= len) {
      at = end + (local - len) * rate;
    } else {
      at = start + curve.progress(local / len) * (end - start);
    }
    final lo = math.max(0.0, start - slack), hi = math.min(source.total, end + slack) - 1 / videoFps;
    return math.max(0, math.max(lo, math.min(at, hi)));
  }

  ui.Image? previewFrame(double local, {double slack = 0}) => source.frame(clipTime(local, slack: slack), step: rate);

  MediaItem copy() => MediaItem(path, source: source)
    ..caption = caption
    ..beats = beats
    ..focusX = focusX
    ..focusY = focusY
    ..start = start
    ..length = length
    ..layout = layout
    ..joined = joined
    ..enter = enter
    ..enterSeconds = enterSeconds
    ..speed = speed
    ..curve = curve
    ..effect = effect
    ..effectAmount = effectAmount
    ..motion = motion
    ..zoom = zoom
    ..flip = flip
    ..volume = volume
    ..clean = clean
    ..beauty = Map.of(beauty)
    ..shotAt = shotAt;

  Map<String, dynamic> toJson() => {
        if (caption.isNotEmpty) 'caption': caption,
        if (beats != null) 'beats': beats,
        if (focusX != 0) 'focusX': focusX,
        if (focusY != 0) 'focusY': focusY,
        if (start != 0) 'start': start,
        if (length != null) 'length': length,
        'layout': layout.name,
        if (joined) 'joined': true,
        if (enter != null) 'enter': enter!.name,
        if (enterSeconds != null) 'enterSeconds': enterSeconds,
        if (speed != 1) 'speed': speed,
        if (curve != SpeedCurve.none) 'curve': curve.name,
        if (effect != ClipEffect.none) 'effect': effect.name,
        if (effect != ClipEffect.none) 'effectAmount': effectAmount,
        if (motion != ClipMotion.none) 'motion': motion.name,
        if (zoom != 1) 'zoom': zoom,
        if (flip) 'flip': true,
        if (volume != 1) 'volume': volume,
        if (clean) 'clean': true,
        if (beauty.isNotEmpty) 'beauty': beauty,
        if (shotAt != null) 'shotAt': shotAt!.millisecondsSinceEpoch,
      };

  void readJson(Map<String, dynamic> m) {
    double? n(String k) => (m[k] as num?)?.toDouble();
    caption = m['caption'] as String? ?? '';
    beats = m['beats'] as int?;
    focusX = n('focusX') ?? 0;
    focusY = n('focusY') ?? 0;
    start = n('start') ?? 0;
    length = n('length');
    layout = SceneLayout.values.asNameMap()[m['layout']] ?? SceneLayout.full;
    joined = m['joined'] as bool? ?? false;
    enter = VideoTransition.values.asNameMap()[m['enter']];
    enterSeconds = n('enterSeconds');
    speed = (n('speed') ?? 1).clamp(.1, 10).toDouble();
    curve = SpeedCurve.values.asNameMap()[m['curve']] ?? SpeedCurve.none;
    effect = ClipEffect.values.asNameMap()[m['effect']] ?? ClipEffect.none;
    effectAmount = n('effectAmount') ?? .8;
    motion = ClipMotion.values.asNameMap()[m['motion']] ?? ClipMotion.none;
    zoom = (n('zoom') ?? 1).clamp(1, 6).toDouble();
    flip = m['flip'] as bool? ?? false;
    volume = n('volume') ?? 1;
    clean = m['clean'] as bool? ?? false;
    beauty = {for (final e in (m['beauty'] as Map? ?? const {}).entries) e.key as String: (e.value as num).toDouble()};
    shotAt = switch (m['shotAt']) { final int v => DateTime.fromMillisecondsSinceEpoch(v), _ => null };
  }
}

Future<ui.Image> decodeFrame(String path) async {
  final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
  final f = await codec.getNextFrame();
  codec.dispose();
  return f.image;
}

/// Đọc ảnh, xoay đúng chiều, thu về cạnh ngắn ~1200 px, áp bộ lọc.
Future<ui.Image> _loadPhoto(String path, VideoLook want) async {
  final (im, _, _) = await decodePhoto(await readPhotoBytes(path), maxSide: 2400);
  return toUiImage(await _filtered(im, want));
}

Future<RgbaImage> _filtered(RgbaImage src, VideoLook want) => Isolate.run(() {
      const short = 1200;
      final s = math.min(src.width, src.height);
      final im = s > short ? shrink(src, (math.max(src.width, src.height) * short / s).round()) : src;
      final lut = want.table();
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
