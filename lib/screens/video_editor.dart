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

import '../engine/filters.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import '../video/composer.dart';
import '../video/exporter.dart';
import '../video/media.dart';
import '../video/templates.dart';
import '../video/video_state.dart';
import '../widgets/common.dart';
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

class VideoEditorScreen extends StatelessWidget {
  const VideoEditorScreen({super.key, this.paths = const [], this.projectId, this.templateId = 'cut'});
  final List<String> paths;
  final String? projectId;
  final String templateId;

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider(
        create: (_) {
          final s = VideoState(templateId: templateId);
          projectId == null ? s.addMedia(paths) : s.open(projectId!);
          return s;
        },
        child: const _VideoEditor(),
      );
}

class _VideoEditor extends StatefulWidget {
  const _VideoEditor();
  @override
  State<_VideoEditor> createState() => _VideoEditorState();
}

class _VideoEditorState extends State<_VideoEditor> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _player = AudioPlayer();
  final _time = ValueNotifier<double>(0);
  late final AppLifecycleListener _life;
  bool _playing = false;
  Duration _base = Duration.zero;
  double _from = 0;
  int _tab = 0;
  String? _musicKey;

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
      if (_playing) _pause();
      s.save();
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    _player.dispose();
    _life.dispose();
    _time.dispose();
    super.dispose();
  }

  VideoState get _s => context.read<VideoState>();

  void _tick(Duration d) {
    final dur = _s.duration;
    if (dur <= 0) return;
    var t = _from + (d - _base).inMicroseconds / 1e6;
    if (t >= dur) {
      _from = 0;
      _base = d;
      t = 0;
      _startAudio(0);
    } else if (_s.music case final m? when (t / m.span).floor() != (_time.value / m.span).floor()) {
      // Nhạc ngắn hơn video: lặp lại từ chỗ bắt đầu.
      _startAudio(t);
    }
    _time.value = t;
  }

  Future<void> _startAudio(double at) async {
    if (!_playing) return;
    final m = _s.music;
    try {
      if (m == null) {
        await _player.stop();
        return;
      }
      if (_musicKey != m.path) {
        _musicKey = m.path;
        await _player.setSource(DeviceFileSource(m.path));
      }
      await _player.setVolume(m.volume);
      await _player.seek(Duration(milliseconds: ((m.offset + at % m.span) * 1000).round()));
      if (_playing) await _player.resume();
    } catch (_) {}
  }

  void _play() {
    if (_s.duration <= 0) return;
    setState(() => _playing = true);
    _from = _time.value >= _s.duration - .05 ? 0 : _time.value;
    _base = Duration.zero;
    if (_ticker.isActive) _ticker.stop();
    _ticker.start();
    _startAudio(_from);
  }

  void _pause() {
    if (!_playing) return;
    setState(() => _playing = false);
    if (_ticker.isActive) _ticker.stop();
    _player.pause();
  }

  void _seek(double t) {
    _time.value = t;
    if (_playing) {
      _from = t;
      _ticker.stop();
      _base = Duration.zero;
      _ticker.start();
      _startAudio(t);
    }
  }

  /// Gọi khi đổi nhạc / mẫu: phát từ đầu cho người dùng nghe, xem ngay.
  void _restart() {
    _time.value = 0;
    _play();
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
    await showModalBottomSheet<void>(context: context, showDragHandle: true, builder: (_) => _DoneSheet(path: out!));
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
    final msg = s.message;
    if (msg != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showSereneMessage(context, msg);
        s.message = null;
      });
    }
    final wide = MediaQuery.sizeOf(context).width >= 900;

    final preview = _Preview(state: s, time: _time, repaint: s.repaint, playing: _playing, onToggle: _playing ? _pause : _play, onSeek: _seek);
    final panel = _Panel(tab: _tab, onTab: (i) => setState(() => _tab = i), onRestart: _restart, time: _time, onSeek: _seek, onPause: _pause);

    return Scaffold(
      backgroundColor: tk.bg,
      // Bảng bên dưới tự kéo màu xuống sát mép máy.
      body: SafeArea(
        bottom: wide,
        child: Column(children: [
          SizedBox(
            height: 54,
            child: Row(children: [
              IconButton(tooltip: 'Quay lại', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.arrow_back_ios_new, size: 20)),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
                  Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: serifTitle(context, size: 16)),
                  Text(
                    s.preparing ? 'Đang chuẩn bị ảnh, clip…' : '${s.items.length} cảnh · ${_fmt(s.duration)} · tự lưu',
                    style: TextStyle(fontSize: 11.5, color: tk.muted),
                  ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, shape: const StadiumBorder(), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700)),
                  onPressed: _export,
                  icon: const Icon(Icons.ios_share, size: 18),
                  label: const Text('Xuất'),
                ),
              ),
            ]),
          ),
          Expanded(
            child: wide
                ? Row(children: [
                    Expanded(child: preview),
                    SizedBox(width: 420, child: panel),
                  ])
                : Column(children: [
                    Expanded(child: preview),
                    SizedBox(height: 300 + bottomGap(context), child: panel),
                  ]),
          ),
        ]),
      ),
    );
  }
}

