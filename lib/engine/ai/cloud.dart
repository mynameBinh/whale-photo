import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../image_io.dart';
import '../pipeline.dart';
import 'inpaint.dart';
import 'raster.dart';
import 'select.dart' show components;

/// Việc trên mạng không xong; [message] nói được với người dùng.
class CloudError implements Exception {
  CloudError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Phần ảnh gửi đi: khung quanh vùng chọn, thu về cỡ mô hình nhận (cạnh dài dưới 512).
class CloudCrop {
  CloudCrop._(this.x, this.y, this.w, this.h, this.sw, this.sh);
  final int x, y, w, h, sw, sh;

  /// Cỡ ảnh nhận về: gấp đôi cỡ gửi đi cho nét hơn.
  int get outW => sw * 2;
  int get outH => sh * 2;

  static const _edge = 496;

  /// Khung ôm vùng chọn, chừa nền xung quanh cho mô hình nhìn; null khi chưa chọn gì.
  static CloudCrop? around(Float32List mask, int w, int h) {
    var x0 = w, y0 = h, x1 = -1, y1 = -1;
    for (var y = 0, i = 0; y < h; y++) {
      for (var x = 0; x < w; x++, i++) {
        if (mask[i] <= .5) continue;
        x0 = math.min(x0, x);
        x1 = math.max(x1, x);
        y0 = math.min(y0, y);
        y1 = math.max(y1, y);
      }
    }
    if (x1 < 0) return null;
    final bw = x1 - x0 + 1, bh = y1 - y0 + 1;
    final want = math.max(192.0, math.max(bw, bh) * 1.6);
    final cw = math.min(w.toDouble(), want), ch = math.min(h.toDouble(), want);
    final k = _edge / math.max(cw, ch);
    // Mô hình cần cạnh chia hết cho 16 và ảnh ra ít nhất 256.
    int step(double v) => ((v / 16).round() * 16).clamp(128, _edge);
    final iw = cw.round(), ih = ch.round();
    return CloudCrop._(((x0 + x1 + 1 - iw) / 2).round().clamp(0, w - iw), ((y0 + y1 + 1 - ih) / 2).round().clamp(0, h - ih), iw, ih, step(cw * k), step(ch * k));
  }

  /// Cắt [src] theo khung này. [tint]: đánh dấu đỏ vùng chọn để chỉ chỗ cho mô hình.
  /// [ring]: chỉ kẻ viền, để màu đỏ không ám vào những thứ cần giữ trong vùng (tán cây trước bầu trời).
  Uint8List jpeg(RgbaImage src, {Float32List? tint, bool ring = false}) {
    Float32List? red;
    if (tint != null) {
      red = Float32List(w * h);
      for (var yy = 0; yy < h; yy++) {
        for (var xx = 0; xx < w; xx++) {
          red[yy * w + xx] = tint[(y + yy) * src.width + x + xx].clamp(0.0, 1.0);
        }
      }
      if (ring) {
        final near = gaussBlur(red, w, h, math.max(w, h) * .006 + 1);
        for (var i = 0; i < red.length; i++) {
          red[i] = near[i] > .15 && near[i] < .85 ? 1 : 0;
        }
      } else {
        for (var i = 0; i < red.length; i++) {
          red[i] *= .55;
        }
      }
    }
    final cut = img.Image(width: w, height: h);
    for (var yy = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++) {
        final i = (y + yy) * src.width + x + xx, o = i * 4, a = red == null ? 0.0 : red[yy * w + xx];
        int mix(int v, int to) => (v + (to - v) * a).round();
        cut.setPixelRgb(xx, yy, mix(src.pixels[o], 255), mix(src.pixels[o + 1], 0), mix(src.pixels[o + 2], 0));
      }
    }
    return img.encodeJpg(img.copyResize(cut, width: sw, height: sh, interpolation: w > sw ? img.Interpolation.average : img.Interpolation.cubic), quality: 94);
  }

