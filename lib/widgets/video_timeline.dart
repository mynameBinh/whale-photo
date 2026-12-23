import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';
import '../video/composer.dart';
import '../video/effects.dart';
import '../video/media.dart';
import '../video/notes.dart';
import '../video/speed.dart';
import '../video/templates.dart';
import '../video/video_state.dart';
import 'ic.dart';

const _rulerH = 22.0, _clipH = 66.0, _gap = 6.0, _grip = 16.0, _tile = 58.0;
const _clipTop = _rulerH, _noteTop = _clipTop + _clipH + _gap + 2;

/// Chiều cao đủ cho mọi dải của timeline.
const timelineHeight = _noteTop + 26 * 2 + 3 + _gap + 34 + 2;

/// Một dải chữ thì các dải cao lên cho dễ chạm; chữ chồng giờ nhau mới tách thành hai dải thấp hơn.
({double note, double musicTop, double music}) _rows(VideoState s) {
  final two = noteLanes(s.notes).values.any((k) => k > 0);
  return two ? (note: 26, musicTop: _noteTop + 55 + _gap, music: 34) : (note: 38, musicTop: _noteTop + 38 + _gap, music: 48);
}

enum _Drag { none, pan, left, right, body }

/// Dòng thời gian. Vạch phát đứng yên ở giữa, kéo ngang để tua, chụm hai ngón để phóng to.
/// Chạm cảnh hoặc chữ để chọn rồi kéo hai mép; giữ cảnh và kéo để đổi chỗ; chạm dấu cộng giữa hai cảnh để chọn chuyển cảnh.
class VideoTimeline extends StatefulWidget {
  const VideoTimeline({super.key, required this.state, required this.time, required this.onSeek, required this.onPause, this.onAdd, this.onMusic, this.onText});
  final VideoState state;
  final ValueNotifier<double> time;
  final ValueChanged<double> onSeek;
  final VoidCallback onPause;

  /// Bấm nút thêm cảnh, dải nhạc, dải chữ trống.
  final VoidCallback? onAdd, onMusic, onText;

  @override
  State<VideoTimeline> createState() => VideoTimelineState();
}

/// Đang nhấc cảnh [from]: ngón tay ở [x], sẽ thả vào chỗ [to], hàng ô nhỏ bắt đầu ở [row].
class _Lift {
  const _Lift(this.from, this.x, this.to, this.row);
  final int from, to;
  final double x, row;
}

class VideoTimelineState extends State<VideoTimeline> with SingleTickerProviderStateMixin {
  late final _fling = AnimationController.unbounded(vsync: this)..addListener(_onFling);

  /// Điểm ảnh cho mỗi giây.
  final _zoom = ValueNotifier<double>(56);

  /// Giây ở vạch phát khi đang kéo mép: vạch và cả timeline đứng yên, chỉ hình xem trước chạy theo mép.
  final _hold = ValueNotifier<double?>(null);
  final _lift = ValueNotifier<_Lift?>(null);
  Timer? _edge;

  _Drag _drag = _Drag.none;

  /// Đang giữ và kéo một dòng chữ.
  bool _carry = false;
  Offset _down = Offset.zero;
  double _startZoom = 56, _startView = 0, _startAt = 0, _startLen = 0;
  double? _snapped;
  double _width = 0;

  VideoState get _s => widget.state;
  double get _view => _hold.value ?? widget.time.value;
  double xOf(double t) => _width / 2 + (t - _view) * _zoom.value;
  double _t(double x) => _view + (x - _width / 2) / _zoom.value;

  @override
  void dispose() {
    _edge?.cancel();
    _fling.dispose();
    _zoom.dispose();
    _hold.dispose();
    _lift.dispose();
    super.dispose();
  }

  void _seek(double t) => widget.onSeek(t.clamp(0, math.max(0, _s.duration - .001)).toDouble());

  void _onFling() {
    _seek(_fling.value);
    if (_fling.value <= 0 || _fling.value >= _s.duration) _fling.stop();
  }

  void _zoomTo(double z) => _zoom.value = z.clamp(8.0, 260.0);
  void zoomBy(double k) => _zoomTo(_zoom.value * k);

  Shot? get _pickedShot {
    final m = _s.picked;
    if (m == null) return null;
    final i = _s.items.indexOf(m);
    return i < 0 ? null : _s.shotOf(i);
  }

  Shot? _shotAtX(double x) {
    final t = _t(x);
    for (final s in _s.timeline.shots) {
      if (t >= s.start && t < s.end) return s;
    }
    return null;
  }

  bool _onClips(double y) => y >= _clipTop && y <= _clipTop + _clipH;

  double get _noteH => _rows(_s).note;

  TextNote? _noteAt(Offset p) {
    final lanes = noteLanes(_s.notes);
    for (final n in _s.notes.reversed) {
      final top = _noteTop + lanes[n]! * (_noteH + 3);
      if (p.dy >= top - 2 && p.dy <= top + _noteH + 2 && p.dx >= xOf(n.start) - 2 && p.dx <= math.max(xOf(n.end), xOf(n.start) + 26)) return n;
    }
    return null;
  }