/// Giờ có phần mười giây: 0:07.4
String _fmt1(double s) => '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';

String _fmt(double s) {
  final v = s.round();
  return '${v ~/ 60}:${(v % 60).toString().padLeft(2, '0')}';
}

class _Preview extends StatelessWidget {
  const _Preview({required this.state, required this.time, required this.repaint, required this.playing, required this.onToggle, required this.onSeek});
  final VideoState state;
  final ValueNotifier<double> time;
  final ValueNotifier<int> repaint;
  final bool playing;
  final VoidCallback onToggle;
  final ValueChanged<double> onSeek;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final s = state;
    return Column(children: [
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Center(
            child: AspectRatio(
              aspectRatio: s.aspect.ratio,
              child: GestureDetector(
                onTap: onToggle,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Stack(fit: StackFit.expand, children: [
                    RepaintBoundary(
                      child: CustomPaint(painter: _ComposerPainter(s.composer(), time, repaint, playing: playing)),
                    ),
                    if (s.preparing && s.items.every((m) => !m.ready))
                      Container(color: const Color(0x66000000), alignment: Alignment.center, child: const CircularProgressIndicator(color: Colors.white)),
                    if (!playing && s.items.isNotEmpty)
                      Center(
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: const BoxDecoration(color: Color(0x66000000), shape: BoxShape.circle),
                          child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 40),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(children: [
          IconButton(onPressed: onToggle, icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: tk.text)),
          Expanded(
            child: ValueListenableBuilder<double>(
              valueListenable: time,
              builder: (context, t, _) => Row(children: [
                Text(_fmt(t), style: TextStyle(fontSize: 12, color: tk.muted, fontFeatures: const [FontFeature.tabularFigures()])),
                const SizedBox(width: 10),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(trackHeight: 3, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7), overlayShape: SliderComponentShape.noOverlay),
                    child: Slider(
                      value: s.duration <= 0 ? 0 : t.clamp(0, s.duration),
                      max: s.duration <= 0 ? 1 : s.duration,
                      activeColor: tk.accent,
                      inactiveColor: tk.track,
                      onChanged: s.duration <= 0 ? null : onSeek,
                    ),
                  ),
                ),
                Text(_fmt(s.duration), style: TextStyle(fontSize: 12, color: tk.muted, fontFeatures: const [FontFeature.tabularFigures()])),
              ]),
            ),
          ),
          const SizedBox(width: 8),
        ]),
      ),
    ]);
  }
}

class _ComposerPainter extends CustomPainter {
  _ComposerPainter(this.composer, this.time, Listenable repaint, {required this.playing}) : super(repaint: Listenable.merge([time, repaint]));
  final VideoComposer composer;
  final ValueNotifier<double> time;
  final bool playing;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    // Đang dừng ở đầu: cho xem giữa cảnh đầu (đã hiện đủ hình và chữ) thay vì khung đen lúc mở màn.
    final t = time.value;
    composer.paint(canvas, size, !playing && t == 0 ? composer.posterTime : t);
  }

  @override
  bool shouldRepaint(_ComposerPainter old) => old.composer != composer || old.playing != playing;
}

// ---------------- Bảng điều khiển ----------------

const _tabs = [
  (Icons.view_timeline_outlined, 'Timeline'),
  (Icons.music_note_outlined, 'Nhạc'),
  (Icons.title, 'Chữ'),
  (Icons.dashboard_customize_outlined, 'Kiểu ghép'),
  (Icons.auto_awesome_mosaic_outlined, 'Mẫu'),
];

