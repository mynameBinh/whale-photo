import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../engine/ai/face_mesh.dart';
import '../engine/ai/makeup.dart';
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
  const BeautyNeed({this.cover = false, this.body = false});
  BeautyNeed.of(ParamMap p) : this(cover: makeupOn(p), body: bodyShapeOn(p));

  /// Tóc, tay che mặt (cho son phấn).
  final bool cover;
  final bool body;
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
      return out(FaceInfo(_blend([f.pts, g.pts], [1 - s, s]), 1), 1, b - a <= 4 ? 1 : 1 - smoothstep(.6, 4.5, far));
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
    final shape = gone ? 1 - smoothstep(1, now == null ? 7 : 11, d) : 1.0;
    return shape <= .01 ? null : out(at(i, du, dv), shape, gone ? 1 - smoothstep(.6, 4.5, d) : 1);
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
    final lost = <int, (FaceInfo, int)>{}, shelf = <int, RgbaImage>{};
    Uint8List? shot;
    var prev = -9, since = 99, sinceBody = 99, sinceCover = 99, moving = false;
    for (final (n, i) in want.indexed) {
      if (stop?.call() ?? false) return;
      final doFace = !seen.contains(i), doBody = need.body && !posed.contains(i), doCover = need.cover && !covered.contains(i);
      if (!doFace && !doBody && !doCover) {
        onStep?.call(n + 1);
        continue;
      }
      final im = await read(i);
      if (stop?.call() ?? false) return;
      if (im == null) {
        // Khung cuối clip có thể thiếu.
        if (doFace) seen.add(i);
        if (doBody) posed.add(i);
        if (doCover) covered.add(i);
        continue;
      }
      if (i != prev + 1) {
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
      if (before != null && _otherScene(before, view)) {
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
      if (doBody) {
        sinceBody++;
        final lost = last.isEmpty || on.keys.any((k) => !last.containsKey(k) && !bodies[k].containsKey(i - 1));
        final search = sinceBody >= 12 || lost && sinceBody >= 4;
        if (search) sinceBody = 0;
        final found = await ai.followBodies(im, last, on, maskSide: im.width < im.height ? 72 : 112, search: search);
        last = {for (final e in found.entries) (e.key < 0 ? _whoseBody(e.value, i, found.keys.toSet()) : e.key): e.value};
        last.forEach((who, p) => bodies[who][i] = _Pose(p.pts, Uint8List.fromList([for (final v in p.mask) (v * 255).round().clamp(0, 255)]), p.mw, p.mh));
        posed.add(i);
        _room = null;
      }
      onStep?.call(n + 1);
    }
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

  /// Mặt vừa thấy là ai: người đã mất dấu giống nhất (chỗ đứng, nét mặt), không còn ai thì là người mới.
  int _whoIs(FaceInfo f, int i, Set<int> busy, double aspect, Map<int, PoseInfo> now) {
    // Người vừa quay mặt lại: vẫn là người có dáng ở đúng chỗ đó.
    final wide = math.max(1e-4, (f.u(454) - f.u(234)).abs());
    for (final e in now.entries) {
      if (!busy.contains(e.key) && (e.value.u(0) - f.u(1)).abs() < wide * .6 && (e.value.v(0) - f.v(1)).abs() < wide * aspect * .6) return e.key;
    }
    int? best;
    var low = double.infinity;
    for (final (who, m) in people.indexed) {
      if (busy.contains(who) || m.isEmpty) continue;
      final near = m.keys.reduce((a, b) => (a - i).abs() <= (b - i).abs() ? a : b), gap = (near - i).abs();
      final far = math.min(2.0, _moved(m[near]!, f.pts, 1, 454, 234, 2)) * math.exp(-gap / 12);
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
      for (var k = i - 1; k >= i - 20; k--) {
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

  bool _has(int i, BeautyNeed n) => track.seen.contains(i) && (!n.body || track.posed.contains(i)) && (!n.cover || track.covered.contains(i));
  bool covers(double from, double to, BeautyNeed need) => _samples(from, to).every((i) => _has(i, need));

  /// Đọc lại kết quả dò của lần mở trước, và nhớ chỗ ghi.
  Future<void> remember(File f) async {
    if (_saved?.path == f.path) return;
    final first = _saved == null;
    _saved = f;
    if (!first || track.seen.isNotEmpty || track.posed.isNotEmpty) return _write();
    try {
      if (f.existsSync()) track.unpack(await f.readAsBytes());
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
    final warp = _warp(p, faces, t, im.width, im.height);
    if (warp == null) {
      c.drawImage(im, ui.Offset.zero, ui.Paint()..filterQuality = quality);
    } else {
      _drawWarped(c, im, warp, [for (final f in faces) if (f != null) f.face], quality);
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
    return Warp.of(q, Analysis(faces: doFace ? [for (final f in faces) f?.face ?? _absent] : const [], pose: everybody([for (final b in bodies.values) b.$1]), bodies: {for (final e in bodies.entries) e.key: e.value.$1}), w, h, step: math.max(1, step), room: track.room);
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

  static final _still = Float64List.fromList([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);

  static void _mesh(ui.Canvas c, Float32List pos, Float32List tex, Uint16List idx, ui.Image im, ui.Paint paint, {Int32List? tint, ui.BlendMode mix = ui.BlendMode.srcOver}) {
    if (idx.isEmpty) return;
    final sh = ui.ImageShader(im, ui.TileMode.clamp, ui.TileMode.clamp, _still, filterQuality: ui.FilterQuality.medium);
    final v = ui.Vertices.raw(ui.VertexMode.triangles, pos, textureCoordinates: tex, indices: idx, colors: tint);
    c.drawVertices(v, mix, paint..shader = sh);
    v.dispose();
  }

  /// Điểm của hình gốc nằm ở đâu sau khi uốn.
  static (double, double) _moved(Warp? warp, double x, double y) {
    if (warp == null) return (x, y);
    var a = x, b = y;
    for (var i = 0; i < 5; i++) {
      final (sx, sy) = warp.source(a - .5, b - .5);
      a += x - sx - .5;
      b += y - sy - .5;
    }
    return (a, b);
  }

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
