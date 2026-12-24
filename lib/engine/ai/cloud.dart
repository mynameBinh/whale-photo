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

  /// Dán ảnh nhận về [got] vào đúng vùng chọn: chỉnh màu cho khớp nền quanh đó, mép tan dần.
  ErasePatch patch(RgbaImage src, Float32List mask, RgbaImage got) {
    final n = w * h;
    final sel = Float32List(n);
    for (var yy = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++) {
        sel[yy * w + xx] = mask[(y + yy) * src.width + x + xx] > .5 ? 1 : 0;
      }
    }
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
    return Isolate.run(() => crop.patch(src, mask, _decode(got)));
  }

  static Future<Uint8List> create(String prompt, {required int width, required int height, int? seed}) async {
    final got = await _ask('/create', {'prompt': prompt, 'width': width, 'height': height, if (seed != null) 'seed': seed});
    return Isolate.run(() {
      final im = _decode(got);
      return img.encodeJpg(img.Image.fromBytes(width: im.width, height: im.height, bytes: im.pixels.buffer, numChannels: 4).convert(numChannels: 3), quality: 95);
    });
  }

  static RgbaImage _decode(Uint8List b) {
    try {
      return decodeWithDart(b);
    } catch (_) {
      throw CloudError('Máy chủ trả về ảnh hỏng. Thử lại nhé.');
    }
  }
}
