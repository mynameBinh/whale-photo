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
import '../video/scenes.dart';
import '../video/templates.dart';
import '../video/video_state.dart';
import '../widgets/common.dart';
import '../widgets/video_panels.dart';
import '../widgets/video_timeline.dart';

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

/// Một đoạn vừa quay trong app: tệp và lúc bấm quay.
typedef Recorded = ({String path, DateTime at});

class VideoEditorScreen extends StatelessWidget {
  const VideoEditorScreen({super.key, this.paths = const [], this.recorded = const [], this.projectId, this.templateId = 'cut'});
  final List<String> paths;

  /// Các đoạn vừa quay: vào timeline nguyên độ dài, giữ giờ quay để điền vào chữ daily.
  final List<Recorded> recorded;
  final String? projectId;
  final String templateId;

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider(
        create: (_) {
          final s = VideoState(templateId: templateId);
          if (projectId != null) {
            s.open(projectId!);
          } else if (recorded.isNotEmpty) {
            s.addMedia([for (final r in recorded) r.path], whole: true, own: true, shotAt: [for (final r in recorded) r.at]);
          } else {
            s.addMedia(paths);
          }
          return s;
        },
        child: _VideoEditor(fresh: recorded.isNotEmpty),
      );
}

/// Bảng công cụ mở đè lên phần dưới, cho cảnh hoặc chữ đang chọn.
enum _Tool { none, speed, sound, frame, effect, motion, note, aspect }

const _tabs = [
  (Icons.view_timeline_outlined, 'Timeline'),
  (Icons.dashboard_customize_outlined, 'Kiểu ghép'),
  (Icons.auto_fix_high_outlined, 'Hiệu ứng'),
  (Icons.title, 'Chữ'),
  (Icons.music_note_outlined, 'Nhạc'),
  (Icons.palette_outlined, 'Màu'),
  (Icons.auto_awesome_mosaic_outlined, 'Mẫu'),
];

class _VideoEditor extends StatefulWidget {
  const _VideoEditor({this.fresh = false});
  final bool fresh;
  @override
  State<_VideoEditor> createState() => _VideoEditorState();
}

