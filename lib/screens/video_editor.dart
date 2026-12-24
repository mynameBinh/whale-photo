import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../state/theme_controller.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import '../video/composer.dart';
import '../video/exporter.dart';
import '../video/media.dart';
import '../video/music.dart' show BeatGrid;
import '../video/notes.dart';
import '../video/templates.dart';
import '../video/video_state.dart';
import '../widgets/common.dart';
import '../widgets/video_beauty_panel.dart';
import '../widgets/video_panels.dart';
import '../widgets/video_timeline.dart';
import '../widgets/ic.dart';

/// Chọn ảnh và clip từ máy (thư viện ảnh trên điện thoại, hộp chọn tệp trên máy tính).
Future<List<String>> pickVideoMedia() async {
  if (Platform.isIOS || Platform.isAndroid) {
    final xs = await ImagePicker().pickMultipleMedia(imageQuality: 100, requestFullMetadata: false);
    return [for (final x in xs) x.path];
  }
  final r = await FilePicker.platform.pickFiles(
    allowMultiple: true,
    type: FileType.custom,
    allowedExtensions: ['jpg', 'jpeg', 'png', 'webp', 'heic', ...videoExtensions],
    allowCompression: false,
  );
  return [for (final f in r?.files ?? <PlatformFile>[]) if (f.path != null) f.path!];
}

/// Chọn một video để lấy nhạc. Trả về (đường dẫn, tên hiển thị).
Future<(String, String)?> pickMusicVideo() async {
  if (Platform.isIOS || Platform.isAndroid) {
    final x = await ImagePicker().pickVideo(source: ImageSource.gallery);
    // Tên tệp trong thư viện điện thoại là mã vô nghĩa, không đem ra hiện.
    return x == null ? null : (x.path, 'Nhạc từ video');
  }
  final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: [...videoExtensions]);
  final f = r?.files.single;
  return f?.path == null ? null : (f!.path!, f.name.replaceFirst(RegExp(r'\.[^.]+$'), ''));
}

/// Tạo dự án mới từ ảnh, clip người dùng chọn.
Future<void> newVideoProject(BuildContext context) async {
  final paths = await pickVideoMedia();
  if (paths.isEmpty || !context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => VideoEditorScreen(paths: paths)));
}

/// Mở lại dự án đang làm.
Future<void> openVideoProject(BuildContext context, String id) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => VideoEditorScreen(projectId: id)));

class VideoEditorScreen extends StatelessWidget {
  const VideoEditorScreen({super.key, this.paths = const [], this.projectId, this.at, this.templateId = 'cut'});
  final List<String> paths;

  final String? projectId;

  /// Mở ra ngay ở cảnh này (cảnh vừa quay).
  final int? at;
  final String templateId;

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider(
        create: (_) {
          final s = VideoState(templateId: templateId);
          if (projectId != null) {
            s.open(projectId!, at: at);
          } else {
            s.addMedia(paths);
          }
          return s;
        },
        child: const _VideoEditor(),
      );
}

/// Bảng công cụ mở đè lên timeline. Nhóm đầu cho cả video, nhóm sau cho thứ đang chọn.
enum _Tool {
  none,
  layout,
  color,
  aspect,
  template,
  beauty,
  music,
  look,
  ink,
  anim,
  speed,
  sound,
  frame,
  effect,
  motion;

  bool get forNote => const {look, ink, anim}.contains(this);
  bool get forClip => const {speed, sound, frame, effect, motion}.contains(this);
}

class _VideoEditor extends StatefulWidget {
  const _VideoEditor();
  @override
  State<_VideoEditor> createState() => _VideoEditorState();
}

/// Đồng hồ của bản xem trước. Video chỉ có 30 hình mỗi giây, nên lúc phát [frame] chỉ đổi 30 lần mỗi giây:
/// màn 120 Hz không phải vẽ lại cùng một hình bốn lần.
class PlayClock extends ValueNotifier<double> {
  PlayClock() : super(0);
  final frame = ValueNotifier<double>(0);
  bool running = false;

  @override
  set value(double v) {
    super.value = v;
    frame.value = running ? (v * videoFps + 1e-6).floor() / videoFps : v;
  }

  @override
  void dispose() {
    frame.dispose();
    super.dispose();
  }
}