class _Panel extends StatelessWidget {
  const _Panel({required this.tab, required this.onTab, required this.onRestart, required this.time, required this.onSeek, required this.onPause});
  final int tab;
  final ValueChanged<int> onTab;
  final VoidCallback onRestart, onPause;
  final ValueNotifier<double> time;
  final ValueChanged<double> onSeek;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Container(
      decoration: BoxDecoration(
        color: tk.panel,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: const [BoxShadow(color: Color(0x1A000000), blurRadius: 24, offset: Offset(0, -4))],
      ),
      child: Column(children: [
        Expanded(
          child: Material(
            type: MaterialType.transparency,
            child: switch (tab) {
              0 => _TimelineTab(time: time, onSeek: onSeek, onPause: onPause),
              1 => _MusicTab(onRestart: onRestart, onPause: onPause),
              2 => const _TextTab(),
              3 => const _LayoutTab(),
              _ => _TemplateTab(onRestart: onRestart),
            },
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(12, 0, 12, 10 + (MediaQuery.sizeOf(context).width >= 900 ? 0 : bottomGap(context))),
          child: Container(
            height: 64,
            decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(32)),
            child: Row(children: [
              for (var i = 0; i < _tabs.length; i++)
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      onTab(i);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      margin: const EdgeInsets.all(4),
                      decoration: BoxDecoration(color: i == tab ? tk.panel : Colors.transparent, borderRadius: BorderRadius.circular(28)),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Icon(_tabs[i].$1, size: 20, color: i == tab ? tk.accent : tk.muted),
                        const SizedBox(height: 2),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: FittedBox(fit: BoxFit.scaleDown, child: Text(_tabs[i].$2, maxLines: 1, style: TextStyle(fontSize: 10.5, fontWeight: i == tab ? FontWeight.w700 : FontWeight.w500, color: i == tab ? tk.text : tk.muted))),
                        ),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _TemplateTab extends StatelessWidget {
  const _TemplateTab({required this.onRestart});
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    return ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
      children: [
        for (final t in videoTemplates)
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: TemplateCard(
              template: t,
              selected: s.template.id == t.id,
              onTap: () {
                HapticFeedback.selectionClick();
                s.applyTemplate(t);
                onRestart();
              },
            ),
          ),
      ],
    );
  }
}

/// Thẻ mẫu: hình minh họa kiểu ghép trên nền màu của mẫu.
class TemplateCard extends StatelessWidget {
  const TemplateCard({super.key, required this.template, required this.selected, required this.onTap, this.width = 124});
  final VideoTemplate template;
  final bool selected;
  final VoidCallback onTap;
  final double width;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final t = template;
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: width,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: selected ? tk.accent : Colors.transparent, width: 2.5),
              ),
              padding: const EdgeInsets.all(2),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(13),
                child: CustomPaint(painter: _TemplateArt(t), child: const SizedBox.expand()),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tk.text)),
          Text(t.tagline, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, height: 1.3, color: tk.muted)),
        ]),
      ),
    );
  }
}

/// Hình minh họa đơn giản của mẫu (không cần ảnh của người dùng).
class _TemplateArt extends CustomPainter {
  _TemplateArt(this.t);
  final VideoTemplate t;

