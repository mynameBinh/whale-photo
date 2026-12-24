import 'dart:math' as math;
import 'dart:ui';

import 'media.dart';

/// Nhóm kiểu ghép trong bảng chọn.
enum LayoutGroup {
  one('Một ảnh'),
  grid('Lưới'),
  move('Chuyển động'),
  craft('Thủ công');

  const LayoutGroup(this.label);
  final String label;
}

/// Kiểu ghép của một cảnh: đặt một hay nhiều ảnh, clip trong khung thế nào.
/// Tên được lưu trong dự án: đừng đổi (dự án cũ dùng 'single' cho đầy khung).
enum SceneLayout {
  full('Đầy khung', 1, LayoutGroup.one),
  blur('Nền mờ', 1, LayoutGroup.one),
  card('Khung giấy', 1, LayoutGroup.one),
  split('Chia đôi', 2, LayoutGroup.grid, least: 2),
  rows3('Ba tầng', 3, LayoutGroup.grid, least: 2),
  hero('Một lớn hai nhỏ', 3, LayoutGroup.grid, least: 2),
  grid('Lưới bốn', 4, LayoutGroup.grid, least: 2),
  six('Sáu ô', 6, LayoutGroup.grid, least: 2),
  inset('Khung nhỏ', 2, LayoutGroup.grid, least: 2),
  polaroid('Polaroid', 5, LayoutGroup.craft),
  strip('Cuộn phim', 12, LayoutGroup.move),
  echo('Khung lặp', 1, LayoutGroup.one),
  slices('Cắt lớp', 1, LayoutGroup.one),
  tiles('Ô lệch', 1, LayoutGroup.one),
  trio('Ba dải liền', 3, LayoutGroup.grid, least: 2),
  slant('Khung chéo', 4, LayoutGroup.grid, least: 2),
  mosaic('Khảm chữ', 8, LayoutGroup.grid, least: 2),
  nine('Chín ô', 9, LayoutGroup.grid, least: 2),
  zoomout('Zoom ngược', 12, LayoutGroup.move, least: 2),
  wall('Tường ảnh', 12, LayoutGroup.move, least: 2),
  carousel('Băng chuyền 3D', 10, LayoutGroup.move, least: 2),
  before('Trước / Sau', 2, LayoutGroup.move, least: 2),
  scatter('Rải ảnh', 12, LayoutGroup.craft, least: 2),
  prints('Ảnh in', 3, LayoutGroup.craft),
  booth('Photobooth', 4, LayoutGroup.craft),
  scrap('Sổ dán', 4, LayoutGroup.craft),
  page('Trang tạp chí', 2, LayoutGroup.craft),
  calendar('Lịch tháng', 31, LayoutGroup.craft, least: 2);

  const SceneLayout(this.label, this.most, this.group, {this.least = 1});
  final String label;
  final LayoutGroup group;

  /// Nhiều nhất bấy nhiêu ảnh, clip trong một cảnh; ít hơn [least] thì ảnh ấy để đầy khung.
  final int most, least;

  /// Khung chia thành các ô kề nhau.
  bool get cells => const {split, rows3, hero, grid, six}.contains(this);

  /// Ảnh phủ kín khung, không thấy nền phía sau.
  bool get covers => const {full, inset, zoomout, wall, before, slices}.contains(this);

  /// Cảnh dựng riêng trong collage.dart.
  bool get designed => index >= echo.index;

  /// Nhiều ảnh nhỏ vào cùng khung: vào nhanh gấp đôi nhịp cảnh.
  bool get quick => cells || const {inset, trio, slant, mosaic, nine, wall, scatter, booth, scrap, calendar, before}.contains(this);

  /// Đi từng ảnh theo thứ tự nên luôn lần lượt, kể cả khi tắt "Hiện lần lượt".
  bool get steps => const {strip, zoomout, carousel, before}.contains(this);
}