class _VideoEditorState extends State<_VideoEditor> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _player = AudioPlayer();
  final _time = ValueNotifier<double>(0);
  final _playingNow = ValueNotifier<bool>(false);
  late final AppLifecycleListener _life;
  Duration _base = Duration.zero;
  double _from = 0;
  int _tab = 0;
  _Tool _tool = _Tool.none;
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
    ensureComposerResources().then((_) {
      if (mounted) s.repaint.value++;
    });
    // Rời app (có cuộc gọi, vuốt ra ngoài): dừng phát và ghi dự án ngay.
    _life = AppLifecycleListener(onHide: () {
      _pause();
      s.save();
    });
    if (widget.fresh) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 5),
          content: const Text('Đoạn vừa quay đã vào timeline.'),
          action: SnackBarAction(label: 'Viết chữ', textColor: context.tk.accent, onPressed: () => _openTab(3)),
        ));
      });
    }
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
    _time.value = t;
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
    _playingNow.value = false;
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
  void _openTab(int i) {
    _pause();
    if (_s.cut != null) _s.pickCut(null);
    setState(() {
      _tab = i;
      _tool = _Tool.none;
    });
  }

  void _openTool(_Tool t) {
    _pause();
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
    if (_s.splitAt(_time.value)) {
      HapticFeedback.mediumImpact();
    } else {
      final shot = _s.timeline.shotAt(_time.value);
      showSereneMessage(context, shot != null && shot.items.length > 1 ? 'Cảnh ghép nhiều ảnh thì không tách giữa chừng được. Vào Kiểu ghép để tách từng ảnh.' : 'Đưa vạch phát vào giữa cảnh rồi bấm Tách.');
    }
  }

  Future<void> _addNote(NoteLook look) async {
    _pause();
    final s = _s;
    if (s.duration <= 0) return showSereneMessage(context, 'Thêm ảnh hoặc clip trước đã.');
    final n = s.addNote(look, _time.value);
    final ok = await _typeNote(n, fresh: true);
    if (!mounted) return;
    if (ok) {
      setState(() => _tab = 0);
    } else {
      s.removeNote(n);
    }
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
    try {
      out = await exportVideo(
        composerFor: (f) => s.composer(frames: f.isEmpty ? null : f),
        duration: s.duration,
        width: w,
        height: h,
        music: s.music,
        sounds: s.sounds,
        duck: s.duck,
        onProgress: (p) => progress.value = p,
        isCancelled: () => cancelled,
      );
    } catch (e) {
      error = e;
    }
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
    final msg = s.message;
    if (msg != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showSereneMessage(context, msg);
        s.message = null;
      });
    }
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final preview = _Preview(
      state: s,
      time: _time,
      playing: _playingNow,
      framing: _tool == _Tool.frame ? s.picked : null,
      onToggle: _toggle,
      onPause: _pause,
      onType: _typeNote,
      onAspect: () => _openTool(_tool == _Tool.aspect ? _Tool.none : _Tool.aspect),
      onFull: _fullScreen,
    );
    final timeline = _TimelineTab(
      time: _time,
      onSeek: _seek,
      onPause: _pause,
      onAdd: _add,
      onSplit: _split,
      onTool: _openTool,
      onTab: _openTab,
      onType: _typeNote,
    );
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
                IconButton(tooltip: 'Quay lại', onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.arrow_back_ios_new, size: 20)),
                Expanded(
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
                    Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: serifTitle(context, size: 16)),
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
                    child: Material(type: MaterialType.transparency, child: tool ?? Column(children: [_dock(s, wide: true), Expanded(child: _tabPanel(s, _tab == 0 ? 1 : _tab))])),
                  ),
                ]),
              ),
              Container(height: _panelHeight - 74, decoration: card, child: Material(type: MaterialType.transparency, child: timeline)),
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
                        : Column(key: const ValueKey('tabs'), children: [Expanded(child: _tab == 0 ? timeline : _tabPanel(s, _tab)), _dock(s)]),
                  ),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  static const _panelHeight = 318.0;

  Widget? _toolPanel(VideoState s) {
    if (s.cut != null) return TransitionPanel(state: s, onClose: () => s.pickCut(null), onPlay: _tryOut);
    final m = s.picked, scene = _scene(s);
    void playScene() {
      final x = m == null ? null : s.shotOf(s.items.indexOf(m));
      if (x != null) _tryOut(x.start, x.end);
    }

    return switch (_tool) {
      _Tool.none => null,
      _Tool.aspect => AspectPanel(state: s, onClose: _closeTool),
      _Tool.note => s.note == null
          ? null
          : NotePanel(state: s, note: s.note!, onClose: _closeTool, onEdit: () => _typeNote(s.note!), onPlay: () => _tryOut(s.note!.start, math.min(s.note!.end, s.note!.start + 2.5))),
      _ when m == null => null,
      _Tool.speed => SpeedPanel(state: s, item: s.leadOf(m), onClose: _closeTool, onPlay: playScene),
      _Tool.sound => ClipSoundPanel(state: s, item: m, onClose: _closeTool),
      _Tool.frame => FramePanel(state: s, item: m, onClose: _closeTool, onSeek: (t) => _time.value = t),
      _Tool.effect || _Tool.motion => EffectPanel(key: ValueKey(_tool), state: s, scene: scene, motion: _tool == _Tool.motion, onClose: _closeTool, onPlay: _tryOut),
    };
  }

  Widget _tabPanel(VideoState s, int tab) => switch (tab) {
        1 => LayoutPanel(state: s, scene: _scene(s), onClose: null, onPlay: _tryOut),
        2 => EffectPanel(key: const ValueKey('fx'), state: s, scene: _scene(s), motion: false, onClose: null, onPlay: _tryOut),
        3 => ValueListenableBuilder(valueListenable: _time, builder: (context, t, _) => TextPanel(state: s, time: t, onAdd: _addNote, onClose: null)),
        4 => _MusicTab(onRestart: _restart, onPause: _pause),
        5 => ColorPanel(state: s, scene: _scene(s), onClose: null),
        _ => _TemplateTab(onRestart: _restart),
      };

  Widget _dock(VideoState s, {bool wide = false}) {
    final tk = context.tk, now = wide && _tab == 0 ? 1 : _tab;
    return Padding(
      padding: EdgeInsets.fromLTRB(10, wide ? 10 : 2, 10, wide ? 0 : 8 + bottomGap(context)),
      child: Container(
        height: 60,
        decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
        child: Row(children: [
          for (var i = wide ? 1 : 0; i < _tabs.length; i++)
            Expanded(
              child: Semantics(
                button: true,
                selected: i == now,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    _openTab(i);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    margin: const EdgeInsets.all(3),
                    decoration: BoxDecoration(color: i == now ? tk.panel : tk.panel.withValues(alpha: 0), borderRadius: BorderRadius.circular(7)),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(_tabs[i].$1, size: 20, color: i == now ? tk.accent : tk.muted),
                      const SizedBox(height: 3),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1),
                        child: FittedBox(fit: BoxFit.scaleDown, child: Text(_tabs[i].$2, maxLines: 1, style: TextStyle(fontSize: MediaQuery.sizeOf(context).width < 360 ? 8.6 : 9.8, letterSpacing: -.15, fontWeight: i == now ? FontWeight.w700 : FontWeight.w500, color: i == now ? tk.text : tk.muted))),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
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
  const _Preview({required this.state, required this.time, required this.playing, required this.framing, required this.onToggle, required this.onPause, required this.onType, required this.onAspect, required this.onFull});
  final VideoState state;
  final ValueNotifier<double> time;
  final ValueNotifier<bool> playing;

  /// Đang chỉnh khung của ảnh, clip này: kéo và chụm là dời, phóng hình.
  final MediaItem? framing;
  final VoidCallback onToggle, onPause, onAspect, onFull;
  final Future<bool> Function(TextNote n) onType;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  Size _size = Size.zero;
  TextNote? _held;
  Offset _from = Offset.zero;
  double _x = 0, _y = 0, _scale = 1, _angle = 0;
  bool _snapX = false, _snapY = false;

  VideoState get s => widget.state;

  TextNote? _noteAt(Offset p) {
    for (final n in s.notes.reversed) {
      if (n.showsAt(widget.time.value) && hitsNote(n, _size, p)) return n;
    }
    return null;
  }

  void _tap(TapUpDetails d) {
    final n = widget.playing.value ? null : _noteAt(d.localPosition);
    if (n == null) {
      if (s.note != null && !widget.playing.value) return s.pickNote(null);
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
    _from = d.localFocalPoint;
    if (widget.framing case final m?) {
      widget.onPause();
      _x = m.focusX;
      _y = m.focusY;
      _scale = m.zoom;
      return;
    }
    final n = _held = widget.playing.value ? null : (_noteAt(d.localFocalPoint) ?? (d.pointerCount > 1 ? s.note : null));
    if (n == null) return;
    if (s.note != n) s.pickNote(n);
    _x = n.x;
    _y = n.y;
    _scale = n.scale;
    _angle = n.angle;
  }

  void _update(ScaleUpdateDetails d) {
    final by = d.localFocalPoint - _from;
    if (widget.framing case final m?) {
      s.editItem(m, (x) => x
        ..zoom = (_scale * d.scale).clamp(1.0, 4.0)
        ..focusX = (_x - by.dx / _size.width * 2.4 / x.zoom * (x.flip ? -1 : 1)).clamp(-1.0, 1.0)
        ..focusY = (_y - by.dy / _size.height * 2.4 / x.zoom).clamp(-1.0, 1.0));
      return;
    }
    final n = _held;
    if (n == null) return;
    var x = _x + by.dx / _size.width, y = _y + by.dy / _size.height, a = _angle + d.rotation;
    // Hít vào giữa khung và về thẳng, rung nhẹ để biết.
    final sx = (x - .5).abs() * _size.width < 6, sy = (y - .5).abs() * _size.height < 6;
    if (sx) x = .5;
    if (sy) y = .5;
    if (a.abs() < .06) a = 0;
    if (sx && !_snapX || sy && !_snapY) HapticFeedback.selectionClick();
    if (sx != _snapX || sy != _snapY) {
      setState(() {
        _snapX = sx;
        _snapY = sy;
      });
    }
    s.editNote(n, (n) => n
      ..x = x.clamp(.02, .98)
      ..y = y.clamp(.02, .98)
      ..scale = (_scale * d.scale).clamp(.3, 3.0)
      ..angle = a, key: 'place');
  }

  void _end(ScaleEndDetails d) {
    _held = null;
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
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
          child: Center(
            child: AspectRatio(
              aspectRatio: s.aspect.ratio,
              child: LayoutBuilder(builder: (context, box) {
                _size = box.biggest;
                return GestureDetector(
                  onTapUp: _tap,
                  onScaleStart: _start,
                  onScaleUpdate: _update,
                  onScaleEnd: _end,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(kRadius),
                    child: ValueListenableBuilder(
                      valueListenable: widget.playing,
                      builder: (context, on, _) => Stack(fit: StackFit.expand, children: [
                        RepaintBoundary(
                          child: CustomPaint(
                            painter: ComposerPainter(s.composer(pixelRatio: MediaQuery.devicePixelRatioOf(context), focus: on ? null : s.note), widget.time, s.repaint, playing: on),
                            foregroundPainter: on ? null : _GuidePainter(s.note, widget.time, tk.accent, _snapX, _snapY),
                          ),
                        ),
                        if (s.preparing && s.items.every((m) => !m.ready))
                          Container(color: const Color(0x66000000), alignment: Alignment.center, child: const CircularProgressIndicator(color: Colors.white)),
                        if (!on && s.items.isNotEmpty && s.note == null && s.cut == null && s.picked == null)
                          IgnorePointer(
                            child: Center(
                              child: Container(
                                width: 56,
                                height: 56,
                                decoration: BoxDecoration(color: const Color(0x66000000), borderRadius: BorderRadius.circular(kRadius)),
                                child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 38),
                              ),
                            ),
                          ),
                      ]),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
      SizedBox(
        height: 44,
        child: Row(children: [
          const SizedBox(width: 4),
          ValueListenableBuilder(
            valueListenable: widget.playing,
            builder: (context, on, _) => IconButton(tooltip: on ? 'Dừng' : 'Phát', onPressed: s.items.isEmpty ? null : widget.onToggle, icon: Icon(on ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 28, color: tk.text)),
          ),
          ValueListenableBuilder(valueListenable: widget.time, builder: (context, t, _) => Text(fmtTenth(t), style: small.copyWith(color: tk.text, fontWeight: FontWeight.w600))),
          Text(' / ${_fmt(s.duration)}', style: small),
          const Spacer(),
          IconButton(visualDensity: VisualDensity.compact, tooltip: 'Hoàn tác', onPressed: s.canUndo ? s.undo : null, icon: const Icon(Icons.undo, size: 21)),
          IconButton(visualDensity: VisualDensity.compact, tooltip: 'Làm lại', onPressed: s.canRedo ? s.redo : null, icon: const Icon(Icons.redo, size: 21)),
          Tooltip(
            message: 'Tỉ lệ khung',
            child: InkWell(
              borderRadius: BorderRadius.circular(kRadius),
              onTap: widget.onAspect,
              child: Container(
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 9),
                alignment: Alignment.center,
                decoration: BoxDecoration(border: Border.all(color: tk.border, width: 1.5), borderRadius: BorderRadius.circular(kRadius)),
                child: Text(s.aspect.label, style: small.copyWith(color: tk.text, fontWeight: FontWeight.w700)),
              ),
            ),
          ),
          IconButton(tooltip: 'Xem toàn màn hình', onPressed: s.items.isEmpty ? null : widget.onFull, icon: const Icon(Icons.fullscreen, size: 24)),
          const SizedBox(width: 2),
        ]),
      ),
    ]);
  }
}

class ComposerPainter extends CustomPainter {
  ComposerPainter(this.composer, this.time, Listenable repaint, {required this.playing}) : super(repaint: Listenable.merge([time, repaint]));
  final VideoComposer composer;
  final ValueNotifier<double> time;
  final bool playing;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    // Đang dừng ở đầu: cho xem giữa cảnh đầu (đã hiện đủ hình và chữ) thay vì khung đen lúc mở màn.
    final t = time.value;
    composer.paint(canvas, size, !playing && t == 0 && composer.focus == null ? composer.posterTime : t);
  }

  @override
  bool shouldRepaint(ComposerPainter old) => old.composer != composer || old.playing != playing;
}

/// Khung quanh dòng chữ đang chọn và hai đường giữa khi hít.
class _GuidePainter extends CustomPainter {
  _GuidePainter(this.note, this.time, this.accent, this.x, this.y) : super(repaint: time);
  final TextNote? note;
  final ValueNotifier<double> time;
  final Color accent;
  final bool x, y;

  @override
  void paint(Canvas c, Size size) {
    final line = Paint()
      ..color = accent
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    if (x) c.drawLine(Offset(size.width / 2, 0), Offset(size.width / 2, size.height), line);
    if (y) c.drawLine(Offset(0, size.height / 2), Offset(size.width, size.height / 2), line);
    final n = note;
    if (n == null || !n.showsAt(time.value) || n.blank) return;
    final box = noteSize(n, size);
    c.save();
    c.translate(n.x * size.width, n.y * size.height);
    c.rotate(n.angle);
    final r = Rect.fromCenter(center: Offset.zero, width: box.width + 12, height: box.height + 10);
    c.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(4)), line..strokeWidth = 1.5);
    for (final p in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
      c.drawCircle(p, 3.5, Paint()..color = accent);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_GuidePainter old) => true;
}

/// Xem toàn màn hình, chạm để phát hoặc dừng.
class _FullScreen extends StatelessWidget {
  const _FullScreen({required this.state, required this.time, required this.playing, required this.onToggle, required this.onSeek});
  final VideoState state;
  final ValueNotifier<double> time;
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
            Positioned(top: 4, right: 4, child: IconButton.filled(style: IconButton.styleFrom(backgroundColor: const Color(0x66000000), foregroundColor: Colors.white), tooltip: 'Đóng', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close))),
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

// ───────────────────────── Timeline ─────────────────────────

class _TimelineTab extends StatelessWidget {
  const _TimelineTab({required this.time, required this.onSeek, required this.onPause, required this.onAdd, required this.onSplit, required this.onTool, required this.onTab, required this.onType});
  final ValueNotifier<double> time;
  final ValueChanged<double> onSeek;
  final VoidCallback onPause, onAdd, onSplit;
  final ValueChanged<_Tool> onTool;
  final ValueChanged<int> onTab;
  final Future<bool> Function(TextNote n) onType;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    final tk = context.tk;
    final m = s.picked, n = s.note;
    if (s.items.isEmpty) {
      return Center(
        child: s.preparing
            ? Text('Đang mở…', style: TextStyle(color: tk.muted))
            : FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Thêm ảnh, clip')),
      );
    }
    final List<Widget> tools;
    if (n != null) {
      tools = [
        _Act(Icons.edit_outlined, 'Sửa chữ', () => onType(n)),
        _Act(Icons.format_paint_outlined, 'Kiểu chữ', () => onTool(_Tool.note)),
        _Act(Icons.copy_all_outlined, 'Nhân đôi', () => s.copyNote(n)),
        _Act(Icons.delete_outline, 'Xóa', () => s.removeNote(n), danger: true),
      ];
    } else if (m != null) {
      final many = (s.shotOf(s.items.indexOf(m))?.items.length ?? 1) > 1;
      tools = [
        if (!many) _Act(Icons.content_cut, 'Tách', onSplit),
        _Act(Icons.crop, 'Chỉnh', () => onTool(_Tool.frame)),
        if (m.isVideo) _Act(Icons.speed, 'Tốc độ', () => onTool(_Tool.speed)),
        _Act(Icons.auto_fix_high_outlined, 'Hiệu ứng', () => onTool(_Tool.effect)),
        _Act(Icons.animation, 'Chuyển động', () => onTool(_Tool.motion)),
        if (m.isVideo) _Act(Icons.volume_up_outlined, 'Tiếng', () => onTool(_Tool.sound)),
        _Act(Icons.dashboard_customize_outlined, 'Ghép', () => onTab(1)),
        _Act(Icons.copy_all_outlined, 'Nhân đôi', () => s.duplicate(m)),
        _Act(Icons.delete_outline, 'Xóa', () => s.removeItem(m), danger: true),
      ];
    } else {
      tools = [
        _Act(Icons.content_cut, 'Tách', onSplit),
        _Act(Icons.title, 'Thêm chữ', () => onTab(3)),
        _Act(Icons.join_inner, 'Chuyển cảnh', s.timeline.shots.length < 2 ? null : () {
          // Mở chỗ cắt gần vạch phát nhất.
          onPause();
          final near = s.timeline.shots.skip(1).reduce((a, b) => (a.start - time.value).abs() <= (b.start - time.value).abs() ? a : b);
          onSeek(near.start);
          s.pickCut(s.items[near.items.first]);
        }),
        _Act(Icons.music_note_outlined, s.music == null ? 'Thêm nhạc' : 'Đổi nhạc', () => onTab(4)),
      ];
    }
    return Column(children: [
      SizedBox(
        height: 52,
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            key: ValueKey((m != null, n != null)),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: math.min(box.maxWidth - 12, 560)),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: tools),
            ),
          ),
        ),
      ),
      SizedBox(height: timelineHeight, child: VideoTimeline(state: s, time: time, onSeek: onSeek, onPause: onPause, onAdd: onAdd, onMusic: () => onTab(4), onText: () => onTab(3))),
      Expanded(
        child: Center(
          child: Text(
            n != null ? 'Kéo hai mép để đổi độ dài, kéo giữa để dời' : (m != null ? 'Kéo hai mép để cắt' : 'Giữ cảnh để đổi chỗ, chạm dấu cộng để chọn chuyển cảnh'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: MediaQuery.sizeOf(context).width < 360 ? 10 : 11, height: 1, color: tk.muted),
          ),
        ),
      ),
    ]);
  }
}

