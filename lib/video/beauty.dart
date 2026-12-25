import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../engine/ai/face_mesh.dart';
import '../engine/ai/head.dart';
import '../engine/ai/makeup.dart';
import '../engine/ai/matte.dart';
import '../engine/ai/models.dart';
import '../engine/ai/people.dart';
import '../engine/ai/raster.dart';
import '../engine/ai/reshape.dart';
import '../engine/ai/skin.dart' show suggestShape;
import '../engine/ai/spatial.dart';
import '../engine/ai/suggest.dart';
import '../engine/ai/vision.dart';
import '../engine/image_io.dart';
import '../engine/pipeline.dart';
import 'backdrop.dart';
import 'ffmpeg.dart';
import 'frames.dart';
import 'media.dart';
import '../widgets/beauty_desk.dart' show headBox, headCrop;
import '../widgets/text_layer.dart' show toUiImage;

/// Trang điểm và nắn dáng cho video.
/// Cả clip được xem qua một lần để biết mặt, dáng người ở đâu theo thời gian (chỉ lưu tọa độ và độ sáng của da).
/// Mỗi người có vài khung mẫu lấy từ khắp clip: nhìn thẳng, quay hai bên, nhắm mắt, há miệng, chỗ sáng chỗ tối. Lớp son
/// phấn tính trên từng khung mẫu bằng đúng bộ trang điểm của ảnh, rồi lúc phát và lúc xuất chip đồ họa trộn những lớp
/// giống khung đang xem nhất và dán theo lưới khuôn mặt. Kéo thanh là thấy ngay, máy không phải tính lại từng khung.

bool beautyOn(ParamMap p) => makeupOn(p) || faceShapeOn(p) || bodyShapeOn(p);
bool needsFaces(ParamMap p) => makeupOn(p) || faceShapeOn(p);

/// Cần biết gì về người trong clip. Mặt thì luôn cần: nhờ nó mới biết dáng nào là của ai.
class BeautyNeed {
  const BeautyNeed({this.cover = false, this.body = false, this.edge = false});
  BeautyNeed.of(ParamMap p) : this(cover: makeupOn(p), body: bodyShapeOn(p), edge: edgeShapeOn(p));

  /// Tóc, tay che mặt (cho son phấn).
  final bool cover;
  final bool body;

  /// Viền đầu, để nắn đầu mà nền đứng yên.
  final bool edge;
}

/// Mỗi khung hình đã giải mã nhớ mình ở giây thứ mấy của clip. Ảnh tĩnh là 0. Không có = hình nhỏ tạm, không vẽ gì lên.
final _frameTime = Expando<double>();
void stampFrame(ui.Image im, double t) => _frameTime[im] = t;
double? frameTimeOf(ui.Image im) => _frameTime[im];

// ───────────────────────── Vị trí mặt, dáng theo thời gian ─────────────────────────

class _Pose {
  _Pose(this.pts, this.mask, this.mw, this.mh);
  final Float32List pts;
  final Uint8List mask;
  final int mw, mh;
}

/// Khuôn mặt ở một thời điểm: nắn được tới đâu, phủ phấn được tới đâu (0..1).
class FaceAt {
  FaceAt(this.face, this.shape, this.paint);
  final FaceInfo face;
  final double shape, paint;
}

/// Nét mặt và ánh sáng lúc đó, đã chia theo mức khác biệt dễ nhận ra: quay ngang, há miệng, mở mắt, độ sáng.
typedef Look = (double, double, double, double);
double _apart(Look a, Look b) => math.sqrt(math.pow(a.$1 - b.$1, 2) + math.pow(a.$2 - b.$2, 2) + math.pow(a.$3 - b.$3, 2) + math.pow(a.$4 - b.$4, 2));

class BeautyTrack {
  /// Xem một khung rồi bỏ một khung: 15 lần mỗi giây.
  static const every = 2;
  static const rate = videoFps / every;

  /// Mỗi người: số thứ tự khung đã xem → 478 điểm (u, v).
  final people = <Map<int, Float32List>>[];
  final seen = <int>{};

  /// Dáng của mỗi người, cùng số thứ tự với [people].
  final bodies = <Map<int, _Pose>>[];
  final posed = <int>{};

  /// Phần mặt không bị tóc, tay che ở mỗi đỉnh lưới (0..255); rỗng = thấy trọn.
  final covers = <Map<int, Uint8List>>[];
  final covered = <int>{};

  /// Viền đầu của từng người theo khung, và những khung đã dò viền.
  final edges = <Map<int, HeadEdge>>[];
  final edged = <int>{};

  /// Nền phía sau đầu, để bù chỗ đầu vừa nhường ra.
  final backdrop = Backdrop();

  /// Mọi người trong từng khung đã tách khỏi nền, những khung đã tách, và nền chung phía sau họ: nắn dáng mà cảnh vật đứng yên.
  final cutouts = <int, Cutout>{};
  final matted = <int>{};
  final ground = Backdrop()..add();

  /// Độ sáng của da ở mỗi khung (0..255), để lớp phấn sáng tối theo cảnh.
  final tones = <Map<int, int>>[];

  /// Những hình (số thứ tự hình của clip) mở đầu một cảnh khác.
  final cuts = <int>{};

  /// Mất dấu trong chừng này khung (0,8 giây) thì nối liền hai đầu, hiệu ứng không bị bật về hình gốc.
  static const bridge = 12;

  bool get hasPose => bodies.any((m) => m.isNotEmpty);

  int _newcomer() {
    people.add({});
    bodies.add({});
    covers.add({});
    edges.add({});
    backdrop.add();
    tones.add({});
    return people.length - 1;
  }

  /// Các khung quanh [x] dùng để làm mượt, dừng lại ở chỗ hình nhảy (chuyển cảnh trong clip).
  List<int> _near(double x, bool Function(int i) has, double Function(int a, int b) jump) {
    final lo = x.floor(), n = (x * every).round(), start = has(lo) && !_cut(lo * every, n) ? lo : (has(lo + 1) && !_cut(n, lo * every + every) ? lo + 1 : null);
    if (start == null) return const [];
    final out = [start];
    for (final dir in const [-1, 1]) {
      for (var k = 1; k <= 4; k++) {
        final i = start + dir * k;
        if (!has(i) || _cut(math.min(i, i - dir) * every, math.max(i, i - dir) * every) || jump(i, i - dir) > .45) break;
        out.add(i);
      }
    }
    return out;
  }

  /// Trọng số làm mượt quanh [x]: khớp đường thẳng nên chuyển động đều không bị trễ.
  static List<double> _weights(double x, List<int> at, double sigma) {
    var s0 = 0.0, s1 = 0.0, s2 = 0.0;
    final w = [for (final i in at) math.exp(-(i - x) * (i - x) / (2 * sigma * sigma))];
    for (var k = 0; k < at.length; k++) {
      final d = at[k] - x;
      s0 += w[k];
      s1 += w[k] * d;
      s2 += w[k] * d * d;
    }
    final det = s0 * s2 - s1 * s1;
    return [for (var k = 0; k < at.length; k++) det.abs() < 1e-6 * s0 * s0 ? w[k] / s0 : w[k] * (s2 - s1 * (at[k] - x)) / det];
  }

  static double _moved(Float32List a, Float32List b, int mid, int l, int r, int stride) {
    final w = math.sqrt(math.pow(a[l * stride] - a[r * stride], 2) + math.pow(a[l * stride + 1] - a[r * stride + 1], 2));
    return math.sqrt(math.pow(a[mid * stride] - b[mid * stride], 2) + math.pow(a[mid * stride + 1] - b[mid * stride + 1], 2)) / math.max(1e-4, w);
  }

  static Float32List _blend(List<Float32List> v, List<double> w) {
    final out = Float32List(v.first.length);
    for (var k = 0; k < v.length; k++) {
      final a = v[k], m = w[k];
      for (var i = 0; i < out.length; i++) {
        out[i] += a[i] * m;
      }
    }
    return out;
  }

  /// Giữa hình thứ [a] và [b] của clip có chuyển cảnh không.
  bool _cut(int a, int b) => cuts.isNotEmpty && cuts.any((c) => c > a && c <= b);

  FaceInfo _smooth(Map<int, Float32List> m, double x) {
    double jump(int a, int b) => _moved(m[a]!, m[b]!, 1, 454, 234, 2);
    final at = _near(x, m.containsKey, jump);
    var speed = 0.0;
    for (final i in at.skip(1)) {
      if ((i - at.first).abs() == 1) speed = math.max(speed, jump(i, at.first));
    }
    return FaceInfo(_blend([for (final i in at) m[i]!], _weights(x, at, 1.3 - .75 * smoothstep(.01, .08, speed))), 1);
  }

  /// Đầu của [who] ở đâu theo bộ dò dáng (thấy cả khi quay lưng), để kéo mặt đi theo lúc không dò được mặt.
  (double, double)? _head(int who, double x) {
    final m = bodies[who], a = x.floor(), p = m[a], q = m[a + 1] ?? p;
    if (p == null) return null;
    final k = x - a;
    var u = 0.0, v = 0.0;
    for (final i in const [0, 2, 5, 7, 8]) {
      u += (p.pts[i * 3] * (1 - k) + q!.pts[i * 3] * k) / 5;
      v += (p.pts[i * 3 + 1] * (1 - k) + q.pts[i * 3 + 1] * k) / 5;
    }
    return (u, v);
  }

  /// Mặt của người [who] ở giây [t]. Quay ngang, cúi xuống hay bị khuất chốc lát thì vẫn nối liền; mất hẳn mới tan dần.
  FaceAt? face(int who, double t, double aspect) {
    if (who >= people.length) return null;
    final m = people[who], x = t * rate;
    // Thoáng thấy vài khung rồi thôi thường là dò nhầm.
    if (m.isEmpty || m.length < math.min(4, seen.length)) return null;
    final lo = x.floor(), n = (x * every).round();
    int? a, b;
    for (var i = lo; i > lo - bridge && a == null && !_cut(i * every, n); i--) {
      if (m.containsKey(i)) a = i;
    }
    for (var i = lo + 1; i <= lo + bridge && b == null && !_cut(n, i * every); i++) {
      if (m.containsKey(i)) b = i;
    }
    if (a == null && b == null) return null;
    FaceAt out(FaceInfo f, double shape, double paint) => FaceAt(f, shape, paint * (1 - smoothstep(.95, 1.3, f.turn(aspect).abs())));
    if (a != null && b != null && b - a > bridge) (x - a < b - x) ? b = null : a = null;
    if (a != null && (x - a < 1e-6 || b == a + 1)) return out(_smooth(m, x), 1, 1);
    if (a != null && b != null && _moved(m[a]!, m[b]!, 1, 454, 234, 2) > 1.2 && (_head(who, a * 1.0) == null || _head(who, b * 1.0) == null)) (x - a < b - x) ? b = null : a = null;

    final now = _head(who, x);
    // Đầu đã dời bao xa kể từ khung [i].
    (double, double)? went(int i) {
      final was = _head(who, i.toDouble());
      return was == null || now == null ? null : (now.$1 - was.$1, now.$2 - was.$2);
    }

    FaceInfo at(int i, double du, double dv) {
      final p = Float32List.fromList(_smooth(m, i.toDouble()).pts);
      for (var k = 0; k < p.length; k += 2) {
        p[k] += du;
        p[k + 1] += dv;
      }
      return FaceInfo(p, 1);
    }

    if (a != null && b != null) {
      final k = (x - a) / (b - a), s = k * k * (3 - 2 * k), p = went(a), q = went(b), body = p != null && q != null;
      final f = at(a, body ? p.$1 : 0, body ? p.$2 : 0), g = at(b, body ? q.$1 : 0, body ? q.$2 : 0);
      // Khuất lâu thì phấn tạm lui (không biết chắc mắt môi ở đâu), dáng mặt vẫn giữ.
      final far = math.min(x - a, b - x);
      final pts = _blend([f.pts, g.pts], [1 - s, s]), alone = _alone(who, pts, x);
      return alone <= .01 ? null : out(FaceInfo(pts, 1), alone, alone * (b - a <= 4 ? 1 : 1 - smoothstep(.6, 4.5, far)));
    }
    final i = a ?? b!, dir = a == null ? -1 : 1, d = (x - i).abs();
    // Chưa xem tới thì chưa biết là mất dấu.
    final gone = seen.contains(i + dir);
    var (du, dv) = went(i) ?? (0.0, 0.0);
    if (now == null && m[i - dir] != null) {
      // Không có gì để bám: trôi tiếp theo đà rồi chậm dần.
      final p = m[i]!, q = m[i - dir]!, ease = (1 - math.exp(-d * .5)) / .5;
      du = (p[2] - q[2]) * ease;
      dv = (p[3] - q[3]) * ease;
    }
    final f = at(i, du, dv), alone = _alone(who, f.pts, x), shape = alone * (gone ? 1 - smoothstep(1, now == null ? 7 : 11, d) : 1.0);
    return shape <= .01 ? null : out(f, shape, alone * (gone ? 1 - smoothstep(.6, 4.5, d) : 1));
  }

  /// Da của [who] sáng cỡ nào ở giây [t], lấy êm quanh đó.
  double? tone(int who, double t) {
    final m = tones[who], x = t * rate, n0 = (x * every).round();
    var s = 0.0, n = 0.0;
    for (var i = x.floor() - 5; i <= x.floor() + 6; i++) {
      final v = m[i];
      if (v == null || _cut(math.min(i * every, n0), math.max(i * every, n0))) continue;
      final w = math.exp(-(i - x) * (i - x) / 8);
      s += v * w;
      n += w;
    }
    return n < 1e-4 ? null : s / n;
  }

  /// Nét mặt [f] của [who] ở giây [t].
  Look look(int who, FaceInfo f, double t, double aspect) {
    double d(int a, int b) => math.sqrt(math.pow((f.u(a) - f.u(b)) * aspect, 2) + math.pow(f.v(a) - f.v(b), 2));
    final wide = math.max(1e-6, f.span(aspect)), light = math.log(math.max(8, tone(who, t) ?? 128)) / .4;
    return (f.turn(aspect) / .38, d(13, 14) / wide / .11, (d(159, 145) + d(386, 374)) / wide / .075, light);
  }

