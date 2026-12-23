import 'dart:math' as math;
import 'dart:ui';

import 'media.dart';

/// Kiểu ghép của một cảnh: đặt một hay nhiều ảnh, clip trong khung thế nào.
/// Tên được lưu trong dự án: đừng đổi (dự án cũ dùng 'single' cho đầy khung).
enum SceneLayout {
  full('Đầy khung', 1),
  blur('Nền mờ', 1),
  card('Khung giấy', 1),
  split('Chia đôi', 2),
  rows3('Ba tầng', 3),
  hero('Một lớn hai nhỏ', 3),
  grid('Lưới bốn', 4),
  six('Sáu ô', 6),
  inset('Khung nhỏ', 2),
  polaroid('Polaroid', 5),
  strip('Cuộn phim', 12);

  const SceneLayout(this.label, this.most);
  final String label;

  /// Nhiều nhất bấy nhiêu ảnh, clip trong một cảnh.
  final int most;

  /// Khung chia thành các ô kề nhau.
  bool get cells => const {split, rows3, hero, grid, six}.contains(this);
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
    if (n == 1 && (lead.layout.cells || lead.layout == SceneLayout.inset)) lead.layout = SceneLayout.full;
    i += n;
  }
}

/// Gom [items] thành các cảnh cùng kiểu [l].
void arrange(List<MediaItem> items, SceneLayout l) {
  for (var i = 0; i < items.length; i++) {
    items[i]
      ..joined = i % l.most != 0
      ..layout = l;
    // Kiểu nhiều ô mà lẻ một ảnh cuối thì để ảnh ấy đầy khung.
    if (l.cells && i % l.most == 0 && i == items.length - 1) items[i].layout = SceneLayout.full;
  }
}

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