  /// Chỗ cắt có dấu cộng dưới ngón tay.
  Shot? _cutAt(Offset p) {
    if (!_onClips(p.dy)) return null;
    Shot? best;
    var d = 20.0;
    for (final s in _s.timeline.shots) {
      if (!cutShown(_s, s, _zoom.value)) continue;
      final gap = (xOf(s.start) - p.dx).abs();
      if (gap < d) {
        d = gap;
        best = s;
      }
    }
    return best;
  }

  void _scaleStart(ScaleStartDetails d) {
    _fling.stop();
    widget.onPause();
    _startZoom = _zoom.value;
    _startView = widget.time.value;
    _snapped = null;
    _drag = _Drag.pan;
    if (d.pointerCount > 1) return;
    if (_s.note case final n?) {
      final top = _noteTop + (noteLanes(_s.notes)[n] ?? 0) * (_noteH + 3);
      if (_down.dy < top - 8 || _down.dy > top + _noteH + 8) return;
      final l = xOf(n.start), r = xOf(n.end);
      if (_down.dx < l - 26 || _down.dx > r + 26) return;
      _drag = _down.dx < l + 4 ? _Drag.left : (_down.dx > r - 4 ? _Drag.right : _Drag.body);
      _startAt = n.start;
      _startLen = n.length;
      _hold.value = widget.time.value;
      return;
    }
    final p = _pickedShot;
    if (p == null || !_onClips(_down.dy)) return;
    // Mép bắt được cả ở phía ngoài cảnh, cho ngón tay to.
    final dl = (_down.dx - xOf(p.start)).abs(), dr = (_down.dx - xOf(p.end)).abs();
    if (math.min(dl, dr) > 26) return;
    _drag = dl < dr ? _Drag.left : _Drag.right;
    final m = _lead!;
    _startAt = m.start;
    _startLen = p.length;
    _hold.value = widget.time.value;
  }

  /// Độ dài của cảnh ghép nằm ở ảnh đứng đầu.
  MediaItem? get _lead => _s.picked == null ? null : _s.leadOf(_s.picked!);

  void _scaleUpdate(ScaleUpdateDetails d) {
    final dx = d.localFocalPoint.dx - _down.dx, by = dx / _zoom.value;
    if (_s.note case final n? when _drag != _Drag.pan && _drag != _Drag.none) {
      _s.editNote(n, (n) {
        switch (_drag) {
          case _Drag.left:
            final end = _startAt + _startLen, a = _snap(_startAt + by).clamp(0.0, end - .3);
            n.start = a;
            n.length = end - a;
          case _Drag.right:
            n.length = math.max(.3, math.min(_snap(_startAt + _startLen + by), _s.duration) - _startAt);
          default:
            n.start = _snap(_startAt + by).clamp(0.0, math.max(0.0, _s.duration - .3));
        }
      }, key: 'drag');
      return;
    }
    switch (_drag) {
      case _Drag.none || _Drag.body:
        break;
      case _Drag.pan:
        if (d.pointerCount > 1) {
          _zoomTo(_startZoom * d.horizontalScale.clamp(.05, 20));
        } else {
          _seek(widget.time.value - d.focalPointDelta.dx / _zoom.value);
        }
      case _Drag.right:
        final p = _pickedShot;
        if (p == null) return;
        _s.setLength(_lead!, _snap(p.start + _startLen + by) - p.start);
        _seek(_pickedShot!.end - 1 / videoFps);
      case _Drag.left:
        final m = _lead;
        if (m == null) return;
        if (m.isVideo) {
          final end = _startAt + _startLen * m.rate;
          _s.setRange(m, math.min(_startAt + by * m.rate, end - minShotSeconds * m.rate), end);
        } else {
          _s.setLength(m, _startLen - by);
        }
        final p = _pickedShot!;
        // Mép phải đứng yên trên màn hình, mép trái đi theo ngón tay.
        _hold.value = _startView - (_startLen - p.length);
        _seek(p.start);
    }
  }

  /// Hít vào phách, chỗ cắt hoặc vạch phát khi ở gần, rung nhẹ để biết.
  double _snap(double t) {
    final near = [
      if (_s.music != null && _s.beatSync) _s.grid.nearest(t),
      if (_s.note != null) ...[widget.time.value, 0.0, for (final s in _s.timeline.shots) s.end],
    ];
    double? best;
    for (final b in near) {
      if ((b - t).abs() * _zoom.value <= 9 && (best == null || (b - t).abs() < (best - t).abs())) best = b;
    }
    if (best != null && _snapped != best) HapticFeedback.selectionClick();
    _snapped = best;
    return best ?? t;
  }

  void _scaleEnd(ScaleEndDetails d) {
    final was = _drag;
    _drag = _Drag.none;
    if (was != _Drag.pan) {
      _release();
      return;
    }
    final v = -d.velocity.pixelsPerSecond.dx / _zoom.value;
    if (d.pointerCount == 0 && v.abs() > .8) _fling.animateWith(FrictionSimulation(.04, widget.time.value, v));
  }

  /// Thả mép: vạch phát ở nguyên chỗ cũ, hình xem trước về lại khung ở vạch.
  void _release() {
    final at = _hold.value;
    _hold.value = null;
    if (at != null && at != widget.time.value) _seek(at);
  }

