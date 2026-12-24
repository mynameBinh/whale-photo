import 'dart:math' as math;
import 'dart:typed_data';

import 'color_science.dart';

import 'ai/heal.dart';
import 'ai/makeup.dart';
import 'ai/inpaint.dart';

/// Thông số của một ảnh: khóa dạng 'công_cụ.thông_số' → giá trị.
typedef ParamMap = Map<String, double>;

/// Dữ liệu chỉnh không phải thanh trượt (đường cong, trộn màu, màu theo vùng, LUT, match).
class Extras {
  Extras({
    List<List<double>>? curveRgb,
    this.curveR,
    this.curveG,
    this.curveB,
    List<List<double>>? mixer,
    List<List<double>>? grading,
    this.lut,
    this.match,
    List<ErasePatch>? patches,
    List<TextItem>? texts,
    List<HealSpot>? heals,
    List<PaintStroke>? paints,
  })  : patches = patches ?? [],
        heals = heals ?? [],
        paints = paints ?? [],
        texts = texts ?? [],
        curveRgb = curveRgb ?? identityCurve(),
        mixer = mixer ?? List.generate(8, (_) => [0.0, 0.0, 0.0]),
        grading = grading ?? List.generate(3, (_) => [0.0, 0.0]);

  /// Điểm đường cong [x, y] trong 0..1.
  List<List<double>> curveRgb;
  List<List<double>>? curveR, curveG, curveB;

  /// 8 dải màu × [sắc, bão hòa, độ sáng] trong −100..100.
  List<List<double>> mixer;

  /// 3 vùng (tối, trung tính, sáng) × [góc màu 0..360, độ đậm 0..100].
  List<List<double>> grading;

  CubeLut? lut;
  MatchTransfer? match;

  /// Miếng vá Xóa vật (theo thứ tự đã xóa).
  List<ErasePatch> patches;

  /// Các đốm đã chấm bằng công cụ Khuyết điểm.
  List<HealSpot> heals;

  /// Nét cọ trang điểm.
  List<PaintStroke> paints;

  /// Chữ đặt trên ảnh (vẽ sau cùng, kể cả sau khung).
  List<TextItem> texts;

  /// Bản chỉ có phần màu (bỏ miếng vá, chữ) để gửi sang luồng khác cho nhẹ.
  Extras forColor() => Extras(curveRgb: curveRgb, curveR: curveR, curveG: curveG, curveB: curveB, mixer: mixer, grading: grading, lut: lut, match: match);

  static List<List<double>> identityCurve() => [
        [0, 0],
        [1, 1]
      ];

  Extras copy() => Extras(
        curveRgb: [for (final p in curveRgb) [...p]],
        curveR: curveR == null ? null : [for (final p in curveR!) [...p]],
        curveG: curveG == null ? null : [for (final p in curveG!) [...p]],
        curveB: curveB == null ? null : [for (final p in curveB!) [...p]],
        mixer: [for (final m in mixer) [...m]],
        grading: [for (final g in grading) [...g]],
        lut: lut,
        match: match,
        patches: [...patches],
        texts: [for (final t in texts) t.copy()],
        heals: [...heals],
        paints: [...paints],
      );
}

/// Một dòng chữ trên ảnh. Toạ độ tâm [x], [y] và cỡ chữ [size] tính theo khung ảnh cuối (0..1).
class TextItem {
  TextItem(this.text, {this.x = .5, this.y = .5, this.size = .07, this.color = 0xFFFFFFFF, this.font = 0, this.box = false, this.align = 1});
  String text;
  double x, y, size;
  int color, font, align; // align: 0 trái, 1 giữa, 2 phải
  bool box;

  TextItem copy() => TextItem(text, x: x, y: y, size: size, color: color, font: font, box: box, align: align);

  Map<String, Object> toJson() => {'text': text, 'x': x, 'y': y, 'size': size, 'color': color, 'font': font, 'box': box, 'align': align};

  static TextItem fromJson(Map m) => TextItem(m['text'] as String,
      x: (m['x'] as num).toDouble(),
      y: (m['y'] as num).toDouble(),
      size: (m['size'] as num).toDouble(),
      color: (m['color'] as num).toInt(),
      font: (m['font'] as num?)?.toInt() ?? 0,
      box: m['box'] == true,
      align: (m['align'] as num?)?.toInt() ?? 1);
}

/// Ảnh RGBA 8-bit.
class RgbaImage {
  RgbaImage(this.width, this.height, this.pixels);
  final int width, height;
  final Uint8List pixels;
}

double _p(ParamMap m, String k, [double d = 0]) => m[k] ?? d;
double _clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
double _lum(double r, double g, double b) => 0.2126 * r + 0.7152 * g + 0.0722 * b;

