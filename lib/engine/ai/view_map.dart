import 'dart:math' as math;

import '../pipeline.dart';
import 'reshape.dart';
import 'spatial.dart';
import 'vision.dart';

/// Nối điểm trên ảnh đang xem (đã nắn dáng, cắt, xoay) với điểm trên ảnh gốc, để cọ và chấm luôn trúng chỗ tay chạm.
/// Mọi tọa độ là 0..1 theo hai cạnh.
class ViewMap {
  ViewMap(ParamMap p, Analysis? ai, this.w, this.h) : _warp = Warp.of(p, ai, w, h) {
    final mid = _warp?.outH ?? h;
    _geo = geometryOf(p, w, mid);
    outW = _geo?.outW ?? w;
    outH = _geo?.outH ?? mid;
  }

  final int w, h;
  final Warp? _warp;
  Geometry? _geo;
  late final int outW, outH;

  bool get plain => _warp == null && _geo == null;
  int get srcLong => math.max(w, h);
  int get viewLong => math.max(outW, outH);

  (double, double) toSource(double u, double v) {
    if (plain) return (u, v);
    var (x, y) = (u * outW - .5, v * outH - .5);
    if (_geo case final g?) (x, y) = g.source(x, y);
    if (_warp case final m?) (x, y) = m.source(x, y);
    return ((x + .5) / w, (y + .5) / h);
  }

  /// Đạo hàm của [toSource] tại (u, v), tính theo điểm ảnh hai bên.
  (double, double, double, double) _slope(double u, double v) {
    const e = .004;
    final (ax, ay) = toSource(u - e, v);
    final (bx, by) = toSource(u + e, v);
    final (cx, cy) = toSource(u, v - e);
    final (dx, dy) = toSource(u, v + e);
    return ((bx - ax) / (2 * e), (dx - cx) / (2 * e), (by - ay) / (2 * e), (dy - cy) / (2 * e));
  }

  /// Chiều ngược lại, dò dần vài bước là khớp.
  (double, double) toView(double u, double v) {
    if (plain) return (u, v);
    var a = .5, b = .5;
    for (var i = 0; i < 12; i++) {
      final (x, y) = toSource(a, b);
      final ex = u - x, ey = v - y;
      if (ex.abs() < 1e-5 && ey.abs() < 1e-5) break;
      final (xx, xy, yx, yy) = _slope(a, b);
      final det = xx * yy - xy * yx;
      if (det.abs() < 1e-9) break;
      a = (a + (ex * yy - ey * xy) / det).clamp(-1.0, 2.0);
      b = (b + (ey * xx - ex * yx) / det).clamp(-1.0, 2.0);
    }
    return (a, b);
  }

  /// Một đoạn dài [len] (phần của cạnh dài ảnh đang xem) quanh (u, v) dài bao nhiêu trên ảnh gốc.
  double lengthAt(double u, double v, double len) {
    if (plain) return len;
    final (xx, xy, yx, yy) = _slope(u, v);
    final k = math.sqrt((xx * yy - xy * yx).abs() * (w / outW) * (h / outH));
    return len * viewLong * k / srcLong;
  }

  double lengthToView(double u, double v, double len) => len / math.max(1e-6, lengthAt(u, v, 1));
}