  /// Tìm đúng những chỗ mô hình đã đổi theo yêu cầu, để phần còn lại của vùng chọn giữ nguyên ảnh gốc.
  /// Vật mới lấn ra ngoài một chút thì lấy trọn, không cắt cụt theo khung; vật nằm phần lớn ngoài vùng chọn thì bỏ qua hẳn.
  /// Null khi không thấy chỗ nào khác rõ (chỉnh rất nhẹ): khi đó dán cả vùng chọn.
  Float32List? changed(RgbaImage src, Float32List sel, RgbaImage got) {
    final k = math.min(1.0, 256 / math.max(w, h)), gw = math.max(8, (w * k).round()), gh = math.max(8, (h * k).round()), n = gw * gh;
    // Thu nhỏ bằng trung bình từng ô.
    List<Float32List> small(int sw, int sh, double Function(int c, int px, int py) at) {
      final out = [Float32List(n), Float32List(n), Float32List(n)];
      for (var y = 0; y < gh; y++) {
        final y0 = y * sh ~/ gh, y1 = math.max(y0 + 1, (y + 1) * sh ~/ gh);
        for (var x = 0; x < gw; x++) {
          final x0 = x * sw ~/ gw, x1 = math.max(x0 + 1, (x + 1) * sw ~/ gw);
          for (var c = 0; c < 3; c++) {
            var s = 0.0;
            for (var v = y0; v < y1; v++) {
              for (var u = x0; u < x1; u++) {
                s += at(c, u, v);
              }
            }
            out[c][y * gw + x] = s / ((y1 - y0) * (x1 - x0));
          }
        }
      }
      return [for (final p in out) gaussBlur(p, gw, gh, 1.5)];
    }

    final a = small(w, h, (c, u, v) => src.pixels[((y + v) * src.width + x + u) * 4 + c].toDouble());
    final b = small(got.width, got.height, (c, u, v) => got.pixels[(v * got.width + u) * 4 + c].toDouble());
    final inside = Uint8List(n);
    var area = 0;
    for (var yy = 0; yy < gh; yy++) {
      for (var xx = 0; xx < gw; xx++) {
        if (sel[((yy + .5) * h / gh).floor() * w + ((xx + .5) * w / gw).floor()] > .5) {
          inside[yy * gw + xx] = 1;
          area++;
        }
      }
    }
    if (area == 0) return null;
    // Cả khung lệch màu đều nhau thì không tính là thay đổi.
    double mid(List<double> v) => v.isEmpty ? 0 : (v..sort())[v.length ~/ 2];
    for (var c = 0; c < 3; c++) {
      final off = mid([for (var i = 0; i < n; i++) if (inside[i] == 0) a[c][i] - b[c][i]]).clamp(-24.0, 24.0);
      for (var i = 0; i < n; i++) {
        b[c][i] += off;
      }
    }
    // Độ khác biệt, bỏ qua xê dịch một hai điểm ảnh: so với chỗ giống nhất ngay cạnh.
    final d = Float32List(n);
    for (var yy = 0; yy < gh; yy++) {
      for (var xx = 0; xx < gw; xx++) {
        final i = yy * gw + xx;
        final ar = a[0][i], ag = a[1][i], ab = a[2][i], am = (ar + ag + ab) / 3;
        var best = 1e9;
        for (var dy = -2; dy <= 2; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            final j = (yy + dy).clamp(0, gh - 1) * gw + (xx + dx).clamp(0, gw - 1);
            final br = b[0][j], bg = b[1][j], bb = b[2][j], m = (br + bg + bb) / 3 - am;
            final light = (br - ar).abs() * .3 + (bg - ag).abs() * .59 + (bb - ab).abs() * .11;
            final hue = math.max((br - ar - m).abs(), math.max((bg - ag - m).abs(), (bb - ab - m).abs()));
            best = math.min(best, light * .7 + hue);
          }
        }
        d[i] = best;
      }
    }
    // Ngưỡng theo mức xê dịch tự nhiên của chính ảnh này.
    final calm = mid([for (var i = 0; i < n; i++) if (inside[i] == 0) d[i]]);
    final low = (calm * 1.9).clamp(13.0, 30.0), high = (calm * 3.2).clamp(24.0, 52.0);
    final on = Float32List(n);
    for (var i = 0; i < n; i++) {
      on[i] = d[i] > low ? 1 : 0;
    }
    // Số thứ tự mảnh của từng ô, -1 là không thuộc mảnh nào.
    (Int32List, int) parts(bool Function(int i) test) {
      final (l, sizes) = components(gw, gh, test);
      return (Int32List.fromList([for (final v in l) v - 1]), sizes.length);
    }