/// Đường cong 1D có 1024 mức, dựng từ các điểm bằng nội suy đơn điệu (Fritsch–Carlson).
Float32List buildCurveLut(List<List<double>> pts) {
  final p = [...pts]..sort((a, b) => a[0].compareTo(b[0]));
  final n = p.length;
  final out = Float32List(1024);
  if (n < 2) {
    for (var i = 0; i < 1024; i++) {
      out[i] = i / 1023;
    }
    return out;
  }
  final d = List<double>.filled(n - 1, 0), m = List<double>.filled(n, 0);
  for (var i = 0; i < n - 1; i++) {
    final dx = math.max(1e-6, p[i + 1][0] - p[i][0]);
    d[i] = (p[i + 1][1] - p[i][1]) / dx;
  }
  m[0] = d[0];
  m[n - 1] = d[n - 2];
  for (var i = 1; i < n - 1; i++) {
    m[i] = (d[i - 1] * d[i] <= 0) ? 0 : (d[i - 1] + d[i]) / 2;
  }
  for (var i = 0; i < n - 1; i++) {
    if (d[i] == 0) {
      m[i] = 0;
      m[i + 1] = 0;
      continue;
    }
    final a = m[i] / d[i], b = m[i + 1] / d[i], s = a * a + b * b;
    if (s > 9) {
      final t = 3 / math.sqrt(s);
      m[i] = t * a * d[i];
      m[i + 1] = t * b * d[i];
    }
  }
  var seg = 0;
  for (var i = 0; i < 1024; i++) {
    final x = i / 1023;
    if (x <= p[0][0]) {
      out[i] = p[0][1];
      continue;
    }
    if (x >= p[n - 1][0]) {
      out[i] = p[n - 1][1];
      continue;
    }
    while (seg < n - 2 && x > p[seg + 1][0]) {
      seg++;
    }
    final x0 = p[seg][0], x1 = p[seg + 1][0], h = x1 - x0, t = (x - x0) / h;
    final t2 = t * t, t3 = t2 * t;
    out[i] = _clamp01((2 * t3 - 3 * t2 + 1) * p[seg][1] + (t3 - 2 * t2 + t) * h * m[seg] + (-2 * t3 + 3 * t2) * p[seg + 1][1] + (t3 - t2) * h * m[seg + 1]);
  }
  return out;
}

double _lookup(Float32List lut, double v) => lut[(_clamp01(v) * 1023 + .5).toInt()];

/// Chép tông màu từ ảnh mẫu: không cộng một lớp màu lên cả ảnh mà khớp theo từng vùng tông trong Lab.
/// - Độ sáng: khớp đường phân bố độ sáng (L) một nửa, giới hạn độ dốc để không gãy tông.
/// - Màu: ba vùng tối / trung / sáng mỗi vùng dời a, b về sắc của vùng tương ứng ở ảnh mẫu,
///   co giãn độ đậm màu theo mẫu (có giới hạn). Trắng và đen gần thuần được giữ sạch.
/// - Da: giảm dời màu ở vùng màu da (theo "Giữ tông da gốc").
/// Kết quả được nướng thành LUT 3D để mượt và nhanh.
class MatchTransfer {
  MatchTransfer(this.srcL, this.refL, this.bandShift, this.chroma);

  /// Phân vị độ sáng L (0, 5, …, 100%) của ảnh nguồn và ảnh mẫu.
  final List<double> srcL, refL;

  /// Dời [da, db] cho 3 vùng tông (tối, trung, sáng).
  final List<List<double>> bandShift;

  /// Hệ số độ đậm màu.
  final double chroma;

  final Map<int, CubeLut> _baked = {};

  Map<String, Object> toJson() => {'src': srcL, 'ref': refL, 'shift': bandShift, 'chroma': chroma};

  static MatchTransfer fromJson(Map m) {
    List<double> d(dynamic v) => [for (final x in v as List) (x as num).toDouble()];
    return MatchTransfer(d(m['src']), d(m['ref']), [for (final b in m['shift'] as List) d(b)], (m['chroma'] as num).toDouble());
  }

  static List<double> bandWeights(double l) {
    final sh = 1 - smooth01(18, 52, l), hi = smooth01(48, 85, l);
    return [sh, math.max(0, 1 - sh - hi), hi];
  }

  static (List<double>, List<List<double>>, List<double>) _stats(RgbaImage img) {
    final px = img.pixels;
    final n = img.width * img.height;
    final step = math.max(1, n ~/ 50000);
    final ls = <double>[];
    final wsum = [0.0, 0.0, 0.0], asum = [0.0, 0.0, 0.0], bsum = [0.0, 0.0, 0.0], csum = [0.0, 0.0, 0.0];
    for (var i = 0; i < n; i += step) {
      final o = i * 4;
      final lab = linToLab(toLinear(px[o] / 255), toLinear(px[o + 1] / 255), toLinear(px[o + 2] / 255));
      ls.add(lab[0]);
      final w = bandWeights(lab[0]);
      final c = math.sqrt(lab[1] * lab[1] + lab[2] * lab[2]);
      for (var k = 0; k < 3; k++) {
        wsum[k] += w[k];
        asum[k] += w[k] * lab[1];
        bsum[k] += w[k] * lab[2];
        csum[k] += w[k] * c;
      }
    }
    ls.sort();
    final q = [for (var k = 0; k <= 20; k++) ls[((ls.length - 1) * k / 20).round()]];
    final mean = [for (var k = 0; k < 3; k++) [asum[k] / math.max(wsum[k], 1e-6), bsum[k] / math.max(wsum[k], 1e-6)]];
    final chroma = [for (var k = 0; k < 3; k++) csum[k] / math.max(wsum[k], 1e-6)];
    return (q, mean, chroma);
  }

  factory MatchTransfer.from(RgbaImage source, RgbaImage reference) {
    final (sq, sm, sc) = _stats(source);
    final (rq, rm, rc) = _stats(reference);
    const lim = [5.0, 12.0, 12.0];
    final shift = [
      for (var k = 0; k < 3; k++)
        // Vùng tối chỉ được dời ít: đen ngả màu trông bẩn.
        [(rm[k][0] - sm[k][0]).clamp(-lim[k], lim[k]), (rm[k][1] - sm[k][1]).clamp(-lim[k], lim[k])]
    ];
    final cs = (rc[0] + rc[1] * 2 + rc[2]) / math.max(1e-3, sc[0] + sc[1] * 2 + sc[2]);
    return MatchTransfer(sq, rq, shift, cs.clamp(.7, 1.35));
  }

  /// Độ sáng mới cho L: nửa đường tới phân bố của ảnh mẫu, độ dốc trong [0.7, 1.4].
  double mapL(double l) {
    var i = 0;
    while (i < 19 && srcL[i + 1] < l) {
      i++;
    }
    final a = srcL[i], b = srcL[i + 1];
    final t = b - a < 1e-6 ? 0.0 : ((l - a) / (b - a)).clamp(0.0, 1.0);
    final target = refL[i] + (refL[i + 1] - refL[i]) * t;
    return l + (target - l) * .5;
  }