  @override
  void paint(Canvas c, Size size) {
    final r = Offset.zero & size;
    c.drawRect(r, Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: t.thumbColors).createShader(r));
    final w = size.width, h = size.height;
    final photo = Paint()..color = Colors.white.withValues(alpha: .55);
    final dark = Paint()..color = Colors.black.withValues(alpha: .25);
    switch (t.layout) {
      case VideoLayout.single:
        if (t.overlay == VideoOverlay.film) {
          c.drawRect(Rect.fromLTWH(0, 0, w, h * .12), Paint()..color = const Color(0xFF0B0A09));
          c.drawRect(Rect.fromLTWH(0, h * .88, w, h * .12), Paint()..color = const Color(0xFF0B0A09));
          for (var x = 6.0; x < w; x += 14) {
            c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, h * .04, 7, 5), const Radius.circular(1.5)), Paint()..color = const Color(0xFFE9E1D2));
            c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, h * .92, 7, 5), const Radius.circular(1.5)), Paint()..color = const Color(0xFFE9E1D2));
          }
        } else if (t.overlay == VideoOverlay.soft) {
          c.drawRect(Rect.fromLTRB(w * .08, h * .06, w * .92, h * .8), dark);
          c.drawRect(Rect.fromLTRB(w * .3, h * .86, w * .7, h * .88), Paint()..color = t.ink.withValues(alpha: .5));
        } else if (t.overlay == VideoOverlay.vlog) {
          c.drawCircle(Offset(w * .12, h * .07), 3, Paint()..color = const Color(0xFFFF3B30));
          c.drawRect(Rect.fromLTRB(w * .2, h * .76, w * .8, h * .8), photo);
        } else if (t.overlay == VideoOverlay.none) {
          // Ba khung cắt gắt nối nhau.
          for (var k = 0; k < 3; k++) {
            c.drawRect(Rect.fromLTWH(w * .1 + k * w * .28, h * .3, w * .24, h * .4), k == 1 ? photo : dark);
          }
          final tick = Paint()..color = Colors.white.withValues(alpha: .7);
          for (var k = 0; k < 6; k++) {
            c.drawRect(Rect.fromLTWH(w * .1 + k * w * .14, h * .78, 2, k.isEven ? 12 : 6), tick);
          }
        } else if (t.overlay == VideoOverlay.beat) {
          final tp = TextPainter(text: TextSpan(text: t.title, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)), textDirection: TextDirection.ltr)..layout();
          tp.paint(c, Offset(w / 2 - tp.width / 2, h / 2 - tp.height / 2));
        }
      case VideoLayout.split:
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(w * .08, h * .08, w * .92, h * .49), const Radius.circular(4)), photo);
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(w * .08, h * .51, w * .92, h * .92), const Radius.circular(4)), dark);
      case VideoLayout.grid:
        c.drawRect(Rect.fromLTRB(w * .25, h * .07, w * .75, h * .1), Paint()..color = t.ink.withValues(alpha: .6));
        for (var k = 0; k < 4; k++) {
          final x = w * .07 + (k % 2) * w * .44, y = h * .16 + (k ~/ 2) * h * .4;
          c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w * .42, h * .38), const Radius.circular(4)), k.isEven ? dark : Paint()..color = t.thumbColors.last);
        }
      case VideoLayout.polaroid:
        for (var k = 0; k < 3; k++) {
          c.save();
          c.translate(w / 2 + (k - 1) * 8, h * .52 + (k - 1) * 6);
          c.rotate((k - 1) * .18);
          final card = Rect.fromCenter(center: Offset.zero, width: w * .62, height: w * .74);
          c.drawRect(card.shift(const Offset(0, 3)), Paint()..color = Colors.black.withValues(alpha: .12));
          c.drawRect(card, Paint()..color = Colors.white);
          c.drawRect(Rect.fromLTWH(card.left + 5, card.top + 5, card.width - 10, card.width - 10), Paint()..color = t.thumbColors.last);
          c.restore();
        }
      case VideoLayout.strip:
        c.drawRect(Rect.fromLTRB(w * .12, 0, w * .88, h), Paint()..color = const Color(0xFF0B0A09));
        for (var y = 4.0; y < h; y += 12) {
          c.drawRect(Rect.fromLTWH(w * .15, y, 5, 6), Paint()..color = const Color(0xFFE9E1D2));
          c.drawRect(Rect.fromLTWH(w * .85 - 5, y, 5, 6), Paint()..color = const Color(0xFFE9E1D2));
        }
        for (var k = 0; k < 3; k++) {
          c.drawRect(Rect.fromLTWH(w * .26, h * .06 + k * h * .32, w * .48, h * .27), k == 1 ? photo : dark);
        }
    }
  }

  @override
  bool shouldRepaint(_TemplateArt old) => old.t != t;
}

class _Section extends StatelessWidget {
  const _Section(this.title, this.children);
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tk.muted, letterSpacing: .3)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: children),
      ]),
    );
  }
}

class _LayoutTab extends StatelessWidget {
  const _LayoutTab();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), children: [
      _Section('Kiểu ghép', [
        for (final l in VideoLayout.values) PickChip(label: l.label, selected: s.layout == l, onTap: () => s.setLayout(l)),
      ]),
      _Section('Chuyển cảnh', [
        for (final t in VideoTransition.values) PickChip(label: t.label, selected: s.transition == t, onTap: () => s.setTransition(t)),
      ]),
      _Section('Nhịp đổi cảnh', [
        for (final (n, label) in const [(1, 'Mỗi phách'), (2, '2 phách'), (4, '1 ô nhịp'), (8, '2 ô nhịp')])
          PickChip(label: label, selected: s.effectiveBeats == n, onTap: () => s.setBeats(n)),
      ]),
      _Section('Khung', [
        for (final a in VideoAspect.values) PickChip(label: a.label, selected: s.aspect == a, onTap: () => s.setAspect(a)),
      ]),
      _Section('Bộ lọc màu', [
        for (var i = 0; i < filters.length; i++) PickChip(label: filters[i].name, selected: s.filter == i, onTap: () => s.setFilter(i)),
      ]),
      const _StyleParts(),
    ]);
  }
}

