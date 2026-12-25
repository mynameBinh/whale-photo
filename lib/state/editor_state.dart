import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../engine/ai/cloud.dart';
import '../engine/ai/heal.dart';
import '../engine/ai/inpaint.dart';
import '../engine/ai/makeup.dart';
import '../engine/ai/people.dart';
import '../engine/ai/mask_parts.dart';
import '../engine/ai/models.dart';
import '../engine/ai/raster.dart';
import '../engine/ai/region.dart';
import '../engine/ai/reshape.dart';
import '../engine/ai/select.dart';
import '../engine/ai/skin.dart';
import '../engine/ai/spatial.dart';
import '../engine/ai/suggest.dart';
import '../engine/ai/view_map.dart';
import '../engine/ai/vision.dart';
import '../engine/auto.dart';
import '../engine/white_balance.dart';
import '../engine/filters.dart';
import '../engine/image_io.dart';
import '../engine/live_look.dart';
import '../engine/measure.dart';
import '../engine/photo_file.dart';
import '../engine/pipeline.dart';
import '../engine/xmp.dart';
import '../model/tools.dart';
import '../widgets/text_layer.dart';
import 'edits_store.dart';

part 'beauty_state.dart';

/// Kết quả trung gian của một lần vẽ, giữ lại để lần kéo sau chỉ chạy bước bị đổi.
class _Stages {
  String? detailKey, geoKey;
  RgbaImage? detail, geo;
}

/// Một ảnh trong lô. Chỉ ảnh đang mở và vài ảnh vừa xem giữ bản xem trước trong bộ nhớ;
/// các ảnh khác chỉ giữ ảnh nhỏ.
class Photo {
  Photo(this.path) : name = path.split(RegExp(r'[/\\]')).last;
  final String path, name;
  LoadedPhoto? loaded;
  RgbaImage? rendered;
  String? error;
  ParamMap params = {};
  Extras extras = Extras();
  final List<(ParamMap, Extras)> undo = [], redo = [];
  DateTime edited = DateTime.now();

  /// Ảnh nhỏ gốc và ảnh nhỏ đã chỉnh (hiện ở trang chủ, dải ảnh).
  RgbaImage? baseThumb, thumb;

  /// Kết quả AI (mặt, khung người); null = chưa phân tích.
  Analysis? ai;

  /// Bộ nhận diện và các miếng vá mà nền sau đầu đã được vẽ lại theo.
  (Analysis, int)? backdropFor;
  Future<void>? backdropJob;
  bool analyzing = false;

  /// Người đang chỉnh trong ảnh nhiều người. Null khi chỉnh tất cả ([everyone]) hoặc chưa chọn ai.
  int? person;
  bool everyone = false;
  Illuminant? _light;

  /// [rendered] đang là cả khung (chưa cắt), dùng khi mở công cụ Cắt.
  bool wholeFrame = false;

  /// [rendered] chưa phản ánh chỉnh sửa mới nhất.
  bool stale = true;
  Future<void>? _loading;
  RgbaImage? _half;
  _Stages _full = _Stages(), _draft = _Stages();

  /// Trả bộ nhớ của ảnh không xem nữa (giữ ảnh nhỏ và mọi chỉnh sửa).
  void release() {
    loaded = null;
    rendered = null;
    _half = null;
    _full = _Stages();
    _draft = _Stages();
    stale = true;
  }

  /// Các công cụ đã dùng (hiện chấm màu trên ảnh nhỏ).
  Set<String> get touchedTools {
    final s = <String>{};
    params.forEach((k, v) {
      final id = k.split('.').first;
      if (!tools.any((t) => t.id == id) || k.contains('.c_') || k.contains('.s_') || k.endsWith('.own') || k == 'blemish.moles' || maskTools.contains(id)) return;
      if (v != _defaultOf(k)) s.add(id);
    });
    if (extras.match != null && (params['match.strength'] ?? 0) > 0) s.add('match');
    if (extras.patches.isNotEmpty) s.add('erase');
    if (extras.heals.isNotEmpty) s.add('blemish');
    if (extras.paints.isNotEmpty) s.add('makeup');
    return s;
  }
}

double _defaultOf(String key) {
  final parts = key.split('.');
  if (parts.length != 2) return 0;
  try {
    return toolById(parts[0]).allSliders.firstWhere((s) => s.id == parts[1]).def;
  } catch (_) {
    return 0;
  }
}

class UserPreset {
  UserPreset(this.name, this.params, this.extras, {this.mine = false, this.swatch = 0xFFB9B2A7, this.full = false});
  final String name;

  /// Preset có cả đường cong / trộn màu / màu theo vùng (vd. nhập từ .xmp).
  final bool full;
  final ParamMap params;
  final Extras extras;

  /// Do người dùng tạo hoặc nhập (được lưu lại, xóa được).
  final bool mine;
  final int swatch;
}

class EditorState extends ChangeNotifier {
  final List<Photo> photos = [];
  int current = -1;
  final Set<int> selected = {};

  /// Mobile: tab đang mở và công cụ đang chọn trong từng tab.
  ToolGroup group = ToolGroup.adjust;
  final Map<ToolGroup, int> toolInGroup = {};

  /// Desktop: công cụ đang mở trong panel (null = thu gọn hết).
  String? openTool = 'norm';
  final Map<String, int> modeOf = {};
  bool showOriginal = false;
  bool busy = false;
  String? message;

  RgbaImage? reference;
  String? referenceKey;
  final List<RefPhoto> refs = [];
  bool _refsLoaded = false;

  // Làm đẹp (phần xử lý ở beauty_state.dart).
  final Map<String, String> beautyItem = {};
  final BrushSet brush = BrushSet();

  /// Đường kính cọ chấm trên màn hình.
  double healSize = 30;
  double? sizing;
  final List<LiveStroke> live = [];
  int _healTry = 0, _healTryOf = -1;
  ViewMap? _viewMap;
  String? _viewMapKey;

  LightReading? light;
  (ParamMap, Extras)? clipboard;

  final List<UserPreset> presets = [
    UserPreset('Gốc', {}, Extras(), swatch: 0xFFB9B2A7),
    UserPreset('Ấm nắng', {'norm.temp': 600, 'basic.vibrance': 15, 'basic.contrast': 8}, Extras(), swatch: 0xFFD2B48F),
    UserPreset('Lạnh trong', {'norm.temp': -500, 'basic.highlights': -15, 'basic.saturation': -8}, Extras(), swatch: 0xFF9FB2BF),
    UserPreset('Tương phản mạnh', {'basic.contrast': 30, 'basic.blacks': -15, 'basic.clarity': 15}, Extras(), swatch: 0xFF7D8A7A),
  ];
  int presetIndex = 0;

  Photo? get photo => current >= 0 && current < photos.length ? photos[current] : null;

  ToolDef get mobileTool {
    final list = toolsIn(group);
    if (list.isEmpty) return tools.first;
    return list[(toolInGroup[group] ?? 0).clamp(0, list.length - 1)];
  }

  int modeFor(String toolId) => modeOf[toolId] ?? 0;

  double value(String tool, SliderDef s) {
    final p = photo?.params;
    if (p == null) return s.def;
    return (isPersonal(tool, s.id) && who != null ? paramsFor(p, tool, who) : p)['$tool.${s.id}'] ?? s.def;
  }

  // ── Ảnh ──
  /// Thêm ảnh vào lô và mở ảnh đầu tiên vừa thêm. Xong ngay khi ảnh đã vào danh sách;
  /// việc đọc ảnh chạy tiếp phía sau.
  Future<void> addPhotos(List<String> paths) async {
    if (paths.isEmpty) return;
    _copying++;
    try {
      paths = await _keepCopies(paths);
    } finally {
      _copying--;
    }
    final start = photos.length;
    final added = [for (final p in paths) Photo(p)];
    photos.addAll(added);
    unawaited(open(start).then((_) => _loadThumbs(added)));
  }