class _VideoEditorState extends State<_VideoEditor> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _player = AudioPlayer();
  final _time = PlayClock();
  final _playingNow = ValueNotifier<bool>(false);
  late final AppLifecycleListener _life;
  Duration _base = Duration.zero;
  double _from = 0;
  _Tool _tool = _Tool.none;
  NoteLook _look = NoteLook.subtitle;
  String? _soundKey, _mixSeen;

  /// Đang phát thử một đoạn: dừng ở đây rồi quay về chỗ cũ.
  double? _until, _back;

  bool get _playing => _playingNow.value;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    _player.setReleaseMode(ReleaseMode.stop);
    final s = _s;
    _time.frame.addListener(() => s.lookAt(_time.value));
    ensureComposerResources().then((_) {
      if (mounted) s.repaint.value++;
    });
    // Rời app (có cuộc gọi, vuốt ra ngoài): dừng phát và ghi dự án ngay.
    _life = AppLifecycleListener(onHide: () {
      _pause();
      s.save();
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    _player.dispose();
    _life.dispose();
    _time.dispose();
    _playingNow.dispose();
    super.dispose();
  }

  VideoState get _s => context.read<VideoState>();

  // ── Phát ──
  void _tick(Duration d) {
    final dur = _s.duration;
    if (dur <= 0) return;
    var t = _from + (d - _base).inMicroseconds / 1e6;
    if (_until case final u? when t >= u) {
      final back = _back;
      _pause();
      if (back != null) _time.value = back.clamp(0, math.max(0, dur - .001)).toDouble();
      return;
    }
    if (t >= dur) {
      _from = 0;
      _base = d;
      t = 0;
      _startAudio(0);
    } else if (_s.mix == null) {
      if (_s.music case final m? when (t / m.span).floor() != (_time.value / m.span).floor()) {
        // Nhạc ngắn hơn video: lặp lại từ chỗ bắt đầu.
        _startAudio(t);
      }
    }
    // Dòng thời gian trượt 60 lần mỗi giây là đủ mượt.
    if ((t - _time.value).abs() > 1 / 70) _time.value = t;
  }

  /// Bản trộn sẵn (tiếng clip và nhạc) nếu có, không thì chỉ nhạc nền.
  Future<void> _startAudio(double at) async {
    if (!_playing) return;
    final m = _s.music, mix = _s.mix;
    _mixSeen = mix;
    try {
      final path = mix ?? m?.path;
      if (path == null) {
        await _player.stop();
        return;
      }
      if (_soundKey != path) {
        _soundKey = path;
        await _player.setSource(DeviceFileSource(path));
      }
      await _player.setVolume(mix != null ? 1 : m!.volume);
      await _player.seek(Duration(milliseconds: ((mix != null ? at : m!.offset + at % m.span) * 1000).round()));
      if (_playing) await _player.resume();
    } catch (_) {
      _soundKey = null;
    }
  }

  void _run(double from) {
    _from = from;
    _time.running = _s.playing = true;
    _time.value = from;
    _base = Duration.zero;
    if (_ticker.isActive) _ticker.stop();
    _playingNow.value = true;
    _ticker.start();
    _startAudio(from);
  }

  void _play() {
    if (_s.duration <= 0) return;
    _until = _back = null;
    _run(_time.value >= _s.duration - .05 ? 0 : _time.value);
  }

  /// Phát thử đoạn vừa chỉnh rồi đứng lại chỗ cũ.
  void _tryOut(double from, double to) {
    if (_s.duration <= 0 || to <= from) return;
    if (!_playing || _back == null) _back = _time.value;
    _until = math.min(to, _s.duration - .02);
    _run(from);
  }

  void _pause() {
    _until = _back = null;
    if (!_playing) return;
    _playingNow.value = _time.running = _s.playing = false;
    _time.value = _time.value;
    if (_ticker.isActive) _ticker.stop();
    _player.pause();
  }

  void _toggle() => _playing ? _pause() : _play();

  void _seek(double t) {
    if (_playing) {
      _until = _back = null;
      _run(t);
    } else {
      _time.value = t;
    }
  }

  /// Gọi khi đổi nhạc, mẫu: phát từ đầu cho người dùng nghe, xem ngay.
  void _restart() {
    _time.value = 0;
    _play();
  }

  // ── Thao tác ──
  void _openTool(_Tool t) {
    HapticFeedback.selectionClick();
    _pause();
    if (_s.cut != null) _s.pickCut(null);
    // Làm đẹp cho một cảnh thì phải nhìn thấy cảnh đó.
    if (_s.picked case final m? when t == _Tool.beauty) {
      final x = _s.shotOf(_s.items.indexOf(m));
      if (x != null && (_time.value < x.start || _time.value >= x.end)) _seek(x.start + math.min(.4, x.length / 2));
    }
    setState(() => _tool = t);
  }

  void _closeTool() => setState(() => _tool = _Tool.none);

  Future<void> _add() async {
    _pause();
    final s = _s, m = s.picked;
    final p = await pickVideoMedia();
    if (p.isEmpty) return;
    // Thêm ngay sau cảnh đang chọn, không chọn gì thì thêm vào cuối.
    final shot = m == null ? null : s.shotOf(s.items.indexOf(m));
    await s.addMedia(p, at: shot == null ? null : shot.items.last + 1);
  }

  void _split() {
    _pause();
    if (_s.splitAt(_time.value)) HapticFeedback.mediumImpact();
  }

  /// Thêm chữ ở vạch phát: vào gõ luôn, kiểu chọn ngay trong lúc gõ.
  Future<void> _addNote() async {
    _pause();
    final s = _s;
    if (s.duration <= 0) return;
    final n = s.addNote(_look, _time.value);
    if (await _typeNote(n, fresh: true)) {
      _look = n.look;
    } else if (mounted) {
      s.removeNote(n);
    }
  }

  Future<void> _chooseMusic() async {
    _pause();
    final s = _s, v = await pickMusicVideo();
    if (v == null) return;
    final before = s.music;
    await s.musicFrom(v.$1, v.$2);
    if (mounted && s.music != before) _restart();
  }

  Future<bool> _typeNote(TextNote n, {bool fresh = false}) async {
    _pause();
    final s = _s, was = n.copy();
    final at = n.showsAt(_time.value) ? _time.value : n.start;
    _time.value = at;
    final ok = await Navigator.of(context).push<bool>(PageRouteBuilder(
          pageBuilder: (_, __, ___) => Theme(data: buildSereneTheme(dark: true, preset: context.read<ThemeController>().preset), child: NoteEntry(state: s, note: n, time: at, fresh: fresh)),
          transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
          transitionDuration: const Duration(milliseconds: 180),
        )) ??
        false;
    if (!ok && !fresh && mounted) {
      s.editNote(n, (x) => x
        ..text = was.text
        ..look = was.look);
    }
    if (ok && mounted && n.blank) s.removeNote(n);
    return ok;
  }

  Future<void> _export() async {
    final s = _s;
    if (s.items.isEmpty || s.preparing) {
      showSereneMessage(context, s.preparing ? 'Đợi chuẩn bị xong ảnh và clip đã.' : 'Thêm ảnh hoặc clip trước.');
      return;
    }
    _pause();
    final opt = await showModalBottomSheet<int>(context: context, showDragHandle: true, builder: (_) => const _ExportSheet());
    if (opt == null || !mounted) return;
    final w = opt == 720 ? (s.aspect.width * 2 / 3).round() ~/ 2 * 2 : s.aspect.width;
    final h = opt == 720 ? (s.aspect.height * 2 / 3).round() ~/ 2 * 2 : s.aspect.height;
    final progress = ValueNotifier<double>(0);
    var cancelled = false;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ProgressDialog(progress: progress, onCancel: () => cancelled = true),
    );
    String? out;
    Object? error;
    s.exporting = true;
    try {
      // Dò nốt mặt, dáng của những đoạn chưa xem tới rồi mới vẽ.
      var lead = 0.0;
      await s.readyBeauty(onProgress: (p) => progress.value = lead = p * .3, stop: () => cancelled);
      if (cancelled) throw ExportCancelled();
      out = await exportVideo(
        composerFor: (f) => s.composer(frames: f.isEmpty ? null : f),
        duration: s.duration,
        width: w,
        height: h,
        music: s.music,
        sounds: s.sounds,
        duck: s.duck,
        onProgress: (p) => progress.value = lead + p * (1 - lead),
        isCancelled: () => cancelled,
      );
    } catch (e) {
      error = e;
    }
    s.exporting = false;
    s.resumeBeauty();
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    if (error is ExportCancelled) return;
    if (error != null || out == null) {
      showSereneMessage(context, 'Chưa xuất được video: $error');
      return;
    }
    HapticFeedback.mediumImpact();
    final shared = await showModalBottomSheet<bool>(context: context, showDragHandle: true, builder: (_) => _DoneSheet(path: out!));
    // Bản tạm xong việc thì xóa. App kia có thể còn đang đọc tệp vừa chia sẻ nên khi đó để lại, lần mở app sau sẽ dọn.
    if (shared != true) File(out).parent.delete(recursive: true).ignore();
  }

  Future<void> _rename() async {
    _pause();
    final s = _s;
    final v = await askName(context, 'Đặt tên', s.named ? s.name : '');
    if (v != null && mounted) s.rename(v);
  }

  void _fullScreen() => Navigator.of(context).push(PageRouteBuilder<void>(
        pageBuilder: (_, __, ___) => _FullScreen(state: _s, time: _time, playing: _playingNow, onToggle: _toggle, onSeek: _seek),
        transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
        transitionDuration: const Duration(milliseconds: 180),
      ));

  /// Cảnh đang nói tới: cảnh chọn trên timeline, không thì cảnh ở vạch phát.
  Shot? _scene(VideoState s) {
    if (s.timeline.shots.isEmpty) return null;
    if (s.picked case final m?) return s.shotOf(s.items.indexOf(m)) ?? s.timeline.shots.first;
    return s.timeline.shotAt(_back ?? _time.value) ?? s.timeline.shots.last;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    final tk = context.tk;
    // Cắt ngắn làm vạch phát nằm ngoài video: kéo về cuối.
    if (_time.value > s.duration && s.duration > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _time.value = math.max(0, _time.value.clamp(0, s.duration - .001));
      });
    }
    if (_playing && s.mix != _mixSeen) {
      _mixSeen = s.mix;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startAudio(_time.value);
      });
    }
    if (s.arrived case final m? when !s.preparing) {
      s.arrived = null;
      final at = s.shotOf(s.items.indexOf(m))?.start;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && at != null) _seek(at);
      });
    }
    final msg = s.message;
    if (msg != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showSereneMessage(context, msg);
        s.message = null;
      });
    }
    // Thứ đang chỉnh không còn được chọn thì bảng của nó cũng đóng.
    if (_tool.forNote && s.note == null || _tool.forClip && s.picked == null) _tool = _Tool.none;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final preview = _Preview(
      state: s,
      time: _time,
      playing: _playingNow,
      onToggle: _toggle,
      onPause: _pause,
      onType: _typeNote,
      onFull: _fullScreen,
      beauty: _tool == _Tool.beauty && s.cut == null ? _beautyOf(s) : null,
    );
    final Widget timeline = s.items.isEmpty
        ? SizedBox(
            height: timelineHeight,
            child: Center(
              child: s.preparing
                  ? const CircularProgressIndicator()
                  : FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(200, 48)),
                      onPressed: _add,
                      icon: const Icon(Ic.plus),
                      label: const Text('Thêm ảnh, clip'),
                    ),
            ),
          )
        : SizedBox(height: timelineHeight, child: VideoTimeline(state: s, time: _time, onSeek: _seek, onPause: _pause, onAdd: _add, onMusic: () => _openTool(_Tool.music), onText: _addNote));
    final bar = _Bar(state: s, time: _time, tool: _tool, onTool: _openTool, onSplit: _split, onType: _typeNote, wide: wide);
    final tool = _toolPanel(s);
    final card = BoxDecoration(
      color: tk.panel,
      borderRadius: BorderRadius.vertical(top: const Radius.circular(kRadius), bottom: wide ? const Radius.circular(kRadius) : Radius.zero),
      boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 18, offset: Offset(0, -3))],
    );

    return PopScope(
      // Đang mở bảng công cụ thì nút quay lại của máy đóng bảng trước.
      canPop: tool == null,
      onPopInvokedWithResult: (done, _) {
        if (done) return;
        if (s.cut != null) s.pickCut(null);
        _closeTool();
      },
      child: Scaffold(
        backgroundColor: tk.bg,
        // Bảng bên dưới tự kéo màu xuống sát mép máy.
        body: SafeArea(
          bottom: wide,
          child: Column(children: [
            SizedBox(
              height: 54,
              child: Row(children: [
                IconButton(tooltip: 'Quay lại', onPressed: () => Navigator.of(context).pop(), icon: const Icon(Ic.caretLeft, size: 20)),
                Expanded(
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
                    Semantics(
                      button: true,
                      hint: 'Đổi tên',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _rename,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Flexible(child: Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: serifTitle(context, size: 16))),
                          const SizedBox(width: 5),
                          Icon(Ic.pencilSimple, size: 14, color: tk.muted),
                        ]),
                      ),
                    ),
                    Text(
                      s.preparing ? 'Đang chuẩn bị ảnh, clip…' : '${s.timeline.shots.length} cảnh · ${_fmt(s.duration)} · tự lưu',
                      style: TextStyle(fontSize: 11.5, color: tk.muted),
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(72, 40), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700, fontSize: 14)),
                    onPressed: _export,
                    child: const Text('Xuất'),
                  ),
                ),
              ]),
            ),
            if (wide) ...[
              Expanded(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: preview),
                  Container(
                    width: 420,
                    margin: const EdgeInsets.fromLTRB(0, 4, 12, 10),
                    decoration: card,
                    clipBehavior: Clip.antiAlias,
                    child: Material(type: MaterialType.transparency, child: Column(children: [bar, Expanded(child: tool ?? _resting(s))])),
                  ),
                ]),
              ),
              Container(height: timelineHeight + 16, padding: const EdgeInsets.only(top: 8), decoration: card, child: Material(type: MaterialType.transparency, child: timeline)),
            ] else ...[
              Expanded(child: preview),
              Container(
                height: _panelHeight + bottomGap(context),
                decoration: card,
                clipBehavior: Clip.antiAlias,
                child: Material(
                  type: MaterialType.transparency,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOutCubic,
                    transitionBuilder: (child, a) => FadeTransition(opacity: a, child: SlideTransition(position: Tween(begin: const Offset(0, .06), end: Offset.zero).animate(a), child: child)),
                    child: tool != null
                        ? KeyedSubtree(key: ValueKey('tool${s.cut != null ? 'cut' : _tool.name}'), child: tool)
                        : Column(key: const ValueKey('timeline'), children: [const SizedBox(height: 8), timeline, const Spacer(), bar]),
                  ),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  /// Ảnh, clip mà bảng Làm đẹp đang chỉnh: thứ đang chọn, không thì cái đầu tiên của cảnh ở vạch phát.
  MediaItem? _beautyOf(VideoState s) => s.picked ?? switch (_scene(s)) { final x? => s.items[x.items.first], _ => null };

  static const _panelHeight = timelineHeight + 80;

  Widget? _toolPanel(VideoState s) {
    if (s.cut != null) return TransitionPanel(state: s, onClose: () => s.pickCut(null), onPlay: _tryOut);
    final m = s.picked, scene = _scene(s);
    void playScene() {
      final x = m == null ? null : s.shotOf(s.items.indexOf(m));
      if (x != null) _tryOut(x.start, x.end);
    }

    return switch (_tool) {
      _Tool.none => null,
      _Tool.layout => LayoutPanel(state: s, scene: scene, onClose: _closeTool, onPlay: _tryOut),
      _Tool.color => LutPanel(state: s, scene: scene, onClose: _closeTool),
      _Tool.aspect => AspectPanel(state: s, onClose: _closeTool),
      _Tool.template => _TemplateTab(onRestart: _restart, onClose: _closeTool),
      _Tool.beauty => BeautyPanelVideo(state: s, item: _beautyOf(s), onClose: _closeTool, wide: MediaQuery.sizeOf(context).width >= 900),
      _Tool.music => MusicPanel(state: s, onChoose: _chooseMusic, onRestart: _restart, onPause: _pause, onClose: _closeTool),
      _Tool.look || _Tool.ink || _Tool.anim => s.note == null ? null : _notePanel(s, _tool.index - _Tool.look.index, _closeTool),
      _ when m == null => null,
      _Tool.speed => SpeedPanel(state: s, item: s.leadOf(m), onClose: _closeTool, onPlay: playScene),
      _Tool.sound => ClipSoundPanel(state: s, item: m, onClose: _closeTool),
      _Tool.frame => FramePanel(state: s, item: m, onClose: _closeTool, onSeek: (t) => _time.value = t),
      _Tool.effect || _Tool.motion => EffectPanel(key: ValueKey(_tool), state: s, scene: scene, motion: _tool == _Tool.motion, onClose: _closeTool, onPlay: _tryOut),
    };
  }

  Widget _notePanel(VideoState s, int page, VoidCallback? onClose) => NotePanel(key: ValueKey((s.note, page)), state: s, note: s.note!, page: page, onClose: onClose);

  /// Máy tính: cột phải lúc chưa mở công cụ nào vẫn có việc để làm với thứ đang chọn.
  Widget _resting(VideoState s) {
    if (s.note != null) return _notePanel(s, 0, null);
    if (s.picked != null) return EffectPanel(state: s, scene: _scene(s), motion: false, onClose: null, onPlay: _tryOut);
    return LayoutPanel(state: s, scene: _scene(s), onClose: null, onPlay: _tryOut);
  }
}

/// Thanh công cụ duy nhất của màn chỉnh video, đổi theo thứ đang chọn: cả video, một cảnh, hay một dòng chữ.
class _Bar extends StatelessWidget {
  const _Bar({required this.state, required this.time, required this.tool, required this.onTool, required this.onSplit, required this.onType, required this.wide});
  final VideoState state;
  final PlayClock time;
  final _Tool tool;
  final ValueChanged<_Tool> onTool;
  final VoidCallback onSplit;
  final Future<bool> Function(TextNote n) onType;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final s = state, tk = context.tk, m = s.picked, n = s.note;
    Widget open(IconData icon, String label, _Tool t) => _Act(icon, label, s.items.isEmpty ? null : () => onTool(t), on: wide && tool == t);
    final split = ValueListenableBuilder(valueListenable: time, builder: (context, t, _) => _Act(Ic.scissors, 'Tách', s.canSplitAt(t) ? onSplit : null));
    final List<Widget> tools;
    VoidCallback? remove;
    if (n != null) {
      tools = [
        _Act(Ic.keyboard, 'Sửa chữ', () => onType(n)),
        open(Ic.textAa, 'Kiểu', _Tool.look),
        open(Ic.palette, 'Màu', _Tool.ink),
        open(Ic.personSimpleRun, 'Chuyển động', _Tool.anim),
        _Act(Ic.copySimple, 'Nhân đôi', () => s.copyNote(n)),
      ];
      remove = () => s.removeNote(n);
    } else if (m != null) {
      tools = [
        split,
        if (m.isVideo) open(Ic.gauge, 'Tốc độ', _Tool.speed),
        open(Ic.lipstick, 'Làm đẹp', _Tool.beauty),
        open(Ic.magicWand, 'Hiệu ứng', _Tool.effect),
        open(Ic.personSimpleRun, 'Chuyển động', _Tool.motion),
        open(Ic.crop, 'Chỉnh', _Tool.frame),
        if (m.isVideo) open(Ic.speakerHigh, 'Tiếng', _Tool.sound),
        open(Ic.layout, 'Ghép', _Tool.layout),
        _Act(Ic.copySimple, 'Nhân đôi', () => s.duplicate(m)),
      ];
      remove = () => s.removeItem(m);
    } else {
      tools = [
        split,
        open(Ic.layout, 'Kiểu ghép', _Tool.layout),
        open(Ic.cube, 'LUT', _Tool.color),
        open(Ic.lipstick, 'Làm đẹp', _Tool.beauty),
        open(Ic.frameCorners, 'Tỉ lệ', _Tool.aspect),
        open(Ic.cardsThree, 'Mẫu', _Tool.template),
      ];
    }
    final chosen = remove != null;
    return Padding(
      padding: EdgeInsets.fromLTRB(10, wide ? 10 : 0, 10, wide ? 0 : 8 + bottomGap(context)),
      child: Container(
        height: 58,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 170),
          transitionBuilder: (child, a) => FadeTransition(opacity: a, child: SlideTransition(position: Tween(begin: const Offset(0, .25), end: Offset.zero).animate(a), child: child)),
          child: Row(key: ValueKey(n != null ? 2 : (m != null ? 1 : 0)), children: [
            if (chosen)
              Tooltip(
                message: 'Bỏ chọn',
                child: InkWell(
                  onTap: () => s.pick(null),
                  child: Container(width: 38, height: 58, color: tk.accent, child: Icon(Ic.caretDown, color: tk.onAccent)),
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: box.maxWidth),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: tools),
                  ),
                ),
              ),
            ),
            if (chosen) ...[
              Container(width: 1, height: 30, color: tk.border),
              IconButton(
                tooltip: 'Xóa',
                onPressed: () {
                  HapticFeedback.mediumImpact();
                  remove!();
                },
                icon: Icon(Ic.trash, color: tk.danger, size: 22),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

String _fmt(double s) {
  final v = s.round();
  return '${v ~/ 60}:${(v % 60).toString().padLeft(2, '0')}';
}

// ───────────────────────── Hình xem trước ─────────────────────────

class _Preview extends StatefulWidget {
  const _Preview({required this.state, required this.time, required this.playing, required this.onToggle, required this.onPause, required this.onType, required this.onFull, this.beauty});
  final VideoState state;
  final PlayClock time;
  final ValueNotifier<bool> playing;
  final VoidCallback onToggle, onPause, onFull;

  /// Đang mở bảng Làm đẹp cho ảnh, clip này: hiện vòng chọn người trên hình.
  final MediaItem? beauty;
  final Future<bool> Function(TextNote n) onType;

  @override
  State<_Preview> createState() => _PreviewState();
}

/// Tay nắm quanh dòng chữ đang chọn: xóa, gõ lại, kéo để phóng và xoay, kéo để đổi bề ngang.
enum NoteGrip {
  remove(Ic.x),
  edit(Ic.pencilSimple),
  turn(Ic.arrowsOutSimple),
  wide(Ic.arrowsHorizontal);

  const NoteGrip(this.icon);
  final IconData icon;
}

/// Nửa bề rộng, nửa bề cao của khung chọn quanh chữ. Chữ nhỏ thì khung vẫn đủ to để bốn góc không chồng nhau.
Offset _halfBox(TextNote n, Size frame) {
  final b = noteSize(n, frame);
  return Offset(math.max(34, b.width / 2 + 10), math.max(24, b.height / 2 + 8));
}

/// Chỗ khung hình nằm trong vùng xem trước.
Rect previewFrame(Size area, double ratio) {
  final room = Rect.fromLTRB(16, 2, math.max(17, area.width - 16), math.max(3, area.height - 4));
  return Alignment.center.inscribe(applyBoxFit(BoxFit.contain, Size(ratio, 1), room.size).destination, room);
}

Offset _spin(Offset p, double a) => Offset(math.cos(a) * p.dx - math.sin(a) * p.dy, math.sin(a) * p.dx + math.cos(a) * p.dy);

/// Chỗ các tay nắm trên vùng [area], khung hình nằm ở [frame]. Chữ to tràn ra ngoài thì tay nắm dừng ở mép cho còn với tới.
Map<NoteGrip, Offset> noteGrips(TextNote n, Rect frame, Size area) {
  final h = _halfBox(n, frame.size), c = frame.topLeft + Offset(n.x * frame.width, n.y * frame.height);
  Offset at(double x, double y) {
    final p = c + _spin(Offset(h.dx * x, h.dy * y), n.angle);
    return Offset(p.dx.clamp(16, area.width - 16), p.dy.clamp(16, area.height - 16));
  }

  return {NoteGrip.remove: at(-1, -1), NoteGrip.edit: at(1, -1), NoteGrip.turn: at(1, 1), if (h.dy >= 30 || h.dx > 60) NoteGrip.wide: at(-1, 0)};
}

class _PreviewState extends State<_Preview> {
  Rect _frame = Rect.zero;
  Size _area = Size.zero;
  TextNote? _held;
  MediaItem? _framing;
  NoteGrip? _grip;
  Offset _from = Offset.zero, _down = Offset.zero;
  double _x = 0, _y = 0, _scale = 1, _angle = 0;
  bool _snapX = false, _snapY = false, _snapA = false;
  final _spots = <DrawnSpot>[];

  VideoState get s => widget.state;

  Offset _in(Offset p) => p - _frame.topLeft;

  TextNote? _noteAt(Offset p) {
    // Dòng đang chọn được ưu tiên khi hai dòng đè nhau.
    for (final n in [if (s.note case final n?) n, ...s.notes.reversed]) {
      if (n.showsAt(widget.time.value) && hitsNote(n, _frame.size, _in(p))) return n;
    }
    return null;
  }

  NoteGrip? _gripAt(Offset p) {
    final n = s.note;
    if (n == null || widget.playing.value || !n.showsAt(widget.time.value)) return null;
    NoteGrip? best;
    var d = 24.0;
    for (final e in noteGrips(n, _frame, _area).entries) {
      final gap = (e.value - p).distance;
      if (gap < d) {
        d = gap;
        best = e.key;
      }
    }
    return best;
  }

  void _tap(TapUpDetails d) {
    final p = d.localPosition;
    switch (_gripAt(p)) {
      case NoteGrip.remove:
        HapticFeedback.mediumImpact();
        return s.removeNote(s.note!);
      case NoteGrip.edit:
        widget.onType(s.note!);
        return;
      default:
    }
    if (widget.beauty case final m? when !widget.playing.value) {
      if (!tapPeople(s, m, _spots, _in(p))) widget.onToggle();
      return;
    }
    final n = widget.playing.value ? null : _noteAt(p);
    if (n == null) {
      if ((s.note != null || s.picked != null) && !widget.playing.value) return s.pick(null);
      return widget.onToggle();
    }
    // Chạm lần nữa vào chữ đang chọn thì gõ lại.
    if (s.note == n) {
      widget.onType(n);
    } else {
      HapticFeedback.selectionClick();
      s.pickNote(n);
    }
  }

  void _start(ScaleStartDetails d) {
    _from = d.pointerCount > 1 ? d.localFocalPoint : _down;
    _held = _framing = null;
    _grip = null;
    if (widget.playing.value) return;
    final grip = d.pointerCount > 1 ? null : _gripAt(_down);
    final n = grip != null ? s.note : (d.pointerCount > 1 && s.note != null ? s.note : _noteAt(_from));
    if (n != null) {
      if (s.note != n) s.pickNote(n);
      _held = n;
      _grip = grip == NoteGrip.turn || grip == NoteGrip.wide ? grip : null;
      _x = n.x;
      _y = n.y;
      _scale = n.scale;
      _angle = n.angle;
      return;
    }
    // Đang chọn một cảnh: kéo, chụm là chỉnh khung của chính nó.
    if (s.picked case final m?) {
      _framing = m;
      _x = m.focusX;
      _y = m.focusY;
      _scale = m.zoom;
    }
  }

  void _update(ScaleUpdateDetails d) {
    final by = d.localFocalPoint - _from, size = _frame.size;
    if (_framing case final m?) {
      s.editItem(m, (x) => x
        ..zoom = (_scale * d.scale).clamp(1.0, 4.0)
        ..focusX = (_x - by.dx / size.width * 2.4 / x.zoom * (x.flip ? -1 : 1)).clamp(-1.0, 1.0)
        ..focusY = (_y - by.dy / size.height * 2.4 / x.zoom).clamp(-1.0, 1.0));
      return;
    }
    final n = _held;
    if (n == null) return;
    final c = _frame.topLeft + Offset(_x * size.width, _y * size.height);
    if (_grip == NoteGrip.wide) {
      final half = -_spin(d.localFocalPoint - c, -n.angle).dx - 10;
      s.editNote(n, (n) => n.wide = (half * 2 / (n.scale * size.width)).clamp(.15, 1.6), key: 'wide');
      return;
    }
    var k = d.scale, turn = d.rotation;
    if (_grip == NoteGrip.turn) {
      final a = _from - c, b = d.localFocalPoint - c;
      k = b.distance / math.max(12, a.distance);
      turn = b.direction - a.direction;
    }
    var angle = math.atan2(math.sin(_angle + turn), math.cos(_angle + turn));
    // Hít vào các góc vuông, và vào giữa khung; rung nhẹ để biết.
    final right = (angle / (math.pi / 2)).round() * math.pi / 2, sa = (angle - right).abs() < .06;
    if (sa) angle = right;
    var x = _x, y = _y, sx = false, sy = false;
    if (_grip == null) {
      x += by.dx / size.width;
      y += by.dy / size.height;
      sx = (x - .5).abs() * size.width < 6;
      sy = (y - .5).abs() * size.height < 6;
      if (sx) x = .5;
      if (sy) y = .5;
    }
    if (sx && !_snapX || sy && !_snapY || sa && !_snapA && turn != 0) HapticFeedback.selectionClick();
    _snapA = sa;
    if (sx != _snapX || sy != _snapY) {
      setState(() {
        _snapX = sx;
        _snapY = sy;
      });
    }
    s.editNote(n, (n) => n
      ..x = x.clamp(0, 1)
      ..y = y.clamp(0, 1)
      ..scale = (_scale * k).clamp(.15, 8.0)
      ..angle = angle, key: 'place');
  }

  void _end(ScaleEndDetails d) {
    _held = _framing = null;
    _grip = null;
    if (_snapX || _snapY) {
      setState(() => _snapX = _snapY = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final small = TextStyle(fontSize: 12, color: tk.muted, fontFeatures: const [FontFeature.tabularFigures()]);
    return Column(children: [
      Expanded(
        child: LayoutBuilder(builder: (context, box) {
          _area = box.biggest;
          _frame = previewFrame(_area, s.aspect.ratio);
          return Listener(
            key: const ValueKey('hinh'),
            onPointerDown: (e) => _down = e.localPosition,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: _tap,
              onScaleStart: _start,
              onScaleUpdate: _update,
              onScaleEnd: _end,
              child: ValueListenableBuilder(
                valueListenable: widget.playing,
                builder: (context, on, _) => Stack(children: [
                  Positioned.fromRect(
                    rect: _frame,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(kRadius),
                      child: Stack(fit: StackFit.expand, children: [
                        RepaintBoundary(child: CustomPaint(painter: ComposerPainter(s.composer(pixelRatio: MediaQuery.devicePixelRatioOf(context), focus: on ? null : s.note, spots: widget.beauty == null ? null : _spots), widget.time, s.repaint, playing: on))),
                        if (widget.beauty case final m? when !on) IgnorePointer(child: CustomPaint(painter: PeopleRingPainter(s, m, _spots, tk.accent, Listenable.merge([widget.time.frame, s.repaint, s.beautyTick])))),
                        if (s.preparing && s.items.every((m) => !m.ready))
                          Container(color: const Color(0x66000000), alignment: Alignment.center, child: const CircularProgressIndicator(color: Colors.white)),
                      ]),
                    ),
                  ),
                  if (!on) Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _GuidePainter(s.note, s.picked != null, _frame, widget.time, tk, _snapX, _snapY)))),
                ]),
              ),
            ),
          );
        }),
      ),
      SizedBox(
        height: 46,
        child: Row(children: [
          const SizedBox(width: 16),
          Expanded(
            child: ValueListenableBuilder(
              valueListenable: widget.time,
              builder: (context, t, _) => Text.rich(
                TextSpan(children: [
                  TextSpan(text: fmtTenth(t), style: TextStyle(color: tk.text, fontWeight: FontWeight.w700)),
                  TextSpan(text: '  ${_fmt(s.duration)}'),
                ]),
                maxLines: 1,
                style: small,
              ),
            ),
          ),
          ValueListenableBuilder(
            valueListenable: widget.playing,
            builder: (context, on, _) => IconButton(tooltip: on ? 'Dừng' : 'Phát', onPressed: s.items.isEmpty ? null : widget.onToggle, icon: Icon(on ? Ic.pauseFill : Ic.playFill, size: 34, color: tk.text)),
          ),
          Expanded(
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              IconButton(visualDensity: VisualDensity.compact, tooltip: 'Hoàn tác', onPressed: s.canUndo ? s.undo : null, icon: const Icon(Ic.arrowUUpLeft, size: 21)),
              IconButton(visualDensity: VisualDensity.compact, tooltip: 'Làm lại', onPressed: s.canRedo ? s.redo : null, icon: const Icon(Ic.arrowUUpRight, size: 21)),
              IconButton(visualDensity: VisualDensity.compact, tooltip: 'Xem toàn màn hình', onPressed: s.items.isEmpty ? null : widget.onFull, icon: const Icon(Ic.cornersOut, size: 24)),
            ]),
          ),
          const SizedBox(width: 6),
        ]),
      ),
    ]);
  }
}