class _MusicTab extends StatelessWidget {
  const _MusicTab({required this.onRestart, required this.onPause});
  final VoidCallback onRestart, onPause;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    final tk = context.tk;
    final m = s.music;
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
    if (m == null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Chọn một video có bài nhạc bạn thích. App lấy tiếng làm nhạc nền và cắt cảnh theo nhịp.', textAlign: TextAlign.center, style: TextStyle(height: 1.45, color: tk.muted)),
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(220, 50), shape: const StadiumBorder()),
              onPressed: choose,
              icon: const Icon(Icons.video_library_outlined),
              label: const Text('Chọn video có nhạc'),
            ),
          ]),
        ),
      );
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8), children: [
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
      const SizedBox(height: 8),
      MusicWave(state: s, onDone: onRestart),
      const SizedBox(height: 6),
      Text('Nhạc bắt đầu từ ${_fmt1(m.offset)}. Chạm hoặc kéo trên sóng nhạc để đổi.', style: TextStyle(fontSize: 12, color: tk.muted)),
      Row(children: [
        Icon(Icons.volume_up_outlined, size: 20, color: tk.muted),
        Expanded(
          child: Slider(
            value: m.volume,
            activeColor: tk.accent,
            inactiveColor: tk.track,
            semanticFormatterCallback: (v) => 'Âm lượng ${(v * 100).round()}%',
            onChanged: s.setMusicVolume,
            onChangeEnd: (_) => onRestart(),
          ),
        ),
        SizedBox(width: 40, child: Text('${(m.volume * 100).round()}%', textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: tk.muted))),
      ]),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Khớp nhịp', style: TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text('Đổi cảnh đúng phách nhạc', style: TextStyle(fontSize: 12, color: tk.muted)),
        value: s.beatSync,
        activeThumbColor: tk.onAccent,
        activeTrackColor: tk.accent,
        onChanged: s.setBeatSync,
      ),
    ]);
  }
}

class _TextTab extends StatefulWidget {
  const _TextTab();
  @override
  State<_TextTab> createState() => _TextTabState();
}

class _TextTabState extends State<_TextTab> {
  late final TextEditingController _c;

  @override
  void initState() {
    super.initState();
    _c = TextEditingController(text: context.read<VideoState>().title);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    final tk = context.tk;
    if (_c.text != s.title && !FocusScope.of(context).hasFocus) _c.text = s.title;
    final st = s.style;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), children: [
      Row(children: [
        Expanded(
          child: TextField(
            controller: _c,
            maxLength: 40,
            decoration: InputDecoration(
              labelText: 'Tiêu đề',
              hintText: 'vd. một ngày ở Đà Lạt',
              filled: true,
              fillColor: tk.sunk,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            ),
            onChanged: s.setTitle,
          ),
        ),
        const SizedBox(width: 8),
        Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Switch.adaptive(value: st.showTitle, activeThumbColor: tk.onAccent, activeTrackColor: tk.accent, onChanged: (v) => s.editStyle((x) => x.showTitle = v)),
        ),
      ]),
      _Section('Phông chữ', [
        PickChip(label: 'Theo mẫu', selected: st.font == null, onTap: () => s.editStyle((x) => x.font = null)),
        for (var i = 0; i < videoFonts.length; i++)
          PickChip(label: videoFonts[i].label, selected: st.font == i, onTap: () => s.editStyle((x) => x.font = i)),
      ]),
      _Section('Màu chữ', [
        PickChip(label: 'Theo mẫu', selected: st.titleColor == null, onTap: () => s.editStyle((x) => x.titleColor = null)),
        for (final c in videoInkColors) _Swatch(color: c, selected: st.titleColor == c, onTap: () => s.editStyle((x) => x.titleColor = c)),
      ]),
      _Section('Vị trí tiêu đề', [
        for (final p in TitlePos.values) PickChip(label: p.label, selected: st.titlePos == p, onTap: () => s.editStyle((x) => x.titlePos = p)),
      ]),
      Text('Cỡ chữ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tk.muted)),
      Slider(value: st.titleScale, min: .5, max: 1.8, activeColor: tk.accent, inactiveColor: tk.track, onChanged: (v) => s.editStyle((x) => x.titleScale = v)),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Hiện ngày', style: TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(vnDate(s.date), style: TextStyle(fontSize: 12, color: tk.muted)),
        value: s.showDate,
        activeThumbColor: tk.onAccent, activeTrackColor: tk.accent,
        onChanged: s.setShowDate,
      ),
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
      const SizedBox(height: 8),
      Text('Chú thích riêng cho từng ảnh, clip: vào Timeline, chọn cảnh rồi bấm Chỉnh.', style: TextStyle(fontSize: 12, color: tk.muted)),
    ]);
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.selected, required this.onTap});
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: selected ? tk.accent : tk.border, width: selected ? 3 : 1.2),
        ),
      ),
    );
  }
}