  void _tap(TapUpDetails d) {
    _fling.stop();
    final p = d.localPosition;
    if (_cutAt(p) case final c?) {
      HapticFeedback.selectionClick();
      widget.onPause();
      _seek(c.start);
      _s.pickCut(_s.items[c.items.first]);
      return;
    }
    if (_noteAt(p) case final n?) {
      HapticFeedback.selectionClick();
      _s.pickNote(_s.note == n ? null : n);
      if (!n.showsAt(widget.time.value)) {
        widget.onPause();
        _seek(n.start + math.min(.5, n.length / 2));
      }
      return;
    }
    if (p.dy > _rows(_s).musicTop - 3 && p.dx > xOf(0) && p.dx < xOf(_s.duration)) return widget.onMusic?.call();
    if (p.dy >= _noteTop - 2 && _s.notes.isEmpty && p.dx > xOf(0) && p.dx < xOf(_s.duration)) return widget.onText?.call();
    final s = _onClips(p.dy) ? _shotAtX(p.dx) : null;
    if (s == null) {
      _s.pick(null);
      return;
    }
    HapticFeedback.selectionClick();
    // Cảnh ghép: chạm vào ảnh nào thì chọn đúng ảnh ấy.
    final m = _s.items[s.items[((p.dx - xOf(s.start)) / (xOf(s.end) - xOf(s.start)) * s.items.length).floor().clamp(0, s.items.length - 1)]];
    final again = _s.picked == m;
    _s.pick(again ? null : m);
    final t = widget.time.value;
    if (!again && (t < s.start || t >= s.end)) {
      widget.onPause();
      _seek(s.start);
    }
  }

  // ── Đổi chỗ: mọi cảnh thu về ô vuông bằng nhau nên kéo đi xa cũng chỉ một đoạn ngắn ──
  void _liftStart(LongPressStartDetails d) {
    final p = d.localPosition;
    if (_noteAt(p) case final n?) {
      // Giữ dòng chữ rồi kéo là dời luôn, không cần chọn trước.
      HapticFeedback.mediumImpact();
      widget.onPause();
      _s.pickNote(n);
      _startAt = n.start;
      _snapped = null;
      _hold.value = widget.time.value;
      _carry = true;
      return;
    }
    final s = _onClips(p.dy) ? _shotAtX(p.dx) : null;
    if (s == null || _s.timeline.shots.length < 2) return;
    widget.onPause();
    HapticFeedback.mediumImpact();
    _place(s.index, p.dx, p.dx - (s.index + .5) * _tile);
    _edge = Timer.periodic(const Duration(milliseconds: 16), (_) {
      final l = _lift.value;
      if (l == null) return;
      final by = l.x < 46 ? 5.0 : (l.x > _width - 46 ? -5.0 : 0.0);
      if (by != 0) _place(l.from, l.x, l.row + by);
    });
  }

  void _place(int from, double x, double row) {
    final n = _s.timeline.shots.length, long = n * _tile;
    // Hàng ngắn thì nằm trọn trong màn, hàng dài thì cuộn được tới hai đầu.
    row = long <= _width - 24 ? row.clamp(12.0, _width - long - 12) : row.clamp(_width - long - 12, 12.0);
    final to = ((x - row) / _tile - .5).round().clamp(0, n - 1);
    if (_lift.value != null && _lift.value!.to != to) HapticFeedback.selectionClick();
    _lift.value = _Lift(from, x, to, row);
  }

  void _liftMove(LongPressMoveUpdateDetails d) {
    if (_carry) {
      if (_s.note case final n?) _s.editNote(n, (n) => n.start = _snap(_startAt + d.localOffsetFromOrigin.dx / _zoom.value).clamp(0.0, math.max(0.0, _s.duration - .3)), key: 'drag');
      return;
    }
    final l = _lift.value;
    if (l != null) _place(l.from, d.localPosition.dx, l.row);
  }

  void _liftEnd() {
    if (_carry) {
      _carry = false;
      return _release();
    }
    _edge?.cancel();
    final l = _lift.value;
    _lift.value = null;
    if (l == null) return;
    final m = _s.items[_s.timeline.shots[l.from].items.first];
    _s.move(l.from, l.to);
    _s.pick(m);
    _seek(_s.shotOf(_s.items.indexOf(m))?.start ?? 0);
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    widget.onPause();
    if (HardwareKeyboard.instance.isControlPressed) {
      zoomBy(math.exp(-e.scrollDelta.dy / 300));
    } else {
      _seek(widget.time.value + (e.scrollDelta.dx + e.scrollDelta.dy) / _zoom.value);
    }
  }

