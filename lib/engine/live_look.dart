import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'pipeline.dart';

/// Ảnh đang kéo thanh màu: GPU áp bảng màu lên ảnh nền, thay cho việc CPU tính lại hai triệu điểm mỗi khung.
/// Dừng tay thì ảnh được vẽ lại đúng và đủ nét bằng đường thường.
class LiveLook {
  LiveLook(this.photo, this.cube);
  final ui.Image photo, cube;

  static const size = 33;
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;
  static bool get ready => _program != null;
  static Future<void> load() => _loading ??= () async {
        try {
          _program = await ui.FragmentProgram.fromAsset('shaders/look.frag');
        } catch (e) {
          debugPrint('Không nạp được shader màu: $e');
        }
      }();

  /// Bước màu không phụ thuộc vị trí thì mới gói được vào bảng màu.
  static bool fits(ParamMap p) {
    bool on(String k) => (p[k] ?? 0) != 0;
    return !on('effects.vignette') && !on('lens.vignette') && !on('effects.grain') && !p.entries.any((e) => e.value != 0 && e.key.startsWith('frame.')) && !(on('local.exposure') || on('local.contrast') || on('local.temp') || on('local.saturation'));
  }

  static Uint8List bake(ColorPipeline pipe) {
    const n = size;
    final out = Uint8List(n * n * n * 4);
    for (var g = 0; g < n; g++) {
      for (var b = 0; b < n; b++) {
        for (var r = 0; r < n; r++) {
          final c = pipe.apply(r / (n - 1), g / (n - 1), b / (n - 1), spatial: false), o = (g * n * n + b * n + r) * 4;
          out[o] = (c[0] * 255 + .5).toInt();
          out[o + 1] = (c[1] * 255 + .5).toInt();
          out[o + 2] = (c[2] * 255 + .5).toInt();
          out[o + 3] = 255;
        }
      }
    }
    return out;
  }

  static Future<ui.Image> upload(Uint8List px, int w, int h) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, w, h, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }
}

class LiveLookPainter extends CustomPainter {
  LiveLookPainter(this.look);
  final LiveLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final sh = LiveLook._program!.fragmentShader()
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setImageSampler(0, look.photo, filterQuality: FilterQuality.medium)
      ..setImageSampler(1, look.cube, filterQuality: FilterQuality.low);
    canvas.drawRect(Offset.zero & size, Paint()..shader = sh);
  }

  @override
  bool shouldRepaint(LiveLookPainter old) => old.look != look;
}
