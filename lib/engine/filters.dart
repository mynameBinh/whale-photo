import 'dart:typed_data';

import 'pipeline.dart';

/// LUT dựng sẵn. Mỗi LUT là một "look" được nướng thành LUT 3D,
/// áp sau mọi chỉnh sửa của người dùng và trộn theo độ đậm (preset.amount).
class FilterDef {
  const FilterDef(this.name, this.group, this.params, {this.curve, this.grading, this.mixer});
  final String name, group;
  final ParamMap params;
  final List<List<double>>? curve;

  /// [tối, trung tính, sáng] × [góc màu, độ đậm].
  final List<List<double>>? grading;

  /// 8 dải màu × [sắc, bão hòa, độ sáng].
  final List<List<double>>? mixer;

  Extras get extras => Extras(curveRgb: curve, grading: grading, mixer: mixer);
}

List<List<double>> _mix(Map<int, List<double>> m) => List.generate(8, (i) => m[i] ?? [0.0, 0.0, 0.0]);

// Dải màu trong bộ trộn: 0 đỏ, 1 cam, 2 vàng, 3 lục, 4 lục lam, 5 lam, 6 tím, 7 hồng.
const filterGroups = ['Điện ảnh', 'Chân dung', 'Film', 'Tự nhiên', 'Hàn · Nhật', 'Tâm trạng', 'Đen trắng'];

/// Thứ tự hiện ra: Gốc rồi lần lượt từng nhóm.
final filterOrder = [0, for (final g in filterGroups) for (var i = 1; i < filters.length; i++) if (filters[i].group == g) i];

