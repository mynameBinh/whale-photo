import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';
import '../video/capture.dart';
import 'video_editor.dart';

/// Mở màn quay, quay xong thì đưa thẳng các đoạn vào timeline.
Future<void> recordVideo(BuildContext context) async {
  final nav = Navigator.of(context);
  final takes = await nav.push<List<Recorded>>(PageRouteBuilder(
    pageBuilder: (_, __, ___) => const RecordScreen(),
    transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    transitionDuration: const Duration(milliseconds: 220),
  ));
  if (takes == null) return;
  if (takes.isEmpty) {
    // Không có camera: chọn clip sẵn có.
    if (nav.mounted) await newVideoProject(nav.context);
    return;
  }
  await nav.push(MaterialPageRoute<void>(builder: (_) => VideoEditorScreen(recorded: takes)));
}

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
  void dispose() {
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

  void _say(String t) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(t), behavior: SnackBarBehavior.floating));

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
    Navigator.of(context).pop<List<Recorded>>([for (final t in _takes) (path: t.path, at: t.at)]);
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
    setState(() => _zoom = z.clamp(lo, math.min(hi, 10)));
    _cam.setZoom(_zoom).ignore();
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
          backgroundColor: Colors.black,
          body: _problem != null ? _failed(context) : _camera(context),
        ),
      );

  Widget _failed(BuildContext context) => SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.videocam_off_outlined, color: Colors.white70, size: 44),
              const SizedBox(height: 14),
              Text(_problem!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, height: 1.5)),
              const SizedBox(height: 20),
              FilledButton(onPressed: _open, child: const Text('Thử lại')),
              const SizedBox(height: 8),
              TextButton(style: TextButton.styleFrom(foregroundColor: Colors.white), onPressed: () => Navigator.of(context).pop(const <Recorded>[]), child: const Text('Chọn clip có sẵn')),
              TextButton(style: TextButton.styleFrom(foregroundColor: Colors.white70), onPressed: () => Navigator.of(context).pop(), child: const Text('Quay lại')),
            ]),
          ),
        ),
      );

  Widget _camera(BuildContext context) {
    final tk = context.tk;
    final busy = _recording || _count > 0;
    return Stack(fit: StackFit.expand, children: [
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
        const Center(child: CircularProgressIndicator(color: Colors.white)),
      // Khung cuối đoạn trước, mờ mờ, để đứng đúng chỗ rồi quay tiếp.
      if (_ghost && _last != null && !_recording) IgnorePointer(child: Opacity(opacity: .32, child: RawImage(image: _last, fit: BoxFit.cover))),
      if (_grid) const IgnorePointer(child: CustomPaint(painter: _GridPainter())),
      if (_focus case final f?)
        Positioned(
          left: f.dx - 32,
          top: f.dy - 32,
          child: IgnorePointer(child: Container(width: 64, height: 64, decoration: BoxDecoration(border: Border.all(color: tk.accent, width: 2), borderRadius: BorderRadius.circular(kRadius)))),
        ),
      if (_count > 0) IgnorePointer(child: Center(child: Text('$_count', style: const TextStyle(color: Colors.white, fontSize: 120, fontWeight: FontWeight.w800, shadows: [Shadow(blurRadius: 24)])))),
      const IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x80000000), Color(0x00000000), Color(0x00000000), Color(0x99000000)], stops: [0, .18, .68, 1])),
        ),
      ),
      SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: SizedBox(
              height: 5,
              child: ValueListenableBuilder(valueListenable: _live, builder: (context, v, _) => CustomPaint(size: Size.infinite, painter: _BarPainter([for (final t in _takes) t.seconds], _recording ? v : 0, _limit.toDouble(), tk.accent))),
            ),
          ),
          SizedBox(
            height: 56,
            child: Row(children: [
              const SizedBox(width: 4),
              IconButton(tooltip: 'Đóng', onPressed: _close, icon: const Icon(Icons.close, color: Colors.white, size: 28)),
              const Spacer(),
              ValueListenableBuilder(
                valueListenable: _live,
                builder: (context, v, _) => Text('${(_taken + (_recording ? v : 0)).toStringAsFixed(1)} / $_limit giây', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontFeatures: [ui.FontFeature.tabularFigures()])),
              ),
              const Spacer(),
              const SizedBox(width: 52),
            ]),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.topRight,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 160),
                opacity: busy ? 0 : 1,
                child: IgnorePointer(
                  ignoring: busy,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(right: 6),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (_ready && _cam.canFlip) _Side(Icons.cameraswitch_outlined, 'Đổi camera', _flip),
                      if (_ready && _cam.hasTorch)
                        _Side(_torch ? Icons.flash_on : Icons.flash_off, 'Đèn', () {
                          setState(() => _torch = !_torch);
                          _cam.setTorch(_torch).ignore();
                        }, on: _torch),
                      _Side(Icons.timer_outlined, _delay == 0 ? 'Hẹn giờ' : '$_delay giây', () => setState(() => _delay = switch (_delay) { 0 => 3, 3 => 10, _ => 0 }), on: _delay > 0),
                      _Side(Icons.grid_3x3, 'Lưới', () => setState(() => _grid = !_grid), on: _grid),
                      if (_last != null) _Side(Icons.layers_outlined, 'Khớp cảnh', () => setState(() => _ghost = !_ghost), on: _ghost),
                    ]),
                  ),
                ),
              ),
            ),
          ),
          if (_ready && _cam.zoomRange.$2 > 1.5)
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (final z in [if (_cam.zoomRange.$1 < .8) _cam.zoomRange.$1, 1.0, 2.0, if (_cam.zoomRange.$2 >= 5) 5.0])
                _Pill(z < 1 ? '.${(z * 10).round()}x' : '${z.round()}x', (_zoom - z).abs() < .06, () => _setZoom(z)),
              if (![1.0, 2.0, 5.0, _cam.zoomRange.$1].any((z) => (_zoom - z).abs() < .06)) _Pill('${_zoom.toStringAsFixed(1)}x', true, () {}),
            ]),
          const SizedBox(height: 10),
          if (!busy)
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (final (v, label) in const [(15, '15 giây'), (60, '1 phút'), (180, '3 phút')])
                if (v >= _taken) _Pill(label, _limit == v, () => setState(() => _limit = v)),
            ])
          else
            const SizedBox(height: 34),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
            child: Row(children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _takes.isEmpty || busy
                      ? null
                      : TextButton.icon(style: TextButton.styleFrom(foregroundColor: Colors.white), onPressed: _dropLast, icon: const Icon(Icons.backspace_outlined, size: 20), label: const Text('Xóa đoạn')),
                ),
              ),
              Semantics(
                button: true,
                label: _recording ? 'Dừng quay' : 'Quay',
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (_) => _down(),
                  onPointerUp: (_) => _up(),
                  onPointerCancel: (_) => _up(),
                  child: SizedBox(
                    width: 84,
                    height: 84,
                    child: DecoratedBox(
                      decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 4)),
                      child: Center(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOutCubic,
                          width: _recording ? 34 : 66,
                          height: _recording ? 34 : 66,
                          decoration: BoxDecoration(color: _ready ? const Color(0xFFFF3B30) : const Color(0x66FF3B30), borderRadius: BorderRadius.circular(_recording ? kRadius : 33)),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: _takes.isEmpty || busy ? null : FilledButton(style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(84, 46)), onPressed: _done, child: const Text('Tiếp')),
                ),
              ),
            ]),
          ),
        ]),
      ),
    ]);
  }

  void _flip() {
    if (!_cam.canFlip || _recording) return;
    HapticFeedback.selectionClick();
    _front = !_front;
    _open();
  }
}

