import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../engine/filters.dart';
import 'composer.dart';
import 'media.dart';
import 'music.dart';
import 'project_store.dart';
import 'templates.dart';

/// Trạng thái của một dự án video: các cảnh, kiểu ghép, nhạc, chữ. Tự lưu sau mỗi thay đổi.
class VideoState extends ChangeNotifier {
  VideoState({String templateId = 'cut'}) {
    applyTemplate(templateById(templateId), notify: false);
  }

  /// Mã dự án (thư mục lưu). Có ngay khi thêm ảnh, clip đầu tiên.
  String? id;
  String name = '';
  bool _named = false;

  final items = <MediaItem>[];
  final _sources = <String, MediaSource>{};
  late VideoTemplate template;
  late VideoStyle style;
  bool _titleEdited = false;
  late VideoLayout layout;
  late VideoTransition transition;
  late int beatsPerShot;
  bool _beatsChosen = false;
  late int filter;
  VideoAspect aspect = VideoAspect.story;

  VideoMusic? music;
  bool beatSync = true;

  String title = '';
  bool showDate = true;
  DateTime date = DateTime.now();

  /// Cảnh đang chọn trên timeline.
  MediaItem? picked;

  bool preparing = false;
  String? message;
  int _gen = 0;
  bool _closed = false;

  /// Cảnh có tệp gốc tạm thời không thấy (vd. ổ cứng ngoài chưa cắm): giữ lại trong dự án, không vẽ.
  final _missing = <(int, Map<String, dynamic>)>[];

  Timeline timeline = Timeline(const [], BeatGrid.even(.75));

  BeatGrid get grid => music == null || !beatSync ? BeatGrid.even(.75) : music!.grid;

  /// Nhịp của mẫu được giãn cho vừa mắt: nhạc quá nhanh, hoặc quá ít cảnh mà người dùng chưa tự chọn nhịp.
  int get effectiveBeats {
    final step = grid.interval;
    var n = beatsPerShot;
    while (n * step < .42 && n < 8) {
      n *= 2;
    }
    while (!_beatsChosen && layout == VideoLayout.single && items.length * n * step < 6 && n * step < 2 && n < 8) {
      n *= 2;
    }
    return n;
  }

  double get duration => timeline.duration;

  VideoComposer composer({Map<int, ui.Image>? frames}) => VideoComposer(
        template: template,
        layout: layout,
        transition: transition,
        timeline: timeline,
        items: items,
        title: title,
        date: date,
        style: style,
        showDate: showDate,
        frames: frames,
      );

  // ── Hoàn tác (các cảnh trên timeline) ──
  final _undo = <List<MediaItem>>[], _redo = <List<MediaItem>>[];
  Object? _lastKey;
  DateTime _lastAt = DateTime(0);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  List<MediaItem> _snap() => [for (final m in items) m.copy()];

  /// Ghi lại trước khi sửa. Cùng một thao tác kéo ([key]) chỉ ghi một lần.
  void _remember([Object? key]) {
    final now = DateTime.now();
    final same = key != null && key == _lastKey && now.difference(_lastAt) < const Duration(seconds: 1);
    _lastKey = key;
    _lastAt = now;
    if (same) return;
    _undo.add(_snap());
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
  }

  void _swap(List<List<MediaItem>> from, List<List<MediaItem>> to) {
    if (from.isEmpty) return;
    to.add(_snap());
    items
      ..clear()
      ..addAll(from.removeLast());
    picked = null;
    _lastKey = null;
    _rebuild();
  }

  void undo() => _swap(_undo, _redo);
  void redo() => _swap(_redo, _undo);

  // ── Mẫu ──
  void applyTemplate(VideoTemplate t, {bool notify = true}) {
    template = t;
    layout = t.layout;
    transition = t.transition;
    beatsPerShot = t.beatsPerShot;
    _beatsChosen = false;
    filter = t.filter;
    style = VideoStyle.of(t);
    if (!_titleEdited) title = t.title;
    if (notify) {
      _rebuild();
      _prepare();
    }
  }

  // ── Các cảnh ──
  MediaSource _source(String path) => _sources.putIfAbsent(path, () => MediaSource(path)..onFrame = _onFrame);

  /// Có thêm khung hình (xem trước) hoặc ảnh nhỏ (timeline).
  final repaint = ValueNotifier<int>(0);
  void _onFrame() {
    if (!_closed) repaint.value++;
  }

  static const maxItems = 60;