class ComposerPainter extends CustomPainter {
  ComposerPainter(this.composer, this.time, Listenable repaint, {required this.playing}) : super(repaint: Listenable.merge([time.frame, repaint]));
  final VideoComposer composer;
  final PlayClock time;
  final bool playing;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    composer.spots?.clear();
    // Đang dừng ở đầu: cho xem giữa cảnh đầu (đã hiện đủ hình và chữ) thay vì khung đen lúc mở màn.
    final t = time.frame.value;
    composer.paint(canvas, size, !playing && t == 0 && composer.focus == null ? composer.posterTime : t);
  }

  @override
  bool shouldRepaint(ComposerPainter old) => old.composer != composer || old.playing != playing;
}

/// Khung và tay nắm quanh dòng chữ đang chọn, viền của cảnh đang chọn, hai đường giữa khi hít.
class _GuidePainter extends CustomPainter {
  _GuidePainter(this.note, this.clip, this.frame, this.time, this.tk, this.x, this.y) : super(repaint: time);
  final TextNote? note;
  final bool clip;
  final Rect frame;
  final PlayClock time;
  final SereneTokens tk;
  final bool x, y;

  @override
  void paint(Canvas c, Size size) {
    // Chữ to tràn khung thì khung chọn cũng không lấn sang hàng nút phát.
    c.clipRect(Offset.zero & size);
    final line = Paint()
      ..color = tk.accent
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    if (x) c.drawLine(frame.topCenter, frame.bottomCenter, line);
    if (y) c.drawLine(frame.centerLeft, frame.centerRight, line);
    if (clip) c.drawRRect(RRect.fromRectAndRadius(frame.inflate(1), const Radius.circular(kRadius)), line..strokeWidth = 2);
    final n = note;
    if (n == null || !n.showsAt(time.value)) return;
    final half = _halfBox(n, frame.size);
    c.save();
    c.translate(frame.left + n.x * frame.width, frame.top + n.y * frame.height);
    c.rotate(n.angle);
    final box = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: half.dx * 2, height: half.dy * 2), const Radius.circular(5));
    // Viền trắng có bóng tối: thấy rõ trên cả nền sáng lẫn nền tối.
    c.drawRRect(box, Paint()
      ..color = const Color(0x66000000)
      ..strokeWidth = 3.2
      ..style = PaintingStyle.stroke);
    c.drawRRect(box, Paint()
      ..color = Colors.white
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke);
    c.restore();
    for (final e in noteGrips(n, frame, size).entries) {
      final wide = e.key == NoteGrip.wide, r = wide ? 11.0 : 12.5;
      c.drawCircle(e.value.translate(0, 1), r + 1, Paint()
        ..color = const Color(0x66000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5));
      c.drawCircle(e.value, r, Paint()..color = e.key == NoteGrip.turn ? tk.accent : Colors.white);
      final ink = e.key == NoteGrip.turn ? tk.onAccent : const Color(0xFF17181A);
      if (wide) {
        // Mũi tên hai đầu theo chiều ngang của chữ.
        final p = Paint()
          ..color = ink
          ..strokeWidth = 1.7
          ..strokeCap = StrokeCap.round;
        for (final k in const [-1.0, 1.0]) {
          final tip = e.value + _spin(Offset(6 * k, 0), n.angle);
          c.drawLine(e.value, tip, p);
          c.drawLine(tip, tip + _spin(Offset(-3 * k, -3), n.angle), p);
          c.drawLine(tip, tip + _spin(Offset(-3 * k, 3), n.angle), p);
        }
        continue;
      }
      final icon = e.key.icon;
      final tp = TextPainter(text: TextSpan(text: String.fromCharCode(icon.codePoint), style: TextStyle(fontFamily: icon.fontFamily, fontSize: 15, color: ink)), textDirection: TextDirection.ltr)..layout();
      c.save();
      c.translate(e.value.dx, e.value.dy);
      // Mũi tên phóng chéo theo hướng từ tâm chữ ra góc này.
      if (e.key == NoteGrip.turn) c.rotate(n.angle + math.pi / 2);
      tp.paint(c, Offset(-tp.width / 2, -tp.height / 2));
      c.restore();
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(_GuidePainter old) => true;
}