    // Nối các mảnh sát nhau rồi lấp lỗ bên trong vật.
    Float32List cut(Float32List m, double t) => Float32List.fromList([for (final v in m) v > t ? 1 : 0]);
    final whole = cut(boxBlur(cut(boxBlur(on, gw, gh, 2), .02), gw, gh, 2), .98);
    final (air, airs) = parts((i) => whole[i] < .5);
    final open = List.filled(airs, false);
    for (var i = 0; i < n; i++) {
      final xx = i % gw, yy = i ~/ gw;
      if (air[i] >= 0 && (xx == 0 || yy == 0 || xx == gw - 1 || yy == gh - 1)) open[air[i]] = true;
    }
    for (var i = 0; i < n; i++) {
      if (air[i] >= 0 && !open[air[i]]) whole[i] = 1;
    }
    final (lab, count) = parts((i) => whole[i] > .5);
    final size = List.filled(count, 0), within = List.filled(count, 0), sure = List.filled(count, 0);
    for (var i = 0; i < n; i++) {
      final l = lab[i];
      if (l < 0) continue;
      size[l]++;
      if (inside[i] == 0) continue;
      within[l]++;
      if (d[i] > high) sure[l]++;
    }
    var main = -1;
    for (var l = 0; l < count; l++) {
      if (sure[l] >= 6 && (main < 0 || within[l] > within[main])) main = l;
    }
    if (main < 0) return null;
    final mostly = within[main] * 2 >= size[main];
    final keep = [for (var l = 0; l < count; l++) l == main || (sure[l] >= 6 && within[l] * 2 >= size[l]) || (!mostly && sure[l] >= 6)];
    // Phần lấn ra ngoài: ngắn thì là mép của vật nên giữ, dài thì là mô hình lan ra (đổi trời kéo theo mặt nước) nên cắt ở vùng chọn.
    final far = _reach(inside, gw, gh), limit = math.sqrt(area) * .35;
    final (tail, tails) = parts((i) => lab[i] >= 0 && keep[lab[i]] && inside[i] == 0);
    final long = List.filled(tails, false);
    for (var i = 0; i < n; i++) {
      if (tail[i] >= 0 && far[i] > limit) long[tail[i]] = true;
    }
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      if (lab[i] >= 0 && keep[lab[i]] && (inside[i] == 1 || (mostly && !long[tail[i]]))) out[i] = 1;
    }
    final soft = gaussBlur(out, gw, gh, 1.2);
    return Float32List.fromList([
      for (var yy = 0; yy < h; yy++)
        for (var xx = 0; xx < w; xx++) sampleBilinear(soft, gw, gh, (xx + .5) * gw / w - .5, (yy + .5) * gh / h - .5) > .3 ? 1 : 0,
    ]);
  }

  /// Khoảng cách (ô) từ mỗi ô tới vùng [inside].
  static Float32List _reach(Uint8List inside, int w, int h) {
    final d = Float32List.fromList([for (final v in inside) v == 1 ? 0 : 1e6]);
    void near(int i, int j, double s) => d[i] = math.min(d[i], d[j] + s);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = y * w + x;
        if (x > 0) near(i, i - 1, 1);
        if (y > 0) near(i, i - w, 1);
        if (x > 0 && y > 0) near(i, i - w - 1, math.sqrt2);
        if (x < w - 1 && y > 0) near(i, i - w + 1, math.sqrt2);
      }
    }
    for (var y = h - 1; y >= 0; y--) {
      for (var x = w - 1; x >= 0; x--) {
        final i = y * w + x;
        if (x < w - 1) near(i, i + 1, 1);
        if (y < h - 1) near(i, i + w, 1);
        if (x < w - 1 && y < h - 1) near(i, i + w + 1, math.sqrt2);
        if (x > 0 && y < h - 1) near(i, i + w - 1, math.sqrt2);
      }
    }
    return d;
  }

  /// Dán ảnh nhận về [got] vào đúng vùng chọn: chỉnh màu cho khớp nền quanh đó, mép tan dần.
  /// [only]: chỉ dán những món thật sự thay đổi (sửa theo mô tả), không phải cả vùng.
  ErasePatch patch(RgbaImage src, Float32List mask, RgbaImage got, {bool only = false}) {
    final n = w * h;
    var sel = Float32List(n);
    for (var yy = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++) {
        sel[yy * w + xx] = mask[(y + yy) * src.width + x + xx] > .5 ? 1 : 0;
      }
    }
    if (only) sel = changed(src, sel, got) ?? sel;
    final soft = math.max(w, h) * .006 + 1;
    // Lấn ra ngoài một chút rồi mới tan, để viền vật cũ không còn sót.
    final wide = gaussBlur(sel, w, h, soft);
    for (var i = 0; i < n; i++) {
      wide[i] = wide[i] > .12 ? 1 : 0;
    }
    final alpha = gaussBlur(wide, w, h, soft);

    double at(int c, double gx, double gy) {
      final u = ((gx + .5) / w * got.width - .5).clamp(0.0, got.width - 1.0), v = ((gy + .5) / h * got.height - .5).clamp(0.0, got.height - 1.0);
      final ix = u.floor(), iy = v.floor(), jx = math.min(ix + 1, got.width - 1), jy = math.min(iy + 1, got.height - 1), fx = u - ix, fy = v - iy;
      double p(int px, int py) => got.pixels[(py * got.width + px) * 4 + c].toDouble();
      return (p(ix, iy) * (1 - fx) + p(jx, iy) * fx) * (1 - fy) + (p(ix, jy) * (1 - fx) + p(jx, jy) * fx) * fy;
    }

    // Mô hình hay làm lệch nhẹ màu cả khung: đo ở dải nền sát vùng chọn rồi bù lại.
    final near = gaussBlur(wide, w, h, soft * 5);
    final d = [<double>[], <double>[], <double>[]];
    for (var yy = 0; yy < h; yy += 2) {
      for (var xx = 0; xx < w; xx += 2) {
        final i = yy * w + xx;
        if (alpha[i] > .01 || near[i] < .02) continue;
        for (var c = 0; c < 3; c++) {
          d[c].add(src.pixels[((y + yy) * src.width + x + xx) * 4 + c] - at(c, xx.toDouble(), yy.toDouble()));
        }
      }
    }
    // Chỉ bù khi cả dải lệch đều nhau. Lệch chỗ nhiều chỗ ít là do mô hình vẽ khác đi (đổi bầu trời, đổi nắng), bù vào sẽ ám màu.
    final off = [0.0, 0.0, 0.0];
    for (var c = 0; c < 3; c++) {
      final v = d[c]..sort();
      if (v.length < 40) continue;
      final mid = v[v.length ~/ 2], spread = v[v.length * 3 ~/ 4] - v[v.length ~/ 4];
      off[c] = mid.clamp(-24.0, 24.0) * (1 - (spread - 10) / 20).clamp(0.0, 1.0);
    }

    var x0 = w, y0 = h, x1 = 0, y1 = 0;
    for (var yy = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++) {
        if (alpha[yy * w + xx] < .004) continue;
        x0 = math.min(x0, xx);
        x1 = math.max(x1, xx + 1);
        y0 = math.min(y0, yy);
        y1 = math.max(y1, yy + 1);
      }
    }
    // Giữ độ nét của ảnh nhận về khi nó nét hơn ảnh đang xem.
    final k = (got.width / w).clamp(1.0, 3.0), pw = ((x1 - x0) * k).round(), ph = ((y1 - y0) * k).round();
    final rgba = Uint8List(pw * ph * 4);
    for (var yy = 0; yy < ph; yy++) {
      for (var xx = 0; xx < pw; xx++) {
        final gx = x0 + (xx + .5) * (x1 - x0) / pw - .5, gy = y0 + (yy + .5) * (y1 - y0) / ph - .5, o = (yy * pw + xx) * 4;
        for (var c = 0; c < 3; c++) {
          rgba[o + c] = (at(c, gx, gy) + off[c]).round().clamp(0, 255);
        }
        rgba[o + 3] = (sampleBilinear(alpha, w, h, gx, gy) * 255).round().clamp(0, 255);
      }
    }
    return ErasePatch((x + x0) / src.width, (y + y0) / src.height, (x1 - x0) / src.width, (y1 - y0) / src.height, pw, ph, rgba);
  }
}

