// Làm đẹp video khi mặt quay ngang, cúi, mất dấu, chuyển cảnh: hiệu ứng phải đi theo, không bật về hình gốc.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/ai/reshape.dart';
import 'package:serene/engine/ai/vision.dart';
import 'package:serene/video/beauty.dart';

final _flat = () {
  final j = jsonDecode(File('test/fixtures/person.json').readAsStringSync()) as Map;
  return FaceInfo(Float32List.fromList([for (final v in (j['faces'] as List).first as List) (v as num).toDouble()]), 1);
}();

/// Khuôn mặt mẫu quấn lên hình trụ rồi quay đi [deg] độ. Hình vuông, mặt rộng chừng 1/5 hình.
Float32List _turned(double deg, {double du = 0, double dv = 0}) {
  final a = deg * math.pi / 180, f = _flat, mid = (f.u(234) + f.u(454)) / 2, r = (f.u(454) - f.u(234)) / 2 / .95, k = .2 / (2 * r * .95);
  final out = Float32List(478 * 2);
  for (var i = 0; i < 478; i++) {
    final x = ((f.u(i) - mid) / r).clamp(-1.0, 1.0), phi = math.asin(x);
    // Mũi nhô ra trước.
    final out1 = i == 1 ? 1.15 * .95 / math.cos(0) : 1.0;
    out[i * 2] = .5 + du + r * k * (i == 1 ? out1 * math.sin(a) : math.sin(phi + a) - .31 * math.sin(a));
    out[i * 2 + 1] = .5 + dv + (f.v(i) - f.v(1)) * k;
  }
  return out;
}

BeautyTrack _track(Map<int, Float32List> face, int n, {Set<int> cuts = const {}}) {
  final t = BeautyTrack();
  t.people.add(face);
  t.bodies.add({});
  t.covers.add({});
  t.tones.add({for (final i in face.keys) i: 150});
  t.seen.addAll([for (var i = 0; i < n; i++) i]);
  t.cuts.addAll(cuts);
  return t;
}

