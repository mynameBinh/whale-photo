import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';
import '../video/composer.dart';
import '../video/media.dart';
import '../video/video_state.dart';

const _rulerH = 20.0, _clipH = 58.0, _musicH = 32.0, _gap = 8.0, _grip = 16.0;

enum _Drag { none, pan, left, right }

/// Dòng thời gian: vạch phát đứng yên ở giữa, kéo ngang để tua, chụm hai ngón để phóng to.
/// Chạm một cảnh để chọn rồi kéo hai mép để cắt; giữ một cảnh và kéo để đổi chỗ.
class VideoTimeline extends StatefulWidget {
  const VideoTimeline({super.key, required this.state, required this.time, required this.onSeek, required this.onPause});
  final VideoState state;
  final ValueNotifier<double> time;
  final ValueChanged<double> onSeek;
  final VoidCallback onPause;

  @override
  State<VideoTimeline> createState() => _VideoTimelineState();
}

class _VideoTimelineState extends State<VideoTimeline> with SingleTickerProviderStateMixin {
  late final _fling = AnimationController.unbounded(vsync: this)..addListener(_onFling);

  /// Điểm ảnh cho mỗi giây.
  final _zoom = ValueNotifier<double>(56);

  /// Giây đang nằm giữa màn khi kéo mép (lúc đó hình xem trước chạy theo mép chứ không theo vạch giữa).
  final _hold = ValueNotifier<double?>(null);

  /// Đang nhấc cảnh nào để đổi chỗ, ngón tay ở đâu, sẽ thả vào đâu.
  final _lift = ValueNotifier<(int, double, int)?>(null);

  _Drag _drag = _Drag.none;
  Offset _down = Offset.zero;
  double _startZoom = 56, _startView = 0, _startAt = 0, _startLen = 0;
  double? _snapped;
  double _width = 0;

  VideoState get _s => widget.state;
  double get _view => _hold.value ?? widget.time.value;
  double _x(double t) => _width / 2 + (t - _view) * _zoom.value;
  double _t(double x) => _view + (x - _width / 2) / _zoom.value;