/// Thành phần và hiệu ứng của mẫu: bật / tắt, mức độ, màu nền.
class _StyleParts extends StatelessWidget {
  const _StyleParts();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    final st = s.style;
    final tk = context.tk;
    final o = s.template.overlay;
    Widget sw(String title, bool v, void Function(bool) f) => SwitchListTile.adaptive(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          value: v,
          activeThumbColor: tk.onAccent, activeTrackColor: tk.accent,
          onChanged: (x) => s.editStyle((y) => f(x)),
        );
    Widget slider(String title, double v, void Function(double) f) => Row(children: [
          SizedBox(width: 110, child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
          Expanded(child: Slider(value: v, activeColor: tk.accent, inactiveColor: tk.track, onChanged: (x) => s.editStyle((y) => f(x)))),
        ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text('Thành phần mẫu', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tk.muted, letterSpacing: .3))),
        TextButton(onPressed: s.resetStyle, child: const Text('Về mặc định')),
      ]),
      if (o == VideoOverlay.vlog) sw('REC và giờ', st.showRec, (v) => st.showRec = v),
      if (o == VideoOverlay.film) sw('Viền phim', st.showFrame, (v) => st.showFrame = v),
      if (o == VideoOverlay.film) sw('Dấu ngày màu cam', st.showStamp, (v) => st.showStamp = v),
      if (o == VideoOverlay.soft) sw('Viền trắng', st.showFrame, (v) => st.showFrame = v),
      sw('Chớp sáng theo phách mạnh', st.flash, (v) => st.flash = v),
      sw('Nhún theo phách', st.punch, (v) => st.punch = v),
      slider('Chuyển động', st.kenBurns, (v) => st.kenBurns = v),
      if (o == VideoOverlay.film) slider('Hạt film', st.grain, (v) => st.grain = v),
      const SizedBox(height: 6),
      _Section('Màu nền', [
        for (final c in videoBackgrounds) _Swatch(color: c, selected: st.background == c, onTap: () => s.editStyle((x) => x.background = c)),
      ]),
    ]);
  }
}

void _editItem(BuildContext context, VideoState s, MediaItem m) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ChangeNotifierProvider.value(value: s, child: _ItemSheet(item: m)),
    );

class _TimelineTab extends StatelessWidget {
  const _TimelineTab({required this.time, required this.onSeek, required this.onPause});
  final ValueNotifier<double> time;
  final ValueChanged<double> onSeek;
  final VoidCallback onPause;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    final tk = context.tk;
    final m = s.picked;
    final free = s.layout == VideoLayout.single;
    Future<void> add() async {
      onPause();
      final p = await pickVideoMedia();
      if (p.isEmpty) return;
      // Thêm ngay sau cảnh đang chọn, không chọn gì thì thêm vào cuối.
      await s.addMedia(p, at: m == null ? null : s.items.indexOf(m) + 1);
    }

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
        child: Row(children: [
          _Act(Icons.undo, 'Hoàn tác', s.canUndo ? s.undo : null),
          _Act(Icons.redo, 'Làm lại', s.canRedo ? s.redo : null),
          if (free)
            _Act(Icons.content_cut, 'Tách', s.items.isEmpty ? null : () {
              onPause();
              if (!s.splitAt(time.value)) {
                showSereneMessage(context, 'Đưa vạch phát vào giữa cảnh rồi bấm Tách.');
              }
            }),
          _Act(Icons.copy_all_outlined, 'Nhân đôi', m == null ? null : () => s.duplicate(m)),
          _Act(Icons.tune, 'Chỉnh', m == null ? null : () {
            onPause();
            _editItem(context, s, m);
          }),
          _Act(Icons.delete_outline, 'Xóa', m == null ? null : () => s.removeItem(m)),
          _Act(Icons.add_circle, 'Thêm', add, strong: true),
        ]),
      ),
      Expanded(
        child: s.items.isEmpty
            ? Center(child: Text(s.preparing ? 'Đang mở…' : 'Chưa có cảnh nào. Bấm Thêm để chọn ảnh, clip.', style: TextStyle(color: tk.muted)))
            : free
                ? Column(children: [
                    Expanded(child: VideoTimeline(state: s, time: time, onSeek: onSeek, onPause: onPause)),
                    SizedBox(
                      height: 18,
                      child: Text(
                        m == null ? 'Chạm một cảnh để cắt, giữ và kéo để đổi chỗ' : 'Kéo hai mép để cắt · vạch giữa là chỗ sẽ tách',
                        maxLines: 1,
                        style: TextStyle(fontSize: 11, color: tk.muted),
                      ),
                    ),
                  ])
                : _GroupedItems(state: s),
      ),
    ]);
  }
}