/// Xem toàn màn hình, chạm để phát hoặc dừng.
class _FullScreen extends StatelessWidget {
  const _FullScreen({required this.state, required this.time, required this.playing, required this.onToggle, required this.onSeek});
  final VideoState state;
  final PlayClock time;
  final ValueNotifier<bool> playing;
  final VoidCallback onToggle;
  final ValueChanged<double> onSeek;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Stack(children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onToggle,
                child: Center(
                  child: AspectRatio(
                    aspectRatio: state.aspect.ratio,
                    child: ValueListenableBuilder(
                      valueListenable: playing,
                      builder: (context, on, _) => CustomPaint(painter: ComposerPainter(state.composer(pixelRatio: MediaQuery.devicePixelRatioOf(context)), time, state.repaint, playing: on)),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(top: 4, right: 4, child: IconButton.filled(style: IconButton.styleFrom(backgroundColor: const Color(0x66000000), foregroundColor: Colors.white), tooltip: 'Đóng', onPressed: () => Navigator.pop(context), icon: const Icon(Ic.x))),
            Positioned(
              left: 12,
              right: 12,
              bottom: 4,
              child: ValueListenableBuilder(
                valueListenable: time,
                builder: (context, t, _) => Slider(value: t.clamp(0, math.max(.01, state.duration)), max: math.max(.01, state.duration), activeColor: Colors.white, inactiveColor: const Color(0x55FFFFFF), thumbColor: Colors.white, onChanged: onSeek),
              ),
            ),
          ]),
        ),
      );
}