  Future<void> addMedia(List<String> paths, {int? at}) async {
    if (paths.isEmpty) return;
    final first = id == null;
    final pid = id ??= VideoProjects.newId();
    preparing = true;
    notifyListeners();
    if (!first) _remember();
    var i = at ?? items.length, failed = 0;
    for (final p in paths) {
      if (items.length >= maxItems) {
        message = 'Mỗi video tối đa $maxItems cảnh.';
        break;
      }
      try {
        final kept = await VideoProjects.keep(pid, p);
        if (_closed) return;
        items.insert(math.min(i++, items.length), MediaItem(kept, source: _source(kept)));
      } catch (_) {
        failed++;
      }
    }
    if (failed > 0) message = 'Không chép được $failed tệp vào dự án. Kiểm tra bộ nhớ trống.';
    await _prepare();
  }

  void removeItem(MediaItem m) {
    _remember();
    items.remove(m);
    if (picked == m) picked = null;
    _rebuild();
  }

  void reorder(int from, int to) {
    if (to > from) to -= 1;
    move(from, to);
  }

  /// Đưa cảnh [from] tới vị trí [to] (tính sau khi đã lấy ra).
  void move(int from, int to) {
    if (from == to) return;
    _remember();
    final m = items.removeAt(from);
    items.insert(to, m);
    _rebuild();
  }

  void pick(MediaItem? m) {
    picked = m;
    notifyListeners();
  }

  /// Đoạn đang hiện trên timeline của cảnh [i]. Kiểu ghép nhiều ảnh thì là cảnh chứa nó.
  Shot? shotOf(int i) {
    for (final s in timeline.shots) {
      if (s.items.contains(i)) return s;
    }
    return null;
  }

  double secondsOf(MediaItem m) => m.length ?? math.min(shotOf(items.indexOf(m))?.length ?? 1, m.usable);

  /// Cắt cảnh tại thời điểm [t] của video. False khi quá sát mép cảnh.
  bool splitAt(double t) {
    final s = timeline.shotAt(t);
    if (s == null || layout != VideoLayout.single || items.length >= maxItems) return false;
    final cut = t - s.start;
    if (cut < minShotSeconds || s.length - cut < minShotSeconds) return false;
    _remember();
    final a = items[s.items.first];
    final b = a.copy()
      ..start = a.isVideo ? a.start + cut : 0
      ..length = s.length - cut
      ..caption = '';
    a.length = cut;
    items.insert(s.index + 1, b);
    picked = b;
    _rebuild();
    return true;
  }

  void duplicate(MediaItem m) {
    if (items.length >= maxItems) return;
    _remember();
    final b = m.copy();
    items.insert(items.indexOf(m) + 1, b);
    picked = b;
    _rebuild();
  }

  /// Chọn đoạn [from]..[to] (giây) của clip.
  void setRange(MediaItem m, double from, double to) {
    _remember(('trim', m));
    final total = m.source.total;
    m.start = from.clamp(0, math.max(0, total - minShotSeconds)).toDouble();
    m.length = (to - m.start).clamp(minShotSeconds, math.max(minShotSeconds, total - m.start)).toDouble();
    m.beats = null;
    _rebuild();
  }

  /// Đặt độ dài cảnh (giây), giữ nguyên chỗ bắt đầu.
  void setLength(MediaItem m, double seconds) {
    _remember(('trim', m));
    m.length = seconds.clamp(minShotSeconds, m.isVideo ? math.max(minShotSeconds, m.usable) : 60).toDouble();
    m.beats = null;
    _rebuild();
  }

  /// Chỉnh riêng một ảnh / clip (chú thích, độ dài theo phách, điểm lấy khung).
  void editItem(MediaItem m, void Function(MediaItem m) f) {
    _remember(('edit', m));
    f(m);
    _rebuild();
  }

  // ── Kiểu ghép ──
  void setLayout(VideoLayout l) {
    layout = l;
    picked = null;
    _rebuild();
  }

  void setTransition(VideoTransition t) {
    transition = t;
    _changed();
  }

  void setBeats(int n) {
    beatsPerShot = n;
    _beatsChosen = true;
    _rebuild();
  }

  void setAspect(VideoAspect a) {
    aspect = a;
    _changed();
  }

  void setFilter(int f) {
    filter = f;
    _changed();
    _prepare();
  }

  // ── Nhạc ──
  bool loadingMusic = false;

  Future<void> musicFrom(String videoPath, String name) async {
    loadingMusic = true;
    notifyListeners();
    try {
      final dir = await VideoProjects.folder(id ??= VideoProjects.newId());
      final m = await musicFromVideo(videoPath, name, '${dir.path}/music_${VideoProjects.newId()}.m4a');
      if (_closed) return;
      _dropMusicFile();
      music = m;
    } on FormatException catch (e) {
      message = e.message;
    } catch (_) {
      message = 'Không lấy được nhạc từ video này.';
    }
    loadingMusic = false;
    if (!_closed) _rebuild();
  }

