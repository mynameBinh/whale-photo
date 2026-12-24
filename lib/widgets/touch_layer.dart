import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../engine/pipeline.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';

/// Lớp chạm của Khuyết điểm và cọ Trang điểm: một ngón chấm / vẽ, hai ngón phóng to và di chuyển.
/// Lúc ngón tay che mất chỗ đang làm thì có kính lúp nổi phía trên.
class TouchLayer extends StatefulWidget {
  const TouchLayer({super.key, required this.child, required this.image, required this.zoom});
  final Widget child;
  final RgbaImage image;
  final TransformationController zoom;

  @override
  State<TouchLayer> createState() => _TouchLayerState();
}

class _TouchLayerState extends State<TouchLayer> {
  final _down = <int>{};
  Offset? _at, _hover;
  bool _finger = false;

  // Ảnh cho kính lúp, giữ lại giữa các nét để kính không đen lúc mới chạm.
  ui.Image? _lens;
  RgbaImage? _lensOf;

  @override
  void initState() {
    super.initState();
    _loadLens();
  }

  @override
  void didUpdateWidget(TouchLayer old) {
    super.didUpdateWidget(old);
    _loadLens();
  }

  @override
  void dispose() {
    _lens?.dispose();
    super.dispose();
  }

  void _loadLens() {
    final im = widget.image;
    if (identical(im, _lensOf)) return;
    _lensOf = im;
    ui.decodeImageFromPixels(im.pixels, im.width, im.height, ui.PixelFormat.rgba8888, (out) {
      if (!mounted || !identical(_lensOf, im)) return out.dispose();
      _lens?.dispose();
      setState(() => _lens = out);
    });
  }

  double get _scale => widget.zoom.value.getMaxScaleOnAxis();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tool = s.touchTool, tk = context.tk;
    final brush = tool == 'brush' ? s.brush.sizes[s.brush.kind] : tool == 'back' ? 16.0 : s.healSize;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, h = box.maxHeight;
      double u(Offset p) => (p.dx / w).clamp(0, 1);
      double v(Offset p) => (p.dy / h).clamp(0, 1);
      return ValueListenableBuilder(
        valueListenable: widget.zoom,
        builder: (context, _, child) {
          final k = _scale, d = brush / k;
          final ring = _at ?? _hover;
          return MouseRegion(
            cursor: SystemMouseCursors.none,
            onHover: (e) => setState(() => _hover = e.localPosition),
            onExit: (_) => setState(() => _hover = null),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                _down.add(e.pointer);
                if (_down.length > 1) {
                  s.touchCancel();
                  setState(() => _at = null);
                  return;
                }
                _finger = e.kind != PointerDeviceKind.mouse;
                s.touchStart(u(e.localPosition), v(e.localPosition), d / 2 / w);
                setState(() => _at = e.localPosition);
              },
              onPointerMove: (e) {
                if (_at == null) return;
                s.touchMove(u(e.localPosition), v(e.localPosition));
                setState(() => _at = e.localPosition);
              },
              onPointerUp: (e) {
                _down.remove(e.pointer);
                if (_at == null) return;
                setState(() => _at = null);
                s.touchEnd();
              },
              onPointerCancel: (e) {
                _down.remove(e.pointer);
                s.touchCancel();
                setState(() => _at = null);
              },
              child: Stack(fit: StackFit.expand, clipBehavior: Clip.none, children: [
                child!,
                IgnorePointer(child: CustomPaint(painter: _MarksPainter(s.live.toList(), tool == 'back' ? s.healRings : const [], tk.accent, k))),
                if (s.sizing case final double z)
                  Center(child: IgnorePointer(child: _ring(z / k, k)))
                else if (ring != null && !(_finger && _at != null && tool == 'brush' && brush < 12))
                  Positioned(left: ring.dx - d / 2, top: ring.dy - d / 2, child: IgnorePointer(child: _ring(d, k))),
                if (_at != null && _finger && _lens != null) _loupe(_at!, w, h, k, d, s),
              ]),
            ),
          );
        },
        child: widget.child,
      );
    });
  }

  Widget _ring(double d, double k) => CustomPaint(size: Size.square(d), painter: _RingPainter(k));

  Widget _loupe(Offset p, double w, double h, double k, double d, EditorState s) {
    const size = 104.0, more = 2.2;
    final r = size / 2 / k;
    // Kính nằm trên ngón tay; sát mép trên thì nhảy sang bên.
    var c = Offset(p.dx, p.dy - (size / 2 + 62) / k);
    if (widget.zoom.toScene(Offset.zero).dy > c.dy - r) c = Offset(p.dx + (p.dx < w / 2 ? 1 : -1) * (size / 2 + 52) / k, p.dy);
    return Positioned(
      left: c.dx - r,
      top: c.dy - r,
      width: r * 2,
      height: r * 2,
      child: IgnorePointer(
        child: Container(
          decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.black, boxShadow: [BoxShadow(color: const Color(0x55000000), blurRadius: 10 / k)]),
          foregroundDecoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2 / k)),
          clipBehavior: Clip.antiAlias,
          child: Stack(children: [
            Positioned(
              left: r - p.dx * more,
              top: r - p.dy * more,
              width: w * more,
              height: h * more,
              child: Stack(fit: StackFit.expand, children: [
                RawImage(image: _lens, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                CustomPaint(painter: _MarksPainter(s.live.toList(), const [], Colors.white, k)),
              ]),
            ),
            Center(child: _ring(math.min(d * more, r * 2), k)),
          ]),
        ),
      ),
    );
  }
}