// Dự án đã lưu nhớ LUT theo số thứ tự: chỉ thêm vào cuối, không chèn giữa, không xóa.
final filters = <FilterDef>[
  const FilterDef('Gốc', '', {}),
  // Tự nhiên
  const FilterDef('Trong trẻo', 'Tự nhiên', {'basic.exposure': .12, 'basic.contrast': 10, 'basic.highlights': -12, 'basic.vibrance': 20}),
  const FilterDef('Ấm nắng', 'Tự nhiên', {'norm.temp': 500, 'basic.vibrance': 14, 'basic.contrast': 6}, grading: [[0, 0], [0, 0], [42, 22]]),
  const FilterDef('Lạnh trong', 'Tự nhiên', {'norm.temp': -450, 'basic.highlights': -15, 'basic.saturation': -8, 'basic.exposure': .05}),
  FilterDef('Xanh mướt', 'Tự nhiên', const {'basic.vibrance': 12, 'basic.contrast': 6}, mixer: _mix({2: [-8, 10, 0], 3: [-10, 25, 6], 4: [0, 15, 0]})),
  // Film
  const FilterDef('Kodak', 'Film', {'norm.temp': 250, 'basic.saturation': -5, 'basic.contrast': 6},
      curve: [[0, .06], [.25, .24], [.75, .8], [1, .97]], grading: [[205, 14], [0, 0], [45, 20]]),
  FilterDef('Fuji', 'Film', const {'norm.temp': -150, 'norm.tint': -6, 'basic.contrast': 8},
      curve: const [[0, .04], [.5, .51], [1, .97]], grading: const [[165, 16], [0, 0], [50, 8]], mixer: _mix({3: [12, -10, 0], 0: [0, -8, 0]})),
  const FilterDef('Cổ điển', 'Film', {'basic.saturation': -25, 'norm.temp': 300},
      curve: [[0, .12], [.5, .5], [1, .88]], grading: [[30, 16], [0, 0], [48, 12]]),
  const FilterDef('Bạc màu', 'Film', {'basic.saturation': -35, 'basic.contrast': -10, 'basic.exposure': .08},
      curve: [[0, .1], [.5, .53], [1, .92]]),
  // Hàn · Nhật
  const FilterDef('Hàn Quốc', 'Hàn · Nhật', {'basic.exposure': .2, 'basic.contrast': -10, 'basic.highlights': -20, 'basic.shadows': 15, 'basic.saturation': -10, 'norm.temp': -100, 'norm.tint': 5},
      curve: [[0, .04], [1, 1]]),
  const FilterDef('Nhật Bản', 'Hàn · Nhật', {'basic.exposure': .25, 'basic.contrast': -15, 'basic.saturation': -15, 'norm.temp': -200, 'norm.tint': -4},
      curve: [[0, .1], [.5, .55], [1, .95]], grading: [[190, 10], [0, 0], [0, 0]]),
  const FilterDef('Hồng đào', 'Hàn · Nhật', {'norm.tint': 12, 'norm.temp': 150, 'basic.vibrance': 10, 'basic.exposure': .1}, grading: [[0, 0], [0, 0], [350, 16]]),
  const FilterDef('Sữa', 'Hàn · Nhật', {'basic.exposure': .3, 'basic.contrast': -20, 'basic.saturation': -20, 'basic.highlights': -25, 'norm.temp': 80},
      curve: [[0, .12], [.6, .68], [1, .96]]),
  // Tâm trạng
  const FilterDef('Hoàng hôn', 'Tâm trạng', {'norm.temp': 700, 'norm.tint': 10, 'basic.contrast': 10}, grading: [[280, 12], [0, 0], [30, 30]]),
  const FilterDef('Cam lam', 'Tâm trạng', {'basic.contrast': 12, 'basic.saturation': -5}, grading: [[195, 30], [0, 0], [35, 30]]),
  FilterDef('Rêu', 'Tâm trạng', const {'basic.exposure': -.1, 'basic.contrast': 15, 'basic.saturation': -20},
      curve: const [[0, .05], [1, .95]], grading: const [[200, 20], [0, 0], [40, 10]], mixer: _mix({3: [10, -20, -15], 2: [-10, -10, 0]})),
  const FilterDef('Đêm xanh', 'Tâm trạng', {'norm.temp': -600, 'basic.exposure': -.15, 'basic.contrast': 14, 'basic.saturation': -10}, grading: [[220, 25], [0, 0], [200, 8]]),
  // Đen trắng
  const FilterDef('Đen trắng', 'Đen trắng', {'basic.saturation': -100, 'basic.contrast': 15}),
  const FilterDef('Film đen trắng', 'Đen trắng', {'basic.saturation': -100, 'basic.contrast': 25}, curve: [[0, .05], [.25, .2], [.75, .82], [1, .97]]),
  const FilterDef('Nâu xưa', 'Đen trắng', {'basic.saturation': -100, 'basic.contrast': 8}, curve: [[0, .06], [1, .95]], grading: [[30, 30], [35, 20], [45, 22]]),
  // Điện ảnh
  FilterDef('Bom tấn', 'Điện ảnh', const {'basic.contrast': 14, 'basic.saturation': -6},
      curve: const [[0, .03], [.25, .2], [.75, .8], [1, .98]], grading: const [[192, 38], [0, 0], [36, 34]], mixer: _mix({1: [0, 6, 4], 3: [18, -30, -8], 5: [-14, 0, -6]})),
  FilterDef('Phim lạnh', 'Điện ảnh', const {'norm.temp': -380, 'basic.contrast': 10, 'basic.saturation': -22},
      curve: const [[0, .05], [.3, .26], [1, .95]], grading: const [[210, 22], [200, 6], [190, 8]], mixer: _mix({0: [0, 10, 0], 1: [0, 14, 0]})),
  const FilterDef('Bạc phim', 'Điện ảnh', {'basic.saturation': -48, 'basic.contrast': 26, 'basic.highlights': -8},
      curve: [[0, .02], [.3, .24], [.7, .76], [1, .99]], grading: [[215, 10], [0, 0], [45, 6]]),
  FilterDef('Hoài niệm', 'Điện ảnh', const {'norm.temp': 420, 'basic.contrast': 4, 'basic.saturation': -14},
      curve: const [[0, .08], [.25, .26], [.75, .77], [1, .94]], grading: const [[165, 14], [40, 8], [44, 24]], mixer: _mix({3: [-22, -18, 0], 5: [-20, -25, 0]})),
  FilterDef('Phố đèn', 'Điện ảnh', const {'basic.contrast': 16, 'norm.temp': -180, 'norm.tint': 6},
      curve: const [[0, .03], [.25, .2], [1, .98]], grading: const [[225, 32], [285, 8], [18, 26]], mixer: _mix({0: [0, 14, 0], 5: [6, 16, 0], 7: [0, 12, 0]})),
  // Chân dung
  FilterDef('Da trong', 'Chân dung', const {'basic.exposure': .1, 'basic.contrast': -4, 'basic.highlights': -14, 'basic.shadows': 10},
      mixer: _mix({0: [2, -10, 6], 1: [2, -12, 10], 2: [-4, -18, 4]})),
  FilterDef('Da ấm', 'Chân dung', const {'norm.temp': 220, 'basic.contrast': 6, 'basic.vibrance': 6},
      curve: const [[0, .03], [.5, .52], [1, .98]], grading: const [[20, 8], [0, 0], [38, 16]], mixer: _mix({1: [-2, 4, 4], 3: [10, -20, 0]})),
  FilterDef('Tạp chí', 'Chân dung', const {'basic.contrast': 14, 'basic.saturation': -14, 'basic.shadows': 6},
      curve: const [[0, .04], [.25, .23], [.75, .79], [1, .98]], grading: const [[220, 8], [0, 0], [40, 8]], mixer: _mix({0: [0, -6, 0], 1: [0, -4, 6]})),
  // Film
  FilterDef('Âm bản ấm', 'Film', const {'basic.exposure': .08, 'norm.temp': 180, 'basic.contrast': -4, 'basic.saturation': -8},
      curve: const [[0, .07], [.25, .27], [.75, .78], [1, .97]], grading: const [[185, 10], [0, 0], [40, 14]], mixer: _mix({3: [14, -22, 4], 5: [-8, -14, 6]})),
  FilterDef('Phim ngả đỏ', 'Film', const {'basic.contrast': 10, 'norm.tint': 8, 'basic.vibrance': 8},
      curve: const [[0, .07], [.5, .5], [1, .96]], grading: const [[350, 16], [0, 0], [48, 14]], mixer: _mix({3: [16, -14, -4]})),
];