  /// Nút ghim ở mép phải của từng dải: thêm vào đúng dải đó.
  Widget _add(SereneTokens tk, String label, IconData icon, double top, double height, VoidCallback? onTap, {bool main = false}) => Positioned(
        right: 10,
        top: top,
        width: 44,
        height: height,
        child: Tooltip(
          message: label,
          child: Material(
            color: main ? tk.accent : tk.sunk,
            borderRadius: BorderRadius.circular(kRadius),
            child: InkWell(borderRadius: BorderRadius.circular(kRadius), onTap: onTap, child: Icon(icon, color: main ? tk.onAccent : tk.text, size: main ? 26 : 19)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return LayoutBuilder(builder: (context, box) {
      _width = box.maxWidth;
      return Stack(children: [
        Positioned.fill(
          child: Listener(
            onPointerDown: (e) => _down = e.localPosition,
            onPointerSignal: _wheel,
            child: Semantics(
              label: 'Dòng thời gian, ${_s.timeline.shots.length} cảnh, ${_s.notes.length} dòng chữ. Kéo ngang để tua, chạm để chọn, chạm dấu cộng giữa hai cảnh để chọn chuyển cảnh.',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: _tap,
                onScaleStart: _scaleStart,
                onScaleUpdate: _scaleUpdate,
                onScaleEnd: _scaleEnd,
                onLongPressStart: _liftStart,
                onLongPressMoveUpdate: _liftMove,
                onLongPressEnd: (_) => _liftEnd(),
                onLongPressCancel: _liftEnd,
                child: CustomPaint(size: Size.infinite, painter: _TimelinePainter(_s, tk, widget.time, _hold, _zoom, _lift)),
              ),
            ),
          ),
        ),
        Positioned(
          right: 0,
          top: _clipTop,
          bottom: 0,
          width: 72,
          // Đang nhấc cảnh thì nhường chỗ cho hàng ô xếp.
          child: ValueListenableBuilder(
            valueListenable: _lift,
            builder: (context, l, child) => Visibility(visible: l == null, child: child!),
            child: Stack(children: [
              Positioned.fill(
                child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: [tk.panel.withValues(alpha: 0), tk.panel], stops: const [0, .3])))),
              ),
              _add(tk, 'Thêm ảnh, clip', Ic.plus, 7, _clipH - 14, widget.onAdd, main: true),
              _add(tk, 'Thêm chữ', Ic.textT, _noteTop - _clipTop, _rows(_s).note, widget.onText),
              _add(tk, _s.music == null ? 'Thêm nhạc' : 'Nhạc', Ic.musicNotes, _rows(_s).musicTop - _clipTop, _rows(_s).music, widget.onMusic),
            ]),
          ),
        ),
      ]);
    });
  }
}

/// Mỗi dòng chữ nằm ở dải nào (0 hoặc 1): chồng giờ nhau thì xuống dải dưới.
Map<TextNote, int> noteLanes(List<TextNote> notes) {
  final out = <TextNote, int>{}, ends = [0.0, 0.0];
  for (final n in [...notes]..sort((a, b) => a.start.compareTo(b.start))) {
    final k = n.start >= ends[0] - .01 ? 0 : 1;
    out[n] = k;
    ends[k] = math.max(ends[k], n.end);
  }
  return out;
}