  /// Các khung mẫu của [who], từ khắp clip: đầu tiên là khung rõ mặt nhất, sau đó là những khung khác nó nhất mà vẫn rõ.
  List<int> looksOf(int who, double aspect, {int most = 4}) {
    final best = bestOf(who, aspect);
    if (best == null) return const [];
    final m = people[who], keys = m.keys.toList()..sort(), hop = math.max(1, keys.length ~/ 90);
    final all = <int, (Look, double)>{};
    for (var k = 0; k < keys.length; k += hop) {
      final i = keys[k], f = FaceInfo(m[i]!, 1);
      if (f.turn(aspect).abs() > .72) continue;
      all[i] = (look(who, f, i / rate, aspect), _clear(who, i, aspect));
    }
    final top = _clear(who, best, aspect), out = [best], got = [look(who, FaceInfo(m[best]!, 1), best / rate, aspect)];
    while (out.length < most) {
      int? next;
      var far = .95;
      for (final e in all.entries) {
        if (e.value.$2 < top * .5) continue;
        final d = got.map((g) => _apart(g, e.value.$1)).reduce(math.min) * math.min(1, math.sqrt(e.value.$2 / math.max(1e-9, top)));
        if (d > far) {
          far = d;
          next = e.key;
        }
      }
      if (next == null) break;
      out.add(next);
      got.add(all[next]!.$1);
    }
    return out;
  }

  /// Khung [i] thấy mặt [who] rõ cỡ nào: to, nằm trọn trong hình, không bị che.
  double _clear(int who, int i, double aspect) {
    final f = FaceInfo(people[who][i]!, 1);
    // Mặt bị mép khung cắt mất một phần thì lớp phấn tính ra cũng thiếu phần đó.
    var out = 0;
    for (final k in faceOval) {
      if (f.u(k) < 0 || f.u(k) > 1 || f.v(k) < 0 || f.v(k) > 1) out++;
    }
    final by = covers[who][i], open = by == null || by.isEmpty ? 1.0 : by.reduce((a, b) => a + b) / (255 * by.length);
    return math.pow(1 - out / faceOval.length, 6) * math.sqrt(f.span(aspect)) * open * open;
  }

  /// Các khung nhìn thẳng, miệng khép của [who] trong cả clip, để đo tỉ lệ khuôn mặt.
  List<FaceInfo> straight(int who, double aspect, [int most = 60]) {
    final all = [
      for (final p in people[who].values)
        if (FaceInfo(p, 1) case final f when f.turn(aspect).abs() < .2 && look(who, f, 0, aspect).$2 < .6) f,
    ];
    final hop = math.max(1, all.length ~/ most);
    return [for (var i = 0; i < all.length; i += hop) all[i]];
  }

  /// Mặt của [who] ở giây [t] bị che chỗ nào, theo đỉnh lưới 0..1. Null = thấy trọn.
  Float32List? cover(int who, double t) {
    final m = covers[who], x = t * rate, a = x.floor();
    // Lấy mẫu thưa nên tìm hai mốc gần nhất hai bên.
    int? lo, hi;
    for (var i = a; i > a - 4 && lo == null; i--) {
      if (m.containsKey(i)) lo = i;
    }
    for (var i = a + 1; i < a + 5 && hi == null; i++) {
      if (m.containsKey(i)) hi = i;
    }
    lo ??= hi;
    hi ??= lo;
    if (lo == null || m[lo]!.isEmpty && m[hi]!.isEmpty) return null;
    final p = m[lo]!, q = m[hi]!, k = hi == lo ? 0.0 : (x - lo) / (hi! - lo);
    return Float32List.fromList([for (var i = 0; i < meshPoints; i++) ((p.isEmpty ? 255 : p[i]) * (1 - k) + (q.isEmpty ? 255 : q[i]) * k) / 255]);
  }

  /// Viền đầu của [who] ở giây [t], lấy êm qua vài khung quanh đó.
  /// Null = chưa dò, hoặc chỗ đứng của đầu chỉ là đoán: khi đó nắn không tách lớp, còn hơn cắt lệch đầu.
  HeadEdge? edge(int who, double t, double aspect) {
    final m = edges[who], x = t * rate, n = (x * every).round(), at = x.round();
    List<int> about(int mid, int from, int far) => [
          for (var i = mid - far; i <= mid + far; i++)
            if (m.containsKey(i) && !_cut(math.min(i * every, from), math.max(i * every, from))) i,
        ];
    final near = about(at, n, 4)..sort((a, b) => (a - x).abs().compareTo((b - x).abs()));
    if (near.isEmpty || (near.first - x).abs() > 2.5) return null;
    HeadEdge calm(int i) => (_calm[who] ??= {})[i] ??= HeadEdge.middle([
          for (final k in about(i, i * every, 2))
            if (m[k]!.fit(m[i]!) case (final a, final b, final c)) m[k]!.moved(a, b, c),
        ]);
    final from = near.where((i) => i <= x).firstOrNull, to = near.where((i) => i >= x).firstOrNull;
    if (from == null || to == null || from == to) return calm(near.first);
    // Giữa hai khung đã xem: viền đi theo cái đầu thật (khớp hai viền với nhau), không đi theo tâm khuôn mặt vốn hay rung.
    HeadFrame? frame(double at) => switch (face(who, at / rate, aspect)) { final f? => HeadFrame(f.face, aspect * 1000, 1000), _ => null };
    final p = calm(from), q = calm(to), k = (x - from) / (to - from), fa = frame(from.toDouble()), fb = frame(to.toDouble()), fx = frame(x);
    if (fa == null || fb == null || fx == null) return k < .5 ? p : q;
    final fs = fx.fs;
    final (_, b, c) = p.fit(q);
    (double, double) turn(HeadFrame f, double b, double c) {
      final (x0, y0) = f.at(0, 1);
      final (x1, y1) = f.at(math.pi / 2, 1);
      return ((x0 - f.cx) * b + (x1 - f.cx) * c, (y0 - f.cy) * b + (y1 - f.cy) * c);
    }

    // Đầu ở khung sau nằm đâu, và lúc này phải nằm đâu so với tâm khuôn mặt lúc này.
    final (gx, gy) = turn(fb, b * fb.fs, c * fb.fs);
    final ox = fa.cx + (fb.cx + gx - fa.cx) * k - fx.cx, oy = fa.cy + (fb.cy + gy - fa.cy) * k - fx.cy;
    final (ex, ey) = fx.at(0, 1);
    final (sx, sy) = fx.at(math.pi / 2, 1);
    final u = (ox * (ex - fx.cx) + oy * (ey - fx.cy)) / fs, v = (ox * (sx - fx.cx) + oy * (sy - fx.cy)) / fs;
    return HeadEdge.mix([(p.moved(0, 0, 0, fa.fs / fs).moved(0, u, v), 1 - k), (q.moved(0, -b, -c, fb.fs / fs).moved(0, u, v), k)]);
  }

  /// Ở mẫu [x] nên dùng nền thật tới đâu (0..1). Chỗ bắt đầu có nền và chỗ hết nền giữa cảnh thì chuyển dần, không bật cái một.
  double backed(int who, double x) {
    return _lasting(x, (i) => backdrop.has(who, i), (i) => edged.contains(i) && people[who].containsKey(i));
  }

  /// Như [backed] cho nền sau cả người.
  double grounded(double x) => _lasting(x, (i) => cutouts.containsKey(i) && ground.has(0, i), (i) => matted.contains(i) && bodies.any((m) => m.containsKey(i)));

  double _lasting(double x, bool Function(int i) on, bool Function(int i) known) {
    int? a, b;
    for (var i = x.floor(); i > x - 3 && a == null; i--) {
      if (on(i)) a = i;
    }
    for (var i = x.ceil(); i < x + 3 && b == null; i++) {
      if (on(i)) b = i;
    }
    if (a == null && b == null) return 0;
    const soft = 6;
    var k = 1.0;
    for (final dir in const [-1, 1]) {
      final from = (dir < 0 ? a : b) ?? (dir < 0 ? b! : a!);
      if (_cut(math.min(from * every, (x * every).round()), math.max(from * every, (x * every).round()))) continue;
      var end = from, miss = 0;
      for (var i = from + dir; (i - x).abs() < soft + 3 && miss < 3; i += dir) {
        if (_cut(math.min(end, i) * every, math.max(end, i) * every)) {
          miss = -1;
          break;
        }
        if (on(i)) {
          end = i;
          miss = 0;
        } else {
          miss++;
        }
      }
      // Hết nền mà mặt vẫn còn đó. Mẫu liền kề có thể chỉ là được bỏ qua vì đầu đứng yên, và hết đoạn đã dò thì không phải hết nền.
      if (miss >= 3 && known(end + dir * 2) | known(end + dir * 3)) k = math.min(k, smoothstep(0, soft - 1, (end - x) * dir));
    }
    return k;
  }

  /// Hoàn thiện nền sau đầu cho đoạn vừa dò.
  Future<void> develop() async {
    // Trọn cảnh = trước đó và sau đó là chỗ chuyển cảnh, hoặc hết phần đã dò.
    bool whole(int a, int b) {
      bool ends(int from, int dir) => [for (var i = from + dir; (i - from).abs() < 4; i += dir) i].any((i) => _cut(math.min(from, i) * every, math.max(from, i) * every) || !seen.contains(i));
      return ends(a, -1) && ends(b, 1);
    }

    await backdrop.develop(whole);
    await ground.develop(whole);
    _calm.clear();
  }

  final _opened = <int, Person>{};
  Person _open(int i) {
    final p = _opened.remove(i) ?? cutouts[i]!.open();
    if (_opened.length > 5) _opened.remove(_opened.keys.first);
    return _opened[i] = p;
  }

  /// Người ở đâu trong hình lúc [t]: hỏi một điểm (0..1), trả về độ chắc và bản nới rộng, kèm tâm. Giữa hai khung đã xem thì đi theo thân mỗi người.
  ((double, double) Function(double u, double v), (double, double))? crowd(double t) {
    final x = t * rate, n = (x * every).round();
    int? near(int from, int dir) {
      for (var i = from; (i - x).abs() < 3; i += dir) {
        if (_cut(math.min(i * every, n), math.max(i * every, n))) return null;
        if (cutouts.containsKey(i)) return i;
      }
      return null;
    }

    final a = near(x.floor(), -1), b = near(x.ceil(), 1);
    if (a == null && b == null) return null;
    final from = a ?? b!, to = b ?? a!, k = from == to ? 0.0 : (x - from) / (to - from), p = _open(from);
    if (k < .01) return ((u, v) => (p.at(u, v), p.near(u, v)), p.mid);
    final q = _open(to), went = <(double, double, double, double)>[];
    for (final m in bodies) {
      if ((m[from], m[to]) case (final f?, final g?)) {
        double mean(_Pose s, int c) => [for (final i in const [11, 12, 23, 24]) s.pts[i * 3 + c]].fold(0.0, (s, v) => s + v) / 4;
        final (fx, fy, gx, gy) = (mean(f, 0), mean(f, 1), mean(g, 0), mean(g, 1));
        went.add((fx + (gx - fx) * k, fy + (gy - fy) * k, gx - fx, gy - fy));
      }
    }
    return (
      (u, v) {
        var dx = 0.0, dy = 0.0, low = double.infinity;
        for (final (mx, my, wx, wy) in went) {
          final d = (mx - u) * (mx - u) + (my - v) * (my - v);
          if (d < low) (low, dx, dy) = (d, wx, wy);
        }
        final (u0, v0, u1, v1) = (u - dx * k, v - dy * k, u + dx * (1 - k), v + dy * (1 - k));
        return (p.at(u0, v0) * (1 - k) + q.at(u1, v1) * k, math.max(p.near(u0, v0), q.near(u1, v1)));
      },
      (p.mid.$1 + (q.mid.$1 - p.mid.$1) * k, p.mid.$2 + (q.mid.$2 - p.mid.$2) * k)
    );
  }

  /// Người [who] có được thấy mặt cả trước lẫn sau mẫu [x], trong cùng một cảnh.
  bool _between(int who, double x) {
    final m = people[who], n = (x * every).round();
    bool any(int from, int dir) {
      for (var i = from; (i - x).abs() <= bridge; i += dir) {
        if (_cut(math.min(i * every, n), math.max(i * every, n))) return false;
        if (m.containsKey(i)) return true;
      }
      return false;
    }

    return any(x.floor(), -1) && any(x.ceil(), 1);
  }

  final _calm = <int, Map<int, HeadEdge>>{};

  /// Độ sáng từng vùng của mẫu vừa xem.
  (int, Float32List)? _lit;

  /// Đèn chớp giữa hai mẫu thì xem thêm khung ở giữa: nó giống mẫu trước hay mẫu sau. Nhờ vậy nền lót sáng tối đúng nhịp đèn.
  Future<void> _watch(int i, RgbaImage im, Future<RgbaImage?> Function(int n)? frame) async {
    final light = lightMap(im), before = _lit?.$1 == i - 1 ? _lit!.$2 : null;
    _lit = (i, light);
    if (before == null || !lightJump(before, light)) return;
    var side = .5;
    if (await frame?.call(i * every - 1) case final half?) {
      final mid = lightMap(half);
      var top = 0.0, low = 1e-6;
      for (var k = 0; k < mid.length; k++) {
        final d = light[k] - before[k];
        top += d * (mid[k] - before[k]);
        low += d * d;
      }
      side = (top / low).clamp(0.0, 1.0);
    }
    backdrop.flash[i] = ground.flash[i] = (side * 100).round();
  }

  /// Độ sáng trung bình của khung hình chia 6 x 6 ô.
  static Float32List lightMap(RgbaImage im) {
    const n = 6;
    final sum = Float32List(n * n), many = Float32List(n * n), step = math.max(1, im.width ~/ 120);
    for (var y = 0; y < im.height; y += step) {
      for (var x = 0; x < im.width; x += step) {
        final o = (y * im.width + x) * 4, k = y * n ~/ im.height * n + x * n ~/ im.width;
        sum[k] += .3 * im.pixels[o] + .59 * im.pixels[o + 1] + .11 * im.pixels[o + 2];
        many[k]++;
      }
    }
    for (var k = 0; k < sum.length; k++) {
      sum[k] /= math.max(1, many[k]);
    }
    return sum;
  }