  /// LUT 3D cho mức "giữ tông da" [keepSkin] (0..1), nướng một lần rồi giữ lại.
  CubeLut lut(double keepSkin) => _baked.putIfAbsent((keepSkin * 20).round(), () {
        const n = 33;
        // Bảng độ sáng đã làm trơn và giới hạn độ dốc.
        final lmap = Float32List(101);
        var prev = 0.0;
        for (var k = 0; k <= 100; k++) {
          var v = mapL(k.toDouble());
          if (k > 0) v = v.clamp(prev + .7, prev + 1.4);
          lmap[k] = v;
          prev = v;
        }
        double mapped(double l) {
          final f = l.clamp(0.0, 100.0), i = f.floor().clamp(0, 99);
          return lmap[i] + (lmap[i + 1] - lmap[i]) * (f - i);
        }

        final data = Float32List(n * n * n * 3);
        var o = 0;
        for (var bi = 0; bi < n; bi++) {
          for (var gi = 0; gi < n; gi++) {
            for (var ri = 0; ri < n; ri++) {
              final lab = linToLab(toLinear(ri / (n - 1)), toLinear(gi / (n - 1)), toLinear(bi / (n - 1)));
              final l = lab[0], a = lab[1], b = lab[2];
              final w = bandWeights(l);
              final clean = smooth01(4, 30, l) * (1 - smooth01(90, 99, l));
              var da = 0.0, db = 0.0;
              for (var k = 0; k < 3; k++) {
                da += w[k] * bandShift[k][0];
                db += w[k] * bandShift[k][1];
              }
              final c = math.sqrt(a * a + b * b);
              final h = math.atan2(b, a) * 180 / math.pi;
              final skin = smooth01(5, 12, c) * (1 - smooth01(45, 60, c)) * smooth01(15, 30, h) * (1 - smooth01(65, 80, h)) * smooth01(20, 35, l) * (1 - smooth01(85, 95, l));
              final protect = 1 - skin * keepSkin;
              final na = a + (a * chroma - a + da * clean) * protect;
              final nb = b + (b * chroma - b + db * clean) * protect;
              final nl = mapped(l);
              final rgb = labToLin(nl, na, nb);
              data[o++] = toSrgb(rgb[0].clamp(0.0, 1.0));
              data[o++] = toSrgb(rgb[1].clamp(0.0, 1.0));
              data[o++] = toSrgb(rgb[2].clamp(0.0, 1.0));
            }
          }
        }
        return CubeLut(n, data, title: 'match');
      });
}


/// LUT 3D đọc từ file .cube.
class CubeLut {
  CubeLut(this.size, this.data, {this.title = ''});
  final int size;
  final Float32List data; // size^3 × 3, r thay đổi nhanh nhất
  final String title;