/// Nút trên thanh công cụ timeline.
class _Act extends StatelessWidget {
  const _Act(this.icon, this.label, this.onTap, {this.on = false});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final color = onTap == null ? tk.muted.withValues(alpha: .4) : (on ? tk.accent : tk.text);
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: InkWell(
        borderRadius: BorderRadius.circular(kRadius),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minWidth: 50),
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(height: 3),
            Text(label, maxLines: 1, style: TextStyle(fontSize: 10.5, height: 1.1, fontWeight: FontWeight.w500, color: color)),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────── Mẫu ─────────────────────────

class _TemplateTab extends StatefulWidget {
  const _TemplateTab({required this.onRestart, required this.onClose});
  final VoidCallback onRestart, onClose;

  @override
  State<_TemplateTab> createState() => _TemplateTabState();
}

class _TemplateTabState extends State<_TemplateTab> {
  late TemplateGroup _group = context.read<VideoState>().template.group;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    // Thẻ mẫu chạy bằng chính ảnh, clip đang có.
    final values = [for (final t in videoTemplates) if (t.group == _group) t];
    final shows = {for (final t in values) t: _sample(s, t)};
    return ToolPanel(
      title: 'Mẫu',
      onClose: widget.onClose,
      actions: [
        OutlinedButton(
          style: OutlinedButton.styleFrom(foregroundColor: context.tk.text, minimumSize: const Size(0, 34), padding: const EdgeInsets.symmetric(horizontal: 12), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            showDragHandle: true,
            builder: (_) => ChangeNotifierProvider.value(value: s, child: const _StyleSheet()),
          ),
          child: const Text('Chỉnh mẫu', style: TextStyle(fontSize: 12.5)),
        ),
      ],
      child: ListView(padding: EdgeInsets.only(top: 2, bottom: 8 + bottomGap(context)), children: [
        GroupTabs<TemplateGroup>(values: TemplateGroup.values, selected: _group, label: (g) => g.label, onPick: (g) => setState(() => _group = g)),
        const SizedBox(height: 4),
        LiveStrip<VideoTemplate>(
          key: ValueKey(_group),
          values: values,
          selected: s.template,
          label: (t) => t.name,
          size: const Size(82, 138),
          repaint: s.repaint,
          paint: (c, size, t, sec) {
            final x = shows[t];
            if (x != null) x.paint(c, size, sec % math.max(.1, x.timeline.duration - .02));
          },
          onTap: (t) {
            s.applyTemplate(t);
            widget.onRestart();
          },
        ),
      ]),
    );
  }

