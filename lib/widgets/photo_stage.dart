import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../engine/live_look.dart';
import '../engine/pipeline.dart';
import '../model/tools.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'crop_overlay.dart';
import 'gray_pick.dart';
import 'text_layer.dart';
import 'touch_layer.dart';

/// Khung ảnh đang chỉnh. Hỗ trợ xem gốc, so sánh trước/sau và chấm điểm xám.
class PhotoStage extends StatefulWidget {
  const PhotoStage({super.key, this.compare = false, this.grayPicking = false, this.holdToCompare = false, this.maskTool, this.zoomable = false, this.textMode = false, this.localMode = false, this.inset = EdgeInsets.zero});

  /// Chỗ chừa quanh ảnh cho bảng công cụ. Đổi giá trị thì ảnh lướt êm sang cỡ mới, luôn thấy trọn ảnh.
  final EdgeInsets inset;

  /// Đang ở công cụ Chỉnh theo vùng: chạm / kéo để đặt vùng, hiện khung vùng.
  final bool localMode;

  /// Đang ở công cụ Chữ: chạm để chọn chữ, kéo để di chuyển.
  final bool textMode;
  final bool compare, grayPicking, holdToCompare;

  /// Điện thoại: phóng to bằng hai ngón, chạm đúp để phóng / thu.
  final bool zoomable;

  /// Đang chọn vùng để tẩy ('erase') hoặc sửa ('whale'): hiện vùng chọn, chấm/tô trên ảnh.
  final String? maskTool;

  @override
  State<PhotoStage> createState() => _PhotoStageState();
}

class _PhotoStageState extends State<PhotoStage> {
  double _split = .5;
  Offset? _cursor;
  final _zoom = TransformationController();
  String? _zoomPath;
  Offset _tapAt = Offset.zero;

  // Giữ nguyên ảnh đã giải mã khi đổi công cụ, để ảnh không chớp.
  final _photoKey = GlobalKey();

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  /// Bọc khung ảnh để phóng to; đổi ảnh thì về vừa màn hình.
  Widget _zoomable(Widget child, String path) {
    if (!widget.zoomable) return child;
    if (_zoomPath != path) {
      _zoomPath = path;
      _zoom.value = Matrix4.identity();
    }
    final own = widget.maskTool != null || widget.grayPicking || widget.textMode || widget.localMode || context.read<EditorState>().touchTool != null;
    return GestureDetector(
      onDoubleTapDown: own ? null : (d) => _tapAt = d.localPosition,
      onDoubleTap: own
          ? null
          : () {
              if (_zoom.value.getMaxScaleOnAxis() > 1.01) {
                _zoom.value = Matrix4.identity();
              } else {
                const k = 2.5;
                _zoom.value = Matrix4.identity()
                  ..translateByDouble(-_tapAt.dx * (k - 1), -_tapAt.dy * (k - 1), 0, 1)
                  ..scaleByDouble(k, k, 1, 1);
              }
            },
      child: InteractiveViewer(
        transformationController: _zoom,
        minScale: 1,
        maxScale: 8,
        panEnabled: !own,
        clipBehavior: Clip.none,
        child: child,
      ),
    );
  }