  /// Đọc từ byte của tệp: UTF-8 (có hoặc không BOM), UTF-16, hay bảng mã cũ đều được.
  static CubeLut parseBytes(Uint8List b) {
    if (b.length >= 2 && ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF))) {
      final le = b[0] == 0xFF;
      return parse(String.fromCharCodes([for (var i = 2; i + 1 < b.length; i += 2) le ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1]]));
    }
    if (b.length >= 2 && b[0] == 0x50 && b[1] == 0x4B) throw const FormatException('Đây là tệp nén .zip. Hãy giải nén rồi chọn tệp .cube bên trong.');
    // Số và từ khóa đều là ASCII nên không cần giải mã đúng phần ghi chú.
    return parse(String.fromCharCodes(b));
  }

  /// Hiểu LUT 3D, LUT 1D, và tệp có cả hai (DaVinci Resolve), kèm khoảng đầu vào riêng.
  static CubeLut parse(String text) {
    var n1 = 0, n3 = 0, title = '';
    var lo = [0.0, 0.0, 0.0], hi = [1.0, 1.0, 1.0];
    final v = <double>[];
    final gap = RegExp(r'[\s,;]+');
    for (final raw in text.split(RegExp(r'[\r\n]+'))) {
      var line = raw.trim();
      final hash = line.indexOf('#');
      if (hash >= 0 && !line.toUpperCase().contains('TITLE')) line = line.substring(0, hash).trim();
      if (line.isEmpty) continue;
      final c = line.codeUnitAt(0);
      if ((c >= 48 && c <= 57) || c == 45 || c == 46 || c == 43) {
        final p = line.split(gap);
        if (p.length < 3) continue;
        for (var k = 0; k < 3; k++) {
          final d = double.tryParse(p[k]);
          if (d == null) throw FormatException('Tệp .cube có dòng số bị hỏng: "$line".');
          v.add(d);
        }
        continue;
      }
      final p = line.split(gap);
      List<double> nums() => [for (final e in p.skip(1)) double.tryParse(e) ?? 0];
      final key = p[0].replaceAll(RegExp('[^A-Za-z0-9_]'), '').toUpperCase();
      if (key.endsWith('TITLE')) {
        title = line.substring(line.toUpperCase().indexOf('TITLE') + 5).trim().replaceAll('"', '');
      } else if (key.endsWith('LUT_3D_SIZE') && p.length > 1) {
        n3 = int.tryParse(p[1]) ?? 0;
      } else if (key.endsWith('LUT_1D_SIZE') && p.length > 1) {
        n1 = int.tryParse(p[1]) ?? 0;
      } else if (key == 'DOMAIN_MIN' && p.length > 3) {
        lo = nums();
      } else if (key == 'DOMAIN_MAX' && p.length > 3) {
        hi = nums();
      } else if (key.endsWith('INPUT_RANGE') && p.length > 2) {
        final r = nums();
        lo = [r[0], r[0], r[0]];
        hi = [r[1], r[1], r[1]];
      }
    }
    // Vài app quên ghi kích thước: suy ra từ số dòng.
    final rows = v.length ~/ 3;
    if (n3 == 0 && n1 == 0) {
      final c = math.pow(rows, 1 / 3).round();
      if (c >= 2 && c * c * c == rows) n3 = c;
    }
    final cells = n3 * n3 * n3;
    if (n3 > 129 || (n3 < 2 && n1 < 2) || rows < n1 + cells) {
      throw FormatException(rows == 0 ? 'Tệp này không phải LUT .cube.' : 'Tệp .cube bị thiếu dữ liệu ($rows dòng).');
    }
    final wide = [for (var k = 0; k < 3; k++) (hi[k] - lo[k]).abs() < 1e-9 ? 1.0 : hi[k] - lo[k]];
    final plain = n1 == 0 && lo.every((e) => e == 0) && hi.every((e) => e == 1);
    if (plain) return CubeLut(n3, Float32List.fromList(v.sublist(0, cells * 3)), title: title);

    // Nướng khoảng đầu vào và phần 1D vào một lưới 3D chuẩn.
    double one(int k, double x) {
      final t = ((x - lo[k]) / wide[k]).clamp(0.0, 1.0) * (n1 - 1);
      final i = math.min(t.floor(), n1 - 2);
      final a = v[i * 3 + k];
      return a + (v[(i + 1) * 3 + k] - a) * (t - i);
    }

    final cube = n3 < 2 ? null : CubeLut(n3, Float32List.fromList(v.sublist(n1 * 3, (n1 + cells) * 3)));
    final n = math.max(n3, 33), out = Float32List(n * n * n * 3), c = Float64List(3);
    var o = 0;
    for (var b = 0; b < n; b++) {
      for (var g = 0; g < n; g++) {
        for (var r = 0; r < n; r++) {
          final x = [r / (n - 1), g / (n - 1), b / (n - 1)];
          for (var k = 0; k < 3; k++) {
            c[k] = n1 >= 2 ? one(k, x[k]) : (x[k] - lo[k]) / wide[k];
          }
          cube?.mixInto(c, 1);
          for (var k = 0; k < 3; k++) {
            out[o++] = c[k];
          }
        }
      }
    }
    return CubeLut(n, out, title: title);
  }

  /// Bảng mới đậm nhạt theo [amount] (0..1), không quá [most] nút mỗi cạnh.
  CubeLut fade(double amount, {int most = 33}) {
    if (amount >= 1 && size <= most) return this;
    final n = math.min(size, most), out = Float32List(n * n * n * 3), c = Float64List(3);
    var o = 0;
    for (var b = 0; b < n; b++) {
      for (var g = 0; g < n; g++) {
        for (var r = 0; r < n; r++) {
          c
            ..[0] = r / (n - 1)
            ..[1] = g / (n - 1)
            ..[2] = b / (n - 1);
          mixInto(c, amount);
          out[o++] = c[0];
          out[o++] = c[1];
          out[o++] = c[2];
        }
      }
    }
    return CubeLut(n, out, title: title);
  }

  /// Viết thành tệp .cube.
  String toText() {
    final b = StringBuffer('LUT_3D_SIZE $size\n');
    for (var i = 0; i < data.length; i += 3) {
      b.writeln('${data[i].toStringAsFixed(5)} ${data[i + 1].toStringAsFixed(5)} ${data[i + 2].toStringAsFixed(5)}');
    }
    return b.toString();
  }

  /// Gói gọn 16 bit mỗi màu, để cất theo dự án.
  Uint8List pack() {
    final n = Uint16List(data.length + 1)..[0] = size;
    for (var i = 0; i < data.length; i++) {
      n[i + 1] = (data[i].clamp(0.0, 1.0) * 65535).round();
    }
    return n.buffer.asUint8List();
  }

  static CubeLut? unpack(Uint8List b, {String title = ''}) {
    if (b.length < 2 || b.length.isOdd) return null;
    final n = Uint8List.fromList(b).buffer.asUint16List(), k = n[0];
    if (k < 2 || k > 129 || n.length != k * k * k * 3 + 1) return null;
    return CubeLut(k, Float32List.fromList([for (var i = 1; i < n.length; i++) n[i] / 65535]), title: title);
  }

  /// Cùng một bảng màu, dù là hai bản đọc từ hai tệp.
  bool sameAs(CubeLut o) {
    if (identical(this, o)) return true;
    if (size != o.size) return false;
    for (var i = 0; i < data.length; i += 37) {
      if ((data[i].clamp(0.0, 1.0) - o.data[i].clamp(0.0, 1.0)).abs() > 1e-4) return false;
    }
    return true;
  }

  List<double> apply(double r, double g, double b) {
    final c = Float64List(3)
      ..[0] = r
      ..[1] = g
      ..[2] = b;
    mixInto(c, 1);
    return [c[0], c[1], c[2]];
  }

  /// Trộn màu của LUT vào [c] theo [amt] (0..1), nội suy ba chiều.
  void mixInto(Float64List c, double amt) {
    final n = size - 1, d = data;
    final fr = _clamp01(c[0]) * n, fg = _clamp01(c[1]) * n, fb = _clamp01(c[2]) * n;
    final r0 = fr.toInt(), g0 = fg.toInt(), b0 = fb.toInt();
    final dr = fr - r0, dg = fg - g0, db = fb - b0;
    final sr = r0 < n ? 3 : 0, sg = g0 < n ? size * 3 : 0, sb = b0 < n ? size * size * 3 : 0;
    final i = ((b0 * size + g0) * size + r0) * 3;
    for (var k = 0; k < 3; k++) {
      final j = i + k;
      final v000 = d[j], v010 = d[j + sg], v001 = d[j + sb], v011 = d[j + sg + sb];
      final c00 = v000 + (d[j + sr] - v000) * dr;
      final c10 = v010 + (d[j + sg + sr] - v010) * dr;
      final c01 = v001 + (d[j + sb + sr] - v001) * dr;
      final c11 = v011 + (d[j + sg + sb + sr] - v011) * dr;
      final e0 = c00 + (c10 - c00) * dg, e1 = c01 + (c11 - c01) * dg;
      c[k] += (e0 + (e1 - e0) * db - c[k]) * amt;
    }
  }
}

