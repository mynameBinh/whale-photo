import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';
import '../video/capture.dart';
import '../video/daily.dart';
import '../video/tilt.dart';
import '../video/zoom.dart';
import '../widgets/common.dart';
import 'video_editor.dart';
import '../widgets/ic.dart';

/// Việc cần làm sau khi rời màn quay. [saved]: có đoạn mới trong daily.
typedef RecordEnd = ({bool saved, bool pick, SavedTake? open});

/// Mở màn quay. Mỗi đoạn quay xong là nằm sẵn trong daily của ngày hôm đó.
/// True khi có đoạn mới.
Future<bool> recordVideo(BuildContext context) async {
  final nav = Navigator.of(context);
  final end = await nav.push<RecordEnd>(PageRouteBuilder(
    pageBuilder: (_, __, ___) => const RecordScreen(),
    transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    transitionDuration: const Duration(milliseconds: 220),
  ));
  if (end == null) return false;
  if (end.pick && nav.mounted) await newVideoProject(nav.context); // không có camera: chọn clip sẵn có
  if (end.open case final t?) await nav.push(MaterialPageRoute<void>(builder: (_) => VideoEditorScreen(projectId: t.id, at: t.index)));
  return end.saved;
}

/// Đỏ báo đang quay, giống nhau ở mọi theme.
const _red = Color(0xFFFF3B30);

/// Quay video ngắn nhiều đoạn. Chạm nút đỏ để quay rồi chạm lần nữa để dừng, hoặc giữ nút khi đang quay.
class RecordScreen extends StatefulWidget {
  const RecordScreen({super.key});
  @override
  State<RecordScreen> createState() => _RecordScreenState();
}

class _RecordScreenState extends State<RecordScreen> with TickerProviderStateMixin {
  final _cam = newCapture();
  late final _zoom = SmoothZoom(this, send: _cam.setZoom, ramp: _cam.rampZoom);
  /// Các đoạn quay trong lần mở này, đều đã nằm trong daily.
  final _takes = <SavedTake>[];
  late final AppLifecycleListener _life;
  late final _clock = createTicker((_) => _tick());
  final _run = Stopwatch();
  final _live = ValueNotifier<double>(0);

  bool _ready = false, _front = false, _torch = false, _grid = false, _ghost = true, _recording = false, _toldMute = false, _opening = false, _away = false;
  String? _problem;
  int _limit = 60, _delay = 0, _count = 0;
  double _zoomFrom = 1;

  /// Đang kéo thước zoom.
  bool _dial = false;
  Timer? _dialOff;

  /// Chiều cầm máy (phần tư vòng) và góc xoay cộng dồn của các nút, để luôn xoay đường ngắn nhất.
  int _held = 0, _saving = 0;
  double _spin = 0;
  StreamSubscription<int>? _tilt;

  /// Cửa sổ nằm ngang (máy tính): webcam thu hình ngang.
  bool _wide = false;
  Offset? _focus;
  Timer? _counting, _focusOff;

  /// Mở, bắt đầu, dừng chạy lần lượt: bấm nhanh mấy cũng không giẫm lên nhau.
  Future<void> _queue = Future.value();
  Future<void> _then(Future<void> Function() f) => _queue = _queue.catchError((_) {}).then((_) => f());


  /// Việc lưu có hàng riêng: đang lưu đoạn trước vẫn quay tiếp được ngay.
  Future<void> _saves = Future.value();

  void _hold(int q) {
    if (!mounted || q == _held) return;
    final d = (q - _held) % 4;
    setState(() {
      _held = q;
      _spin += (d == 3 ? -1 : d) / 4;
    });
  }

