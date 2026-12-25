import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/ai/attached.dart';
import 'package:serene/engine/ai/extend.dart';
import 'package:serene/engine/ai/head.dart';
import 'package:image/image.dart' as img;
import 'package:serene/engine/ai/inpaint.dart';
import 'package:serene/engine/ai/matte.dart';
import 'package:serene/engine/ai/raster.dart';
import 'package:serene/engine/ai/reshape.dart';
import 'package:serene/engine/ai/vision.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/video/backdrop.dart';

/// Mặt nạ người như lúc trộn hai khung: trong người là số lẻ lớn nhỏ xen nhau, ngoài nền đúng 0.
PoseInfo _pose(int seed) {
  final r = math.Random(seed);
  const mw = 160, mh = 90;
  final pts = Float32List(33 * 3)..fillRange(0, 99, 1);
  void at(int i, double u, double v) {
    pts[i * 3] = u;
    pts[i * 3 + 1] = v;
  }

  for (final (i, u, v) in const [(7, .53, .2), (8, .47, .2), (11, .57, .32), (12, .43, .32), (13, .62, .45), (14, .38, .45), (15, .64, .58), (16, .36, .58), (23, .54, .6), (24, .46, .6), (25, .54, .77), (26, .46, .77), (27, .54, .93), (28, .46, .93)]) {
    at(i, u, v);
  }
  final m = Float32List(mw * mh);
  for (var y = 0; y < mh; y++) {
    for (var x = 0; x < mw; x++) {
      final inside = (x / mw - .5).abs() < .1 && y > 12;
      m[y * mw + x] = inside ? math.pow(10, -r.nextDouble() * 12).toDouble() : 0;
    }
  }
  return PoseInfo(pts, m, mw, mh);
}

/// Khuôn mặt tròn trịa nhìn thẳng, tâm mũi ở (cx, cy), rộng [wide] điểm ảnh trong khung [w]×[h].
FaceInfo _head(double cx, double cy, double wide, int w, int h) {
  final pts = Float32List(478 * 2);
  for (var i = 0; i < 478; i++) {
    pts[i * 2] = cx / w;
    pts[i * 2 + 1] = cy / h;
  }
  void at(int i, double x, double y) {
    pts[i * 2] = (cx + x * wide) / w;
    pts[i * 2 + 1] = (cy + y * wide) / h;
  }

  at(10, 0, -.7);
  at(152, 0, .65);
  at(454, .5, -.1);
  at(234, -.5, -.1);
  at(168, 0, -.3);
  return FaceInfo(pts, 1);
}

