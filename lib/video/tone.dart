import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../engine/pipeline.dart';
import 'chip.dart';
import 'ffmpeg.dart';

/// Đường cong sáng của clip HDR: HLG (camera iPhone, nhiều máy Android) hoặc PQ (HDR10).
enum Hdr {
  hlg('arib-std-b67'),
  pq('smpte2084');

  const Hdr(this.tag);
  final String tag;
}

/// Độ sáng của giấy trắng (nit) trong video HDR, ứng với trắng của màn hình thường.
const _white = 203.0, _peak = 1000.0;

/// Đổi một màu HDR (BT.2020, 0..1 như ghi trong tệp) sang sRGB.
/// Từ vùng tối tới da người giữ nguyên độ sáng và độ đậm như máy hiện; chỉ phần chói hơn mới nén dần cho khỏi cháy.
(double, double, double) hdrToSrgb(Hdr kind, double r, double g, double b) {
  double light(double v) {
    v = v.clamp(0, 1).toDouble();
    if (kind == Hdr.hlg) {
      const a = .17883277, k = .28466892, c = .55991073;
      return v <= .5 ? v * v / 3 : (math.exp((v - c) / a) + k) / 12;
    }
    const m1 = 2610 / 16384, m2 = 2523 / 32, c1 = 3424 / 4096, c2 = 2413 / 128, c3 = 2392 / 128;
    final p = math.pow(v, 1 / m2).toDouble();
    return math.pow(math.max(p - c1, 0) / (c2 - c3 * p), 1 / m1) * 10000 / _white;
  }

  var x = light(r), y = light(g), z = light(b);
  if (kind == Hdr.hlg) {
    // Ánh sáng ở cảnh quay thành ánh sáng trên màn 1000 nit.
    final l = .2627 * x + .6780 * y + .0593 * z;
    final k = l <= 0 ? 0.0 : math.pow(l, .2) * _peak / _white;
    (x, y, z) = (x * k, y * k, z * k);
  }

  // Nén phần chói: theo kênh sáng nhất để giữ màu, pha chút theo từng kênh để chỗ chói ngả trắng tự nhiên.
  double press(double v) {
    const knee = .75, top = (_peak / _white - knee) / (1 - knee);
    if (v <= knee) return v;
    final t = math.min((v - knee) / (1 - knee), top);
    return knee + (1 - knee) * t * (1 + t / (top * top)) / (1 + t);
  }

  final most = math.max(x, math.max(y, z)), s = most <= 0 ? 1.0 : press(most) / most;
  double tone(double v) => .75 * v * s + .25 * press(v);
  (x, y, z) = (tone(x), tone(y), tone(z));

  // BT.2020 sang sRGB. Màu ngoài tầm sRGB thì kéo về phía xám cùng độ sáng, không cắt cụt.
  var o = [
    1.660491 * x - .587641 * y - .072850 * z,
    -.124550 * x + 1.132900 * y - .008349 * z,
    -.018151 * x - .100579 * y + 1.118730 * z,
  ];
  final grey = (.2126 * o[0] + .7152 * o[1] + .0722 * o[2]).clamp(0.0, 1.0);
  var keep = 1.0;
  for (final v in o) {
    if (v < 0) keep = math.min(keep, grey / (grey - v));
    if (v > 1) keep = math.min(keep, (1 - grey) / (v - grey));
  }
  o = [
    for (final v in o)
      () {
        final l = (grey + (v - grey) * keep).clamp(0.0, 1.0);
        return l <= .0031308 ? l * 12.92 : 1.055 * math.pow(l, 1 / 2.4) - .055;
      }(),
  ];
  return (o[0], o[1], o[2]);
}

String _table(Hdr kind) {
  const n = 49;
  final d = Float32List(n * n * n * 3);
  for (var b = 0, i = 0; b < n; b++) {
    for (var g = 0; g < n; g++) {
      for (var r = 0; r < n; r++, i += 3) {
        final (x, y, z) = hdrToSrgb(kind, r / (n - 1), g / (n - 1), b / (n - 1));
        d[i] = x;
        d[i + 1] = y;
        d[i + 2] = z;
      }
    }
  }
  return CubeLut(n, d).toText();
}

final _writing = <String, Future<void>>{};

