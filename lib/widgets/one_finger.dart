import 'package:flutter/widgets.dart';

/// Kéo và chạm bằng một ngón trên ảnh, nhường hẳn hai ngón cho phóng to và di chuyển:
/// ngón thứ hai vừa chạm là việc đang kéo được bỏ ([onCancel]).
class OneFinger extends StatefulWidget {
  const OneFinger({super.key, required this.child, this.onTap, this.onStart, this.onMove, this.onEnd, this.onCancel});
  final Widget child;
  final void Function(Offset at)? onTap, onStart;
  final void Function(Offset at, Offset by)? onMove;
  final VoidCallback? onEnd, onCancel;

  @override
  State<OneFinger> createState() => _OneFingerState();
}

class _OneFingerState extends State<OneFinger> {
  final _down = <int>{};
  Offset? _from;
  Offset _last = Offset.zero;
  bool _dragging = false;

  void _stop() {
    if (_dragging) widget.onCancel?.call();
    _dragging = false;
    _from = null;
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          _down.add(e.pointer);
          if (_down.length > 1) return _stop();
          _from = _last = e.localPosition;
        },
        onPointerMove: (e) {
          final from = _from;
          if (from == null) return;
          if (!_dragging) {
            if ((e.localPosition - from).distance < 5) return;
            _dragging = true;
            widget.onStart?.call(from);
          }
          widget.onMove?.call(e.localPosition, e.localPosition - _last);
          _last = e.localPosition;
        },
        onPointerUp: (e) {
          _down.remove(e.pointer);
          final from = _from;
          if (from == null) return;
          _from = null;
          if (_dragging) {
            _dragging = false;
            widget.onEnd?.call();
          } else {
            widget.onTap?.call(from);
          }
        },
        onPointerCancel: (e) {
          _down.remove(e.pointer);
          _stop();
        },
        child: widget.child,
      );
}