  /// Đọc ảnh nhỏ cho các ảnh chưa có, mỗi lúc hai ảnh.
  Future<void> _loadThumbs(List<Photo> list) async {
    final queue = [for (final ph in list) if (ph.baseThumb == null && ph.error == null) ph];
    if (queue.isEmpty) return;
    Directory? thumbs;
    try {
      thumbs = Directory('${(await _appDir()).path}/thumbs');
    } catch (_) {}
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final ph = queue.removeAt(0);
        if (ph.baseThumb != null || !photos.contains(ph)) continue;
        try {
          ph.baseThumb = await loadThumb(ph.path, keep: thumbs);
          await _thumbFromBase(ph);
        } catch (e) {
          ph.error = _loadError(ph, e);
        }
        notifyListeners();
      }
    }

    await Future.wait([worker(), worker()]);
  }

  static String _loadError(Photo ph, Object e) => e is UnsupportedError ? '${e.message}' : 'Không mở được ${ph.name}. Tệp có thể bị hỏng hoặc đã bị xóa.';

  /// Ảnh nhỏ đã chỉnh, tính từ ảnh nhỏ gốc (ảnh không mở vẫn hiện đúng chỉnh sửa vừa dán).
  Future<void> _thumbFromBase(Photo ph) async {
    final base = ph.baseThumb;
    if (base == null) return;
    try {
      ph.thumb = await renderPreview(await renderGeometry(base, ph.params), ph.params, ph.extras);
    } catch (_) {
      ph.thumb = base;
    }
  }

  Future<void> _ensureLoaded(Photo ph) => ph._loading ??= () async {
        try {
          if (ph.loaded == null) {
            ph.loaded = await loadPhoto(ph.path);
            ph.error = null;
            ph.baseThumb ??= await _shrinkBg(ph.loaded!.preview, thumbMaxSide);
            ph.thumb ??= ph.baseThumb;
          }
        } catch (e) {
          ph.error = _loadError(ph, e);
        } finally {
          ph._loading = null;
        }
      }();

  /// Ảnh vừa xem, mới nhất ở cuối. Giữ 3 ảnh trong bộ nhớ để chuyển qua lại là có ngay.
  final List<Photo> _recent = [];
  void _keepRecent(Photo ph) {
    _recent
      ..remove(ph)
      ..add(ph);
    while (_recent.length > 3) {
      _recent.removeAt(0).release();
    }
  }

  /// Máy báo thiếu bộ nhớ: chỉ giữ ảnh đang xem.
  void trimMemory() {
    for (final ph in _recent) {
      if (!identical(ph, photo)) ph.release();
    }
    _recent.removeWhere((ph) => !identical(ph, photo));
    presetPreviews.clear();
  }

  /// Rời màn chỉnh ảnh: đóng công cụ đang mở để trang chủ hiện đúng ảnh đã cắt.
  void leaveEditor() {
    closeMobileTool();
    if (openTool == 'crop') toggleOpen('crop');
  }

  /// Chạy AI tìm mặt / khung người cho ảnh (một lần).
  Future<Analysis?> _analyze(Photo ph) async {
    if (ph.ai != null) return ph.ai;
    if (ph.analyzing) {
      while (ph.analyzing) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
      return ph.ai;
    }
    final had = ph.loaded != null;
    await _ensureLoaded(ph);
    final pv = ph.loaded?.preview;
    if (pv == null || _disposed) return null;
    ph.analyzing = true;
    notifyListeners();
    try {
      ph.ai = await AiModels.instance.analyze(pv);
    } catch (_) {
      ph.ai = Analysis(problem: 'lỗi không rõ');
    } finally {
      ph.analyzing = false;
    }
    if (!had && !_recent.contains(ph)) ph.release();
    if (identical(ph, photo) && _usesAi(ph.params)) {
      _schedule(ph);
    } else {
      notifyListeners();
    }
    return ph.ai;
  }

  /// Vẽ lại nền sau đầu, một lần cho mỗi ảnh, để nắn đầu mặt mà nền không méo.
  Future<void> _drawBackdrop(Photo ph) async {
    final ai = ph.ai, pv = ph.loaded?.preview;
    if (ai == null || pv == null) return;
    if (!edgeShapeOn(ph.params) && (ai.pose == null || !outlineShapeOn(ph.params))) return;
    final patches = ph.extras.patches, key = Object.hashAll(patches);
    if (ph.backdropFor == (ai, key)) return ph.backdropJob;
    ph.backdropFor = (ai, key);
    return ph.backdropJob = () async {
      try {
        final base = patches.isEmpty ? pv : await compute(_withPatches, (pv, patches));
        final drawn = await AiModels.instance.behind(ai, base);
        if (drawn == null) return;
        if (ph.backdropFor != (ai, key)) return;
        ai
          ..backdrop = drawn.$1
          ..matte = drawn.$2;
      } catch (_) {
        return; // Không vẽ được thì vẫn nắn, nền bù bằng cách kéo giãn.
      }
      if (!_disposed && identical(ph, photo)) _schedule(ph);
    }();
  }

  /// Chỉnh sửa này có cần biết mặt / dáng người không.
  static bool _usesAi(ParamMap p) => p.entries.any((e) => e.value != 0 && const {'skin', 'blemish', 'makeup', 'shape', 'bokeh'}.contains(e.key.split('.').first));

  /// Độ sáng mặt người chính, để các nút Tự động về sáng tối ưu tiên khuôn mặt. null = không có mặt.
  Future<double?> _faceLight(Photo ph) async {
    final a = await _needAi(ph), pv = ph.loaded?.preview;
    if (a == null || !a.hasFace || pv == null) return null;
    return compute(_faceOf, (pv, a));
  }

  Future<Analysis?> _needAi(Photo ph) async {
    // Lần trước bộ nhận diện chạy hỏng (không phải ảnh không có người): thử lại.
    if (ph.ai?.problem != null) ph.ai = null;
    return ph.ai ?? await _analyze(ph);
  }

  Future<void> open(int i) async {
    if (i < 0 || i >= photos.length) return;
    current = i;
    grayPicking = false;
    grayAt = null;
    final ph = photos[i];
    _dropMask();
    selectedText = null;
    live.clear();
    _healTryOf = -1;
    _dropLook();
    unawaited(LiveLook.load());
    // Đang mở một công cụ mà chuyển ảnh: Hủy chỉ trả lại ảnh mới.
    if (activeTool != null) _session = (Map.of(ph.params), ph.extras.copy());
    _keepRecent(ph);
    light = null;
    notifyListeners();
    await _ensureLoaded(ph);
    if (!identical(ph, photo)) return;
    final pv = ph.loaded?.preview;
    if (pv == null) {
      notifyListeners();
      return;
    }
    if (ph.stale || ph.rendered == null) await _render(ph);
    final l = await _lightOf(ph);
    if (!identical(ph, photo)) return;
    light = describeLight(l);
    notifyListeners();
    // Tìm mặt sẵn để công cụ làm đẹp phản hồi ngay; không tự chỉnh ảnh.
    unawaited(_analyze(ph));
  }

  void removeSelected() {
    final was = photo;
    final keep = [for (var i = 0; i < photos.length; i++) if (!selected.contains(i)) photos[i]];
    photos
      ..clear()
      ..addAll(keep);
    selected.clear();
    current = photos.isEmpty ? -1 : math.max(0, was == null ? -1 : photos.indexOf(was));
    _recent.removeWhere((ph) => !photos.contains(ph));
    unawaited(_cleanCopies());
    notifyListeners();
    if (photos.isNotEmpty && !identical(photo, was)) unawaited(open(current));
  }

  void toggleSelect(int i) {
    selected.contains(i) ? selected.remove(i) : selected.add(i);
    notifyListeners();
  }

  void selectAll() {
    selected
      ..clear()
      ..addAll(List.generate(photos.length, (i) => i));
    notifyListeners();
  }

  // ── Điều hướng công cụ ──
  void setGroup(ToolGroup g) {
    group = g;
    notifyListeners();
  }

  void setToolInGroup(int i) {
    toolInGroup[group] = i;
    notifyListeners();
  }

  void toggleOpen(String id) {
    final was = cropping;
    if (maskTools.contains(openTool) || maskTools.contains(id)) {
      _dropMask();
    }
    openTool = openTool == id ? null : id;
    _afterTool(was);
  }

  void collapseAll() {
    final was = cropping;
    openTool = null;
    _afterTool(was);
  }

  /// Vào / ra công cụ Cắt: ảnh hiện cả khung hoặc phần đã cắt.
  void _afterTool(bool wasCropping) {
    final ph = photo;
    live.clear();
    if (ph != null && (wasCropping != cropping || ph.params.keys.any((k) => k.startsWith('frame.')))) {
      _schedule(ph);
    } else {
      notifyListeners();
    }
  }

  void setMode(String toolId, int m) {
    modeOf[toolId] = m;
    if (activeTool == toolId) {
      final sl = toolById(toolId).slidersFor(m);
      activeParam = sl.isEmpty ? null : sl.first.id;
    }
    notifyListeners();
  }

  /// Công cụ chọn vùng đang mở (Tẩy, Whale), null nếu không phải ([desktop] chọn cách đọc).
  String? maskTool({required bool desktop}) {
    final t = desktop ? openTool : activeTool;
    return maskTools.contains(t) ? t : null;
  }

  /// Đang ở công cụ Chữ (chạm chọn / kéo chữ trên ảnh).
  bool textActive({required bool desktop}) => desktop ? openTool == 'text' : activeTool == 'text';

  /// Đang ở công cụ Chỉnh theo vùng (chạm / kéo để đặt tâm vùng).
  bool localActive({required bool desktop}) => desktop ? openTool == 'local' : activeTool == 'local';

  // ── Điện thoại: mở một công cụ (bảng riêng, Hủy / Xong) ──
  String? activeTool;
  String? activeParam;
  (ParamMap, Extras)? _session;

  void openMobileTool(ToolDef t) {
    stopGrayPick();
    final was = cropping;
    activeTool = t.id;
    group = t.group;
    final ph = photo;
    _session = ph == null ? null : (Map.of(ph.params), ph.extras.copy());
    final sl = t.slidersFor(modeFor(t.id));
    activeParam = sl.isEmpty ? null : sl.first.id;
    _afterTool(was);
  }

  /// Đóng công cụ; [cancel] = trả ảnh về như lúc mở công cụ.
  void closeMobileTool({bool cancel = false}) {
    if (activeTool == null) return;
    stopGrayPick();
    final was = cropping;
    final ph = photo, sn = _session;
    if (cancel && ph != null && sn != null && _print(ph.params, ph.extras) != _print(sn.$1, sn.$2)) {
      _snapshot(ph);
      ph.params = Map.of(sn.$1);
      ph.extras = sn.$2.copy();
      _schedule(ph);
    }
    if (maskTools.contains(activeTool)) {
      _dropMask();
    }
    activeTool = null;
    selectedText = null;
    _session = null;
    _afterTool(was);
  }

  // ── Cắt & xoay ──
  /// Đang ở công cụ Cắt: ảnh hiện cả khung, phần cắt vẽ bằng lớp phủ.
  bool get cropping => activeTool == 'crop' || openTool == 'crop';

  /// Cỡ khung (px) mà khung cắt nằm trong, sau khi xoay 90°.
  (double, double) get cropFrame {
    final im = photo?._full.detail ?? photo?.loaded?.preview;
    if (im == null) return (1, 1);
    final swap = (photo!.params['crop.rot90'] ?? 0).round().isOdd;
    return swap ? (im.height.toDouble(), im.width.toDouble()) : (im.width.toDouble(), im.height.toDouble());
  }

  /// Khung cắt hiện tại (l, t, r, b trong 0..1).
  ({double l, double t, double r, double b}) get cropNow {
    final p = photo?.params ?? const <String, double>{};
    final rect = cropRect(p);
    if (rect != null) return rect;
    final k = cropRatios[(p['crop.ratio'] ?? 0).round().clamp(0, cropRatios.length - 1)];
    return k == null ? (l: 0, t: 0, r: 1, b: 1) : _ratioRect(k);
  }

  /// Khung lớn nhất đúng tỉ lệ [k], đặt giữa ảnh.
  ({double l, double t, double r, double b}) _ratioRect(double k) {
    final (fw, fh) = cropFrame;
    var w = 1.0, h = w * fw / k / fh;
    if (h > 1) {
      h = 1;
      w = h * fh * k / fw;
    }
    final l = (1 - w) / 2, t = (1 - h) / 2;
    return (l: l, t: t, r: l + w, b: t + h);
  }

  /// Đặt khung cắt (đang kéo thì [record] = false).
  void setCrop(double l, double t, double r, double b, {bool record = false}) {
    final ph = photo;
    if (ph == null) return;
    if (record) _snapshot(ph);
    ph.params.addAll({'crop.l': l, 'crop.t': t, 'crop.r': r, 'crop.b': b});
    ph.edited = DateTime.now();
    ph.stale = true;
    cropping ? notifyListeners() : _schedule(ph);
  }

  /// Chọn tỉ lệ khung: 0 = tự do (giữ khung đang có), -1 = cả ảnh.
  void setCropRatio(int i) {
    final ph = photo;
    if (ph == null) return;
    _snapshot(ph);
    final was = cropNow;
    ph.params['crop.ratio'] = i < 0 ? 0 : i.toDouble();
    if (i < 0) {
      ph.params.removeWhere((k, _) => const {'crop.l', 'crop.t', 'crop.r', 'crop.b'}.contains(k));
    } else if (cropRatios[i] case final k?) {
      final r = _ratioRect(k);
      ph.params.addAll({'crop.l': r.l, 'crop.t': r.t, 'crop.r': r.r, 'crop.b': r.b});
    } else {
      ph.params.addAll({'crop.l': was.l, 'crop.t': was.t, 'crop.r': was.r, 'crop.b': was.b});
    }
    ph.stale = true;
    cropping ? notifyListeners() : _schedule(ph);
  }

  /// Xoay ảnh 90° theo chiều kim đồng hồ ([right]) hoặc ngược lại; khung cắt xoay theo ảnh.
  void rotateCrop({required bool right}) {
    final ph = photo;
    if (ph == null) return;
    _snapshot(ph);
    final c = cropNow, p = ph.params;
    final custom = p.containsKey('crop.r') || (p['crop.ratio'] ?? 0) > 0;
    // Ảnh đã lật thì chiều xoay bên trong ngược với chiều nhìn thấy.
    final step = right != ((p['crop.flip'] ?? 0) > 0) ? 1 : 3;
    p['crop.rot90'] = ((p['crop.rot90'] ?? 0) + step) % 4;
    if (custom) {
      p.addAll(right ? {'crop.l': 1 - c.b, 'crop.t': c.l, 'crop.r': 1 - c.t, 'crop.b': c.r} : {'crop.l': c.t, 'crop.t': 1 - c.r, 'crop.r': c.b, 'crop.b': 1 - c.l});
      final k = cropRatios[(p['crop.ratio'] ?? 0).round().clamp(0, cropRatios.length - 1)];
      final j = k == null ? 0 : cropRatios.indexWhere((e) => e != null && (e - 1 / k).abs() < .01);
      p['crop.ratio'] = j < 0 ? 0 : j.toDouble();
    }
    _schedule(ph);
  }

  void flipCrop() {
    final ph = photo;
    if (ph == null) return;
    _snapshot(ph);
    final c = cropNow, p = ph.params;
    if (p.containsKey('crop.r')) p.addAll({'crop.l': 1 - c.r, 'crop.r': 1 - c.l});
    p['crop.flip'] = (p['crop.flip'] ?? 0) > 0 ? 0 : 1;
    // Góc xoay thẳng nhìn qua gương thì ngược lại: đảo dấu để ảnh vẫn thẳng.
    if ((p['crop.angle'] ?? 0) != 0) p['crop.angle'] = -p['crop.angle']!;
    _schedule(ph);
  }

  void setActiveParam(String id) {
    activeParam = id;
    notifyListeners();
  }

  void setShowOriginal(bool v) {
    if (showOriginal == v) return;
    showOriginal = v;
    if (v) unawaited(_makeBefore());
    notifyListeners();
  }

  /// Ảnh gốc theo đúng khung đang xem (đã cắt, xoay, có viền) để giữ so sánh không bị nhảy cỡ.
  RgbaImage? before;
  Object? _beforeKey;

  static bool _hasGeometry(ParamMap p) => p.entries.any((e) => (isGeometryKey(e.key) || e.key.startsWith('frame.')) && e.value != _defaultOf(e.key));

  Future<void> _makeBefore() async {
    final ph = photo, pv = ph?.loaded?.preview;
    if (ph == null || pv == null) return;
    final p = Map.of(ph.params)..removeWhere((k, _) => !isGeometryKey(k) && !k.startsWith('frame.'));
    final key = '${identityHashCode(pv)};${_keyOf(p, (_) => true, const [])}';
    if (_beforeKey == key) return;
    _beforeKey = key;
    before = null;
    final im = _hasGeometry(p) ? await renderPreview(await renderGeometry(pv, p), p, Extras()) : pv;
    if (_beforeKey != key) return;
    before = im;
    notifyListeners();
  }

  /// Nền khi chọn vùng để tẩy, sửa: ảnh đã chỉnh nếu chưa cắt xoay, không thì ảnh gốc + miếng vá.
  RgbaImage? get eraseBackdrop {
    final ph = photo, pv = ph?.loaded?.preview;
    if (ph == null || pv == null) return null;
    final r = ph.rendered;
    if (r != null && !ph.wholeFrame && r.width == pv.width && r.height == pv.height && !_hasGeometry(ph.params)) return r;
    return ph.extras.patches.isEmpty ? pv : (eraseBase ?? pv);
  }

  // ── Chỉnh thông số ──
  void _snapshot(Photo ph) {
    ph.undo.add((Map.of(ph.params), ph.extras.copy()));
    if (ph.undo.length > 80) ph.undo.removeAt(0);
    ph.redo.clear();
  }

  /// Gọi khi bắt đầu kéo thanh trượt (một lần cho cả lần kéo, để Hoàn tác gọn).
  void beginEdit() {
    final ph = photo;
    if (ph != null) _snapshot(ph);
  }

  void setValue(String tool, String slider, double v, {bool record = false}) {
    final ph = photo;
    if (ph == null) return;
    if (record) _snapshot(ph);
    putParam(ph.params, tool, isFaceTool(tool) && isPersonal(tool, slider) ? who : null, slider, v);
    if (maskTools.contains(tool)) {
      if (slider == 'grow') unawaited(_applyPick());
      notifyListeners();
      return;
    }
    ph.edited = DateTime.now();
    _schedule(ph, live: !record);
  }

  void resetSlider(String tool, SliderDef s) => setValue(tool, s.id, s.def, record: true);

  void resetTool(ToolDef t) {
    final ph = photo;
    if (ph == null) return;
    _snapshot(ph);
    final one = isFaceTool(t.id) ? who : null;
    one != null ? clearParams(ph.params, t.id, one, ids: t.id != 'shape' ? null : (bodyTab ? [...bodyShapeKeys, 'keepBg'] : faceShapeKeys)) : ph.params.removeWhere((k, _) => k.startsWith('${t.id}.'));
    if (t.id == 'curve') ph.extras.curveRgb = Extras.identityCurve();
    if (t.id == 'mixer') ph.extras.mixer = List.generate(8, (_) => [0.0, 0.0, 0.0]);
    if (t.id == 'grading') ph.extras.grading = List.generate(3, (_) => [0.0, 0.0]);
    if (t.id == 'match') ph.extras.match = null;
    if (t.id == 'blemish') ph.extras.heals = [];
    if (t.id == 'makeup' && one == null) ph.extras.paints = [];
    _schedule(ph);
  }

  /// [record] = false khi đang kéo (đã ghi Hoàn tác ở beginEdit).
  void updateExtras(void Function(Extras x) change, {bool record = true}) {
    final ph = photo;
    if (ph == null) return;
    if (record) _snapshot(ph);
    change(ph.extras);
    ph.edited = DateTime.now();
    _schedule(ph, live: !record);
  }

  /// Dấu vân tay của chỉnh sửa, để biết có gì đổi thật không.
  static String _print(ParamMap p, Extras x) {
    final ks = p.keys.where((k) => p[k] != _defaultOf(k)).toList()..sort();
    return [
      for (final k in ks) '$k=${p[k]}',
      x.curveRgb, x.curveR, x.curveG, x.curveB, x.mixer, x.grading, //
      identityHashCode(x.lut), identityHashCode(x.match), Object.hashAll(x.patches), Object.hashAll(x.heals), Object.hashAll(x.paints),
      for (final t in x.texts) t.toJson(),
    ].join(';');
  }

  void undo() => _step((ph) => ph.undo, (ph) => ph.redo);
  void redoEdit() => _step((ph) => ph.redo, (ph) => ph.undo);

  /// Bỏ việc vừa mở bằng [beginEdit] (đang kéo thì người dùng chụm hai ngón): trả ảnh về như trước, không để lại mốc nào.
  void cancelEdit() {
    final ph = photo;
    if (ph == null || ph.undo.isEmpty) return;
    final (p, x) = ph.undo.removeLast();
    ph.params = p;
    ph.extras = x;
    _schedule(ph);
  }

  void _step(List<(ParamMap, Extras)> Function(Photo) from, List<(ParamMap, Extras)> Function(Photo) to) {
    final ph = photo;
    if (ph == null) return;
    final now = _print(ph.params, ph.extras);
    // Bỏ qua các mốc trùng (chạm thanh trượt mà không kéo) để mỗi lần bấm đều thấy ảnh đổi.
    while (from(ph).isNotEmpty) {
      final (p, x) = from(ph).removeLast();
      if (_print(p, x) == now && from(ph).isNotEmpty) continue;
      to(ph).add((ph.params, ph.extras));
      ph.params = p;
      ph.extras = x;
      break;
    }
    _schedule(ph);
  }

  // ── Nút hành động ──
  /// Nút "Tự động" (nút tô màu bên trái) của từng công cụ.
  Future<void> runPrimary(ToolDef t) async {
    final ph = photo;
    final pv = ph?.loaded?.preview;
    if (ph == null || pv == null) {
      _say('Mở một ảnh trước đã.');
      return;
    }
    switch (t.id) {
      case 'norm':
        final light = await _lightOf(ph), face = await _faceLight(ph), keep = ph.params['norm.keep'] ?? 100;
        final r = await compute(_normOf, (pv, keep, light, face));
        _snapshot(ph);
        r.forEach((k, v) => ph.params['norm.$k'] = v);
        _schedule(ph);
      case 'basic':
        final light = await _lightOf(ph), face = await _faceLight(ph);
        final r = await compute(_basicOf, (pv, light, face));
        _snapshot(ph);
        r.forEach((k, v) => ph.params['basic.$k'] = v);
        _schedule(ph);
      case 'match':
        if (reference == null) {
          _say('Chọn ảnh mẫu trước, rồi bấm Tự động.');
          return;
        }
        _snapshot(ph);
        // Thống kê ảnh nguồn sau cân trắng / phơi sáng hiện tại (đúng chỗ Match được áp trong bộ xử lý).
        final src = ColorPipeline(Map.of(ph.params)..remove('match.strength'), Extras()).preMatch(pv);
        final ref = reference!;
        final m = await compute(_matchOf, (src, ref, (ph.params['match.keepSkin'] ?? 50) / 100));
        ph.extras.match = m;
        ph.params['match.strength'] = 75;
        _schedule(ph);
      case 'crop':
        _snapshot(ph);
        final tilt = await compute(estimateTilt, pv);
        ph.params['crop.angle'] = (ph.params['crop.flip'] ?? 0) > 0 ? -tilt : tilt;
        if (tilt == 0) _say('Ảnh đã thẳng rồi.');
        _schedule(ph);
      case 'transform':
        _snapshot(ph);
        ph.params['transform.rotate'] = (await compute(estimateTilt, pv)).clamp(-10.0, 10.0);
        _schedule(ph);
      case 'skin' || 'blemish' || 'makeup':
        final a = await _needAi(ph);
        // Da chỉnh được cả khi không thấy mặt; khuyết điểm và trang điểm thì cần mặt.
        if (a == null || (!a.hasFace && t.id != 'skin')) {
          _say(a?.problem == null ? 'Không tìm thấy khuôn mặt nhìn rõ trong ảnh này.' : 'Bộ tìm khuôn mặt chưa chạy được: ${a!.problem}');
          return;
        }
        final skin = t.id == 'skin' ? await compute(_skinOf, (pv, a)) : null;
        if (t.id == 'skin' && skin == null) {
          _say('Không thấy vùng da nào đủ rõ trong ảnh này.');
          return;
        }
        if (t.id == 'blemish') return _autoBlemish(ph, pv, a);
        _snapshot(ph);
        if (skin != null) ph.params.addAll(skin);
        if (t.id == 'makeup') {
          // Mỗi người một màu hợp nước da của chính người đó.
          final one = who;
          if (one == null) ph.params.removeWhere((k, _) => k.startsWith('makeup.'));
          for (final i in one != null ? [one] : peopleIn(a.faces)) {
            final look = smartMakeup(pv, a.faces[i]);
            if (a.faces.length < 2) {
              ph.params.addAll(look);
              continue;
            }
            clearParams(ph.params, 'makeup', i);
            look.forEach((k, v) => putParam(ph.params, 'makeup', i, k.split('.').last, v));
          }
        }
        _schedule(ph);
      case 'shape':
        final a = await _needAi(ph);
        if (a == null || (!a.hasFace && a.pose == null)) {
          _say('Không tìm thấy người trong ảnh này.');
          return;
        }
        _snapshot(ph);
        // Đang xem ai, phần nào thì chỉ gợi ý cho người đó, phần đó. Ảnh một người thì làm cả mặt lẫn dáng.
        final one = who, aspect = pv.width / pv.height, many = {...a.faces.asMap().keys, ...a.bodies.keys}.length > 1;
        final body = one == null || bodyTab, face = one == null || !bodyTab;
        for (final i in one != null ? [one] : {...peopleIn(a.faces), ...a.bodies.keys}) {
          final b = a.bodies[i];
          final look = {
            if (face && i < a.faces.length) ...suggestShape(a, aspect, a.faces[i]),
            if (body && b != null) ...smartBody(b, aspect, legs: !many),
          };
          look.forEach((k, v) => putParam(ph.params, 'shape', many ? i : null, k.split('.').last, v));
        }
        _schedule(ph);
      case 'bokeh':
        final a = await _needAi(ph);
        if (a?.pose == null) {
          _say('Không tìm thấy người trong ảnh để tách nền.');
          return;
        }
        _snapshot(ph);
        ph.params.addAll({'bokeh.amount': 55, 'bokeh.feather': 30});
        _schedule(ph);
      case 'erase':
        await eraseSelection();
      case 'detail':
        _snapshot(ph);
        final nl = await compute(noiseLevel, pv);
        final soft = await compute(softness, pv);
        ph.params['detail.noise'] = nl < .0015 ? 0 : (nl * 2600).clamp(0.0, 80.0).roundToDouble();
        ph.params['detail.colorNoise'] = (25 + nl * 2000).clamp(25.0, 80.0).roundToDouble();
        // Ảnh mềm thì làm nét nhiều hơn; ảnh nhiễu thì bớt nét và chỉ làm nét ở mép vật.
        ph.params['detail.sharpen'] = ((35 + soft * 45) * (1 - (nl * 25).clamp(0.0, .6))).roundToDouble();
        ph.params['detail.masking'] = (15 + nl * 2200).clamp(15.0, 75.0).roundToDouble();
        _schedule(ph);
      case 'lens':
        _snapshot(ph);
        ph.params['lens.vignette'] = await compute(vignetteFix, pv);
        _schedule(ph);
      default:
        _say('${t.name} không có chế độ tự động.');
    }
  }

  /// Dựng thẳng: 1 = theo đường ngang, 2 = theo đường dọc, 3 = cả hai.
  Future<void> autoUpright(int mode) async {
    final ph = photo;
    final pv = ph?.loaded?.preview;
    if (ph == null || pv == null) return;
    _snapshot(ph);
    final a = await compute(_tiltFor, (pv, mode == 3 ? 0 : mode));
    ph.params['transform.rotate'] = a.clamp(-10.0, 10.0);
    _schedule(ph);
  }

  /// Màu ánh sáng của ảnh gốc, tính một lần rồi nhớ.
  Future<Illuminant> _lightOf(Photo ph) async {
    final pv = ph.loaded!.preview;
    if (ph._light != null) return ph._light!;
    final net = await LightNet.load();
    final Illuminant e = await compute(measureLight, (pv, net));
    return ph._light = e;
  }

  /// Nút "Tự động" chung = chuẩn hóa ảnh gốc: cân bằng trắng, phơi sáng, tương phản, vùng sáng tối, đo theo
  /// chính tấm ảnh. Không đụng tới da.
  Future<void> autoAll() async {
    final ph = photo;
    final pv = ph?.loaded?.preview;
    if (ph == null || pv == null || busy) return;
    busy = true;
    notifyListeners();
    try {
      final light = await _lightOf(ph), face = await _faceLight(ph);
      final r = await compute(_normOf, (pv, ph.params['norm.keep'] ?? 100.0, light, face));
      if (r['temp']!.abs() < 25 && r['tint']!.abs() < 1.5 && r['exposure']!.abs() < .06 && ['contrast', 'highlights', 'shadows', 'whites', 'blacks'].every((k) => r[k]!.abs() < 5)) {
        _say('Ảnh đã chuẩn, không cần chỉnh.');
        return;
      }
      _snapshot(ph);
      r.forEach((k, v) => ph.params['norm.$k'] = v);
      ph.edited = DateTime.now();
      _schedule(ph);
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// Ảnh đang xem đã có chỉnh sửa chưa.
  bool get edited => photo?.touchedTools.isNotEmpty ?? false;

  // ── Tẩy, Whale: vùng chọn ──
  /// Các vùng đang chọn, theo thứ tự đã chọn. Mỗi vùng bỏ riêng được.
  final List<MaskPart> maskParts = [];

  Float32List? _mask;
  int _maskFor = -1, _maskVersion = 0;

  /// Mặt nạ chung của các vùng đang chọn, cùng cỡ ảnh xem trước (0..1); chỉ tính khi cần.
  Float32List? get eraseMask {
    final pv = photo?.loaded?.preview;
    if (pv == null || !hasSelection) return null;
    if (_maskFor != _maskVersion || _mask?.length != pv.width * pv.height) {
      _mask = MaskPart.all(maskParts, pv.width, pv.height);
      _maskFor = _maskVersion;
    }
    return _mask;
  }

  bool get hasSelection => maskParts.any((p) => !p.less);

  void _maskChanged() {
    _maskVersion++;
    if (!hasSelection) maskParts.clear();
    if (maskParts.isEmpty) _mask = null;
    notifyListeners();
  }

  void _dropMask() {
    _picks = const [];
    _picked = null;
    maskParts.clear();
    _mask = null;
    _maskVersion++;
  }

  /// Vùng trên cùng tại điểm chạm (0..1); chỗ đã bị bớt thì không tính.
  MaskPart? maskAt(double u, double v, {double slop = 0}) {
    final pv = photo?.loaded?.preview;
    if (pv == null) return null;
    for (final p in maskParts.reversed) {
      if (p.hit(u, v, pv.width / pv.height, slop)) return p.less ? null : p;
    }
    return null;
  }

  void addMask(MaskPart p) {
    final pv = photo?.loaded?.preview;
    if (pv == null || (p.less && !hasSelection)) return;
    maskParts.add(p);
    _maskVersion++;
    if (p.less) {
      // Vùng nào đã bị bớt sạch thì bỏ hẳn, khỏi còn nút x trơ lại.
      final m = eraseMask!;
      maskParts.removeWhere((q) {
        if (q.less) return false;
        final own = Float32List(m.length);
        q.into(own, pv.width, pv.height);
        for (var i = 0; i < m.length; i++) {
          if (own[i] > .5 && m[i] > .5) return false;
        }
        return true;
      });
    }
    _maskChanged();
  }

  /// Dời hoặc đổi cỡ một khung chữ nhật.
  void moveMask(MaskPart p, Rect r) {
    p.rect = r;
    _maskChanged();
  }

  void removeMask(MaskPart p) {
    maskParts.remove(p);
    if (identical(p, _picked)) {
      _picked = null;
      _picks = const [];
    }
    _maskChanged();
  }

  // Chọn thông minh: các phương án của lần chọn gần nhất (hẹp → rộng) và vùng đã chọn trước đó.
  List<Float32List> _picks = const [];
  int _pick = 0;
  MaskPart? _picked;
  bool _selecting = false;
  bool _selectFailed = false;

  /// Đang tìm vật quanh chỗ chạm.
  bool get selecting => _selecting;
  bool get _pickOnTop => _picked != null && identical(maskParts.lastOrNull, _picked);
  bool get canPickWider => _pickOnTop && _pick < _picks.length - 1;
  bool get canPickNarrower => _pickOnTop && _pick > 0 && _picks.isNotEmpty;
  bool get hasPick => _picks.isNotEmpty;

  /// Ảnh đang hiện khi xóa vật (đã có các miếng vá trước đó).
  Future<RgbaImage?> _eraseImage() async => await eraseView();

  /// Cho bộ tách vật đọc ảnh trước, để cú chạm đầu tiên có kết quả nhanh.
  Object? _warmed;
  Future<void> warmErase() async {
    final img = await _eraseImage();
    if (img == null || identical(_warmed, img) || _disposed) return;
    _warmed = img;
    try {
      await AiModels.instance.look(img);
      _selectFailed = false;
    } catch (_) {
      _selectFailed = true;
    }
  }

  /// Chạm chọn: tìm cả vật tại điểm chạm. Chỗ đã chọn rồi thì thôi.
  Future<void> selectAt(double u, double v) async {
    final pv = photo?.loaded?.preview;
    if (pv == null || _selecting || busy) return;
    if (maskAt(u, v) != null) return;
    await _select([Hint(u, v)], null);
  }

  /// Nét khoanh hoặc tô ở chế độ chọn thông minh; tọa độ 0..1.
  Future<void> selectStroke(List<(double, double)> pts) async {
    final pv = photo?.loaded?.preview;
    if (pv == null || _selecting || busy || pts.isEmpty) return;
    final w = pv.width, h = pv.height, st = Stroke([for (final (u, v) in pts) (u * w, v * h)], math.max(w, h) * .009);
    await _select(st.hints(w, h), st);
  }

  Future<void> _select(List<Hint> hints, Stroke? stroke) async {
    final ph = photo;
    _selecting = true;
    notifyListeners();
    final img = await _eraseImage();
    if (ph == null || img == null) {
      _selecting = false;
      if (!_disposed) notifyListeners();
      return;
    }
    final w = img.width, h = img.height;
    var picks = <Float32List>[];
    var best = 0;
    try {
      final found = await AiModels.instance.objectsAt(img, hints);
      _selectFailed = false;
      if (found.isNotEmpty) {
        final tapped = hints.first;
        final pose = ph.ai?.at(tapped.u, tapped.v);
        final (list, i) = await compute(_choose, (found, w, h, stroke, tapped.kind == 1 ? pose : null, tapped.u, tapped.v));
        picks = list;
        best = i;
      }
    } catch (_) {
      _selectFailed = true;
    }
    if (picks.isEmpty) {
      // Không tách được vật: dùng đúng nét người dùng vẽ, hoặc vùng cùng màu quanh chỗ chạm.
      picks = [stroke?.fill(w, h) ?? await compute(_regionSelect, (img, hints.first.u, hints.first.v, 0, ph.ai?.at(hints.first.u, hints.first.v)))];
      best = 0;
      if (_selectFailed) _say('Bộ tách vật chưa chạy được trên máy này, tạm chọn theo màu.');
    }
    _selecting = false;
    if (_disposed) return;
    if (!identical(ph, photo)) return notifyListeners();
    _picked = null;
    _picks = picks;
    _pick = best;
    await _applyPick();
  }

  void pickWider() {
    if (!canPickWider) return;
    _pick++;
    unawaited(_applyPick());
  }

  void pickNarrower() {
    if (!canPickNarrower) return;
    _pick--;
    unawaited(_applyPick());
  }

  Future<void> _applyPick() async {
    final ph = photo, pv = ph?.loaded?.preview;
    if (ph == null || pv == null || _picks.isEmpty) return;
    final want = _picks[_pick], w = pv.width, h = pv.height;
    final m = await compute(_growBy, (want, w, h, (ph.params['erase.grow'] ?? 8).round()));
    if (_picks.isEmpty || !identical(want, _picks[_pick]) || !identical(ph, photo)) return;
    if (_picked case final p? when maskParts.contains(p)) {
      p.setPick(m, w, h);
    } else {
      maskParts.add(_picked = MaskPart.pick(m, w, h));
    }
    _maskChanged();
  }

  void clearSelection() {
    _dropMask();
    notifyListeners();
  }

  /// Tẩy bằng AI trên mạng (true) hay ngay trong máy.
  bool cloudErase = false;
  void setCloudErase(bool v) {
    cloudErase = v;
    notifyListeners();
  }

  /// Tẩy vùng đã chọn, vẽ lại nền và thêm các miếng vá vào ảnh (một bước hoàn tác).
  Future<void> eraseSelection() => _repaint(_Repaint(photo, eraseMask?.sublist(0), photo?.extras.patches ?? const [], cloud: cloudErase));

  /// Whale: vẽ lại vùng đã chọn theo mô tả.
  Future<bool> whaleEdit(String prompt) => _repaint(_Repaint(photo, eraseMask?.sublist(0), photo?.extras.patches ?? const [], cloud: true, prompt: prompt));

  _Repaint? _last;

  /// Lần tẩy hoặc sửa gần nhất còn trên ảnh đang mở thì làm lại được; [whale] chọn loại đang hỏi.
  bool canRepaintAgain({required bool whale}) {
    final l = _last;
    return l != null && identical(l.photo, photo) && !busy && (l.prompt != null) == whale && (photo?.extras.patches.length ?? 0) > l.before.length;
  }

  /// Chưa ưng: làm lại đúng vùng vừa rồi bằng cách khác.
  Future<void> repaintAgain() async {
    if (_last case final l? when !busy) await _repaint(l.again());
  }

  /// Xong và đã đổi ảnh thì trả về true.
  Future<bool> _repaint(_Repaint r) async {
    final ph = r.photo, m = r.mask;
    final pv = ph?.loaded?.preview;
    if (busy) return false;
    if (ph == null || pv == null || m == null || !m.any((v) => v > .5)) {
      _say(r.prompt == null ? 'Chọn vật cần tẩy trước.' : 'Chọn vùng cần sửa trước.');
      return false;
    }
    busy = true;
    notifyListeners();
    try {
      // Làm trên ảnh đã có các miếng vá trước đó.
      final base = await compute(_withPatches, (pv, r.before));
      final List<ErasePatch> patches;
      if (!r.cloud) {
        patches = await AiModels.instance.inpaint(base, m, other: r.tries);
      } else {
        patches = [await WhaleCloud.repaint(base, m, prompt: r.prompt, seed: r.tries + 1)];
      }
      if (patches.isEmpty || _disposed || !photos.contains(ph)) return false;
      _snapshot(ph);
      ph.extras.patches = [...r.before, ...patches];
      ph.edited = DateTime.now();
      _last = r;
      if (identical(ph, photo)) {
        _dropMask();
        eraseBase = null;
      }
      _schedule(ph);
      return true;
    } on CloudError catch (e) {
      _say(e.message);
    } catch (e) {
      _say(r.prompt == null ? 'Không tẩy được: $e' : 'Không sửa được: $e');
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
    return false;
  }

  /// Đã đồng ý gửi vùng ảnh lên mạng chưa (hỏi một lần).
  Future<bool> cloudAllowed() async => (await SharedPreferences.getInstance()).getBool('whale.cloud') ?? false;
  Future<void> allowCloud() async => (await SharedPreferences.getInstance()).setBool('whale.cloud', true);

  /// Ảnh gốc + các miếng vá (hiện khi đang chọn vùng, để tọa độ chấm khớp ảnh gốc).
  RgbaImage? eraseBase;
  Object? _eraseBaseFor;

  Future<RgbaImage?> eraseView() async {
    final ph = photo;
    final pv = ph?.loaded?.preview;
    if (ph == null || pv == null) return null;
    if (ph.extras.patches.isEmpty) return pv;
    final key = Object.hashAll([pv, ...ph.extras.patches]);
    if (eraseBase != null && _eraseBaseFor == key) return eraseBase;
    eraseBase = await compute(_withPatches, (pv, ph.extras.patches));
    _eraseBaseFor = key;
    notifyListeners();
    return eraseBase;
  }

  // ── Chấm điểm xám ──
  /// Đang chấm: ảnh hiện vùng lẽ ra màu xám. [grayVeil] = đang phủ tối phần không xám.
  bool grayPicking = false, grayVeil = true;
  GrayMap? gray;
  RgbaImage? _grayOf;

  /// Chỗ vừa chấm (0..1 trên ảnh).
  (double, double)? grayAt;

  Future<void> startGrayPick() async {
    final ph = photo;
    if (ph == null || ph.loaded == null) return;
    grayPicking = true;
    grayVeil = true;
    grayAt = null;
    notifyListeners();
    // Có khung viền thì tạm bỏ, để chỗ chạm khớp với ảnh.
    if (ph.params.entries.any((e) => e.key.startsWith('frame.') && e.value != _defaultOf(e.key))) await _render(ph);
    final im = ph._full.geo ?? ph.loaded?.preview;
    if (im == null || (identical(im, _grayOf) && gray != null)) return;
    gray = null;
    final g = await compute(findGray, (im, await _lightOf(ph)));
    if (!identical(ph, photo)) return;
    gray = g;
    _grayOf = im;
    notifyListeners();
  }

  void stopGrayPick() {
    if (!grayPicking) return;
    grayPicking = false;
    grayAt = null;
    final ph = photo;
    if (ph != null && ph.params.keys.any((k) => k.startsWith('frame.'))) _schedule(ph);
    notifyListeners();
  }

  void showGrayVeil() {
    grayVeil = true;
    notifyListeners();
  }

  /// Chấm điểm xám: [u], [v] là vị trí 0..1 trên ảnh.
  void pickGray(double u, double v) {
    final ph = photo;
    // Lấy màu trên ảnh đã cắt xoay (đúng chỗ người dùng chạm), trước bước màu.
    final pv = ph?._full.geo ?? ph?.loaded?.preview;
    if (ph == null || pv == null) return;
    final c = grayColorAt(pv, u, v);
    if (c == null) {
      _say('Chỗ này cháy sáng hoặc quá tối nên không còn màu để đo. Chấm chỗ khác nhé.');
      return;
    }
    _snapshot(ph);
    neutralizeLinear(c.$1, c.$2, c.$3).forEach((k, val) => ph.params['norm.$k'] = val);
    grayAt = (u, v);
    grayVeil = false;
    ph.edited = DateTime.now();
    _schedule(ph);
  }

  /// Nhập một ảnh mẫu mới, nhớ bản thu nhỏ cho lần sau rồi match ngay.
  Future<void> setReference(String path) async {
    final RgbaImage im;
    try {
      im = (await loadPhoto(path)).preview;
    } catch (e) {
      _say('Không mở được ảnh mẫu: $e');
      return;
    }
    final small = await _shrinkBg(im, 640);
    await loadRefs();
    var key = '${DateTime.now().millisecondsSinceEpoch}.jpg';
    try {
      key = '${(await _refDir()).path}${Platform.pathSeparator}$key';
    } catch (_) {}
    final r = RefPhoto(key, small, file: File(key));
    refs.insert(0, r);
    unawaited(_keepRef(r, small));
    await matchWith(small, key);
  }

  // ── Lô ảnh ──
  /// Chỉ đúng với từng ảnh, không chép sang ảnh khác: cắt xoay, xóa vật, vùng chỉnh, chữ.
  static const perPhotoTools = {'crop', 'transform', 'erase', 'whale', 'local', 'text'};

  void _putLook(Photo ph, (ParamMap, Extras) look) {
    _snapshot(ph);
    bool own(String k) => perPhotoTools.contains(k.split('.').first);
    ph.params
      ..removeWhere((k, _) => !own(k))
      ..addAll({for (final e in look.$1.entries) if (!own(e.key)) e.key: e.value});
    final x = look.$2.copy();
    ph.extras = x
      ..patches = ph.extras.patches
      ..heals = ph.extras.heals
      ..paints = ph.extras.paints
      ..texts = ph.extras.texts;
    ph.edited = DateTime.now();
    ph.stale = true;
  }

  void copySettings() {
    final ph = photo;
    if (ph == null) return;
    clipboard = (withoutPeople(ph.params), ph.extras.copy());
    _say('Đã sao chép chỉnh sửa của ${ph.name}.');
  }

  /// Chỉnh sửa của ảnh lưu gần nhất, để dùng lại cho ảnh sau bằng một chạm.
  (ParamMap, Extras)? lastLook;

  void _applyLook((ParamMap, Extras)? look, Iterable<int> to) {
    if (look == null) return;
    final idx = [for (final i in to) if (i >= 0 && i < photos.length) i];
    final others = <Photo>[];
    for (final i in idx) {
      _putLook(photos[i], look);
      if (i == current) {
        _schedule(photos[i]);
      } else {
        others.add(photos[i]);
      }
    }
    unawaited(() async {
      for (final ph in others) {
        await _thumbFromBase(ph);
        notifyListeners();
      }
    }());
    _say(idx.length > 1 ? 'Đã áp chỉnh sửa cho ${idx.length} ảnh.' : 'Đã áp chỉnh sửa.');
  }

  void pasteSettings({Iterable<int>? to}) => _applyLook(clipboard, to ?? [current]);

  void useLastLook() => _applyLook(lastLook, [current]);

  /// Áp chỉnh sửa của ảnh đang xem cho mọi ảnh còn lại.
  void applyToAll() {
    final ph = photo;
    if (ph == null) return;
    _applyLook((withoutPeople(ph.params), ph.extras.copy()), [for (var i = 0; i < photos.length; i++) if (i != current) i]);
  }

  /// Bỏ mọi chỉnh sửa của ảnh đang xem (hoàn tác được).
  void resetPhoto() {
    final ph = photo;
    if (ph == null) return;
    _snapshot(ph);
    ph.params = {};
    ph.extras = Extras();
    _schedule(ph);
  }

  /// Đồng bộ các công cụ [toolIds] từ ảnh đang xem sang các ảnh đã chọn.
  void syncTo(Set<String> toolIds) {
    final src = photo;
    if (src == null) return;
    for (final i in selected) {
      if (i == current) continue;
      final ph = photos[i];
      _snapshot(ph);
      ph.params.removeWhere((k, _) => toolIds.contains(k.split('.').first));
      src.params.forEach((k, v) {
        if (toolIds.contains(k.split('.').first) && !k.contains('.@')) ph.params[k] = v;
      });
      final x = src.extras.copy();
      if (toolIds.contains('curve')) ph.extras.curveRgb = x.curveRgb;
      if (toolIds.contains('mixer')) ph.extras.mixer = x.mixer;
      if (toolIds.contains('grading')) ph.extras.grading = x.grading;
      if (toolIds.contains('preset')) ph.extras.lut = x.lut;
      if (toolIds.contains('match')) ph.extras.match = x.match;
      ph.stale = true;
      unawaited(_thumbFromBase(ph).then((_) => notifyListeners()));
    }
    _say('Đã đồng bộ cho ${selected.where((i) => i != current).length} ảnh.');
  }

  // ── Preset ──
  void applyPreset(int i) {
    final ph = photo;
    presetIndex = i;
    if (ph == null) {
      notifyListeners();
      return;
    }
    _snapshot(ph);
    final pr = presets[i];
    // LUT chỉ là một lớp màu nằm trên: không đụng tới phần người dùng đã chỉnh.
    final own = pr.full ? _lookTools : {'preset', if (pr.extras.lut == null) 'basic'};
    ph.params
      ..removeWhere((k, _) => own.contains(k.split('.').first))
      ..addAll(pr.params);
    final x = pr.extras.copy();
    ph.extras.lut = x.lut;
    if (pr.full) {
      ph.extras
        ..curveRgb = x.curveRgb
        ..curveR = x.curveR
        ..curveG = x.curveG
        ..curveB = x.curveB
        ..mixer = x.mixer
        ..grading = x.grading;
    }
    _schedule(ph);
  }

  /// Ảnh đang mở có dùng [p] không (đọc lại từ tệp thì LUT là bản khác nhưng cùng nội dung).
  bool isUsing(UserPreset p) {
    final ph = photo, a = p.extras.lut, b = ph?.extras.lut;
    if (ph == null || filterIndex > 0) return false;
    if (a == null) return b == null && p.params.isNotEmpty && p.params.entries.every((e) => ph.params[e.key] == e.value);
    if (b == null) return false;
    if (identical(a, b)) return true;
    if (a.size != b.size || a.title != b.title) return false;
    for (var i = 0; i < a.data.length; i += 37) {
      if ((a.data[i] - b.data[i]).abs() > 1e-6) return false;
    }
    return true;
  }

  /// Preset gói thành một bảng màu, để dùng cho video.
  Future<CubeLut> lutOf(UserPreset p) async {
    final x = p.extras, lut = x.lut;
    if (lut != null && p.params.isEmpty && !p.full) return lut;
    return _baked[p] ??= await _bakeLut(p.params, x, p.name);
  }

  final _baked = Expando<CubeLut>();

  /// Gộp màu đang chỉnh thành một LUT của người dùng.
  Future<void> saveLut(String name) async {
    final ph = photo;
    if (ph == null) return;
    final params = Map.of(ph.params), extras = Extras(curveRgb: ph.extras.curveRgb, curveR: ph.extras.curveR, curveG: ph.extras.curveG, curveB: ph.extras.curveB, mixer: ph.extras.mixer, grading: ph.extras.grading, lut: ph.extras.lut, match: ph.extras.match).copy();
    final lut = await _bakeLut(params, extras, name);
    presets.add(UserPreset(name, {}, Extras(lut: lut), mine: true, swatch: 0xFFA88A7A));
    unawaited(_savePresets());
    _say('Đã lưu "$name" vào LUT › Của tôi.');
  }

  /// Các công cụ tạo nên một "look" (lưu được thành preset).
  static const _lookTools = {'basic', 'preset', 'curve', 'mixer', 'grading', 'calib', 'effects', 'detail', 'frame'};

  /// Ảnh nhỏ xem trước từng preset trên ảnh đang chỉnh.
  final Map<UserPreset, RgbaImage> presetPreviews = {};
  RgbaImage? _presetPvOf;
  bool _presetPvBusy = false;

  Future<void> ensurePresetPreviews() async {
    final base = photo?.baseThumb;
    if (base == null || _presetPvBusy) return;
    if (!identical(base, _presetPvOf)) {
      presetPreviews.clear();
      _presetPvOf = base;
    }
    final todo = [for (final p in presets) if (!presetPreviews.containsKey(p)) p];
    if (todo.isEmpty) return;
    _presetPvBusy = true;
    for (final p in todo) {
      try {
        presetPreviews[p] = await renderPreview(base, p.params, p.extras);
      } catch (_) {
        presetPreviews[p] = base;
      }
    }
    _presetPvBusy = false;
    notifyListeners();
  }

  // ── Chữ trên ảnh ──
  int? selectedText;

  TextItem? get currentText {
    final t = photo?.extras.texts;
    final i = selectedText;
    return t == null || i == null || i < 0 || i >= t.length ? null : t[i];
  }

  void addText(String text) {
    final ph = photo;
    if (ph == null || text.trim().isEmpty) return;
    _snapshot(ph);
    final last = ph.extras.texts.isEmpty ? null : ph.extras.texts.last;
    ph.extras.texts.add(TextItem(text.trim(), y: last == null ? .5 : (last.y + .12).clamp(.08, .92), font: last?.font ?? 0, color: last?.color ?? 0xFFFFFFFF));
    selectedText = ph.extras.texts.length - 1;
    notifyListeners();
  }

  /// Sửa chữ đang chọn; [record] = ghi một bước hoàn tác.
  void editText(void Function(TextItem t) fn, {bool record = true}) {
    final ph = photo, t = currentText;
    if (ph == null || t == null) return;
    if (record) _snapshot(ph);
    fn(t);
    notifyListeners();
  }

  void removeText() {
    final ph = photo, i = selectedText;
    if (ph == null || i == null || i >= ph.extras.texts.length) return;
    _snapshot(ph);
    ph.extras.texts.removeAt(i);
    selectedText = null;
    notifyListeners();
  }

  void selectText(int? i) {
    selectedText = i;
    notifyListeners();
  }

  // ── LUT dựng sẵn ──
  int get filterIndex => (photo?.params['preset.filter'] ?? 0).round();

  void applyFilter(int i) {
    final ph = photo;
    if (ph == null) return;
    _snapshot(ph);
    ph.extras.lut = filterLut(i);
    if (i <= 0) {
      ph.params.removeWhere((k, _) => k.startsWith('preset.'));
    } else {
      ph.params['preset.filter'] = i.toDouble();
      ph.params.putIfAbsent('preset.amount', () => 80);
    }
    _schedule(ph);
  }

  /// Ảnh nhỏ xem trước các bộ lọc trên ảnh đang chỉnh (tính lại khi ảnh đổi).
  List<RgbaImage>? filterPreviews;
  RgbaImage? _thumbsOf;
  bool _thumbsBusy = false;

  void ensureFilterPreviews() {
    final ph = photo;
    final src = ph?.loaded?.preview;
    if (src == null || _thumbsBusy || identical(_thumbsOf, src)) return;
    _thumbsBusy = true;
    _thumbsOf = src;
    _filterThumbs(src).then((t) {
      filterPreviews = t;
      _thumbsBusy = false;
      notifyListeners();
    }, onError: (_) {
      _thumbsBusy = false;
    });
  }

  void saveLook(String name) {
    final ph = photo;
    if (ph == null) return;
    final x = ph.extras.copy()
      ..match = null
      ..patches = []
      ..heals = []
      ..paints = []
      ..texts = [];
    presets.add(UserPreset(name, Map.of(ph.params)..removeWhere((k, _) => !_lookTools.contains(k.split('.').first)), x, mine: true, swatch: 0xFFA88A7A, full: true));
    presetIndex = presets.length - 1;
    unawaited(_savePresets());
    _say('Đã lưu "$name" vào LUT › Của tôi.');
  }

  void removePreset(int i) {
    if (!presets[i].mine) return;
    presetPreviews.remove(presets.removeAt(i));
    presetIndex = 0;
    unawaited(_savePresets());
    notifyListeners();
  }

  Future<File> _presetFile() async => File('${(await _appDir()).path}/presets.json');

  // Các lần lưu xếp hàng, để lần trước ghi chậm không đè lên preset vừa thêm.
  Future<void> _presetTail = Future.value();
  Future<void> _savePresets() => _presetTail = _presetTail.then((_) => _writePresets());

  Future<void> _writePresets() async {
    try {
      final st = await _store();
      final json = jsonEncode([
        for (final p in presets)
          if (p.mine) {'name': p.name, 'swatch': p.swatch, 'full': p.full, ...st.toJson(p.params, p.extras)}
      ]);
      await st.settle();
      await _writeSafely(await _presetFile(), json);
    } catch (_) {}
  }

  Future<void> _loadPresets() async {
    try {
      final f = await _presetFile();
      if (!f.existsSync()) return;
      final st = await _store();
      for (final e in (jsonDecode(await f.readAsString()) as List).cast<Map>()) {
        final (p, x) = st.fromJson(e);
        presets.add(UserPreset(e['name'] as String, p, x, mine: true, swatch: e['swatch'] as int, full: e['full'] == true));
      }
      notifyListeners();
    } catch (_) {}
  }

  /// Nhập các tệp LUT .cube / preset .xmp. Trả về câu báo cho người dùng.
  /// [apply]: áp luôn LUT vừa nhập vào ảnh đang mở.
  Future<String> importPresets(List<(String, Uint8List)> files, {bool apply = true}) async {
    final ok = <String>[], bad = <String>[];
    for (final (file, bytes) in files) {
      final dot = file.lastIndexOf('.');
      final name = dot > 0 ? file.substring(0, dot) : file, ext = dot > 0 ? file.substring(dot + 1).toLowerCase() : '';
      try {
        if (ext == 'xmp') {
          final x = XmpPreset.parse(utf8.decode(bytes, allowMalformed: true), fallbackName: name);
          presets.add(UserPreset(x.name, x.params, x.extras, mine: true, swatch: 0xFF9C8A7E, full: true));
          ok.add(x.name);
        } else {
          final lut = await compute(CubeLut.parseBytes, bytes);
          presets.add(UserPreset(name, {}, Extras(lut: lut), mine: true, swatch: 0xFF8F7A6C));
          ok.add(name);
        }
      } catch (e) {
        bad.add('$file: ${e is FormatException ? e.message : 'không đọc được tệp.'}');
      }
    }
    if (ok.isNotEmpty) {
      apply ? applyPreset(presets.length - 1) : notifyListeners();
      unawaited(_savePresets());
    }
    return [
      if (ok.length == 1) 'Đã nhập "${ok.first}"${photo == null || !apply ? '' : ' và áp vào ảnh'}.',
      if (ok.length > 1) 'Đã nhập ${ok.length} preset.',
      ...bad,
    ].join('\n');
  }

  String exportCube() {
    final ph = photo;
    return ColorPipeline(ph?.params ?? {}, ph?.extras ?? Extras()).toCube();
  }

  /// Lựa chọn lưu ảnh, nhớ cho lần sau. [saveEdge] = cạnh dài tối đa, 0 = giữ cỡ gốc.
  int saveQuality = 95, saveEdge = 0;

  Future<void> setSaveOptions({int? quality, int? edge}) async {
    saveQuality = quality ?? saveQuality;
    saveEdge = edge ?? saveEdge;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setInt('exportQuality', saveQuality);
    await sp.setInt('exportEdge', saveEdge);
  }

  Future<void> _exportOne(Photo ph, String out, {bool keepPlace = true}) async {
    final ai = _usesAi(ph.params) ? await _analyze(ph) : null;
    if (ai != null && edgeShapeOn(ph.params)) {
      final had = ph.loaded != null;
      await _ensureLoaded(ph);
      await _drawBackdrop(ph);
      if (!had && !_recent.contains(ph)) ph.release();
    }
    final texts = ph.extras.texts;
    await exportJpeg(ph.path, out, ph.params, ph.extras, quality: saveQuality, ai: ai, maxEdge: saveEdge, keepPlace: keepPlace, post: texts.isEmpty ? null : (im) => composeTexts(im, texts));
  }

  /// [keepPlace] = false: bỏ vị trí GPS khỏi ảnh (khi chia sẻ).
  Future<String?> exportCurrent(String outPath, {bool keepPlace = true}) async {
    final ph = photo;
    if (ph == null) return null;
    busy = true;
    notifyListeners();
    try {
      await _exportOne(ph, outPath, keepPlace: keepPlace);
      if (ph.touchedTools.isNotEmpty) lastLook = (withoutPeople(ph.params), ph.extras.copy());
      return outPath;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// Tên tệp xuất của ảnh: tên gốc + "-whale".
  static String exportName(Photo ph) => '${ph.name.contains('.') ? ph.name.substring(0, ph.name.lastIndexOf('.')) : ph.name}-whale';

  /// Tiến độ xuất cả lô (null = không xuất).
  ({int done, int total})? batch;
  bool _stopBatch = false;
  void stopBatch() => _stopBatch = true;

  /// Xuất mọi ảnh trong lô (hoặc ảnh đã chọn) ra thư mục [dir]. Trả về (số ảnh xong, số ảnh lỗi).
  Future<(int, int)> exportAll(String dir, {bool onlySelected = false, Future<void> Function(String path)? onSaved}) async {
    final idx = onlySelected && selected.isNotEmpty ? (selected.toList()..sort()) : List.generate(photos.length, (i) => i);
    final list = [for (final i in idx) photos[i]];
    busy = true;
    _stopBatch = false;
    var done = 0, failed = 0;
    try {
      for (final ph in list) {
        batch = (done: done + failed, total: list.length);
        notifyListeners();
        if (_stopBatch) break;
        try {
          var out = '$dir${Platform.pathSeparator}${exportName(ph)}.jpg';
          for (var k = 2; File(out).existsSync(); k++) {
            out = '$dir${Platform.pathSeparator}${exportName(ph)}-$k.jpg';
          }
          await _exportOne(ph, out);
          await onSaved?.call(out);
          done++;
        } catch (_) {
          failed++; // một ảnh lỗi không làm dừng cả lô
        }
      }
    } finally {
      busy = false;
      batch = null;
      notifyListeners();
    }
    return (done, failed);
  }

  // ── Tự lưu tiến trình ──
  // Điện thoại: ảnh chọn từ thư viện nằm trong thư mục tạm, iOS có thể xóa bất cứ lúc nào,
  // nên chép vào thư mục của app. Mọi thay đổi được ghi vào autosave.serene sau 1,5 giây.
  Timer? _saveTimer;
  bool _restoring = false;

  EditsStore? _edits;
  Future<EditsStore> _store() async => _edits ??= EditsStore(Directory('${(await _appDir()).path}/data'));

  /// Ghi ra tệp tạm rồi đổi tên: app bị tắt giữa chừng không làm hỏng bản đang có.
  static Future<void> _writeSafely(File f, String text) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
  }

  /// Ghi ngay (gọi khi app chuyển xuống nền).
  Future<void> flush() async {
    await _presetTail;
    if (_saveTimer?.isActive != true) return;
    _saveTimer!.cancel();
    await _autosave();
  }

  static Future<Directory> _appDir() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}${Platform.pathSeparator}SERENE');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  Future<List<String>> _keepCopies(List<String> paths) async {
    if (!(Platform.isIOS || Platform.isAndroid)) return paths;
    try {
      final dir = Directory('${(await _appDir()).path}${Platform.pathSeparator}photos');
      if (!dir.existsSync()) dir.createSync();
      final out = <String>[];
      for (final p in paths) {
        if (p.startsWith(dir.path)) {
          out.add(p);
          continue;
        }
        final name = p.split(Platform.pathSeparator).last;
        var dst = '${dir.path}${Platform.pathSeparator}$name';
        for (var k = 1; File(dst).existsSync(); k++) {
          dst = '${dir.path}${Platform.pathSeparator}${k}_$name';
        }
        // Tệp tạm của bộ chọn ảnh thì chuyển hẳn sang (không tốn chỗ gấp đôi).
        final temp = p.contains('/tmp/') || p.toLowerCase().contains('/cache');
        try {
          if (!temp) throw const FileSystemException();
          await File(p).rename(dst);
        } on FileSystemException {
          await File(p).copy(dst);
        }
        out.add(dst);
      }
      return out;
    } catch (_) {
      return paths;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _dropLook();
    _saveTimer?.cancel();
    _settle?.cancel();
    super.dispose();
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (_disposed) return; // việc chạy nền xong sau khi đã đóng
    super.notifyListeners();
    if (_restoring) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 1500), _autosave);
  }

  Future<void> _autosave() async {
    try {
      final f = File('${(await _appDir()).path}${Platform.pathSeparator}autosave.serene');
      if (photos.isEmpty) {
        if (f.existsSync()) f.deleteSync();
        unawaited(_cleanCopies());
        return;
      }
      final st = await _store();
      final json = projectJson(store: st);
      await st.settle();
      // Chỉ đổi công cụ, đổi tab thì dự án vẫn y nguyên: không ghi lại.
      if (json == _saved && f.existsSync()) return;
      await _writeSafely(f, json);
      _saved = json;
    } catch (_) {}
  }

  String? _saved;

  /// Xóa bản chép của ảnh không còn trong danh sách.
  /// Đang chép ảnh vào mà chưa kịp đưa vào danh sách: đừng dọn nhầm.
  int _copying = 0;
  Future<void> _cleanCopies() async {
    if (_copying > 0) return;
    final home = (await _appDir()).path;
    final dir = Directory('$home${Platform.pathSeparator}photos'), small = Directory('$home/thumbs');
    final names = {for (final ph in photos) ph.name};
    if (dir.existsSync() && (Platform.isIOS || Platform.isAndroid)) {
      for (final f in dir.listSync().whereType<File>()) {
        if (!names.contains(f.path.split(RegExp(r'[/\\]')).last)) f.deleteSync();
      }
    }
    if (small.existsSync()) {
      for (final f in small.listSync().whereType<File>()) {
        final n = f.path.split(RegExp(r'[/\\]')).last;
        if (!names.any((e) => n.startsWith('${e}_'))) f.deleteSync();
      }
    }
  }

  /// Mở lại ảnh và chỉnh sửa của lần trước (gọi khi mở app).
  Future<void> restore() async {
    try {
      final sp = await SharedPreferences.getInstance();
      saveQuality = sp.getInt('exportQuality') ?? 95;
      saveEdge = sp.getInt('exportEdge') ?? 0;
    } catch (_) {}
    await _loadPresets();
    try {
      final dir = await _appDir();
      final f = File('${dir.path}${Platform.pathSeparator}autosave.serene');
      if (!f.existsSync()) return;
      final text = await f.readAsString();
      final m = jsonDecode(text) as Map<String, dynamic>;
      // iOS đổi đường dẫn thư mục app sau mỗi lần cài lại / cập nhật: tìm ảnh theo tên trong thư mục hiện tại.
      m['photos'] = [
        for (final e in (m['photos'] as List).cast<Map<String, dynamic>>())
          if (_findPhoto(e['path'] as String, dir) case final p?) {...e, 'path': p}
      ];
      _restoring = true;
      await _loadProject(m, await _store());
      final pf = await _presetFile();
      (await _store()).clean([text, if (pf.existsSync()) await pf.readAsString()]);
      await _cleanCopies();
    } catch (_) {
    } finally {
      _restoring = false;
    }
  }

  static String? _findPhoto(String path, Directory dir) {
    if (File(path).existsSync()) return path;
    final here = '${dir.path}${Platform.pathSeparator}photos${Platform.pathSeparator}${path.split(RegExp(r'[/\\]')).last}';
    return File(here).existsSync() ? here : null;
  }

  // ── Dự án (.serene) ──
  /// [store] = null: nhúng mọi dữ liệu vào tệp (mang sang máy khác được).
  String projectJson({EditsStore? store}) {
    final st = store ?? EditsStore(Directory.systemTemp);
    final embed = store == null;
    return jsonEncode({
      'app': 'SERENE',
      'version': 2,
      'current': current,
      if (lastLook case final l?) 'last': st.toJson(l.$1, l.$2.copy()
        ..patches = []
        ..heals = []
        ..paints = [], embed: embed),
      'photos': [
        for (final ph in photos) {'path': ph.path, 'edited': ph.edited.millisecondsSinceEpoch, ...st.toJson(ph.params, ph.extras, embed: embed)}
      ],
    });
  }

  Future<void> loadProject(String json) async => _loadProject(jsonDecode(json) as Map<String, dynamic>, await _store());

  Future<void> _loadProject(Map<String, dynamic> m, EditsStore st) async {
    photos.clear();
    selected.clear();
    _recent.clear();
    current = -1;
    for (final e in (m['photos'] as List).cast<Map<String, dynamic>>()) {
      final ph = Photo(e['path'] as String);
      final (p, x) = st.fromJson(e);
      ph.params = p;
      ph.extras = x;
      if (e['edited'] case final int t) ph.edited = DateTime.fromMillisecondsSinceEpoch(t);
      photos.add(ph);
    }
    if (m['last'] case final Map l) lastLook = st.fromJson(l);
    current = photos.isEmpty ? -1 : ((m['current'] as num?)?.toInt() ?? 0).clamp(0, photos.length - 1);
    notifyListeners();
    // Chỉ đọc ảnh nhỏ; ảnh nào mở ra mới nạp bản xem trước.
    unawaited(_loadThumbs(List.of(photos)));
  }

  // ── Vẽ lại ──
  Photo? _want;
  bool _wantDraft = false;
  Future<void>? _pump;
  Timer? _settle;

  /// Vẽ lại [ph]. [live] = đang kéo: ảnh nặng thì vẽ bản nửa cỡ cho kịp tay, dừng tay thì vẽ đủ nét.
  void _schedule(Photo ph, {bool live = false}) {
    ph.rendered ??= ph.loaded?.preview;
    ph.stale = true;
    _settle?.cancel();
    if (live) {
      _settle = Timer(const Duration(milliseconds: 140), () {
        if (identical(ph, photo)) unawaited(_render(ph));
      });
    }
    if (_looking = live && _lookLive(ph)) return notifyListeners();
    unawaited(_render(ph, draft: live && _fullMs > 40));
    notifyListeners();
  }

  // ── Kéo thanh màu bằng GPU ──
  /// Ảnh đang kéo, hiện đè lên ảnh đã vẽ. Null = không kéo.
  final look = ValueNotifier<LiveLook?>(null);
  RgbaImage? _lookBase, _lookEnd;
  ui.Image? _lookPhoto;
  bool _looking = false, _lookBusy = false, _lookAgain = false;

  /// Vẽ lần kéo này bằng GPU. False khi không làm được (đổi cả hình, có tối góc, hạt, viền): để CPU vẽ.
  bool _lookLive(Photo ph) {
    if (!LiveLook.ready || !identical(ph, photo) || cropping || touchTool != null) return false;
    final p = _viewParams(ph), st = ph._full, base = st.geo;
    if (base == null || !LiveLook.fits(p) || st.geoKey != _keyOf(p, isGeometryKey, const []) || st.detailKey != _detailKey(ph, p, ph.extras)) return false;
    _lookEnd = null;
    _want = null; // lượt vẽ CPU đang chờ thì khỏi cần
    if (_lookBusy) {
      _lookAgain = true;
      return true;
    }
    _lookBusy = true;
    () async {
      try {
        do {
          _lookAgain = false;
          if (!identical(base, _lookBase)) {
            final im = await LiveLook.upload(base.pixels, base.width, base.height);
            _dropLook();
            _lookBase = base;
            _lookPhoto = im;
          }
          final cube = await LiveLook.upload(LiveLook.bake(ColorPipeline(_viewParams(ph), ph.extras.forColor())), LiveLook.size * LiveLook.size, LiveLook.size);
          final photoIm = _lookPhoto;
          if (_disposed || photoIm == null || !identical(ph, photo)) {
            cube.dispose();
            break;
          }
          final old = look.value;
          look.value = LiveLook(photoIm, cube);
          if (old != null) SchedulerBinding.instance.addPostFrameCallback((_) => old.cube.dispose());
        } while (_lookAgain);
      } finally {
        _lookBusy = false;
      }
    }();
    return true;
  }

  /// Ảnh vẽ đủ nét đã lên màn hình: bỏ lớp GPU.
  void lookShown(RgbaImage im) {
    if (identical(im, _lookEnd)) _dropLook();
  }

  void _dropLook() {
    final old = look.value, im = _lookPhoto;
    _lookBase = _lookEnd = _lookPhoto = null;
    if (!_disposed) look.value = null;
    if (im == null && old == null) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      old?.cube.dispose();
      im?.dispose();
    });
  }

  String _detailKey(Photo ph, ParamMap params, Extras extras) =>
      _keyOf(params, (k) => isSpatialKey(k) && !isGeometryKey(k), [Object.hashAll(extras.patches), Object.hashAll(extras.heals), Object.hashAll(extras.paints), if (needsRetouch(params, extras.patches, ph.ai)) Object.hash(identityHashCode(ph.ai), identityHashCode(ph.ai?.backdrop))]);

  /// Thời gian vẽ đủ nét gần nhất (ms), để biết máy có cần bản nháp khi kéo không.
  int _fullMs = 0;

  /// Yêu cầu vẽ mới nhất thắng: các yêu cầu cũ chưa kịp chạy bị bỏ qua.
  Future<void> _render(Photo ph, {bool draft = false}) {
    _want = ph;
    _wantDraft = draft;
    return _pump ??= () async {
      try {
        while (_want != null) {
          final p = _want!, d = _wantDraft;
          _want = null;
          try {
            await _renderOnce(p, d);
          } catch (e, st) {
            debugPrint('Vẽ ảnh lỗi: $e\n$st');
          }
        }
      } finally {
        _pump = null;
      }
    }();
  }

  /// Khi đang cắt: bỏ khung cắt và khung viền để thấy cả ảnh.
  ParamMap _viewParams(Photo ph) {
    final p = Map.of(ph.params);
    if (cropping && identical(ph, photo)) {
      p.removeWhere((k, _) => k.startsWith('frame.') || const {'crop.l', 'crop.t', 'crop.r', 'crop.b', 'crop.ratio'}.contains(k));
    }
    if ((grayPicking || touchTool != null) && identical(ph, photo)) p.removeWhere((k, _) => k.startsWith('frame.'));
    return p;
  }

  Future<void> _renderOnce(Photo ph, bool draft) async {
    final pv = ph.loaded?.preview;
    if (pv == null) return;
    final w = Stopwatch()..start();
    final params = _viewParams(ph), extras = ph.extras.copy();
    final now = _print(ph.params, ph.extras), crop = cropping;
    final partial = crop || params.length != ph.params.length;
    final src = draft ? ph._half ??= await _shrinkBg(pv, previewMaxSide ~/ 2) : pv;
    final st = draft ? ph._draft : ph._full;
    final dk = _detailKey(ph, params, extras);
    if (st.detailKey != dk || st.detail == null) {
      st.detail = await renderDetail(src, params, extras.patches, ph.ai, heals: extras.heals, paints: extras.paints);
      st.detailKey = dk;
      st.geoKey = null;
    }
    if (!draft) unawaited(_drawBackdrop(ph));
    final gk = _keyOf(params, isGeometryKey, const []);
    if (st.geoKey != gk || st.geo == null) {
      st.geo = await renderGeometry(st.detail!, params);
      st.geoKey = gk;
    }
    final out = await renderPreview(st.geo!, params, extras);
    if (ph.loaded == null) return; // ảnh đã được trả bộ nhớ trong lúc vẽ
    // Vừa chấm thêm đốm trong lúc vẽ: ảnh đang hiện đã có đốm đó, bản này thì chưa. Đợi bản kế tiếp.
    if (_want != null && identical(ph, _want) && extras.heals.length < ph.extras.heals.length) return;
    ph.rendered = out;
    if (identical(ph, photo) && !_lookBusy && (!_looking || _print(ph.params, ph.extras) == now)) _lookEnd = out;
    ph.wholeFrame = crop;
    live.removeWhere((s) => s.until != null && (s.until! <= extras.paints.length || ph.extras.paints.length < s.until!));
    if (!draft) {
      _fullMs = w.elapsedMilliseconds;
      if (_print(ph.params, ph.extras) == now && !partial) {
        ph.stale = false;
        ph.thumb = await _shrinkBg(out, thumbMaxSide);
      }
    }
    notifyListeners();
  }

  static String _keyOf(ParamMap p, bool Function(String) want, List<int> more) {
    final ks = p.keys.where(want).toList()..sort();
    return [for (final k in ks) '$k=${p[k]}', ...more].join(';');
  }

  void _tell() => notifyListeners();

  void _say(String m) {
    message = m;
    notifyListeners();
  }

  String? takeMessage() {
    final m = message;
    message = null;
    return m;
  }
}