  /// Ánh sáng nhảy hẳn sang mức khác: nhiều ô cùng sáng lên, hoặc cùng tối đi. Vật chạy ngang thì chỗ sáng chỗ tối nên không tính.
  static bool lightJump(Float32List a, Float32List b) {
    var up = 0, down = 0;
    for (var k = 0; k < a.length; k++) {
      final d = (b[k] + 8) / (a[k] + 8);
      if (d > 1.08) up++;
      if (d < 1 / 1.08) down++;
    }
    return math.max(up, down) > a.length * .2 && math.max(up, down) > 3 * math.min(up, down);
  }

  /// Dò viền đầu ở khung [i] theo đúng chỗ mặt đang ở lúc đó, kể cả khi mặt chỉ được nối từ hai khung hai bên.
  Future<void> _trace(int i, RgbaImage im) async {
    final aspect = im.width / im.height;
    for (var who = 0; who < people.length; who++) {
      final f = face(who, i / rate, aspect), m = edges[who];
      // Vừa mất dấu mặt: đầu còn được nắn thêm một lúc rồi mới tan, nên viền và nền cũng phải đi tiếp.
      if (f == null || !_between(who, i.toDouble()) && f.shape < .05) continue;
      // Đầu đứng yên thì cách một khung dò một lần, trừ lúc đèn chớp: bỏ qua là nền lót vẫn mang độ sáng cũ.
      if (!backdrop.flash.containsKey(i) && i.isOdd && m.containsKey(i - 1) && face(who, (i - 1) / rate, aspect) != null) {
        final was = face(who, (i - 1) / rate, aspect)!.face;
        if ((was.turn(aspect) - f.face.turn(aspect)).abs() < .05 && _moved(was.pts, f.face.pts, 1, 454, 234, 2) < .06) continue;
      }
      final parts = await AiModels.instance.faceParts(im, f.face), v = parts.edge(f.face, im);
      if (v == null) {
        Backdrop.trace?.call('$who:$i không thấy viền');
        continue;
      }
      // Mặt không thấy rõ, chỗ đứng chỉ là đoán: viền phải giống lúc thấy rõ gần đó thì mới tin.
      if (!people[who].containsKey(i)) {
        final near = [for (final k in m.keys) if ((k - i).abs() <= bridge && people[who].containsKey(k)) k]..sort((a, b) => (a - i).abs().compareTo((b - i).abs()));
        if (near.isEmpty) continue;
        final (a, b, c) = v.fit(m[near.first]!);
        if (v.moved(a, b, c).unlike(m[near.first]!) > .16) continue;
      }
      m[i] = v;
      final w = im.width.toDouble(), h = im.height.toDouble();
      HeadLayer layer(FaceInfo f, HeadEdge e) => HeadLayer(e, HeadFrame(f, w, h), f, w, h);
      final others = [
        for (var o = 0; o < people.length; o++)
          if (o != who)
            if (face(o, i / rate, aspect) case final g?)
              if (edges[o][i] ?? edges[o][i - 1] case final e?) layer(g.face, e),
      ];
      final head = layer(f.face, v);
      double? far(double x, double y) => parts.look(x, y)?.$1;
      // Quầng sáng thật thì ở lại cả đoạn, đo nhầm chỉ thoáng qua: lấy giá trị giữa của mấy khung vừa rồi.
      final seen = _glows[who] ??= [];
      if (_since(i) == i) seen.clear();
      seen.add(HeadFocus.halo(im, head, far));
      if (seen.length > 9) seen.removeAt(0);
      final glow = (List.of(seen)..sort())[(seen.length - 1) ~/ 2];
      // Bộ dò đầu không biết vai áo, đồ đeo trên người: hỏi thêm bản tách cả người, kẻo chúng bị gom vào nền.
      final all = cutouts[i]?.open();
      double? bare(double x, double y) {
        final b = far(x, y);
        if (all == null) return b;
        final (angle, r) = head.m.polar(x, y);
        if (r < head.edge(angle).$1 + head.m.fs * .35) return b;
        return math.min(b ?? 1, 1 - smoothstep(.02, .2, all.near(x / w, y / h)));
      }

      Backdrop.trace?.call('quầng $who:$i ${glow.toStringAsFixed(2)}');
      await backdrop.follow(who, i, im, HeadFocus(im.width, im.height, head, others, bare, glow), _since(i), edge: v, hint: (from) => ground.between(0, from, i));
    }
    edged.add(i);
    _calm.clear();
  }

  /// Mẫu xa nhất trước [i] còn nối được: cùng cảnh, không quá lâu.
  final _glows = <int, List<double>>{};
  int _since(int i) {
    var far = i;
    while (far > 0 && i - far < bridge && !_cut((far - 1) * every, i * every)) {
      far--;
    }
    return far;
  }

  /// Dáng của người [who] ở giây [t] và độ chắc 0..1: tan dần khi sắp mất dấu để hình không giật.
  (PoseInfo, double)? body(int who, double t) {
    if (who >= bodies.length) return null;
    final poses = bodies[who], x = t * rate;
    final at = _near(x, poses.containsKey, (a, b) => _moved(poses[a]!.pts, poses[b]!.pts, 12, 11, 24, 3));
    // Mất dấu chốc lát thì nối liền hai đầu, mất hẳn mới tan dần.
    const gap = 9;
    if (at.isEmpty) {
      int? a, b;
      for (var i = x.floor(); i > x - gap && a == null; i--) {
        if (poses.containsKey(i)) a = i;
      }
      for (var i = x.ceil(); i < x + gap && b == null; i++) {
        if (poses.containsKey(i)) b = i;
      }
      if (a == null || b == null || b - a > gap || _cut(a * every, b * every) || _moved(poses[a]!.pts, poses[b]!.pts, 12, 11, 24, 3) > .6) return null;
      final p = poses[a]!, q = poses[b]!, k = (x - a) / (b - a), near = k < .5 ? p : q;
      return (PoseInfo(_blend([p.pts, q.pts], [1 - k, k]), Float32List.fromList([for (final v in near.mask) v / 255]), near.mw, near.mh), 1);
    }
    var fade = 1.0;
    for (final dir in const [-1, 1]) {
      for (var i = at.first; (i - at.first).abs() < 4; i += dir) {
        if (_cut(math.min(i, i - dir) * every, math.max(i, i - dir) * every)) break;
        if (poses.containsKey(i)) continue;
        if (posed.contains(i) && ![for (var k = 1; k < gap; k++) i + dir * k].any(poses.containsKey)) fade *= ((i - x) * dir / 2.5).clamp(0.0, 1.0);
        break;
      }
    }
    if (fade <= .01) return null;
    final pts = _blend([for (final i in at) poses[i]!.pts], _weights(x, at, 1.5));
    final a = poses[at.first]!, b = poses[at.first + (x >= at.first ? 1 : -1)] ?? a, k = b.mask.length == a.mask.length ? (x - at.first).abs().clamp(0.0, 1.0) : 0.0;
    final mask = Float32List(a.mask.length);
    for (var i = 0; i < mask.length; i++) {
      mask[i] = (a.mask[i] * (1 - k) + (k > 0 ? b.mask[i] * k : 0)) / 255;
    }
    return (PoseInfo(pts, mask, a.mw, a.mh), fade);
  }

  /// Chỗ trống trên đầu so với dưới chân, tính cho cả clip để khung hình không nhấp nhô: "Chân dài" lấy chỗ theo tỉ lệ này.
  double get room => _room ??= () {
        var head = 0.0, foot = 0.0;
        for (final p in bodies.expand((m) => m.values)) {
          final eye = (p.pts[2 * 3 + 1] + p.pts[5 * 3 + 1]) / 2, neck = (p.pts[11 * 3 + 1] + p.pts[12 * 3 + 1]) / 2;
          head += (eye - (neck - eye) * 1.1 - .03).clamp(0.0, 1.0);
          foot += (1 - math.max(p.pts[27 * 3 + 1], p.pts[28 * 3 + 1]) - .05).clamp(0.0, 1.0);
        }
        return head + foot < 1e-6 ? .5 : head / (head + foot);
      }();
  double? _room;

  /// Những người chỉnh được trong đoạn [from]..[to], từ trái sang phải.
  List<int> peopleIn(double from, double to, double aspect, {bool body = false}) {
    final a = (from * rate).floor(), b = (to * rate).ceil(), at = <int, double>{};
    if (body) {
      for (final (who, m) in bodies.indexed) {
        final xs = [for (final e in m.entries) if (e.key >= a && e.key <= b) e.value.pts[0]];
        if (xs.isNotEmpty && xs.length >= math.min(4, posed.length)) at[who] = xs.reduce((p, q) => p + q) / math.max(1, xs.length);
      }
      return at.keys.toList()..sort((p, q) => at[p]!.compareTo(at[q]!));
    }
    for (final (who, m) in people.indexed) {
      var n = 0;
      var x = 0.0;
      for (final e in m.entries) {
        if (e.key < a || e.key > b) continue;
        final f = FaceInfo(e.value, 1);
        if (f.turn(aspect).abs() > .8) continue;
        n++;
        x += f.u(1);
      }
      if (n > 0 && n >= math.min(4, seen.length)) at[who] = x / math.max(1, n);
    }
    return at.keys.toList()..sort((p, q) => at[p]!.compareTo(at[q]!));
  }

  /// Người to nhất trong số [all].
  int lead(List<int> all, {bool body = false}) {
    double size(int who) {
      if (body) {
        final m = bodies[who].values;
        return m.isEmpty ? 0 : m.fold<double>(0, (a, p) => a + (p.pts[23 * 3 + 1] - p.pts[11 * 3 + 1]).abs()) / m.length;
      }
      final m = people[who].values;
      return m.isEmpty ? 0 : m.fold<double>(0, (a, p) => a + (p[454 * 2] - p[234 * 2]).abs()) / m.length;
    }

    return all.reduce((a, b) => size(b) > size(a) ? b : a);
  }

  /// Khung rõ mặt nhất của người [who]: to, nhìn thẳng, mở mắt, miệng khép.
  int? bestOf(int who, double aspect) {
    int? best;
    var top = 0.0;
    for (final e in people[who].entries) {
      final f = FaceInfo(e.value, 1);
      double d(int a, int b) => math.sqrt(math.pow((f.u(a) - f.u(b)) * aspect, 2) + math.pow(f.v(a) - f.v(b), 2));
      final wide = f.span(aspect);
      if (wide < 1e-4) continue;
      final open = ((d(159, 145) + d(386, 374)) / math.max(1e-6, d(33, 133) + d(263, 362))).clamp(0.0, .32) / .32;
      final v = _clear(who, e.key, aspect) * (1 - f.turn(aspect).abs() / .8).clamp(.05, 1) * (.35 + .65 * open) * (1 - (d(13, 14) / wide).clamp(0.0, .3));
      if (v > top) {
        top = v;
        best = e.key;
      }
    }
    return best;
  }

  /// Các khung đo dáng tốt nhất của [who]: đứng thẳng mặt, thấy hông, không bị mép hình cắt.
  List<int> bestBodies(int who, double aspect, [int most = 5]) {
    double score(_Pose p) {
      double u(int i) => p.pts[i * 3];
      double v(int i) => p.pts[i * 3 + 1];
      double vis(int i) => p.pts[i * 3 + 2];
      final torso = (v(23) + v(24) - v(11) - v(12)).abs() / 2;
      return torso * (.2 + math.min(vis(23), vis(24))) * (.3 + ((u(11) - u(12)).abs() * aspect / math.max(.02, torso)).clamp(0.0, 1.0));
    }

    final m = bodies[who], keys = m.keys.toList()..sort((a, b) => score(m[b]!).compareTo(score(m[a]!)));
    return keys.take(most).toList();
  }

  PoseInfo bodyAt(int who, int i) {
    final p = bodies[who][i]!;
    return PoseInfo(p.pts, Float32List.fromList([for (final v in p.mask) v / 255]), p.mw, p.mh);
  }

