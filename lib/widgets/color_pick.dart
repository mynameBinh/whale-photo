import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'common.dart';

/// Các chấm màu; ô cuối mở bảng chọn màu tự do.
class SwatchRow extends StatelessWidget {
  const SwatchRow({super.key, required this.colors, required this.selected, required this.onPick, this.onCustom});
  final List<int> colors;
  final int? selected;
  final ValueChanged<int> onPick;

  /// (màu, đang kéo) khi chọn tự do.
  final void Function(int color, bool live)? onCustom;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final own = selected != null && !colors.contains(selected);
    Widget dot({required Widget child, required bool on, required VoidCallback onTap, required String label}) => Semantics(
          button: true,
          selected: on,
          label: label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: SizedBox(
              width: 38,
              height: 40,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: on ? 34 : 28,
                  height: on ? 34 : 28,
                  padding: EdgeInsets.all(on ? 3 : 0),
                  decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: on ? tk.accent : Colors.transparent, width: on ? 2 : 0)),
                  child: child,
                ),
              ),
            ),
          ),
        );
    Widget fill(Color c) => DecoratedBox(decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: const Color(0x22000000))));
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (onCustom != null)
        dot(
          label: 'Màu khác',
          on: own,
          onTap: () => _open(context),
          child: own
              ? fill(Color(0xFF000000 | selected!))
              : const DecoratedBox(
                  decoration: BoxDecoration(shape: BoxShape.circle, gradient: SweepGradient(colors: [Color(0xFFE0565B), Color(0xFFE9B44C), Color(0xFF7DB46C), Color(0xFF4C9BB8), Color(0xFF8A6BC0), Color(0xFFD35B96), Color(0xFFE0565B)])),
                ),
        ),
      for (final c in colors) dot(label: 'Màu ${c.toRadixString(16)}', on: c == selected, onTap: () => onPick(c), child: fill(Color(0xFF000000 | c))),
    ]);
  }

  void _open(BuildContext context) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        barrierColor: Colors.transparent,
        builder: (_) => SafeArea(child: Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), child: HsvPicker(start: Color(0xFF000000 | (selected ?? colors.first)), onChanged: (c, live) => onCustom!(c.toARGB32() & 0xFFFFFF, live)))),
      );
}

/// Bảng màu tự do: ô đậm nhạt và thanh sắc màu. Màu đổi trực tiếp trên ảnh khi kéo.
class HsvPicker extends StatefulWidget {
  const HsvPicker({super.key, required this.start, required this.onChanged});
  final Color start;
  final void Function(Color c, bool live) onChanged;

  @override
  State<HsvPicker> createState() => _HsvPickerState();
}

class _HsvPickerState extends State<HsvPicker> {
  late HSVColor _c = HSVColor.fromColor(widget.start);
  bool _moved = false;

  void _set(HSVColor c) {
    setState(() => _c = c);
    widget.onChanged(c.toColor(), _moved);
    _moved = true;
  }

  Widget _drag({required double height, required void Function(double x, double y) at, required Widget child}) => SizedBox(
        height: height,
        child: LayoutBuilder(builder: (_, box) {
          void go(Offset p) => at((p.dx / box.maxWidth).clamp(0, 1), (p.dy / height).clamp(0, 1));
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanDown: (d) => go(d.localPosition),
            onPanUpdate: (d) => go(d.localPosition),
            child: child,
          );
        }),
      );

  Widget _knob(double x, double y, Color c, {double size = 24}) => Align(
        alignment: Alignment(x * 2 - 1, y * 2 - 1),
        child: Container(width: size, height: size, decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2.5), boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 4)])),
      );

  @override
  Widget build(BuildContext context) {
    final pure = HSVColor.fromAHSV(1, _c.hue, 1, 1).toColor();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _drag(
        height: 150,
        at: (x, y) => _set(HSVColor.fromAHSV(1, _c.hue, x, 1 - y)),
        child: Stack(fit: StackFit.expand, children: [
          DecoratedBox(decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), gradient: LinearGradient(colors: [Colors.white, pure]))),
          DecoratedBox(decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0xFF000000)]))),
          _knob(_c.saturation, 1 - _c.value, _c.toColor()),
        ]),
      ),
      const SizedBox(height: 14),
      _drag(
        height: 28,
        at: (x, _) => _set(_c.withHue((x * 360).clamp(0, 359.9))),
        child: Stack(alignment: Alignment.center, children: [
          Container(
            height: 14,
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(7), gradient: LinearGradient(colors: [for (var h = 0; h <= 360; h += 60) HSVColor.fromAHSV(1, (h % 360).toDouble(), 1, 1).toColor()])),
          ),
          _knob(_c.hue / 360, .5, pure, size: 26),
        ]),
      ),
      SizedBox(height: bottomGap(context)),
    ]);
  }
}