  static VideoComposer? _sample(VideoState s, VideoTemplate t) {
    if (s.items.isEmpty) return null;
    final n = t.mix.isEmpty ? math.min(math.max(4, t.layout.most), 9) : math.min(12, t.mix.take(4).fold(0, (n, l) => n + l.most));
    final items = [for (var k = 0; k < n; k++) MediaItem('', source: s.items[k % s.items.length].source)];
    t.place(items);
    return VideoComposer(
      template: t,
      transition: t.transition,
      timeline: buildTimeline(items, t.beatsPerShot, BeatGrid.even(.5)),
      items: items,
      title: t.titleFor(s.date),
      date: s.date,
      style: VideoStyle.of(t),
      showDate: true,
      frames: {
        for (final (k, m) in items.indexed) if (m.cover case final im?) k: im,
      },
      pixelRatio: 2,
    );
  }
}

/// Chỉnh nội dung của mẫu: tiêu đề, ngày, thành phần, mức độ.
class _StyleSheet extends StatefulWidget {
  const _StyleSheet();
  @override
  State<_StyleSheet> createState() => _StyleSheetState();
}

class _StyleSheetState extends State<_StyleSheet> {
  late final _c = TextEditingController(text: context.read<VideoState>().title);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>(), st = s.style, tk = context.tk, o = s.template.overlay;
    Widget sw(String title, bool v, void Function(bool) f, {String? sub}) => SwitchListTile.adaptive(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          subtitle: sub == null ? null : Text(sub, style: TextStyle(fontSize: 12, color: tk.muted)),
          value: v,
          activeThumbColor: tk.onAccent,
          activeTrackColor: tk.accent,
          onChanged: f,
        );
    Widget slider(String title, double v, void Function(double) f, {double min = 0, double max = 1}) => Row(children: [
          SizedBox(width: 104, child: Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600))),
          Expanded(child: Slider(value: v, min: min, max: max, onChanged: (x) => s.editStyle((_) => f(x)))),
        ]);
    Widget group(String title, List<Widget> children) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tk.muted)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: children),
          ]),
        );
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .62),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
            Row(children: [
              Expanded(child: Text('Mẫu ${s.template.name}', style: serifTitle(context, size: 18))),
              TextButton(onPressed: s.resetStyle, child: const Text('Về mặc định')),
            ]),
            const SizedBox(height: 8),
            TextField(
              controller: _c,
              maxLength: 40,
              decoration: InputDecoration(
                labelText: 'Tiêu đề của mẫu',
                hintText: 'vd. một ngày ở Đà Lạt',
                filled: true,
                fillColor: tk.sunk,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide.none),
              ),
              onChanged: s.setTitle,
            ),
            sw('Hiện tiêu đề', st.showTitle, (v) => s.editStyle((x) => x.showTitle = v)),
            sw('Hiện ngày', s.showDate, s.setShowDate, sub: vnDate(s.date)),
            const SizedBox(height: 6),
            group('Phông chữ', [
              PickChip(label: 'Theo mẫu', selected: st.font == null, onTap: () => s.editStyle((x) => x.font = null)),
              for (var i = 0; i < videoFonts.length; i++) PickChip(label: videoFonts[i].label, selected: st.font == i, onTap: () => s.editStyle((x) => x.font = i)),
            ]),
            group('Màu chữ', [
              PickChip(label: 'Theo mẫu', selected: st.titleColor == null, onTap: () => s.editStyle((x) => x.titleColor = null)),
              for (final c in videoInkColors) ColorDot(color: c, selected: st.titleColor == c, onTap: () => s.editStyle((x) => x.titleColor = c)),
            ]),
            group('Vị trí tiêu đề', [
              for (final p in TitlePos.values) PickChip(label: p.label, selected: st.titlePos == p, onTap: () => s.editStyle((x) => x.titlePos = p)),
            ]),
            slider('Cỡ chữ', st.titleScale, (v) => st.titleScale = v, min: .5, max: 1.8),
            if (o == VideoOverlay.vlog) sw('REC và giờ', st.showRec, (v) => s.editStyle((x) => x.showRec = v)),
            if (o == VideoOverlay.film) sw('Viền phim', st.showFrame, (v) => s.editStyle((x) => x.showFrame = v)),
            if (o == VideoOverlay.film || o == VideoOverlay.stamp) sw('Dấu ngày màu cam', st.showStamp, (v) => s.editStyle((x) => x.showStamp = v)),
            if (o == VideoOverlay.soft) sw('Viền trắng', st.showFrame, (v) => s.editStyle((x) => x.showFrame = v)),
            sw('Chớp sáng theo phách mạnh', st.flash, (v) => s.editStyle((x) => x.flash = v)),
            sw('Nhún theo phách', st.punch, (v) => s.editStyle((x) => x.punch = v)),
            slider('Trôi nhẹ', st.kenBurns, (v) => st.kenBurns = v),
            if (const {VideoOverlay.film, VideoOverlay.stamp, VideoOverlay.script}.contains(o)) slider('Hạt film', st.grain, (v) => st.grain = v),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(context: context, initialDate: s.date, firstDate: DateTime(2000), lastDate: DateTime(2100));
                  if (d != null) s.setDate(d);
                },
                icon: const Icon(Ic.calendarDots, size: 18),
                label: const Text('Đổi ngày'),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────── Xuất ─────────────────────────