void main() {
  test('đầu nhỏ, thon đầu: cả đỉnh đầu thu lại, vai đứng yên, không gấp nếp, sát mép không thành vệt', () {
    const w = 640, h = 480;
    for (final (cx, cy) in const [(320.0, 220.0), (320.0, 95.0), (320.0, 60.0), (60.0, 220.0), (600.0, 90.0)]) {
      final ai = Analysis(faces: [_head(cx, cy, 120, w, h)]);
      for (final p in [
        {'shape.head': 100.0},
        {'shape.headSlim': 100.0},
        {'shape.head': 100.0, 'shape.headSlim': 100.0},
        {'shape.head': -100.0, 'shape.headSlim': -100.0},
      ]) {
        final warp = Warp.of(p, ai, w, h, step: 2)!;
        for (var y = 2.0; y < h - 3; y += 3) {
          for (var x = 2.0; x < w - 3; x += 3) {
            final (a, b) = warp.source(x, y);
            final c = warp.source(x + 3, y).$1, d = warp.source(x, y + 3).$2;
            expect(c > a && d > b, isTrue, reason: 'gấp nếp $p mặt ($cx, $cy) tại ($x, $y)');
            // Mép khung: mỗi điểm ảnh ra không được kéo giãn từ một dải quá mỏng.
            if (p.values.first > 0 && y < 12) expect(d - b, greaterThan(.6), reason: 'vệt sọc $p mặt ($cx, $cy) tại ($x, $y)');
          }
        }
      }
    }
    final mid = Analysis(faces: [_head(320, 220, 120, w, h)]);
    final small = Warp.of({'shape.head': 100}, mid, w, h, step: 2)!, slim = Warp.of({'shape.headSlim': 100}, mid, w, h, step: 2)!;
    final crown = 220 - .7 * 120 - .3 * 120;
    expect(crown - small.source(320, crown).$2, greaterThan(25)); // đỉnh đầu hạ xuống
    expect((small.source(320, 298).$2 - 298).abs(), lessThan(2)); // cằm liền cổ
    expect(320 - small.source(275, 200).$1, greaterThan(45 * 1.15));
    expect((slim.source(320, crown).$2 - crown).abs(), lessThan(.5)); // thon đầu không làm đầu lùn đi
    expect(320 - slim.source(275, 200).$1, greaterThan(45 * 1.15));
    for (final q in [small, slim]) {
      for (final (x, y) in const [(200.0, 380.0), (440.0, 380.0), (120.0, 200.0), (560.0, 200.0)]) {
        final (a, b) = q.source(x, y);
        expect((a - x).abs() + (b - y).abs(), lessThan(.5), reason: 'vai và nền xa ($x, $y)');
      }
    }
  });

  test('đầu nhỏ: người đứng cạnh không bị kéo theo', () {
    const w = 640, h = 480;
    final ai = Analysis(faces: [_head(240, 220, 120, w, h), _head(400, 220, 120, w, h)]);
    final warp = Warp.of({'shape.@0.own': 1, 'shape.@0.head': 100, 'shape.@1.own': 1}, ai, w, h, step: 2)!;
    for (final x in [360.0, 400.0, 440.0]) {
      final (a, b) = warp.source(x, 220);
      expect((a - x).abs() + (b - 220).abs(), lessThan(1.5), reason: '$x');
    }
  });

  test('nắn dáng: mọi điểm đều ra số thật, nền xa người đứng yên', () {
    for (var seed = 0; seed < 6; seed++) {
      final pose = _pose(seed);
      for (final k in bodyShapeKeys) {
        for (final v in [100.0, -100.0, 60.0]) {
          final w = Warp.of({'shape.$k': v}, Analysis(faces: const [], pose: pose), 640, 360, step: 3);
          if (w == null) continue;
          for (var y = 0.0; y < 360; y += 7) {
            for (var x = 0.0; x < 640; x += 7) {
              final (a, b) = w.source(x, y);
              expect(a.isFinite && b.isFinite, isTrue, reason: '$k $v tại ($x, $y)');
            }
          }
        }
      }
    }
  });

  /// Người đặc ruột: thân là cột giữa hình.
  PoseInfo solid() {
    final p = _pose(1);
    for (var i = 0; i < p.mask.length; i++) {
      p.mask[i] = p.mask[i] > 0 ? 1 : 0;
    }
    return p;
  }

  const all = {'shape.waist': 100.0, 'shape.slim': 100.0, 'shape.shoulder': 100.0, 'shape.arms': 100.0};

  test('nắn dáng trong ảnh đã có nền: ngoài người không điểm nào đổi', () {
    const w = 640, h = 360;
    final pose = solid(), r = math.Random(3), im = Planes(w, h, Float32List(w * h), Float32List(w * h), Float32List(w * h));
    for (var i = 0; i < w * h; i++) {
      im.r[i] = r.nextDouble();
      im.g[i] = r.nextDouble();
      im.b[i] = r.nextDouble();
    }
    final ai = Analysis(faces: const [], pose: pose)
      ..matte = Matte(pose.mask, pose.mw, pose.mh)
      ..backdrop = const [];
    // Vai kéo rộng thì người lấn ra nền là đúng, nên chỉ xét các mục thu gọn.
    final warp = Warp.of({...all}..remove('shape.shoulder'), ai, w, h, step: 2)!, out = warp.apply(im);
    var moved = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = y * w + x, far = (x / w - .5).abs() > .125 || y < 44;
        if (far) {
          expect((out.r[i] - im.r[i]).abs() + (out.g[i] - im.g[i]).abs(), lessThan(1e-4), reason: 'nền ($x, $y)');
        } else if ((out.r[i] - im.r[i]).abs() > .02) {
          moved++;
        }
      }
    }
    expect(moved, greaterThan(2000)); // còn người thì có nắn
  });

  test('nắn dáng trong video: chỉ dải hẹp sát người nhường chỗ, không gấp nếp', () {
    const w = 640, h = 360;
    final warp = Warp.of(all, Analysis(faces: const [], pose: solid()), w, h, step: 3)!;
    var most = 0.0;
    for (var y = 2.0; y < h - 3; y += 3) {
      for (var x = 2.0; x < w - 3; x += 3) {
        final (a, b) = warp.source(x, y);
        final d = (a - x).abs() + (b - y).abs();
        most = math.max(most, d);
        expect(warp.source(x + 3, y).$1, greaterThan(a), reason: 'gấp nếp ($x, $y)');
        if ((x / w - .5).abs() > .22) expect(d, lessThan(.3), reason: 'nền xa ($x, $y)');
      }
    }
    expect(most, greaterThan(4));
  });

  test('nền vẽ thêm: đốm sáng vô cớ được dịu đi, chỗ hợp với xung quanh giữ nguyên', () {
    const w = 320, h = 240;
    final im = RgbaImage(w, h, Uint8List(w * h * 4)..fillRange(0, w * h * 4, 90)), hole = Float32List(w * h);
    for (var y = 60; y < 180; y++) {
      hole.fillRange(y * w + 100, y * w + 220, 1);
    }
    final px = Uint8List(120 * 120 * 4);
    for (var y = 0; y < 120; y++) {
      for (var x = 0; x < 120; x++) {
        final spot = (x - 60).abs() < 12 && (y - 60).abs() < 12, o = (y * 120 + x) * 4;
        px.fillRange(o, o + 3, spot ? 240 : 90 + (x + y) % 12);
        px[o + 3] = 255;
      }
    }
    final out = calmFill(im, hole, [ErasePatch(100 / w, 60 / h, 120 / w, 120 / h, 120, 120, px)]).single.rgba;
    expect(out[(60 * 120 + 60) * 4], lessThan(105));
    for (final (x, y) in const [(10, 10), (100, 30), (20, 100)]) {
      expect(out[(y * 120 + x) * 4], 90 + (x + y) % 12);
    }
  });

  test('nền của video: gói lại, mở ra vẫn đủ tấm, đúng chỗ, đúng độ sáng', () {
    final a = Backdrop()
      ..add()
      ..add();
    a.plates.add(Plate(4, 5, 60, 70, 320, 180)..file = Uint8List.fromList([1, 2, 3]));
    a.plates.add(Plate(0, 9, 40, 50, 320, 180, since: 8, linked: true)..file = Uint8List.fromList([9, 8]));
    final gain = Uint8List.fromList(List.generate(Backdrop.row, (i) => i));
    a.spots[0][3] = Spot(0, const Shift(1.01, -.002, 1.25, -2.5), gain);
    a.spots[1][7] = Spot(1, const Shift(1, 0, 0, .5));
    a.tail[(0, 8)] = [Spot(1, const Shift(1, 0, 3, 4), gain)];
    final bytes = BytesBuilder();
    a.write(bytes.add);
    final raw = bytes.toBytes();
    var o = 0;
    final z = Backdrop()..read(a.outline('x'), 'x', 2, (n) => Uint8List.sublistView(raw, o, o += n));
    expect(o, raw.length);
    expect([for (final p in z.plates) (p.x0, p.y0, p.w, p.h, p.fw, p.fh, p.file.length)], [(4, 5, 60, 70, 320, 180, 3), (0, 9, 40, 50, 320, 180, 2)]);
    expect(z.plates[1].file, [9, 8]);
    final s = z.spots[0][3]!;
    expect((s.plate, s.m.a, s.m.b, s.m.u, s.m.v), (0, 1.01, -.002, 1.25, -2.5));
    expect((z.plates[1].since, z.plates[1].linked), (8, true));
    expect(s.gain, gain);
    expect(z.spots[1][7]!.plate, 1);
    expect(z.tail[(0, 8)]!.single.gain, gain);
  });

  test('độ sáng của nền: đèn sáng lên thì theo, nhìn nhầm vật thì không', () {
    const n = Backdrop.ways * Focus.dots;
    // Nền có nét: mỗi điểm một sắc độ.
    final have = Float32List.fromList([for (var i = 0; i < n * 3; i++) 60.0 + (i ~/ 3 * 37) % 50]);
    final lit = Float32List.fromList([for (final v in have) v * 1.6 + 3.6]);
    final (g, _, fit) = Backdrop.lightOf(lit, have);
    expect(g.every((v) => (v - 1.6).abs() < .02), isTrue);
    expect(fit.every((v) => v > .99), isTrue);

    // Hướng 3..7 là hai vật khác hẳn nhau: chỗ sáng gặp chỗ tối.
    final odd = Float32List.fromList(have);
    for (var j = 3 * Focus.dots; j < 8 * Focus.dots; j++) {
      for (var c = 0; c < 3; c++) {
        odd[j * 3 + c] = j.isEven ? 240 : 25;
      }
    }
    final (h, _, bad) = Backdrop.lightOf(odd, have);
    expect(h[5 * 3], closeTo(1, .25));
    expect(bad[5], lessThan(.3));
    expect(bad[15], greaterThan(.9));
    // Không thấy gì thì giữ nguyên.
    final none = Float32List(n * 3)..fillRange(0, n * 3, -1);
    expect(Backdrop.lightOf(none, have).$1.every((v) => v == 1), isTrue);
  });

  test('kéo nền vào chỗ trống: vạch chéo đi thẳng qua, sát mép không hở', () {
    const w = 240, h = 180;
    // Ván chéo: sọc sáng tối rộng 12 điểm, mép mềm.
    double plank(int x, int y) => 120 + 70 * math.sin((x * .35 + y) * math.pi / 14);
    final px = Uint8List(w * h * 4), hole = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = y * w + x, inside = math.sqrt(math.pow(x - 120, 2) + math.pow(y - 90, 2)) < 34;
        hole[o] = inside ? 1 : 0;
        for (var e = 0; e < 3; e++) {
          px[o * 4 + e] = inside ? 255 : plank(x, y).round();
        }
        px[o * 4 + 3] = 255;
      }
    }
    final was = Uint8List.fromList(px), near = extendInto(px, hole, w, h, 40);
    var n = 0, sum = 0.0;
    for (var o = 0; o < w * h; o++) {
      if (hole[o] == 0) {
        expect(px[o * 4], was[o * 4], reason: 'nền thật không được đổi');
        expect(near[o], 0);
        continue;
      }
      final x = o % w, y = o ~/ w;
      if (math.sqrt(math.pow(x - 120, 2) + math.pow(y - 90, 2)) < 22) continue;
      expect(near[o], greaterThan(.9));
      sum += (px[o * 4] - plank(x, y)).abs();
      n++;
    }
    expect(sum / n, lessThan(16)); // sọc chênh nhau 140 mức: lệch hướng là vọt lên ngay
  });

  test('quầng sáng quanh đầu: nhận ra quầng thật, nền loang nắng thì không', () {
    const w = 640, h = 480;
    final face = _head(320, 240, 100, w, h), m = HeadFrame(face, w.toDouble(), h.toDouble());
    final raw = Uint8List(HeadEdge.rays * 2 + 1)..fillRange(0, HeadEdge.rays, 120)..fillRange(HeadEdge.rays, HeadEdge.rays * 2, 255);
    final head = HeadLayer(HeadEdge(raw), m, face, w.toDouble(), h.toDouble());
    double look(double Function(double x, double y, double out) light) {
      final px = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final (angle, r) = m.polar(x.toDouble(), y.toDouble());
          final v = light(x.toDouble(), y.toDouble(), r - head.edge(angle).$1).round().clamp(0, 255);
          px.fillRange((y * w + x) * 4, (y * w + x) * 4 + 3, v);
          px[(y * w + x) * 4 + 3] = 255;
        }
      }
      return HeadFocus.halo(RgbaImage(w, h, px), head, (x, y) => 1);
    }

    expect(look((x, y, out) => 90), 0);
    expect(look((x, y, out) => 80 + 90 * math.exp(-math.max(0, out) / 14)), greaterThan(.6));
    // Mảng nắng: quá nửa số hướng sáng hơn ở gần đầu, các hướng còn lại tối hẳn đi.
    expect(look((x, y, out) {
      final sunny = (m.polar(x, y).$1 / (2 * math.pi) % 1 * 10).floor() % 5 < 3;
      return out < 28 ? (sunny ? 150 : 50) : (sunny ? 100 : 110);
    }), lessThan(.1));
  });

  test('nền của video: thứ chỉ đứng đó một lúc không bị giữ lại trong nền', () async {
    const w = 320, h = 180;
    int wall(int x, int y) => 90 + ((x ~/ 14 * 53 + y ~/ 11 * 31) % 90);
    RgbaImage frame(bool guest) {
      final px = Uint8List(w * h * 4);
      for (var y = 0, o = 0; y < h; y++) {
        for (var x = 0; x < w; x++, o += 4) {
          final v = guest && x >= 200 && x < 250 && y >= 60 && y < 120 ? 15 : wall(x, y);
          px[o] = px[o + 1] = px[o + 2] = v;
          px[o + 3] = 255;
        }
      }
      return RgbaImage(w, h, px);
    }

    final b = Backdrop()..add();
    for (var i = 0; i < 24; i++) {
      await b.follow(0, i, frame(i < 6), _Open(w, h), 0);
    }
    await b.develop();
    final p = b.plates.single, seen = img.decodeJpg(p.file)!;
    double off(int x0, int y0, int x1, int y1) {
      var s = 0.0, n = 0;
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++, n++) {
          s += (seen.getPixel(x - p.x0, y - p.y0).r - wall(x, y)).abs();
        }
      }
      return s / n;
    }

    expect(off(206, 66, 244, 114), lessThan(8));
    expect(off(40, 40, 160, 140), lessThan(8));
    b.dispose();
  });

  test('đồ đeo trên người đi theo người, đồ vật ở xa thì không', () {
    const mw = 64, mh = 36;
    Float32List box(List<(int, int, int, int)> all) {
      final m = Float32List(mw * mh);
      for (final (x0, y0, x1, y1) in all) {
        for (var y = y0; y < y1; y++) {
          m.fillRange(y * mw + x0, y * mw + x1, 1);
        }
      }
      return m;
    }

    PoseInfo person() {
      final pts = Float32List(33 * 3);
      for (final (i, x, y) in const [(11, 36, 12), (12, 26, 12), (23, 34, 26), (24, 28, 26)]) {
        pts[i * 3] = x / mw;
        pts[i * 3 + 1] = y / mh;
      }
      return PoseInfo(pts, box(const [(24, 8, 38, 34)]), mw, mh);
    }

    // Giáp vai dính liền bên phải, một thùng đứng riêng ở xa.
    final p = person();
    Attached(box(const [(24, 8, 38, 34), (38, 10, 42, 16), (54, 20, 60, 30)]), mw, mh).giveTo([p]);
    expect(p.mask[12 * mw + 40], 1);
    expect(p.mask[24 * mw + 57], 0);
    // Dáng phình ra ôm cả mảng cảnh bên phải thì gọt lại; cánh tay bị hụt thì giữ.
    final fat = person();
    for (var y = 14; y < 20; y++) {
      fat.mask.fillRange(y * mw + 38, y * mw + 50, 1);
    }
    final arm = PoseInfo(Float32List.fromList(fat.pts), Float32List.fromList(fat.mask), mw, mh);
    for (final (i, x, y) in const [(11, 38, 17), (13, 48, 17)]) {
      arm.pts.setAll(i * 3, [x / mw, y / mh, 1]);
    }
    for (final q in [fat, arm]) {
      Attached(box(const [(24, 8, 38, 34)]), mw, mh).giveTo([q]);
      expect(q.mask[20 * mw + 30], 1);
    }
    expect(fat.mask[17 * mw + 46], 0);
    expect(arm.mask[17 * mw + 46], 1);
    // Miếng giáp khung trước thấy, khung này cả hai bộ cùng hụt mà màu còn đó thì vẫn là giáp; hết màu đó thì thôi.
    Float32List colour(bool worn) => Float32List.fromList([
          for (var c = 0; c < 3; c++)
            for (var y = 0; y < mh; y++)
              for (var x = 0; x < mw; x++) worn && x >= 38 && x < 50 && y >= 14 && y < 20 ? -.9 : .4,
        ]);
    const gear = [(24, 8, 38, 34), (38, 14, 50, 20)];
    for (final still in [true, false]) {
      final was = PoseInfo(Float32List.fromList(fat.pts), box(gear), mw, mh), first = Attached(box(gear), mw, mh, colour(true))..giveTo([was]);
      final kept = PoseInfo(Float32List.fromList(fat.pts), box(const [(24, 8, 38, 34)]), mw, mh);
      Attached(box(const [(24, 8, 38, 34)]), mw, mh, colour(still)).giveTo([kept], first);
      expect(kept.mask[17 * mw + 42], still ? greaterThan(.7) : 0);
    }
    // Thứ chỉ hiện ra đúng một khung thì không phải của người.
    final blink = person();
    Attached(box(const [(24, 8, 38, 34), (38, 10, 48, 16)]), mw, mh).giveTo([blink], Attached(box(const [(24, 8, 38, 34)]), mw, mh));
    expect(blink.mask[12 * mw + 46], 0);
    // Bộ tách người không thấy người này thì đừng nghe.
    final q = person();
    Attached(box(const [(38, 10, 42, 16)]), mw, mh).giveTo([q]);
    expect(q.mask[12 * mw + 40], 0);
  });
}

/// Không có gì che: thấy hết cả khung.
class _Open extends Focus {
  _Open(this.w, this.h);
  final int w, h;
  @override
  bool get any => true;
  @override
  (double, double, double, double) get box => (0, 0, w + 0.0, h + 0.0);
  @override
  double at(double x, double y) => x < 0 || y < 0 || x >= w || y >= h ? 0 : 1;
  @override
  bool clear(double x, double y) => true;
  @override
  (double, double, double) get spot => (w / 2, h / 2, 40);
  @override
  double near(double x, double y) => 1;
  @override
  Focus get bare => this;
  @override
  Float32List ring((Uint8List, int)? Function(double x, double y) at) => Float32List(Backdrop.ways * Focus.dots * 3)..fillRange(0, Backdrop.ways * Focus.dots * 3, -1);
}