  // Lớp lề luôn ở ngoài cùng, giữ nguyên khi đổi công cụ nên chuyển động không bị ngắt giữa chừng.
  @override
  Widget build(BuildContext context) => AnimatedPadding(
        padding: widget.inset,
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 340),
        curve: Curves.easeOutCubic,
        child: _content(context),
      );

  Widget _content(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final ph = s.photo;
    if (ph == null) {
      return Center(child: Text('Chưa có ảnh. Bấm "Mở ảnh" để bắt đầu.', style: TextStyle(color: tk.muted)));
    }
    if (ph.error != null) {
      return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(ph.error!, textAlign: TextAlign.center, style: TextStyle(color: tk.danger))));
    }
    final pv = ph.loaded?.preview;
    if (pv == null) return const Center(child: CircularProgressIndicator());
    if (widget.maskTool case final tool?) return _zoomable(_maskStage(context, s, ph, pv, tool), ph.path);
    if (s.cropping && ph.wholeFrame && ph.rendered != null) {
      _zoomPath = null; // xong việc cắt thì về vừa màn hình
      return _cropStage(ph.rendered!);
    }
    final after = (s.showOriginal ? s.before : null) ?? ph.rendered ?? pv;

    return _zoomable(_stage(context, s, ph, pv, after), ph.path);
  }

  /// Mọi công cụ đặt ảnh vào cùng một khung (lề bằng tay nắm của công cụ Cắt), nên mở công cụ nào ảnh cũng giữ nguyên cỡ.
  Widget _fit({required Widget child}) => Padding(padding: const EdgeInsets.all(CropOverlay.reach), child: Center(child: child));

  /// Công cụ Cắt: cả ảnh với khung cắt kéo tay (tay nắm lấn ra ngoài mép ảnh).
  Widget _cropStage(RgbaImage im) => LayoutBuilder(builder: (context, c) {
        const m = CropOverlay.reach;
        final k = math.min((c.maxWidth - m * 2) / im.width, (c.maxHeight - m * 2) / im.height);
        if (k <= 0) return const SizedBox.shrink();
        return Center(
          child: SizedBox(
            width: im.width * k + m * 2,
            height: im.height * k + m * 2,
            child: Stack(fit: StackFit.expand, children: [
              Padding(padding: const EdgeInsets.all(m), child: RgbaImageView(key: _photoKey, image: im, fit: BoxFit.fill, onShown: context.read<EditorState>().lookShown)),
              const CropOverlay(),
            ]),
          ),
        );
      });

  Widget _stage(BuildContext context, EditorState s, Photo ph, RgbaImage pv, RgbaImage after) {
    final tk = context.tk;
    return _fit(
      child: AspectRatio(
        aspectRatio: after.width / after.height,
        child: LayoutBuilder(builder: (context, c) {
          Widget img = Stack(fit: StackFit.expand, children: [
            RgbaImageView(key: _photoKey, image: after, fit: BoxFit.fill, onShown: s.lookShown),
            if (!s.showOriginal)
              IgnorePointer(child: RepaintBoundary(child: ValueListenableBuilder(valueListenable: s.look, builder: (_, look, __) => look == null ? const SizedBox.shrink() : CustomPaint(painter: LiveLookPainter(look))))),
          ]);
          final sameSize = (ph.rendered ?? pv).width * pv.height == (ph.rendered ?? pv).height * pv.width;
          if (widget.compare && sameSize) {
            img = Stack(fit: StackFit.expand, children: [
              RgbaImageView(key: _photoKey, image: ph.rendered ?? pv, fit: BoxFit.fill, onShown: s.lookShown),
              ClipRect(clipper: _LeftClip(_split), child: RgbaImageView(image: pv, fit: BoxFit.fill)),
              Positioned(
                left: c.maxWidth * _split - 1,
                top: 0,
                bottom: 0,
                child: Container(width: 2, color: Colors.white),
              ),
              Positioned(left: 10, top: 10, child: _tag('Trước')),
              Positioned(right: 10, top: 10, child: _tag('Sau')),
            ]);
          }
          final texts = ph.extras.texts;
          if (texts.isNotEmpty && !s.showOriginal) {
            img = Stack(fit: StackFit.expand, children: [
              img,
              IgnorePointer(child: CustomPaint(painter: TextLayerPainter(texts, selected: widget.textMode ? s.selectedText : null, accent: tk.accent))),
            ]);
          }
          if (widget.localMode) {
            void place(Offset p) {
              s.setValue('local', 'cx', (p.dx / c.maxWidth * 100).clamp(0, 100));
              s.setValue('local', 'cy', (p.dy / c.maxHeight * 100).clamp(0, 100));
            }

            return GestureDetector(
              onTapDown: (d) {
                s.beginEdit();
                place(d.localPosition);
              },
              onPanStart: (_) => s.beginEdit(),
              onPanUpdate: (d) => place(d.localPosition),
              child: Stack(fit: StackFit.expand, children: [
                img,
                IgnorePointer(child: CustomPaint(painter: _LocalGuide(ph.params, tk.accent))),
              ]),
            );
          }
          if (widget.textMode) {
            int? hit(Offset p) {
              for (var i = texts.length - 1; i >= 0; i--) {
                if (textItemBounds(texts[i], c.maxWidth, c.maxHeight).inflate(12).contains(p)) return i;
              }
              return null;
            }

            return GestureDetector(
              onTapUp: (d) => s.selectText(hit(d.localPosition)),
              onPanStart: (d) {
                final i = hit(d.localPosition);
                s.selectText(i);
                if (i != null) s.beginEdit();
              },
              onPanUpdate: (d) => s.editText((t) {
                t.x = (t.x + d.delta.dx / c.maxWidth).clamp(0.0, 1.0);
                t.y = (t.y + d.delta.dy / c.maxHeight).clamp(0.0, 1.0);
              }, record: false),
              child: img,
            );
          }
          if (s.touchTool != null && !s.showOriginal) return TouchLayer(image: after, zoom: _zoom, child: img);
          if (widget.grayPicking) return GrayPickLayer(zoom: _zoom, child: img);
          return GestureDetector(
            onHorizontalDragUpdate: widget.compare ? (d) => setState(() => _split = (d.localPosition.dx / c.maxWidth).clamp(0.02, .98)) : null,
            onLongPressStart: widget.holdToCompare ? (_) => s.setShowOriginal(true) : null,
            onLongPressEnd: widget.holdToCompare ? (_) => s.setShowOriginal(false) : null,
            child: MouseRegion(
              cursor: widget.compare ? SystemMouseCursors.resizeColumn : MouseCursor.defer,
              child: DecoratedBox(
                decoration: const BoxDecoration(boxShadow: [BoxShadow(color: Color(0x40000000), blurRadius: 30, offset: Offset(0, 8))]),
                child: img,
              ),
            ),
          );
        }),
      ),
    );
  }

  // Hình đang kéo (chữ nhật, tròn, tự do), điểm trong 0..1.
  List<(double, double)> _shape = const [];

  Widget _maskStage(BuildContext context, EditorState s, Photo ph, RgbaImage pv, String tool) {
    final base = s.eraseBackdrop;
    if (ph.extras.patches.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) s.eraseView();
      });
    }
    // Tẩy: chạm chọn, tô, bớt. Whale: tô, chữ nhật, tròn, tự do, bớt.
    final mode = s.modeFor(tool), whale = tool == 'whale';
    final tap = !whale && mode == 0, less = whale ? mode == 4 : mode == 2, shape = whale && mode > 0 && !less ? mode : 0;
    final painting = !tap && shape == 0;
    if (tap) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) s.warmErase();
      });
    }
    final sizer = toolById(tool).slidersFor(mode).firstOrNull;
    final brush = sizer == null ? 40.0 : s.value(tool, sizer);
    return _fit(
      child: AspectRatio(
        aspectRatio: pv.width / pv.height,
        child: LayoutBuilder(builder: (context, c) {
          void paint(Offset p) {
            final u = (p.dx / c.maxWidth).clamp(0.0, 1.0), v = (p.dy / c.maxHeight).clamp(0.0, 1.0);
            s.paintMask(u, v, brush / 2 * pv.width / c.maxWidth, erase: less);
          }

          (double, double) at(Offset p) => ((p.dx / c.maxWidth).clamp(0.0, 1.0), (p.dy / c.maxHeight).clamp(0.0, 1.0));
          void endShape() {
            if (_shape.isEmpty) return;
            final pts = _shape;
            setState(() => _shape = const []);
            s.addShape(shape, pts);
          }

          return MouseRegion(
            cursor: !painting ? SystemMouseCursors.precise : SystemMouseCursors.none,
            onHover: (e) => setState(() => _cursor = e.localPosition),
            onExit: (_) => setState(() => _cursor = null),
            child: GestureDetector(
              // Khung phải bắt đầu đúng chỗ đặt ngón tay.
              dragStartBehavior: shape > 0 ? DragStartBehavior.down : DragStartBehavior.start,
              onTapUp: (d) {
                if (tap) {
                  s.selectAt(d.localPosition.dx / c.maxWidth, d.localPosition.dy / c.maxHeight);
                } else if (painting) {
                  paint(d.localPosition);
                }
              },
              onPanStart: (d) {
                if (shape > 0) {
                  setState(() => _shape = [at(d.localPosition)]);
                } else if (tap) {
                  s.strokeTo(d.localPosition.dx / c.maxWidth, d.localPosition.dy / c.maxHeight, start: true);
                } else {
                  paint(d.localPosition);
                }
              },
              onPanUpdate: (d) {
                if (shape > 0) {
                  setState(() => _shape = shape == 3 ? [..._shape, at(d.localPosition)] : [_shape.first, at(d.localPosition)]);
                  return;
                }
                if (tap) {
                  s.strokeTo((d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0), (d.localPosition.dy / c.maxHeight).clamp(0.0, 1.0));
                  return;
                }
                _cursor = d.localPosition;
                paint(d.localPosition);
              },
              onPanEnd: (_) => shape > 0 ? endShape() : (tap ? s.endStroke() : null),
              onPanCancel: () => shape > 0 ? setState(() => _shape = const []) : (tap ? s.endStroke() : null),
              child: Stack(fit: StackFit.expand, children: [
                if (base == null) const Center(child: CircularProgressIndicator()) else RgbaImageView(key: _photoKey, image: base, fit: BoxFit.fill),
                if (s.eraseOverlay != null) RgbaImageView(key: ValueKey(s.maskVersion), image: s.eraseOverlay, fit: BoxFit.fill),
                if (_shape.length > 1) CustomPaint(painter: _ShapePainter(shape, _shape)),
                if (painting && _cursor != null)
                  Positioned(
                    left: _cursor!.dx - brush / 2,
                    top: _cursor!.dy - brush / 2,
                    child: IgnorePointer(
                      child: Container(
                        width: brush,
                        height: brush,
                        decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.5), boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 2)]),
                      ),
                    ),
                  ),
                if (s.selecting) const Align(alignment: Alignment.topCenter, child: LinearProgressIndicator(minHeight: 3)),
                if (s.busy) const ColoredBox(color: Color(0x55000000), child: Center(child: CircularProgressIndicator())),
              ]),
            ),
          );
        }),
      ),
    );
  }

  Widget _tag(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: const Color(0xC8141210), borderRadius: BorderRadius.circular(kRadius)),
        child: Text(t, style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600)),
      );
}