class _ExportSheet extends StatelessWidget {
  const _ExportSheet();

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    Widget opt(int v, String title, IconData icon) => ListTile(
          leading: Container(width: 42, height: 42, decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)), child: Icon(icon, color: tk.accent)),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          onTap: () => Navigator.pop(context, v),
        );
    return SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('Xuất video', style: serifTitle(context, size: 18)),
        const SizedBox(height: 8),
        opt(1080, 'Full HD 1080p', Ic.highDefinition),
        opt(720, 'HD 720p', Ic.gauge),
        const SizedBox(height: 12),
      ]),
    );
  }
}

class _ProgressDialog extends StatelessWidget {
  const _ProgressDialog({required this.progress, required this.onCancel});
  final ValueNotifier<double> progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Đang xuất video'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (context, p, _) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(value: p, minHeight: 8, color: tk.accent, backgroundColor: tk.track)),
            const SizedBox(height: 10),
            Text(p >= .9 ? 'Đang ghép nhạc…' : '${(p * 100).round()}%  ·  giữ app mở cho tới khi xong', style: TextStyle(color: tk.muted, fontSize: 12.5)),
          ]),
        ),
        actions: [TextButton(onPressed: onCancel, child: const Text('Hủy'))],
      ),
    );
  }
}

class _DoneSheet extends StatefulWidget {
  const _DoneSheet({required this.path});
  final String path;
  @override
  State<_DoneSheet> createState() => _DoneSheetState();
}