/// Nút trên thanh công cụ timeline.
class _Act extends StatelessWidget {
  const _Act(this.icon, this.label, this.onTap, {this.strong = false});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final color = onTap == null ? tk.muted.withValues(alpha: .4) : (strong ? tk.accent : tk.text);
    return Expanded(
      child: Semantics(
        button: true,
        enabled: onTap != null,
        child: InkResponse(
          radius: 28,
          onTap: onTap,
          child: SizedBox(
            height: 46,
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 21, color: color),
              const SizedBox(height: 2),
              FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w500, color: color))),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Kiểu ghép nhiều ảnh mỗi cảnh: xếp thứ tự ảnh, clip; muốn cắt từng cảnh thì chuyển sang "Từng cảnh".
class _GroupedItems extends StatelessWidget {
  const _GroupedItems({required this.state});
  final VideoState state;

  @override
  Widget build(BuildContext context) {
    final s = state;
    final tk = context.tk;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
        child: Row(children: [
          Expanded(child: Text('Kiểu ${s.layout.label} ghép nhiều ảnh chung khung. Giữ và kéo để đổi thứ tự.', maxLines: 2, style: TextStyle(fontSize: 12, color: tk.muted))),
          TextButton(onPressed: () => s.setLayout(VideoLayout.single), child: const Text('Cắt từng cảnh')),
        ]),
      ),
      Expanded(
        child: ReorderableListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
          itemCount: s.items.length,
          onReorder: s.reorder,
          itemBuilder: (context, i) {
            final m = s.items[i];
            final cover = m.cover;
            return Padding(
              key: ObjectKey(m),
              padding: const EdgeInsets.only(right: 8),
              child: GestureDetector(
                onTap: () => s.pick(s.picked == m ? null : m),
                child: Container(
                  width: 84,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: s.picked == m ? tk.accent : Colors.transparent, width: 3)),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: cover == null ? ColoredBox(color: tk.sunk) : RawImage(image: cover, fit: BoxFit.cover),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ]);
  }
}

/// Chỉnh riêng một ảnh / clip: đoạn dùng, độ dài cảnh, điểm lấy khung, chú thích.
class _ItemSheet extends StatefulWidget {
  const _ItemSheet({required this.item});
  final MediaItem item;
  @override
  State<_ItemSheet> createState() => _ItemSheetState();
}

class _ItemSheetState extends State<_ItemSheet> {
  late final TextEditingController _c = TextEditingController(text: widget.item.caption);
  double? _show; // giây trong clip đang xem khi kéo mép

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _byBeats(VideoState s, int? n) => s.editItem(widget.item, (x) {
        x.beats = n;
        x.length = null;
      });