  @override
  void initState() {
    super.initState();
    if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) _tilt = deviceTurns().listen(_hold, onError: (_) {});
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
    _wide = size.width > size.height;
    // Bố cục đứng yên như camera của iPhone: xoay máy thì chỉ các nút xoay theo.
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
  }

  @override
  void dispose() {
    _tilt?.cancel();
    _life.dispose();
    _clock.dispose();
    _counting?.cancel();
    _focusOff?.cancel();
    _dialOff?.cancel();
    _zoom.dispose();
    _live.dispose();
    for (final t in _takes) {
      t.last?.dispose();
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _then(_cam.close);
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
          _zoom.jump(1, _cam.zoomRange.$1, _cam.zoomRange.$2);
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
  int _heldAt = 0;

  void _start() {
    if (!_ready || _recording) return;
    setState(() => _recording = true);
    // Chiều của cả đoạn là chiều cầm lúc bấm quay.
    _heldAt = _held;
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
    final v = _run.elapsedMicroseconds / 1e6;
    if (v - _live.value > .03) _live.value = v;
    if (v >= _limit) _stop();
  }

  void _stop() {
    if (!_recording) return;
    setState(() => _recording = false);
    HapticFeedback.mediumImpact();
    _then(() async {
      if (!_run.isRunning) return;
      _run.stop();
      if (_clock.isActive) _clock.stop();
      final seconds = _run.elapsedMicroseconds / 1e6, at = _at, turns = _heldAt;
      try {
        final path = await _cam.stop();
        _live.value = 0;
        seconds < .3 ? File(path).delete().ignore() : _keep(path, at, seconds, turns);
      } catch (_) {
        if (mounted) _say('Đoạn vừa rồi chưa lưu được.');
      }
    });
  }

  /// Dừng là đoạn vừa quay vào thẳng timeline của daily hôm nay, không phải bấm gì thêm.
  void _keep(String path, DateTime at, double seconds, int turns) {
    if (mounted) setState(() => _saving++);
    _saves = _saves.then((_) async {
      SavedTake? t;
      try {
        t = (await saveTake(path, at, seconds: seconds, turns: turns))!;
      } catch (_) {
        if (mounted) _say('Đoạn vừa rồi chưa lưu được. Kiểm tra bộ nhớ trống.');
      }
      if (!mounted) return t?.last?.dispose();
      setState(() {
        _saving--;
        if (t != null) _takes.add(t);
      });
    });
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

  Future<void> _dropLast() async {
    if (_takes.isEmpty || _recording) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => AlertDialog(
        title: const Text('Xóa đoạn vừa quay?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Giữ lại')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: x.tk.danger), onPressed: () => Navigator.pop(x, true), child: const Text('Xóa')),
        ],
      ),
    );
    if (ok != true || !mounted || _takes.isEmpty) return;
    HapticFeedback.selectionClick();
    final t = _takes.last;
    _saves = _saves.then((_) => dropTake(t)).catchError((_) {});
    setState(() => _takes.remove(t));
    t.last?.dispose();
  }

  /// Rời màn. [edit]: mở timeline ở đoạn vừa quay.
  Future<void> _leave({bool edit = false}) async {
    _cancelCount();
    _stop();
    await _queue;
    await _saves;
    if (!mounted) return;
    Navigator.of(context).pop<RecordEnd>((saved: _takes.isNotEmpty, pick: false, open: edit ? _takes.lastOrNull : null));
  }

  void _close() => _leave();

  /// Bấm một mốc tiêu cự: lướt tới đó, qua ống kính nào máy tự đổi ống kính ấy, kể cả khi đang quay.
  void _pickStop(double z) {
    HapticFeedback.selectionClick();
    _zoom.glide(z);
  }

  /// Kéo ngang hàng tiêu cự: hiện thước zoom, kéo [_dialStep] điểm là gấp đôi.
  static const _dialStep = 92.0;
  void _dialMove(double dx) {
    final was = _zoom.goal;
    _zoom.follow(was * math.pow(2, -dx / _dialStep));
    for (final z in _cam.stops) {
      if ((was - z) * (_zoom.goal - z) < 0 || was != z && _zoom.goal == z) HapticFeedback.selectionClick();
    }
  }

  void _dialEnd() {
    _dialOff?.cancel();
    _dialOff = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _dial = false);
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
              TextButton(onPressed: () => Navigator.of(context).pop<RecordEnd>((saved: false, pick: true, open: null)), child: const Text('Chọn clip có sẵn')),
              TextButton(style: TextButton.styleFrom(foregroundColor: context.tk.muted), onPressed: () => Navigator.of(context).pop(), child: const Text('Quay lại')),
            ]),
          ),
        ),
      );

  Widget _camera(BuildContext context) {
    final busy = _recording || _count > 0;
    final view = Center(child: AspectRatio(aspectRatio: _wide ? 16 / 9 : 9 / 16, child: _viewfinder(busy)));
    return SafeArea(
      child: _Spin(
        turns: _spin,
        child: Column(children: [
          Expanded(child: Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 14), child: view)),
          SizedBox(height: 40, child: Center(child: busy ? null : _limits())),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 16),
            child: Row(children: [
              Expanded(child: Align(alignment: Alignment.centerLeft, child: _roll(busy))),
              _shutter(),
              Expanded(child: Align(alignment: Alignment.centerRight, child: _turnCamera(busy))),
            ]),
          ),
        ]),
      ),
    );
  }

  /// Khung cuối đoạn trước, chỉ khi đoạn đó quay cùng chiều cầm máy với lúc này.
  SavedTake? get _match => switch (_takes.lastOrNull) { final t? when t.last != null && t.turns == _held => t, _ => null };

  /// Khung ngắm: đúng tỉ lệ video sẽ quay, bo góc, viền theo theme, đang quay thì viền đỏ.
  Widget _viewfinder(bool busy) {
    final tk = context.tk, ghost = _match;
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
                onScaleStart: (_) => _zoomFrom = _zoom.value,
                onScaleUpdate: (d) {
                  if (d.pointerCount > 1) _zoom.follow(_zoomFrom * d.scale);
                },
                child: ClipRect(child: FittedBox(fit: BoxFit.cover, child: SizedBox(width: 360, child: _cam.preview()))),
              );
            })
          else
            Center(child: CircularProgressIndicator(color: tk.accent)),
          // Khung cuối đoạn trước, mờ mờ, để đứng đúng chỗ rồi quay tiếp.
          if (_ghost && ghost != null && !_recording) IgnorePointer(child: Opacity(opacity: .32, child: RotatedBox(quarterTurns: ghost.turns, child: RawImage(image: ghost.last, fit: BoxFit.cover)))),
          if (_grid) const IgnorePointer(child: CustomPaint(painter: _GridPainter())),
          if (_focus case final f?)
            Positioned(
              left: f.dx - 32,
              top: f.dy - 32,
              child: IgnorePointer(child: Container(width: 64, height: 64, decoration: BoxDecoration(border: Border.all(color: tk.accent, width: 2), borderRadius: BorderRadius.circular(kRadius)))),
            ),
          if (_count > 0) IgnorePointer(child: Center(child: _Turn(child: Text('$_count', style: const TextStyle(color: Colors.white, fontSize: 120, fontWeight: FontWeight.w800, shadows: [Shadow(blurRadius: 24)]))))),
          Positioned(left: 8, top: 8, child: _Glass(child: _Tool(Ic.x, 'Đóng', _close))),
          Positioned(right: 8, top: 8, bottom: 64, child: Align(alignment: Alignment.topRight, child: _tools(busy, ghost != null))),
          if (_recording) Positioned(left: 0, right: 0, top: 8, child: Center(child: _counter())),
          Positioned(left: 8, right: 8, bottom: 10, child: _lenses()),
        ]),
      ),
    );
  }

  /// Đồng hồ khi đang quay. Khung vuông nên xoay tại chỗ không đụng nút nào.
  Widget _counter() => _Glass(
        child: SizedBox.square(
          dimension: 52,
          child: _Turn(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Container(width: 7, height: 7, margin: const EdgeInsets.only(bottom: 5), decoration: const BoxDecoration(color: _red, shape: BoxShape.circle)),
              ValueListenableBuilder(
                valueListenable: _live,
                builder: (context, v, _) => Text('${v ~/ 60}:${(v.floor() % 60).toString().padLeft(2, '0')}', style: TextStyle(color: context.tk.text, fontSize: 15, height: 1.1, fontWeight: FontWeight.w800, fontFeatures: const [ui.FontFeature.tabularFigures()])),
              ),
            ]),
          ),
        ),
      );

  /// Đoạn vừa quay, nằm sẵn trong timeline của hôm nay. Chạm để mở ra chỉnh.
  Widget? _roll(bool busy) {
    if (_takes.isEmpty && _saving == 0) return null;
    final tk = context.tk, last = _takes.lastOrNull?.last;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 160),
      opacity: busy ? .35 : 1,
      child: Semantics(
        button: true,
        label: 'Mở timeline',
        excludeSemantics: true,
        child: Tooltip(
          message: 'Mở timeline',
          child: GestureDetector(
            onTap: busy || _takes.isEmpty ? null : () => _leave(edit: true),
            child: SizedBox.square(
              dimension: 58,
              child: Stack(clipBehavior: Clip.none, fit: StackFit.expand, children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 260),
                  switchInCurve: Curves.easeOutBack,
                  transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
                  child: Container(
                    key: ValueKey(_takes.lastOrNull?.path),
                    decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: tk.panel, width: 2), boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 8, offset: Offset(0, 2))]),
                    clipBehavior: Clip.antiAlias,
                    child: _Turn(child: SizedBox.expand(child: last == null ? null : RawImage(image: last, fit: BoxFit.cover))),
                  ),
                ),
                if (_saving > 0) Center(child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: tk.accent))),
                if (_takes.length > 1)
                  Positioned(
                    right: -6,
                    top: -6,
                    child: _Turn(
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 21, minHeight: 21),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: tk.accent, borderRadius: BorderRadius.circular(11)),
                        child: Text('${_takes.length}', style: TextStyle(color: tk.onAccent, fontSize: 12, height: 1, fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget? _turnCamera(bool busy) => !_cam.canFlip
      ? null
      : AnimatedOpacity(
          duration: const Duration(milliseconds: 160),
          opacity: busy ? .35 : 1,
          child: IconButton.filled(
            tooltip: 'Đổi camera',
            style: IconButton.styleFrom(backgroundColor: context.tk.sunk, foregroundColor: context.tk.text, disabledBackgroundColor: context.tk.sunk, disabledForegroundColor: context.tk.text, fixedSize: const Size.square(54), shape: const CircleBorder()),
            onPressed: busy || !_ready ? null : _flip,
            icon: const _Turn(child: Icon(Ic.cameraRotate, size: 27)),
          ),
        );

  Widget _tools(bool busy, bool ghost) => AnimatedOpacity(
        duration: const Duration(milliseconds: 160),
        opacity: busy ? 0 : 1,
        child: IgnorePointer(
          ignoring: busy,
          child: _Glass(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (_ready && _cam.hasTorch)
                  _Tool(_torch ? Ic.lightning : Ic.lightningSlash, 'Đèn', () {
                    setState(() => _torch = !_torch);
                    _cam.setTorch(_torch).ignore();
                  }, on: _torch),
                _Tool(Ic.timer, 'Hẹn giờ', () => setState(() => _delay = switch (_delay) { 0 => 3, 3 => 10, _ => 0 }), on: _delay > 0, value: _delay > 0 ? '$_delay' : null),
                _Tool(Ic.gridNine, 'Lưới', () => setState(() => _grid = !_grid), on: _grid),
                if (ghost) _Tool(Ic.stackSimple, 'Khớp cảnh', () => setState(() => _ghost = !_ghost), on: _ghost),
                if (_takes.isNotEmpty) _Tool(Ic.backspace, 'Xóa đoạn', _dropLast),
              ]),
            ),
          ),
        ),
      );

  /// Hàng ống kính: mốc đang dùng hiện đúng mức phóng hiện tại. Kéo ngang thì thành thước zoom.
  Widget _lenses() {
    final stops = _cam.stops;
    if (stops.length < 2) return const SizedBox.shrink();
    final tk = context.tk;
    return Center(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) {
          _dialOff?.cancel();
          setState(() => _dial = true);
        },
        onHorizontalDragUpdate: (d) => _dialMove(d.delta.dx),
        onHorizontalDragEnd: (_) => _dialEnd(),
        onHorizontalDragCancel: _dialEnd,
        child: _Glass(
          child: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            child: ValueListenableBuilder(
              valueListenable: _zoom,
              builder: (context, zoom, _) {
                if (_dial) return CustomPaint(key: const ValueKey('dial'), size: const Size(272, 58), painter: _DialPainter(zoom, stops, _zoom.lo, _zoom.hi, _dialStep, tk, zoomLabel(zoom)));
                var now = 0;
                for (final (i, z) in stops.indexed) {
                  if (z <= zoom * 1.01) now = i;
                }
                return Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final (i, z) in stops.indexed)
                    Semantics(
                      button: true,
                      selected: i == now,
                      label: 'Tiêu cự ${zoomLabel(i == now ? zoom : z)}',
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
                          child: _Turn(child: Text(i == now ? '${zoomLabel(zoom)}x' : zoomLabel(z), style: TextStyle(color: i == now ? tk.onAccent : tk.text, fontSize: 13, fontWeight: i == now ? FontWeight.w800 : FontWeight.w600, fontFeatures: const [ui.FontFeature.tabularFigures()]))),
                        ),
                      ),
                    ),
                ]);
              },
            ),
          ),
        ),
      ),
    );
  }

  /// Mỗi đoạn dài tối đa bao lâu: tới giờ thì tự dừng và tự lưu.
  Widget _limits() {
    final tk = context.tk;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (v, label) in const [(15, '15s'), (60, '60s'), (180, '3m')])
            Semantics(
              button: true,
              selected: _limit == v,
              label: v == 180 ? 'Tối đa 3 phút' : 'Tối đa $v giây',
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _limit = v);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 58,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _limit == v ? tk.panel : tk.panel.withValues(alpha: 0),
                    borderRadius: BorderRadius.circular(kRadius - 3),
                    boxShadow: [if (_limit == v) const BoxShadow(color: Color(0x1F000000), blurRadius: 6, offset: Offset(0, 1))],
                  ),
                  child: _Turn(child: Text(label, style: TextStyle(color: _limit == v ? tk.accent : tk.muted, fontSize: 13, fontWeight: _limit == v ? FontWeight.w800 : FontWeight.w600))),
                ),
              ),
            ),
      ]),
    );
  }

  /// Nút quay: vòng ngoài chạy theo thời lượng của đoạn đang quay.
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
            builder: (context, v, core) => CustomPaint(painter: _RingPainter(_recording ? v : 0, _limit.toDouble(), tk.accent, tk.accent.withValues(alpha: .22)), child: core),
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
/// .5, 1, 1.4, 3...
String zoomLabel(double z) {
  final s = z.toStringAsFixed(1);
  return (s.endsWith('.0') ? s.substring(0, s.length - 2) : s).replaceFirst(RegExp(r'^0'), '');
}