// ── Hàm chạy nền (compute) ──

Future<CubeLut> _bakeLut(ParamMap p, Extras x, String name) => Isolate.run(() => ColorPipeline(p, x).toLut(title: name));
Future<List<RgbaImage>> _filterThumbs(RgbaImage im) => Isolate.run(() => filterThumbs(im));

Future<RgbaImage> _shrinkBg(RgbaImage im, int side) => Isolate.run(() => shrink(im, side));

Map<String, double> _normOf((RgbaImage, double, Illuminant, double?) a) => autoNormalize(a.$1, keep: a.$2, light: a.$3, face: a.$4);
Map<String, double> _basicOf((RgbaImage, Illuminant, double?) a) => autoBasic(a.$1, light: a.$2, face: a.$3);
Map<String, double>? _skinOf((RgbaImage, Analysis) a) => autoSkin(a.$1, a.$2);
double? _faceOf((RgbaImage, Analysis) a) => faceLight(a.$1, a.$2);

MatchTransfer _matchOf((RgbaImage, RgbaImage, double) a) => MatchTransfer.from(a.$1, a.$2)..lut(a.$3);

RgbaImage _withPatches((RgbaImage, List<ErasePatch>) a) {
  final pl = Planes.of(a.$1);
  for (final p in a.$2) {
    p.applyTo(pl);
  }
  return pl.toImage();
}