  /// Dò các khung còn thiếu trong [want] (tăng dần). [read] trả về hình của khung thứ i.
  /// [frame]: hình thứ n của clip, để biết chuyển cảnh đúng ở hình nào.
  Future<void> run(List<int> want, Future<RgbaImage?> Function(int i) read, {Future<RgbaImage?> Function(int n)? frame, required BeautyNeed need, bool Function()? stop, void Function(int done)? onStep}) async {
    final ai = AiModels.instance;
    var on = <int, FaceInfo>{};
    var last = <int, PoseInfo>{};
    final lost = <int, (FaceInfo, int)>{}, shelf = <int, RgbaImage>{}, waiting = <int, RgbaImage>{};
    Future<void> flush() async {
      for (final k in waiting.keys.toList()) {
        await _trace(k, waiting.remove(k)!);
      }
    }

    Uint8List? shot;
    var prev = -9, since = 99, sinceBody = 99, sinceCover = 99, moving = false;
    for (final (n, i) in want.indexed) {
      if (stop?.call() ?? false) return;
      final doFace = !seen.contains(i), doBody = need.body && !(posed.contains(i) && matted.contains(i)), doCover = need.cover && !covered.contains(i), doEdge = need.edge && !edged.contains(i);
      if (!doFace && !doBody && !doCover && !doEdge) {
        onStep?.call(n + 1);
        continue;
      }
      final im = await read(i);
      if (stop?.call() ?? false) return;
      if (im == null) {
        // Khung cuối clip có thể thiếu.
        if (doFace) seen.add(i);
        if (doBody) {
          posed.add(i);
          matted.add(i);
        }
        if (doCover) covered.add(i);
        if (doEdge) edged.add(i);
        continue;
      }
      if (i != prev + 1) {
        await flush();
        on = {
          for (final (who, m) in people.indexed)
            if (m[i - 1] case final p?) who: FaceInfo(p, 1),
        };
        last = {};
        lost.clear();
        shelf.clear();
        shot = null;
        since = sinceBody = sinceCover = 99;
      }
      prev = i;
      final view = _shot(im), before = shot;
      shot = view;
      final scene = before != null && _otherScene(before, view);
      if (!scene) {
        await _watch(i, im, frame);
      } else {
        _lit = null;
        var at = i * every;
        if (frame != null && every > 1) {
          final mid = await frame(at - 1);
          if (mid != null && _gap(_shot(mid), view) < _gap(_shot(mid), before)) at--;
        }
        cuts.add(at);
        on = {};
        last = {};
        lost.clear();
        shelf.clear();
        since = sinceBody = sinceCover = 99;
      }
      if (doFace) {
        final now = <int, FaceInfo>{};
        for (final e in on.entries) {
          final f = await _again(im, e.value);
          // Hai người bị dò chung vào một mặt: giữ người trước.
          if (f != null && now.values.every((o) => !_same(o, f))) {
            now[e.key] = f;
          } else {
            lost[e.key] = (e.value, i - 1);
          }
        }
        // Người vừa quay ngang, cúi xuống: tìm tiếp quanh chỗ cũ (dời theo đầu nếu thấy dáng), đừng bỏ cuộc ngay.
        lost.removeWhere((who, l) => i - l.$2 > bridge || now.containsKey(who));
        for (final e in lost.entries) {
          final was = _head(e.key, e.value.$2.toDouble()), at = _head(e.key, i - 1.0), p = Float32List.fromList(e.value.$1.pts);
          if (was != null && at != null) {
            for (var k = 0; k < p.length; k += 2) {
              p[k] += at.$1 - was.$1;
              p[k + 1] += at.$2 - was.$2;
            }
          }
          final f = await _again(im, FaceInfo(p, 1));
          if (f != null && now.values.every((o) => !_same(o, f))) now[e.key] = f;
        }
        if (++since >= 8 || now.length < on.length || now.isEmpty) {
          since = 0;
          for (final f in await ai.findFaces(im, quick: want.length > 1)) {
            if (now.values.any((o) => _same(o, f))) continue;
            now[_whoIs(f, i, now.keys.toSet(), im.width / im.height, last)] = f;
          }
        }
        for (final e in now.entries) {
          final m = people[e.key];
          m[i] = e.value.pts;
          tones[e.key][i] = _skin(im, e.value);
          // Vừa thấy lại (hay vừa bước vào): lần ngược về trước cho kín quãng chưa thấy.
          var f = e.value;
          for (var k = i - 1; !m.containsKey(k) && shelf[k] != null; k--) {
            final g = await _again(shelf[k]!, f);
            if (g == null || people.indexed.any((o) => o.$1 != e.key && o.$2[k] != null && _same(FaceInfo(o.$2[k]!, 1), g))) break;
            m[k] = g.pts;
            tones[e.key][k] = _skin(shelf[k]!, g);
            if (need.cover && k % 4 == 0) covers[e.key][k] = (await ai.faceParts(shelf[k]!, g)).seen(meshOf(g, im.width.toDouble(), im.height.toDouble())) ?? Uint8List(0);
            f = g;
          }
          lost.remove(e.key);
        }
        _dropStray(i - 1, lost);
        shelf[i] = im;
        shelf.remove(i - bridge);
        seen.add(i);
        on = now;
      } else {
        on = {
          for (final (who, m) in people.indexed)
            if (m[i] case final p?) who: FaceInfo(p, 1),
        };
      }
      if (doCover) {
        // Tóc rủ nằm yên trên mặt thì xem thưa; có gì đang lướt qua mặt thì xem dày cho kịp.
        if (++sinceCover >= (moving ? 1 : 4) || on.keys.any((k) => !people[k].containsKey(i - 1))) {
          sinceCover = 0;
          moving = false;
          for (final e in on.entries) {
            final now = (await ai.faceParts(im, e.value)).seen(meshOf(e.value, im.width.toDouble(), im.height.toDouble())) ?? Uint8List(0);
            for (var k = i - 1; k >= i - 5; k--) {
              final was = covers[e.key][k];
              if (was == null) continue;
              var d = 0.0;
              for (var v = 0; v < 468; v++) {
                d += ((now.isEmpty ? 255 : now[v]) - (was.isEmpty ? 255 : was[v])).abs();
              }
              if (d / 468 / 255 > .05) moving = true;
              break;
            }
            covers[e.key][i] = now;
          }
        }
        covered.add(i);
      }
      if (doEdge) {
        // Chờ đủ khung phía sau để biết chỗ mặt khuất nối về đâu, rồi mới dò viền.
        waiting[i] = im;
        for (final k in waiting.keys.where((k) => k <= i - bridge).toList()) {
          await _trace(k, waiting.remove(k)!);
        }
      }
      if (doBody) {
        sinceBody++;
        final lost = last.isEmpty || on.keys.any((k) => !last.containsKey(k) && !bodies[k].containsKey(i - 1));
        final search = sinceBody >= 12 || lost && sinceBody >= 4;
        if (search) sinceBody = 0;
        final found = await ai.followBodies(im, last, on, maskSide: im.width < im.height ? 160 : 256, search: search);
        await ai.addAttached(im, found.values, on: matted.contains(i - 1) && _since(i) < i);
        _reunite(found, on, im.width / im.height);
        last = {for (final e in found.entries) (e.key < 0 ? _whoseBody(e.value, i, found.keys.toSet()) : e.key): e.value};
        // Để nắn thì mặt nạ thô là đủ, để tách khỏi nền thì cần bản bám đúng mép.
        final mw = im.width < im.height ? 72 : 112, mh = math.max(1, (mw * im.height / im.width).round());
        last.forEach((who, p) => bodies[who][i] = _Pose(p.pts, _coarse(p, mw, mh), mw, mh));
        if (everybody(last.values) case final all?) {
          final cut = cutouts[i] = Cutout.of(await _fit(im, all));
          final heads = [for (final f in on.values) (f.u(1) * im.width, f.v(1) * im.height, math.max(1.0, f.span(im.width / im.height) * im.height))];
          await ground.follow(0, i, im, BodyFocus(im.width, im.height, cut.open(), heads), _since(i));
        }
        posed.add(i);
        matted.add(i);
        _room = null;
      }
      onStep?.call(n + 1);
    }
    await flush();
  }

  // Đứng riêng để không kéo theo cả bản dò (có ảnh đang mở) sang luồng khác.
  static Future<Matte> _fit(RgbaImage im, PoseInfo p) => Isolate.run(() => Matte.fit(im, p.mask, p.mw, p.mh, side: 288));

  static Uint8List _coarse(PoseInfo p, int w, int h) {
    final out = Uint8List(w * h), kx = p.mw / w, ky = p.mh / h;
    for (var y = 0, o = 0; y < h; y++) {
      for (var x = 0; x < w; x++, o++) {
        var s = 0.0;
        for (final (dx, dy) in const [(.25, .25), (.75, .25), (.25, .75), (.75, .75)]) {
          s += sampleBilinear(p.mask, p.mw, p.mh, (x + dx) * kx - .5, (y + dy) * ky - .5);
        }
        out[o] = (s / 4 * 255).round().clamp(0, 255);
      }
    }
    return out;
  }

  /// Tìm lại mặt [was]. Mặt nghiêng, cúi thì bộ dò kém chắc hơn: vẫn nhận nếu cỡ và chỗ khớp với lúc trước.
  static Future<FaceInfo?> _again(RgbaImage im, FaceInfo was) async {
    final f = await AiModels.instance.followFace(im, was, least: .3);
    if (f == null || f.presence > .5) return f;
    final a = im.width / im.height, k = f.span(a) / math.max(1e-6, was.span(a));
    return k > .8 && k < 1.25 && math.pow((f.u(1) - was.u(1)) * a, 2) + math.pow(f.v(1) - was.v(1), 2) < math.pow(was.span(a) * .35, 2) ? f : null;
  }

