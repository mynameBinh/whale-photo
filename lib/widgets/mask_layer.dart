import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../engine/ai/mask_parts.dart';
import '../engine/ai/select.dart';
import '../model/tools.dart';
import '../state/editor_state.dart';

/// Lớp chạm chọn vùng của Tẩy và Whale: một ngón chọn, hai ngón phóng to và di chuyển.
/// Nét vẽ hiện ngay dưới ngón tay. Vùng nào cũng luôn có nút x nằm ngay bên ngoài (khung ở góc, nét ở điểm cuối);
/// khung còn kéo đi, kéo góc để đổi cỡ được, nét và vật thì chỉ xoá.
class MaskLayer extends StatefulWidget {
  const MaskLayer({super.key, required this.child, required this.tool, required this.zoom});
  final Widget child;

  /// 'erase' hoặc 'whale'.
  final String tool;
  final TransformationController zoom;

  @override
  State<MaskLayer> createState() => _MaskLayerState();
}

enum _Grip { fresh, move, corner }

class _MaskLayerState extends State<MaskLayer> {
  final _down = <int>{};
  Offset? _at, _from, _hover;
  bool _moved = false;

  // Nét đang vẽ. Nét khoanh vật còn nằm lại cho tới khi vật được tách xong.
  List<(double, double)>? _line;
  bool _waiting = false;

  // Khung đang kéo (0..1), và khung cũ nếu đang dời hoặc đổi cỡ.
  Rect? _box;
  MaskPart? _held;
  _Grip _grip = _Grip.fresh;
  Offset _fixed = Offset.zero;

  // Hình của các vật tự tách. Hình cũ còn hiện tới khi hình mới sẵn sàng.
  final _pics = <MaskPart, (Object, ui.Image?)>{};

  @override
  void dispose() {
    for (final (_, im) in _pics.values) {
      im?.dispose();
    }
    super.dispose();
  }

