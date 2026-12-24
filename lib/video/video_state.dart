import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../engine/ai/makeup.dart';
import '../engine/ai/people.dart';
import '../engine/ai/reshape.dart';
import '../engine/filters.dart';
import '../engine/pipeline.dart';
import '../model/tools.dart';
import 'beauty.dart';
import 'composer.dart';
import 'effects.dart';
import 'ffmpeg.dart';
import 'frames.dart';
import 'look.dart';
import 'media.dart';
import 'music.dart';
import 'notes.dart';
import 'project_store.dart';
import 'scenes.dart';
import 'sound.dart';
import 'slim.dart';
import 'speed.dart';
import 'templates.dart';

part 'video_beauty.dart';

/// Trạng thái của một dự án video: các cảnh, kiểu ghép, nhạc, chữ. Tự lưu sau mỗi thay đổi.
class VideoState extends ChangeNotifier {
  VideoState({String templateId = 'cut'}) {
    applyTemplate(templateById(templateId), notify: false);
  }

  /// Mã dự án (thư mục lưu). Có ngay khi thêm ảnh, clip đầu tiên.
  String? id;
  String name = '';
  bool _named = false;
  bool get named => _named;

  /// Ngày của daily (dự án gom các đoạn quay trong một ngày). Null là dự án thường.
  DateTime? daily;

  /// Cảnh vừa quay xong được thêm vào: màn chỉnh đưa vạch phát tới đây.
  MediaItem? arrived;

  final items = <MediaItem>[];
  final _sources = <String, MediaSource>{};
  late VideoTemplate template;
  late VideoStyle style;
  bool _titleEdited = false;

  /// Kiểu ghép áp cho cả video gần nhất: ảnh thêm sau cũng theo kiểu này.
  late SceneLayout layout;

  /// Chuyển cảnh chung cho những chỗ chưa chọn riêng.
  late VideoTransition transition;
  late int beatsPerShot;
  bool _beatsChosen = false;
  VideoLook look = const VideoLook(0);
  VideoAspect aspect = VideoAspect.story;

  VideoMusic? music;
  bool beatSync = true;

  String title = '';
  bool showDate = true;
  DateTime date = DateTime.now();

  /// Các dòng chữ trên video.
  final notes = <TextNote>[];

  /// Đang chọn trên timeline: một cảnh, một dòng chữ, hoặc một chỗ cắt (cảnh đứng sau chỗ cắt). Mỗi lúc chỉ một thứ.
  MediaItem? picked, cut;
  TextNote? note;

  /// Tiếng gốc của các clip so với nhạc nền, và nhạc có tự nhỏ lại khi có tiếng nói không.
  double clipVolume = 1;
  bool duck = false;

  bool preparing = false;
  String? message;
  int _gen = 0;
  bool _closed = false;

  /// Cảnh có tệp gốc tạm thời không thấy (vd. ổ cứng ngoài chưa cắm): giữ lại trong dự án, không vẽ.
  final _missing = <(int, Map<String, dynamic>)>[];

  /// Tệp cất LUT riêng trong thư mục dự án.
  final _lutFiles = Map<CubeLut, String>.identity();

  Timeline timeline = Timeline(const [], BeatGrid.even(.75));

  BeatGrid get grid => music == null || !beatSync ? BeatGrid.even(.75) : music!.grid;

  /// Nhịp của mẫu được giãn cho vừa mắt: nhạc quá nhanh, hoặc quá ít cảnh mà người dùng chưa tự chọn nhịp.
  int get effectiveBeats {
    final step = grid.interval;
    var n = beatsPerShot;
    while (n * step < .42 && n < 8) {
      n *= 2;
    }
    while (!_beatsChosen && items.every((m) => !m.joined) && items.length * n * step < 6 && n * step < 2 && n < 8) {
      n *= 2;
    }
    return n;
  }

  double get duration => timeline.duration;

  final _beauty = _BeautyDraft();

  /// Dò mặt, dáng tiến thêm một bước.
  final beautyTick = ValueNotifier<int>(0);
  void _tell() {
    if (!_closed) notifyListeners();
  }

  VideoComposer composer({Map<int, ui.Image>? frames, double pixelRatio = 1, TextNote? focus, List<DrawnSpot>? spots}) => VideoComposer(
        template: template,
        transition: transition,
        timeline: timeline,
        items: items,
        title: title,
        date: date,
        style: style,
        showDate: showDate,
        notes: notes,
        frames: frames,
        pixelRatio: pixelRatio,
        focus: focus,
        spots: spots,
      );

  // ── Hoàn tác (cảnh, chữ, chuyển cảnh) ──
  final _undo = <_Snap>[], _redo = <_Snap>[];
  Object? _lastKey;
  DateTime _lastAt = DateTime(0);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  _Snap _snap() => _Snap([for (final m in items) m.copy()], [for (final n in notes) n.copy()], transition, layout, template, style.toJson(), beatsPerShot, look);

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