/// Bảng đổi màu HDR cho FFmpeg, tính một lần rồi dùng lại.
Future<String> _tableFile(Hdr kind) async {
  final path = '${(await videoTempDir()).path}/whale_hdr_${kind.name}_1.cube';
  if (!_writing.containsKey(path) && File(path).existsSync()) return path;
  await (_writing[path] ??= () async {
    try {
      final part = File('$path.part');
      await part.writeAsString(await compute(_table, kind));
      await part.rename(path);
    } finally {
      _writing.remove(path)?.ignore();
    }
  }());
  return path;
}

String _lut(String path) => "lut3d=file='${path.replaceAll('\\', '/').replaceAll(':', r'\:')}'";

/// Bộ lọc FFmpeg đưa khung của clip [path] về ảnh JPEG đúng màu như máy hiện: thu về cạnh ngắn [short], đổi HDR, rồi áp LUT [cube].
/// [fps]: đưa về nhịp này trước. Null = giữ nguyên.
Future<String> clipFilter(String path, int short, {String? cube, int? fps}) async {
  var info = Chip.infoOf(path);
  if (info == null) {
    info = await probeMedia(path);
    if (info != null) Chip.know(path, info);
  }
  final hdr = info?.hdr;
  // Clip HD không ghi chuẩn màu thì mọi máy phát đều hiểu là BT.709.
  final from = hdr != null
      ? ':in_color_matrix=bt2020'
      : (info?.space ?? '').isEmpty && info != null && math.min(info.width, info.height) >= 720
          ? ':in_color_matrix=bt709'
          : '';
  // JPEG luôn được đọc theo BT.601, dải đủ.
  const jpeg = ':out_color_matrix=bt601:out_range=pc';
  final size = 'scale=$short:$short:force_original_aspect_ratio=increase:force_divisible_by=2$from';
  return [
    if (fps != null) 'fps=$fps',
    if (hdr == null && cube == null) '$size$jpeg' else ...[
      size,
      if (hdr != null) ...['format=gbrp10le', _lut(await _tableFile(hdr)), 'setparams=color_primaries=bt709:color_trc=iec61966-2-1'] else 'format=gbrp',
      if (cube != null) _lut(cube),
      'scale=${jpeg.substring(1)}',
    ],
    'format=yuvj420p',
  ].join(',');
}

/// Đổi khung RGB vừa vẽ sang màu video HD chuẩn, có ghi rõ chuẩn màu để máy nào phát cũng ra đúng màu.
String videoColours(String format) => 'scale=out_color_matrix=bt709:out_range=tv,format=$format,setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709';

/// Hai bản của cùng một clip có ra màu như nhau không: so độ sáng, sắc và độ đậm ở vài khung.
/// Bộ đổi màu của máy có khi cho ra hình tối hoặc nhạt hơn hẳn; bản như thế thì không dùng.
Future<bool> sameColours(String a, String b, double seconds) async {
  Future<List<double>?> look(String path, double t) async {
    final f = File('${(await videoTempDir()).path}/whale_same_${DateTime.now().microsecondsSinceEpoch}.rgb');
    try {
      final (ok, _) = await runFFmpeg(['-y', '-ss', t.toStringAsFixed(3), '-i', path, '-an', '-frames:v', '1', '-vf', await clipFilter(path, 64), '-pix_fmt', 'rgb24', '-f', 'rawvideo', f.path]);
      final px = ok && f.existsSync() ? await f.readAsBytes() : Uint8List(0);
      if (px.length < 3) return null;
      final sum = [0.0, 0.0, 0.0, 0.0];
      for (var i = 0; i + 2 < px.length; i += 3) {
        final r = px[i], g = px[i + 1], b = px[i + 2];
        sum[0] += r;
        sum[1] += g;
        sum[2] += b;
        sum[3] += math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));
      }
      return [for (final v in sum) v * 3 / px.length];
    } finally {
      if (f.existsSync()) f.delete().ignore();
    }
  }

  for (final k in const [.2, .5, .8]) {
    final x = await look(a, seconds * k), y = await look(b, seconds * k);
    if (x == null || y == null) return false;
    for (var c = 0; c < 3; c++) {
      if ((x[c] - y[c]).abs() > 14) return false;
    }
    if (y[3] < x[3] * .85 - 2) return false;
  }
  return true;
}