  void _sync(EditorState s) {
    _pics.removeWhere((p, v) {
      if (s.maskParts.contains(p)) return false;
      v.$2?.dispose();
      return true;
    });
    for (final p in s.maskParts) {
      final b = p.bits;
      if (b == null || identical(_pics[p]?.$1, b)) continue;
      _pics[p] = (b, _pics[p]?.$2);
      final px = Uint32List(b.length);
      for (var i = 0; i < b.length; i++) {
        if (b[i] == 1) px[i] = 0xFF6048E8; // đỏ hồng, thứ tự byte R G B A
      }
      ui.decodeImageFromPixels(px.buffer.asUint8List(), p.bw, p.bh, ui.PixelFormat.rgba8888, (im) {
        final now = _pics[p];
        if (!mounted || now == null || !identical(now.$1, b)) return im.dispose();
        now.$2?.dispose();
        setState(() => _pics[p] = (b, im));
      });
    }
    if (_waiting && !s.selecting && _pics.values.every((v) => v.$2 != null)) {
      _waiting = false;
      _line = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    _sync(s);
    final whale = widget.tool == 'whale', mode = s.modeFor(widget.tool);
    final box = whale && mode == 0, smart = !whale && mode == 0, less = mode == 2;
    final sizer = toolById(widget.tool).slidersFor(mode).firstOrNull;
    final brush = whale || sizer == null ? 36.0 : s.value(widget.tool, sizer);
    return LayoutBuilder(builder: (context, c) {
      final size = c.biggest;
      (double, double) uv(Offset p) => ((p.dx / size.width).clamp(0, 1), (p.dy / size.height).clamp(0, 1));
      Offset uo(Offset p) => Offset(uv(p).$1, uv(p).$2);

      return ValueListenableBuilder(
        valueListenable: widget.zoom,
        builder: (context, _, child) {
          final k = widget.zoom.value.getMaxScaleOnAxis(), d = (smart ? 5.0 : brush) / k;

          void cancel() => setState(() {
                if (!_waiting) _line = null;
                _box = null;
                _held = null;
                _at = null;
              });

          // Nút x gần chỗ chạm nhất.
          MaskPart? crossAt(Offset p) {
            MaskPart? best;
            var near = 20 / k;
            MaskPart.crosses(s.maskParts, size, 13 / k).forEach((q, o) {
              if ((o - p).distance <= near) (best, near) = (q, (o - p).distance);
            });
            return best;
          }

          void start(PointerDownEvent e) {
            _down.add(e.pointer);
            if (_down.length > 1) return cancel();
            if (s.busy || s.selecting || _waiting) return;
            final p = e.localPosition;
            setState(() {
              _at = _from = p;
              _moved = false;
              if (!box) {
                _line = [uv(p)];
                return;
              }
              _grip = _Grip.fresh;
              _held = null;
              for (final q in s.maskParts.reversed) {
                final u = q.rect;
                if (u == null) continue;
                final r = _scale(u, size);
                // Kéo góc để đổi cỡ, kéo bên trong để dời.
                final corners = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
                final near = [for (final v in corners) (v - p).distance];
                final i = near.indexOf(near.reduce(math.min));
                if (near[i] < math.min(24 / k, r.shortestSide * .35 + 8 / k)) {
                  _grip = _Grip.corner;
                  _fixed = uo(corners[(i + 2) % 4]);
                } else if (r.contains(p)) {
                  _grip = _Grip.move;
                } else {
                  continue;
                }
                _held = q;
                break;
              }
            });
          }

          void move(PointerMoveEvent e) {
            final from = _from;
            if (_at == null || from == null) return;
            final p = e.localPosition;
            // Nhích nhẹ vẫn là chạm; trên nút x thì phải kéo hẳn mới tính là vẽ.
            if (!_moved && (p - from).distance < (box || smart || crossAt(from) != null ? 7 : 2) / k) return;
            setState(() {
              _moved = true;
              _at = p;
              if (!box) {
                _line?.add(uv(p));
                return;
              }
              switch (_grip) {
                case _Grip.fresh:
                  _box = Rect.fromPoints(uo(from), uo(p));
                case _Grip.corner:
                  _box = Rect.fromPoints(_fixed, uo(p));
                case _Grip.move:
                  final r = _held!.rect!;
                  _box = r.shift(Offset(((p.dx - from.dx) / size.width).clamp(-r.left, 1 - r.right), ((p.dy - from.dy) / size.height).clamp(-r.top, 1 - r.bottom)));
              }
            });
          }

          void end(PointerUpEvent e) {
            _down.remove(e.pointer);
            final from = _from;
            if (_at == null || from == null) return;
            final line = _line, r = _box, held = _held, cross = _moved ? null : crossAt(from);
            final keep = smart && _moved;
            setState(() {
              _at = null;
              _box = null;
              _held = null;
              _waiting = keep;
              if (!keep) _line = null;
            });
            if (cross != null) return s.removeMask(cross);
            // Chạm nhẹ vào chỗ đã chọn thì không thêm gì.
            if (!_moved && !less && s.maskAt(uv(from).$1, uv(from).$2) != null) return;
            if (box) {
              if (r == null || r.width * size.width < 8 / k || r.height * size.height < 8 / k) return;
              held == null ? s.addMask(MaskPart.box(r)) : s.moveMask(held, r);
              return;
            }
            if (line == null) return;
            if (smart) {
              _moved ? s.selectStroke(line) : s.selectAt(line.first.$1, line.first.$2);
              return;
            }
            final loop = whale && !less && Stroke([for (final (u, v) in line) (u * size.width, v * size.height)], d / 2).isLoop;
            s.addMask(MaskPart.stroke(line, d / 2 / size.width, less: less, loop: loop));
          }

          final drawing = _at != null && _moved;
          final ring = box || smart ? null : _at ?? _hover;
          return MouseRegion(
            cursor: box || smart ? SystemMouseCursors.precise : SystemMouseCursors.none,
            onHover: (e) => setState(() => _hover = e.localPosition),
            onExit: (_) => setState(() => _hover = null),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: start,
              onPointerMove: move,
              onPointerUp: end,
              onPointerCancel: (e) {
                _down.remove(e.pointer);
                cancel();
              },
              child: Stack(fit: StackFit.expand, children: [
                child!,
                IgnorePointer(
                  child: CustomPaint(
                    painter: _MaskPainter(
                      parts: s.maskParts,
                      pics: _pics,
                      line: _line == null || (!drawing && !_waiting && (smart || _at == null)) ? null : MaskPart.stroke(_line!.toList(), d / 2 / size.width, less: less),
                      box: _box,
                      held: _held,
                      k: k,
                      ring: ring == null ? null : (ring, d),
                      crosses: !s.busy,
                    ),
                  ),
                ),
                if (s.selecting) const Align(alignment: Alignment.topCenter, child: LinearProgressIndicator(minHeight: 3)),
                if (s.busy) const ColoredBox(color: Color(0x55000000), child: Center(child: CircularProgressIndicator())),
              ]),
            ),
          );
        },
        child: widget.child,
      );
    });
  }
}

Rect _scale(Rect r, Size s) => Rect.fromLTRB(r.left * s.width, r.top * s.height, r.right * s.width, r.bottom * s.height);