/// Từ khóa để tìm LUT: màu, cảnh hợp, tên tiếng Anh hay gọi.
const _lutWords = {
  'Gốc': 'original none bỏ màu',
  'Trong trẻo': 'tươi sáng sạch nhẹ ban ngày clean bright fresh',
  'Ấm nắng': 'vàng nắng mùa hè biển ngoài trời warm sunny summer',
  'Lạnh trong': 'xanh lạnh mùa đông tuyết trời cool cold winter',
  'Xanh mướt': 'xanh lá cây cỏ rừng núi thiên nhiên green nature forest',
  'Kodak': 'vàng ấm phim cũ máy film portra gold du lịch',
  'Fuji': 'xanh lá phim cũ máy film fujifilm du lịch',
  'Cổ điển': 'phim cũ xưa retro vintage classic',
  'Bạc màu': 'phim cũ phai nhạt xưa faded matte retro vintage',
  'Hàn Quốc': 'sáng da trắng nhẹ quán cà phê cafe korea korean',
  'Nhật Bản': 'sáng nhạt mờ nhẹ japan japanese airy',
  'Hồng đào': 'hồng ngọt da đáng yêu pink peach con gái',
  'Sữa': 'trắng kem nhạt mịn em bé milky cream soft',
  'Hoàng hôn': 'cam tím chiều nắng ấm biển sunset golden hour',
  'Cam lam': 'cam xanh phim du lịch teal orange',
  'Rêu': 'xanh lá tối trầm rừng buồn moody dark green moss',
  'Đêm xanh': 'xanh lạnh tối đêm thành phố night blue',
  'Đen trắng': 'trắng đen black white bw mono',
  'Film đen trắng': 'trắng đen tương phản black white bw mono noir phim cũ',
  'Nâu xưa': 'nâu cũ ấm sepia brown vintage cà phê',
  'Bom tấn': 'phim rạp cam xanh hành động teal orange cinematic blockbuster hollywood',
  'Phim lạnh': 'xanh lạnh buồn mưa cinematic cold blue',
  'Bạc phim': 'bạc tương phản mạnh xám bleach bypass cinematic silver',
  'Hoài niệm': 'vàng ấm xưa cũ ký ức nostalgia retro vintage cinematic',
  'Phố đèn': 'tím hồng đêm neon thành phố cyberpunk night city cinematic',
  'Da trong': 'da trắng sáng mịn chân dung selfie skin bright portrait',
  'Da ấm': 'da nâu khỏe chân dung selfie nắng skin warm portrait tan',
  'Tạp chí': 'thời trang sang studio chân dung fashion editorial magazine portrait',
  'Âm bản ấm': 'phim cũ vàng ấm máy film portra negative đồ ăn món cà phê',
  'Phim ngả đỏ': 'đỏ hồng phim cũ máy film red cinestill retro',
};

/// Gợi ý khi chưa gõ gì.
const lutHints = ['Ấm', 'Lạnh', 'Chân dung', 'Phim cũ', 'Biển', 'Thành phố', 'Cà phê', 'Đen trắng'];

String lutWords(int i) => '${filters[i].name} ${filters[i].group} ${_lutWords[filters[i].name] ?? ''}';

