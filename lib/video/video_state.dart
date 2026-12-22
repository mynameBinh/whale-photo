import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'composer.dart';
import 'media.dart';
import 'music.dart';
import 'templates.dart';

/// Trạng thái của một video đang làm: ảnh/clip, mẫu, kiểu ghép, nhạc, chữ.
class VideoState extends ChangeNotifier {
  VideoState({String templateId = 'cut'}) {
    applyTemplate(templateById(templateId), notify: false);
  }

  final items = <MediaItem>[];
  late VideoTemplate template;
  late VideoStyle style;
  bool _titleEdited = false;
  late VideoLayout layout;
  late VideoTransition transition;
  late int beatsPerShot;
  late int filter;
  VideoAspect aspect = VideoAspect.story;

  /// Nhạc dựng sẵn đang chọn (null khi dùng nhạc riêng hoặc tắt nhạc).
  String? trackId;
  String? customMusicPath, customMusicName;
  BeatGrid? _customGrid;
  bool musicOff = false;
  bool beatSync = true;

  String title = '';
  bool showDate = true;
  DateTime date = DateTime.now();

  bool preparing = false;
  String? message;
  int _prepareGen = 0;

  Timeline timeline = Timeline(const [], BeatGrid.even(.6));

  MusicTrack? get track => musicOff || customMusicPath != null ? null : trackById(trackId);

  BeatGrid get grid {
    if (!beatSync || musicOff) return BeatGrid.even(.75);
    if (customMusicPath != null) return _customGrid ?? BeatGrid.even(.6);
    final t = track;
    return t == null ? BeatGrid.even(.6) : BeatGrid.fromBpm(t.bpm, t.seconds);
  }

  /// Nhịp gốc của mẫu được giãn để mỗi cảnh không quá nhanh với nhạc nhanh (vd. 1 phách 128 BPM ≈ 0,47 s).
  int get effectiveBeats {
    final g = grid;
    var n = beatsPerShot;
    while (n * g.interval < .42 && n < 8) {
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

  void applyTemplate(VideoTemplate t, {bool notify = true}) {
    template = t;
    layout = t.layout;
    transition = t.transition;
    beatsPerShot = t.beatsPerShot;
    filter = t.filter;
    style = VideoStyle.of(t);
    if (customMusicPath == null) {
      trackId = t.track;
      musicOff = false;
    }
    if (!_titleEdited) title = t.title;
    if (notify) {
      _rebuild();
      _prepareAll();
    }
  }

  Future<void> addMedia(List<String> paths) async {
    for (final p in paths) {
      if (items.length >= 40) break;
      items.add(MediaItem(p));
    }
    await _prepareAll();
  }

  void removeAt(int i) {
    items.removeAt(i).dispose();
    _rebuild();
  }

  void reorder(int from, int to) {
    if (to > from) to -= 1;
    final m = items.removeAt(from);
    items.insert(to, m);
    _rebuild();
  }

  void setLayout(VideoLayout l) {
    layout = l;
    _rebuild();
  }

  void setTransition(VideoTransition t) {
    transition = t;
    notifyListeners();
  }

  void setBeats(int n) {
    beatsPerShot = n;
    _rebuild();
  }

  void setAspect(VideoAspect a) {
    aspect = a;
    notifyListeners();
  }

  void setTrack(String? id) {
    customMusicPath = null;
    customMusicName = null;
    _customGrid = null;
    musicOff = id == null;
    trackId = id;
    _rebuild();
  }

  void setBeatSync(bool v) {
    beatSync = v;
    _rebuild();
  }

  Future<void> setCustomMusic(String path, String name) async {
    preparing = true;
    message = 'Đang nghe nhịp bài nhạc…';
    notifyListeners();
    try {
      final (g, _) = await analyzeMusic(path);
      customMusicPath = path;
      customMusicName = name;
      _customGrid = g;
      musicOff = false;
      message = null;
    } catch (e) {
      message = 'Không đọc được tệp nhạc này.';
    }
    preparing = false;
    _rebuild();
  }

  void setTitle(String v) {
    title = v;
    _titleEdited = true;
    notifyListeners();
  }

  void setShowDate(bool v) {
    showDate = v;
    notifyListeners();
  }

  void setDate(DateTime d) {
    date = d;
    notifyListeners();
  }

  /// Chỉnh một phần của mẫu (chữ, thành phần, hiệu ứng).
  void editStyle(void Function(VideoStyle s) f) {
    f(style);
    notifyListeners();
  }

  /// Về lại mặc định của mẫu đang dùng (giữ ảnh, nhạc và chữ đã gõ).
  void resetStyle() {
    style = VideoStyle.of(template);
    layout = template.layout;
    transition = template.transition;
    beatsPerShot = template.beatsPerShot;
    _rebuild();
  }

  /// Chỉnh riêng một ảnh / clip (chú thích, độ dài, điểm lấy khung, đoạn bắt đầu).
  void editItem(MediaItem m, void Function(MediaItem m) f) {
    f(m);
    _rebuild();
  }

  void setFilter(int f) {
    filter = f;
    _prepareAll();
  }

  void _rebuild() {
    timeline = buildTimeline(items, layout, effectiveBeats, grid);
    notifyListeners();
  }

  /// Chuẩn bị (giải mã, áp lọc, tách khung clip) cho mọi item theo bộ lọc hiện tại.
  Future<void> _prepareAll() async {
    final gen = ++_prepareGen;
    preparing = true;
    notifyListeners();
    var failed = 0;
    for (final m in List.of(items)) {
      if (gen != _prepareGen) return;
      try {
        await m.prepare(filter);
      } catch (_) {
        failed++;
      }
      _rebuild();
    }
    if (gen != _prepareGen) return;
    items.removeWhere((m) {
      if (m.error != null && !m.ready) {
        m.dispose();
        return true;
      }
      return false;
    });
    preparing = false;
    message = failed > 0 ? 'Bỏ qua $failed tệp không đọc được.' : null;
    _rebuild();
  }

  @override
  void dispose() {
    _prepareGen++;
    for (final m in items) {
      m.dispose();
    }
    super.dispose();
  }
}