/// Các vùng đã chọn, nét hoặc khung đang kéo, nút x của từng vùng, vòng cỡ cọ.
class _MaskPainter extends CustomPainter {
  _MaskPainter({required this.parts, required this.pics, required this.line, required this.box, required this.held, required this.k, required this.ring, required this.crosses});
  final List<MaskPart> parts;
  final Map<MaskPart, (Object, ui.Image?)> pics;
  final MaskPart? line, held;
  final Rect? box;
  final double k;
  final (Offset, double)? ring;
  final bool crosses;

  static const _red = Color(0xFFE84860);

  @override
  void paint(Canvas canvas, Size size) {
    final boxes = [for (final p in parts) if (p.rect case final r?) p == held ? box ?? r : r, if (held == null && box != null) box!];
    if (parts.isNotEmpty || line != null || boxes.isNotEmpty) {
      canvas.save();
      canvas.clipRect(Offset.zero & size);
      // Vẽ đặc vào một lớp rồi mới làm trong: các nét chồng nhau vẫn một màu đều.
      canvas.saveLayer(Offset.zero & size, Paint()..color = const Color(0x80FFFFFF));
      for (final p in parts) {
        if (p.rect case final r?) {
          canvas.drawRect(_scale(p == held ? box ?? r : r, size), Paint()..color = _red);
        } else if (p.bits != null) {
          if (pics[p]?.$2 case final im?) canvas.drawImageRect(im, Offset.zero & Size(im.width.toDouble(), im.height.toDouble()), _scale(p.area, size), Paint()..filterQuality = FilterQuality.medium);
        } else {
          _stroke(canvas, size, p);
        }
      }
      if (held == null && box != null) canvas.drawRect(_scale(box!, size), Paint()..color = _red);
      if (line case final l?) _stroke(canvas, size, l);
      canvas.restore();
      canvas.restore();
    }
    for (final r in boxes) {
      _frame(canvas, _scale(r, size));
    }
    if (crosses) {
      // Khung đang kéo thì nút x đi theo.
      final now = held == null || box == null ? parts : [for (final p in parts) p == held ? MaskPart.box(box!) : p];
      for (final o in MaskPart.crosses(now, size, 13 / k).values) {
        _cross(canvas, o);
      }
    }
    if (ring case (final c, final d)) _twice((p) => canvas.drawCircle(c, d / 2, p));
  }

  void _stroke(Canvas canvas, Size size, MaskPart p) {
    final path = Path()..moveTo(p.pts.first.$1 * size.width, p.pts.first.$2 * size.height);
    for (final (u, v) in p.pts.skip(1)) {
      path.lineTo(u * size.width, v * size.height);
    }
    if (p.pts.length == 1) path.relativeLineTo(.01, 0);
    final ink = Paint()
      ..color = _red
      ..blendMode = p.less ? BlendMode.dstOut : BlendMode.srcOver;
    if (p.loop) canvas.drawPath(path, ink);
    canvas.drawPath(path, ink
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = p.radius * 2 * size.width);
  }

  void _twice(void Function(Paint p) draw) {
    draw(Paint()
      ..style = PaintingStyle.stroke
      ..color = const Color(0x59000000)
      ..strokeWidth = 3.4 / k);
    draw(Paint()
      ..style = PaintingStyle.stroke
      ..color = Colors.white
      ..strokeWidth = 1.7 / k);
  }

  void _frame(Canvas canvas, Rect r) {
    _twice((p) => canvas.drawRect(r, p));
    final a = math.min(16 / k, r.shortestSide / 3);
    for (final (c, x, y) in [(r.topLeft, 1, 1), (r.topRight, -1, 1), (r.bottomRight, -1, -1), (r.bottomLeft, 1, -1)]) {
      canvas.drawPath(
        Path()
          ..moveTo(c.dx + a * x, c.dy)
          ..lineTo(c.dx, c.dy)
          ..lineTo(c.dx, c.dy + a * y),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Colors.white
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 4 / k,
      );
    }
  }

  void _cross(Canvas canvas, Offset c) {
    canvas.drawCircle(c, 11 / k, Paint()..color = const Color(0xE6141210));
    canvas.drawCircle(c, 11 / k, Paint()
      ..style = PaintingStyle.stroke
      ..color = Colors.white
      ..strokeWidth = 1.4 / k);
    final a = 3.8 / k, p = Paint()
      ..color = Colors.white
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.8 / k;
    canvas.drawLine(c - Offset(a, a), c + Offset(a, a), p);
    canvas.drawLine(c - Offset(a, -a), c + Offset(a, -a), p);
  }

  @override
  bool shouldRepaint(_MaskPainter old) => true;
}