void main() {
  test('đo góc quay đúng cả khi quay hẳn sang bên', () {
    for (var d = -85.0; d <= 85; d += 5) {
      expect(FaceInfo(_turned(d), 1).turn(1) * 180 / math.pi, closeTo(d, 16), reason: '$d độ');
    }
  });

  test('quay ngang rồi mất dấu nửa giây: dáng mặt giữ nguyên mức, chỗ đứng trôi êm', () {
    double deg(int i) => 85 * math.sin(math.pi * i / 40);
    final t = _track({for (var i = 0; i <= 40; i++) if (i < 16 || i > 24) i: _turned(deg(i), du: i * .004)}, 41);
    FaceAt? was;
    for (var n = 0; n <= 80; n++) {
      final f = t.face(0, n / 30, 1);
      expect(f, isNotNull, reason: 'hình $n');
      expect(f!.shape, 1, reason: 'hình $n');
      if (was != null) {
        expect((f.face.u(152) - was.face.u(152)).abs(), lessThan(.02), reason: 'cằm nhảy ở hình $n');
        expect((f.paint - was.paint).abs(), lessThan(.35), reason: 'phấn bật tắt ở hình $n');
      }
      was = f;
    }
  });

  test('mất hẳn thì tan dần, không tắt phụt', () {
    final t = _track({for (var i = 0; i <= 20; i++) i: _turned(0, du: i * .003)}, 60);
    var was = 1.0;
    for (var n = 30; n < 80; n++) {
      final k = t.face(0, n / 30, 1)?.shape ?? 0;
      expect(was - k, lessThan(.15), reason: 'hình $n');
      expect(k, lessThanOrEqualTo(was + 1e-9));
      was = k;
    }
    expect(was, 0);
  });

  test('chuyển cảnh: đủ mức tới tận hình cuối, không lem sang cảnh sau', () {
    // Cảnh sau bắt đầu ở hình lẻ 41, giữa hai khung đã xem 20 và 21.
    final t = _track({for (var i = 0; i <= 20; i++) i: _turned(0)}, 60, cuts: {41});
    expect(t.face(0, 40 / 30, 1)!.shape, 1);
    expect(t.face(0, 40 / 30, 1)!.paint, 1);
    expect(t.face(0, 41 / 30, 1), isNull);
    // Hai cảnh cùng một người, đứng hai chỗ: mỗi cảnh dùng đúng chỗ của mình.
    final z = _track({for (var i = 0; i <= 40; i++) i: _turned(0, du: i > 20 ? .25 : 0)}, 41, cuts: {41});
    expect(z.face(0, 40 / 30, 1)!.face.u(1), closeTo(.5, .01));
    expect(z.face(0, 41 / 30, 1)!.face.u(1), closeTo(.75, .01));
  });

  test('thoáng thấy vài khung thì không phải là người', () {
    expect(_track({5: _turned(0), 6: _turned(0)}, 60).face(0, 5 / 15, 1), isNull);
  });

  test('mất dấu mà chỗ đoán trùng người đang thấy thật thì không nắn chồng hai lần', () {
    // Người 0 thấy ở khung 5–8 và 18–21; giữa chừng ngay chỗ đó là người 1 đang thấy thật.
    Map<int, Float32List> on(int a, int b, double du) => {for (var i = a; i <= b; i++) i: _turned(0, du: du)};
    BeautyTrack both(double du) => _track({...on(5, 8, 0), ...on(18, 21, 0)}, 30)
      ..people.add(on(9, 17, du))
      ..bodies.add({})
      ..covers.add({})
      ..tones.add({});
    for (var i = 10; i <= 16; i++) {
      final t = i / BeautyTrack.rate;
      expect(both(0).face(0, t, 1), isNull, reason: 'khung $i');
      expect(both(0).face(1, t, 1)!.shape, 1, reason: 'khung $i');
      expect(both(.45).face(0, t, 1)!.shape, 1, reason: 'người kia đứng xa thì vẫn nối liền, khung $i');
    }
  });

  test('hỏi ai có dáng khi chưa dò dáng: chưa có ai, không lỗi', () {
    expect(_track({for (var i = 0; i <= 20; i++) i: _turned(0)}, 21).peopleIn(0, 1, 1, body: true), isEmpty);
  });

  test('gói lại, mở ra vẫn còn độ sáng và chỗ chuyển cảnh', () {
    final t = _track({for (var i = 0; i <= 20; i++) i: _turned(0)}, 21, cuts: {9, 30}), z = BeautyTrack()..unpack(t.pack());
    expect(z.cuts, t.cuts);
    expect(z.tones.single, t.tones.single);
  });

  test('khung mẫu lấy đủ góc: thẳng, trái, phải', () {
    final t = _track({for (var i = 0; i <= 60; i++) i: _turned(38 * math.sin(i / 60 * 2 * math.pi))}, 61);
    final turns = [for (final i in t.looksOf(0, 1)) FaceInfo(t.people[0][i]!, 1).turn(1)];
    expect(turns.first.abs(), lessThan(.15));
    expect(turns.any((a) => a > .4), isTrue, reason: '$turns');
    expect(turns.any((a) => a < -.4), isTrue, reason: '$turns');
  });

  test('nắn mặt đổi dần theo góc quay, tới 45 độ vẫn còn rõ', () {
    for (final k in faceShapeKeys) {
      double? was, front;
      for (var d = 0.0; d <= 100; d += 2) {
        final w = Warp.of({'shape.$k': 100}, Analysis(faces: [FaceInfo(_turned(d), 1)]), 400, 400, step: 2);
        var m = 0.0;
        for (var y = 80.0; w != null && y < 330; y += 6) {
          for (var x = 80.0; x < 330; x += 6) {
            final (sx, sy) = w.source(x, y);
            expect(sx.isFinite && sy.isFinite, isTrue);
            m = math.max(m, math.sqrt((sx - x) * (sx - x) + (sy - y) * (sy - y)));
          }
        }
        front ??= m;
        if (was != null) expect((m - was).abs(), lessThan(front * .22 + .15), reason: '$k nhảy ở $d độ: $was → $m');
        if (d == 44) expect(m, greaterThan(front * .4), reason: '$k ở 45 độ: $m so với $front');
        was = m;
      }
      expect(was!, lessThan(front! * .2 + .1), reason: '$k phải tan hết khi quay hẳn đi');
    }
  });
}