/// Chọn vùng: chấm vào người → mặt nạ người; chỗ khác → vùng cùng màu nối liền quanh điểm.
Float32List _regionSelect((RgbaImage, double, double, int, PoseInfo?) a) {
  final (img, u, v, grow, pose) = a;
  final w = img.width, h = img.height, px = img.pixels;
  final out = Float32List(w * h);
  if (pose != null) {
    final mv = sampleBilinear(pose.mask, pose.mw, pose.mh, u * pose.mw - .5, v * pose.mh - .5);
    if (mv > .5) {
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final m = sampleBilinear(pose.mask, pose.mw, pose.mh, x / w * pose.mw - .5, y / h * pose.mh - .5);
          out[y * w + x] = m > .4 ? 1 : 0;
        }
      }
      return _grow(out, w, h, grow + 4);
    }
  }
  final sx = (u * w).round().clamp(0, w - 1), sy = (v * h).round().clamp(0, h - 1);
  final o0 = (sy * w + sx) * 4;
  final r0 = px[o0], g0 = px[o0 + 1], b0 = px[o0 + 2];
  final maxR = math.max(w, h) * .2;
  const tol = 38;
  final stack = <int>[sy * w + sx];
  out[sy * w + sx] = 1;
  while (stack.isNotEmpty) {
    final i = stack.removeLast();
    final x = i % w, y = i ~/ w;
    for (final (dx, dy) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
      final nx = x + dx, ny = y + dy;
      if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
      final j = ny * w + nx;
      if (out[j] > 0) continue;
      if ((nx - sx) * (nx - sx) + (ny - sy) * (ny - sy) > maxR * maxR) continue;
      final o = j * 4;
      if ((px[o] - r0).abs() + (px[o + 1] - g0).abs() + (px[o + 2] - b0).abs() > tol * 2) continue;
      out[j] = 1;
      stack.add(j);
    }
  }
  return _grow(out, w, h, grow);
}

