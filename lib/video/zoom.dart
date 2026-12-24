import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Mức phóng của camera, chạy liền mạch như camera của iPhone. Giá trị là mức đang hiện (1 = ống kính chính).
///
/// Mắt cảm nhận độ phóng theo tỉ lệ chứ không theo hiệu số, nên mọi chuyển động đều đi đều theo logarit.
class SmoothZoom extends ValueNotifier<double> {
  SmoothZoom(TickerProvider owner, {required this.send, required this.ramp}) : super(1) {
    _clock = owner.createTicker(_tick);
  }

  /// Đặt mức phóng cho camera.
  final Future<void> Function(double z) send;

  /// Nhờ máy tự lướt tới [z]. Trả về false nếu máy không biết làm, khi đó lướt bằng [send] từng khung hình.
  final Future<bool> Function(double z, Duration time) ramp;

  late final Ticker _clock;
  double lo = 1, hi = 1;
  double _goal = 1, _from = 1, _last = 0;

  /// Độ dài lần lướt đang chạy (giây). 0 = đang bám theo ngón tay.
  double _long = 0;
  bool _native = false, _busy = false, _gone = false;
  double? _next;

  /// Mức đang nhắm tới.
  double get goal => _goal;

  /// Vào thẳng mức [z], không chuyển động (lúc vừa mở camera).
  void jump(double z, double from, double to) {
    _clock.stop();
    lo = from;
    hi = math.max(from, to);
    value = _goal = z.clamp(lo, hi);
    _put(value);
  }

  /// Bám theo ngón tay: đuổi kịp trong khoảng một phần hai mươi giây nên tay run vẫn mượt.
  void follow(double z) {
    _goal = z.clamp(lo, hi);
    _long = 0;
    _native = false;
    _run();
  }

  /// Lướt tới mốc [z] khi bấm nút.
  void glide(double z) {
    z = z.clamp(lo, hi);
    final far = (math.log(z / value) / math.ln2).abs();
    if (far < .001) return;
    _goal = z;
    _from = value;
    _long = (.22 + .13 * far).clamp(.22, .6);
    _native = true;
    _run(again: true);
    ramp(z, Duration(milliseconds: (_long * 1000).round())).then((ok) => _native = _native && ok, onError: (_) => _native = false);
  }

  void _run({bool again = false}) {
    if (again) _clock.stop();
    if (_clock.isActive) return;
    _last = 0;
    _clock.start();
  }

  void _tick(Duration d) {
    final t = d.inMicroseconds / 1e6;
    if (_long > 0) {
      final p = (t / _long).clamp(0.0, 1.0), e = p * p * (3 - 2 * p);
      value = p >= 1 ? _goal : _from * math.pow(_goal / _from, e);
      if (p >= 1) _clock.stop();
    } else {
      final dt = math.max(1 / 240, t - _last);
      value *= math.pow(_goal / value, 1 - math.exp(-dt / .045));
      if ((value / _goal - 1).abs() < .0015) {
        value = _goal;
        _clock.stop();
      }
    }
    _last = t;
    if (!_native) _put(value);
  }

  /// Mỗi lúc chỉ một lệnh nằm trên đường: camera chậm thì bỏ các mức ở giữa, không dồn hàng.
  Future<void> _put(double z) async {
    _next = z;
    if (_busy) return;
    _busy = true;
    while (_next != null && !_gone) {
      final now = _next!;
      _next = null;
      try {
        await send(now);
      } catch (_) {}
    }
    _busy = false;
  }

  @override
  void dispose() {
    _gone = true;
    _clock.dispose();
    super.dispose();
  }
}