/// Thước zoom: vạch chạy dưới kim, mỗi mốc ống kính có số.
class _DialPainter extends CustomPainter {
  _DialPainter(this.zoom, this.stops, this.lo, this.hi, this.step, this.tk, this.label);
  final double zoom, lo, hi, step;
  final List<double> stops;
  final SereneTokens tk;
  final String label;

  static double _log(double x) => math.log(x) / math.ln2;

  void _write(Canvas c, String s, Offset at, Color color, double size, FontWeight w) {
    final tp = TextPainter(text: TextSpan(text: s, style: TextStyle(fontFamily: 'WhaleSans', color: color, fontSize: size, fontWeight: w)), textDirection: TextDirection.ltr)..layout();
    tp.paint(c, at - Offset(tp.width / 2, tp.height / 2));
    tp.dispose();
  }

  @override
  void paint(Canvas c, Size size) {
    final mid = size.width / 2, at = _log(zoom);
    double fade(double x) => (1 - ((x - mid).abs() / mid)).clamp(0.0, 1.0);
    for (var k = (_log(lo) * 10).ceil(); k <= _log(hi) * 10 + 1e-6; k++) {
      final x = mid + (k / 10 - at) * step;
      if (x < 6 || x > size.width - 6) continue;
      c.drawLine(Offset(x, 40), Offset(x, 48), Paint()
        ..color = tk.muted.withValues(alpha: .6 * fade(x))
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round);
    }
    for (final z in stops) {
      final x = mid + (_log(z) - at) * step;
      if (x < 8 || x > size.width - 8) continue;
      c.drawLine(Offset(x, 36), Offset(x, 48), Paint()
        ..color = tk.text.withValues(alpha: fade(x))
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round);
      if ((x - mid).abs() > 30) _write(c, zoomLabel(z), Offset(x, 20), tk.text.withValues(alpha: fade(x)), 12, FontWeight.w600);
    }
    c.drawLine(Offset(mid, 33), Offset(mid, 51), Paint()
      ..color = tk.accent
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round);
    _write(c, '${label}x', Offset(mid, 18), tk.accent, 16, FontWeight.w800);
  }