  /// Độ sáng của da (0..255): trung vị ở má và trán, nên tóc hay tay che một bên không làm sai.
  static int _skin(RgbaImage im, FaceInfo f) {
    final v = <double>[];
    for (final i in const [50, 280, 205, 425, 151, 117, 346, 9]) {
      final x = (f.u(i) * im.width).floor(), y = (f.v(i) * im.height).floor();
      if (x < 1 || y < 1 || x > im.width - 2 || y > im.height - 2) continue;
      var s = 0.0;
      for (final (dx, dy) in const [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)]) {
        final o = ((y + dy) * im.width + x + dx) * 4;
        s += (.299 * im.pixels[o] + .587 * im.pixels[o + 1] + .114 * im.pixels[o + 2]) / 5;
      }
      v.add(s);
    }
    if (v.isEmpty) return 128;
    v.sort();
    return v[v.length ~/ 2].round().clamp(0, 255);
  }

  // Bản thu nhỏ của khung để biết chuyển cảnh.
  static const _sw = 24, _sh = 14;
  static Uint8List _shot(RgbaImage im) {
    final out = Uint8List(_sw * _sh * 3);
    for (var y = 0, o = 0; y < _sh; y++) {
      for (var x = 0; x < _sw; x++, o += 3) {
        for (var c = 0; c < 3; c++) {
          var s = 0;
          for (var k = 0; k < 9; k++) {
            final px = ((x + (k % 3 + .5) / 3) * im.width / _sw).floor(), py = ((y + (k ~/ 3 + .5) / 3) * im.height / _sh).floor();
            s += im.pixels[(py * im.width + px) * 4 + c];
          }
          out[o + c] = s ~/ 9;
        }
      }
    }
    return out;
  }

  static double _gap(Uint8List a, Uint8List b) {
    var s = 0;
    for (var i = 0; i < a.length; i++) {
      s += (a[i] - b[i]).abs();
    }
    return s / a.length;
  }

  /// Khác hẳn từng chỗ thì là cảnh khác. Khác vừa vừa thì xem thêm bảng màu: máy quay lia nhanh vẫn giữ nguyên màu.
  static bool _otherScene(Uint8List a, Uint8List b) {
    final d = _gap(a, b);
    if (d < 24 || d > 36) return d > 36;
    final h = Float64List(192);
    for (var i = 0; i < a.length; i++) {
      h[i % 3 * 64 + (a[i] >> 2)] += 1;
      h[i % 3 * 64 + (b[i] >> 2)] -= 1;
    }
    var s = 0.0;
    for (var c = 0; c < 3; c++) {
      var run = 0.0;
      for (var i = 0; i < 64; i++) {
        s += (run += h[c * 64 + i]).abs();
      }
    }
    return s * 4 / a.length > 9;
  }

  static bool _same(FaceInfo a, FaceInfo b) => _moved(a.pts, b.pts, 1, 454, 234, 2) < .5;

  /// Mặt chỉ thoáng ra ở đúng khung [i], ngay cạnh một mặt khác đang thấy rõ, là nhìn nhầm: bỏ, kẻo về sau bị nối thành người.
  void _dropStray(int i, Map<int, (FaceInfo, int)> lost) {
    for (final (who, m) in people.indexed) {
      final p = m[i];
      if (p == null || m.containsKey(i - 1) || m.containsKey(i + 1) || !seen.contains(i - 1)) continue;
      if (!people.indexed.any((o) => o.$1 != who && o.$2[i] != null && (o.$2.containsKey(i - 1) || o.$2.containsKey(i + 1)) && _moved(o.$2[i]!, p, 1, 454, 234, 2) < 3)) continue;
      m.remove(i);
      tones[who].remove(i);
      covers[who].remove(i);
      lost.remove(who);
    }
  }

  /// Chỗ đoán cho [who] (đang mất dấu) có trùng với một người đang thấy thật không: 0 = trùng hẳn, 1 = không.
  double _alone(int who, Float32List at, double x) {
    var k = 1.0;
    for (final (o, m) in people.indexed) {
      final a = m[x.floor()], b = m[x.floor() + 1];
      if (o == who || a == null && b == null) continue;
      for (final p in [if (a != null) a, if (b != null) b]) {
        k = math.min(k, smoothstep(.8, 1.4, _moved(p, at, 1, 454, 234, 2)));
      }
    }
    return k;
  }

  /// Mặt vừa thấy là ai: người đã mất dấu giống nhất (chỗ đứng, nét mặt), không còn ai thì là người mới.
  int _whoIs(FaceInfo f, int i, Set<int> busy, double aspect, Map<int, PoseInfo> now) {
    // Người vừa quay mặt lại: vẫn là người có dáng ở đúng chỗ đó.
    final wide = math.max(1e-4, (f.u(454) - f.u(234)).abs());
    for (final e in now.entries) {
      if (!busy.contains(e.key) && (e.value.u(0) - f.u(1)).abs() < wide * .6 && (e.value.v(0) - f.v(1)).abs() < wide * aspect * .6) return e.key;
    }
    int? best;
    var low = double.infinity;
    // Mới khung trước còn ở ngay đây thì chính là người đó, dù vừa cúi hay quay làm khác nét.
    for (final (who, m) in people.indexed) {
      if (busy.contains(who)) continue;
      for (var k = 1; k <= 3 && !_cut((i - k) * every, i * every); k++) {
        if (m[i - k] == null) continue;
        final d = _moved(m[i - k]!, f.pts, 1, 454, 234, 2);
        if (d < math.min(low, .8 + .2 * k)) (best, low) = (who, d);
        break;
      }
    }
    if (best != null) return best;
    for (final (who, m) in people.indexed) {
      if (busy.contains(who) || m.isEmpty) continue;
      final near = m.keys.reduce((a, b) => (a - i).abs() <= (b - i).abs() ? a : b), gap = (near - i).abs();
      // Lâu rồi thì chỗ đứng không còn nói lên gì, nhưng giống như nhau thì vẫn là người vừa thấy.
      final fresh = math.exp(-gap / 12), far = math.min(2.0, _moved(m[near]!, f.pts, 1, 454, 234, 2)) * fresh + .8 * (1 - fresh);
      final cost = _unlike(m[near]!, f.pts, aspect) * 12 + far;
      if (cost < low) {
        low = cost;
        best = who;
      }
    }
    // Khác nét hẳn và cũng không ở gần thì là người khác, đừng gán bừa.
    if (best != null && low < 3.2) return best;
    return _newcomer();
  }

  /// Dáng không thấy mặt là của ai: người vừa mất dấu gần đó, không có thì là người mới.
  int _whoseBody(PoseInfo p, int i, Set<int> busy) {
    int? best;
    var low = .8;
    for (final (who, m) in bodies.indexed) {
      if (busy.contains(who)) continue;
      // Khung này từng dò rồi (đang dò lại) thì so ngay với chính nó, kẻo một người bị ghi thành hai và bị nắn hai lần.
      for (var k = i; k >= i - 20; k--) {
        final o = m[k];
        if (o == null) continue;
        final d = _moved(o.pts, p.pts, 12, 11, 24, 3);
        if (d < low) {
          low = d;
          best = who;
        }
        break;
      }
    }
    final who = best ?? _newcomer();
    busy.add(who);
    return who;
  }

  /// Dáng đang mang số riêng vì lúc đầu chưa thấy mặt: giờ mặt đã nằm đúng chỗ đó thì nhập về một người.
  void _reunite(Map<int, PoseInfo> found, Map<int, FaceInfo> on, double aspect) {
    for (final who in found.keys.toList()) {
      if (who >= 0 && people[who].isNotEmpty) continue;
      final p = found[who]!;
      for (final e in on.entries) {
        final f = e.value, wide = f.span(aspect);
        if (found.containsKey(e.key) || math.pow((p.u(0) - f.u(1)) * aspect, 2) + math.pow(p.v(0) - f.v(1), 2) > math.pow(wide * .7, 2)) continue;
        found[e.key] = found.remove(who)!;
        if (who >= 0) {
          bodies[who].forEach((i, b) => bodies[e.key].putIfAbsent(i, () => b));
          bodies[who].clear();
        }
        break;
      }
    }
  }

  /// Hai khuôn mặt khác nhau bao nhiêu, đã bỏ vị trí, cỡ và độ nghiêng.
  static double _unlike(Float32List a, Float32List b, double aspect) {
    List<double> flat(Float32List p) {
      final dx = (p[263 * 2] - p[33 * 2]) * aspect, dy = p[263 * 2 + 1] - p[33 * 2 + 1], k = 1 / math.max(1e-9, dx * dx + dy * dy);
      return [
        for (final i in const [1, 4, 10, 152, 234, 454, 61, 291, 0, 17, 70, 300, 105, 334, 172, 397, 129, 358, 133, 362])
          for (final v in [
            (((p[i * 2] - p[33 * 2]) * aspect) * dx + (p[i * 2 + 1] - p[33 * 2 + 1]) * dy) * k,
            (-((p[i * 2] - p[33 * 2]) * aspect) * dy + (p[i * 2 + 1] - p[33 * 2 + 1]) * dx) * k,
          ])
            v,
      ];
    }

    final x = flat(a), y = flat(b);
    var s = 0.0;
    for (var i = 0; i < x.length; i++) {
      s += (x[i] - y[i]) * (x[i] - y[i]);
    }
    return math.sqrt(s / x.length);
  }

  // ── Lưu ──

  Uint8List pack() {
    final head = jsonEncode({
      'v': 3,
      'cuts': cuts.toList(),
      'tones': [
        for (final m in tones) [for (final i in m.keys.toList()..sort()) ...[i, m[i]!]],
      ],
      'seen': seen.toList(),
      'posed': posed.toList(),
      'people': [for (final m in people) (m.keys.toList()..sort())],
      'poses': [
        for (final m in bodies) [for (final i in m.keys.toList()..sort()) [i, m[i]!.mw, m[i]!.mh]],
      ],
      'covered': covered.toList(),
      'edged': edged.toList(),
      'edges': [for (final m in edges) (m.keys.toList()..sort())],
      ...backdrop.outline(''),
      'matted': matted.toList(),
      'cutouts': [for (final e in cutouts.entries) [e.key, e.value.w, e.value.h, e.value.file.length]],
      ...ground.outline('ground'),
      'covers': [
        for (final m in covers) [for (final i in m.keys.toList()..sort()) [i, m[i]!.length]],
      ],
    });
    final b = BytesBuilder(copy: false), text = utf8.encode(head);
    b.add((ByteData(4)..setUint32(0, text.length, Endian.little)).buffer.asUint8List());
    b.add(text);
    void put(Iterable<Float32List> rows) {
      Float32List? old;
      for (final r in rows) {
        final d = ByteData(r.length * 2), was = old;
        for (var i = 0; i < r.length; i++) {
          final v = (r[i] * 16384).round(), p = was == null ? 0 : (was[i] * 16384).round();
          d.setInt16(i * 2, (v - p).clamp(-32768, 32767), Endian.little);
        }
        b.add(d.buffer.asUint8List());
        old = r;
      }
    }

    for (final m in people) {
      put([for (final i in m.keys.toList()..sort()) m[i]!]);
    }
    for (final m in bodies) {
      final ps = [for (final i in m.keys.toList()..sort()) m[i]!];
      put([for (final p in ps) p.pts]);
      for (final p in ps) {
        b.add(p.mask);
      }
    }
    for (final m in covers) {
      for (final i in m.keys.toList()..sort()) {
        b.add(m[i]!);
      }
    }
    for (final m in edges) {
      for (final i in m.keys.toList()..sort()) {
        b.add(m[i]!.raw);
      }
    }
    backdrop.write(b.add);
    for (final c in cutouts.values) {
      b.add(c.file);
    }
    ground.write(b.add);
    return Uint8List.fromList(zlib.encode(b.takeBytes()));
  }

  void unpack(Uint8List file) {
    final d = Uint8List.fromList(zlib.decode(file)), view = ByteData.sublistView(d), n = view.getUint32(0, Endian.little);
    final h = jsonDecode(utf8.decode(d.sublist(4, 4 + n))) as Map;
    if (h['v'] != 3) return;
    var o = 4 + n;
    List<Float32List> take(int count, int len) {
      final out = <Float32List>[], sum = Int32List(len);
      for (var k = 0; k < count; k++) {
        final r = Float32List(len);
        for (var i = 0; i < len; i++, o += 2) {
          r[i] = (sum[i] += view.getInt16(o, Endian.little)) / 16384;
        }
        out.add(r);
      }
      return out;
    }

    final who = [
      for (final ks in h['people'] as List)
        () {
          final keys = (ks as List).cast<int>(), rows = take(keys.length, 478 * 2);
          return {for (final (k, i) in keys.indexed) i: rows[k]};
        }(),
    ];
    final got = <Map<int, _Pose>>[], hid = <Map<int, Uint8List>>[];
    for (final ps in (h['poses'] as List).cast<List>()) {
      final rows = take(ps.length, 33 * 3), m = <int, _Pose>{};
      for (final (k, p) in ps.indexed) {
        final [i as int, mw as int, mh as int] = p as List;
        m[i] = _Pose(rows[k], d.sublist(o, o += mw * mh), mw, mh);
      }
      got.add(m);
    }
    for (final cs in (h['covers'] as List).cast<List>()) {
      hid.add({for (final c in cs.cast<List>()) c[0] as int: d.sublist(o, o += c[1] as int)});
    }
    // Bản dò cũ chưa có viền đầu: để trống, mở lên sẽ dò thêm phần này.
    final rims = [
      for (var k = 0; k < who.length; k++)
        {for (final i in ((h['edges'] as List?)?.elementAtOrNull(k) as List? ?? const []).cast<int>()) i: HeadEdge(d.sublist(o, o += HeadEdge.bytes))},
    ];
    Uint8List next(int n) => d.sublist(o, o += n);
    backdrop.read(h, '', who.length, next);
    for (final c in (h['cutouts'] as List? ?? const []).cast<List>()) {
      final [i, w, hh, n] = c.cast<int>();
      cutouts[i] = Cutout(w, hh, next(n));
    }
    ground.read(h, 'ground', 1, next);
    matted.addAll((h['matted'] as List? ?? const []).cast<int>());
    edges
      ..clear()
      ..addAll(rims);
    edged.addAll((h['edged'] as List? ?? const []).cast<int>());
    people
      ..clear()
      ..addAll(who);
    bodies
      ..clear()
      ..addAll(got);
    covers
      ..clear()
      ..addAll(hid);
    tones
      ..clear()
      ..addAll([
        for (final l in (h['tones'] as List).cast<List>()) {for (var i = 0; i + 1 < l.length; i += 2) l[i] as int: l[i + 1] as int},
      ]);
    cuts.addAll((h['cuts'] as List).cast<int>());
    covered.addAll((h['covered'] as List).cast<int>());
    seen.addAll((h['seen'] as List).cast<int>());
    posed.addAll((h['posed'] as List).cast<int>());
  }
}

// ───────────────────────── Lớp son phấn ─────────────────────────

/// Một khung mẫu của một người, cắt vuông quanh mặt.
class _Ref {
  _Ref(this.crop, this.face, this.avatar, this.at, this.look, this.tone);
  final RgbaImage crop;

  /// Điểm mốc theo phần của khung cắt.
  final FaceInfo face;
  final ui.Image? avatar;

  /// Khung thứ mấy, nét mặt và độ sáng của da lúc đó.
  final int at;
  final Look look;
  final double tone;
}

/// Lớp trang điểm đã tính: phần làm đậm (nhân vào hình) và phần làm sáng (cộng thêm).
class _Layers {
  _Layers(this.mul, this.add, this.lensMul, this.lensAdd, this.uv, this.iris, this.from, this.turn, this.angles);
  final ui.Image? mul, add, lensMul, lensAdd;

  /// Lưới mặt trên lớp này, theo điểm ảnh.
  final Float32List uv;

  /// Tròng mắt trên lớp này: điểm giữa → (x, y, bán kính).
  final Map<int, (double, double, double)> iris;

  final _Ref from;

  /// Góc quay của mặt trên khung mẫu, và mỗi đỉnh lưới hướng sang bên bao nhiêu khi nhìn thẳng (radian).
  final double turn;
  final Float32List angles;
  void dispose() {
    for (final im in [mul, add, lensMul, lensAdd]) {
      im?.dispose();
    }
  }
}

const _side = 640, _less = 448; // khung mẫu chính và các khung thêm
const _quads = {'lens', 'bright', 'teeth'};
bool _on(ParamMap p, String id) => (p['makeup.$id'] ?? 0) > 0;

/// So hình trước và sau khi trang điểm ra hai lớp dán được lên khung khác. Chạy trên nhân riêng.
List<Uint8List?> _bake((RgbaImage, Float32List, ParamMap, int) a) {
  final (src, pts, p, size) = a;
  final f = FaceInfo(pts, 1);
  final im = size == src.width ? src : shrink(src, size), was = Planes.of(im);
  (Uint8List, Uint8List) layer(ParamMap q) {
    final now = Planes.of(im);
    applyMakeup(now, f, q);
    final n = im.width * im.height, mul = Uint8List(n * 4), add = Uint8List(n * 4);
    const e = .012;
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      for (var c = 0; c < 3; c++) {
        final b = was.ch[c][i], v = now.ch[c][i];
        mul[o + c] = v >= b ? 255 : ((v + e) / (b + e) * 255).round().clamp(0, 255);
        add[o + c] = v <= b ? 0 : ((v - b) * 255).round().clamp(0, 255);
      }
      mul[o + 3] = 255;
      add[o + 3] = 255;
    }
    return (mul, add);
  }

  final out = List<Uint8List?>.filled(4, null);
  final mesh = Map.of(p)..removeWhere((k, _) => _quads.contains(k.split('.').last));
  if (makeupOn(mesh)) {
    final (m, a) = layer(mesh);
    out[0] = m;
    out[1] = a;
  }
  if (_on(p, 'lens')) {
    final (m, a) = layer(Map.of(p)..removeWhere((k, _) => makeupPartList.any((m) => k == 'makeup.${m.id}' && m.id != 'lens')));
    out[2] = m;
    out[3] = a;
  }
  return out;
}

String _keyOf(ParamMap p) => (([for (final e in p.entries) if (e.key.startsWith('makeup.')) '${e.key}=${e.value}'])..sort()).join(';');

// ───────────────────────── Một clip ─────────────────────────

class BeautyStudio {
  BeautyStudio(this.source);
  final MediaSource source;
  final track = BeautyTrack();

  /// Đang dò tới đâu (0..1). Null khi không dò.
  double? progress;
  String? problem;
  bool _closed = false;
  Future<void> _tail = Future.value();
  File? _saved;

  double get aspect => source.cover == null ? 1 : source.cover!.width / source.cover!.height;

  List<int> _samples(double from, double to) {
    if (!source.isVideo) return const [0];
    final last = ((source.total - .5 / videoFps) * BeautyTrack.rate).floor();
    return [for (var i = math.max(0, (from * BeautyTrack.rate).floor() - 1); i <= math.min(last, (to * BeautyTrack.rate).ceil() + 1); i++) i];
  }

  bool _has(int i, BeautyNeed n) => track.seen.contains(i) && (!n.body || track.posed.contains(i) && track.matted.contains(i)) && (!n.cover || track.covered.contains(i)) && (!n.edge || track.edged.contains(i));
  bool covers(double from, double to, BeautyNeed need) => _samples(from, to).every((i) => _has(i, need));

  /// Đọc lại kết quả dò của lần mở trước, và nhớ chỗ ghi.
  Future<void> remember(File f) async {
    if (_saved?.path == f.path) return;
    final first = _saved == null;
    _saved = f;
    if (!first || track.seen.isNotEmpty || track.posed.isNotEmpty) return _write();
    try {
      if (f.existsSync()) {
        track.unpack(await f.readAsBytes());
        await track.develop();
      }
    } catch (_) {}
  }