  @override
  Widget build(BuildContext context) {
    final s = context.watch<VideoState>();
    final tk = context.tk;
    final m = widget.item;
    final cover = m.cover;
    final len = s.secondsOf(m);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(m.isVideo ? 'Chỉnh clip' : 'Chỉnh ảnh', style: serifTitle(context, size: 18)),
            const SizedBox(height: 12),
            if (cover != null)
              Center(
                child: SizedBox(
                  height: 200,
                  child: AspectRatio(
                    aspectRatio: cover.width / cover.height,
                    child: LayoutBuilder(builder: (context, c) {
                      void set(Offset p) => s.editItem(m, (x) {
                            x.focusX = (p.dx / c.maxWidth * 2 - 1).clamp(-1.0, 1.0);
                            x.focusY = (p.dy / c.maxHeight * 2 - 1).clamp(-1.0, 1.0);
                          });
                      return GestureDetector(
                        onTapDown: (d) => set(d.localPosition),
                        onPanUpdate: (d) => set(d.localPosition),
                        child: Stack(fit: StackFit.expand, children: [
                          ClipRRect(borderRadius: BorderRadius.circular(12), child: ListenableBuilder(listenable: s.repaint, builder: (context, child) => RawImage(image: m.isVideo ? m.source.frame(_show ?? m.start) : cover, fit: BoxFit.cover))),
                          Positioned(
                            left: (m.focusX + 1) / 2 * c.maxWidth - 14,
                            top: (m.focusY + 1) / 2 * c.maxHeight - 14,
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 3), boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 6)]),
                            ),
                          ),
                        ]),
                      );
                    }),
                  ),
                ),
              ),
            const SizedBox(height: 6),
            Text('Chạm hoặc kéo trên ảnh để chọn phần giữ trong khung', textAlign: TextAlign.center, style: TextStyle(fontSize: 11.5, color: tk.muted)),
            const SizedBox(height: 14),
            if (m.isVideo && m.source.total > 0) ...[
              Text('Đoạn dùng: ${_fmt1(m.start)} đến ${_fmt1(m.start + len)}', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tk.text)),
              Text('Clip dài ${_fmt1(m.source.total)}, đang lấy ${len.toStringAsFixed(1)} giây. Kéo hai mép để chọn đoạn, kéo ở giữa để dời.', style: TextStyle(fontSize: 12, color: tk.muted)),
              const SizedBox(height: 8),
              RangeTrim(state: s, item: m, onShow: (t) => setState(() => _show = t)),
              const SizedBox(height: 14),
            ] else ...[
              Text('Hiện trong ${len.toStringAsFixed(1)} giây', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tk.text)),
              Slider(value: len.clamp(minShotSeconds, 12), min: minShotSeconds, max: 12, activeColor: tk.accent, inactiveColor: tk.track, onChanged: (v) => s.setLength(m, v)),
            ],
            _Section('Hoặc theo nhịp nhạc', [
              PickChip(label: 'Tự động', selected: m.beats == null && m.length == null, onTap: () => _byBeats(s, null)),
              for (final (n, label) in const [(1, '1 phách'), (2, '2 phách'), (4, '4 phách'), (8, '8 phách')])
                PickChip(label: label, selected: m.beats == n, onTap: () => _byBeats(s, n)),
            ]),
            TextField(
              controller: _c,
              maxLength: 60,
              decoration: InputDecoration(
                labelText: 'Chú thích',
                hintText: 'vd. cà phê sáng',
                filled: true,
                fillColor: tk.sunk,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
              ),
              onChanged: (v) => s.editItem(m, (x) => x.caption = v),
            ),
            const SizedBox(height: 8),
            Row(children: [
              TextButton(
                onPressed: () {
                  _c.clear();
                  s.editItem(m, (x) {
                    x.caption = '';
                    x.beats = null;
                    x.length = null;
                    x.focusX = 0;
                    x.focusY = 0;
                    x.start = 0;
                  });
                },
                child: const Text('Đặt lại'),
              ),
              const Spacer(),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, shape: const StadiumBorder()),
                onPressed: () => Navigator.pop(context),
                child: const Text('Xong'),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

// ---------------- Xuất ----------------

class _ExportSheet extends StatelessWidget {
  const _ExportSheet();

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    Widget opt(int v, String title, String sub, IconData icon) => ListTile(
          leading: CircleAvatar(backgroundColor: tk.sunk, child: Icon(icon, color: tk.accent)),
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
  bool _saved = false;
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
    return SafeArea(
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
            style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size.fromHeight(50), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
            onPressed: _saved ? null : _save,
            icon: Icon(_saved ? Icons.done : Icons.download_rounded),
            label: Text(_saved ? 'Đã lưu' : (Platform.isWindows ? 'Lưu vào thư mục Video' : 'Lưu vào Ảnh')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
            onPressed: () async {
              if (Platform.isWindows && _savedTo != null) {
                await Process.run('explorer', ['/select,', _savedTo!]);
                return;
              }
              final box = context.findRenderObject() as RenderBox?;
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
    );
  }
}
