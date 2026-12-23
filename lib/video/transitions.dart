import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Nhóm chuyển cảnh trong bảng chọn.
enum TransitionGroup {
  basic('Cơ bản'),
  motion('Chuyển động'),
  light('Ánh sáng'),
  creative('Sáng tạo');

  const TransitionGroup(this.label);
  final String label;
}

/// Chuyển cảnh. [kind] là số của kiểu trong shaders/transition.frag, 0 = cắt thẳng.
/// Tên (name) được lưu trong dự án: đừng đổi.
enum VideoTransition {
  cut('Cắt thẳng', 0, 0, TransitionGroup.basic, Icons.add),
  fade('Mờ dần', 1, .5, TransitionGroup.basic, Icons.gradient),
  blur('Nhòe mềm', 2, .6, TransitionGroup.basic, Icons.blur_on),
  black('Qua đen', 3, .7, TransitionGroup.basic, Icons.contrast),
  zoom('Lao tới', 4, .55, TransitionGroup.motion, Icons.zoom_in),
  pull('Lùi ra', 5, .55, TransitionGroup.motion, Icons.zoom_out),
  whip('Lia ngang', 6, .5, TransitionGroup.motion, Icons.double_arrow),
  whipUp('Lia dọc', 7, .5, TransitionGroup.motion, Icons.keyboard_double_arrow_up),
  spin('Xoay lốc', 8, .6, TransitionGroup.motion, Icons.cyclone),
  shake('Rung máy', 9, .45, TransitionGroup.motion, Icons.vibration),
  slide('Đẩy nảy', 10, .5, TransitionGroup.motion, Icons.arrow_forward),
  slices('Chia lát', 11, .7, TransitionGroup.motion, Icons.view_week_outlined),
  cube('Khối 3D', 12, .7, TransitionGroup.motion, Icons.view_in_ar),
  flash('Chớp trắng', 13, .4, TransitionGroup.light, Icons.flash_on),
  burn('Cháy film', 14, .8, TransitionGroup.light, Icons.local_fire_department_outlined),
  bloom('Lóa mộng', 15, .8, TransitionGroup.light, Icons.flare),
  glitch('Nhiễu màu', 16, .45, TransitionGroup.light, Icons.broken_image_outlined),
  flicker('Nháy hình', 17, .4, TransitionGroup.light, Icons.bolt),
  page('Lật trang', 18, .9, TransitionGroup.creative, Icons.auto_stories_outlined),
  tear('Xé giấy', 19, .9, TransitionGroup.creative, Icons.content_cut),
  ink('Loang mực', 20, .9, TransitionGroup.creative, Icons.water_drop_outlined),
  morph('Hòa hình', 21, .7, TransitionGroup.creative, Icons.waves),
  ripple('Gợn nước', 22, .9, TransitionGroup.creative, Icons.water),
  iris('Vòng tròn', 23, .6, TransitionGroup.creative, Icons.circle_outlined),
  pixel('Vỡ ô', 24, .5, TransitionGroup.creative, Icons.grid_view);

  const VideoTransition(this.label, this.kind, this.seconds, this.group, this.icon);
  final String label;
  final int kind;

  /// Độ dài hợp mắt nhất (giây), người dùng chỉnh được.
  final double seconds;
  final TransitionGroup group;
  final IconData icon;
}

/// Bộ vẽ chuyển cảnh bằng card đồ họa. Máy không chạy được thì chuyển thành mờ dần, video vẫn ra đủ.
abstract final class TransitionPainter {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  static bool get ready => _program != null;

  static Future<void> load() => _loading ??= () async {
        try {
          _program = await ui.FragmentProgram.fromAsset('shaders/transition.frag');
        } catch (e) {
          debugPrint('Không nạp được chuyển cảnh: $e');
        }
      }();

  /// Vẽ lên [r] lúc chuyển từ [a] sang [b] được [p] (0..1).
  static void paint(Canvas c, Rect r, ui.Image a, ui.Image b, VideoTransition kind, double p, {double seed = .37}) {
    final prog = _program;
    if (prog == null || kind == VideoTransition.cut) {
      final src = Offset.zero & Size(a.width.toDouble(), a.height.toDouble()), to = Offset.zero & Size(b.width.toDouble(), b.height.toDouble());
      final mix = kind == VideoTransition.cut ? (p < .5 ? 0.0 : 1.0) : p.clamp(0.0, 1.0);
      c.drawImageRect(a, src, r, Paint()..filterQuality = FilterQuality.medium);
      c.drawImageRect(b, to, r, Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, mix));
      return;
    }
    final s = prog.fragmentShader()
      ..setFloat(0, r.width)
      ..setFloat(1, r.height)
      ..setFloat(2, p.clamp(0.0, 1.0))
      ..setFloat(3, kind.kind.toDouble())
      ..setFloat(4, seed)
      ..setImageSampler(0, a, filterQuality: FilterQuality.medium)
      ..setImageSampler(1, b, filterQuality: FilterQuality.medium);
    c.save();
    c.translate(r.left, r.top);
    c.drawRect(Offset.zero & r.size, Paint()..shader = s);
    c.restore();
    s.dispose();
  }
}
