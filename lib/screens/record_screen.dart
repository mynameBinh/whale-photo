import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';
import '../video/capture.dart';
import '../video/project_store.dart';
import '../widgets/common.dart';
import 'video_editor.dart';
import '../widgets/ic.dart';

/// Mở màn quay. Quay xong thì các đoạn vào daily của ngày hôm đó và mở nó ra chỉnh.
/// True khi có làm gì đó (quay hoặc chọn clip).
Future<bool> recordVideo(BuildContext context) async {
  final nav = Navigator.of(context);
  final takes = await nav.push<List<Recorded>>(PageRouteBuilder(
    pageBuilder: (_, __, ___) => const RecordScreen(),
    transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    transitionDuration: const Duration(milliseconds: 220),
  ));
  if (takes == null) return false;
  if (takes.isEmpty) {
    // Không có camera: chọn clip sẵn có.
    if (nav.mounted) await newVideoProject(nav.context);
    return false;
  }
  final id = await VideoProjects.dailyOf(takes.first.at, more: takes.length);
  await nav.push(MaterialPageRoute<void>(builder: (_) => VideoEditorScreen(projectId: id, recorded: takes)));
  return true;
}

/// Đỏ báo đang quay, giống nhau ở mọi theme.
const _red = Color(0xFFFF3B30);

class _Take {
  _Take(this.path, this.at, this.seconds);
  final String path;
  final DateTime at;
  final double seconds;
}

/// Quay video ngắn nhiều đoạn. Chạm nút đỏ để quay rồi chạm lần nữa để dừng, hoặc giữ nút khi đang quay.
class RecordScreen extends StatefulWidget {
  const RecordScreen({super.key});
  @override
  State<RecordScreen> createState() => _RecordScreenState();
}

class _RecordScreenState extends State<RecordScreen> with SingleTickerProviderStateMixin {
  final _cam = newCapture();
  final _takes = <_Take>[];
  late final AppLifecycleListener _life;
  late final _clock = createTicker((_) => _tick());
  final _run = Stopwatch();
  final _live = ValueNotifier<double>(0);

  bool _ready = false, _front = false, _torch = false, _grid = false, _ghost = true, _recording = false, _leaving = false, _toldMute = false, _opening = false, _away = false;
  String? _problem;
  int _limit = 60, _delay = 0, _count = 0;
  double _zoom = 1, _zoomFrom = 1;
  ui.Image? _last;
  bool _phone = true, _lying = false;
  Offset? _focus;
  Timer? _counting, _focusOff;

  /// Mở, bắt đầu, dừng chạy lần lượt: bấm nhanh mấy cũng không giẫm lên nhau.
  Future<void> _queue = Future.value();
  Future<void> _then(Future<void> Function() f) => _queue = _queue.catchError((_) {}).then((_) => f());