/// Chọn phương án hợp ý nhất; trả về mọi phương án (hẹp → rộng) ở cỡ ảnh.
(List<Float32List>, int) _choose((List<ObjectMask>, int, int, Stroke?, PoseInfo?, double, double) a) {
  final (found, w, h, stroke, pose, u, v) = a;
  if (stroke != null) {
    final painted = stroke.fill(w, h);
    final ok = <Float32List>[];
    var best = -1, score = -1.0;
    for (final f in found) {
      final s = stroke.snap(f.at(w, h), painted);
      if (s == null) continue;
      ok.add(s);
      if (f.score > score - .06) {
        score = f.score;
        best = ok.length - 1;
      }
    }
    // Nét gốc luôn là một phương án để quay về.
    return stroke.isLoop ? ([...ok, painted], best < 0 ? 0 : best) : ([painted, ...ok], best + 1);
  }
  Float32List? person;
  if (pose != null && sampleBilinear(pose.mask, pose.mw, pose.mh, u * pose.mw - .5, v * pose.mh - .5) > .5) {
    final f = found.first;
    person = Float32List(f.w * f.h);
    for (var y = 0; y < f.h; y++) {
      for (var x = 0; x < f.w; x++) {
        person[y * f.w + x] = sampleBilinear(pose.mask, pose.mw, pose.mh, (x + .5) * pose.mw / f.gridW - .5, (y + .5) * pose.mh / f.gridH - .5) - .5;
      }
    }
  }
  return ([for (final f in found) f.at(w, h)], bestObject(found, person: person));
}

Float32List _growBy((Float32List, int, int, int) a) => _grow(a.$1, a.$2, a.$3, a.$4);

Float32List _grow(Float32List m, int w, int h, int px) {
  if (px <= 0) return m;
  final b = boxBlur(m, w, h, px);
  for (var i = 0; i < b.length; i++) {
    b[i] = b[i] > .02 ? 1 : 0;
  }
  return b;
}

double _tiltFor((RgbaImage, int) a) => estimateTilt(a.$1, mode: a.$2);

/// Một lần tẩy hoặc sửa vùng: đủ để làm lại bằng cách khác.
class _Repaint {
  _Repaint(this.photo, this.mask, this.before, {required this.cloud, this.prompt, this.tries = 0});
  final Photo? photo;
  final Float32List? mask;
  final List<ErasePatch> before;
  final bool cloud;
  final String? prompt;
  final int tries;

  _Repaint again() => _Repaint(photo, mask, before, cloud: cloud, prompt: prompt, tries: tries + 1);
}