class _DoneSheetState extends State<_DoneSheet> {
  bool _saved = false, _shared = false;
  String? _savedTo;

  Future<void> _save() async {
    try {
      if (Platform.isWindows) {
        final home = Platform.environment['USERPROFILE'] ?? '';
        final dir = Directory('$home\\Videos\\Whale Photo');
        await dir.create(recursive: true);
        final dst = '${dir.path}\\${widget.path.split(RegExp(r'[\\/]')).last}';
        await File(widget.path).copy(dst);
        setState(() {
          _saved = true;
          _savedTo = dst;
        });
        return;
      }
      await Gal.putVideo(widget.path, album: 'Whale Photo');
      setState(() => _saved = true);
    } catch (e) {
      if (mounted) showSereneMessage(context, 'Chưa lưu được: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return PopScope<bool>(
      canPop: !_shared,
      onPopInvokedWithResult: (done, _) {
        if (!done) Navigator.pop(context, true);
      },
      child: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Icon(Ic.checkCircleFill, color: tk.accent, size: 44),
          const SizedBox(height: 8),
          Text('Video đã xong', textAlign: TextAlign.center, style: serifTitle(context, size: 19)),
          const SizedBox(height: 4),
          Text(
            _saved ? (_savedTo != null ? 'Đã lưu: $_savedTo' : 'Đã lưu vào album Whale Photo.') : 'Lưu vào máy hoặc gửi đi.',
            textAlign: TextAlign.center,
            style: TextStyle(color: tk.muted, fontSize: 12.5),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size.fromHeight(50), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius))),
            onPressed: _saved ? null : _save,
            icon: Icon(_saved ? Ic.check : Ic.downloadSimple),
            label: Text(_saved ? 'Đã lưu' : (Platform.isWindows ? 'Lưu vào thư mục Video' : 'Lưu vào Ảnh')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius))),
            onPressed: () async {
              if (Platform.isWindows && _savedTo != null) {
                await Process.run('explorer', ['/select,', _savedTo!]);
                return;
              }
              final box = context.findRenderObject() as RenderBox?;
              setState(() => _shared = true);
              await SharePlus.instance.share(ShareParams(
                files: [XFile(widget.path, mimeType: 'video/mp4')],
                sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
              ));
            },
            icon: Icon(Platform.isWindows && _savedTo != null ? Ic.folderOpen : Ic.export),
            label: Text(Platform.isWindows && _savedTo != null ? 'Mở thư mục' : 'Chia sẻ'),
          ),
        ]),
      ),
    ),
    );
  }
}
