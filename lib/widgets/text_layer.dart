import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../engine/pipeline.dart';

/// Phông chữ cho chữ trên ảnh (đều có dấu tiếng Việt).
const textFontNames = ['Hiện đại', 'Có chân', 'Viết tay', 'Đậm hẹp', 'Mềm mại'];
const textColors = [0xFFFFFFFF, 0xFF141414, 0xFFF4D35E, 0xFFE5939A, 0xFF8ECAE6, 0xFFB5E48C, 0xFFE76F51];

TextStyle textItemStyle(TextItem t, double canvasH) {
  final size = t.size * canvasH;
  final color = t.box ? (_isLight(t.color) ? const Color(0xFF141414) : Colors.white) : Color(t.color);
  final base = TextStyle(
    fontSize: size,
    color: color,
    height: 1.15,
    shadows: t.box ? null : [Shadow(color: const Color(0x73000000), blurRadius: size * .12, offset: Offset(0, size * .03))],
  );
  return switch (t.font) {
    1 => base.copyWith(fontFamily: 'WhaleSerif', fontWeight: FontWeight.w600, fontVariations: const [FontVariation.weight(600)]),
    2 => base.copyWith(fontFamily: 'WhaleHand', fontWeight: FontWeight.w700, fontVariations: const [FontVariation.weight(700)]),
    3 => base.copyWith(fontFamily: 'WhaleCond', fontWeight: FontWeight.w600, fontVariations: const [FontVariation.weight(600)]),
    4 => GoogleFonts.pacifico(textStyle: base),
    _ => base.copyWith(fontFamily: 'WhaleSans', fontWeight: FontWeight.w800),
  };
}

bool _isLight(int c) => ((c >> 16 & 255) * .3 + (c >> 8 & 255) * .59 + (c & 255) * .11) > 150;

TextAlign _align(TextItem t) => switch (t.align) { 0 => TextAlign.left, 2 => TextAlign.right, _ => TextAlign.center };

TextPainter _painter(TextItem t, double canvasW, double canvasH) => TextPainter(
      text: TextSpan(text: t.text, style: textItemStyle(t, canvasH)),
      textAlign: _align(t),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: canvasW * .92);

/// Vẽ một dòng chữ lên [canvas] kích thước [w]×[h]. Trả về khung bao (để chạm chọn).
Rect paintTextItem(Canvas canvas, TextItem t, double w, double h) {
  final tp = _painter(t, w, h);
  final pad = t.box ? t.size * h * .35 : 0.0;
  final rect = Rect.fromCenter(center: Offset(t.x * w, t.y * h), width: tp.width + pad * 2, height: tp.height + pad * 1.2);
  if (t.box) {
    canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(t.size * h * .3)), Paint()..color = Color(t.color));
  }
  tp.paint(canvas, Offset(rect.left + pad, rect.top + pad * .6));
  return rect;
}

/// Khung bao của chữ (không vẽ).
Rect textItemBounds(TextItem t, double w, double h) {
  final tp = _painter(t, w, h);
  final pad = t.box ? t.size * h * .35 : 0.0;
  return Rect.fromCenter(center: Offset(t.x * w, t.y * h), width: tp.width + pad * 2, height: tp.height + pad * 1.2);
}

/// Lớp chữ phủ lên khung ảnh xem trước.
class TextLayerPainter extends CustomPainter {
  TextLayerPainter(this.texts, {this.selected, this.accent = Colors.white});
  final List<TextItem> texts;
  final int? selected;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < texts.length; i++) {
      final r = paintTextItem(canvas, texts[i], size.width, size.height);
      if (i == selected) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(r.inflate(6), const Radius.circular(6)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = accent,
        );
      }
    }
  }

  @override
  bool shouldRepaint(TextLayerPainter old) => true;
}

/// Vẽ chữ lên ảnh đầy đủ độ phân giải (khi xuất). Chạy ở luồng chính vì cần dart:ui.
Future<RgbaImage> composeTexts(RgbaImage im, List<TextItem> texts) async {
  if (texts.isEmpty) return im;
  final src = await toUiImage(im);
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawImage(src, Offset.zero, Paint());
  for (final t in texts) {
    paintTextItem(canvas, t, im.width.toDouble(), im.height.toDouble());
  }
  final out = await rec.endRecording().toImage(im.width, im.height);
  final bytes = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
  src.dispose();
  out.dispose();
  return RgbaImage(im.width, im.height, bytes!.buffer.asUint8List());
}

/// Đưa điểm ảnh lên ui.Image (người gọi tự dispose).
Future<ui.Image> toUiImage(RgbaImage im) async {
  final buf = await ui.ImmutableBuffer.fromUint8List(im.pixels);
  final desc = ui.ImageDescriptor.raw(buf, width: im.width, height: im.height, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  final frame = await codec.getNextFrame();
  codec.dispose();
  desc.dispose();
  buf.dispose();
  return frame.image;
}
