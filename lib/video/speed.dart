/// Tốc độ theo đường cong: nhanh chậm trong cùng một clip. Các số là tốc độ ở những đoạn dài bằng nhau của clip.
/// Tên được lưu trong dự án: đừng đổi.
enum SpeedCurve {
  none('Đều', [1]),
  velocity('Vọt nhịp', [3.2, 2.2, .9, .45, .4, .5, 1.1, 2.6]),
  hero('Người hùng', [2.4, 1.8, .8, .4, .35, .4, .8, 1.8, 2.4]),
  bullet('Ngưng đọng', [2.6, 2.6, 1.6, .3, .25, .3, 1.6, 2.6, 2.6]),
  jump('Nhảy bước', [.6, 2.8, .6, 2.8, .6, 2.8, .6]),
  rampIn('Vào nhanh', [3.6, 2.8, 2, 1.4, 1, .8, .8]),
  rampOut('Ra nhanh', [.8, .8, 1, 1.4, 2, 2.8, 3.6]);

  const SpeedCurve(this.label, this.steps);
  final String label;
  final List<double> steps;

  /// Tốc độ trung bình cả clip (tổng quãng chia tổng thời gian).
  double get mean => steps.length / steps.fold(0.0, (s, v) => s + 1 / v);

  /// Đã đi được bao nhiêu phần clip khi trôi qua [x] (0..1) thời gian của cảnh.
  double progress(double x) {
    if (steps.length == 1) return x;
    final all = steps.fold(0.0, (s, v) => s + 1 / v);
    var left = x.clamp(0.0, 1.0) * all;
    for (var i = 0; i < steps.length; i++) {
      final d = 1 / steps[i];
      if (left <= d) return (i + left / d) / steps.length;
      left -= d;
    }
    return 1;
  }
}