/// Dấu cộng ở đầu cảnh [s] có hiện không: cảnh quá hẹp, hoặc đang kéo mép cảnh kề nó, thì ẩn.
bool cutShown(VideoState v, Shot s, double pps) {
  if (s.index == 0) return false;
  final prev = v.timeline.shots[s.index - 1];
  if (math.min(s.length, prev.length) * pps < 30) return false;
  final p = v.picked;
  return p == null || !(s.items.any((i) => v.items[i] == p) || prev.items.any((i) => v.items[i] == p));
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter(this.s, this.tk, this.time, this.hold, this.zoom, this.lift) : super(repaint: Listenable.merge([time, hold, zoom, lift, s, s.repaint]));
  final VideoState s;
  final SereneTokens tk;
  final ValueNotifier<double> time, zoom;
  final ValueNotifier<double?> hold;
  final ValueNotifier<_Lift?> lift;

  static const _round = Radius.circular(kRadius);

  @override
  void paint(Canvas c, Size size) {
    c.clipRect(Offset.zero & size);
    final timeline = s.timeline;
    final pps = zoom.value, view = hold.value ?? time.value, mid = size.width / 2;
    double x(double t) => mid + (t - view) * pps;
    final from = math.max(0.0, view - mid / pps), to = view + mid / pps;

    _ruler(c, size, x, pps, from, to);
    if (lift.value case final l?) {
      _lifted(c, size, l);
      return;
    }

    for (final sh in timeline.shots) {
      if (sh.end < from || sh.start > to) continue;
      _clip(c, Rect.fromLTRB(x(sh.start) + .75, _clipTop, x(sh.end) - .75, _clipTop + _clipH), sh, pps, size.width);
    }
    for (final sh in timeline.shots) {
      if (sh.start < from - 1 || sh.start > to + 1 || !cutShown(s, sh, pps)) continue;
      _cut(c, x(sh.start), sh, pps);
    }
    if (s.picked case final p?) {
      final sh = s.shotOf(s.items.indexOf(p));
      if (sh != null) _grips(c, Rect.fromLTRB(x(sh.start), _clipTop, x(sh.end), _clipTop + _clipH));
    }
    _notes(c, size, x);
    _music(c, size, x, pps, from, to);

    // Vạch phát.
    final at = mid, line = Paint()
      ..color = tk.text
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    c.drawLine(Offset(at, _rulerH - 5), Offset(at, timelineHeight - 1), line);
    c.drawPath(
        Path()
          ..moveTo(at - 6, _rulerH - 13)
          ..lineTo(at + 6, _rulerH - 13)
          ..lineTo(at + 6, _rulerH - 8)
          ..lineTo(at, _rulerH - 2)
          ..lineTo(at - 6, _rulerH - 8)
          ..close(),
        Paint()..color = tk.text);
  }

  void _ruler(Canvas c, Size size, double Function(double) x, double pps, double from, double to) {
    var step = 60.0;
    for (final v in const [.5, 1.0, 2.0, 5.0, 10.0, 15.0, 30.0]) {
      if (v * pps >= 60) {
        step = v;
        break;
      }
    }
    final dot = Paint()..color = tk.muted.withValues(alpha: .45);
    for (var i = (from / step).floor(); i * step <= math.min(to + step, s.duration + .01); i++) {
      final t = i * step;
      final label = step < 1 && i.isOdd ? '${t.toStringAsFixed(1)}s' : '${t ~/ 60}:${(t % 60).floor().toString().padLeft(2, '0')}';
      // Vạch phát đè lên chữ nào thì bỏ chữ đó.
      if ((x(t) - size.width / 2).abs() > 20) _text(c, label, Offset(x(t), 3), 10, tk.muted, center: true);
      if (t + step / 2 < s.duration) c.drawCircle(Offset(x(t + step / 2), 9), 1.2, dot);
    }
  }

  void _clip(Canvas c, Rect r, Shot sh, double pps, double width) {
    if (r.width <= 0) return;
    c.save();
    c.clipRRect(RRect.fromRectAndRadius(r, _round));
    c.drawRect(r, Paint()..color = tk.sunk);
    final n = sh.items.length, paint = Paint()..filterQuality = FilterQuality.medium;
    for (var k = 0; k < n; k++) {
      final m = s.items[sh.items[k]], cover = m.cover;
      final part = Rect.fromLTWH(r.left + k * r.width / n, r.top, r.width / n, r.height);
      if (cover == null || part.right < 0 || part.left > width) continue;
      c.save();
      c.clipRect(part);
      // Dải phim: mỗi ô là khung ở đúng thời điểm đó.
      final tile = n > 1 ? math.max(part.width, 34.0) : (_clipH * cover.width / cover.height).clamp(34.0, 96.0);
      for (var i = math.max(0, ((0 - part.left) / tile).floor()); part.left + i * tile < math.min(part.right, width); i++) {
        final im = m.isVideo ? (m.source.thumbAt(m.clipTime((i + .5) * tile / pps)) ?? cover) : cover;
        _cover(c, im, Rect.fromLTWH(part.left + i * tile, part.top, tile, part.height), paint);
      }
      c.restore();
      if (k > 0) c.drawRect(Rect.fromLTWH(part.left - 1, part.top, 2, part.height), Paint()..color = tk.panel);
      if (n > 1 && s.picked == m) c.drawRect(Rect.fromLTWH(part.left, part.bottom - 4, part.width, 4), Paint()..color = tk.accent);
    }
    // Độ dài và những gì đã chỉnh trên cảnh.
    final lead = s.items[sh.items.first], left = math.max(r.left, 0.0) + 5;
    if (r.width > 46) {
      final tags = [
        '${sh.length.toStringAsFixed(1)}s',
        if (n > 1) lead.layout.label,
        if (lead.curve != SpeedCurve.none) lead.curve.label else if (lead.speed != 1) '${lead.speed.toStringAsFixed(lead.speed < 1 ? 2 : 1)}x',
        if (lead.effect != ClipEffect.none) lead.effect.label,
      ];
      var at = left;
      for (final tag in tags) {
        final tp = _lay(tag, 9.5, Colors.white, bold: true);
        if (at + tp.width + 10 > r.right - 4) {
          tp.dispose();
          break;
        }
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(at, r.top + 5, tp.width + 8, 15), const Radius.circular(4)), Paint()..color = const Color(0x9E000000));
        tp.paint(c, Offset(at + 4, r.top + 6.5));
        at += tp.width + 11;
        tp.dispose();
      }
    }
    c.restore();
  }

  /// Dấu cộng (cắt thẳng) hoặc biểu tượng chuyển cảnh, nằm giữa hai cảnh.
  void _cut(Canvas c, double x, Shot sh, double pps) {
    final (kind, d) = s.transitionInto(sh);
    final cur = s.items[sh.items.first], on = s.cut == cur, y = _clipTop + _clipH / 2;
    final has = kind != VideoTransition.cut;
    if (has) {
      // Vùng hai cảnh hòa vào nhau.
      final half = d * pps / 2, area = Rect.fromLTRB(x - half, _clipTop, x + half, _clipTop + _clipH);
      c.drawPath(
          Path()
            ..moveTo(area.left, area.top)
            ..lineTo(area.right, area.bottom)
            ..lineTo(area.right, area.top)
            ..lineTo(area.left, area.bottom)
            ..close(),
          Paint()..color = tk.accent.withValues(alpha: .38));
    }
    final box = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, y), width: 26, height: 26), const Radius.circular(8));
    c.drawRRect(box.shift(const Offset(0, 1.5)), Paint()
      ..color = const Color(0x66000000)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
    c.drawRRect(box, Paint()..color = has || on ? tk.accent : Colors.white);
    if (on) {
      c.drawRRect(box.inflate(2.5), Paint()
        ..color = tk.text
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2);
    }
    final ink = has || on ? tk.onAccent : const Color(0xFF17181A);
    if (!has) {
      final p = Paint()
        ..color = ink
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round;
      c.drawLine(Offset(x - 5.5, y), Offset(x + 5.5, y), p);
      c.drawLine(Offset(x, y - 5.5), Offset(x, y + 5.5), p);
    } else {
      final tp = TextPainter(text: TextSpan(text: String.fromCharCode(kind.icon.codePoint), style: TextStyle(fontFamily: kind.icon.fontFamily, package: kind.icon.fontPackage, fontSize: 17, color: ink)), textDirection: TextDirection.ltr)..layout();
      tp.paint(c, Offset(x - tp.width / 2, y - tp.height / 2));
      tp.dispose();
    }
  }

  void _cover(Canvas c, ui.Image im, Rect r, Paint p) {
    final src = Size(im.width.toDouble(), im.height.toDouble());
    final f = applyBoxFit(BoxFit.cover, src, r.size);
    c.drawImageRect(im, Alignment.center.inscribe(f.source, Offset.zero & src), r, p);
  }

  void _grips(Canvas c, Rect r, {double tall = 9}) {
    final out = RRect.fromRectAndRadius(Rect.fromLTRB(r.left - _grip, r.top - 2, r.right + _grip, r.bottom + 2), _round);
    c.drawDRRect(out, RRect.fromRectAndRadius(r.deflate(1), const Radius.circular(3)), Paint()..color = tk.accent);
    final bar = Paint()
      ..color = tk.onAccent
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    for (final gx in [r.left - _grip / 2, r.right + _grip / 2]) {
      c.drawLine(Offset(gx, r.center.dy - tall), Offset(gx, r.center.dy + tall), bar);
    }
  }

  void _notes(Canvas c, Size size, double Function(double) x) {
    final noteH = _rows(s).note;
    if (s.notes.isEmpty) return _empty(c, x, _noteTop, noteH, Ic.textT, 'Thêm chữ');
    final lanes = noteLanes(s.notes);
    for (final n in s.notes) {
      final top = _noteTop + lanes[n]! * (noteH + 3);
      final r = Rect.fromLTRB(x(n.start) + .75, top, math.max(x(n.end) - .75, x(n.start) + 6), top + noteH);
      if (r.right < -20 || r.left > size.width + 20) continue;
      final rr = RRect.fromRectAndRadius(r, const Radius.circular(7));
      c.drawRRect(rr, Paint()..color = tk.second);
      c.save();
      c.clipRRect(rr);
      _text(c, n.text.trim().isEmpty ? n.look.label : n.text.replaceAll('\n', ' '), Offset(math.max(r.left, 0) + 8, top + noteH / 2 - 7), 11.5, tk.onSecond, bold: true);
      c.restore();
      if (s.note == n) _grips(c, r, tall: 5);
    }
  }

  /// Dải còn trống: lời mời thêm, chạm vào là mở.
  void _empty(Canvas c, double Function(double) x, double top, double h, IconData icon, String label) {
    if (s.duration <= 0) return;
    final r = Rect.fromLTRB(x(0) + .75, top, x(s.duration) - .75, top + h);
    c.save();
    c.clipRRect(RRect.fromRectAndRadius(r, const Radius.circular(7)));
    c.drawRect(r, Paint()..color = tk.sunk);
    final left = math.max(r.left, 0.0) + 8;
    final tp = TextPainter(text: TextSpan(text: String.fromCharCode(icon.codePoint), style: TextStyle(fontFamily: icon.fontFamily, fontSize: 14, color: tk.muted)), textDirection: TextDirection.ltr)..layout();
    tp.paint(c, Offset(left, r.center.dy - 7));
    tp.dispose();
    _text(c, label, Offset(left + 19, r.center.dy - 7), 11, tk.muted);
    c.restore();
  }

  void _music(Canvas c, Size size, double Function(double) x, double pps, double from, double to) {
    final m = s.music, end = s.duration;
    if (end <= 0) return;
    final (note: _, musicTop: top, music: musicH) = _rows(s);
    if (m == null) return _empty(c, x, top, musicH, Ic.musicNotes, 'Thêm nhạc');
    final r = Rect.fromLTRB(x(0) + .75, top, x(end) - .75, top + musicH);
    c.save();
    c.clipRRect(RRect.fromRectAndRadius(r, const Radius.circular(7)));
    c.drawRect(r, Paint()..color = tk.second.withValues(alpha: .20));
    final bar = Paint()
      ..color = tk.second
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var px = math.max(0.0, r.left + 2); px < math.min(size.width, r.right); px += 4) {
      final h = math.max(1.5, m.peakAt(from + (px - x(from)) / pps) * (musicH - 10) * (.35 + .65 * m.volume));
      c.drawLine(Offset(px, r.center.dy - h / 2), Offset(px, r.center.dy + h / 2), bar);
    }
    if (s.beatSync) {
      final dot = Paint()..color = tk.accent, g = s.timeline.grid;
      if (g.interval * pps > 7) {
        for (final b in g.beats) {
          if (b > to || b > end) break;
          if (b >= from) c.drawCircle(Offset(x(b), r.bottom - 3), 1.7, dot);
        }
      }
    }
    c.restore();
  }

  void _lifted(Canvas c, Size size, _Lift l) {
    final shots = s.timeline.shots, paint = Paint()..filterQuality = FilterQuality.medium;
    void tile(int i, Rect r, {double grow = 0}) {
      final im = s.items[shots[i].items.first].cover, rr = RRect.fromRectAndRadius(r.inflate(grow), _round);
      if (grow > 0) c.drawShadow(Path()..addRRect(rr), Colors.black, 8, true);
      c.save();
      c.clipRRect(rr);
      c.drawRect(rr.outerRect, Paint()..color = tk.sunk);
      if (im != null) _cover(c, im, rr.outerRect, paint);
      c.restore();
    }

    var slot = 0;
    for (var i = 0; i < shots.length; i++) {
      if (i == l.from) continue;
      if (slot == l.to) slot++;
      final left = l.row + slot++ * _tile;
      if (left < -_tile || left > size.width) continue;
      tile(i, Rect.fromLTWH(left + 2, _clipTop + 3, _tile - 4, _tile - 4));
    }
    final hole = Rect.fromLTWH(l.row + l.to * _tile + 2, _clipTop + 3, _tile - 4, _tile - 4);
    c.drawRRect(RRect.fromRectAndRadius(hole, _round), Paint()
      ..color = tk.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);
    tile(l.from, Rect.fromCenter(center: Offset(l.x, _clipTop + _tile / 2), width: _tile - 4, height: _tile - 4), grow: 4);
  }

  TextPainter _lay(String t, double size, Color color, {bool bold = false}) => TextPainter(
        text: TextSpan(text: t, style: TextStyle(fontFamily: 'WhaleSans', fontSize: size, height: 1.2, color: color, fontWeight: bold ? FontWeight.w700 : FontWeight.w500, fontFeatures: const [FontFeature.tabularFigures()])),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();

  void _text(Canvas c, String t, Offset at, double size, Color color, {bool center = false, bool bold = false}) {
    final tp = _lay(t, size, color, bold: bold);
    tp.paint(c, center ? at.translate(-tp.width / 2, 0) : at);
    tp.dispose();
  }

  @override
  bool shouldRepaint(_TimelinePainter old) => old.s != s || old.tk != tk;
}

