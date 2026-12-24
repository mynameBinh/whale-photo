import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../engine/ai/vision.dart';
import '../engine/pipeline.dart';
import '../model/tools.dart';
import '../state/editor_state.dart';
import 'common.dart';

/// Một khuôn mặt trong hàng chọn người.
class BeautyPerson {
  const BeautyPerson(this.id, this.face);
  final Object id;

  /// Hình khuôn mặt, tự phủ kín ô tròn.
  final Widget face;
}

/// Thứ mà bảng trang điểm, nắn dáng đang chỉnh: một tấm ảnh, hoặc cảnh trong video.
/// Bảng chỉ biết tới lớp này nên hai nơi có cùng món, cùng cách bấm.
abstract class BeautyDesk {
  bool get busy;

  /// Có cọ vẽ tay không (video thì không: nét vẽ không bám theo mặt đang cử động).
  bool get canPaint => false;

  /// Thông số của người đang chọn, khóa dạng "makeup.lip".
  ParamMap params(String tool);
  String itemOf(ToolDef t, int mode);
  void pickItem(ToolDef t, int mode, String id);

  /// Trước khi kéo thanh trượt: ghi một bước hoàn tác.
  void begin();
  void change(String tool, String id, double v);
  void resetSlider(String tool, SliderDef d);
  void setMakeup(String part, {int? color, int? style, bool live = false});
  void setShapeLook(List<(String, Map<String, double>)> looks, List<String> keys, int i, int mode);
  void clear(ToolDef t, int mode);
  void auto(ToolDef t, int mode);

  /// Lời báo khi chưa chỉnh được mục này (không thấy mặt, dáng người…). Null = chỉnh được.
  String? missing(String tool, int mode);

  /// Rỗng khi chỉ có một người.
  List<BeautyPerson> get people => const [];
  Object? get who => null;
  void pickPerson(Object? id) {}

  double value(String tool, SliderDef d) => params(tool)['$tool.${d.id}'] ?? d.def;
}

/// Ảnh đang mở trong màn chỉnh ảnh.
class PhotoDesk extends BeautyDesk {
  PhotoDesk(this.s);
  final EditorState s;

  @override
  bool get busy => s.busy || (s.photo?.analyzing ?? false);
  @override
  bool get canPaint => true;
  @override
  ParamMap params(String tool) => s.deskParams(tool);
  @override
  String itemOf(ToolDef t, int mode) => s.itemOf(t);
  @override
  void pickItem(ToolDef t, int mode, String id) => s.pickItem(t, id);
  @override
  void begin() => s.beginEdit();
  @override
  void change(String tool, String id, double v) => s.setValue(tool, id, v);
  @override
  void resetSlider(String tool, SliderDef d) => s.resetSlider(tool, d);
  @override
  void setMakeup(String part, {int? color, int? style, bool live = false}) => s.setMakeup(part, color: color, style: style, live: live);
  @override
  void setShapeLook(List<(String, Map<String, double>)> looks, List<String> keys, int i, int mode) => s.setShapeLook(looks, keys, i);
  @override
  void clear(ToolDef t, int mode) => s.resetTool(t);
  @override
  void auto(ToolDef t, int mode) => s.runPrimary(t);

  @override
  String? missing(String tool, int mode) {
    final a = s.photo?.ai, body = tool == 'shape' && mode == 0;
    if (s.photo == null || a == null || (body ? a.pose != null : a.hasFace)) return null;
    return body ? 'Không thấy dáng người trong ảnh' : 'Không thấy khuôn mặt nhìn rõ trong ảnh';
  }

  @override
  List<BeautyPerson> get people {
    final ph = s.photo, pv = ph?.loaded?.preview;
    final a = ph?.ai;
    if (pv == null || a == null) return const [];
    return [
      for (final i in s.people)
        BeautyPerson(i, RgbaImageView(image: _faces[i < a.faces.length ? a.faces[i] : a.bodies[i]!] ??= headCrop(pv, personBox(a, i, pv.width, pv.height)), fit: BoxFit.cover)),
    ];
  }

  @override
  Object? get who => s.who;
  @override
  void pickPerson(Object? id) => s.pickPerson(id as int?);

  static final _faces = Expando<RgbaImage>();
}

/// Khung vuông quanh một khuôn mặt (tâm và cạnh, theo điểm ảnh của ảnh w×h).
(double, double, double) faceBox(FaceInfo f, int w, int h) {
  var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
  for (var i = 0; i < 468; i++) {
    final x = f.u(i) * w, y = f.v(i) * h;
    if (x < x0) x0 = x;
    if (x > x1) x1 = x;
    if (y < y0) y0 = y;
    if (y > y1) y1 = y;
  }
  final side = (x1 - x0 > y1 - y0 ? x1 - x0 : y1 - y0) * 1.36;
  return ((x0 + x1) / 2, (y0 + y1) / 2 - side * .05, side);
}

/// Khung vuông quanh đầu của người thứ [i]: theo khuôn mặt, người quay lưng thì theo khung xương.
(double, double, double) personBox(Analysis a, int i, int w, int h) => i < a.faces.length ? faceBox(a.faces[i], w, h) : headBox(a.bodies[i]!, w, h);

(double, double, double) headBox(PoseInfo b, int w, int h) {
  final sx = (b.u(11) + b.u(12)) / 2 * w, sy = (b.v(11) + b.v(12)) / 2 * h, hy = (b.v(23) + b.v(24)) / 2 * h;
  final x = (b.u(7) + b.u(8)) / 2 * w, y = (b.v(7) + b.v(8)) / 2 * h;
  final side = [(sy - y).abs() * 1.7, (b.u(11) - b.u(12)).abs() * w * .8, (hy - sy).abs() * .5, 24.0].reduce((p, q) => p > q ? p : q);
  return ((x * 3 + sx) / 4, y, side);
}

/// Hình nhỏ quanh đầu một người cho ô chọn người.
RgbaImage headCrop(RgbaImage im, (double, double, double) box, [int size = 96]) {
  final (cx, cy, side) = box;
  final t = cropTensor(im, Affine.roi(cx, cy, side, 0, size), size);
  final out = RgbaImage(size, size, Uint8List(size * size * 4));
  for (var i = 0; i < size * size; i++) {
    for (var k = 0; k < 3; k++) {
      out.pixels[i * 4 + k] = (t[i * 3 + k] * 255).round();
    }
    out.pixels[i * 4 + 3] = 255;
  }
  return out;
}
