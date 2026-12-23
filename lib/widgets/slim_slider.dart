import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';

/// Thanh kéo mảnh một hàng: phần tô chạy từ mốc mặc định (thanh hai chiều thì tô từ giữa ra),
/// số ở bên phải; chạm vào số để về mặc định.
class SlimSlider extends StatelessWidget {
  const SlimSlider({super.key, required this.label, required this.value, required this.onChanged, this.min = 0, this.max = 100, this.def = 0, this.onStart, this.onEnd, this.onReset, this.leading, this.text});

  /// Đọc cho trình đọc màn hình.
  final String label;
  final double value, min, max, def;
  final ValueChanged<double> onChanged;
  final VoidCallback? onStart, onEnd, onReset;
  final IconData? leading;
  final String? text;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final changed = (value - def).abs() > 1e-6;
    final r = value.round();
    return SizedBox(
      height: 40,
      child: Row(children: [
        if (leading != null) Padding(padding: const EdgeInsets.only(left: 4), child: Icon(leading, size: 17, color: tk.muted)),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              trackShape: _FromDefault((def - min) / (max - min)),
              activeTrackColor: tk.accent,
              inactiveTrackColor: tk.border,
              thumbColor: tk.accent,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9, elevation: 1),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              semanticFormatterCallback: (v) => '$label ${v.round()}',
              onChangeStart: (_) => onStart?.call(),
              onChangeEnd: (_) => onEnd?.call(),
              onChanged: (v) {
                // Qua mốc mặc định thì hít nhẹ và rung.
                final near = (v - def).abs() <= (max - min) * .015;
                if (near && changed) HapticFeedback.selectionClick();
                onChanged(near ? def : v);
              },
            ),
          ),
        ),
        Tooltip(
          message: 'Đặt lại $label',
          child: InkWell(
            onTap: changed && onReset != null ? onReset : null,
            borderRadius: BorderRadius.circular(kRadius),
            child: Container(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 36),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                text ?? (min < 0 && r > 0 ? '+$r' : r < 0 ? '−${-r}' : '$r'),
                style: TextStyle(fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()], fontWeight: FontWeight.w700, color: changed ? tk.text : tk.muted),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class _FromDefault extends SliderTrackShape with BaseSliderTrackShape {
  const _FromDefault(this.at);
  final double at;

  @override
  void paint(PaintingContext context, Offset offset,
      {required RenderBox parentBox, required SliderThemeData sliderTheme, required Animation<double> enableAnimation, required Offset thumbCenter, Offset? secondaryOffset, bool isEnabled = false, bool isDiscrete = false, required TextDirection textDirection}) {
    final r = getPreferredRect(parentBox: parentBox, offset: offset, sliderTheme: sliderTheme), c = context.canvas;
    final round = Radius.circular(r.height / 2);
    c.drawRRect(RRect.fromRectAndRadius(r, round), Paint()..color = sliderTheme.inactiveTrackColor!);
    final x = r.left + r.width * at, on = Paint()..color = sliderTheme.activeTrackColor!;
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(math.min(x, thumbCenter.dx), r.top, math.max(x, thumbCenter.dx), r.bottom), round), on);
    if (at > 0) c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, r.center.dy), width: 2.4, height: 11), const Radius.circular(1.2)), on);
  }
}