/// Chọn đoạn của clip: dải phim cả clip với hai mép kéo được; kéo ở giữa để dời cả đoạn.
class RangeTrim extends StatefulWidget {
  const RangeTrim({super.key, required this.state, required this.item, required this.onShow});
  final VideoState state;
  final MediaItem item;

  /// Giây trong clip cần cho người dùng xem (mép đang kéo).
  final ValueChanged<double> onShow;

  @override
  State<RangeTrim> createState() => _RangeTrimState();
}

class _RangeTrimState extends State<RangeTrim> {
  _Drag _drag = _Drag.none;
  double _from = 0, _to = 0, _downX = 0;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final m = widget.item, total = m.source.total;
    final len = widget.state.secondsOf(m) * m.rate;
    return LayoutBuilder(builder: (context, box) {
      const side = 18.0;
      final w = box.maxWidth - side * 2;
      double x(double t) => side + t / total * w;
      return Semantics(
        label: 'Đoạn dùng của clip: từ ${m.start.toStringAsFixed(1)} đến ${(m.start + len).toStringAsFixed(1)} giây',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragDown: (d) {
            _downX = d.localPosition.dx;
            _from = m.start;
            _to = m.start + len;
            final l = x(_from), r = x(_to);
            final dl = (_downX - (l - side / 2)).abs(), dr = (_downX - (r + side / 2)).abs();
            if (math.min(dl, dr) < 24) {
              _drag = dl < dr ? _Drag.left : _Drag.right;
            } else {
              _drag = _downX > l && _downX < r ? _Drag.pan : _Drag.none;
            }
          },
          onHorizontalDragUpdate: (d) {
            final by = (d.localPosition.dx - _downX) / w * total;
            switch (_drag) {
              case _Drag.none || _Drag.body:
                break;
              case _Drag.left:
                widget.state.setRange(m, math.min(_from + by, _to - minShotSeconds), _to);
                widget.onShow(m.start);
              case _Drag.right:
                widget.state.setRange(m, _from, math.max(_to + by, _from + minShotSeconds));
                widget.onShow(m.start + m.length! * m.rate);
              case _Drag.pan:
                final a = (_from + by).clamp(0.0, math.max<double>(0, total - (_to - _from)));
                widget.state.setRange(m, a, a + _to - _from);
                widget.onShow(m.start);
            }
          },
          child: SizedBox(
            height: 60,
            child: CustomPaint(size: Size.infinite, painter: _RangePainter(m, tk, len, side, widget.state.repaint)),
          ),
        ),
      );
    });
  }
}