double _hue2(double p, double q, double t) {
  if (t < 0) t += 1;
  if (t > 1) t -= 1;
  if (t < 1 / 6) return p + (q - p) * 6 * t;
  if (t < 1 / 2) return q;
  if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
  return p;
}

/// Màu trung tâm của 8 dải trong Trộn màu (độ).
const mixerCenters = [0.0, 30.0, 60.0, 120.0, 180.0, 225.0, 270.0, 315.0];

List<double> _hslToRgb(double h, double s, double l) {
  if (s <= 0) return [l, l, l];
  final q = l < .5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q, hh = (h % 360) / 360;
  return [_hue2(p, q, hh + 1 / 3), _hue2(p, q, hh), _hue2(p, q, hh - 1 / 3)];
}

/// Bộ xử lý màu toàn ảnh. Các bước AI theo vùng (da, trang điểm, nắn dáng, xóa vật,
/// giảm nhiễu) do lõi C++ + ONNX đảm nhận; xem native/README.md.
class ColorPipeline {
  ColorPipeline(this.p, this.x) {
    final temp = _p(p, 'norm.temp');
    final tint = _p(p, 'norm.tint') / 100;
    // Cân trắng và phơi sáng trên ánh sáng tuyến tính (như máy ảnh / Lightroom), giữ nguyên độ sáng.
    final t = (temp / 4000).clamp(-.6, .6);
    final gr = math.pow(1 + t, 2.2).toDouble(), gb = math.pow(1 - t, 2.2).toDouble();
    final gg = math.pow((1 - tint * .25).clamp(.3, 1.7), 2.2).toDouble();
    final y = .2126 * gr + .7152 * gg + .0722 * gb;
    wbR = gr / y;
    wbG = gg / y;
    wbB = gb / y;
    gain = math.pow(2, _p(p, 'norm.exposure') + _p(p, 'basic.exposure')).toDouble();
    linearStage = (wbR - 1).abs() > 1e-6 || (wbG - 1).abs() > 1e-6 || (wbB - 1).abs() > 1e-6 || gain != 1;
    tone = _buildTone();
    curveRgb = buildCurveLut(x.curveRgb);
    curveR = x.curveR == null ? null : buildCurveLut(x.curveR!);
    curveG = x.curveG == null ? null : buildCurveLut(x.curveG!);
    curveB = x.curveB == null ? null : buildCurveLut(x.curveB!);
    vibrance = (_p(p, 'norm.vibrance') + _p(p, 'basic.vibrance')) / 100;
    saturation = (_p(p, 'basic.saturation') + _p(p, 'match.saturation')) / 100;
    matchAmt = _p(p, 'match.strength') / 100;
    keepSkin = _p(p, 'match.keepSkin', 50) / 100;
    matchLut = x.match != null && matchAmt > 0 ? x.match!.lut(keepSkin) : null;
    mixActive = x.mixer.any((m) => m.any((v) => v != 0));
    gradeActive = x.grading.any((g) => g[1] != 0);
    vignette = (_p(p, 'effects.vignette') + _p(p, 'lens.vignette')) / 100;
    midpoint = _p(p, 'effects.midpoint', 50) / 100;
    grain = _p(p, 'effects.grain') / 100;
    grainCell = 1 + (_p(p, 'effects.grainSize', 25) / 100 * 4).round();
    gradeBlend = _p(p, 'grading.blend', 50) / 100;
    gradeBalance = _p(p, 'grading.balance') / 100;
    shadowTint = _p(p, 'calib.shadowTint') / 100;
    calib = _calibMatrix();
    lEv = _p(p, 'local.exposure') / 100 * 2;
    lContrast = _p(p, 'local.contrast') / 100;
    lTemp = _p(p, 'local.temp') / 100;
    lSat = _p(p, 'local.saturation') / 100;
    localOn = lEv != 0 || lContrast != 0 || lTemp != 0 || lSat != 0;
    localRadial = _p(p, 'local.shape') >= 1;
    localInvert = _p(p, 'local.invert') >= 1;
    lCx = _p(p, 'local.cx', 50) / 100;
    lCy = _p(p, 'local.cy', localRadial ? 50 : 40) / 100;
    lSize = _p(p, 'local.size', 40) / 100;
    lAngle = _p(p, 'local.angle') * math.pi / 180;
    lSoft = _p(p, 'local.soft', 50) / 100;
  }

  late final int grainCell;

  // Chỉnh theo vùng (local.*): một vùng chuyển dần thẳng hoặc tròn.
  late final bool localOn, localRadial, localInvert;
  late final double lCx, lCy, lSize, lAngle, lSoft, lEv, lContrast, lTemp, lSat;

  /// Tỉ lệ rộng/cao của ảnh đang vẽ (để vùng tròn không bị méo).
  double aspect = 1;
  late final double gradeBlend, gradeBalance, shadowTint;

  /// Ma trận 3×3 của "Màu gốc": mỗi màu chính đổi sắc (xoay về màu kế bên) và độ bão hòa.
  late final List<double>? calib;