/// Tẩy AI và Whale: gửi phần ảnh nhỏ cùng mô tả lên máy chủ của app (thư mục server/), nhận ảnh đã vẽ lại.
class WhaleCloud {
  WhaleCloud._();

  /// Địa chỉ máy chủ, có sau khi đưa server/ lên Cloudflare.
  static String server = const String.fromEnvironment('WHALE_SERVER', defaultValue: 'https://whale-photo.quan-ly-cua-hang.workers.dev');

  /// Thay cho đường mạng khi thử.
  static Future<(int, String)> Function(String path, Map<String, Object?> body)? fake;

  static Future<(int, String)> _post(String path, Map<String, Object?> body) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final bytes = utf8.encode(jsonEncode(body));
      final req = await http.postUrl(Uri.parse('$server$path'));
      req.headers.contentType = ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
      final res = await req.close().timeout(const Duration(seconds: 90));
      return (res.statusCode, await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 60)));
    } finally {
      http.close(force: true);
    }
  }

  static Future<Uint8List> _ask(String path, Map<String, Object?> body) async {
    if (server.isEmpty && fake == null) throw CloudError('Phần này chưa được nối với máy chủ.');
    final (int, String) r;
    try {
      r = await (fake ?? _post)(path, body);
    } on TimeoutException {
      throw CloudError('Chờ lâu quá mà chưa xong. Thử lại nhé.');
    } on IOException {
      throw CloudError('Không có mạng. Kiểm tra kết nối rồi thử lại.');
    }
    Map<String, dynamic> j;
    try {
      j = jsonDecode(r.$2) as Map<String, dynamic>;
    } catch (_) {
      j = const {};
    }
    if (r.$1 == 200 && j['image'] is String) return base64Decode(j['image'] as String);
    throw CloudError(switch (j['error']) {
      'empty' => 'Lượt miễn phí hôm nay đã hết. Khoảng 7 giờ sáng mai có lại.',
      'refused' => 'Không làm được với mô tả này. Thử mô tả khác nhé.',
      _ => 'Máy chủ đang bận. Thử lại sau ít phút.',
    });
  }

  /// Vẽ lại vùng [mask]. Có [prompt] thì sửa theo mô tả, không thì tẩy sạch.
  static Future<ErasePatch> repaint(RgbaImage src, Float32List mask, {String? prompt, int? seed}) async {
    final (crop, parts) = await Isolate.run(() {
      final c = CloudCrop.around(mask, src.width, src.height);
      if (c == null) throw CloudError('Chọn vùng trước đã.');
      return (c, [base64Encode(c.jpeg(src)), base64Encode(c.jpeg(src, tint: mask, ring: prompt != null))]);
    });
    final got = await _ask(prompt == null ? '/erase' : '/edit', {
      'image': parts[0],
      'mark': parts[1],
      if (prompt != null) 'prompt': prompt,
      'width': crop.outW,
      'height': crop.outH,
      if (seed != null) 'seed': seed,
    });
    return Isolate.run(() => crop.patch(src, mask, _decode(got), only: prompt != null));
  }

  static RgbaImage _decode(Uint8List b) {
    try {
      return decodeWithDart(b);
    } catch (_) {
      throw CloudError('Máy chủ trả về ảnh hỏng. Thử lại nhé.');
    }
  }
}