  void _dropMusicFile() {
    final old = music;
    if (old != null) File(old.path).delete().ignore();
  }

  void removeMusic() {
    _dropMusicFile();
    music = null;
    _rebuild();
  }

  void setMusicOffset(double v) {
    final m = music;
    if (m == null) return;
    m.offset = v.clamp(0, math.max(0, m.seconds - 1)).toDouble();
    _rebuild();
  }

  void setMusicVolume(double v) {
    music?.volume = v;
    _changed();
  }

  void setBeatSync(bool v) {
    beatSync = v;
    _rebuild();
  }

  // ── Chữ, thành phần ──
  void setTitle(String v) {
    title = v;
    _titleEdited = true;
    _changed();
  }

  void setShowDate(bool v) {
    showDate = v;
    _changed();
  }

  void setDate(DateTime d) {
    date = d;
    _changed();
  }

  void editStyle(void Function(VideoStyle s) f) {
    f(style);
    _changed();
  }

  /// Về lại mặc định của mẫu đang dùng (giữ ảnh, nhạc và chữ đã gõ).
  void resetStyle() {
    style = VideoStyle.of(template);
    layout = template.layout;
    transition = template.transition;
    beatsPerShot = template.beatsPerShot;
    _beatsChosen = false;
    _rebuild();
  }

  void _rebuild() {
    timeline = buildTimeline(items, layout, effectiveBeats, grid);
    _fetchSoon();
    _changed();
  }

  void _changed() {
    if (_closed) return;
    _saveSoon();
    notifyListeners();
  }

  // ── Chuẩn bị hình ──
  /// Đọc ảnh, clip theo bộ lọc hiện tại, rồi tách khung cho các đoạn đang dùng.
  Future<void> _prepare() async {
    final gen = ++_gen;
    preparing = true;
    notifyListeners();
    final bad = <MediaSource>{};
    for (final s in {for (final m in items) m.source}) {
      try {
        await s.prepare(filter);
      } catch (_) {
        if (!s.ready) bad.add(s);
      }
      if (gen != _gen || _closed) return;
      timeline = buildTimeline(items, layout, effectiveBeats, grid);
      notifyListeners();
    }
    final before = items.length;
    items.removeWhere((m) => bad.contains(m.source));
    if (items.length < before) message = 'Bỏ qua ${before - items.length} tệp không đọc được.';
    preparing = false;
    timeline = buildTimeline(items, layout, effectiveBeats, grid);
    _changed();
    await _fetch(gen);
  }

  Timer? _fetchTimer;
  void _fetchSoon() {
    _fetchTimer?.cancel();
    _fetchTimer = Timer(const Duration(milliseconds: 250), () {
      if (!preparing && !_closed) _fetch(++_gen);
    });
  }

  Future<void> _fetch(int gen) async {
    bool stop() => gen != _gen || _closed;
    for (final m in List.of(items)) {
      if (stop()) return;
      final fs = m.source.frames;
      if (!m.isVideo || fs == null) continue;
      try {
        await fs.ensure(m.start, m.start + math.min(secondsOf(m) + .1, m.usable), stop: stop);
      } catch (_) {}
      _onFrame();
    }
    for (final s in {for (final m in items) m.source}) {
      if (stop()) return;
      await s.loadThumbs(stop: stop);
    }
  }