const _marks = {
  'a': 'àáảãạăằắẳẵặâầấẩẫậ', 'e': 'èéẻẽẹêềếểễệ', 'i': 'ìíỉĩị', 'o': 'òóỏõọôồốổỗộơờớởỡợ', //
  'u': 'ùúủũụưừứửữự', 'y': 'ỳýỷỹỵ', 'd': 'đ',
};
final _plain = {for (final e in _marks.entries) for (final r in e.value.runes) r: e.key};

/// Chữ thường, bỏ dấu tiếng Việt (cả dấu gõ rời kiểu tổ hợp).
String plainText(String s) => [
      for (final r in s.toLowerCase().runes)
        if (r < 0x300 || r > 0x36F) _plain[r] ?? String.fromCharCode(r),
    ].join();

/// Độ khớp của [query] với một LUT, càng lớn càng hợp; 0 là không khớp.
/// Gõ có dấu hay không dấu đều được, gõ nửa chữ cũng ra.
int lutScore(String query, String name, String words) {
  final gap = RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true);
  final q = [for (final w in query.toLowerCase().split(gap)) if (w.isNotEmpty) w];
  if (q.isEmpty) return 1;
  final raw = ' ${words.toLowerCase().split(gap).join(' ')} ', bare = plainText(raw);
  final title = ' ${name.toLowerCase().split(gap).join(' ')} ', plainTitle = plainText(title);
  final all = plainText(q.join(' '));
  if (!q.every((w) => bare.contains(' ${plainText(w)}'))) return 0;
  var n = 1;
  if (bare.contains(' $all')) n += 2; // cả cụm đứng liền nhau
  if (raw.contains(' ${q.join(' ')}')) n += 3; // đúng cả dấu
  if (plainTitle.contains(' $all')) n += 2;
  if (title.contains(' ${q.join(' ')}')) n += 4;
  return n;
}

final _baked = <int, CubeLut>{};

/// LUT của bộ lọc [i] (nướng một lần rồi giữ lại).
CubeLut? filterLut(int i) {
  if (i <= 0 || i >= filters.length) return null;
  return _baked.putIfAbsent(i, () {
    const n = 25;
    final f = filters[i];
    final pipe = ColorPipeline(f.params, f.extras);
    final data = Float32List(n * n * n * 3);
    var o = 0;
    for (var bi = 0; bi < n; bi++) {
      for (var gi = 0; gi < n; gi++) {
        for (var ri = 0; ri < n; ri++) {
          final c = pipe.apply(ri / (n - 1), gi / (n - 1), bi / (n - 1), spatial: false);
          data[o++] = c[0];
          data[o++] = c[1];
          data[o++] = c[2];
        }
      }
    }
    return CubeLut(n, data, title: f.name);
  });
}

/// Ảnh nhỏ xem trước: [src] thu về cạnh ~[edge] px rồi áp từng bộ lọc.
List<RgbaImage> filterThumbs(RgbaImage src, {int edge = 112}) {
  final k = src.width > src.height ? src.width / edge : src.height / edge;
  final w = (src.width / k).round().clamp(1, edge), h = (src.height / k).round().clamp(1, edge);
  final base = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    final sy = (y * k).floor().clamp(0, src.height - 1);
    for (var x = 0; x < w; x++) {
      final sx = (x * k).floor().clamp(0, src.width - 1);
      final si = (sy * src.width + sx) * 4, di = (y * w + x) * 4;
      base[di] = src.pixels[si];
      base[di + 1] = src.pixels[si + 1];
      base[di + 2] = src.pixels[si + 2];
      base[di + 3] = 255;
    }
  }
  final out = <RgbaImage>[];
  for (var i = 0; i < filters.length; i++) {
    if (i == 0) {
      out.add(RgbaImage(w, h, Uint8List.fromList(base)));
      continue;
    }
    // Tính thẳng từng điểm: ảnh nhỏ này ít điểm hơn cả một bảng LUT.
    final pipe = ColorPipeline(filters[i].params, filters[i].extras);
    final px = Uint8List(w * h * 4);
    for (var j = 0; j < px.length; j += 4) {
      final c = pipe.apply(base[j] / 255, base[j + 1] / 255, base[j + 2] / 255, spatial: false);
      px[j] = (c[0] * 255).round().clamp(0, 255);
      px[j + 1] = (c[1] * 255).round().clamp(0, 255);
      px[j + 2] = (c[2] * 255).round().clamp(0, 255);
      px[j + 3] = 255;
    }
    out.add(RgbaImage(w, h, px));
  }
  return out;
}