  List<double>? _calibMatrix() {
    double v(String k) => _p(p, 'calib.$k') / 100;
    final hue = [v('redHue'), v('greenHue'), v('blueHue')], sat = [v('redSat'), v('greenSat'), v('blueSat')];
    if (hue.every((e) => e == 0) && sat.every((e) => e == 0)) return null;
    // Cột k = ảnh của màu chính k.
    final m = List<double>.filled(9, 0);
    for (var k = 0; k < 3; k++) {
      final col = [0.0, 0.0, 0.0];
      col[k] = 1;
      // Đỏ: + về vàng (thêm lục), − về hồng (thêm lam). Lục: + về lam, − về vàng. Lam: + về tím (thêm đỏ), − về lục.
      final next = (k + 1) % 3, prev = (k + 2) % 3;
      final h = hue[k] * .35;
      if (h > 0) col[next] += h;
      if (h < 0) col[prev] += -h;
      // Bão hòa: kéo cột ra xa / lại gần màu xám cùng độ sáng.
      final mean = (col[0] + col[1] + col[2]) / 3;
      for (var c = 0; c < 3; c++) {
        col[c] = mean + (col[c] - mean) * (1 + sat[k] * .45);
      }
      for (var c = 0; c < 3; c++) {
        m[c * 3 + k] = col[c];
      }
    }
    // Giữ trắng là trắng: chuẩn hóa từng hàng.
    for (var r = 0; r < 3; r++) {
      final sum = m[r * 3] + m[r * 3 + 1] + m[r * 3 + 2];
      for (var c = 0; c < 3; c++) {
        m[r * 3 + c] /= sum;
      }
    }
    return m;
  }

  final ParamMap p;
  final Extras x;
  late final bool linearStage;
  late final CubeLut? matchLut;
  late final double wbR, wbG, wbB, gain, vibrance, saturation, matchAmt, keepSkin, vignette, midpoint, grain;
  late final Float32List tone, curveRgb;
  late final Float32List? curveR, curveG, curveB;
  late final bool mixActive, gradeActive;

  Float32List _buildTone() {
    double v(String k) => (_p(p, 'norm.$k') + _p(p, 'basic.$k')) / 100;
    final contrast = v('contrast'), hi = v('highlights'), sh = v('shadows'), wh = v('whites'), bl = v('blacks');
    final out = Float32List(1024);
    for (var i = 0; i < 1024; i++) {
      var t = i / 1023;
      t = t + bl * .08 * math.pow(1 - t, 3) + wh * .08 * math.pow(t, 3);
      t = t + sh * .35 * t * math.pow(1 - t, 2) * 2 + hi * .35 * (1 - t) * t * t * 2;
      final c = 1 + contrast * .6;
      t = .5 + (t - .5) * c;
      out[i] = _clamp01(t);
    }
    return out;
  }

  // Bảng tính sẵn để vòng lặp từng điểm ảnh không phải gọi pow / cấp phát bộ nhớ.
  /// Bước cân trắng + phơi sáng cho 256 mức của ảnh 8-bit (r, g, b).
  late final Float32List _lin8 = _buildLin8();
  Float32List _buildLin8() {
    final t = Float32List(768);
    for (var i = 0; i < 256; i++) {
      final v = i / 255;
      t[i] = linearStage ? toSrgb(toLinear(v) * wbR * gain) : v;
      t[256 + i] = linearStage ? toSrgb(toLinear(v) * wbG * gain) : v;
      t[512 + i] = linearStage ? toSrgb(toLinear(v) * wbB * gain) : v;
    }
    return t;
  }

  /// Vùng cháy sáng (cả ba kênh gần tràn) không còn màu của ánh sáng: cân trắng ở đó sẽ nhuộm màu ngược,
  /// nên trả dần về trung tính. [m] = kênh nhỏ nhất của điểm gốc, 0..1.
  late final bool _wbOn = (wbR - 1).abs() > .004 || (wbG - 1).abs() > .004 || (wbB - 1).abs() > .004;
  static double _burnt(double m) => m <= .9 ? 0 : (m >= .985 ? 1 : _smooth(.9, .985, m));

  void _whiteBalance(Float64List c, double r, double g, double b) {
    c[0] = toSrgb(toLinear(r) * wbR * gain);
    c[1] = toSrgb(toLinear(g) * wbG * gain);
    c[2] = toSrgb(toLinear(b) * wbB * gain);
    if (_wbOn) _keepWhite(c, r, g, b);
  }

  void _keepWhite(Float64List c, double r, double g, double b) {
    final k = _burnt(math.min(r, math.min(g, b)));
    if (k <= 0) return;
    c[0] += (toSrgb(toLinear(r) * gain) - c[0]) * k;
    c[1] += (toSrgb(toLinear(g) * gain) - c[1]) * k;
    c[2] += (toSrgb(toLinear(b) * gain) - c[2]) * k;
  }

  /// Trộn màu theo góc sắc (bước 1/4 độ): dời sắc, bão hòa, độ sáng.
  late final Float32List _mixT = _buildMix();
  Float32List _buildMix() {
    final t = Float32List(1441 * 3);
    for (var i = 0; i <= 1440; i++) {
      for (var k = 0; k < 8; k++) {
        var dist = (i / 4 - mixerCenters[k]).abs();
        if (dist > 180) dist = 360 - dist;
        final w = math.max(0.0, 1 - dist / 40);
        t[i * 3] += x.mixer[k][0] * .3 * w;
        t[i * 3 + 1] += x.mixer[k][1] / 100 * w;
        t[i * 3 + 2] += x.mixer[k][2] / 100 * w;
      }
    }
    return t;
  }

  /// Lượng cộng r, g, b của "Màu theo vùng" theo độ sáng (2048 mức).
  late final Float32List _gradeT = _buildGrade();
  Float32List _buildGrade() {
    final t = Float32List(2048 * 3);
    final e = 3.0 - gradeBlend * 2;
    final cs = [for (var z = 0; z < 3; z++) _hslToRgb(x.grading[z][0], 1, .5)];
    for (var i = 0; i < 2048; i++) {
      final l = i / 2047;
      final ws = [math.pow(1 - l, e).toDouble(), math.pow(1 - (2 * l - 1).abs(), e - .9).toDouble(), math.pow(l, e).toDouble()];
      for (var z = 0; z < 3; z++) {
        final amt = x.grading[z][1] / 100 * .25 * ws[z];
        for (var c = 0; c < 3; c++) {
          t[i * 3 + c] += (cs[z][c] - .5) * amt;
        }
      }
    }
    return t;
  }