  // ── Lưu và mở dự án ──
  Timer? _saveTimer;
  void _saveSoon() {
    if (id == null || _opening) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 900), save);
  }

  bool _opening = false;

  /// Tên hiện trên màn hình: tên người dùng đặt, không có thì theo tiêu đề hoặc ngày.
  String get label => _named ? name : _autoName;

  String get _autoName {
    final t = title.trim();
    return _titleEdited && t.isNotEmpty ? t : 'Video ${date.day}.${date.month}';
  }

  /// Ghi dự án ngay. Nội dung và ảnh bìa được chụp lại tức thì nên gọi được cả lúc đang đóng.
  Future<void> save() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final pid = id;
    if (pid == null || (items.isEmpty && _missing.isEmpty && music == null)) return;
    if (!_named) name = _autoName;
    final list = [
      for (final m in items) <String, dynamic>{'path': m.path, ...m.toJson()},
    ];
    for (final (i, m) in _missing) {
      list.insert(math.min(i, list.length), m);
    }
    final song = music;
    final json = <String, dynamic>{
      'version': 1,
      'name': name,
      'named': _named,
      'edited': DateTime.now().millisecondsSinceEpoch,
      'seconds': duration,
      'template': template.id,
      'layout': layout.name,
      'transition': transition.name,
      'beats': beatsPerShot,
      'beatsChosen': _beatsChosen,
      'filter': filter,
      'aspect': aspect.name,
      'title': title,
      'titleEdited': _titleEdited,
      'showDate': showDate,
      'date': date.millisecondsSinceEpoch,
      'beatSync': beatSync,
      'style': style.toJson(),
      if (song != null) 'music': {'path': song.path, ...song.toJson()},
      'items': list,
    };
    final cover = _cover();
    try {
      final dir = await VideoProjects.folder(pid);
      for (final m in [...list, if (json['music'] case final Map<String, dynamic> x) x]) {
        m['path'] = VideoProjects.relative(dir, m['path'] as String);
      }
      await VideoProjects.write(pid, json, cover: cover);
    } catch (e) {
      if (!_closed) {
        message = 'Chưa lưu được dự án. Kiểm tra bộ nhớ trống.';
        notifyListeners();
      }
    }
  }

  Future<Uint8List?>? _cover() {
    if (timeline.shots.isEmpty || !items[timeline.shots.first.items.first].ready) return null;
    const w = 320.0;
    final size = ui.Size(w, (w / aspect.ratio).roundToDouble());
    final rec = ui.PictureRecorder();
    final c = composer();
    final canvas = ui.Canvas(rec)..clipRect(ui.Offset.zero & size);
    c.paint(canvas, size, c.posterTime);
    final pic = rec.endRecording();
    return () async {
      final im = await pic.toImage(size.width.round(), size.height.round());
      pic.dispose();
      final png = await im.toByteData(format: ui.ImageByteFormat.png);
      im.dispose();
      return png?.buffer.asUint8List();
    }();
  }

  /// Mở lại dự án đã lưu.
  Future<void> open(String projectId) async {
    id = projectId;
    _opening = true;
    preparing = true;
    try {
      final m = await VideoProjects.read(projectId);
      final dir = await VideoProjects.folder(projectId);
      if (_closed) return;
      name = m['name'] as String? ?? '';
      _named = m['named'] as bool? ?? false;
      applyTemplate(templateById(m['template'] as String? ?? ''), notify: false);
      layout = VideoLayout.values.asNameMap()[m['layout']] ?? layout;
      transition = VideoTransition.values.asNameMap()[m['transition']] ?? transition;
      beatsPerShot = m['beats'] as int? ?? beatsPerShot;
      _beatsChosen = m['beatsChosen'] as bool? ?? false;
      filter = (m['filter'] as int? ?? filter).clamp(0, filters.length - 1);
      aspect = VideoAspect.values.asNameMap()[m['aspect']] ?? aspect;
      title = m['title'] as String? ?? title;
      _titleEdited = m['titleEdited'] as bool? ?? false;
      showDate = m['showDate'] as bool? ?? true;
      date = DateTime.fromMillisecondsSinceEpoch(m['date'] as int? ?? date.millisecondsSinceEpoch);
      beatSync = m['beatSync'] as bool? ?? true;
      style.readJson(m['style'] as Map<String, dynamic>? ?? const {});
      if (m['music'] case final Map<String, dynamic> x) {
        final p = VideoProjects.absolute(dir, x['path'] as String);
        if (File(p).existsSync()) music = VideoMusic.fromJson(x, p);
      }
      final used = <String>{};
      final list = m['items'] as List? ?? const [];
      for (var i = 0; i < list.length; i++) {
        final x = list[i] as Map<String, dynamic>;
        used.add(x['path'] as String);
        final p = VideoProjects.absolute(dir, x['path'] as String);
        if (File(p).existsSync()) {
          items.add(MediaItem(p, source: _source(p))..readJson(x));
        } else {
          _missing.add((i, x));
        }
      }
      VideoProjects.clean(dir, used);
      if (_missing.isNotEmpty) message = 'Không thấy ${_missing.length} tệp gốc (đã chuyển chỗ hoặc xóa). Dự án vẫn giữ chỗ của chúng.';
    } catch (_) {
      message = 'Không mở được dự án này.';
    }
    if (_closed) return;
    _opening = false;
    await _prepare();
  }

  @override
  void dispose() {
    if (!_opening) save();
    _closed = true;
    _gen++;
    _saveTimer?.cancel();
    _fetchTimer?.cancel();
    for (final s in _sources.values) {
      s.dispose();
    }
    repaint.dispose();
    super.dispose();
  }
}