/// Vòng cỡ cọ: viền trắng có nét tối bên ngoài để thấy rõ trên mọi nền.
class _RingPainter extends CustomPainter {
  _RingPainter(this.k);
  final double k;

  @override
  void paint(Canvas canvas, Size size) => _circle(canvas, size.center(Offset.zero), size.width / 2, k);

  @override
  bool shouldRepaint(_RingPainter old) => old.k != k;
}

void _circle(Canvas canvas, Offset c, double r, double k) {
  final p = Paint()..style = PaintingStyle.stroke;
  canvas.drawCircle(c, r, p
    ..color = const Color(0x59000000)
    ..strokeWidth = 3.4 / k);
  canvas.drawCircle(c, r, p
    ..color = Colors.white
    ..strokeWidth = 1.7 / k);
}

/// Nét đang vẽ và vòng các đốm đã chấm.
class _MarksPainter extends CustomPainter {
  _MarksPainter(this.live, this.rings, this.accent, this.k);
  final List<LiveStroke> live;
  final List<(double, double, double)> rings;
  final Color accent;
  final double k;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    for (final s in live) {
      final w = s.width * size.width;
      final erase = s.kind == 3, soft = const {0: .26, 1: .08, 2: .04}[s.kind] ?? .0;
      final paint = Paint()
        ..color = Color(0xFF000000 | s.color).withValues(alpha: erase ? .45 : s.opacity * (s.kind == 0 ? .8 : 1))
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w * (1 - soft)
        ..blendMode = s.kind == 0 ? BlendMode.softLight : BlendMode.srcOver;
      if (soft > 0) paint.maskFilter = MaskFilter.blur(ui.BlurStyle.normal, w * soft * .5);
      final path = Path()..moveTo(s.pts[0] * size.width, s.pts[1] * size.height);
      for (var i = 2; i + 1 < s.pts.length; i += 2) {
        path.lineTo(s.pts[i] * size.width, s.pts[i + 1] * size.height);
      }
      if (s.pts.length < 4) path.lineTo(s.pts[0] * size.width + .01, s.pts[1] * size.height);
      canvas.drawPath(path, paint);
    }
    for (final (u, v, r) in rings) {
      final c = Offset(u * size.width, v * size.height), rad = math.max(5 / k, r * size.width);
      _circle(canvas, c, rad, k);
    }
  }

  @override
  bool shouldRepaint(_MarksPainter old) => true;
}
