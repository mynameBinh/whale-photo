import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:serene/video/chip.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/video/frames.dart';
import 'package:serene/video/slim.dart';
import 'package:serene/video/tone.dart';

import 'support.dart';

/// Các màu trong cảnh, như mắt thấy trên màn hình thường: đỏ, lá, lam, vàng, hai màu da, xám, tối.
const _scene = [(200, 40, 40), (40, 170, 60), (40, 70, 200), (205, 170, 40), (200, 155, 130), (120, 80, 62), (128, 128, 128), (22, 22, 22)];

/// Tín hiệu HDR mà camera ghi cho màu [c] (trắng giấy = 203 nit), tính ngược theo chuẩn BT.2100.
List<double> _hdr((int, int, int) c, Hdr kind) {
  double lin(int v) => v / 255 <= .04045 ? v / 255 / 12.92 : math.pow((v / 255 + .055) / 1.055, 2.4).toDouble();
  final r = lin(c.$1), g = lin(c.$2), b = lin(c.$3);
  final n = [.627404 * r + .329283 * g + .043313 * b, .069097 * r + .919540 * g + .011362 * b, .016391 * r + .088013 * g + .895595 * b].map((v) => v * 203).toList();
  if (kind == Hdr.pq) {
    return [
      for (final v in n) () {
        final p = math.pow(v / 10000, 2610 / 16384);
        return math.pow((3424 / 4096 + 2413 / 128 * p) / (1 + 2392 / 128 * p), 2523 / 32).toDouble();
      }(),
    ];
  }
  final l = (.2627 * n[0] + .6780 * n[1] + .0593 * n[2]) / 1000, k = math.pow(l, -1 / 6) / 1000;
  return [
    for (final v in n) () {
      final e = v * k;
      return e <= 1 / 12 ? math.sqrt(3 * e) : .17883277 * math.log(12 * e - .28466892) + .55991073;
    }(),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('whale_mau');
    await fakeDevice(dir);
    useLocalFFmpeg(dir);
    Chip.reset();
  });
  tearDown(() {
    slimCodec = null;
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  const w = 1080, h = 1920, row = h ~/ 8;
  Future<String> clip(String name, List<double> Function((int, int, int)) signal, List<String> how, {int seconds = 1}) async {
    final px = Uint16List(w * h * 3);
    for (var y = 0, o = 0; y < h; y++) {
      final c = signal(_scene[y ~/ row]);
      for (var x = 0; x < w; x++, o += 3) {
        for (var k = 0; k < 3; k++) {
          px[o + k] = (c[k] * 65535).round();
        }
      }
    }
    final raw = File('${dir.path}/$name.raw')..writeAsBytesSync(px.buffer.asUint8List());
    final out = '${dir.path}/$name.mp4';
    final (ok, log) = await runFFmpeg(['-y', '-stream_loop', '-1', '-f', 'rawvideo', '-pixel_format', 'rgb48le', '-video_size', '${w}x$h', '-framerate', '30', '-t', '$seconds', '-i', raw.path, ...how, out]);
    expect(ok, isTrue, reason: log);
    raw.deleteSync();
    return out;
  }

  List<String> hdrHow(Hdr k) => [
        '-vf', 'scale=out_color_matrix=bt2020:out_range=tv,format=yuv420p10le,setparams=range=tv:color_primaries=bt2020:color_trc=${k.tag}:colorspace=bt2020nc', //
        '-c:v', 'libx265', '-preset', 'ultrafast', '-crf', '8', '-x265-params', 'log-level=error', '-tag:v', 'hvc1',
      ];

  /// Màu giữa mỗi dải của khung đầu, đọc đúng đường app dùng khi xem trước và khi xuất.
  Future<List<(int, int, int)>> seen(String path) async {
    final at = Directory('${dir.path}/k${path.hashCode}')..createSync();
    final fs = FrameStore(path, at, short: 540, quality: 2);
    await fs.ensure(0, .5);
    final im = img.decodeJpg(File(fs.file(3)!).readAsBytesSync())!;
    return [
      for (var i = 0; i < 8; i++)
        () {
          final p = im.getPixel(im.width ~/ 2, ((i + .5) * im.height / 8).round());
          return (p.r.toInt(), p.g.toInt(), p.b.toInt());
        }(),
    ];
  }

  void same(List<(int, int, int)> got, int most, String why) {
    for (final (i, g) in got.indexed) {
      final c = _scene[i];
      final off = [(g.$1 - c.$1).abs(), (g.$2 - c.$2).abs(), (g.$3 - c.$3).abs()].reduce(math.max);
      expect(off, lessThanOrEqualTo(most), reason: '$why: $c ra $g');
    }
  }

  for (final k in Hdr.values) {
    test('clip HDR ${k.name}: vào app vẫn đúng màu, đúng độ đậm', skip: !hasFFmpeg, () async {
      final p = await clip(k.name, (c) => _hdr(c, k), hdrHow(k));
      expect((await probeMedia(p))!.hdr, k);
      final got = await seen(p);
      printOnFailure('$got');
      same(got, 7, k.name);
    });
  }

  test('clip HD thường: không lệch màu; tệp không ghi chuẩn màu cũng vậy', skip: !hasFFmpeg, () async {
    for (final tagged in [true, false]) {
      final p = await clip('sdr$tagged', (c) => [c.$1 / 255, c.$2 / 255, c.$3 / 255], [
        '-vf', tagged ? videoColours('yuv420p') : 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=colorspace=unknown', //
        '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '6',
      ]);
      final i = (await probeMedia(p))!;
      expect((i.hdr, i.space), (null, tagged ? 'bt709' : ''));
      same(await seen(p), 5, 'thường $tagged');
    }
  });

  test('thu gọn clip HDR: vẫn còn phần ghi màu nên không bị nhạt', skip: !hasFFmpeg, () async {
    slimCodec = (_) => ['-c:v', 'libx265', '-preset', 'ultrafast', '-b:v', '10M', '-x265-params', 'log-level=error', '-pix_fmt', 'yuv420p10le'];
    final p = await clip('nang', (c) => _hdr(c, Hdr.hlg), [
      '-vf', 'noise=alls=30:allf=t,scale=out_color_matrix=bt2020:out_range=tv,format=yuv420p10le,setparams=range=tv:color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc', //
      '-c:v', 'libx265', '-preset', 'ultrafast', '-b:v', '120M', '-x265-params', 'log-level=error',
    ], seconds: 2);
    final out = await slimClip(p, (await probeMedia(p))!);
    expect(out, isNotNull, reason: '${File(p).lengthSync()}');
    expect((await probeMedia(out!))!.hdr, Hdr.hlg);
  });

  test('chỗ chói được giữ chi tiết, không cháy; sáng dần không gãy khúc', () {
    for (final k in Hdr.values) {
      var last = -1.0, biggest = 0.0;
      for (var i = 0; i <= 200; i++) {
        final (r, g, b) = hdrToSrgb(k, i / 200, i / 200, i / 200);
        expect(r, greaterThanOrEqualTo(last));
        expect((r - g).abs() + (g - b).abs(), lessThan(.004), reason: 'xám vẫn là xám');
        if (last >= 0) biggest = math.max(biggest, r - last);
        last = r;
      }
      expect(last, closeTo(1, .005));
      expect(biggest, lessThan(.03));
    }
    final white = hdrToSrgb(Hdr.hlg, .75, .75, .75).$1, lamp = hdrToSrgb(Hdr.hlg, .95, .95, .95).$1;
    expect(white, inInclusiveRange(.92, .96));
    expect(lamp, greaterThan(white + .03));
  });
}