class _RangePainter extends CustomPainter {
  _RangePainter(this.m, this.tk, this.len, this.side, Listenable repaint)
      : start = m.start,
        super(repaint: repaint);
  final MediaItem m;
  final SereneTokens tk;
  final double len, side, start;

  @override
  void paint(Canvas c, Size size) {
    final total = m.source.total, w = size.width - side * 2;
    if (total <= 0) return;
    final all = Rect.fromLTRB(side, 5, size.width - side, size.height - 5);
    c.save();
    c.clipRRect(RRect.fromRectAndRadius(all, const Radius.circular(8)));
    c.drawRect(all, Paint()..color = tk.sunk);
    const n = 9;
    for (var k = 0; k < n; k++) {
      final im = m.source.thumbAt((k + .5) / n * total);
      if (im == null) continue;
      final r = Rect.fromLTWH(all.left + k * w / n, all.top, w / n + 1, all.height);
      final src = Size(im.width.toDouble(), im.height.toDouble());
      c.drawImageRect(im, Alignment.center.inscribe(applyBoxFit(BoxFit.cover, src, r.size).source, Offset.zero & src), r, Paint()..filterQuality = FilterQuality.medium);
    }
    final l = side + start / total * w, r = side + math.min(1, (start + len) / total) * w;
    final dim = Paint()..color = const Color(0x99000000);
    c.drawRect(Rect.fromLTRB(all.left, all.top, l, all.bottom), dim);
    c.drawRect(Rect.fromLTRB(r, all.top, all.right, all.bottom), dim);
    c.restore();
    final inner = Rect.fromLTRB(l, 5, math.max(l + 2, r), size.height - 5);
    c.drawDRRect(
      RRect.fromRectAndRadius(Rect.fromLTRB(l - side, 1, inner.right + side, size.height - 1), const Radius.circular(kRadius)),
      RRect.fromRectAndRadius(inner, const Radius.circular(3)),
      Paint()..color = tk.accent,
    );
    final bar = Paint()
      ..color = tk.onAccent
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    for (final gx in [l - side / 2, inner.right + side / 2]) {
      c.drawLine(Offset(gx, size.height / 2 - 9), Offset(gx, size.height / 2 + 9), bar);
    }
  }