  late final double _lutAmt = _p(p, 'preset.amount', 100) / 100;

  /// Xử lý một điểm màu 0..1 (dùng khi nướng LUT). [spatial] = có tối góc, hạt, vùng.
  List<double> apply(double r, double g, double b, {double u = .5, double v = .5, int seed = 0, bool spatial = true}) {
    final c = Float64List(3);
    if (linearStage) {
      _whiteBalance(c, r, g, b);
    } else {
      c[0] = r;
      c[1] = g;
      c[2] = b;
    }
    _color(c, u, v, seed, spatial);
    return [c[0], c[1], c[2]];
  }

  /// Mọi bước sau cân trắng / phơi sáng, đọc và ghi vào [c]. Không cấp phát bộ nhớ.
  void _color(Float64List c, double u, double v, int seed, bool spatial) {
    var r = c[0], g = c[1], b = c[2];

    // Màu gốc (hiệu chỉnh máy ảnh).
    final cm = calib;
    if (cm != null) {
      final r0 = r, g0 = g, b0 = b;
      r = cm[0] * r0 + cm[1] * g0 + cm[2] * b0;
      g = cm[3] * r0 + cm[4] * g0 + cm[5] * b0;
      b = cm[6] * r0 + cm[7] * g0 + cm[8] * b0;
    }
    if (shadowTint != 0) {
      final l = _clamp01(_lum(r, g, b));
      final k = shadowTint * .08 * (1 - l) * (1 - l);
      g += k;
      r -= k * .5;
      b -= k * .5;
    }

    // Match màu (LUT theo vùng tông, xem MatchTransfer).
    final ml = matchLut;
    if (ml != null) {
      c[0] = r;
      c[1] = g;
      c[2] = b;
      ml.mixInto(c, matchAmt);
      r = c[0];
      g = c[1];
      b = c[2];
    }

    r = _lookup(tone, r);
    g = _lookup(tone, g);
    b = _lookup(tone, b);

    // Trộn màu (r, g, b ở đây đã trong 0..1).
    if (mixActive) {
      final mx = r > g ? (r > b ? r : b) : (g > b ? g : b), mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
      if (mx > mn) {
        final d = mx - mn, l0 = (mx + mn) / 2;
        final s0 = l0 > .5 ? d / (2 - mx - mn) : d / (mx + mn);
        double h;
        if (mx == r) {
          h = (g - b) / d + (g < b ? 6 : 0);
        } else if (mx == g) {
          h = (b - r) / d + 2;
        } else {
          h = (r - g) / d + 4;
        }
        final i = (h * 240 + .5).toInt() * 3; // 60 độ × 4 bước
        final s = _clamp01(s0 * (1 + _mixT[i + 1]));
        final l = _clamp01(l0 + _mixT[i + 2] * .2 * s0);
        final q = l < .5 ? l * (1 + s) : l + s - l * s, pp = 2 * l - q;
        var hh = h / 6 + _mixT[i] / 360;
        hh -= hh.floorToDouble();
        r = _hue2(pp, q, hh + 1 / 3);
        g = _hue2(pp, q, hh);
        b = _hue2(pp, q, hh - 1 / 3);
      }
    }

    // Vibrance + bão hòa.
    if (vibrance != 0 || saturation != 0) {
      final l = _lum(r, g, b);
      final mx = r > g ? (r > b ? r : b) : (g > b ? g : b), mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
      final k = 1 + saturation + vibrance * _clamp01(1 - (mx - mn));
      r = l + (r - l) * k;
      g = l + (g - l) * k;
      b = l + (b - l) * k;
    }

    // Màu theo vùng: Cân bằng dời điểm chia tối/sáng.
    if (gradeActive) {
      final i = (_clamp01(_lum(r, g, b) - gradeBalance * .3) * 2047 + .5).toInt() * 3;
      r += _gradeT[i];
      g += _gradeT[i + 1];
      b += _gradeT[i + 2];
    }

    // Chỉnh theo vùng.
    if (localOn && spatial) {
      final m = localMask(u, v);
      if (m > 0) {
        final gl = math.pow(2, lEv * m).toDouble();
        r = r * gl + lTemp * m * .08;
        g *= gl;
        b = b * gl - lTemp * m * .08;
        if (lContrast != 0) {
          final k = 1 + lContrast * m * .6;
          r = (r - .5) * k + .5;
          g = (g - .5) * k + .5;
          b = (b - .5) * k + .5;
        }
        if (lSat != 0) {
          final l = _lum(r, g, b), k = 1 + lSat * m;
          r = l + (r - l) * k;
          g = l + (g - l) * k;
          b = l + (b - l) * k;
        }
      }
    }

    // Đường cong.
    r = _lookup(curveRgb, r);
    g = _lookup(curveRgb, g);
    b = _lookup(curveRgb, b);
    final cr = curveR, cg = curveG, cb = curveB;
    if (cr != null) r = _lookup(cr, r);
    if (cg != null) g = _lookup(cg, g);
    if (cb != null) b = _lookup(cb, b);

    c[0] = r;
    c[1] = g;
    c[2] = b;
    // LUT (bộ lọc, preset .cube).
    final lut = x.lut;
    if (lut != null) lut.mixInto(c, _lutAmt);

    if (spatial) {
      if (vignette != 0) {
        final du = u - .5, dv = v - .5;
        final d = math.sqrt(du * du + dv * dv) / .7071;
        final f = math.max(0.0, (d - midpoint * .6) / (1 - midpoint * .6));
        final k = 1 + vignette * f * f;
        c[0] *= k;
        c[1] *= k;
        c[2] *= k;
      }
      if (grain > 0) {
        var h = (seed * 2654435761) & 0xffffffff;
        h ^= h >> 15;
        final n = ((h & 0xffff) / 0xffff - .5) * grain * .12;
        c[0] += n;
        c[1] += n;
        c[2] += n;
      }
    }
    c[0] = _clamp01(c[0]);
    c[1] = _clamp01(c[1]);
    c[2] = _clamp01(c[2]);
  }

