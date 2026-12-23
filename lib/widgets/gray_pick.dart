import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/editor_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'ic.dart';

/// Dòng hướng dẫn khi đang chấm điểm xám, kèm nút Xong.
class GrayPickBar extends StatelessWidget {
  const GrayPickBar({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final g = s.gray;
    final picked = s.grayAt != null;
    final text = g == null
        ? 'Đang tìm vùng xám…'
        : picked
            ? 'Đã cân. Chưa ưng thì chạm chỗ khác.'
            : g.share < .003
                ? 'Không thấy vùng xám rõ. Chạm vào áo trắng, tường hay giấy.'
                : 'Phần sáng là vùng xám app nhận ra. Chạm vào đó để cân màu.';
    return Material(
      color: tk.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: BorderSide(color: tk.border)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 4, 0),
        child: Row(children: [
          Expanded(child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, height: 1.35, fontWeight: FontWeight.w600))),
          if (picked && !s.grayVeil) TextButton(onPressed: s.showGrayVeil, child: const Text('Xem vùng xám')),
          TextButton(onPressed: s.stopGrayPick, child: const Text('Xong')),
        ]),
      ),
    );
  }
}

/// Lớp phủ trên ảnh: vùng xám app nhận ra để sáng và có viền, phần còn lại tối đi; kính lúp khi giữ và rê ngón tay.
class GrayPickLayer extends StatefulWidget {
  const GrayPickLayer({super.key, required this.child, required this.zoom});
  final Widget child;

  /// Độ phóng của khung ảnh, để vòng tròn không to theo ảnh.
  final TransformationController zoom;

  @override
  State<GrayPickLayer> createState() => _GrayPickLayerState();
}

class _GrayPickLayerState extends State<GrayPickLayer> {
  Offset? _finger;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final g = s.gray, at = s.grayAt;
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth, h = c.maxHeight;
      void pick(Offset p) => s.pickGray((p.dx / w).clamp(0.0, 1.0), (p.dy / h).clamp(0.0, 1.0));
      return MouseRegion(
        cursor: SystemMouseCursors.precise,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => pick(d.localPosition),
          onPanStart: (d) => setState(() => _finger = d.localPosition),
          onPanUpdate: (d) => setState(() => _finger = d.localPosition),
          onPanCancel: () => setState(() => _finger = null),
          onPanEnd: (_) {
            final p = _finger;
            setState(() => _finger = null);
            if (p != null) pick(p);
          },
          child: Stack(fit: StackFit.expand, clipBehavior: Clip.none, children: [
            widget.child,
            if (g != null)
              IgnorePointer(
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 220),
                  opacity: s.grayVeil && _finger == null ? 1 : 0,
                  child: RgbaImageView(image: g.veil, fit: BoxFit.fill),
                ),
              ),
            // Dấu chỗ vừa chạm.
            if (at != null && _finger == null)
              Positioned(
                left: at.$1 * w - 24,
                top: at.$2 * h - 24,
                width: 48,
                height: 48,
                child: IgnorePointer(
                  child: ValueListenableBuilder(
                    valueListenable: widget.zoom,
                    builder: (_, m, child) => Transform.scale(scale: 1 / m.getMaxScaleOnAxis(), child: child),
                    child: const Center(child: _Mark()),
                  ),
                ),
              ),
            if (_finger != null)
              Positioned(
                left: _finger!.dx - 46,
                top: _finger!.dy - 128,
                child: const IgnorePointer(child: _Loupe()),
              ),
          ]),
        ),
      );
    });
  }
}

class _Mark extends StatelessWidget {
  const _Mark();

  @override
  Widget build(BuildContext context) => Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: context.tk.accent,
          border: Border.all(color: Colors.white, width: 2.5),
          boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 6)],
        ),
        child: const Icon(Ic.check, size: 15, color: Colors.white),
      );
}

/// Kính lúp phía trên ngón tay, chấm giữa là chỗ sẽ lấy màu.
class _Loupe extends StatelessWidget {
  const _Loupe();

  @override
  Widget build(BuildContext context) => const RawMagnifier(
        size: Size(92, 92),
        magnificationScale: 3,
        focalPointOffset: Offset(0, 82),
        decoration: MagnifierDecoration(
          shape: CircleBorder(side: BorderSide(color: Colors.white, width: 3)),
          shadows: [BoxShadow(color: Color(0x66000000), blurRadius: 10)],
        ),
        child: Center(child: SizedBox(width: 10, height: 10, child: DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, border: Border.fromBorderSide(BorderSide(color: Colors.white, width: 2)))))),
      );
}