/// Nút trên thanh công cụ timeline.
class _Act extends StatelessWidget {
  const _Act(this.icon, this.label, this.onTap, {this.danger = false});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final color = onTap == null ? tk.muted.withValues(alpha: .4) : (danger ? tk.danger : tk.text);
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: InkWell(
        borderRadius: BorderRadius.circular(kRadius),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minWidth: 58),
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 21, color: color),
            const SizedBox(height: 3),
            Text(label, maxLines: 1, style: TextStyle(fontSize: 10.5, height: 1.1, fontWeight: FontWeight.w500, color: color)),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────── Nhạc ─────────────────────────

class _MusicTab extends StatelessWidget {
  const _MusicTab({required this.onRestart, required this.onPause});
  final VoidCallback onRestart, onPause;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    final tk = context.tk;
    final m = s.music;
    final voices = s.items.any((x) => x.isVideo && x.source.hasAudio);
    Future<void> choose() async {
      onPause();
      final v = await pickMusicVideo();
      if (v == null) return;
      final before = s.music;
      await s.musicFrom(v.$1, v.$2);
      if (context.mounted && s.music != before) onRestart();
    }

    if (s.loadingMusic) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 14),
          Text('Đang lấy nhạc và nghe nhịp…', style: TextStyle(color: tk.muted)),
        ]),
      );
    }
    Widget volume(IconData icon, String label, double v, ValueChanged<double> on) => Row(children: [
          Icon(icon, size: 20, color: tk.muted),
          const SizedBox(width: 8),
          SizedBox(width: 78, child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tk.text))),
          Expanded(child: Slider(value: v.clamp(0, 1), semanticFormatterCallback: (v) => '$label ${(v * 100).round()}%', onChanged: on)),
          SizedBox(width: 42, child: Text('${(v * 100).round()}%', textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: tk.muted))),
        ]);
    final clip = voices ? volume(Icons.videocam_outlined, 'Tiếng gốc', s.clipVolume, s.setClipVolume) : null;
    if (m == null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Chọn một video có bài nhạc bạn thích. App lấy tiếng làm nhạc nền và cắt cảnh theo nhịp.', textAlign: TextAlign.center, style: TextStyle(height: 1.45, color: tk.muted)),
            const SizedBox(height: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(220, 48)),
              onPressed: choose,
              icon: const Icon(Icons.video_library_outlined),
              label: const Text('Chọn video có nhạc'),
            ),
            if (clip != null) ...[const SizedBox(height: 10), clip],
          ]),
        ),
      );
    }
    Widget sw(String title, String sub, bool v, ValueChanged<bool> on) => SwitchListTile.adaptive(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
          subtitle: Text(sub, style: TextStyle(fontSize: 12, color: tk.muted)),
          value: v,
          activeThumbColor: tk.onAccent,
          activeTrackColor: tk.accent,
          onChanged: on,
        );
    return ListView(padding: const EdgeInsets.fromLTRB(16, 6, 16, 8), children: [
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, color: tk.text)),
            Text('${_fmt(m.seconds)} · khoảng ${m.bpm} nhịp mỗi phút', style: TextStyle(fontSize: 12, color: tk.muted)),
          ]),
        ),
        TextButton(onPressed: choose, child: const Text('Đổi')),
        IconButton(
          tooltip: 'Bỏ nhạc',
          onPressed: () {
            onPause();
            s.removeMusic();
          },
          icon: Icon(Icons.delete_outline, color: tk.muted),
        ),
      ]),
      const SizedBox(height: 4),
      MusicWave(state: s, onDone: onRestart),
      const SizedBox(height: 4),
      Text('Nhạc bắt đầu từ ${fmtTenth(m.offset)}. Chạm hoặc kéo trên sóng nhạc để đổi.', style: TextStyle(fontSize: 12, color: tk.muted)),
      volume(Icons.music_note_outlined, 'Nhạc', m.volume, s.setMusicVolume),
      if (clip != null) ...[
        clip,
        sw('Nhường giọng nói', 'Nhạc tự nhỏ lại khi trong clip có tiếng nói', s.duck, s.setDuck),
      ],
      sw('Khớp nhịp', 'Đổi cảnh đúng phách nhạc', s.beatSync, s.setBeatSync),
      const SizedBox(height: 4),
      Text('Nhịp đổi cảnh', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tk.text)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final (n, label) in const [(1, 'Mỗi phách'), (2, '2 phách'), (4, '1 ô nhịp'), (8, '2 ô nhịp')]) PickChip(label: label, selected: s.effectiveBeats == n, onTap: () => s.setBeats(n)),
      ]),
    ]);
  }
}