  /// Ảnh sau bước cân trắng / phơi sáng / màu gốc (đầu vào của Match màu).
  RgbaImage preMatch(RgbaImage src) {
    final out = Uint8List(src.pixels.length);
    final px = src.pixels, c = Float64List(3);
    for (var i = 0; i < px.length; i += 4) {
      var r = px[i] / 255, g = px[i + 1] / 255, b = px[i + 2] / 255;
      if (linearStage) {
        _whiteBalance(c, r, g, b);
        r = c[0];
        g = c[1];
        b = c[2];
      }
      out[i] = (_clamp01(r) * 255).round();
      out[i + 1] = (_clamp01(g) * 255).round();
      out[i + 2] = (_clamp01(b) * 255).round();
      out[i + 3] = 255;
    }
    return RgbaImage(src.width, src.height, out);
  }

  /// Độ phủ 0..1 của vùng chỉnh tại (u, v).
  double localMask(double u, double v) {
    double m;
    if (localRadial) {
      final dx = (u - lCx) * aspect, dy = v - lCy;
      final rad = math.max(.02, lSize * .7);
      final d = math.sqrt(dx * dx + dy * dy) / rad;
      final f = math.max(.02, lSoft);
      m = 1 - _smooth(1 - f, 1, d);
    } else {
      // Đường chia qua (cx, cy), nghiêng [lAngle]; vùng chỉnh ở phía trên đường.
      final t = (lCy - v) * math.cos(lAngle) + (u - lCx) * math.sin(lAngle) * aspect;
      final width = .02 + lSoft * .6;
      m = _smooth(-width / 2, width / 2, t);
    }
    return localInvert ? 1 - m : m;
  }

  static double _smooth(double a, double b, double x) {
    final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  RgbaImage render(RgbaImage src) {
    final out = Uint8List(src.pixels.length);
    renderRows(src.pixels, out, src.width, src.height, 0, src.height);
    return RgbaImage(src.width, src.height, out);
  }

  /// Xử lý các hàng [y0]..[y1) của ảnh [w]×[h]. [src] và [dst] có thể là cùng một vùng nhớ.
  void renderRows(Uint8List src, Uint8List dst, int w, int h, int y0, int y1) {
    aspect = w / math.max(1, h);
    final c = Float64List(3);
    final lin = _lin8;
    final iu = 1 / math.max(1, w - 1), iv = 1 / math.max(1, h - 1);
    // Cỡ hạt tính theo ảnh xem trước 1600 px, để bản lưu có hạt to bằng lúc xem.
    final cell = 1 / (grainCell * math.max(w, h) / 1600);
    // Điểm liền kề cùng màu (trời, tường, nền) dùng lại kết quả khi không có bước theo vị trí.
    final positional = vignette != 0 || grain > 0 || localOn;
    var last = -1, o = y0 * w * 4;
    var pr = 0, pg = 0, pb = 0;
    for (var yy = y0; yy < y1; yy++) {
      final v = yy * iv;
      final sy = grain > 0 ? (yy * cell).toInt() * 40503 : 0;
      for (var xx = 0; xx < w; xx++, o += 4) {
        final r = src[o], g = src[o + 1], b = src[o + 2];
        final key = (r << 16) | (g << 8) | b;
        if (positional || key != last) {
          c[0] = lin[r];
          c[1] = lin[256 + g];
          c[2] = lin[512 + b];
          if (_wbOn && r > 229 && g > 229 && b > 229) _keepWhite(c, r / 255, g / 255, b / 255);
          _color(c, xx * iu, v, grain > 0 ? sy + (xx * cell).toInt() : 0, true);
          pr = (c[0] * 255 + .5).toInt();
          pg = (c[1] * 255 + .5).toInt();
          pb = (c[2] * 255 + .5).toInt();
          last = key;
        }
        final a = src[o + 3];
        dst[o] = pr;
        dst[o + 1] = pg;
        dst[o + 2] = pb;
        dst[o + 3] = a;
      }
    }
  }

  /// Xuất look hiện tại thành LUT .cube (chỉ phần màu toàn ảnh).
  /// Gộp mọi chỉnh màu thành một LUT (không gồm tối góc, hạt, vùng).
  CubeLut toLut({int size = 33, String title = ''}) {
    final data = Float32List(size * size * size * 3);
    var o = 0;
    for (var bi = 0; bi < size; bi++) {
      for (var gi = 0; gi < size; gi++) {
        for (var ri = 0; ri < size; ri++) {
          final c = apply(ri / (size - 1), gi / (size - 1), bi / (size - 1), spatial: false);
          data.setRange(o, o += 3, c);
        }
      }
    }
    return CubeLut(size, data, title: title);
  }

  String toCube({int size = 33, String title = 'SERENE look'}) {
    final b = StringBuffer()
      ..writeln('TITLE "$title"')
      ..writeln('LUT_3D_SIZE $size');
    for (var bi = 0; bi < size; bi++) {
      for (var gi = 0; gi < size; gi++) {
        for (var ri = 0; ri < size; ri++) {
          final c = apply(ri / (size - 1), gi / (size - 1), bi / (size - 1), spatial: false);
          b.writeln('${c[0].toStringAsFixed(6)} ${c[1].toStringAsFixed(6)} ${c[2].toStringAsFixed(6)}');
        }
      }
    }
    return b.toString();
  }
}