/// Các ô của kiểu ghép trong khung [r]. Thiếu ảnh thì các ô còn lại giãn ra, không để trống.
List<Rect> cellsOf(SceneLayout l, Rect r, int n, double gap) {
  final tall = r.height >= r.width;
  List<Rect> run(Rect b, int k, bool down) => [
        for (var i = 0; i < k; i++)
          down
              ? Rect.fromLTWH(b.left, b.top + i * (b.height + gap) / k, b.width, (b.height - gap * (k - 1)) / k)
              : Rect.fromLTWH(b.left + i * (b.width + gap) / k, b.top, (b.width - gap * (k - 1)) / k, b.height),
      ];
  switch (n) {
    case <= 1:
      return [r];
    case 2:
      return run(r, 2, tall);
    case 3 when l == SceneLayout.rows3:
      return run(r, 3, tall);
    case 3:
      if (tall) {
        final h = (r.height - gap) * .6;
        return [Rect.fromLTWH(r.left, r.top, r.width, h), ...run(Rect.fromLTRB(r.left, r.top + h + gap, r.right, r.bottom), 2, false)];
      }
      final w = (r.width - gap) * .6;
      return [Rect.fromLTWH(r.left, r.top, w, r.height), ...run(Rect.fromLTRB(r.left + w + gap, r.top, r.right, r.bottom), 2, true)];
    default:
      final perRow = tall || n <= 4 ? 2 : 3, rows = (n / perRow).ceil();
      return [
        for (final (i, row) in run(r, rows, true).indexed) ...run(row, math.min(perRow, n - i * perRow), false),
      ];
  }
}

/// Chỉ số các ảnh, clip theo từng cảnh.
List<List<int>> scenesOf(List<MediaItem> items) {
  final out = <List<int>>[];
  for (var i = 0; i < items.length; i++) {
    if (out.isEmpty || !items[i].joined) {
      out.add([i]);
    } else {
      out.last.add(i);
    }
  }
  return out;
}

/// Giữ các cảnh hợp lệ sau khi thêm, bớt, đổi chỗ: ảnh đầu tiên luôn mở cảnh, cảnh không quá số ô,
/// cả cảnh cùng một kiểu, kiểu nhiều ô mà còn một ảnh thì về đầy khung.
void normalise(List<MediaItem> items) {
  for (var i = 0; i < items.length;) {
    final lead = items[i]..joined = false;
    var n = 1;
    while (i + n < items.length && items[i + n].joined && n < lead.layout.most) {
      items[i + n++].layout = lead.layout;
    }
    if (n < lead.layout.least) lead.layout = SceneLayout.full;
    i += n;
  }
}

/// Gom [items] thành các cảnh, lần lượt theo các kiểu trong [mix] rồi quay vòng.
void arrangeMix(List<MediaItem> items, List<SceneLayout> mix) {
  for (var i = 0, k = 0; i < items.length; k++) {
    var l = mix[k % mix.length];
    final n = math.min(l.most, items.length - i);
    // Kiểu nhiều ô mà lẻ một ảnh cuối thì để ảnh ấy đầy khung.
    if (n < l.least) l = SceneLayout.full;
    for (var j = 0; j < n; j++) {
      items[i + j]
        ..joined = j > 0
        ..layout = l;
    }
    i += n;
  }
}

/// Gom [items] thành các cảnh cùng kiểu [l].
void arrange(List<MediaItem> items, SceneLayout l) => arrangeMix(items, [l]);

/// Tự ghép theo ảnh: hình cùng chiều với khung thì để đầy khung, hình trái chiều nằm cạnh nhau thì xếp chung,
/// lẻ một tấm thì đặt trên nền mờ, và cứ một chuỗi ảnh dài thì có một khung nhiều ô cho đỡ đều đều.
void autoArrange(List<MediaItem> items, double frameRatio) {
  bool fits(MediaItem m) {
    final r = m.width / m.height;
    return (r / frameRatio) > .62 && (r / frameRatio) < 1.62;
  }

  void put(int from, int n, SceneLayout l) {
    for (var k = from; k < from + n; k++) {
      items[k]
        ..joined = k > from
        ..layout = l;
    }
  }

  var i = 0, since = 0;
  while (i < items.length) {
    if (!fits(items[i])) {
      var n = 1;
      while (i + n < items.length && n < 3 && !fits(items[i + n]) && !items[i].isVideo && !items[i + n].isVideo) {
        n++;
      }
      put(i, n, n == 1 ? SceneLayout.blur : (n == 2 ? SceneLayout.split : SceneLayout.rows3));
      i += n;
      since++;
      continue;
    }
    final run = items.skip(i).takeWhile((m) => fits(m) && !m.isVideo).length;
    if (since >= 3 && run >= 4) {
      put(i, 4, SceneLayout.grid);
      i += 4;
      since = 0;
    } else {
      put(i, 1, SceneLayout.full);
      i++;
      since++;
    }
  }
}