  void _swap(List<_Snap> from, List<_Snap> to) {
    if (from.isEmpty) return;
    to.add(_snap());
    final b = from.removeLast();
    items
      ..clear()
      ..addAll(b.items);
    notes
      ..clear()
      ..addAll(b.notes);
    transition = b.transition;
    layout = b.layout;
    template = b.template;
    style = VideoStyle.of(b.template)..readJson(b.style);
    beatsPerShot = b.beats;
    final recolor = look != b.look;
    look = b.look;
    pick(null, tell: false);
    _lastKey = null;
    _beautySoon();
    _rebuild(follow: false);
    if (recolor) _prepare();
  }

  void undo() => _swap(_undo, _redo);
  void redo() => _swap(_redo, _undo);

  // ── Mẫu ──
  void applyTemplate(VideoTemplate t, {bool notify = true}) {
    if (notify) _remember();
    template = t;
    layout = t.layout;
    transition = t.transition;
    beatsPerShot = t.beatsPerShot;
    _beatsChosen = false;
    look = VideoLook(t.filter);
    style = VideoStyle.of(t);
    if (!_titleEdited) title = t.titleFor(date);
    if (notify) {
      t.place(items);
      for (final m in items) {
        m.enter = null;
      }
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

  void rename(String v) {
    name = v;
    _named = v.isNotEmpty;
    _changed();
  }

  Future<void> addMedia(List<String> paths, {int? at}) async {
    if (paths.isEmpty) return;
    final first = id == null;
    final pid = id ??= VideoProjects.newId();
    VideoProjects.opened(pid);
    preparing = true;
    notifyListeners();
    if (!first) _remember();
    var i = at ?? items.length, failed = 0;
    final added = <MediaItem>[];
    for (final p in paths) {
      if (items.length >= maxItems) {
        message = 'Mỗi video tối đa $maxItems cảnh.';
        break;
      }
      try {
        final kept = await VideoProjects.keep(pid, p);
        if (_closed) return;
        final m = MediaItem(kept, source: _source(kept));
        items.insert(math.min(i++, items.length), m);
        added.add(m);
      } catch (_) {
        failed++;
      }
    }
    if (failed > 0) message = 'Không chép được $failed tệp vào dự án. Kiểm tra bộ nhớ trống.';
    // Còn đúng bố cục của mẫu thì ảnh thêm vào cũng xếp theo mẫu.
    if (layout == template.layout) {
      template.place(added);
    } else if (layout != SceneLayout.full) {
      arrange(added, layout);
    }
    normalise(items);
    if (_closed) return;
    await _prepare();
  }

  void removeItem(MediaItem m) {
    _remember();
    final i = items.indexOf(m);
    if (i + 1 < items.length && !m.joined && items[i + 1].joined) {
      // Ảnh đứng đầu cảnh đi rồi thì ảnh kế lên thay.
      items[i + 1]
        ..joined = false
        ..layout = m.layout
        ..enter = m.enter
        ..enterSeconds = m.enterSeconds;
    }
    items.remove(m);
    normalise(items);
    pick(null, tell: false);
    _rebuild();
  }

  /// Đưa cảnh thứ [from] của timeline tới chỗ [to] (tính sau khi đã lấy ra).
  void move(int from, int to) {
    if (from == to) return;
    _remember();
    final all = [
      for (final s in scenesOf(items)) [for (final i in s) items[i]],
    ];
    final g = all.removeAt(from);
    all.insert(to, g);
    items
      ..clear()
      ..addAll(all.expand((x) => x));
    _rebuild();
  }

  void pick(MediaItem? m, {bool tell = true}) {
    picked = m;
    cut = null;
    note = null;
    if (tell) notifyListeners();
  }

  void pickCut(MediaItem? m) {
    pick(null, tell: false);
    cut = m;
    notifyListeners();
  }

  void pickNote(TextNote? n) {
    pick(null, tell: false);
    note = n;
    notifyListeners();
  }

  /// Đoạn đang hiện trên timeline của cảnh [i]. Kiểu ghép nhiều ảnh thì là cảnh chứa nó.
  Shot? shotOf(int i) {
    for (final s in timeline.shots) {
      if (s.items.contains(i)) return s;
    }
    return null;
  }

  /// Ảnh, clip đứng đầu cảnh có [m]: nơi giữ kiểu ghép, hiệu ứng, chuyển cảnh của cả cảnh.
  MediaItem leadOf(MediaItem m) => items[shotOf(items.indexOf(m))?.items.first ?? items.indexOf(m)];

  double secondsOf(MediaItem m) => m.length ?? math.min(shotOf(items.indexOf(m))?.length ?? 1, m.usable);

  bool canSplitAt(double t) {
    final s = timeline.shotAt(t);
    return s != null && s.items.length == 1 && items.length < maxItems && t - s.start >= minShotSeconds && s.end - t >= minShotSeconds;
  }

  /// Cắt cảnh tại thời điểm [t] của video. False khi quá sát mép cảnh.
  bool splitAt(double t) {
    final s = timeline.shotAt(t);
    if (s == null || s.items.length > 1 || items.length >= maxItems) return false;
    final at = t - s.start;
    if (at < minShotSeconds || s.length - at < minShotSeconds) return false;
    _remember();
    final a = items[s.items.first], mid = a.clipTime(at), end = a.start + s.length * a.rate;
    final b = a.copy()
      ..start = a.isVideo ? mid : 0
      ..length = s.length - at
      ..enter = VideoTransition.cut
      ..enterSeconds = null
      ..motion = a.motion.loop ? a.motion : ClipMotion.none
      ..caption = '';
    if (a.isVideo && a.curve != SpeedCurve.none) {
      // Đường cong bị cắt đôi: mỗi nửa giữ đúng đoạn hình của mình với tốc độ đều.
      a.speed = math.max(.1, (mid - a.start) / at);
      b.speed = math.max(.1, (end - mid) / (s.length - at));
      a.curve = b.curve = SpeedCurve.none;
    }
    a.length = at;
    items.insert(s.items.first + 1, b);
    pick(b, tell: false);
    _rebuild();
    return true;
  }

  void duplicate(MediaItem m) {
    if (items.length >= maxItems) return;
    _remember();
    final s = shotOf(items.indexOf(m))!;
    final b = m.copy()
      ..joined = false
      ..enter = null;
    items.insert(s.items.last + 1, b);
    normalise(items);
    pick(b, tell: false);
    _rebuild();
  }

  /// Chọn đoạn [from]..[to] (giây) của clip.
  void setRange(MediaItem m, double from, double to) {
    _remember(('trim', m));
    final total = m.source.total;
    m.start = from.clamp(0, math.max(0, total - minShotSeconds)).toDouble();
    m.length = ((to - m.start) / m.rate).clamp(minShotSeconds, math.max(minShotSeconds, m.usable)).toDouble();
    m.beats = null;
    _rebuild();
  }

  /// Độ dài cảnh theo phách nhạc. Null = app tự chọn.
  void setItemBeats(MediaItem m, int? n) {
    _remember();
    m
      ..beats = n
      ..length = null;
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

  /// Đổi tốc độ, giữ nguyên đoạn hình đang dùng.
  void setSpeed(MediaItem m, {double? speed, SpeedCurve? curve}) {
    if (!m.isVideo) return;
    _remember(('speed', m));
    final span = secondsOf(m) * m.rate;
    m.speed = speed ?? m.speed;
    m.curve = curve ?? m.curve;
    m.length = math.max(minShotSeconds, span / m.rate);
    m.beats = null;
    _rebuild();
  }

  // ── Kiểu ghép ──
  /// Ghép theo kiểu [l]: cả video, hoặc riêng cảnh có [scene] (thiếu ảnh thì gom luôn các ảnh liền sau).
  void setLayout(SceneLayout l, {MediaItem? scene}) {
    _remember();
    if (scene == null) {
      layout = l;
      arrange(items, l);
      picked = null;
      _rebuild();
      return;
    }
    final s = shotOf(items.indexOf(scene))!, from = s.items.first;
    if (l.most == 1) {
      for (final i in s.items) {
        items[i]
          ..joined = false
          ..layout = i == from ? l : SceneLayout.full;
      }
    } else {
      final n = math.min(items.length - from, l.most > 9 ? math.max(6, s.items.length) : l.most);
      // Ảnh còn lại của cảnh kế, nếu bị lấy mất ảnh đầu, tự thành một cảnh.
      if (from + n < items.length && items[from + n].joined) items[from + n].joined = false;
      for (var k = 0; k < n; k++) {
        items[from + k]
          ..joined = k > 0
          ..layout = l;
      }
    }
    normalise(items);
    pick(items[from], tell: false);
    _rebuild();
  }

  /// Tách cảnh ghép thành từng ảnh, clip riêng.
  void unjoin(MediaItem m) => setLayout(SceneLayout.full, scene: m);

  /// Đổi chỗ các ô trong cảnh ghép.
  void turnCells(MediaItem m) {
    final s = shotOf(items.indexOf(m))!, a = s.items.first, n = s.items.length;
    if (n < 2) return;
    _remember();
    final lead = items[a], next = items[a + 1];
    next
      ..joined = false
      ..layout = lead.layout
      ..enter = lead.enter
      ..enterSeconds = lead.enterSeconds
      ..effect = lead.effect
      ..motion = lead.motion;
    lead
      ..joined = true
      ..enter = null;
    items.removeAt(a);
    items.insert(a + n - 1, lead);
    pick(next, tell: false);
    _rebuild();
  }

  /// Tự ghép theo chiều ảnh và nhịp xem.
  void autoLayout() {
    _remember();
    autoArrange(items, aspect.ratio);
    layout = SceneLayout.full;
    normalise(items);
    pick(null, tell: false);
    _rebuild();
  }

  // ── Chuyển cảnh ──
  /// [into] là cảnh đứng sau chỗ cắt; null = cả video.
  void setTransition(VideoTransition t, {MediaItem? into}) {
    _remember(('enter', into));
    if (into == null) {
      transition = t;
      for (final m in items) {
        m
          ..enter = null
          ..enterSeconds = null;
      }
    } else {
      into
        ..enter = t
        ..enterSeconds = null;
    }
    _fetchSoon();
    _changed();
  }

  void setTransitionSeconds(MediaItem into, double v) {
    _remember(('enter', into));
    into.enterSeconds = v;
    _changed();
  }

  (VideoTransition, double) transitionInto(Shot s) => enterOf(timeline, items, transition, s);

  /// Tự chọn chuyển cảnh: hai cảnh giống nhau hoặc cắt từ một clip thì cắt thẳng, đoạn nhạc mạnh thì
  /// chuyển động mạnh, đoạn êm thì mềm, sáng tối chênh nhiều thì dùng ánh sáng. Không lặp kiểu liền nhau.
  Future<void> autoTransitions() async {
    final shots = timeline.shots;
    if (shots.length < 2) return;
    final looks = <(double, double, double)>[];
    for (final s in shots) {
      looks.add(await _tone(items[s.items.first].cover));
      if (_closed) return;
    }
    if (timeline.shots != shots) return;
    _remember();
    const hard = [VideoTransition.whip, VideoTransition.zoom, VideoTransition.shake, VideoTransition.spin, VideoTransition.whipUp, VideoTransition.pull, VideoTransition.glitch];
    const soft = [VideoTransition.fade, VideoTransition.blur, VideoTransition.bloom, VideoTransition.morph];
    const bright = [VideoTransition.flash, VideoTransition.burn];
    var h = 0, f = 0, b = 0, since = 2;
    for (var i = 1; i < shots.length; i++) {
      final a = items[shots[i - 1].items.last], m = items[shots[i].items.first];
      final (r, g, bl) = looks[i - 1];
      final (r2, g2, bl2) = looks[i];
      final gap = ((r - r2).abs() + (g - g2).abs() + (bl - bl2).abs()) / 3, light = ((r + g + bl) - (r2 + g2 + bl2)).abs() / 3;
      final song = music, energy = song == null ? .45 : [for (var k = -3; k < 4; k++) song.peakAt(math.max(0, shots[i].start + k * .1))].reduce(math.max);
      final quick = math.min(shots[i].length, shots[i - 1].length) < .7;
      VideoTransition pick = VideoTransition.cut;
      // Cắt thẳng vẫn là chính; cứ hai ba cảnh mới có một lần nhấn.
      if (a.source != m.source && !quick && gap > .05 && since >= (energy > .6 ? 1 : 2)) {
        pick = light > .28 ? bright[b++ % bright.length] : (energy > .55 ? hard[h++ % hard.length] : soft[f++ % soft.length]);
      }
      since = pick == VideoTransition.cut ? since + 1 : 0;
      m
        ..enter = pick
        ..enterSeconds = null;
    }
    _fetchSoon();
    _changed();
  }

  static Future<(double, double, double)> _tone(ui.Image? im) async {
    if (im == null) return (.5, .5, .5);
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawImageRect(im, ui.Offset.zero & ui.Size(im.width.toDouble(), im.height.toDouble()), const ui.Rect.fromLTWH(0, 0, 8, 8), ui.Paint()..filterQuality = ui.FilterQuality.medium);
    final pic = rec.endRecording(), small = await pic.toImage(8, 8);
    pic.dispose();
    final d = (await small.toByteData())!;
    small.dispose();
    final sum = [0.0, 0.0, 0.0];
    for (var i = 0; i < 64; i++) {
      for (var k = 0; k < 3; k++) {
        sum[k] += d.getUint8(i * 4 + k) / 255 / 64;
      }
    }
    return (sum[0], sum[1], sum[2]);
  }

  // ── Hiệu ứng, chuyển động (của cả cảnh) ──
  void setEffect(ClipEffect e, {MediaItem? scene}) => _onLeads(('fx', scene), scene, (m) => m.effect = e);
  void setEffectAmount(double v, {MediaItem? scene}) => _onLeads(('fx%', scene), scene, (m) => m.effectAmount = v);
  void setMotion(ClipMotion v, {MediaItem? scene}) => _onLeads(('move', scene), scene, (m) => m.motion = v);

  void _onLeads(Object key, MediaItem? scene, void Function(MediaItem m) f) {
    _remember(key);
    for (final m in scene == null ? items : [leadOf(scene)]) {
      f(m);
    }
    _changed();
  }

  // ── Chữ trên video ──
  TextNote addNote(NoteLook look, double at, {String? text}) {
    _remember();
    final s = timeline.shotAt(at), m = s == null ? null : items[s.items.first];
    final when = m?.shotAt?.add(Duration(milliseconds: ((at - s!.start) * 1000).round()));
    final room = math.max(.6, duration - at);
    final n = TextNote(text ?? look.sample, look, start: math.min(at, math.max(0, duration - .6)), length: math.min(3, room), at: when ?? DateTime(date.year, date.month, date.day, DateTime.now().hour, DateTime.now().minute))
      ..number = 1 + notes.where((x) => x.look == NoteLook.number).length;
    notes.add(n);
    pickNote(n);
    _changed();
    return n;
  }

  void editNote(TextNote n, void Function(TextNote n) f, {Object? key}) {
    _remember((key ?? 'note', n));
    f(n);
    n.start = n.start.clamp(0, math.max(0, duration - .3)).toDouble();
    n.length = math.max(.3, n.length);
    _changed();
  }

  void removeNote(TextNote n) {
    _remember();
    notes.remove(n);
    if (note == n) note = null;
    _changed();
  }

  void copyNote(TextNote n) {
    _remember();
    final b = n.copy()
      ..start = math.min(n.end, math.max(0, duration - .6))
      ..number = n.number + 1;
    notes.add(b);
    pickNote(b);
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

  void setLook(VideoLook v) {
    if (v == look) return;
    _remember();
    look = v;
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
      // Bản chép tạm của bộ chọn video có thể rất nặng: lấy xong tiếng thì bỏ.
      if ((Platform.isIOS || Platform.isAndroid) && (videoPath.contains('/tmp/') || videoPath.contains('/cache/'))) File(videoPath).delete().ignore();
      _dropMusicFile();
      // Lần đầu có nhạc: tiếng gốc của clip lùi xuống làm nền, người dùng kéo lên được.
      if (music == null && clipVolume == 1) clipVolume = .25;
      // Vào thẳng ô nhịp đầu nếu bài chỉ có một khoảng lặng ngắn ở đầu.
      if (m.whole.at(m.down) case final t when t > .15 && t < 4) m.offset = t;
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
    if (clipVolume < .3) clipVolume = 1;
    _rebuild();
  }

  void setMusicOffset(double v) {
    final m = music;
    if (m == null) return;
    m.offset = v.clamp(0, math.max(0, m.seconds - 1)).toDouble();
    // Nhạc luôn vào ở đầu ô nhịp, nên mọi chỗ cắt đều rơi đúng phách.
    if (beatSync && m.beats.length > m.bar) {
      final d = m.whole.nearestDown(m.offset);
      if (d >= 0 && d < m.seconds - 1 && m.offset > m.beats.first * .5) m.offset = d;
    }
    _rebuild();
  }

  void setMusicVolume(double v) {
    music?.volume = v;
    _changed();
  }

  void setClipVolume(double v) {
    clipVolume = v;
    _changed();
  }

  void setDuck(bool v) {
    duck = v;
    if (v && clipVolume < .6) clipVolume = 1;
    _changed();
  }

  // ── Tiếng ──
  /// Tiếng gốc của các clip đang dùng, đúng chỗ trên timeline.
  List<SoundClip> get sounds => [
        for (final s in timeline.shots)
          for (final (k, i) in s.items.indexed)
            if (items[i] case final m when m.isVideo && m.source.hasAudio && m.volume * clipVolume > .005)
              if (math.min(s.length - s.appear[k], secondsOf(m)) case final len when len > .1)
                SoundClip(m.path, m.start, len * m.rate, s.start + s.appear[k], len, m.volume * clipVolume, clean: m.clean, curve: m.curve),
      ];

  bool get hasSound => music != null || sounds.isNotEmpty;

  /// Tệp tiếng đã trộn (clip và nhạc) cho bản xem trước. Null khi chỉ có nhạc nền, hoặc đang trộn.
  String? mix;
  String _mixKey = '';
  Timer? _mixTimer;
  int _mixGen = 0;

  void _mixSoon() {
    if (preparing || _opening) return;
    final clips = sounds, m = music;
    final key = clips.isEmpty ? '' : [for (final c in clips) c.key, m?.path, m?.offset, m?.volume, duck, duration.toStringAsFixed(3)].join(';');
    if (key == _mixKey) return;
    _mixKey = key;
    _mixGen++;
    _mixTimer?.cancel();
    // Tiếng cũ không còn khớp hình nữa: bỏ ngay, trong lúc trộn lại thì chỉ nghe nhạc nền.
    if (mix != null) _setMix(null, tell: false);
    if (key.isEmpty) return;
    _mixTimer = Timer(const Duration(milliseconds: 500), () async {
      final gen = _mixGen;
      final out = '${(await videoTempDir()).path}/whale_mix_${DateTime.now().microsecondsSinceEpoch}.m4a';
      try {
        await mixSound(clips, m, duration: duration, out: out, duck: duck);
      } catch (_) {}
      if (_closed || gen != _mixGen || !File(out).existsSync()) return File(out).delete().ignore();
      _setMix(out);
    });
  }

  void _setMix(String? path, {bool tell = true}) {
    final old = mix;
    mix = path;
    // Trình phát có thể còn mở tệp cũ: để nó nhả ra đã rồi mới xóa.
    if (old != null) Timer(const Duration(seconds: 4), () => File(old).delete().ignore());
    if (tell) notifyListeners();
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

  /// [key]: ghi lại để hoàn tác được; kéo liên tục cùng một khóa chỉ ghi một lần.
  void editStyle(void Function(VideoStyle s) f, {Object? key}) {
    if (key != null) _remember(key);
    f(style);
    _changed();
  }

  void setStagger(bool v) {
    style.stagger = v;
    _rebuild();
  }

  /// Về lại mặc định của mẫu đang dùng (giữ ảnh, nhạc và chữ đã gõ).
  void resetStyle() {
    _remember();
    style = VideoStyle.of(template);
    beatsPerShot = template.beatsPerShot;
    _beatsChosen = false;
    _rebuild();
  }

  Timeline _build() => buildTimeline(items, effectiveBeats, grid, stagger: style.stagger);

  /// [follow]: chữ đi theo cảnh đang chứa nó khi cảnh dời chỗ.
  void _rebuild({bool follow = true}) {
    final old = timeline, was = _placed;
    normalise(items);
    timeline = _build();
    if (follow && notes.isNotEmpty) {
      final now = _starts();
      for (final n in notes) {
        final s = old.shotAt(n.start);
        final m = s == null || s.index >= was.length ? null : was[s.index];
        if (m == null || now[m] == null) continue;
        n.start = math.max(0, n.start + now[m]! - s!.start);
      }
    }
    for (final n in notes) {
      if (n.start > duration - .3) n.start = math.max(0, duration - math.min(n.length, duration));
    }
    _placed = [for (final s in timeline.shots) items[s.items.first]];
    _fetchSoon();
    _changed();
  }

  List<MediaItem> _placed = const [];
  Map<MediaItem, double> _starts() => {for (final s in timeline.shots) items[s.items.first]: s.start};

  void _changed() {
    if (_closed) return;
    _saveSoon();
    _mixSoon();
    notifyListeners();
  }

  // ── Chuẩn bị hình ──
  /// Đọc ảnh, clip theo bộ lọc hiện tại, rồi tách khung cho các đoạn đang dùng.
  Future<void> _prepare() async {
    final gen = ++_gen;
    preparing = true;
    notifyListeners();
    final bad = <MediaSource>{};
    // Cảnh đang xem làm trước để thấy ngay, các cảnh khác theo sau.
    final here = timeline.shotAt(_eye);
    final order = {if (here != null) for (final i in here.items) if (i < items.length) items[i].source, for (final m in items) m.source};
    for (final s in order) {
      try {
        await s.prepare(look);
      } catch (_) {
        if (!s.ready) bad.add(s);
      }
      if (gen != _gen || _closed) return;
      timeline = _build();
    _placed = [for (final s in timeline.shots) items[s.items.first]];
      notifyListeners();
    }
    final before = items.length;
    items.removeWhere((m) => bad.contains(m.source));
    normalise(items);
    if (items.length < before) message = 'Bỏ qua ${before - items.length} tệp không đọc được.';
    preparing = false;
    timeline = _build();
    _placed = [for (final s in timeline.shots) items[s.items.first]];
    _changed();
    _beautySoon();
    await _fetch(gen);
  }

  Timer? _fetchTimer;
  void _fetchSoon() {
    _fetchTimer?.cancel();
    _fetchTimer = Timer(const Duration(milliseconds: 250), () {
      if (!preparing && !_closed) _fetch(++_gen);
    });
  }

  /// Chỗ đang xem trên dòng thời gian. Hình chỉ tách quanh đây chứ không tách cả dự án: đỡ nóng máy, đỡ tốn chỗ.
  double _eye = 0;
  static const _ahead = 12.0, _most = 20;
  void lookAt(double t) {
    if ((t - _eye).abs() < 1.5) return;
    _eye = t;
    if (!preparing && !_closed && !exporting) _fetch(++_gen);
  }

  /// Các khúc hình cần có, gần chỗ đang xem đứng trước. Tới cuối video thì lấy tiếp ở đầu cho lúc phát lặp lại.
  List<(FrameStore, int)> _wanted() {
    final out = <(FrameStore, int)>{};
    void from(double a, double b) {
      for (final s in timeline.shots) {
        if (s.end <= a || s.start >= b) continue;
        for (var k = 0; k < s.items.length; k++) {
          final m = items[s.items[k]];
          final fs = m.source.frames;
          if (!m.isVideo || fs == null) continue;
          double at(double t) => m.clipTime(t - s.start - s.appear[k], slack: .5);
          final last = FrameStore.chunkOf(at(math.min(b, s.end) + .5));
          for (var c = FrameStore.chunkOf(at(math.max(a, s.start) - .5)); c <= last && out.length < _most; c++) {
            out.add((fs, c));
          }
        }
      }
    }

    final d = timeline.duration, end = _eye + _ahead;
    from(_eye - .5, end);
    if (end > d) from(0, math.min(_eye, end - d));
    return out.toList();
  }

  Future<void> _fetch(int gen) async {
    bool stop() => gen != _gen || _closed;
    final want = _wanted();
    for (var i = 0; i < want.length;) {
      if (stop()) return;
      final (fs, c) = want[i];
      var n = 1;
      while (i + n < want.length && want[i + n] == (fs, c + n)) {
        n++;
      }
      try {
        await fs.ensure(c * 2.0, (c + n) * 2.0, stop: stop);
      } catch (_) {}
      _onFrame();
      i += n;
    }
    for (final s in {for (final m in items) m.source}) {
      if (stop()) return;
      await s.loadThumbs(stop: stop);
    }
    if (!stop()) await _slim();
  }

  // ── Thu gọn clip nặng ──
  /// Màn chỉnh đang phát hoặc đang xuất: để dành máy cho việc đó.
  bool playing = false, exporting = false;
  bool _slimming = false;
  final _heavy = <String>{};

  /// Clip 4K chép vào dự án nặng gấp nhiều lần thứ video xuất ra cần: lúc rảnh thì đổi sang bản 1080p.
  Future<void> _slim() async {
    if (_slimming || slimCodec == null || id == null) return;
    final home = await VideoProjects.folder(id!);
    _slimming = true;
    try {
      for (final s in {for (final m in items) if (m.isVideo && m.ready) m.source}) {
        final info = s.info, was = s.path;
        if (_closed || playing || exporting || _beauty.finding || _beauty.auto || info == null || !VideoProjects.relative(home, was).startsWith('media/') || was == music?.path || !_heavy.add(was)) continue;
        final to = await slimClip(was, info).catchError((_) => null);
        if (to == null) continue;
        // Trong lúc nén, người dùng đã đóng dự án, đang xuất, hoặc bỏ clip này: thôi, lần sau làm lại.
        if (_closed || exporting || _beauty.finding || _beauty.auto || !items.any((m) => m.source == s)) {
          File(to).delete().ignore();
          _heavy.remove(was);
          continue;
        }
        _sources.remove(was);
        _sources[to] = s..moveTo(to);
        await save();
        File(was).delete().ignore();
      }
    } finally {
      _slimming = false;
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
    if (daily case final d?) return 'Daily ${dmy(d)}';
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
    // LUT riêng đi theo dự án: xóa khỏi "Của tôi" thì video vẫn giữ màu.
    final own = look.own, lutFile = own == null ? null : _lutFiles[own] ??= 'lut_${VideoProjects.newId()}.bin';
    final json = <String, dynamic>{
      'version': 2,
      'name': name,
      'named': _named,
      if (daily case final d?) 'daily': dayKey(d),
      'edited': DateTime.now().millisecondsSinceEpoch,
      'seconds': duration,
      'template': template.id,
      'layout': layout.name,
      'transition': transition.name,
      'beats': beatsPerShot,
      'beatsChosen': _beatsChosen,
      'filter': look.filter,
      'lookAmount': look.amount,
      if (own != null) 'lut': {'name': look.name, 'file': lutFile},
      'aspect': aspect.name,
      'title': title,
      'titleEdited': _titleEdited,
      'notes': [for (final n in notes) if (!n.blank) n.toJson()],
      'clipVolume': clipVolume,
      'duck': duck,
      'showDate': showDate,
      'date': date.millisecondsSinceEpoch,
      'beatSync': beatSync,
      'style': style.toJson(),
      if (song != null) 'music': {'path': song.path, ...song.toJson()},
      'items': list,
    };
    final cover = _cover(), tracks = _beautyFiles();
    try {
      final dir = await VideoProjects.folder(pid);
      if (tracks.isNotEmpty) json['tracks'] = {for (final e in tracks.entries) VideoProjects.relative(dir, e.key.path): e.value};
      for (final m in [...list, if (json['music'] case final Map<String, dynamic> x) x]) {
        m['path'] = VideoProjects.relative(dir, m['path'] as String);
      }
      await VideoProjects.write(pid, json, cover: cover, lut: own == null ? null : (lutFile!, own));
      // Kết quả dò ghi sau cùng: có mất cũng chỉ phải dò lại.
      for (final e in tracks.entries) {
        await e.key.beauty.remember(File('${dir.path}/${e.value}'));
      }
    } catch (e) {
      if (!_closed) {
        message = 'Chưa lưu được dự án. Kiểm tra bộ nhớ trống.';
        notifyListeners();
      }
    }
  }

  Future<Uint8List?>? _cover() {
    if (_closed || timeline.shots.isEmpty || !items[timeline.shots.first.items.first].ready) return null;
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
  /// [at]: cảnh vừa quay, để màn chỉnh đưa vạch phát tới.
  Future<void> open(String projectId, {int? at}) async {
    id = projectId;
    VideoProjects.opened(projectId);
    _opening = true;
    preparing = true;
    try {
      final m = await VideoProjects.read(projectId);
      final dir = await VideoProjects.folder(projectId);
      if (_closed) return;
      name = m['name'] as String? ?? '';
      _named = m['named'] as bool? ?? false;
      daily = DateTime.tryParse(m['daily'] as String? ?? '');
      applyTemplate(templateById(m['template'] as String? ?? ''), notify: false);
      final fresh = (m['version'] as int? ?? 1) >= 2;
      layout = m['layout'] == 'single' ? SceneLayout.full : SceneLayout.values.asNameMap()[m['layout']] ?? layout;
      transition = VideoTransition.values.asNameMap()[m['transition']] ?? transition;
      beatsPerShot = m['beats'] as int? ?? beatsPerShot;
      _beatsChosen = m['beatsChosen'] as bool? ?? false;
      look = VideoLook((m['filter'] as int? ?? look.filter).clamp(0, filters.length - 1), amount: (m['lookAmount'] as num?)?.toDouble().clamp(0.0, 1.0) ?? 1);
      String? lutFile;
      if (m['lut'] case final Map<String, dynamic> x) {
        final f = File('${dir.path}/${lutFile = x['file'] as String?}'), name = x['name'] as String? ?? 'LUT';
        final own = f.existsSync() ? CubeLut.unpack(await f.readAsBytes(), title: name) : null;
        if (own != null) {
          _lutFiles[own] = lutFile!;
          look = VideoLook(0, own: own, name: name, amount: look.amount);
        }
      }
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
      // Dự án cũ có nhạc thì chưa từng có tiếng gốc: giữ nguyên như người dùng đã nghe.
      clipVolume = (m['clipVolume'] as num?)?.toDouble() ?? (music == null ? 1 : 0);
      duck = m['duck'] as bool? ?? false;
      notes.addAll([for (final x in m['notes'] as List? ?? const []) TextNote.fromJson(x as Map<String, dynamic>)]);
      final used = <String>{}, tracks = (m['tracks'] as Map? ?? const {}).cast<String, String>();
      final list = m['items'] as List? ?? const [];
      for (var i = 0; i < list.length; i++) {
        final x = list[i] as Map<String, dynamic>;
        used.add(x['path'] as String);
        final p = VideoProjects.absolute(dir, x['path'] as String);
        if (File(p).existsSync()) {
          final src = _source(p);
          items.add(MediaItem(p, source: src)..readJson(x));
          if (tracks[x['path']] case final f? when !_beauty.files.containsKey(src)) {
            _beauty.files[src] = f;
            await src.beauty.remember(File('${dir.path}/$f'));
          }
        } else {
          _missing.add((i, x));
        }
      }
      if (!fresh) arrange(items, layout);
      normalise(items);
      VideoProjects.clean(dir, used, music: music?.path, lut: lutFile, tracks: tracks.values.toSet());
      if (_missing.isNotEmpty) message = 'Không thấy ${_missing.length} tệp gốc (đã chuyển chỗ hoặc xóa). Dự án vẫn giữ chỗ của chúng.';
    } catch (_) {
      message = 'Không mở được dự án này.';
    }
    _opening = false;
    if (at != null && at < items.length) arrived = items[at];
    if (_closed) return;
    await _prepare();
  }

  @override
  void dispose() {
    final pid = id;
    final last = _opening ? Future<void>.value() : save();
    if (pid != null) last.whenComplete(() => VideoProjects.closed(pid)).ignore();
    _closed = true;
    _gen++;
    _saveTimer?.cancel();
    _fetchTimer?.cancel();
    _mixTimer?.cancel();
    _beauty.timer?.cancel();
    beautyTick.dispose();
    if (mix case final p?) File(p).delete().ignore();
    for (final s in _sources.values) {
      s.dispose();
    }
    repaint.dispose();
    super.dispose();
  }
}

class _Snap {
  _Snap(this.items, this.notes, this.transition, this.layout, this.template, this.style, this.beats, this.look);
  final List<MediaItem> items;
  final List<TextNote> notes;
  final VideoTransition transition;
  final SceneLayout layout;
  final VideoTemplate template;
  final Map<String, dynamic> style;
  final int beats;
  final VideoLook look;
}