// ───────────────────────── Mẫu ─────────────────────────

class _TemplateTab extends StatelessWidget {
  const _TemplateTab({required this.onRestart});
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    // Thẻ mẫu chạy bằng chính ảnh, clip đang có.
    final shows = {for (final t in videoTemplates) t: _sample(s, t)};
    return ToolPanel(
      title: 'Mẫu',
      onClose: null,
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
      child: SingleChildScrollView(
        child: LiveStrip<VideoTemplate>(
          values: videoTemplates,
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
            onRestart();
          },
        ),
      ),
    );
  }

  static VideoComposer? _sample(VideoState s, VideoTemplate t) {
    if (s.items.isEmpty) return null;
    final n = math.min(math.max(4, t.layout.most), 8);
    final items = [for (var k = 0; k < n; k++) MediaItem('', source: s.items[k % s.items.length].source)];
    arrange(items, t.layout);
    return VideoComposer(
      template: t,
      transition: t.transition,
      timeline: buildTimeline(items, t.beatsPerShot, BeatGrid.even(.5)),
      items: items,
      title: t.title,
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
            if (o == VideoOverlay.film) sw('Dấu ngày màu cam', st.showStamp, (v) => s.editStyle((x) => x.showStamp = v)),
            if (o == VideoOverlay.soft) sw('Viền trắng', st.showFrame, (v) => s.editStyle((x) => x.showFrame = v)),
            sw('Chớp sáng theo phách mạnh', st.flash, (v) => s.editStyle((x) => x.flash = v)),
            sw('Nhún theo phách', st.punch, (v) => s.editStyle((x) => x.punch = v)),
            slider('Trôi nhẹ', st.kenBurns, (v) => st.kenBurns = v),
            if (o == VideoOverlay.film) slider('Hạt film', st.grain, (v) => st.grain = v),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(context: context, initialDate: s.date, firstDate: DateTime(2000), lastDate: DateTime(2100));
                  if (d != null) s.setDate(d);
                },
                icon: const Icon(Icons.event, size: 18),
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
    Widget opt(int v, String title, String sub, IconData icon) => ListTile(
          leading: Container(width: 42, height: 42, decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)), child: Icon(icon, color: tk.accent)),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(sub, style: TextStyle(color: tk.muted, fontSize: 12)),
          onTap: () => Navigator.pop(context, v),
        );
    return SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('Xuất video', style: serifTitle(context, size: 18)),
        const SizedBox(height: 8),
        opt(1080, 'Full HD 1080p', 'Nét nhất, hợp đăng Reels, TikTok', Icons.hd_outlined),
        opt(720, 'HD 720p', 'Nhanh hơn, tệp nhẹ', Icons.speed),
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
          Icon(Icons.check_circle_rounded, color: tk.accent, size: 44),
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
            icon: Icon(_saved ? Icons.done : Icons.download_rounded),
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
            icon: Icon(Platform.isWindows && _savedTo != null ? Icons.folder_open : Icons.ios_share),
            label: Text(Platform.isWindows && _savedTo != null ? 'Mở thư mục' : 'Chia sẻ'),
          ),
        ]),
      ),
    ),
    );
  }
}