  @override
  bool shouldRepaint(_RangePainter old) => old.start != start || old.len != len || old.tk != tk;
}

/// Sóng nhạc cả bài: kéo để chọn chỗ nhạc bắt đầu. Phần tô đậm là đoạn vào video.
class MusicWave extends StatelessWidget {
  const MusicWave({super.key, required this.state, required this.onDone});
  final VideoState state;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final m = state.music!;
    return Semantics(
      label: 'Chọn chỗ nhạc bắt đầu, đang từ giây ${m.offset.toStringAsFixed(1)}',
      child: LayoutBuilder(
        builder: (context, box) {
          void set(double x) => state.setMusicOffset(x / box.maxWidth * m.seconds);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              set(d.localPosition.dx);
              onDone();
            },
            onHorizontalDragUpdate: (d) => set(d.localPosition.dx),
            onHorizontalDragEnd: (_) => onDone(),
            child: SizedBox(height: 56, child: CustomPaint(size: Size.infinite, painter: _WavePainter(m.peaks, m.offset / m.seconds, math.min(1.0, (m.offset + state.duration) / m.seconds), m.offset, context.tk))),
          );
        },
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.peaks, this.from, this.to, this.at, this.tk);
  final List<double> peaks;
  final double from, to, at;
  final SereneTokens tk;

  @override
  void paint(Canvas c, Size size) {
    if (peaks.isEmpty) return;
    c.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(kRadius)), Paint()..color = tk.sunk);
    final p = Paint()
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    for (var x = 4.0; x < size.width - 2; x += 5) {
      final f = x / size.width;
      final a = (f * peaks.length).floor(), b = math.max(a + 1, ((x + 5) / size.width * peaks.length).ceil());
      final v = peaks.sublist(a, math.min(b, peaks.length)).fold(0.0, math.max);
      final h = math.max(2.0, v * (size.height - 16));
      p.color = f >= from && f <= to ? tk.accent : tk.muted.withValues(alpha: .4);
      c.drawLine(Offset(x, size.height / 2 - h / 2), Offset(x, size.height / 2 + h / 2), p);
    }
    final x = from * size.width;
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x.clamp(0, size.width - 4), 0, 4, size.height), const Radius.circular(2)), Paint()..color = tk.text);
    final tp = TextPainter(text: TextSpan(text: '${at ~/ 60}:${(at % 60).toStringAsFixed(1).padLeft(4, '0')}', style: TextStyle(fontFamily: 'WhaleSans', fontSize: 11, height: 1.2, fontWeight: FontWeight.w700, color: tk.panel, fontFeatures: const [FontFeature.tabularFigures()])), textDirection: TextDirection.ltr)..layout();
    final left = (x + 8).clamp(4.0, math.max(4.0, size.width - tp.width - 16)).toDouble();
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(left, 4, tp.width + 10, tp.height + 5), const Radius.circular(5)), Paint()..color = tk.text);
    tp.paint(c, Offset(left + 5, 6.5));
    tp.dispose();
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.from != from || old.to != to || old.peaks != peaks || old.tk != tk;
}