  Future<void> _write() async {
    final f = _saved;
    if (f == null || track.seen.isEmpty && track.posed.isEmpty) return;
    try {
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsBytes(track.pack(), flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }

  /// Dò mặt / dáng cho đoạn [from]..[to] của clip nếu chưa có.
  Future<void> ensure(double from, double to, BeautyNeed need, {bool Function()? stop, void Function()? onStep}) {
    final next = _tail.catchError((_) {}).then((_) => _ensure(from, to, need, stop, onStep));
    _tail = next;
    return next;
  }

  Future<void> _ensure(double from, double to, BeautyNeed need, bool Function()? stop, void Function()? onStep) async {
    bool halt() => _closed || (stop?.call() ?? false);
    if (halt() || covers(from, to, need)) return;
    final want = [for (final i in _samples(from, to)) if (!_has(i, need)) i];
    progress = 0;
    problem = null;
    onStep?.call();
    FrameStore? fs;
    try {
      if (source.isVideo) {
        final dir = await Directory('${(await videoTempDir()).path}/whale_find_${DateTime.now().microsecondsSinceEpoch}').create(recursive: true);
        fs = FrameStore(source.path, dir, short: 480, quality: 4, maxChunks: 2);
      }
      Future<RgbaImage?> frame(int k) async {
        final store = fs;
        if (store == null) return source.cover == null ? null : _pixels(source.cover!);
        await store.ensure(k / videoFps, k / videoFps);
        final p = store.file(k);
        if (p == null) return null;
        final im = await decodeFrame(p);
        try {
          return await _pixels(im);
        } finally {
          im.dispose();
        }
      }

      await track.run(want, (i) => frame(i * BeautyTrack.every), frame: frame, need: need, stop: halt, onStep: (n) {
        progress = n / want.length;
        onStep?.call();
      });
      await track.develop();
      if (source.isVideo && !_closed) await _write();
      await AiModels.instance.releaseVideo();
    } catch (e) {
      problem = '$e';
    } finally {
      fs?.close();
      progress = null;
      onStep?.call();
    }
  }

  // ── Khung mẫu của từng người ──
  final _refs = <int, _Ref>{};
  final _finding = <int, Future<_Ref?>>{};
  Object? _look;

  /// Màu của clip đổi: hình mẫu cũ không còn đúng màu.
  void _checkLook() {
    if (_look == source.look) return;
    _look = source.look;
    _dropLayers();
    _last.clear();
    _refs.clear();
    _extra.clear();
    _finding.clear();
  }

  ui.Image? avatar(int who) => _refs[who]?.avatar ?? _heads[who];
  final _heads = <int, ui.Image>{};

  Future<_Ref?> _refOf(int who) {
    _checkLook();
    if (_refs[who] case final r?) return Future.value(r);
    return _finding[who] ??= _find(who, _look).whenComplete(() {
      _finding.remove(who); // không trả về chính việc này, kẻo tự chờ mình
    });
  }

  /// Chuẩn bị hình khuôn mặt cho hàng chọn người.
  Future<void> faces(Iterable<int> who) async {
    for (final w in who) {
      if (await _refOf(w) != null || _heads.containsKey(w) || track.bodies[w].isEmpty) continue;
      // Người quay lưng suốt clip: lấy hình theo khung xương.
      final i = track.bestBodies(w, aspect, 1).first, still = source.isVideo ? await source.still(i / BeautyTrack.rate, 480) : source.cover;
      if (still == null) continue;
      final im = await _pixels(still);
      if (source.isVideo) still.dispose();
      final head = await toUiImage(headCrop(im, headBox(track.bodyAt(w, i), im.width, im.height)));
      _closed ? head.dispose() : _heads[w] = head;
    }
  }

  Future<_Ref?> _find(int who, Object? look) async {
    final i = who < track.people.length ? track.bestOf(who, aspect) : null;
    final r = i == null ? null : await _refAt(who, i, look, true);
    return r == null ? null : _refs[who] = r;
  }

  final _extra = <int, Future<List<_Ref>>>{};

  /// Mọi khung mẫu của [who]: khung chính rồi các khung thêm lấy từ khắp clip.
  Future<List<_Ref>> _allRefs(int who) async {
    final first = await _refOf(who);
    if (first == null) return const [];
    if (!source.isVideo) return [first];
    final look = _look;
    return [
      first,
      ...await (_extra[who] ??= () async {
        final out = <_Ref>[];
        for (final i in track.looksOf(who, aspect).skip(1)) {
          if (await _refAt(who, i, look, false) case final r?) out.add(r);
        }
        return out;
      }()),
    ];
  }

  Future<_Ref?> _refAt(int who, int i, Object? look, bool main) async {
    final still = source.isVideo ? await source.still(i / BeautyTrack.rate, 900) : source.cover;
    if (still == null) return null;
    final im = await _pixels(still);
    if (source.isVideo) still.dispose();
    var f = FaceInfo(track.people[who][i]!, 1);
    // Đo lại ngay trên hình nét này: lệch một khung là son đã trượt khỏi môi.
    try {
      f = await AiModels.instance.followFace(im, f) ?? f;
      f.hair = (await AiModels.instance.faceParts(im, f)).hair(im);
    } catch (_) {}
    final w = im.width, h = im.height, m = meshOf(f, w.toDouble(), h.toDouble());
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (var k = 0; k < meshPoints; k++) {
      x0 = math.min(x0, m[k * 2]);
      x1 = math.max(x1, m[k * 2]);
      y0 = math.min(y0, m[k * 2 + 1]);
      y1 = math.max(y1, m[k * 2 + 1]);
    }
    final roi = Affine.roi((x0 + x1) / 2, (y0 + y1) / 2, math.max(x1 - x0, y1 - y0) * 1.04, 0, _side);
    final crop = await Isolate.run(() => _cut(im, roi));
    final pts = Float32List(478 * 2);
    for (var k = 0; k < 478; k++) {
      final (x, y) = roi.apply(f.u(k) * w, f.v(k) * h);
      pts[k * 2] = x / _side;
      pts[k * 2 + 1] = y / _side;
    }
    final face = main ? await toUiImage(await Isolate.run(() => shrink(crop, 96))) : null;
    if (_closed || look != source.look) {
      face?.dispose();
      return null;
    }
    final t = i / BeautyTrack.rate;
    return _Ref(crop, FaceInfo(pts, 1)..hair = f.hair, face, i, track.look(who, FaceInfo(track.people[who][i]!, 1), t, aspect), track.tone(who, t) ?? 128);
  }

  static RgbaImage _cut(RgbaImage im, Affine m) {
    // Ngoài mép khung thì kéo dài màu ở mép, không để viền đen lọt vào lớp phấn.
    final out = Uint8List(_side * _side * 4), inv = m.inverse(), px = im.pixels, w = im.width;
    for (var y = 0, o = 0; y < _side; y++) {
      for (var x = 0; x < _side; x++, o += 4) {
        final (a, b) = inv.apply(x + .5, y + .5);
        final sx = (a - .5).clamp(0.0, w - 1.001), sy = (b - .5).clamp(0.0, im.height - 1.001);
        final x0 = sx.floor(), y0 = sy.floor(), fx = sx - x0, fy = sy - y0, i = (y0 * w + x0) * 4, j = i + w * 4;
        for (var c = 0; c < 3; c++) {
          out[o + c] = ((px[i + c] * (1 - fx) + px[i + 4 + c] * fx) * (1 - fy) + (px[j + c] * (1 - fx) + px[j + 4 + c] * fx) * fy).round();
        }
        out[o + 3] = 255;
      }
    }
    return RgbaImage(_side, _side, out);
  }

  // ── Lớp trang điểm ──
  final _layers = <(int, String), List<_Layers>>{}; // lâu không dùng nhất đứng trước; mỗi khung mẫu một lớp
  void _dropLayers() {
    for (final l in _layers.values.expand((l) => l)) {
      l.dispose();
    }
    _layers.clear();
  }

  final _last = <int, (int, String)>{};
  final _wanted = <int, ParamMap>{};
  bool _baking = false;

  /// Giữ được chừng này lớp (nhiều cảnh cắt từ một clip có thể trang điểm khác nhau).
  int keep = 4;

  /// Lớp cho người [who]; chưa có thì trả lớp gần nhất và tính lớp mới, xong sẽ vẽ lại.
  List<_Layers>? _layersOf(int who, ParamMap p) {
    _checkLook();
    final k = (who, _keyOf(p));
    final hit = _layers.remove(k);
    if (hit != null) {
      _last[who] = k;
      return _layers[k] = hit;
    }
    _wanted[who] = p;
    _pump();
    return _layers[_last[who]];
  }

  Future<void> _pump() async {
    if (_baking) return;
    _baking = true;
    try {
      // Đang kéo thanh thì chỉ tính khung chính cho kịp tay; ngừng tay mới tính các khung mẫu còn lại.
      final rest = <int, ParamMap>{};
      while ((_wanted.isNotEmpty || rest.isNotEmpty) && !_closed) {
        if (_wanted.isNotEmpty) {
          final who = _wanted.keys.first, p = _wanted.remove(who)!;
          if (!await bake(who, p, most: 1)) break;
          rest[who] = p;
        } else {
          final who = rest.keys.first, p = rest.remove(who)!;
          await bake(who, p, stop: () => _wanted.isNotEmpty);
          if (_wanted.isNotEmpty) rest.putIfAbsent(who, () => p);
        }
        source.onFrame?.call();
      }
    } catch (_) {
    } finally {
      _baking = false;
    }
  }

  /// Tính sẵn lớp trang điểm [p] cho người [who]. False khi không thấy mặt người đó.
  /// [most]: tính cho mấy khung mẫu, null = tất cả.
  Future<bool> bake(int who, ParamMap p, {int? most, bool Function()? stop}) async {
    final k = (who, _keyOf(p));
    if (most == 1 && _layers[k] != null) return true;
    final first = await _refOf(who);
    if (first == null) return false;
    final refs = most == 1 ? [first] : await _allRefs(who), look = _look;
    for (final (n, r) in refs.indexed) {
      if (n > 0 && (stop?.call() ?? false)) return true;
      if (_layers[k]?.any((l) => identical(l.from, r)) ?? false) continue;
      final crop = r.crop, pts = r.face.pts, size = n == 0 ? _side : _less, q = n == 0 ? p : (Map.of(p)..remove('makeup.lens'));
      if (n > 0 && !makeupOn(Map.of(q)..removeWhere((k, _) => _quads.contains(k.split('.').last)))) break;
      final px = await _bakeAway(crop, pts, q, size);
      final ims = [for (final b in px) b == null ? null : await toUiImage(RgbaImage(size, size, b))];
      final s = size.toDouble(), uv = meshOf(r.face, s, s);
      final l = _Layers(ims[0], ims[1], ims[2], ims[3], uv, {for (final mid in const [468, 473]) mid: _iris(r.face, mid)}, r, r.face.turn(1), _angles(r.face, uv));
      if (_closed || look != _look || n > 0 && _layers[k] == null) {
        l.dispose();
        return !_closed;
      }
      (_layers[k] ??= []).add(l);
      if (n == 0) {
        _last[who] = k;
        while (_layers.length > keep) {
          for (final l in _layers.remove(_layers.keys.first)!) {
            l.dispose();
          }
        }
      }
    }
    return true;
  }

  // Đứng riêng để nhân kia chỉ nhận đúng các số liệu này (hình của bộ vẽ không gửi sang được).
  static Future<List<Uint8List?>> _bakeAway(RgbaImage crop, Float32List pts, ParamMap p, int size) => Isolate.run(() => _bake((crop, pts, p, size)));

  /// Trang điểm gợi ý theo khuôn mặt của người [who]: màu theo khung rõ nhất, mức đậm nhạt lấy giữa các khung mẫu trong clip.
  Future<ParamMap?> suggest(int who) async {
    final all = [for (final r in await _allRefs(who)) if (r.face.frontal(1)) smartMakeup(r.crop, r.face)];
    if (all.isEmpty) {
      final r = _refs[who];
      return r == null ? null : smartMakeup(r.crop, r.face);
    }
    return {
      for (final e in all.first.entries)
        e.key: RegExp(r'\.[cs]_').hasMatch(e.key) ? e.value : _middle([for (final o in all) if (o[e.key] case final v?) v]),
    };
  }

  static double _middle(List<double> v) {
    v.sort();
    return ((v[(v.length - 1) ~/ 2] + v[v.length ~/ 2]) / 2).roundToDouble();
  }

  /// Nắn mặt gợi ý theo tỉ lệ khuôn mặt, đo trên mọi khung nhìn thẳng trong clip.
  Future<ParamMap?> suggestFace(int who) async {
    final r = await _refOf(who);
    if (r == null) return null;
    final all = [for (final f in track.straight(who, aspect)) suggestShape(Analysis(faces: [f]), aspect)];
    if (all.length < 3) return suggestShape(Analysis(faces: [r.face]), 1);
    return {for (final k in all.first.keys) k: _middle([for (final o in all) o[k] ?? 0])};
  }

  /// Nắn dáng gợi ý: đo trên những khung rõ dáng nhất của clip rồi lấy mức ở giữa, khung đo lệch không kéo theo cả clip.
  ParamMap? suggestBody(int who) {
    final looks = [for (final i in track.bestBodies(who, aspect, 15)) smartBody(track.bodyAt(who, i), aspect, legs: false)];
    if (looks.isEmpty) return null;
    return {
      for (final k in {for (final l in looks) ...l.keys}) k: _middle([for (final l in looks) l[k] ?? 0]),
    }..removeWhere((_, v) => v == 0);
  }

  void dispose() {
    _closed = true;
    _dropLayers();
    track.backdrop.dispose();
    track.ground.dispose();
    for (final r in _refs.values) {
      r.avatar?.dispose();
    }
    _refs.clear();
    for (final im in _heads.values) {
      im.dispose();
    }
    _heads.clear();
  }

  // ───────────────────────── Vẽ ─────────────────────────

  /// Vẽ khung [im] với chỉnh sửa [p] vào hệ tọa độ điểm ảnh của chính nó. False khi chưa có gì để chỉnh ở khung này.
  bool paint(ui.Canvas c, ui.Image im, ParamMap p, ui.FilterQuality quality) {
    final t = _frameTime[im];
    if (t == null || !beautyOn(p)) return false;
    final w = im.width.toDouble(), h = im.height.toDouble(), ratio = w / h;
    final faces = [for (var i = 0; i < track.people.length; i++) needsFaces(p) ? track.face(i, t, ratio) : null];
    final floor = bodyShapeOn(p) ? track.grounded(t * BeautyTrack.rate) : 0.0;
    // Đầu nào không có tấm riêng thì lót bằng tấm chung sau cả người.
    final own = [for (final (i, f) in faces.indexed) f == null || !edgeShapeOn(p) ? 0.0 : track.backed(i, t * BeautyTrack.rate)];
    final backed = [for (final (i, f) in faces.indexed) f == null || !edgeShapeOn(p) ? 0.0 : math.max(own[i], floor)];
    final edges = [for (final (i, k) in backed.indexed) k > 0 ? track.edge(i, t, ratio) : null];
    // Hướng nào tấm nền kê không khớp (vật gần máy trôi lệch với nền xa) thì hướng đó nắn mềm, đừng tách ra.
    final x = t * BeautyTrack.rate, shared = floor > 0 ? track.ground.at(0, x) : const <Behind>[], mid = floor > 0 ? track.crowd(t)?.$2 : null;
    for (final (i, f) in faces.indexed) {
      if (f == null || edges[i] == null) continue;
      final mine = track.backdrop.at(i, x), m = HeadFrame(f.face, w, h), k = shared.isEmpty || mid == null ? 1.0 : own[i];
      f.face.free = Float32List.fromList([
        for (var r = 0; r < HeadEdge.rays; r++)
          () {
            final angle = r * 2 * math.pi / HeadEdge.rays, a = k > 0 ? Behind.trustOf(mine, angle) : 0.0;
            if (k >= 1) return a;
            final (px, py) = m.at(angle, m.fs * .8);
            return a * k + Behind.trustOf(shared, math.atan2(py - mid!.$2 * h, px - mid.$1 * w)) * (1 - k);
          }(),
      ]);
    }
    // Chỉ tách đầu ra khi đã có tấm nền để lót phía sau.
    Warp? draw(double from) {
      for (final (i, f) in faces.indexed) {
        f?.face.edge = backed[i] >= from ? edges[i] : null;
      }
      final warp = _warp(p, faces, t, im.width, im.height);
      if (warp == null) {
        c.drawImage(im, ui.Offset.zero, ui.Paint()..filterQuality = quality);
        return null;
      }
      final all = [for (final f in faces) if (f != null) f.face], crowd = floor > 0 ? track.crowd(t) : null;
      if (warp.heads.isEmpty) {
        _drawWarped(c, im, warp, all, quality);
        if (crowd != null) _drawStill(c, im, warp, crowd, t, floor, quality);
        return warp;
      }
      // Nền đứng yên (hoặc chỉ theo dáng), đầu là lớp riêng đặt lên trên.
      final base = warp.base;
      base == null ? c.drawImage(im, ui.Offset.zero, ui.Paint()..filterQuality = quality) : _drawWarped(c, im, base, all, quality);
      if (crowd != null && base != null) _drawStill(c, im, base, crowd, t, floor, quality, warp.heads);
      for (final l in warp.heads) {
        final who = faces.indexWhere((f) => identical(f?.face, l.face)), mine = own[who], under = crowd != null && mine < 1;
        if (under) {
          for (final back in track.ground.at(0, t * BeautyTrack.rate)) {
            _drawBehind(c, floor < 1 ? warp.base : null, im, l, back, quality, mid: (crowd.$2.$1 * w, crowd.$2.$2 * h));
          }
        }
        if (mine <= 0) continue;
        for (final back in track.backdrop.at(who, t * BeautyTrack.rate)) {
          _drawBehind(c, floor < 1 ? warp.base : null, im, l, back, quality, k: under ? mine : 1);
        }
      }
      for (final l in bareForTest ? const <HeadLayer>[] : warp.heads) {
        _drawHead(c, im, warp, l, quality);
      }
      return warp;
    }

    var warp = draw(1);
    final soft = [for (final (i, k) in backed.indexed) if (k > 0 && k < 1 && edges[i] != null) k];
    if (soft.isNotEmpty) {
      c.saveLayer(null, ui.Paint()..color = ui.Color.fromRGBO(0, 0, 0, soft.reduce(math.max)));
      warp = draw(1e-9);
      c.restore();
    }
    if (makeupOn(p)) {
      for (final (i, f) in faces.indexed) {
        if (f == null) continue;
        final own = paramsFor(p, 'makeup', i);
        if (makeupOn(own) && f.paint > .01) _makeup(c, f.face, f.paint, own, _layersOf(i, own), warp, w, h, track.cover(i, t), track.look(i, f.face, t, ratio), track.tone(i, t) ?? 128);
      }
    }
    return true;
  }

  /// Mặt không có trong khung: độ chắc 0 thì bộ nắn bỏ qua.
  static final _absent = FaceInfo(Float32List(478 * 2), 0);

  Warp? _warp(ParamMap p, List<FaceAt?> faces, double t, int w, int h) {
    final bodies = <int, (PoseInfo, double)>{
      if (bodyShapeOn(p))
        for (var i = 0; i < track.bodies.length; i++)
          if (track.body(i, t) case final b?) i: b,
    };
    final doFace = faceShapeOn(p) && faces.any((f) => f != null);
    if (bodies.isEmpty && !doFace) return null;
    final q = {for (final e in p.entries) if (e.key.startsWith('shape.') && !e.key.contains('.@')) e.key: e.value};
    for (var i = 0; i < track.people.length; i++) {
      paramsFor(p, 'shape', i).forEach((k, v) {
        final id = k.substring(6);
        if (!isPersonal('shape', id)) return;
        final fade = faceShapeKeys.contains(id) ? (i < faces.length ? faces[i]?.shape : null) : bodies[i]?.$2;
        if (fade != null) q['shape.@$i.$id'] = v * fade;
      });
      q['shape.@$i.own'] = 1;
    }
    var step = math.max(w, h) / 220;
    if (doFace) {
      for (final f in faces) {
        if (f != null) step = math.min(step, math.max(w * .04, _wide(f.face, w, h)) / 44);
      }
    }
    final ai = Analysis(faces: doFace ? [for (final f in faces) f?.face ?? _absent] : const [], pose: everybody([for (final b in bodies.values) b.$1]), bodies: {for (final e in bodies.entries) e.key: e.value.$1})..backdrop = const [];
    return Warp.of(q, ai, w, h, step: math.max(1, step), room: track.room);
  }

  static double _wide(FaceInfo f, int w, int h) => f.span(w / h) * h;

  /// Uốn hình bằng lưới: thưa ở nền, dày quanh khuôn mặt.
  static void _drawWarped(ui.Canvas c, ui.Image im, Warp warp, List<FaceInfo> faces, ui.FilterQuality quality) {
    final w = im.width.toDouble(), h = im.height.toDouble();
    List<double> lines(double long, double base, double Function(FaceInfo f, int i) at) {
      final out = <double>[0];
      final spots = [
        for (final f in faces)
          () {
            final s = _wide(f, im.width, im.height), a = at(f, 1);
            return (a - s * 1.1, a + s * 1.1, math.max(3.0, s / 22));
          }(),
      ];
      while (out.last < long && out.length < 170) {
        var d = base;
        for (final (a, b, fine) in spots) {
          if (out.last + base > a && out.last < b) d = math.min(d, fine);
        }
        out.add(math.min(long, out.last + d));
      }
      if (out.last < long) out.add(long);
      return out;
    }

    final base = math.min(w, h) / 42;
    final xs = lines(w, base, (f, i) => f.u(i) * w), ys = lines(h, base, (f, i) => f.v(i) * h);
    final nx = xs.length, ny = ys.length;
    final pos = Float32List(nx * ny * 2), tex = Float32List(nx * ny * 2), idx = Uint16List((nx - 1) * (ny - 1) * 6);
    for (var j = 0, o = 0; j < ny; j++) {
      for (var i = 0; i < nx; i++, o += 2) {
        pos[o] = xs[i];
        pos[o + 1] = ys[j];
        final (x, y) = warp.source(xs[i] - .5, ys[j] - .5);
        tex[o] = x + .5;
        tex[o + 1] = y + .5;
      }
    }
    for (var j = 0, o = 0; j < ny - 1; j++) {
      for (var i = 0; i < nx - 1; i++, o += 6) {
        final a = j * nx + i, b = a + nx;
        idx[o] = a;
        idx[o + 1] = a + 1;
        idx[o + 2] = b;
        idx[o + 3] = a + 1;
        idx[o + 4] = b + 1;
        idx[o + 5] = b;
      }
    }
    _mesh(c, pos, tex, idx, im, ui.Paint()..filterQuality = quality);
  }

  /// Lưới tròn quanh đầu: [rows] vòng, mỗi vòng [HeadEdge.rays] đỉnh. [at] cho chỗ vẽ, chỗ lấy màu và độ đục của từng đỉnh.
  static void _ring(ui.Canvas c, ui.Image? im, int rows, ui.FilterQuality quality, (double, double, double, double, double) Function(int row, int ray) at, {double Function(int ray, int channel)? shade}) {
    const n = HeadEdge.rays;
    final pos = Float32List(rows * n * 2), tex = Float32List(rows * n * 2), tint = Int32List(rows * n), idx = Uint16List((rows - 1) * n * 6);
    for (var j = 0, o = 0; j < rows; j++) {
      for (var k = 0; k < n; k++, o++) {
        final (x, y, u, v, a) = at(j, k);
        pos[o * 2] = x;
        pos[o * 2 + 1] = y;
        tex[o * 2] = u;
        tex[o * 2 + 1] = v;
        var rgb = 0xFFFFFF;
        if (shade != null) {
          int v(int ch) => (shade(k, ch) * 255).round().clamp(0, 255);
          rgb = v(0) << 16 | v(1) << 8 | v(2);
        }
        tint[o] = (a * 255).round().clamp(0, 255) << 24 | rgb;
      }
    }
    for (var j = 0, o = 0; j < rows - 1; j++) {
      for (var k = 0; k < n; k++, o += 6) {
        final a = j * n + k, b = j * n + (k + 1) % n;
        idx[o] = a;
        idx[o + 1] = b;
        idx[o + 2] = a + n;
        idx[o + 3] = b;
        idx[o + 4] = b + n;
        idx[o + 5] = a + n;
      }
    }
    if (im == null) {
      final v = ui.Vertices.raw(ui.VertexMode.triangles, pos, indices: idx, colors: tint);
      c.drawVertices(v, ui.BlendMode.dst, ui.Paint());
      v.dispose();
      return;
    }
    _mesh(c, pos, tex, idx, im, ui.Paint()..filterQuality = quality, tint: tint, mix: ui.BlendMode.modulate);
  }

  /// Trả nền quanh người về đúng chỗ: chỗ vốn là nền thì lấy lại hình gốc, chỗ thân vừa nhường ra thì lấy từ tấm nền.
  /// Chỉ vẽ những ô nhỏ sát người mà phép nắn có đụng tới.
  void _drawStill(ui.Canvas c, ui.Image im, Warp warp, ((double, double) Function(double u, double v), (double, double)) crowd, double t, double k, ui.FilterQuality quality, [List<HeadLayer> heads = const []]) {
    const cells = 4, side = cells + 1;
    final (who, mid) = crowd;
    final w = im.width.toDouble(), h = im.height.toDouble(), cell = math.max(2.0, math.max(w, h) / 288), nx = (w / cell / cells).ceil(), ny = (h / cell / cells).ceil();
    final plates = track.ground.at(0, t * BeautyTrack.rate), sure = [for (var a = 0; a < 72; a++) Behind.trustOf(plates, a * math.pi / 36)];
    double off(double x, double y) {
      final (a, b) = warp.inside(x, y);
      final (u, v) = warp.still(x, y);
      return math.max((a - u).abs(), (b - v).abs());
    }

    final block = cell * cells, moved = Float32List((nx + 1) * (ny + 1));
    for (var j = 0, o = 0; j <= ny; j++) {
      for (var i = 0; i <= nx; i++, o++) {
        moved[o] = off(math.min(w, i * block) - .5, math.min(h, j * block) - .5);
      }
    }
    final pos = <double>[], own = <double>[], clear = <double>[], hide = <double>[];
    var x0 = w, y0 = h, x1 = 0.0, y1 = 0.0;
    for (var j = 0; j < ny; j++) {
      for (var i = 0; i < nx; i++) {
        final o = j * (nx + 1) + i;
        if (math.max(math.max(moved[o], moved[o + 1]), math.max(moved[o + nx + 1], moved[o + nx + 2])) < .3) continue;
        final from = clear.length;
        var top = 0.0;
        for (var y = 0; y < side; y++) {
          for (var x = 0; x < side; x++) {
            final px = math.min(w, i * block + x * cell), py = math.min(h, j * block + y * cell);
            final (sx, sy) = warp.inside(px - .5, py - .5);
            final (gx, gy) = warp.still(px - .5, py - .5);
            // Viền đầu dò riêng nên bám râu tóc kỹ hơn: chỗ đó nghe theo viền đầu.
            final body = heads.fold(who((sx + .5) / w, (sy + .5) / h).$1, (v, l) => math.max(v, l.cover(sx, sy)));
            final a = (1 - smoothstep(.15, .7, body)) * smoothstep(.3, 1.6, math.max((sx - gx).abs(), (sy - gy).abs())) * k * sure[(math.atan2(gy - mid.$2 * h, gx - mid.$1 * w) / math.pi * 36).round() % 72];
            top = math.max(top, a);
            pos.addAll([px, py]);
            own.addAll([gx + .5, gy + .5]);
            clear.add(a);
            hide.add(a <= 0 ? 0 : a * smoothstep(.01, .1, who((gx + .5) / w, (gy + .5) / h).$2));
          }
        }
        if (top < .01) {
          pos.length = own.length = from * 2;
          clear.length = hide.length = from;
          continue;
        }
        x0 = math.min(x0, i * block);
        y0 = math.min(y0, j * block);
        x1 = math.max(x1, (i + 1) * block);
        y1 = math.max(y1, (j + 1) * block);
      }
    }
    final many = clear.length ~/ (side * side);
    if (many == 0) return;
    void lay(ui.Image art, Float32List tex, int Function(int o) tint) {
      const most = 2500;
      for (var a = 0; a < many; a += most) {
        final b = math.min(many, a + most), at = a * side * side, end = b * side * side, idx = Uint16List((b - a) * cells * cells * 6);
        for (var n = 0, o = 0; n < b - a; n++) {
          for (var q = 0; q < cells * cells; q++, o += 6) {
            final v = n * side * side + q ~/ cells * side + q % cells;
            idx.setAll(o, [v, v + 1, v + side, v + 1, v + side + 1, v + side]);
          }
        }
        _mesh(c, Float32List.fromList(pos.sublist(at * 2, end * 2)), Float32List.sublistView(tex, at * 2, end * 2), idx, art, ui.Paint()..filterQuality = quality, tint: Int32List.fromList([for (var o = at; o < end; o++) tint(o)]), mix: ui.BlendMode.modulate);
      }
    }

    int byte(double v) => (v * 255).round().clamp(0, 255);
    lay(im, Float32List.fromList(own), (o) => byte(clear[o]) << 24 | 0xFFFFFF);
    for (final back in track.ground.at(0, t * BeautyTrack.rate)) {
      final plate = back.plate, art = plate.image;
      if (art == null) continue;
      final kx = plate.fw / w, ky = plate.fh / h, tex = Float32List(own.length);
      for (var o = 0; o < own.length; o += 2) {
        final (u, v) = back.at(own[o] * kx, own[o + 1] * ky);
        tex[o] = u;
        tex[o + 1] = v;
      }
      final light = [for (var a = 0; a < 72; a++) [for (var ch = 0; ch < 3; ch++) byte(back.gain(a * math.pi / 36, ch) / 4)]];
      // Màu đỉnh chỉ làm tối được: vẽ ở một phần tư độ sáng rồi nhân bốn cả lớp.
      c.saveLayer(ui.Rect.fromLTRB(x0, y0, x1, y1), ui.Paint()..colorFilter = _lift);
      lay(art, tex, (o) {
        final l = light[(math.atan2(own[o * 2 + 1] - mid.$2 * h, own[o * 2] - mid.$1 * w) / math.pi * 36).round() % 72];
        return byte(hide[o] * back.alpha) << 24 | l[0] << 16 | l[1] << 8 | l[2];
      });
      c.restore();
    }
  }

  static const _lift = ui.ColorFilter.matrix([4, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 1, 0]);

  /// Bù phần nền mà đầu vừa nhường ra, lấy từ tấm nền [back] đã dời theo máy quay và chỉnh sáng cho khớp khung này.
  static void _drawBehind(ui.Canvas c, Warp? base, ui.Image im, HeadLayer l, Behind back, ui.FilterQuality quality, {double k = 1, (double, double)? mid}) {
    final part = k;
    const rows = 9, out = 4;
    final plate = back.plate, art = plate.image;
    if (art == null) return;
    final fs = l.m.fs, sx = plate.fw / im.width, sy = plate.fh / im.height;
    double angle(int k) => k * 2 * math.pi / HeadEdge.rays;
    // Tấm chung đo độ sáng theo hướng nhìn từ giữa người.
    final way = [
      for (var k = 0; k < HeadEdge.rays; k++)
        if (mid == null) angle(k) else if (l.m.at(angle(k), l.radius(k) + l.soft * 2) case (final x, final y)) math.atan2(y - mid.$2, x - mid.$1),
    ];
    (double, double, double, double, double) at(int j, int k) {
      // Phủ ra ngoài viền một quãng để che hết sợi tóc còn sót, nhưng không lấn sang vai, cổ.
      final free = math.max(0.0, l.gap(k) - l.soft * 2), i = j - (rows - 1 - out);
      // Đầu có quầng sáng thì thay luôn cả quầng, kẻo quầng cũ còn treo ở chỗ đầu đã rời đi.
      final rim = l.radius(k) + l.soft * 2 + math.min(fs * (.1 + .08 * back.glow), free * .35), fade = math.max(l.soft, math.min(fs * (.14 + .22 * back.glow), free * .5));
      final r = i >= 0 ? rim + fade * i / out : rim + math.min(fs * .62, rim * .9) * i / (rows - 1 - out);
      final (x, y) = l.m.at(angle(k), r);
      final (px, py) = _moved(base, x, y);
      final (tx, ty) = back.at(x * sx, y * sy);
      return (px, py, tx, ty, part * back.alpha * l.open(k) * smoothstep(0, fs * .15, l.gap(k)) * (1 - smoothstep(0, out.toDouble(), i.toDouble())));
    }

    // Màu đỉnh chỉ làm tối được: vẽ ở một phần tư độ sáng rồi nhân bốn cả lớp.
    c.saveLayer(ui.Rect.fromCircle(center: ui.Offset(l.m.cx, l.m.cy), radius: fs * 2.6), ui.Paint()..colorFilter = _lift);
    _ring(c, art, rows, quality, at, shade: (k, ch) => back.gain(way[k], ch) / 4);
    c.restore();
    final plain = [for (final a in way) back.plain(a)];
    if (plain.every((e) => e.$4 < .02)) return;
    _ring(c, null, rows, quality, (j, k) {
      final (x, y, u, v, a) = at(j, k);
      return (x, y, u, v, a * plain[k].$4);
    }, shade: (k, ch) => (ch == 0 ? plain[k].$1 : ch == 1 ? plain[k].$2 : plain[k].$3) / 255);
  }

  static void _drawHead(ui.Canvas c, ui.Image im, Warp warp, HeadLayer l, ui.FilterQuality quality) {
    // Các vòng trong lòng đầu, hai vòng ở viền cho tóc tan vào nền, rồi phần nối xuống cổ vai.
    const inner = 21, neck = 9, rows = inner + 2 + neck;
    final fs = l.m.fs;
    _ring(c, im, rows, quality, (j, k) {
      final e = l.radius(k), s = l.soft;
final edge = e + s * 2, r = j < inner ? e * j / (inner - 1) : j < inner + 2 ? e + s * (j - inner + 1) : edge + math.max(s, fs * 1.72 - edge) * (j - inner - 1) / neck;
      final (x, y) = l.m.at(k * 2 * math.pi / HeadEdge.rays, r);
      final (px, py) = warp.placed(x, y);
      return (px, py, x, y, l.cover(x, y));
    });
  }

  static bool bareForTest = false;
  static final _still = Float64List.fromList([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);

  static void _mesh(ui.Canvas c, Float32List pos, Float32List tex, Uint16List idx, ui.Image im, ui.Paint paint, {Int32List? tint, ui.BlendMode mix = ui.BlendMode.srcOver}) {
    if (idx.isEmpty) return;
    final sh = ui.ImageShader(im, ui.TileMode.clamp, ui.TileMode.clamp, _still, filterQuality: ui.FilterQuality.medium);
    final v = ui.Vertices.raw(ui.VertexMode.triangles, pos, textureCoordinates: tex, indices: idx, colors: tint);
    c.drawVertices(v, mix, paint..shader = sh);
    v.dispose();
  }

  /// Điểm của hình gốc nằm ở đâu sau khi uốn.
  static (double, double) _moved(Warp? warp, double x, double y) => warp?.placed(x, y) ?? (x, y);

  static ui.Paint _dark(double k) => ui.Paint()
    ..color = ui.Color.fromRGBO(255, 255, 255, k)
    ..blendMode = ui.BlendMode.multiply;
  static ui.Paint _light(double k) => ui.Paint()
    ..color = ui.Color.fromRGBO(255, 255, 255, k)
    ..blendMode = ui.BlendMode.plus;

  /// Mỗi đỉnh lưới hướng sang bên bao nhiêu (radian) khi mặt nhìn thẳng: coi đầu như hình trụ, hai tai ở ±72°.
  static Float32List _angles(FaceInfo f, Float32List uv) {
    final size = uv[2] / math.max(1e-6, f.u(1)), turn = f.turn(1), r = f.span(1) * size / 2 / .95;
    final dx = f.u(152) - f.u(10), dy = f.v(152) - f.v(10), l = math.max(1e-6, math.sqrt(dx * dx + dy * dy));
    double at(int i) => (uv[i * 2] * dy - uv[i * 2 + 1] * dx) / l;
    final mid = (at(234) + at(454)) / 2 - r * .31 * math.sin(turn);
    return Float32List.fromList([for (var i = 0; i < meshPoints; i++) math.asin(((at(i) - mid) / r).clamp(-1.0, 1.0)) - turn]);
  }

  /// Phần góp của từng lớp: khung mẫu càng giống lúc này càng nhiều, đổi dần theo thời gian chứ không nhảy.
  static List<double> _mix(List<_Layers> ls, Look now) {
    if (ls.length == 1) return const [1];
    final d = [for (final l in ls) math.pow(_apart(l.from.look, now), 2).toDouble()], low = d.reduce(math.min);
    final w = [for (final v in d) math.max(0.0, math.exp(-(v - low) / .9) - .06)], sum = w.reduce((a, b) => a + b);
    return [for (final v in w) v / sum];
  }

  void _makeup(ui.Canvas c, FaceInfo f, double k, ParamMap p, List<_Layers>? ls, Warp? warp, double w, double h, Float32List? seen, Look now, double tone) {
    final l = ls?.firstOrNull;
    final m = meshOf(f, w, h);
    if (warp != null) {
      for (var i = 0; i < meshPoints; i++) {
        final (x, y) = _moved(warp, m[i * 2], m[i * 2 + 1]);
        m[i * 2] = x;
        m[i * 2 + 1] = y;
      }
    }
    final fs = f.span(w / h) * h, turn = f.turn(w / h);
    if (fs < 14) return;
    // Quay mặt đi thì phần da dần khuất nhạt trước, không tắt cả lớp cùng lúc.
    final facing = l == null ? null : Float32List.fromList([for (final a in l.angles) smoothstep(-.05, .28, math.cos(a + turn))]);
    if (l?.mul != null) {
      final idx = meshFacing(m), mix = _mix(ls!, now);
      final own = [
        for (final o in ls) Float32List.fromList([for (final a in o.angles) .02 + smoothstep(.05, .45, math.cos(a + o.turn))]),
      ];
      for (final (n, o) in ls.indexed) {
        if (mix[n] <= 0) continue;
        final amount = Float32List(meshPoints);
        for (var i = 0; i < meshPoints; i++) {
          var sum = 0.0;
          for (var j = 0; j < ls.length; j++) {
            sum += mix[j] * own[j][i];
          }
          amount[i] = k * (seen?[i] ?? 1) * facing![i] * mix[n] * own[n][i] / sum;
        }
        // Cảnh tối đi thì phấn sáng cũng tối theo, không phát sáng trên mặt.
        final light = (tone / math.max(8, o.from.tone)).clamp(.3, 1.4);
        // Chỗ bị tóc, tay che: lớp đậm về trắng, lớp sáng về đen, nghĩa là không đổi gì.
        Int32List gray(double Function(double a) f) => Int32List.fromList([
              for (final a in amount)
                if ((f(a) * 255).round().clamp(0, 255) case final g) 0xFF000000 | g << 16 | g << 8 | g,
            ]);
        _mesh(c, m, o.uv, idx, o.mul!, _dark(1), tint: gray((a) => 1 - a), mix: ui.BlendMode.screen);
        _mesh(c, m, o.uv, idx, o.add!, _light(1), tint: gray((a) => a * light), mix: ui.BlendMode.modulate);
      }
    }
    double mean(Float32List v, List<int> ids) => ids.fold<double>(0, (a, i) => a + v[i]) / ids.length;
    double shown(List<int> ids) => k * (seen == null ? 1 : smoothstep(.3, .9, mean(seen, ids))) * (facing == null ? 1 : mean(facing, ids));
    ui.Path loop(List<int> ids) => ui.Path()..addPolygon([for (final i in ids) ui.Offset(m[i * 2], m[i * 2 + 1])], true);

    if (l?.lensMul case final mul?) {
      for (final (mid, eye) in [(468, eyeRight), (473, eyeLeft)]) {
        final (cx, cy) = _moved(warp, f.u(mid) * w, f.v(mid) * h);
        var rad = 0.0;
        for (var i = 1; i <= 4; i++) {
          final (x, y) = _moved(warp, f.u(mid + i) * w, f.v(mid + i) * h);
          rad += math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy)) / 4;
        }
        final (rx, ry, rr) = l!.iris[mid]!;
        if (rad < 1 || rr < 1) continue;
        final a = shown(eye);
        if (a < .02) continue;
        c.save();
        c.clipPath(loop(eye));
        final src = ui.Rect.fromCircle(center: ui.Offset(rx, ry), radius: rr * 1.15), dst = ui.Rect.fromCircle(center: ui.Offset(cx, cy), radius: rad * 1.15);
        c.drawImageRect(mul, src, dst, _dark(a)..filterQuality = ui.FilterQuality.medium);
        c.drawImageRect(l.lensAdd!, src, dst, _light(a)..filterQuality = ui.FilterQuality.medium);
        c.restore();
      }
    }
    // Mắt sáng, răng trắng: ánh sáng mềm, chỗ vốn sáng thì sáng thêm, chỗ tối giữ nguyên.
    void soft(String id, List<List<int>> areas, ui.Color color, double blur) {
      for (final area in areas) {
        final a = (p['makeup.$id'] ?? 0) / 100 * shown(area);
        if (a <= 0) continue;
        c.drawPath(
          loop(area),
          ui.Paint()
            ..color = color.withValues(alpha: a.clamp(0.0, 1.0))
            ..blendMode = ui.BlendMode.softLight
            ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, fs * blur),
        );
      }
    }

    soft('bright', const [eyeLeft, eyeRight], const ui.Color(0xFFE2ECFF), .006);
    soft('teeth', const [lipsInner], const ui.Color(0xFFD9E6FF), .006);
  }

  static (double, double, double) _iris(FaceInfo f, int mid) {
    final x = f.u(mid) * _side, y = f.v(mid) * _side;
    var r = 0.0;
    for (var i = 1; i <= 4; i++) {
      r += math.sqrt(math.pow(f.u(mid + i) * _side - x, 2) + math.pow(f.v(mid + i) * _side - y, 2)) / 4;
    }
    return (x, y, r);
  }
}

Future<RgbaImage> _pixels(ui.Image im) async {
  final d = (await im.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  return RgbaImage(im.width, im.height, d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes));
}
