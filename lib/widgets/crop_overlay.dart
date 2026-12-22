import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../engine/ai/spatial.dart';
import '../state/editor_state.dart';

/// Khung cắt kéo tay: kéo góc / cạnh để đổi cỡ, kéo bên trong để dời, giữ đúng tỉ lệ đã khóa.
class CropOverlay extends StatefulWidget {
  const CropOverlay({super.key});

  /// Phần tay nắm lấn ra ngoài ảnh, để góc sát mép ảnh vẫn dễ chạm.
  static const reach = 22.0;

  @override
  State<CropOverlay> createState() => _CropOverlayState();
}

class _CropOverlayState extends State<CropOverlay> {
  // Cạnh đang kéo: -1 trái/trên, 1 phải/dưới, 0 không; cả hai 0 = dời khung.
  int _ex = 0, _ey = 0;
  bool _active = false;
  Rect _from = Rect.zero;
  Offset _start = Offset.zero;

  void _begin(EditorState s, Rect box, Offset p) {
    const r = 30.0;
    int edge(double v, double a, double b) {
      final da = (v - a).abs(), db = (v - b).abs();
      if (math.min(da, db) > r) return 0;
      return da < db ? -1 : 1;
    }

    _ex = edge(p.dx, box.left, box.right);
    _ey = edge(p.dy, box.top, box.bottom);
    if (!box.inflate(r).contains(p)) return;
    s.beginEdit();
    HapticFeedback.selectionClick();
    setState(() {
      _active = true;
      _from = box;
      _start = p;
    });
  }

  void _move(EditorState s, Size size, Offset p) {
    if (!_active) return;
    final d = p - _start;
    final k = cropRatios[(s.photo?.params['crop.ratio'] ?? 0).round().clamp(0, cropRatios.length - 1)];
    const min = 44.0;
    var l = _from.left, t = _from.top, r = _from.right, b = _from.bottom;
    if (_ex == 0 && _ey == 0) {
      final dx = d.dx.clamp(-l, size.width - r), dy = d.dy.clamp(-t, size.height - b);
      l += dx;
      r += dx;
      t += dy;
      b += dy;
    } else if (k == null) {
      if (_ex < 0) l = (l + d.dx).clamp(0.0, r - min);
      if (_ex > 0) r = (r + d.dx).clamp(l + min, size.width);
      if (_ey < 0) t = (t + d.dy).clamp(0.0, b - min);
      if (_ey > 0) b = (b + d.dy).clamp(t + min, size.height);
    } else {
      // Khóa tỉ lệ: đi theo hướng kéo nhiều hơn, neo ở góc / cạnh đối diện.
      final w0 = _from.width, h0 = _from.height;
      var w = w0;
      if (_ex != 0 && _ey != 0) {
        w = math.max(w0 + d.dx * _ex, (h0 + d.dy * _ey) * k);
      } else if (_ex != 0) {
        w = w0 + d.dx * _ex;
      } else {
        w = (h0 + d.dy * _ey) * k;
      }
      final cx = _from.center.dx, cy = _from.center.dy;
      final roomW = _ex < 0 ? r : (_ex > 0 ? size.width - l : 2.0 * math.min(cx, size.width - cx));
      final roomH = _ey < 0 ? b : (_ey > 0 ? size.height - t : 2.0 * math.min(cy, size.height - cy));
      final most = math.min(roomW, roomH * k);
      w = w.clamp(math.min(min, most), most);
      final h = w / k;
      l = _ex < 0 ? r - w : (_ex > 0 ? l : cx - w / 2);
      t = _ey < 0 ? b - h : (_ey > 0 ? t : cy - h / 2);
      r = l + w;
      b = t + h;
    }
    s.setCrop(l / size.width, t / size.height, r / size.width, b / size.height);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    const m = CropOverlay.reach;
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth - m * 2, c.maxHeight - m * 2);
      final n = s.cropNow;
      final box = Rect.fromLTRB(n.l * size.width, n.t * size.height, n.r * size.width, n.b * size.height);
      final (fw, fh) = s.cropFrame;
      return RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          ImmediatePan: GestureRecognizerFactoryWithHandlers<ImmediatePan>(ImmediatePan.new, (r) {
            r
              ..onStart = ((d) => _begin(s, box, d.localPosition - const Offset(m, m)))
              ..onUpdate = ((d) => _move(s, size, d.localPosition - const Offset(m, m)))
              ..onEnd = ((_) => setState(() => _active = false))
              ..onCancel = (() => setState(() => _active = false));
          }),
        },
        child: Semantics(
          label: 'Khung cắt. Kéo góc hoặc cạnh để đổi cỡ, kéo bên trong để dời.',
          child: CustomPaint(
            painter: _CropPainter(box.shift(const Offset(m, m)), const Offset(m, m) & size, _active, '${((n.r - n.l) * fw).round()} × ${((n.b - n.t) * fh).round()}'),
            size: Size.infinite,
          ),
        ),
      );
    });
  }
}

/// Nhận cử chỉ kéo ngay khi chạm (không nhường cho thanh cuộn hay phóng to).
class ImmediatePan extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.box, this.image, this.active, this.label);
  final Rect box, image;
  final bool active;
  final String label;

  @override
  void paint(Canvas canvas, Size size) {
    final out = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(image)
      ..addRect(box);
    canvas.drawPath(out, Paint()..color = Color.fromRGBO(12, 14, 20, active ? .42 : .62));
    // Lưới một phần ba.
    final grid = Paint()
      ..color = Color.fromRGBO(255, 255, 255, active ? .7 : .35)
      ..strokeWidth = .8;
    for (var i = 1; i < 3; i++) {
      final x = box.left + box.width * i / 3, y = box.top + box.height * i / 3;
      canvas.drawLine(Offset(x, box.top), Offset(x, box.bottom), grid);
      canvas.drawLine(Offset(box.left, y), Offset(box.right, y), grid);
    }
    final edge = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawRect(box, edge);
    // Tay nắm ở góc và giữa cạnh.
    final h = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 4;
    final n = math.min(20.0, math.min(box.width, box.height) / 3);
    for (final (x, dx) in [(box.left, 1.0), (box.right, -1.0)]) {
      for (final (y, dy) in [(box.top, 1.0), (box.bottom, -1.0)]) {
        canvas.drawPath(Path()..moveTo(x + dx * n, y)..lineTo(x, y)..lineTo(x, y + dy * n), h);
      }
      canvas.drawLine(Offset(x, box.center.dy - n / 2), Offset(x, box.center.dy + n / 2), h);
    }
    for (final y in [box.top, box.bottom]) {
      canvas.drawLine(Offset(box.center.dx - n / 2, y), Offset(box.center.dx + n / 2, y), h);
    }
    if (active) {
      final tp = TextPainter(text: TextSpan(text: label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)), textDirection: TextDirection.ltr)..layout();
      final r = Rect.fromCenter(center: box.center, width: tp.width + 18, height: tp.height + 10);
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(8)), Paint()..color = const Color(0xB3141210));
      tp.paint(canvas, Offset(r.left + 9, r.top + 5));
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.box != box || old.active != active || old.image != image;
}