class _LeftClip extends CustomClipper<Rect> {
  _LeftClip(this.f);
  final double f;
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * f, size.height);
  @override
  bool shouldReclip(_LeftClip old) => old.f != f;
}

/// Khung chỉ vùng chỉnh: đường chia (chuyển thẳng) hoặc vòng tròn (vùng tròn).
class _LocalGuide extends CustomPainter {
  _LocalGuide(this.p, this.color);
  final Map<String, double> p;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final radial = (p['local.shape'] ?? 0) >= 1;
    final cx = (p['local.cx'] ?? 50) / 100 * size.width, cy = (p['local.cy'] ?? (radial ? 50 : 40)) / 100 * size.height;
    final line = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    final shadow = Paint()
      ..color = const Color(0x66000000)
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;
    final soft = (p['local.soft'] ?? 50) / 100;
    if (radial) {
      final r = math.max(.02, (p['local.size'] ?? 40) / 100 * .7) * size.height;
      for (final pt in [shadow, line]) {
        canvas.drawCircle(Offset(cx, cy), r, pt);
      }
      canvas.drawCircle(Offset(cx, cy), r * (1 - math.max(.02, soft)), Paint()
        ..color = const Color(0x99FFFFFF)
        ..strokeWidth = 1
        ..style = PaintingStyle.stroke);
    } else {
      final a = (p['local.angle'] ?? 0) * math.pi / 180;
      final dir = Offset(math.cos(a), math.sin(a)) * (size.width + size.height);
      final c = Offset(cx, cy);
      for (final pt in [shadow, line]) {
        canvas.drawLine(c - dir, c + dir, pt);
      }
      final half = (.02 + soft * .6) / 2 * size.height;
      final n = Offset(math.sin(a), -math.cos(a)) * half;
      final thin = Paint()
        ..color = const Color(0x99FFFFFF)
        ..strokeWidth = 1;
      canvas.drawLine(c + n - dir, c + n + dir, thin);
      canvas.drawLine(c - n - dir, c - n + dir, thin);
    }
    canvas.drawCircle(Offset(cx, cy), 7, Paint()..color = color);
    canvas.drawCircle(Offset(cx, cy), 7, line);
  }

  @override
  bool shouldRepaint(_LocalGuide old) => true;
}

/// Hình đang kéo để chọn vùng: nền đỏ nhạt cùng màu vùng đã chọn, viền trắng.
class _ShapePainter extends CustomPainter {
  _ShapePainter(this.kind, this.pts);
  final int kind;
  final List<(double, double)> pts;

  @override
  void paint(Canvas canvas, Size size) {
    final p = [for (final (u, v) in pts) Offset(u * size.width, v * size.height)];
    final box = Rect.fromPoints(p.first, p.last);
    final path = switch (kind) { 1 => Path()..addRect(box), 2 => Path()..addOval(box), _ => Path()..addPolygon(p, false) };
    canvas.drawPath(path, Paint()..color = const Color(0x66E84860));
    canvas.drawPath(path, Paint()
      ..color = const Color(0x66000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3);
    canvas.drawPath(path, Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(_ShapePainter old) => old.kind != kind || !identical(old.pts, pts);
}