  double get _taken => _takes.fold(0, (a, t) => a + t.seconds);
  double get _left => _limit - _taken;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _life = AppLifecycleListener(
      // Có cuộc gọi hoặc rời app: giữ đoạn đang quay, trả camera cho máy.
      onInactive: () {
        // Hộp thoại xin quyền camera cũng làm app tạm dừng: đang mở thì cứ để mở tiếp.
        if (defaultTargetPlatform == TargetPlatform.windows || _opening) return;
        _away = true;
        _cancelCount();
        _stop();
        _then(() async {
          if (mounted) setState(() => _ready = false);
          await _cam.close();
        });
      },
      onResume: () {
        if (!_away) return;
        _away = false;
        _open();
      },
    );
    _open();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    _phone = size.shortestSide < 600;
    _lying = size.width > size.height;
    if (!_recording) _freeTurn();
  }

  /// Màn quay xoay theo máy; đang quay thì đứng yên để hình không lật giữa đoạn.
  void _freeTurn() => SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  void _holdTurn() => SystemChrome.setPreferredOrientations(_lying ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : const [DeviceOrientation.portraitUp]);

  @override
  void dispose() {
    SystemChrome.setPreferredOrientations(_phone ? const [DeviceOrientation.portraitUp] : const []);
    _life.dispose();
    _clock.dispose();
    _counting?.cancel();
    _focusOff?.cancel();
    _live.dispose();
    _last?.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _then(_cam.close);
    // Thoát mà không dùng: không để lại đoạn nào trong máy.
    if (!_leaving) {
      for (final t in _takes) {
        File(t.path).delete().ignore();
      }
    }
    super.dispose();
  }

  Future<void> _open() => _then(() async {
        if (!mounted) return;
        _opening = true;
        setState(() {
          _ready = false;
          _problem = null;
        });
        try {
          await _cam.open(front: _front);
          if (!mounted) return await _cam.close();
          _zoom = 1.0.clamp(_cam.zoomRange.$1, _cam.zoomRange.$2);
          _torch = false;
          setState(() => _ready = true);
          if (!_cam.hasSound && !_toldMute) {
            _toldMute = true;
            _say('Chưa được phép dùng micrô nên video sẽ không có tiếng.');
          }
        } on CaptureProblem catch (e) {
          if (mounted) setState(() => _problem = e.message);
        } catch (_) {
          if (mounted) setState(() => _problem = 'Không mở được camera.');
        } finally {
          _opening = false;
        }
      });

  void _say(String t) => showSereneMessage(context, t);

  // ── Quay ──
  void _press() {
    if (_count > 0) return _cancelCount();
    if (_recording) return;
    if (_left < .5) return _say('Đã đủ $_limit giây. Xóa bớt đoạn cuối hoặc bấm Tiếp.');
    if (_delay == 0) {
      _start();
      return;
    }
    setState(() => _count = _delay);
    HapticFeedback.selectionClick();
    _counting = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() => _count--);
      HapticFeedback.selectionClick();
      if (_count <= 0) {
        t.cancel();
        _start();
      }
    });
  }

  void _cancelCount() {
    _counting?.cancel();
    if (_count > 0) setState(() => _count = 0);
  }

  DateTime _at = DateTime.now();

  void _start() {
    if (!_ready || _recording) return;
    setState(() => _recording = true);
    _holdTurn();
    HapticFeedback.mediumImpact();
    _then(() async {
      try {
        await _cam.start();
        _at = DateTime.now();
        _live.value = 0;
        _run
          ..reset()
          ..start();
        if (mounted && !_clock.isActive) _clock.start();
      } catch (_) {
        if (!mounted) return;
        setState(() => _recording = false);
        _freeTurn();
        _say('Chưa quay được. Thử lại nhé.');
      }
    });
  }

  void _tick() {
    _live.value = _run.elapsedMicroseconds / 1e6;
    if (_live.value >= _left) _stop();
  }

  void _stop() {
    if (!_recording) return;
    setState(() => _recording = false);
    HapticFeedback.mediumImpact();
    _then(() async {
      if (!_run.isRunning) return;
      _run.stop();
      if (_clock.isActive) _clock.stop();
      final seconds = _run.elapsedMicroseconds / 1e6;
      try {
        final path = await _cam.stop();
        if (seconds < .3 || !mounted) {
          File(path).delete().ignore();
          return;
        }
        setState(() => _takes.add(_Take(path, _at, seconds)));
        _live.value = 0;
        unawaited(_ghostOf(path));
      } catch (_) {
        if (mounted) _say('Đoạn vừa rồi chưa lưu được.');
      } finally {
        if (mounted && !_recording) _freeTurn();
      }
    });
  }

  Future<void> _ghostOf(String? path) async {
    final im = path == null ? null : await lastFrame(path);
    if (!mounted) return im?.dispose();
    final old = _last;
    setState(() => _last = im);
    old?.dispose();
  }

  DateTime _downAt = DateTime.now();
  bool _startedNow = false;

  void _down() {
    _startedNow = !_recording && _count == 0;
    _downAt = DateTime.now();
    if (_startedNow) _press();
  }

  void _up() {
    // Giữ nút: nhả tay là dừng. Chạm nhanh: quay tiếp tới lần chạm sau.
    final held = DateTime.now().difference(_downAt) > const Duration(milliseconds: 450);
    if (!_startedNow) {
      _count > 0 ? _cancelCount() : _stop();
    } else if (held && _recording) {
      _stop();
    }
  }

  void _dropLast() {
    if (_takes.isEmpty || _recording) return;
    final t = _takes.removeLast();
    File(t.path).delete().ignore();
    HapticFeedback.selectionClick();
    setState(() {});
    _ghostOf(_takes.isEmpty ? null : _takes.last.path);
  }

  Future<void> _done() async {
    _cancelCount();
    _stop();
    await _queue;
    if (!mounted || _takes.isEmpty) return;
    _leaving = true;
    Navigator.of(context).pop<List<Recorded>>([for (final t in _takes) (path: t.path, at: t.at, seconds: t.seconds)]);
  }

  Future<void> _close() async {
    _cancelCount();
    _stop();
    await _queue;
    if (!mounted) return;
    if (_takes.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (x) => AlertDialog(
          title: const Text('Bỏ các đoạn vừa quay?'),
          content: Text('${_takes.length} đoạn, ${_taken.round()} giây sẽ bị xóa.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Quay tiếp')),
            FilledButton(style: FilledButton.styleFrom(backgroundColor: x.tk.danger), onPressed: () => Navigator.pop(x, true), child: const Text('Bỏ')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    Navigator.of(context).pop();
  }

  void _setZoom(double z) {
    final (lo, hi) = _cam.zoomRange;
    setState(() => _zoom = z.clamp(lo, hi));
    _cam.setZoom(_zoom).ignore();
  }

  /// Bấm một mốc tiêu cự: phóng trong ống kính đang dùng, hoặc đổi sang ống kính góc rộng, tele.
  void _pickStop(double z) {
    HapticFeedback.selectionClick();
    if (!_cam.otherLens(z)) return _setZoom(z);
    if (_recording) return;
    _then(() async {
      if (!mounted || !_ready) return;
      setState(() {
        _ready = false;
        _zoom = z;
      });
      try {
        await _cam.useLens(z);
        _torch = false;
        if (mounted) setState(() => _ready = true);
      } catch (_) {
        // Xếp sau việc này, không chờ ở đây.
        unawaited(_open());
      }
    });
  }

  void _focusAt(TapUpDetails d, Size size) {
    setState(() => _focus = d.localPosition);
    _cam.focus(Offset(d.localPosition.dx / size.width, d.localPosition.dy / size.height)).ignore();
    _focusOff?.cancel();
    _focusOff = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) setState(() => _focus = null);
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (done, _) {
          if (!done) _close();
        },
        child: Scaffold(
          backgroundColor: context.tk.bg,
          body: _problem != null ? _failed(context) : _camera(context),
        ),
      );

  Widget _failed(BuildContext context) => SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Ic.videoCameraSlash, color: context.tk.muted, size: 48),
              const SizedBox(height: 14),
              Text(_problem!, textAlign: TextAlign.center, style: TextStyle(color: context.tk.text, height: 1.5)),
              const SizedBox(height: 20),
              FilledButton(onPressed: _open, child: const Text('Thử lại')),
              const SizedBox(height: 8),
              TextButton(onPressed: () => Navigator.of(context).pop(const <Recorded>[]), child: const Text('Chọn clip có sẵn')),
              TextButton(style: TextButton.styleFrom(foregroundColor: context.tk.muted), onPressed: () => Navigator.of(context).pop(), child: const Text('Quay lại')),
            ]),
          ),
        ),
      );

  Widget _camera(BuildContext context) {
    final busy = _recording || _count > 0;
    final ghost = _last != null && (_last!.width > _last!.height) == _lying;
    final view = Center(child: AspectRatio(aspectRatio: _lying ? 16 / 9 : 9 / 16, child: _viewfinder(busy, ghost)));
    return SafeArea(child: _lying ? _across(view, busy) : _upright(view, busy));
  }

  /// Khung ngắm: đúng tỉ lệ video sẽ quay, bo góc, viền theo theme, đang quay thì viền đỏ.
  Widget _viewfinder(bool busy, bool ghost) {
    final tk = context.tk;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: _recording ? _red : tk.panel,
        borderRadius: BorderRadius.circular(kRadius + 3),
        boxShadow: [BoxShadow(color: (tk.isDark ? Colors.black : tk.second).withValues(alpha: tk.isDark ? .45 : .22), blurRadius: 26, offset: const Offset(0, 10))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(kRadius),
        child: Stack(fit: StackFit.expand, children: [
          ColoredBox(color: tk.photo),
          if (_ready)
            LayoutBuilder(builder: (context, box) {
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) => _focusAt(d, box.biggest),
                onDoubleTap: busy ? null : _flip,
                onScaleStart: (_) => _zoomFrom = _zoom,
                onScaleUpdate: (d) {
                  if (d.pointerCount > 1) _setZoom(_zoomFrom * d.scale);
                },
                child: ClipRect(child: FittedBox(fit: BoxFit.cover, child: SizedBox(width: 360, child: _cam.preview()))),
              );
            })
          else
            Center(child: CircularProgressIndicator(color: tk.accent)),
          // Khung cuối đoạn trước, mờ mờ, để đứng đúng chỗ rồi quay tiếp.
          if (_ghost && ghost && !_recording) IgnorePointer(child: Opacity(opacity: .32, child: RawImage(image: _last, fit: BoxFit.cover))),
          if (_grid) const IgnorePointer(child: CustomPaint(painter: _GridPainter())),
          if (_focus case final f?)
            Positioned(
              left: f.dx - 32,
              top: f.dy - 32,
              child: IgnorePointer(child: Container(width: 64, height: 64, decoration: BoxDecoration(border: Border.all(color: tk.accent, width: 2), borderRadius: BorderRadius.circular(kRadius)))),
            ),
          if (_count > 0) IgnorePointer(child: Center(child: Text('$_count', style: const TextStyle(color: Colors.white, fontSize: 120, fontWeight: FontWeight.w800, shadows: [Shadow(blurRadius: 24)])))),
          Positioned(left: 8, top: 8, child: _Glass(child: _Tool(Ic.x, 'Đóng', _close))),
          Positioned(right: 8, top: 8, left: _lying ? 64 : null, bottom: _lying ? null : 64, child: Align(alignment: Alignment.topRight, child: _tools(busy, ghost))),
          Positioned(left: 60, right: 60, top: 14, child: Align(alignment: _lying ? Alignment.topLeft : Alignment.topCenter, child: _counter())),
          Positioned(left: 8, right: 8, bottom: 10, child: _lenses()),
        ]),
      ),
    );
  }

  /// Cầm dọc: thời lượng và nút quay nằm dưới khung ngắm.
  Widget _upright(Widget view, bool busy) => Column(children: [
        Expanded(child: Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 14), child: view)),
        SizedBox(height: 40, child: Center(child: busy ? null : _limits(Axis.horizontal))),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
          child: Row(children: [
            Expanded(child: Align(alignment: Alignment.centerLeft, child: _eraser(busy))),
            _shutter(),
            Expanded(child: Align(alignment: Alignment.centerRight, child: _next(busy))),
          ]),
        ),
      ]);

  /// Cầm ngang: nút quay bên phải, ngay dưới ngón cái.
  Widget _across(Widget view, bool busy) => Row(children: [
        Expanded(child: Padding(padding: const EdgeInsets.fromLTRB(12, 10, 6, 10), child: view)),
        SizedBox(
          width: 116,
          child: Column(children: [
            Expanded(child: Center(child: _next(busy) ?? (busy ? null : _limits(Axis.vertical)))),
            _shutter(),
            Expanded(child: Center(child: _eraser(busy))),
          ]),
        ),
        const SizedBox(width: 4),
      ]);

  /// Đã quay được bao lâu: chỉ hiện khi đang quay hoặc đã có đoạn.
  Widget _counter() {
    if (!_recording && _takes.isEmpty) return const SizedBox.shrink();
    final tk = context.tk;
    String say(double v) => '${v ~/ 60}:${(v.floor() % 60).toString().padLeft(2, '0')}';
    return _Glass(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (_recording) Container(width: 8, height: 8, margin: const EdgeInsets.only(right: 6), decoration: BoxDecoration(color: _red, shape: BoxShape.circle)),
          ValueListenableBuilder(
            valueListenable: _live,
            builder: (context, v, _) => Text.rich(
              TextSpan(text: say(_taken + (_recording ? v : 0)), children: [TextSpan(text: ' / ${say(_limit.toDouble())}', style: TextStyle(color: tk.muted, fontWeight: FontWeight.w600))]),
              style: TextStyle(color: tk.text, fontSize: 13, height: 1.2, fontWeight: FontWeight.w800, fontFeatures: const [ui.FontFeature.tabularFigures()]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _tools(bool busy, bool ghost) => AnimatedOpacity(
        duration: const Duration(milliseconds: 160),
        opacity: busy ? 0 : 1,
        child: IgnorePointer(
          ignoring: busy,
          child: _Glass(
            child: SingleChildScrollView(
              scrollDirection: _lying ? Axis.horizontal : Axis.vertical,
              child: Flex(direction: _lying ? Axis.horizontal : Axis.vertical, mainAxisSize: MainAxisSize.min, children: [
                if (_ready && _cam.canFlip) _Tool(Ic.cameraRotate, 'Đổi camera', _flip),
                if (_ready && _cam.hasTorch)
                  _Tool(_torch ? Ic.lightning : Ic.lightningSlash, 'Đèn', () {
                    setState(() => _torch = !_torch);
                    _cam.setTorch(_torch).ignore();
                  }, on: _torch),
                _Tool(Ic.timer, 'Hẹn giờ', () => setState(() => _delay = switch (_delay) { 0 => 3, 3 => 10, _ => 0 }), on: _delay > 0, value: _delay > 0 ? '$_delay' : null),
                _Tool(Ic.gridNine, 'Lưới', () => setState(() => _grid = !_grid), on: _grid),
                if (ghost) _Tool(Ic.stackSimple, 'Khớp cảnh', () => setState(() => _ghost = !_ghost), on: _ghost),
              ]),
            ),
          ),
        ),
      );

  /// Hàng ống kính: mốc đang dùng hiện đúng mức phóng hiện tại.
  Widget _lenses() {
    final stops = _cam.stops;
    if (stops.length < 2) return const SizedBox.shrink();
    final tk = context.tk;
    var now = 0;
    for (final (i, z) in stops.indexed) {
      if (z <= _zoom + .06) now = i;
    }
    String say(double z) => z < 1 ? '.${(z * 10).round()}' : (z == z.roundToDouble() ? '${z.round()}' : z.toStringAsFixed(1));
    return Center(
      child: _Glass(
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final (i, z) in stops.indexed)
            Semantics(
              button: true,
              selected: i == now,
              label: 'Tiêu cự ${say(i == now ? _zoom : z)}',
              excludeSemantics: true,
              child: GestureDetector(
                key: ValueKey('zoom$z'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _pickStop(z),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 46,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: i == now ? tk.accent : tk.accent.withValues(alpha: 0), borderRadius: BorderRadius.circular(kRadius)),
                  child: Opacity(
                    // Đang quay thì không đổi được sang ống kính khác.
                    opacity: _recording && _cam.otherLens(z) ? .35 : 1,
                    child: Text(i == now ? '${say(double.parse(_zoom.toStringAsFixed(1)))}x' : say(z), style: TextStyle(color: i == now ? tk.onAccent : tk.text, fontSize: 13, fontWeight: i == now ? FontWeight.w800 : FontWeight.w600)),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _limits(Axis way) {
    final tk = context.tk;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
      child: Flex(direction: way, mainAxisSize: MainAxisSize.min, children: [
        for (final (v, label) in const [(15, '15 giây'), (60, '1 phút'), (180, '3 phút')])
          if (v >= _taken)
            Semantics(
              button: true,
              selected: _limit == v,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _limit = v);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 78,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _limit == v ? tk.panel : tk.panel.withValues(alpha: 0),
                    borderRadius: BorderRadius.circular(kRadius - 3),
                    boxShadow: [if (_limit == v) const BoxShadow(color: Color(0x1F000000), blurRadius: 6, offset: Offset(0, 1))],
                  ),
                  child: Text(label, style: TextStyle(color: _limit == v ? tk.accent : tk.muted, fontSize: 13, fontWeight: _limit == v ? FontWeight.w800 : FontWeight.w600)),
                ),
              ),
            ),
      ]),
    );
  }

  Widget? _eraser(bool busy) => _takes.isEmpty || busy
      ? null
      : IconButton.filled(
          tooltip: 'Xóa đoạn',
          style: IconButton.styleFrom(backgroundColor: context.tk.sunk, foregroundColor: context.tk.text, fixedSize: const Size.square(52), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius))),
          onPressed: _dropLast,
          icon: const Icon(Ic.backspace, size: 25),
        );

  Widget? _next(bool busy) => _takes.isEmpty || busy ? null : FilledButton(style: FilledButton.styleFrom(backgroundColor: context.tk.accent, foregroundColor: context.tk.onAccent, minimumSize: const Size(84, 52)), onPressed: _done, child: const Text('Tiếp'));

  /// Nút quay: vòng ngoài chạy theo thời lượng, mỗi đoạn một khúc.
  Widget _shutter() {
    final tk = context.tk;
    return Semantics(
      button: true,
      label: _recording ? 'Dừng quay' : 'Quay',
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => _down(),
        onPointerUp: (_) => _up(),
        onPointerCancel: (_) => _up(),
        child: SizedBox.square(
          dimension: 92,
          child: ValueListenableBuilder(
            valueListenable: _live,
            builder: (context, v, core) => CustomPaint(painter: _RingPainter([for (final t in _takes) t.seconds], _recording ? v : 0, _limit.toDouble(), tk.accent, tk.accent.withValues(alpha: .22)), child: core),
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                width: _recording ? 36 : 70,
                height: _recording ? 36 : 70,
                decoration: BoxDecoration(
                  color: (_recording ? _red : tk.accent).withValues(alpha: _ready ? 1 : .4),
                  borderRadius: BorderRadius.circular(_recording ? kRadius : 35),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _flip() {
    if (!_cam.canFlip || _recording) return;
    HapticFeedback.selectionClick();
    _front = !_front;
    _open();
  }
}

/// Nền của các nút đặt trên khung ngắm: cùng màu với dock của app.
class _Glass extends StatelessWidget {
  const _Glass({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: context.tk.panel.withValues(alpha: .9),
          borderRadius: BorderRadius.circular(kRadius),
          boxShadow: const [BoxShadow(color: Color(0x26000000), blurRadius: 10, offset: Offset(0, 3))],
        ),
        child: ClipRRect(borderRadius: BorderRadius.circular(kRadius), child: child),
      );
}

class _Tool extends StatelessWidget {
  const _Tool(this.icon, this.label, this.onTap, {this.on = false, this.value});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool on;

  /// Số nhỏ ở góc: hẹn giờ mấy giây.
  final String? value;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, color = on ? tk.accent : tk.text;
    return Semantics(
      button: true,
      selected: on,
      value: value,
      child: Tooltip(
        message: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Container(
            width: 44,
            height: 44,
            color: on ? tk.accent.withValues(alpha: .14) : null,
            child: Stack(alignment: Alignment.center, children: [
              Icon(icon, color: color, size: 25),
              if (value != null) Positioned(right: 4, bottom: 3, child: Text(value!, style: TextStyle(color: color, fontSize: 10.5, height: 1, fontWeight: FontWeight.w800))),
            ]),
          ),
        ),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter();
  @override
  void paint(Canvas c, Size s) {
    final p = Paint()..color = const Color(0x66FFFFFF);
    for (final k in const [1 / 3, 2 / 3]) {
      c.drawLine(Offset(s.width * k, 0), Offset(s.width * k, s.height), p);
      c.drawLine(Offset(0, s.height * k), Offset(s.width, s.height * k), p);
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) => false;
}

/// Vòng thời lượng quanh nút quay: mỗi đoạn một khúc.
class _RingPainter extends CustomPainter {
  _RingPainter(this.takes, this.live, this.limit, this.color, this.track);
  final List<double> takes;
  final double live, limit;
  final Color color, track;

  @override
  void paint(Canvas c, Size s) {
    const w = 5.0;
    final box = (Offset.zero & s).deflate(w / 2);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w;
    c.drawOval(box, p..color = track);
    var at = -math.pi / 2;
    p.color = color;
    for (final t in [...takes, if (live > 0) live]) {
      final turn = t / limit * 2 * math.pi;
      c.drawArc(box, at, math.max(.03, turn - .05), false, p);
      at += turn;
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.live != live || old.takes.length != takes.length || old.limit != limit || old.color != color || old.track != track;
}