  @override
  void dispose() {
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

  void _zoomTo(double z) => _zoom.value = z.clamp(14.0, 260.0);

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

  bool _onClips(double y) => y >= _rulerH && y <= _rulerH + _clipH;

  void _scaleStart(ScaleStartDetails d) {
    _fling.stop();
    widget.onPause();
    _startZoom = _zoom.value;
    _startView = widget.time.value;
    _drag = _Drag.pan;
    final p = _pickedShot;
    if (d.pointerCount > 1 || p == null || !_onClips(_down.dy)) return;
    // Mép bắt được cả ở phía ngoài cảnh, cho ngón tay to.
    final l = _x(p.start), r = _x(p.end);
    final dl = (_down.dx - l).abs(), dr = (_down.dx - r).abs();
    if (math.min(dl, dr) > 26) return;
    _drag = dl < dr ? _Drag.left : _Drag.right;
    final m = _s.picked!;
    _startAt = m.start;
    _startLen = p.length;
    _snapped = null;
    _hold.value = widget.time.value;
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    final dx = d.localFocalPoint.dx - _down.dx;
    switch (_drag) {
      case _Drag.none:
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
        _s.setLength(_s.picked!, _snap(p.start + _startLen + dx / _zoom.value) - p.start);
        _seek(_pickedShot!.end - 1 / videoFps);
      case _Drag.left:
        final m = _s.picked;
        if (m == null) return;
        final by = dx / _zoom.value;
        if (m.isVideo) {
          final end = _startAt + _startLen;
          _s.setRange(m, math.min(_startAt + by, end - minShotSeconds), end);
        } else {
          _s.setLength(m, _startLen - by);
        }
        final p = _pickedShot!;
        // Mép phải đứng yên trên màn hình, mép trái đi theo ngón tay.
        _hold.value = _startView - (_startLen - p.length);
        _seek(p.start);
    }
  }

  /// Hít vào phách khi mép ở gần, rung nhẹ để biết.
  double _snap(double t) {
    if (_s.music == null || !_s.beatSync) return t;
    final b = _s.grid.nearest(t);
    if ((b - t).abs() * _zoom.value > 9) {
      _snapped = null;
      return t;
    }
    if (_snapped != b) HapticFeedback.selectionClick();
    _snapped = b;
    return b;
  }

  void _scaleEnd(ScaleEndDetails d) {
    final was = _drag;
    _drag = _Drag.none;
    if (was == _Drag.left || was == _Drag.right) {
      _hold.value = null;
      return;
    }
    final v = -d.velocity.pixelsPerSecond.dx / _zoom.value;
    if (d.pointerCount == 0 && v.abs() > .8) _fling.animateWith(FrictionSimulation(.04, widget.time.value, v));
  }

  void _tap(TapUpDetails d) {
    _fling.stop();
    final s = _onClips(d.localPosition.dy) ? _shotAtX(d.localPosition.dx) : null;
    if (s == null) {
      _s.pick(null);
      return;
    }
    HapticFeedback.selectionClick();
    final m = _s.items[s.items.first];
    final again = _s.picked == m;
    _s.pick(again ? null : m);
    final t = widget.time.value;
    if (!again && (t < s.start || t >= s.end)) {
      widget.onPause();
      _seek(s.start);
    }
  }

  void _liftStart(LongPressStartDetails d) {
    final s = _onClips(d.localPosition.dy) ? _shotAtX(d.localPosition.dx) : null;
    if (s == null || _s.items.length < 2) return;
    widget.onPause();
    HapticFeedback.mediumImpact();
    _lift.value = (s.index, d.localPosition.dx, s.index);
  }

  void _liftMove(LongPressMoveUpdateDetails d) {
    final l = _lift.value;
    if (l == null) return;
    var to = 0;
    for (final s in _s.timeline.shots) {
      if (s.index != l.$1 && d.localPosition.dx > _x((s.start + s.end) / 2)) to++;
    }
    if (to != l.$3) HapticFeedback.selectionClick();
    _lift.value = (l.$1, d.localPosition.dx, to);
  }

  void _liftEnd(LongPressEndDetails _) {
    final l = _lift.value;
    _lift.value = null;
    if (l == null) return;
    final m = _s.items[l.$1];
    _s.move(l.$1, l.$3);
    _s.pick(m);
    _seek(_s.shotOf(l.$3)?.start ?? 0);
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    widget.onPause();
    if (HardwareKeyboard.instance.isControlPressed) {
      _zoomTo(_zoom.value * math.exp(-e.scrollDelta.dy / 300));
    } else {
      _seek(widget.time.value + (e.scrollDelta.dx + e.scrollDelta.dy) / _zoom.value);
    }
  }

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
              label: 'Dòng thời gian, ${_s.items.length} cảnh. Kéo ngang để tua, chạm một cảnh để chọn.',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: _tap,
                onScaleStart: _scaleStart,
                onScaleUpdate: _scaleUpdate,
                onScaleEnd: _scaleEnd,
                onLongPressStart: _liftStart,
                onLongPressMoveUpdate: _liftMove,
                onLongPressEnd: _liftEnd,
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _TimelinePainter(_s, tk, widget.time, _hold, _zoom, _lift, _s.picked),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          right: 4,
          bottom: 0,
          child: Row(children: [
            _ZoomButton(Icons.remove, 'Thu nhỏ timeline', () => _zoomTo(_zoom.value / 1.5)),
            _ZoomButton(Icons.add, 'Phóng to timeline', () => _zoomTo(_zoom.value * 1.5)),
          ]),
        ),
      ]);
    });
  }
}

