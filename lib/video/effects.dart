import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../widgets/ic.dart';

/// Hiệu ứng phủ lên cảnh. [kind] là số của kiểu trong shaders/effect.frag. Tên được lưu trong dự án: đừng đổi.
enum ClipEffect {
  none('Không', 0, Ic.prohibit),
  pulse('Phóng nhịp', 1, Ic.arrowsInSimple),
  split('Tách màu', 2, Ic.circlesThree),
  jolt('Rung nhịp', 3, Ic.vibrate),
  strobe('Chớp nhịp', 4, Ic.lightning),
  dream('Lóa mơ', 5, Ic.cloud),
  sun('Nắng xiên', 6, Ic.sun),
  sparkle('Lấp lánh', 7, Ic.sparkle),
  hearts('Tim bay', 8, Ic.heart),
  snow('Tuyết rơi', 9, Ic.snowflake),
  rain('Mưa trên kính', 10, Ic.drop),
  vhs('Băng VHS', 11, Ic.cassetteTape),
  old('Phim cũ', 12, Ic.filmStrip),
  fisheye('Mắt cá', 13, Ic.sphere),
  mirror('Soi gương', 14, Ic.flipHorizontal),
  triple('Ba màn hình', 15, Ic.rows),
  comic('Truyện tranh', 16, Ic.paintBrush),
  neon('Viền neon', 17, Ic.lightbulb),
  focus('Nhòe viền', 18, Ic.crosshairSimple);

  const ClipEffect(this.label, this.kind, this.icon);
  final String label;
  final int kind;
  final IconData icon;

  /// Có nhún theo phách nhạc.
  bool get onBeat => const {pulse, split, jolt, strobe, triple, neon}.contains(this);
}

abstract final class EffectPainter {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;
  static bool get ready => _program != null;

  static Future<void> load() => _loading ??= () async {
        try {
          _program = await ui.FragmentProgram.fromAsset('shaders/effect.frag');
        } catch (e) {
          debugPrint('Không nạp được hiệu ứng: $e');
        }
      }();

  /// Vẽ [im] phủ [r] với hiệu ứng [kind]. [t]: giây từ đầu cảnh, [beat]: 1 đúng phách, tắt dần về 0.
  static void paint(Canvas c, Rect r, ui.Image im, ClipEffect kind, double t, double beat, double amount) {
    final prog = _program;
    if (prog == null || kind == ClipEffect.none) {
      c.drawImageRect(im, Offset.zero & Size(im.width.toDouble(), im.height.toDouble()), r, Paint()..filterQuality = FilterQuality.medium);
      return;
    }
    final s = prog.fragmentShader()
      ..setFloat(0, r.width)
      ..setFloat(1, r.height)
      ..setFloat(2, t)
      ..setFloat(3, beat.clamp(0, 1))
      ..setFloat(4, amount.clamp(0, 1))
      ..setFloat(5, kind.kind.toDouble())
      ..setImageSampler(0, im, filterQuality: FilterQuality.medium);
    c.save();
    c.translate(r.left, r.top);
    c.drawRect(Offset.zero & r.size, Paint()..shader = s);
    c.restore();
    s.dispose();
  }
}

/// Chuyển động của cả cảnh: vào cảnh ([loop] = false) hoặc chạy suốt cảnh.
enum ClipMotion {
  none('Không', false, Ic.prohibit),
  zoomIn('Phóng vào', false, Ic.magnifyingGlassPlus),
  zoomOut('Thu ra', false, Ic.magnifyingGlassMinus),
  slideLeft('Trượt ngang', false, Ic.arrowLeft),
  slideUp('Trượt lên', false, Ic.arrowUp),
  drop('Rơi nảy', false, Ic.basketball),
  spinIn('Xoay vào', false, Ic.arrowArcRight),
  pop('Bật ra', false, Ic.arrowsOutSimple),
  push('Tiến chậm', true, Ic.arrowRight),
  breathe('Thở nhẹ', true, Ic.wind),
  sway('Đung đưa', true, Ic.waveSine),
  hand('Cầm tay', true, Ic.hand),
  bounce('Nhún nhịp', true, Ic.waveform);

  const ClipMotion(this.label, this.loop, this.icon);
  final String label;
  final bool loop;
  final IconData icon;
}

double _spring(double x) => x >= 1 ? 1 : 1 - math.exp(-6 * x) * math.cos(9 * x);
double _out(double x) => 1 - math.pow(1 - x.clamp(0.0, 1.0), 4).toDouble();

/// Đặt phép biến hình của chuyển động [m] quanh tâm [r], trả về độ hiện (0..1).
/// [t] giây từ đầu cảnh, [len] độ dài cảnh, [beat] nhịp như trên. Phần ngoài khung là nền của video.
double applyMotion(Canvas c, Rect r, ClipMotion m, double t, double len, double beat) {
  if (m == ClipMotion.none) return 1;
  final d = math.min(.6, len * .5), p = d <= 0 ? 1.0 : (t / d).clamp(0.0, 1.0), e = _out(p);
  var k = 1.0, dx = 0.0, dy = 0.0, a = 0.0, show = 1.0;
  switch (m) {
    case ClipMotion.none:
      break;
    case ClipMotion.zoomIn:
      k = 1.45 - .45 * e;
    case ClipMotion.zoomOut:
      k = .72 + .28 * e;
      show = (p * 3).clamp(0.0, 1.0);
    case ClipMotion.slideLeft:
      dx = r.width * (1 - e);
    case ClipMotion.slideUp:
      dy = r.height * (1 - e);
    case ClipMotion.drop:
      dy = -r.height * (1 - _spring(p));
    case ClipMotion.spinIn:
      a = -.9 * (1 - e);
      k = .4 + .6 * e;
      show = (p * 3).clamp(0.0, 1.0);
    case ClipMotion.pop:
      k = math.max(0, _spring(p));
      show = (p * 5).clamp(0.0, 1.0);
    case ClipMotion.push:
      k = 1 + .16 * (len <= 0 ? 0 : (t / len).clamp(0.0, 1.0));
    case ClipMotion.breathe:
      k = 1.05 + .035 * math.sin(t * 2.1);
    case ClipMotion.sway:
      a = .028 * math.sin(t * 2.4);
      k = 1.09;
      dx = r.width * .012 * math.sin(t * 1.7);
    case ClipMotion.hand:
      k = 1.07;
      dx = r.width * (.010 * math.sin(t * 3.1) + .006 * math.sin(t * 7.3 + 1));
      dy = r.height * (.007 * math.sin(t * 2.6 + 2) + .004 * math.sin(t * 6.1));
      a = .008 * math.sin(t * 2.2);
    case ClipMotion.bounce:
      k = 1 + .09 * beat;
  }
  c.translate(r.center.dx + dx, r.center.dy + dy);
  if (a != 0) c.rotate(a);
  if (k != 1) c.scale(k);
  c.translate(-r.center.dx, -r.center.dy);
  return show;
}