class _Side extends StatelessWidget {
  const _Side(this.icon, this.label, this.onTap, {this.on = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final color = on ? context.tk.accent : Colors.white;
    return Semantics(
      button: true,
      selected: on,
      child: InkResponse(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: SizedBox(
          width: 72,
          height: 60,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, color: color, size: 25, shadows: const [Shadow(blurRadius: 6, color: Color(0x99000000))]),
            const SizedBox(height: 3),
            FittedBox(child: Text(label, maxLines: 1, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600, shadows: const [Shadow(blurRadius: 6, color: Color(0x99000000))]))),
          ]),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.label, this.on, this.onTap);
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: on,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            height: 34,
            constraints: const BoxConstraints(minWidth: 44),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(color: on ? const Color(0xB3000000) : const Color(0x00000000), borderRadius: BorderRadius.circular(kRadius)),
            child: Text(label, style: TextStyle(color: on ? Colors.white : const Color(0xCCFFFFFF), fontSize: 12.5, fontWeight: on ? FontWeight.w700 : FontWeight.w500, shadows: const [Shadow(blurRadius: 6, color: Color(0x99000000))])),
          ),
        ),
      );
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

/// Thanh thời lượng: mỗi đoạn một khúc.
class _BarPainter extends CustomPainter {
  _BarPainter(this.takes, this.live, this.limit, this.color);
  final List<double> takes;
  final double live, limit;
  final Color color;

  @override
  void paint(Canvas c, Size s) {
    c.clipRRect(RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(3)));
    c.drawRect(Offset.zero & s, Paint()..color = const Color(0x55FFFFFF));
    var x = 0.0;
    for (final t in [...takes, if (live > 0) live]) {
      final w = t / limit * s.width;
      c.drawRect(Rect.fromLTWH(x, 0, math.max(1, w - 2), s.height), Paint()..color = color);
      x += w;
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) => old.live != live || old.takes.length != takes.length || old.limit != limit || old.color != color;
}