  @override
  bool shouldRepaint(_DialPainter o) => o.zoom != zoom || o.tk != tk;
}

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
            child: _Turn(child: Stack(alignment: Alignment.center, children: [
              Icon(icon, color: color, size: 25),
              if (value != null) Positioned(right: 4, bottom: 3, child: Text(value!, style: TextStyle(color: color, fontSize: 10.5, height: 1, fontWeight: FontWeight.w800))),
            ])),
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

/// Góc xoay chung của các nút theo chiều cầm máy.
class _Spin extends InheritedWidget {
  const _Spin({required this.turns, required super.child});
  final double turns;

  @override
  bool updateShouldNotify(_Spin old) => old.turns != turns;
}

/// Phần tử đứng yên tại chỗ, chỉ xoay theo chiều cầm máy.
class _Turn extends StatelessWidget {
  const _Turn({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
        turns: context.dependOnInheritedWidgetOfExactType<_Spin>()?.turns ?? 0,
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
        child: child,
      );
}

/// Vòng thời lượng quanh nút quay.
class _RingPainter extends CustomPainter {
  _RingPainter(this.live, this.limit, this.color, this.track);
  final double live, limit;
  final Color color, track;

  @override
  void paint(Canvas c, Size s) {
    const w = 5.0;
    final box = (Offset.zero & s).deflate(w / 2);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round;
    c.drawOval(box, p..color = track);
    if (live > 0) c.drawArc(box, -math.pi / 2, math.max(.03, live / limit * 2 * math.pi), false, p..color = color);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.live != live || old.limit != limit || old.color != color || old.track != track;
}