class _ZoomButton extends StatelessWidget {
  const _ZoomButton(this.icon, this.tip, this.onTap);
  final IconData icon;
  final String tip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints(minWidth: 40, minHeight: 32),
        padding: EdgeInsets.zero,
        onPressed: onTap,
        icon: Icon(icon, size: 18, color: context.tk.muted),
      );
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter(this.s, this.tk, this.time, this.hold, this.zoom, this.lift, this.picked)
      : timeline = s.timeline,
        super(repaint: Listenable.merge([time, hold, zoom, lift, s.repaint]));
  final VideoState s;
  final SereneTokens tk;
  final ValueNotifier<double> time, zoom;
  final ValueNotifier<double?> hold;
  final ValueNotifier<(int, double, int)?> lift;
  final MediaItem? picked;
  final Timeline timeline;

  @override
  void paint(Canvas c, Size size) {
    c.clipRect(Offset.zero & size);
    final pps = zoom.value, view = hold.value ?? time.value, mid = size.width / 2;
    double x(double t) => mid + (t - view) * pps;
    final from = math.max(0.0, view - mid / pps), to = view + mid / pps;

    _ruler(c, size, x, pps, from, to);

    final l = lift.value;
    for (final sh in timeline.shots) {
      if (sh.end < from || sh.start > to) continue;
      final m = s.items[sh.items.first];
      final r = Rect.fromLTRB(x(sh.start) + 1, _rulerH, x(sh.end) - 1, _rulerH + _clipH);
      _clip(c, r, m, sh, pps, size.width, faded: l?.$1 == sh.index);
    }
    final p = picked;
    if (p != null && l == null) {
      final i = s.items.indexOf(p);
      final sh = i < 0 ? null : s.shotOf(i);
      if (sh != null) _grips(c, Rect.fromLTRB(x(sh.start), _rulerH, x(sh.end), _rulerH + _clipH), sh.length);
    }
    _music(c, size, x, pps, from, to);
    if (l != null) _lifted(c, l, x);

    // Vạch phát.
    final at = x(time.value);
    final line = Paint()
      ..color = tk.text
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    c.drawLine(Offset(at, _rulerH - 6), Offset(at, _rulerH + _clipH + _gap + _musicH + 4), line);
    c.drawCircle(Offset(at, _rulerH - 6), 4, Paint()..color = tk.text);
  }

  void _ruler(Canvas c, Size size, double Function(double) x, double pps, double from, double to) {
    var step = 60.0;
    for (final v in const [.5, 1.0, 2.0, 5.0, 10.0, 15.0, 30.0]) {
      if (v * pps >= 52) {
        step = v;
        break;
      }
    }
    for (var i = (from / step).floor(); i * step <= math.min(to, timeline.duration + .01); i++) {
      final t = i * step;
      final label = step < 1 ? '${t.toStringAsFixed(1)}s' : '${t ~/ 60}:${(t % 60).round().toString().padLeft(2, '0')}';
      _text(c, label, Offset(x(t), 2), 10, tk.muted, center: true);
    }
  }

  void _clip(Canvas c, Rect r, MediaItem m, Shot sh, double pps, double width, {bool faded = false}) {
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(8));
    c.save();
    c.clipRRect(rr);
    c.drawRect(r, Paint()..color = tk.sunk);
    final cover = m.cover;
    if (cover != null) {
      // Dải phim: mỗi ô là khung ở đúng thời điểm đó.
      final tile = (_clipH * cover.width / cover.height).clamp(34.0, 96.0);
      final first = math.max(0, ((0 - r.left) / tile).floor());
      final paint = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, faded ? .3 : 1);
      for (var k = first; r.left + k * tile < math.min(r.right, width); k++) {
        final im = m.isVideo ? (m.source.thumbAt(m.clipTime((k + .5) * tile / pps)) ?? cover) : cover;
        _cover(c, im, Rect.fromLTWH(r.left + k * tile, r.top, tile, r.height), paint);
      }
    }
    if (r.width > 44) {
      final label = '${sh.length.toStringAsFixed(1)}s';
      final at = Offset(math.max(r.left, 0) + 6, r.bottom - 17);
      c.drawRRect(RRect.fromRectAndRadius(at.translate(-3, -1) & const Size(32, 15), const Radius.circular(5)), Paint()..color = const Color(0x99000000));
      _text(c, label, at, 10, Colors.white, bold: true);
    }
    c.restore();
  }

  void _cover(Canvas c, ui.Image im, Rect r, Paint p) {
    final src = Size(im.width.toDouble(), im.height.toDouble());
    final f = applyBoxFit(BoxFit.cover, src, r.size);
    c.drawImageRect(im, Alignment.center.inscribe(f.source, Offset.zero & src), r, p);
  }

  void _grips(Canvas c, Rect r, double seconds) {
    final edge = Paint()..color = tk.accent;
    final out = RRect.fromRectAndRadius(Rect.fromLTRB(r.left - _grip, r.top - 2, r.right + _grip, r.bottom + 2), const Radius.circular(9));
    c.drawDRRect(out, RRect.fromRectAndRadius(r.deflate(1), const Radius.circular(3)), edge);
    final bar = Paint()
      ..color = tk.onAccent
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    for (final gx in [r.left - _grip / 2, r.right + _grip / 2]) {
      c.drawLine(Offset(gx, r.center.dy - 9), Offset(gx, r.center.dy + 9), bar);
    }
  }

  void _music(Canvas c, Size size, double Function(double) x, double pps, double from, double to) {
    final m = s.music;
    final end = timeline.duration;
    if (end <= 0) return;
    final r = Rect.fromLTRB(x(0) + 1, _rulerH + _clipH + _gap, x(end) - 1, _rulerH + _clipH + _gap + _musicH);
    c.save();
    c.clipRRect(RRect.fromRectAndRadius(r, const Radius.circular(8)));
    c.drawRect(r, Paint()..color = m == null ? tk.sunk : tk.accent.withValues(alpha: .16));
    if (m == null) {
      _text(c, 'Chưa có nhạc', Offset(math.max(r.left, 0) + 10, r.top + 9), 11, tk.muted);
      c.restore();
      return;
    }
    final bar = Paint()
      ..color = tk.accent.withValues(alpha: .75)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var px = math.max(0.0, r.left + 2); px < math.min(size.width, r.right); px += 4) {
      final h = math.max(1.5, m.peakAt(from + (px - x(from)) / pps) * (_musicH - 10));
      c.drawLine(Offset(px, r.center.dy - h / 2), Offset(px, r.center.dy + h / 2), bar);
    }
    if (s.beatSync) {
      final dot = Paint()..color = tk.text.withValues(alpha: .55);
      final g = timeline.grid;
      if (g.interval * pps > 7) {
        for (final b in g.beats) {
          if (b > to || b > end) break;
          if (b >= from) c.drawCircle(Offset(x(b), r.bottom - 3), 1.6, dot);
        }
      }
    }
    c.restore();
  }

  void _lifted(Canvas c, (int, double, int) l, double Function(double) x) {
    // Vạch chỉ chỗ sẽ thả.
    final others = [for (final sh in timeline.shots) if (sh.index != l.$1) sh];
    final at = l.$3 < others.length ? others[l.$3].start : others.last.end;
    c.drawLine(Offset(x(at), _rulerH - 3), Offset(x(at), _rulerH + _clipH + 3), Paint()
      ..color = tk.accent
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round);
    final im = s.items[l.$1].cover;
    if (im == null) return;
    final r = Rect.fromCenter(center: Offset(l.$2, _rulerH + _clipH / 2), width: 52, height: _clipH + 6);
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(10));
    c.drawShadow(Path()..addRRect(rr), Colors.black, 8, true);
    c.save();
    c.clipRRect(rr);
    _cover(c, im, r, Paint()..filterQuality = FilterQuality.medium);
    c.restore();
  }

  void _text(Canvas c, String t, Offset at, double size, Color color, {bool center = false, bool bold = false}) {
    final tp = TextPainter(
      text: TextSpan(text: t, style: TextStyle(fontFamily: 'WhaleSans', fontSize: size, color: color, fontWeight: bold ? FontWeight.w700 : FontWeight.w500, fontFeatures: const [FontFeature.tabularFigures()])),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, center ? at.translate(-tp.width / 2, 0) : at);
    tp.dispose();
  }

  @override
  bool shouldRepaint(_TimelinePainter old) => old.timeline != timeline || old.picked != picked || old.tk != tk;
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
    final len = widget.state.secondsOf(m);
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
              case _Drag.none:
                break;
              case _Drag.left:
                widget.state.setRange(m, math.min(_from + by, _to - minShotSeconds), _to);
                widget.onShow(m.start);
              case _Drag.right:
                widget.state.setRange(m, _from, math.max(_to + by, _from + minShotSeconds));
                widget.onShow(m.start + m.length!);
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
      RRect.fromRectAndRadius(Rect.fromLTRB(l - side, 1, inner.right + side, size.height - 1), const Radius.circular(10)),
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
            child: SizedBox(height: 56, child: CustomPaint(size: Size.infinite, painter: _WavePainter(m.peaks, m.offset / m.seconds, math.min(1.0, (m.offset + state.duration) / m.seconds), context.tk))),
          );
        },
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.peaks, this.from, this.to, this.tk);
  final List<double> peaks;
  final double from, to;
  final SereneTokens tk;

  @override
  void paint(Canvas c, Size size) {
    if (peaks.isEmpty) return;
    c.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)), Paint()..color = tk.sunk);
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
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.from != from || old.to != to || old.peaks != peaks || old.tk != tk;
}
