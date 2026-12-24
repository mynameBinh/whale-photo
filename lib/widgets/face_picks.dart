import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../state/editor_state.dart';
import '../theme/tokens.dart';
import 'beauty_desk.dart';

/// Ảnh nhiều người lúc chỉnh khuôn mặt: vòng quanh từng mặt, chạm để đổi người.
class FacePicks extends StatelessWidget {
  const FacePicks({super.key, required this.zoom});
  final TransformationController zoom;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>(), m = s.viewMap, pv = s.photo?.loaded?.preview;
    if (m == null || pv == null) return const SizedBox.shrink();
    final who = s.who, ai = s.photo!.ai!;
    final spots = [
      for (final i in s.people)
        () {
          final (x, y, side) = personBox(ai, i, pv.width, pv.height);
          final u = x / pv.width, v = y / pv.height;
          final (a, b) = m.toView(u, v);
          return (i, a, b, m.lengthToView(u, v, side / m.srcLong) * m.viewLong / m.outW);
        }(),
    ];
    return LayoutBuilder(
      builder: (context, box) => ValueListenableBuilder(
        valueListenable: zoom,
        builder: (context, _, __) {
          final k = zoom.value.getMaxScaleOnAxis();
          return Stack(clipBehavior: Clip.none, children: [
            for (final (i, u, v, w) in spots)
              if (w * box.maxWidth case final d)
                Positioned(
                  left: u * box.maxWidth - d / 2,
                  top: v * box.maxHeight - d / 2,
                  width: d,
                  height: d,
                  child: _Tap(
                    key: ValueKey(('mat', i)),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      s.pickPerson(i);
                    },
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: const Color(0x00000000),
                        border: Border.all(color: i == who || who == null ? context.tk.accent : const Color(0xB3FFFFFF), width: (i == who ? 2.2 : 1.4) / k),
                      ),
                    ),
                  ),
                ),
          ]);
        },
      ),
    );
  }
}

/// Chạm nhanh ăn ngay khi nhấc tay, không chờ xem có chạm đúp (phóng to) hay không.
class _Tap extends StatefulWidget {
  const _Tap({super.key, required this.onTap, required this.child});
  final VoidCallback onTap;
  final Widget child;
  @override
  State<_Tap> createState() => _TapState();
}

class _TapState extends State<_Tap> {
  PointerDownEvent? _down;
  int _fingers = 0;

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _down = ++_fingers == 1 ? e : null,
        onPointerCancel: (_) {
          _fingers = 0;
          _down = null;
        },
        onPointerUp: (e) {
          _fingers = 0;
          final d = _down;
          _down = null;
          if (d != null && (e.position - d.position).distance < 12 && e.timeStamp - d.timeStamp < const Duration(milliseconds: 300)) widget.onTap();
        },
        child: widget.child,
      );
}
