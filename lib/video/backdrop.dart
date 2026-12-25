import 'dart:io' show zlib;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import '../engine/ai/extend.dart';
import '../engine/ai/head.dart';
import '../engine/ai/matte.dart';
import '../engine/ai/models.dart';
import '../engine/ai/raster.dart';
import '../engine/pipeline.dart';

/// Máy quay đã dời, xoay, phóng bao nhiêu: (x, y) → (ax − by + u, bx + ay + v).
class Shift {
  const Shift(this.a, this.b, this.u, this.v);
  static const none = Shift(1, 0, 0, 0);
  final double a, b, u, v;

  (double, double) at(double x, double y) => (a * x - b * y + u, b * x + a * y + v);

  /// Làm phép này rồi tới phép [n].
  Shift then(Shift n) {
    final (x, y) = n.at(u, v);
    return Shift(n.a * a - n.b * b, n.b * a + n.a * b, x, y);
  }

  Shift get back {
    final d = math.max(1e-9, a * a + b * b), p = a / d, q = -b / d;
    return Shift(p, q, -(p * u - q * v), -(q * u + p * v));
  }

  Shift mix(Shift o, double k) => Shift(a + (o.a - a) * k, b + (o.b - b) * k, u + (o.u - u) * k, v + (o.v - v) * k);
  double get scale => math.sqrt(a * a + b * b);

  List<int> get row => [(a * 1e6).round(), (b * 1e6).round(), (u * 100).round(), (v * 100).round()];
  static Shift of(List<int> r) => Shift(r[0] / 1e6, r[1] / 1e6, r[2] / 100, r[3] / 100);
}

/// Tấm nền sạch sau đầu một người, dùng chung cho cả cảnh: gom từ mọi khung, máy quay lia tới đâu thì rộng ra tới đó.
/// Chỗ không khung nào thấy mới phải vẽ thêm, và chỉ vẽ một lần. Nhờ vậy nền là một, không mỗi lúc một khác.
class Plate {
  Plate(this.x0, this.y0, this.w, this.h, this.fw, this.fh, {this.since = 0, this.linked = false});

  /// Phần được lưu lại, tính theo tọa độ của khung [fw]×[fh] lúc mở tấm.
  int x0, y0, w, h;
  final int fw, fh;

  /// Mẫu đầu tiên của tấm, và có nối tiếp tấm trước (cùng một nền) không.
  final int since;
  final bool linked;

  /// Ảnh đã nén để lưu, và ảnh đã mở để vẽ.
  Uint8List file = Uint8List(0);
  ui.Image? image;

  _Work? _work;
  Uint8List _px = Uint8List(0);

  /// 1 = điểm này là vẽ thêm, không phải nền thật.
  Uint8List _made = Uint8List(0);

  /// Tấm liền trước, liền sau, và phép đưa tấm trước sang tấm này, tấm này sang tấm sau.
  (Plate, Link)? _prev, _next;
  bool _fresh = false;
  int _who = -1;
  final _strips = <(int, int), (HeadEdge, Uint8List)>{};
}

/// Phần đang gom của một tấm. Chỉ có khi đang dò.
class _Work {
  _Work(this.x, this.y, this.w, this.h)
      : sum = Float32List(w * h * 3),
        wt = Float32List(w * h),
        best = Float32List(w * h),
        own = Float32List(w * h),
        vote = Uint8List(w * h),
        when = Uint8List(w * h);

  int x, y, w, h;

  // Tổng màu, tổng sức nặng, và lần thấy rõ nhất của từng điểm.
  // Chỉ lần thấy rõ nhất mới nói lên có đúng là nền không: nhiều lần thấy lờ mờ cộng lại vẫn là lờ mờ.
  // [own] như [best] nhưng chỉ tính những lần tự thấy, không tính phần mượn của tấm khác.
  Float32List sum, wt, best, own;

  /// Lần đầu thấy rõ từng điểm là khung thứ mấy của tấm: đèn đóm đổi dần nên mỗi lúc một tông.
  Uint8List when;

  /// Bao nhiêu khung đồng ý với màu đang giữ. Khung sau thấy khác thì trừ đi, hết phiếu là thay:
  /// người đi ngang, đuôi tóc bay chỉ có mặt thoáng qua nên nền thật luôn thắng.
  Uint8List vote;
  int age = 0;

  /// Phần cần có nền (trái, trên, phải, dưới), và những chỗ đầu từng che.
  (double, double, double, double)? need;
  final spots = <(double, double, double)>[];

  // Điểm mốc để bám nền: chỗ đứng, nét ở đó (nhìn kỹ và nhìn thoáng) và hướng của nét.
  Float32List mx = Float32List(0), my = Float32List(0), mt = Float32List(0), mw = Float32List(0), gx = Float32List(0), gy = Float32List(0);

  void want(double l, double t, double r, double b) {
    final n = need;
    need = n == null ? (l, t, r, b) : (math.min(n.$1, l), math.min(n.$2, t), math.max(n.$3, r), math.max(n.$4, b));
  }

  /// Nới ra cho đủ khung chữ nhật này. False = rộng quá mức nên thôi.
  bool grow(double l, double t, double r, double b, int most) {
    if (l >= x && t >= y && r <= x + w && b <= y + h) return true;
    const more = 40;
    final nx = l < x ? l.floor() - more : x, ny = t < y ? t.floor() - more : y;
    final nw = (r > x + w ? r.ceil() + more : x + w) - nx, nh = (b > y + h ? b.ceil() + more : y + h) - ny;
    if (nw * nh > most) return false;
    final o = _Work(nx, ny, nw, nh);
    for (var j = 0; j < h; j++) {
      final from = j * w, to = (j + y - ny) * nw + x - nx;
      o.sum.setRange(to * 3, (to + w) * 3, sum, from * 3);
      o.wt.setRange(to, to + w, wt, from);
      o.best.setRange(to, to + w, best, from);
      o.own.setRange(to, to + w, own, from);
      o.when.setRange(to, to + w, when, from);
      o.vote.setRange(to, to + w, vote, from);
    }
    x = nx;
    y = ny;
    w = nw;
    h = nh;
    sum = o.sum;
    wt = o.wt;
    best = o.best;
    own = o.own;
    when = o.when;
    vote = o.vote;
    return true;
  }
}

/// Tấm nền nằm ở đâu trong một khung ([m]: tấm → khung), và độ sáng cần chỉnh theo từng hướng quanh đầu cho khớp khung đó.
class Spot {
  Spot(this.plate, this.m, [this.gain, this.bend]);
  final int plate;
  final Shift m;
  Uint8List? gain;
  Bend? bend;

  /// Điểm (x, y) của khung nằm ở đâu trên tấm.
  (double, double) from(double x, double y) {
    final (dx, dy) = bend?.at(x, y) ?? (0.0, 0.0);
    return _back.at(x - dx, y - dy);
  }

  late final _back = m.back;
}

/// Máy quay vừa đi vừa quay thì vật gần trôi nhanh hơn vật xa, một phép dời chung không khít được cả hai.
/// Lưới [n]×[n] trên khung ghi mỗi vùng phải xê thêm bao nhiêu (phần tư điểm ảnh).
class Bend {
  Bend(this.w, this.h, this.raw);
  static const n = 7, size = n * n * 2;
  final int w, h;
  final Int8List raw;

  (double, double) at(double x, double y) {
    final fx = (x / w * (n - 1)).clamp(0.0, n - 1.001), fy = (y / h * (n - 1)).clamp(0.0, n - 1.001), i = fx.floor(), j = fy.floor(), u = fx - i, v = fy - j, o = (j * n + i) * 2;
    double of(int c) => ((raw[o + c] * (1 - u) + raw[o + 2 + c] * u) * (1 - v) + (raw[o + n * 2 + c] * (1 - u) + raw[o + n * 2 + 2 + c] * u) * v) / 4;
    return (of(0), of(1));
  }

  /// Gộp hai lần xê (hoặc bớt đi, [k] = -1).
  static Bend? join(Bend? a, Bend? b, [int k = 1]) =>
      b == null ? a : Bend(b.w, b.h, Int8List.fromList([for (var i = 0; i < size; i++) ((a?.raw[i] ?? 0) + k * b.raw[i]).clamp(-127, 127)]));
}

/// Tấm trước nối sang tấm sau: cùng một nền nhìn từ hai lúc.
class Link {
  Link(this.m, this.bend);
  final Shift m;
  final Bend? bend;
  late final _back = m.back;

  /// Điểm của tấm trước nằm ở đâu trên tấm sau, và ngược lại.
  (double, double) there(double x, double y) {
    final (u, v) = m.at(x, y);
    final (dx, dy) = bend?.at(u, v) ?? (0.0, 0.0);
    return (u + dx, v + dy);
  }

  (double, double) here(double x, double y) {
    final (dx, dy) = bend?.at(x, y) ?? (0.0, 0.0);
    return _back.at(x - dx, y - dy);
  }
}

/// Một tấm nền sẵn sàng để vẽ ở một thời điểm.
class Behind {
  Behind(this.plate, Shift m, this.alpha, this._a, this._b, this._k, [this._p, this._q, double? light]) : _light = light ?? _k, _back = m.back;
  final Plate plate;
  final Shift _back;
  final double alpha;
  final Uint8List? _a, _b;
  final double _k;

  /// Độ sáng đang nghiêng về mẫu sau tới đâu. Khác [_k] lúc đèn chớp: đèn đổi trong một khung, máy thì dời đều.
  final double _light;
  final Bend? _p, _q;

  /// Điểm của khung (cỡ lúc dò) nằm ở đâu trong ảnh của tấm.
  (double, double) at(double x, double y) {
    final (ax, ay) = _p?.at(x, y) ?? (0.0, 0.0);
    final (bx, by) = _q?.at(x, y) ?? (0.0, 0.0);
    final (u, v) = _back.at(x - ax - (bx - ax) * _k, y - ay - (by - ay) * _k);
    return (u - plate.x0, v - plate.y0);
  }

  /// Nhân màu tấm nền với bao nhiêu (0..4) ở hướng [angle], kênh [c].
  double gain(double angle, int c) => _a == null && _b == null ? 1 : _along(angle, c, 0) / Backdrop.one;

  double _along(double angle, int c, int from) {
    final a = _a ?? _b!, b = _b ?? _a!;
    const n = Backdrop.ways;
    final x = angle / (2 * math.pi) % 1 * n, i = x.floor() % n, j = (i + 1) % n, f = x - x.floor();
    double at(Uint8List g) => g[from + i * 3 + c] * (1 - f) + g[from + j * 3 + c] * f;
    return at(a) * (1 - _light) + at(b) * _light;
  }

  /// Màu nền sát viền ở hướng [angle] (đỏ, lục, lam, 0..255), và nên dùng thẳng màu ấy tới đâu (0..1).
  /// Đèn chớp làm sáng tối lệch hẳn lúc gom tấm thì nhân lên chỉ ra vệt bẩn: lấy màu tường ngay cạnh thay vào.
  (double, double, double, double) plain(double angle) {
    if (_a == null && _b == null) return (0, 0, 0, 0);
    double at(int c) => _along(angle, c, Backdrop.ways * 3);
    final g = (gain(angle, 0) + gain(angle, 1) + gain(angle, 2)) / 3, far = g <= 0 ? 0.0 : math.log(g).abs();
    return (at(0), at(1), at(2), smoothstep(.45, .9, far));
  }

  /// Ở hướng [angle] tấm nền khớp với hình thật tới đâu (0..1).
  double trust(double angle) {
    final a = _a ?? _b, b = _b ?? _a;
    if (a == null || b == null) return 1;
    const n = Backdrop.ways;
    final x = angle / (2 * math.pi) % 1 * n, i = x.floor() % n, j = (i + 1) % n, f = x - x.floor();
    double at(Uint8List g) => (g[n * 6 + i] * (1 - f) + g[n * 6 + j] * f) / 255;
    return at(a) * (1 - _k) + at(b) * _k;
  }

  /// Như [trust] khi mấy tấm vẽ chồng lên nhau.
  static double trustOf(List<Behind> all, double angle) => all.fold(1, (t, b) => t + (b.trust(angle) - t) * b.alpha);

  /// Quầng sáng quanh đầu mạnh tới đâu (0..1).
  double get glow {
    double of(Uint8List? g) => (g?.last ?? 0) / 255;
    return of(_a ?? _b) * (1 - _k) + of(_b ?? _a) * _k;
  }
}

class Backdrop {
  /// Những mẫu mà đèn vừa chớp ngay trước đó: khung nằm giữa nghiêng về mẫu này bao nhiêu phần trăm.
  final flash = <int, int>{};

  /// Từng thấy rõ tới mức này thì coi là nền thật.
  static const _known = .22;
  static const ways = 24;

  /// Mỗi khung ghi độ sáng theo từng hướng, màu nền sát viền theo từng hướng, tấm khớp tới đâu theo từng hướng, rồi tới độ mạnh của quầng sáng.
  static const row = ways * 7 + 1;

  /// Độ sáng giữ nguyên ghi bằng số này; sáng nhất gấp bốn lần: đèn chớp thì chỗ đang tối đen có thể bừng lên.
  static const one = 63.75;

  /// Đổi tấm thì tan dần từ tấm này sang tấm kia trong chừng này mẫu mỗi bên.
  static const _melt = 6;
  final plates = <Plate>[];
  final spots = <Map<int, Spot>>[];

  /// Quanh chỗ đổi tấm: chỗ của tấm bên kia ở từng mẫu.
  final tail = <(int, int), List<Spot>>{};
  final _last = <int, int>{};
  final _rings = <(int, int), (Focus, Float32List)>{};
  int made = 0;

  // Nền lướt qua quá nhanh thì tấm nào cũng vừa mở đã hỏng: nghỉ một lúc, khỏi tốn máy vẽ nền không ai kịp nhìn.
  // Lần đầu nghỉ ngắn rồi thử lại (cú lia thường chỉ một thoáng), vẫn hỏng thì nghỉ lâu dần.
  final _opened = <int, List<int>>{}, _rest = <int, (int, int)>{};
  static const _quick = 2, _nap = 1, _long = 4, _worth = 7, _full = 16;

  void add() => spots.add({});

  /// Các tấm cần vẽ chồng ở mẫu [x], dưới trước trên sau. Rỗng = chưa có.
  List<Behind> at(int who, double x) {
    if (who >= spots.length) return const [];
    final m = spots[who];
    int? a, b;
    for (var i = x.floor(); i > x - 3 && a == null; i--) {
      if (m.containsKey(i)) a = i;
    }
    for (var i = x.ceil(); i < x + 3 && b == null; i++) {
      if (m.containsKey(i)) b = i;
    }
    if (a == null && b == null) return const [];
    var from = a ?? b!, to = b ?? a!;
    // Quá đầu hay cuối đoạn đã dò mà máy vẫn đang lia: đi tiếp theo đà, đừng để nền đứng khựng.
    if (a == null || b == null) {
      final next = [for (var d = 1; d < 4; d++) a == null ? from + d : from - d].where((i) => m[i]?.plate == m[from]!.plate).firstOrNull;
      if (next != null) (from, to) = a == null ? (from, next) : (next, from);
    }
    final way = from == to ? 0.0 : (x - from) / (to - from), k = way.clamp(0.0, 1.0);
    final side = from < to ? flash[to] : null, near = 2 * (x - to + 1).clamp(0.0, 1.0);
    final lit = side == null ? k : near < 1 ? near * side / 100 : side / 100 + (near - 1) * (1 - side / 100);
    Map<int, Spot> all(int i) => {for (final s in [m[i]!, ...?tail[(who, i)]]) s.plate: s};
    final p = all(from), q = all(to), out = <Behind>[];
    for (final id in {...p.keys, ...q.keys}.toList()..sort()) {
      final s = p[id] ?? q[id]!, t = q[id] ?? s, plate = plates[id];
      final alpha = plate.linked ? smoothstep(plate.since - _melt - .5, plate.since + _melt - .5, x) : p.containsKey(id) ? 1.0 : smoothstep(0, 1, k);
      if (alpha <= 0) continue;
      if (alpha >= 1) out.clear();
      out.add(Behind(plate, s.m.mix(t.m, way), out.isEmpty ? 1 : alpha, s.gain, t.gain, k, s.bend, t.bend, lit));
    }
    return out;
  }

  /// Xem mẫu [i]: máy quay đã dời đi đâu so với tấm đang có, gom thêm chỗ vừa lộ ra. Nền khác hẳn mới mở tấm mới.
  /// [far] = khung xa nhất còn cùng cảnh, [sure] = thứ đứng chắn trước nền, [hint] = chỗ khác đã đo được máy dời bao nhiêu từ một khung tới khung này.
  Future<void> follow(int who, int i, RgbaImage im, Focus sure, int far, {HeadEdge? edge, Shift? Function(int from)? hint}) async {
    final (rest, nap) = _rest[who] ?? (0, 0);
    if (!sure.any || i < rest && i > rest - nap - 4) return;
    final m = spots[who], old = _last[who], fine = Fine.of(im);
    final was = old != null && old >= far ? m[old] : null;
    (Plate, Link)? from;
    var sound = false;
    if (was != null && plates[was.plate]._work != null) {
      final p = plates[was.plate], work = p._work!;
      final before = [for (var k = old! - 1; k > old - 3; k--) if (m[k] case final s? when s.plate == was.plate) (k, s)].firstOrNull;
      final guess = before == null ? was.m : was.m.mix(before.$2.m, -(i - old) / (old - before.$1));
      var (now, like) = _match(work, fine, guess, sure);
      if (like < _same && before != null) {
        final (n, l) = _match(work, fine, was.m, sure);
        if (l > like) (now, like) = (n, l);
      }
      // Gần khớp mà chưa khít thường là do vật gần vật xa trôi khác nhau: khớp từng vùng rồi mới chấm lại.
      var (bend, fit) = like < _near ? (null, 0.0) : _bend(work, fine, now, sure, was.bend);
      like = math.max(like, fit);
      final known = hint?.call(p.since);
      sound = known != null;
      if (known case final other?) {
        final (b, l) = _bend(work, fine, other, sure, was.bend);
        if (l > like - .08) (now, bend, like) = (other, b, math.max(l, like));
      }
      final log = trace;
      if (log != null) log('${sure is HeadFocus ? 'đầu' : 'thân'} $who:$i xê ${bend == null ? 0 : [for (final v in bend.raw) v.abs()].reduce(math.max) / 4} tấm ${was.plate} giống ${like.toStringAsFixed(2)} dời ${now.row}');
      if (like >= _same && now.scale > .6 && now.scale < 1.7) {
        final (l, t, r, b) = _place(sure, now, im);
        if (work.grow(l, t, r, b, im.width * im.height * 5 ~/ 2)) {
          work.age++;
          _learn(work, im, sure, now, bend);
          if (work.age % 6 == 0 || work.age < 3) _mark(work);
          _keep(who, i, was.plate, now, im, sure, edge, bend);
          return;
        }
      }
      if (like >= _near) {
        from = (p, Link(now, bend));
      } else if (known != null) {
        from = (p, Link(known, null));
      }
    }
    // Nền lướt nhanh tới mức tấm nào cũng vừa mở đã hỏng thì cả đoạn không dùng tấm nữa: nắn mềm nhìn yên hơn, máy cũng đỡ nóng.
    // Trừ khi nơi khác đã đo chắc máy dời bao nhiêu: lúc đó các tấm vẫn nối khít với nhau.
    final opened = _opened[who] ??= [];
    if (opened.isNotEmpty && i < opened.last) opened.clear();
    // Tấm vừa rồi dùng được một đoạn dài thì không phải lướt nhanh: giữ lại nó, đếm lại từ đầu.
    if (was != null && (plates[was.plate]._work?.age ?? 0) >= _worth) opened.clear();
    if (!sound) opened.add(i);
    if (opened.length > _quick && i - opened[opened.length - 1 - _quick] < _quick * 7) {
      _forget(who, opened[opened.length - 1 - _quick]);
      final long = nap > 0 && i >= rest && i - rest < _quick * 7 + nap ? math.min(_long, nap * 2) : _nap;
      _rest[who] = (i + long, long);
      opened.clear();
      _last.remove(who);
      return;
    }
    final w = im.width, h = im.height, p = Plate(0, 0, w, h, w, h, since: i, linked: from != null), work = p._work = _Work(0, 0, w, h);
    if (from != null) {
      p._prev = from;
      from.$1._next = (p, from.$2);
    }
    _learn(work, im, sure, Shift.none);
    if (from != null) _borrow(work, from.$1._work!, from.$2.here);
    _mark(work);
    plates.add(p);
    p._who = who;
    // Tấm vừa hết lượt còn chờ tấm mới thấy thêm nền rồi truyền lại, và biết đâu cả đoạn sẽ bỏ. Qua hai tấm nữa mới vẽ cho xong.
    final mine = [for (final (k, q) in plates.indexed) if (q._who == who && q._work != null) k];
    for (final k in mine.take(math.max(0, mine.length - _quick - 1))) {
      await _settle(k, done: true);
    }
    if (from != null) {
      for (var j = i - _melt; j < i; j++) {
        if (m[j] case final s? when plates[s.plate] == from.$1) (tail[(who, j)] ??= []).add(Spot(plates.length - 1, from.$2.m.back.then(s.m), null, Bend.join(s.bend, from.$2.bend, -1)));
      }
    }
    _keep(who, i, plates.length - 1, Shift.none, im, sure, edge);
  }

  /// Bỏ nền của [who] từ mẫu [from] tới [to].
  void _forget(int who, int from, [int to = 1 << 40]) {
    bool out(int i) => i >= from && i <= to;
    final gone = {for (final e in spots[who].entries) if (out(e.key)) e.value.plate}, keep = {for (final m in spots) for (final e in m.entries) if (!identical(m, spots[who]) || !out(e.key)) e.value.plate};
    gone.removeAll(keep);
    spots[who].removeWhere((i, _) => out(i));
    for (final e in tail.entries) {
      e.value.removeWhere((s) => gone.contains(s.plate) || e.key.$1 == who && out(e.key.$2));
    }
    for (final (k, p) in plates.indexed) {
      p._strips.removeWhere((at, _) => at.$1 == who && out(at.$2));
      if (p._next case (final q, _)? when gone.contains(plates.indexOf(q))) p._next = null;
      if (!gone.contains(k)) continue;
      p
        .._work = null
        .._px = Uint8List(0)
        .._prev = null
        .._next = null
        .._fresh = false
        .._strips.clear()
        ..file = Uint8List(0);
    }
  }

  /// Từ mẫu [a] tới mẫu [b] máy quay dời bao nhiêu, đi qua cả những lần đổi tấm. Null = nền đứt quãng nên không biết.
  Shift? between(int who, int a, int b) {
    final m = spots[who], s = m[a], t = m[b];
    if (s == null || t == null) return null;
    var now = s.m.back, plate = s.plate;
    for (var i = a; plate != t.plate; i++) {
      if (i > b) return null;
      // Mẫu nằm trên cả hai tấm là chỗ bắc cầu.
      final all = <Spot>[if (m[i] case final e?) e, ...?tail[(who, i)]], here = all.where((e) => e.plate == plate).firstOrNull, next = all.where((e) => e.plate > plate).firstOrNull;
      if (here == null || next == null) continue;
      now = now.then(here.m).then(next.m.back);
      plate = next.plate;
    }
    return now.then(t.m);
  }

  /// Mẫu [i] có nền thật để lót không.
  bool has(int who, int i) => who < spots.length && spots[who][i] != null && plates[spots[who][i]!.plate].file.isNotEmpty;

  /// Nối với tấm từ mức này; dưới nữa mà còn trên [_near] thì vẫn là cùng một nền, chỉ là nhìn đã khác.
  static const _same = .45, _near = .32;

  /// Chỉ để kiểm tra.
  static void Function(String line)? trace;

  static (double, double, double, double) _place(Focus sure, Shift m, RgbaImage im) {
    final (l, t, r, b) = sure.box;
    final back = m.back;
    final x0 = l.clamp(0.0, im.width.toDouble()), x1 = r.clamp(0.0, im.width.toDouble()), y0 = t.clamp(0.0, im.height.toDouble()), y1 = b.clamp(0.0, im.height.toDouble());
    final all = [back.at(x0, y0), back.at(x1, y0), back.at(x0, y1), back.at(x1, y1)];
    return (all.map((e) => e.$1).reduce(math.min), all.map((e) => e.$2).reduce(math.min), all.map((e) => e.$1).reduce(math.max), all.map((e) => e.$2).reduce(math.max));
  }

  void _keep(int who, int i, int plate, Shift m, RgbaImage im, Focus sure, HeadEdge? edge, [Bend? bend]) {
    final p = plates[plate], work = p._work!, light = sure.bare;
    spots[who][i] = Spot(plate, m, null, bend);
    if (p._prev case (final q, final l)? when i - p.since < _melt) (tail[(who, i)] ??= []).add(Spot(plates.indexOf(q), l.m.then(m), null, Bend.join(bend, l.bend)));
    final (l, t, r, b) = _place(sure, m, im);
    work.want(l, t, r, b);
    final (cx, cy, reach) = sure.spot;
    final back = m.back;
    final (sx, sy) = back.at(cx, cy);
    work.spots.add((sx, sy, reach * back.scale));
    _rings[(who, i)] = (light, sure.ring((x, y) {
      final u = x.round(), v = y.round();
      if (u < 0 || v < 0 || u >= im.width || v >= im.height || !sure.clear(x, y)) return null;
      return (im.pixels, (v * im.width + u) * 4);
    }));
    if (sure case HeadFocus(:final head) when head.loose > 0 && edge != null) {
      final strip = Uint8List(HeadEdge.rays * _deep * 4);
      _along(head, (o, x, y) {
        final u = x.round(), v = y.round();
        if (u < 0 || v < 0 || u >= im.width || v >= im.height) return;
        strip.setRange(o * 4, o * 4 + 4, im.pixels, (v * im.width + u) * 4);
      });
      p._strips[(who, i)] = (edge, strip);
    }
    p._fresh = true;
    _last[who] = i;
  }

  /// Dải sát trong viền: [_deep] nấc, từ viền vào tới [_inner] phần bán kính.
  static const _deep = 26, _inner = .68;
  static void _along(HeadLayer l, void Function(int o, double x, double y) at) {
    for (var k = 0; k < HeadEdge.rays; k++) {
      for (var j = 0; j < _deep; j++) {
        final (x, y) = l.m.at(k * 2 * math.pi / HeadEdge.rays, l.radius(k) * (1 - (1 - _inner) * j / (_deep - 1)));
        at(k * _deep + j, x, y);
      }
    }
  }

  /// Đã có nền thật thì so thẳng: vành nào trong viền trùng khít với nền thì không phải đầu, kéo viền vào.
  void _trim(int index, Float32List best) {
    final p = plates[index];
    p._strips.forEach((key, held) {
      final (edge, strip) = held;
      final s = spots[key.$1][key.$2]!, head = (_rings[key]!.$1 as HeadFocus).head, same = Uint8List(HeadEdge.rays * _deep);
      _along(head, (o, x, y) {
        final (a, b) = s.from(x, y);
        final u = a.round() - p.x0, v = b.round() - p.y0;
        if (strip[o * 4 + 3] == 0 || u < 0 || v < 0 || u >= p.w || v >= p.h || best[v * p.w + u] < _known) return;
        final q = (v * p.w + u) * 4, way = (o ~/ _deep * ways / HeadEdge.rays).round() % ways;
        var off = 0.0;
        for (var c = 0; c < 3; c++) {
          off += (strip[o * 4 + c] - p._px[q + c] * (s.gain?[way * 3 + c] ?? one) / one).abs();
        }
        if (off < 54) same[o] = 1;
      });
      final cut = [
        for (var k = 0; k < HeadEdge.rays; k++)
          () {
            var miss = 0, last = 0;
            for (var j = 0; j < _deep; j++) {
              if (same[k * _deep + j] == 1) {
                last = j;
              } else if (++miss > 2) {
                break;
              }
            }
            return last;
          }(),
      ];
      // Chỉ tin khi cả mấy hướng liền nhau cùng nói vậy, rồi làm mềm cho viền không gãy.
      const n = HeadEdge.rays;
      final low = [for (var k = 0; k < n; k++) [for (var d = -2; d <= 2; d++) cut[(k + d + n) % n]].reduce(math.min)];
      final wide = [for (var k = 0; k < n; k++) [for (var d = -2; d <= 2; d++) low[(k + d + n) % n]].reduce(math.max)];
      edge.pull([
        for (var k = 0; k < n; k++)
          1 - (1 - _inner) * math.max(0, [for (var d = -2; d <= 2; d++) wide[(k + d + n) % n]].fold(0, (s, v) => s + v) / 5 - 1.5) / (_deep - 1),
      ]);
    });
    p._strips.clear();
  }

  /// Gom nền thật của khung vào tấm. Gần đầu, gần người thì tin ít, xa thì tin nhiều: các phần ghép vào nhau không lộ mép.
  static void _learn(_Work p, RgbaImage im, Focus sure, Shift rigid, [Bend? bend]) {
    final m = (at: (double x, double y) {
      final (u, v) = rigid.at(x, y);
      final (dx, dy) = bend?.at(u, v) ?? (0.0, 0.0);
      return (u + dx, v + dy);
    });
    const cell = 8;
    final sum = p.sum, wt = p.wt, best = p.best, own = p.own, when = p.when, px = im.pixels, w = im.width, h = im.height;
    final gw = p.w ~/ cell + 2, grid = Float32List(gw * (p.h ~/ cell + 2))..fillRange(0, gw * (p.h ~/ cell + 2), -1);
    double corner(int i, int j) {
      final o = j * gw + i;
      if (grid[o] >= 0) return grid[o];
      final (x, y) = m.at(i * cell + p.x + 0.0, j * cell + p.y + 0.0);
      return grid[o] = sure.at(x, y);
    }

    double trust(int x, int y) {
      final i = x ~/ cell, j = y ~/ cell, fx = x % cell / cell, fy = y % cell / cell;
      return (corner(i, j) * (1 - fx) + corner(i + 1, j) * fx) * (1 - fy) + (corner(i, j + 1) * (1 - fx) + corner(i + 1, j + 1) * fx) * fy;
    }

    final c = Float64List(3);
    bool look(double x, double y) {
      if (x < 0 || y < 0 || x > w - 1 || y > h - 1) return false;
      final u = math.min(w - 2, x.floor()), v = math.min(h - 2, y.floor());
      final fx = x - u, fy = y - v, o = (v * w + u) * 4;
      for (var k = 0; k < 3; k++) {
        c[k] = (px[o + k] * (1 - fx) + px[o + 4 + k] * fx) * (1 - fy) + (px[o + w * 4 + k] * (1 - fx) + px[o + w * 4 + 4 + k] * fx) * fy;
      }
      return true;
    }

    // Đèn đổi, nắng đổi, máy tự chỉnh sáng: kéo khung này về cùng độ sáng với tấm, từng vùng một.
    final light = _Light.between(p.w, p.h, (x, y, a, b) {
      final o = y * p.w + x;
      if (best[o] < _known || trust(x, y) < .35) return false;
      final (u, v) = m.at(x + p.x + 0.0, y + p.y + 0.0);
      if (!look(u, v)) return false;
      for (var k = 0; k < 3; k++) {
        a[k] = sum[o * 3 + k] / wt[o];
        b[k] = c[k];
      }
      return true;
    });
    if (p.age > 0 && p.age.isEven) _vote(p, im, (i, j) => corner(i.clamp(0, gw - 1), j.clamp(0, p.h ~/ cell + 1)), m.at, light, wary: sure is BodyFocus);
    for (var by = 0; by < p.h; by += cell) {
      for (var bx = 0; bx < p.w; bx += cell) {
        final int ex = math.min(p.w, bx + cell), ey = math.min(p.h, by + cell);
        var open = false;
        for (var y = by; y < ey && !open; y++) {
          for (var x = bx, o = y * p.w + bx; x < ex; x++, o++) {
            if (wt[o] < 2 || best[o] < .6) {
              open = true;
              break;
            }
          }
        }
        if (!open) continue;
        final int i = bx ~/ cell, j = by ~/ cell;
        if (corner(i, j) <= .1 && corner(i + 1, j) <= .1 && corner(i, j + 1) <= .1 && corner(i + 1, j + 1) <= .1) continue;
        for (var y = by; y < ey; y++) {
          for (var x = bx, o = y * p.w + bx; x < ex; x++, o++) {
            // Đã chắc rồi thì thôi, gom mãi chỉ làm nhòe.
            if (wt[o] >= 2 && best[o] >= .6) continue;
            final sure = trust(x, y);
            if (sure <= .1 || wt[o] >= 2 && sure < _clear) continue;
            final (u, v) = m.at(x + p.x + 0.0, y + p.y + 0.0);
            if (!look(u, v)) continue;
            // Trước giờ chỉ thấy lờ mờ, giờ thấy rõ: bỏ cái cũ.
            if (best[o] < .6 && sure >= _clear) {
              wt[o] = 0;
              sum[o * 3] = sum[o * 3 + 1] = sum[o * 3 + 2] = 0;
            }
            final t = sure * sure * sure;
            best[o] = math.max(best[o], sure);
            if (own[o] < _clear && sure >= _clear) when[o] = math.min(200, p.age);
            own[o] = math.max(own[o], sure);
            for (var k = 0; k < 3; k++) {
              sum[o * 3 + k] += c[k] * light.at(x, y, k) * t;
            }
            wt[o] += t;
          }
        }
      }
    }
  }

  static const _most = 24;

  /// Hỏi khung này: chỗ đã chắc có còn đúng không. Kê lệch một hai điểm ảnh không tính là khác.
  /// [open]: góc ô thứ mấy thoáng tới đâu. [wary]: nền của thân có tóc bay ngang nên phải dè; nền của đầu có bóng đầu chạy theo nên phải kịp.
  static void _vote(_Work p, RgbaImage im, double Function(int i, int j) open, (double, double) Function(double x, double y) at, _Light light, {required bool wary}) {
    const cell = 8;
    final edge = wary ? 2 : 0, least = wary ? .9 : _clear;
    final px = im.pixels, w = im.width, h = im.height, cols = (p.w + cell - 1) ~/ cell, rows = (p.h + cell - 1) ~/ cell;
    // 0 = không được hỏi, 1 = giống, 2 = khác.
    final say = Uint8List(cols * rows), map = Float32List(cols * rows * 4);
    for (var j = 0, k = 0; j < rows; j++) {
      ask:
      for (var i = 0; i < cols; i++, k++) {
        final int bx = i * cell, by = j * cell, ex = math.min(p.w, bx + cell), ey = math.min(p.h, by + cell);
        // Phải cách người một đoạn: ngọn tóc bay ra ngoài viền không được nói thay cho nền.
        for (var b = -edge; b <= edge + 1; b++) {
          for (var a = -edge; a <= edge + 1; a++) {
            if (open(i + a, j + b) < least) continue ask;
          }
        }
        final (x0, y0) = at(bx + p.x + 0.0, by + p.y + 0.0);
        final (x1, y1) = at(ex + p.x + 0.0, ey + p.y + 0.0);
        if (math.min(x0, x1) < 4 || math.min(y0, y1) < 4 || math.max(x0, x1) > w - 5 || math.max(y0, y1) > h - 5) continue;
        final kx = (x1 - x0) / (ex - bx), ky = (y1 - y0) / (ey - by);
        map.setAll(k * 4, [x0, y0, kx, ky]);
        final g = [for (var c = 0; c < 3; c++) light.at(bx, by, c)];
        var off = 0;
        for (var y = by; y < ey; y++) {
          for (var x = bx, o = y * p.w + bx; x < ex; x++, o++) {
            if (p.wt[o] < 2 || p.best[o] < .6) continue ask;
            final q = ((y0 + (y - by) * ky).round() * w + (x0 + (x - bx) * kx).round()) * 4;
            for (var c = 0; c < 3; c++) {
              final a = px[q + c], l = px[q - 8 + c], r = px[q + 8 + c], u = px[q - w * 8 + c], d = px[q + w * 8 + c];
              final low = math.min(a, math.min(math.min(l, r), math.min(u, d))) * g[c], high = math.max(a, math.max(math.max(l, r), math.max(u, d))) * g[c], old = p.sum[o * 3 + c] / p.wt[o];
              if (old < low - 16 || old > high + 16) {
                off++;
                break;
              }
            }
          }
        }
        say[k] = off * 6 <= (ex - bx) * (ey - by) ? 1 : 2;
      }
    }

    int mid(int k) => math.min(p.h - 1, k ~/ cols * cell + cell ~/ 2) * p.w + math.min(p.w - 1, k % cols * cell + cell ~/ 2);
    void put(int k, int v) {
      final bx = k % cols * cell, by = k ~/ cols * cell;
      for (var y = by; y < math.min(p.h, by + cell); y++) {
        p.vote.fillRange(y * p.w + bx, y * p.w + math.min(p.w, bx + cell), v);
      }
    }

    Iterable<int> round(int k) sync* {
      final i = k % cols, j = k ~/ cols;
      for (var b = math.max(0, j - 1); b <= math.min(rows - 1, j + 1); b++) {
        for (var a = math.max(0, i - 1); a <= math.min(cols - 1, i + 1); a++) {
          yield b * cols + a;
        }
      }
    }

    // Một hai ô lẻ khác đi là do kê lệch ở mép vật gần, vật xa. Người, đồ vật thì khác cả mảng, và cả mảng thay cùng lúc.
    final odd = Uint8List(say.length), swap = Uint8List(say.length);
    for (var k = 0; k < say.length; k++) {
      if (say[k] == 1) put(k, math.min(_most, p.vote[mid(k)] + 1));
      if (say[k] == 2 && (!wary || round(k).where((q) => say[q] == 2).length >= 4)) odd[k] = 1;
    }
    var any = false;
    for (var k = 0; k < odd.length; k++) {
      if (odd[k] != 1) continue;
      odd[k] = 2;
      final all = [k];
      var out = 0;
      for (var at = 0; at < all.length; at++) {
        if (p.vote[mid(all[at])] == 0) out++;
        if (!wary) break;
        for (final q in round(all[at])) {
          if (odd[q] != 1) continue;
          odd[q] = 2;
          all.add(q);
        }
      }
      final gone = out * 2 >= all.length;
      any |= gone;
      for (final q in all) {
        if (gone) swap[q] = 2;
        put(q, gone ? 1 : math.max(0, p.vote[mid(q)] - 1));
      }
    }
    if (!any) return;
    for (var k = 0; k < swap.length; k++) {
      if (swap[k] == 0 && say[k] != 0 && round(k).any((q) => swap[q] == 2)) swap[k] = 1;
    }
    double has(int i, int j) => swap[j.clamp(0, rows - 1) * cols + i.clamp(0, cols - 1)] == 0 ? 0 : 1;
    for (var k = 0; k < swap.length; k++) {
      if (swap[k] == 0) continue;
      final int bx = k % cols * cell, by = k ~/ cols * cell, ex = math.min(p.w, bx + cell), ey = math.min(p.h, by + cell);
      final g = [for (var c = 0; c < 3; c++) light.at(bx, by, c)];
      for (var y = by; y < ey; y++) {
        for (var x = bx, o = y * p.w + bx; x < ex; x++, o++) {
          final fi = (x + .5) / cell - .5, fj = (y + .5) / cell - .5, i = fi.floor(), j = fj.floor(), fx = fi - i, fy = fj - j;
          final t = swap[k] == 2 ? 1.0 : (has(i, j) * (1 - fx) + has(i + 1, j) * fx) * (1 - fy) + (has(i, j + 1) * (1 - fx) + has(i + 1, j + 1) * fx) * fy;
          final q = ((map[k * 4 + 1] + (y - by) * map[k * 4 + 3]).round() * w + (map[k * 4] + (x - bx) * map[k * 4 + 2]).round()) * 4;
          for (var c = 0; c < 3; c++) {
            p.sum[o * 3 + c] = (p.sum[o * 3 + c] / p.wt[o] * (1 - t) + px[q + c] * g[c] * t) * 2;
          }
          p.wt[o] = 2;
          if (t > .5) p.when[o] = math.min(200, p.age);
        }
      }
    }
  }

  /// [p] mượn những gì tấm [from] đã biết mà mình chưa thấy, nhưng tin ít hơn khung tự thấy. [l]: [from] → [p].
  static void _borrow(_Work p, _Work from, (double, double) Function(double x, double y) to) {
    int find(int x, int y) {
      final (u, v) = to(x + p.x + 0.0, y + p.y + 0.0);
      final a = u.round() - from.x, b = v.round() - from.y;
      return a < 0 || b < 0 || a >= from.w || b >= from.h ? -1 : b * from.w + a;
    }

    final light = _Light.between(p.w, p.h, (x, y, a, b) {
      final o = y * p.w + x;
      if (p.best[o] < _known) return false;
      final q = find(x, y);
      if (q < 0 || from.best[q] < _known) return false;
      for (var k = 0; k < 3; k++) {
        a[k] = p.sum[o * 3 + k] / p.wt[o];
        b[k] = from.sum[q * 3 + k] / from.wt[q];
      }
      return true;
    });
    const w = .2;
    for (var y = 0, o = 0; y < p.h; y++) {
      for (var x = 0; x < p.w; x++, o++) {
        if (p.best[o] >= _known) continue;
        final q = find(x, y);
        if (q < 0 || from.best[q] < _known + .05) continue;
        for (var k = 0; k < 3; k++) {
          p.sum[o * 3 + k] = from.sum[q * 3 + k] / from.wt[q] * light.at(x, y, k) * w;
        }
        p.wt[o] = w;
        p.best[o] = from.best[q] * .97;
      }
    }
  }

  /// Chọn điểm mốc để dò nền dời đi đâu: chỗ có nét rõ nhất trong từng ô nhỏ. Quanh mỗi mốc lấy chín điểm.
  static void _mark(_Work p) {
    const cells = 28;
    final w = p.w, n = p.w * p.h, gray = Float32List(n), have = Float32List(n);
    for (var o = 0; o < n; o++) {
      if (p.best[o] < _known) continue;
      gray[o] = (p.sum[o * 3] * .3 + p.sum[o * 3 + 1] * .59 + p.sum[o * 3 + 2] * .11) / p.wt[o];
      have[o] = 1;
    }
    final mean = boxBlur(gray, w, p.h, Fine.reach), full = boxBlur(have, w, p.h, Fine.reach);
    final near = boxBlur(gray, w, p.h, Fine.dim), nearBy = boxBlur(have, w, p.h, Fine.dim), far = boxBlur(gray, w, p.h, Fine.wide), farBy = boxBlur(have, w, p.h, Fine.wide);
    // Nét = phần khác với xung quanh. Ánh sáng đổi thì xung quanh đổi theo nên nét vẫn vậy.
    double at(int o) => gray[o] - mean[o] / full[o];
    bool ok(int o) => have[o] == 1 && full[o] > .35;
    final mx = <double>[], my = <double>[], mt = <double>[], mw = <double>[], gx = <double>[], gy = <double>[];
    for (var cy = 0; cy < cells; cy++) {
      for (var cx = 0; cx < cells; cx++) {
        var top = 2.5, bx = -1, by = -1;
        for (var y = math.max(4, p.h * cy ~/ cells); y < math.min(p.h - 4, p.h * (cy + 1) ~/ cells); y += 2) {
          for (var x = math.max(4, w * cx ~/ cells); x < math.min(w - 4, w * (cx + 1) ~/ cells); x += 2) {
            final o = y * w + x;
            if (!ok(o) || !ok(o - 3 - 3 * w) || !ok(o + 3 - 3 * w) || !ok(o - 3 + 3 * w) || !ok(o + 3 + 3 * w)) continue;
            final e = (gray[o + 2] - gray[o - 2]).abs() + (gray[o + 2 * w] - gray[o - 2 * w]).abs();
            if (e > top) (top, bx, by) = (e, x, y);
          }
        }
        if (bx < 0) continue;
        for (var dy = -2; dy <= 2; dy += 2) {
          for (var dx = -2; dx <= 2; dx += 2) {
            final o = (by + dy) * w + bx + dx;
            mx.add(bx + dx + p.x + 0.0);
            my.add(by + dy + p.y + 0.0);
            mt.add((at(o) * 2 + at(o - 1) + at(o + 1) + at(o - w) + at(o + w)) / 6);
            mw.add(near[o] / math.max(1e-3, nearBy[o]) - far[o] / math.max(1e-3, farBy[o]));
            gx.add((gray[o + 1] - gray[o - 1]) / 2);
            gy.add((gray[o + w] - gray[o - w]) / 2);
          }
        }
      }
    }
    p
      ..mx = Float32List.fromList(mx)
      ..my = Float32List.fromList(my)
      ..mt = Float32List.fromList(mt)
      ..mw = Float32List.fromList(mw)
      ..gx = Float32List.fromList(gx)
      ..gy = Float32List.fromList(gy);
  }

  /// Tấm [p] nằm ở đâu trong khung [g], tìm quanh [guess]. Kèm mức giống nhau (0..1).
  static (Shift, double) _match(_Work p, Fine g, Shift guess, Focus sure) {
    final use = <int>[], pull = <double>[];
    for (var k = 4; k < p.mx.length; k += 9) {
      final (x, y) = guess.at(p.mx[k], p.my[k]);
      if (!g.inside(x, y) || sure.at(x, y) < .3) continue;
      use.add(k - 4);
      pull.add(sure.near(x, y));
    }
    // Nền trơn, không có gì để bám: coi như đứng yên.
    if (use.length < 12) return (guess, p.mx.length < 12 * 9 ? 1 : 0);
    double cost(double dx, double dy, bool rough) {
      var s = 0.0, n = 0.0;
      for (var j = 0; j < use.length; j++) {
        final k = use[j] + 4;
        final (x, y) = guess.at(p.mx[k], p.my[k]);
        if (!g.inside(x + dx, y + dy)) continue;
        s += pull[j] * math.min(24, (rough ? g.rough(x + dx, y + dy) - p.mw[k] : g.near(x + dx, y + dy) - p.mt[k]).abs());
        n += pull[j];
      }
      return n <= 0 ? 99 : s / n + .0004 * (dx * dx + dy * dy);
    }

    (double, double) look(double cx, double cy, double reach, double step, {bool rough = false}) {
      var bx = cx, by = cy, low = cost(cx, cy, rough);
      for (var dy = -reach; dy <= reach; dy += step) {
        for (var dx = -reach; dx <= reach; dx += step) {
          final s = cost(cx + dx, cy + dy, rough);
          if (s < low) (low, bx, by) = (s, cx + dx, cy + dy);
        }
      }
      return (bx, by);
    }

    (Shift, double) fit((double, double) d) => _refine(p, g, guess.then(Shift(1, 0, d.$1, d.$2)), use, pull);
    var (m, like) = fit(look(0, 0, 3, 1));
    if (like < _same + .05) {
      // Tay rung, máy giật: nhìn thoáng tìm chỗ đại khái trước, nét mảnh thì nhìn kỹ dễ lướt qua mất.
      // Vẫn trượt thì tìm rộng hẳn ra: máy vừa bắt đầu lia mạnh.
      for (final (reach, step) in const [(60.0, 6.0), (132.0, 11.0)]) {
        final (ax, ay) = look(0, 0, reach, step, rough: true);
        final (bx, by) = look(ax, ay, step, 2, rough: true);
        final (n, l) = fit(look(bx, by, 3, 1));
        if (l > like) (m, like) = (n, l);
        if (like >= _same) break;
      }
    }
    return (m, like);
  }

  /// Chỉnh cho khít tới phần lẻ của điểm ảnh, cả xoay lẫn phóng. Chỗ nào có vật chuyển động thì tự bị bỏ qua.
  static (Shift, double) _refine(_Work p, Fine g, Shift m, List<int> use, List<double> pull) {
    var cx = 0.0, cy = 0.0;
    for (final k in use) {
      cx += p.mx[k + 4] / use.length;
      cy += p.my[k + 4] / use.length;
    }
    const size = 200.0;
    var like = 0.0;
    for (var pass = 0; pass < 12; pass++) {
      final h = Float64List(16), r = Float64List(4);
      var tt = 1e-6, tf = 0.0, seen = 0.0, all = 0.0;
      final now = <(int, double, double)>[];
      for (final (j, k0) in use.indexed) {
        for (var k = k0; k < k0 + 9; k++) {
          final (x, y) = m.at(p.mx[k], p.my[k]);
          all += pull[j];
          if (!g.inside(x, y)) continue;
          seen += pull[j];
          now.add((k, pull[j], g.at(x, y)));
        }
      }
      if (seen < all * .5) return (m, 0);
      // Tương phản cũng đổi theo ánh sáng.
      for (final (k, w, f) in now) {
        final v = w / (1 + (f - p.mt[k]) * (f - p.mt[k]) / 100);
        tt += v * p.mt[k] * p.mt[k];
        tf += v * p.mt[k] * f;
      }
      final gain = (tf / tt).clamp(.4, 2.5);
      var good = 0.0, n = 0.0;
      for (final (k, w, f) in now) {
        final d = f / gain - p.mt[k], v = w / (1 + d * d / 40), x = (p.mx[k] - cx) / size, y = (p.my[k] - cy) / size, a = p.gx[k], b = p.gy[k];
        final j = [a * x + b * y, b * x - a * y, a, b];
        for (var s = 0; s < 4; s++) {
          r[s] += v * j[s] * d;
          for (var t = 0; t < 4; t++) {
            h[s * 4 + t] += v * j[s] * j[t];
          }
        }
        // Mốc càng rõ nét càng có tiếng nói.
        final e = w * p.mt[k].abs();
        good += e * math.max(0, 1 - d.abs() / (p.mt[k].abs() + 1.5));
        n += e;
      }
      like = n <= 0 ? 0 : good / n;
      if (pass == 11) break;
      for (var s = 0; s < 4; s++) {
        h[s * 5] += now.length * (s < 2 ? .02 : .002) + 1e-6;
      }
      final d = _solve(h, r);
      // d là cách tấm phải biến để giống khung; khung đứng yên nên đi ngược lại.
      final da = d[0] / size, db = d[1] / size, step = Shift(1 + da, db, d[2] - da * cx + db * cy, d[3] - db * cx - da * cy);
      m = step.back.then(m);
      if (d[0].abs() < .02 && d[1].abs() < .02 && d[2].abs() < .01 && d[3].abs() < .01) pass = 10;
    }
    return (m, like);
  }

  /// Từng vùng còn phải xê thêm bao nhiêu thì khít hẳn. Chỗ trơn không có gì để bám thì theo vùng bên cạnh; đi tiếp từ khung trước ([was]) nên không rung.
  static (Bend, double) _bend(_Work p, Fine g, Shift m, Focus sure, Bend? was) {
    const n = Bend.n, all = n * n;
    final d = Float64List(all * 2);
    if (was != null) {
      for (var o = 0; o < d.length; o++) {
        d[o] = was.raw[o] / 4;
      }
    }
    final old = Float64List.fromList(d), s2 = m.a * m.a + m.b * m.b, most = g.w * .03;
    // (mốc, chỗ của nó trong khung, đáng tin tới đâu)
    final use = <(int, double, double, double)>[];
    for (var k = 4; k < p.mx.length; k += 9) {
      final (x, y) = m.at(p.mx[k], p.my[k]);
      if (!g.inside(x, y)) continue;
      final t = sure.at(x, y);
      if (t > .3) use.add((k - 4, x, y, t));
    }
    var good = 0.0, seen = 0.0;
    if (use.length < 8) return (Bend(g.w, g.h, was?.raw ?? Int8List(Bend.size)), 0);
    for (var pass = 0; pass < 9; pass++) {
      final a = Float64List(all * 3), b = Float64List(all * 2);
      for (final (k0, x, y, t) in use) {
        final fx = (x / g.w * (n - 1)).clamp(0.0, n - 1.001), fy = (y / g.h * (n - 1)).clamp(0.0, n - 1.001), i = fx.floor(), j = fy.floor(), u = fx - i, v = fy - j;
        final at = [j * n + i, j * n + i + 1, j * n + n + i, j * n + n + i + 1], w = [(1 - u) * (1 - v), u * (1 - v), (1 - u) * v, u * v];
        var dx = 0.0, dy = 0.0;
        for (var q = 0; q < 4; q++) {
          dx += w[q] * d[at[q] * 2];
          dy += w[q] * d[at[q] * 2 + 1];
        }
        // Tương phản chỗ này lúc này so với lúc tấm được chụp.
        final now = Float64List(9);
        var tt = 60.0, tf = 60.0, ok = true;
        for (var c = 0; c < 9; c++) {
          final (px, py) = m.at(p.mx[k0 + c], p.my[k0 + c]);
          if (!g.inside(px + dx, py + dy)) {
            ok = false;
            break;
          }
          now[c] = g.at(px + dx, py + dy);
          tt += p.mt[k0 + c] * p.mt[k0 + c];
          tf += p.mt[k0 + c] * now[c];
        }
        if (!ok) continue;
        final gain = (tf / tt).clamp(.5, 2.0);
        var xx = 0.0, xy = 0.0, yy = 0.0, rx = 0.0, ry = 0.0;
        for (var c = 0; c < 9; c++) {
          final k = k0 + c, e = p.mt[k] - now[c] / gain, v = t / (1 + e * e / 60);
          final ex = (m.a * p.gx[k] - m.b * p.gy[k]) / s2, ey = (m.b * p.gx[k] + m.a * p.gy[k]) / s2;
          xx += v * ex * ex;
          xy += v * ex * ey;
          yy += v * ey * ey;
          rx += v * ex * e;
          ry += v * ey * e;
          if (pass == 8) {
            final h = sure.near(x, y) * p.mt[k].abs();
            good += h * math.max(0, 1 - e.abs() / (p.mt[k].abs() + 1.5));
            seen += h;
          }
        }
        for (var q = 0; q < 4; q++) {
          final o = at[q], z = w[q];
          a[o * 3] += z * xx;
          a[o * 3 + 1] += z * xy;
          a[o * 3 + 2] += z * yy;
          b[o * 2] += z * (rx + xx * d[o * 2] + xy * d[o * 2 + 1]);
          b[o * 2 + 1] += z * (ry + xy * d[o * 2] + yy * d[o * 2 + 1]);
        }
      }
      if (pass == 8) break;
      for (var turn = 0; turn < 12; turn++) {
        for (var o = 0; o < all; o++) {
          final i = o % n, j = o ~/ n;
          const bind = 90.0, stay = 12.0;
          var c = stay, sx = stay * old[o * 2], sy = stay * old[o * 2 + 1];
          for (final (q, inside) in [(o - 1, i > 0), (o + 1, i < n - 1), (o - n, j > 0), (o + n, j < n - 1)]) {
            if (!inside) continue;
            c += bind;
            sx += bind * d[q * 2];
            sy += bind * d[q * 2 + 1];
          }
          final xx = a[o * 3] + c, xy = a[o * 3 + 1], yy = a[o * 3 + 2] + c, rx = b[o * 2] + sx, ry = b[o * 2 + 1] + sy, det = xx * yy - xy * xy;
          d[o * 2] = ((rx * yy - ry * xy) / det).clamp(-most, most);
          d[o * 2 + 1] = ((ry * xx - rx * xy) / det).clamp(-most, most);
        }
      }
    }
    return (Bend(g.w, g.h, Int8List.fromList([for (final v in d) (v * 4).round().clamp(-127, 127)])), seen <= 0 ? 0 : good / seen);
  }

  static Float64List _solve(Float64List a, Float64List b) {
    for (var i = 0; i < 4; i++) {
      final d = a[i * 5].abs() < 1e-9 ? 1e-9 : a[i * 5];
      for (var r = i + 1; r < 4; r++) {
        final f = a[r * 4 + i] / d;
        for (var c = i; c < 4; c++) {
          a[r * 4 + c] -= f * a[i * 4 + c];
        }
        b[r] -= f * b[i];
      }
    }
    for (var i = 3; i >= 0; i--) {
      for (var c = i + 1; c < 4; c++) {
        b[i] -= a[i * 4 + c] * b[c];
      }
      b[i] /= a[i * 5].abs() < 1e-9 ? 1e-9 : a[i * 5];
    }
    return b;
  }

  /// Hoàn thiện một tấm: lấy lại phần tấm trước đã có, vẽ thêm chỗ chưa khung nào thấy, tính độ sáng từng khung, nén lại.
  Future<void> _settle(int index, {bool done = false}) async {
    final p = plates[index], work = p._work;
    if (work == null) return;
    if (p._fresh) {
      if (p._next case (final q, final l)? when q._work != null) _borrow(work, q._work!, l.there);
      p._fresh = false;
      final (l, t, r, b) = work.need!;
      final int x0 = math.max(work.x, l.floor()), y0 = math.max(work.y, t.floor()), w = math.min(work.x + work.w, r.ceil()) - x0, h = math.min(work.y + work.h, b.ceil()) - y0, n = w * h;
      p
        ..x0 = x0
        ..y0 = y0
        ..w = w
        ..h = h;
      final px = Uint8List(n * 4), hole = Float32List(n), best = Float32List(n), own = Float32List(n), when = Uint8List(n);
      for (var y = 0, o = 0; y < h; y++) {
        for (var x = 0, q = (y + y0 - work.y) * work.w + x0 - work.x; x < w; x++, o++, q++) {
          final t = math.max(1e-6, work.wt[q]);
          for (var c = 0; c < 3; c++) {
            px[o * 4 + c] = (work.sum[q * 3 + c] / t).round().clamp(0, 255);
          }
          px[o * 4 + 3] = 255;
          best[o] = work.best[q];
          own[o] = work.own[q];
          when[o] = work.when[q];
          // Che luôn cả người: chỉ che cái đầu thì máy tưởng trên cổ áo phải có đầu và vẽ ra một cái đầu khác.
          if (best[o] < _known) hole[o] = 1;
        }
      }
      final gift = _inherit(p, px, hole);
      // Chỉ vẽ thêm khi chỗ trống ấy có lúc lộ ra thật.
      var bare = false;
      for (final (cx, cy, reach) in work.spots) {
        for (var y = math.max(0, (cy - reach).floor() - y0); y < math.min(h, cy + reach - y0) && !bare; y += 3) {
          for (var x = math.max(0, (cx - reach).floor() - x0); x < math.min(w, cx + reach - x0); x += 3) {
            if (hole[y * w + x] == 1 && (x + x0 - cx) * (x + x0 - cx) + (y + y0 - cy) * (y + y0 - cy) < reach * reach) {
              bare = true;
              break;
            }
          }
        }
        if (bare) break;
      }
      if (bare && hole.contains(0)) {
        final planes = Planes.of(RgbaImage(w, h, px));
        for (final patch in await AiModels.instance.inpaint(RgbaImage(w, h, px), hole, other: 1)) {
          patch.applyTo(planes);
        }
        made++;
        final full = planes.toImage().pixels;
        for (var o = 0; o < n; o++) {
          if (hole[o] == 0) continue;
          for (var c = 0; c < 3; c++) {
            px[o * 4 + c] = full[o * 4 + c];
          }
        }
      }
      final part = _parts(hole, own, when, w, h);
      for (var o = 0; o < n; o++) {
        if (gift[o] == 1) part[o] = 5;
      }
      _join(px, part, w, h);
      p._made = await _continue(px, part, best, w, h, work.spots.fold(0.0, (s, e) => math.max(s, e.$3)) * .3);
      p._px = px;
      _shade(index);
      _trim(index, best);
      p.image?.dispose();
      p.image = null;
      p.file = img.encodeJpg(img.Image.fromBytes(width: w, height: h, bytes: px.buffer, numChannels: 4), quality: 88);
    }
    if (done) {
      p._prev?.$1._px = Uint8List(0);
      p
        .._work = null
        .._prev = null;
    }
  }

  /// Nền quanh đó nhiều nét (ván, gạch, bóng đổ) thì phần vẽ thêm sát mép nhòe đi thấy rõ: kéo nền thật vào thay.
  /// Nền trơn, nền mờ thì phần vẽ thêm vốn đã liền rồi. Trả về những điểm không phải nền thật nữa.
  static Future<Uint8List> _continue(Uint8List px, Uint8List part, Float32List best, int w, int h, double most) async {
    final n = w * h;
    final (draft, near) = await Isolate.run(() {
      // Dải chỉ thấy lờ mờ quanh chỗ trống lẫn màu tóc nên cũng kéo đè lên.
      final hole = Float32List.fromList([for (final v in part) v == 2 || v == 3 ? 1 : 0]), rim = boxBlur(hole, w, h, 6);
      for (var o = 0; o < n; o++) {
        if (rim[o] > 0 && part[o] != 5 && best[o] < _clear) hole[o] = 1;
      }
      final gray = Float32List.fromList([for (var o = 0; o < n; o++) hole[o] > 0 ? 0 : px[o * 4] * .3 + px[o * 4 + 1] * .59 + px[o * 4 + 2] * .11]), have = Float32List.fromList([for (final v in hole) 1 - v]);
      final soft = boxBlur(gray, w, h, 3), full = boxBlur(have, w, h, 3), fine = Float32List(n), seen = Float32List(n);
      for (var o = 0; o < n; o++) {
        if (full[o] < .99) continue;
        fine[o] = (gray[o] - soft[o]).abs();
        seen[o] = 1;
      }
      final a = gaussBlur(fine, w, h, most * .3), b = gaussBlur(seen, w, h, most * .3), out = Uint8List.fromList(px), use = Float32List(n);
      // Cả tấm theo một kiểu: chỗ này kéo, chỗ kia vẽ thì ngay giữa hai chỗ lại lộ.
      final all = [for (var o = 0; o < n; o++) if (hole[o] > 0 && b[o] > 1e-3) a[o] / b[o]]..sort();
      final rich = all.isEmpty ? 0.0 : smoothstep(_plain, _rich, all[all.length ~/ 2]);
      if (rich > 0) {
        final far = extendInto(out, hole, w, h, most);
        for (var o = 0; o < n; o++) {
          use[o] = hole[o] == 0 ? 0 : rich * far[o];
        }
      }
      return (out, use);
    });
    final made = Uint8List(n);
    for (var o = 0; o < n; o++) {
      if (near[o] > .3) made[o] = 1;
      if (near[o] <= 0) continue;
      for (var c = 0; c < 3; c++) {
        px[o * 4 + c] = (px[o * 4 + c] + (draft[o * 4 + c] - px[o * 4 + c]) * near[o]).round();
      }
    }
    return made;
  }

  /// Nền có nhiều nét tới đâu (chênh sáng trung bình so với ngay chung quanh) thì bắt đầu kéo, và kéo hẳn.
  static const _plain = 3.2, _rich = 4.2;

  /// Chỗ tấm trước đã vẽ thêm thì lấy đúng như vậy, đừng vẽ lại kiểu khác. Trả về những điểm vừa lấy.
  Uint8List _inherit(Plate p, Uint8List px, Float32List hole) {
    final gift = Uint8List(hole.length);
    final (from, l) = p._prev ?? (p, Link(Shift.none, null));
    if (identical(from, p) || from._px.isEmpty) return gift;
    final src = from._px, c = Float64List(3);
    bool look(int x, int y) {
      final (a, b) = l.here(x + p.x0 + 0.0, y + p.y0 + 0.0);
      final u = a - from.x0, v = b - from.y0, i = u.floor(), j = v.floor();
      if (i < 2 || j < 2 || i >= from.w - 3 || j >= from.h - 3) return false;
      final fx = u - i, fy = v - j, o = (j * from.w + i) * 4, d = from.w * 4;
      for (var k = 0; k < 3; k++) {
        c[k] = (src[o + k] * (1 - fx) + src[o + 4 + k] * fx) * (1 - fy) + (src[o + d + k] * (1 - fx) + src[o + d + 4 + k] * fx) * fy;
      }
      return true;
    }

    final light = _Light.between(p.w, p.h, (x, y, a, b) {
      final o = y * p.w + x;
      if (hole[o] == 1 || !look(x, y)) return false;
      for (var k = 0; k < 3; k++) {
        a[k] = px[o * 4 + k] + 0.0;
        b[k] = c[k];
      }
      return true;
    });
    for (var y = 0, o = 0; y < p.h; y++) {
      for (var x = 0; x < p.w; x++, o++) {
        if (hole[o] == 0 || !look(x, y)) continue;
        for (var k = 0; k < 3; k++) {
          px[o * 4 + k] = (c[k] * light.at(x, y, k)).round().clamp(0, 255);
        }
        hole[o] = 0;
        gift[o] = 1;
      }
    }
    return gift;
  }

  static const _clear = .7;

  /// Mỗi điểm của tấm lấy từ đâu: 0 = thấy rõ ngay khung đầu, 1 = mượn của tấm trước, 2 = máy vẽ thêm,
  /// 3 = dải mảnh lẫn lộn ở chỗ giáp ranh, 4 = tự thấy nhưng lờ mờ, 5 = giữ lại phần tấm trước đã có, từ 10 = thấy rõ ở khung sau đó.
  static Uint8List _parts(Float32List hole, Float32List own, Uint8List when, int w, int h) {
    const r = 6;
    final part = Uint8List(w * h), faint = Float32List(w * h);
    for (var o = 0; o < part.length; o++) {
      if (hole[o] == 0 && own[o] >= _known && own[o] < _clear) faint[o] = 1;
    }
    // Chỗ dày thì còn giữ được nét; khe mảnh thì không có gì để giữ, mà máy lại hay vẽ ra một vệt lạ.
    Float32List thick(Float32List a) {
      final core = boxBlur(a, w, h, r);
      for (var o = 0; o < core.length; o++) {
        core[o] = core[o] > .995 ? 1 : 0;
      }
      return boxBlur(core, w, h, r + 1);
    }

    final drawn = thick(hole), dim = thick(faint);
    for (var o = 0; o < part.length; o++) {
      part[o] = hole[o] > 0
          ? (drawn[o] > 1e-4 ? 2 : 3)
          : faint[o] > 0
              ? (dim[o] > 1e-4 ? 4 : 3)
              : own[o] < _known
                  ? 1
                  : when[o] == 0
                      ? 0
                      : 10 + when[o];
    }
    return part;
  }

  /// Giữ nét của phần mượn, phần vẽ thêm, nhưng kéo màu cho liền với nền tự thấy; chỗ giáp ranh thì chuyển êm từ bên này sang bên kia.
  /// Không làm vậy thì quanh đầu có một vòng lệch tông.
  static void _join(Uint8List px, Uint8List part, int w, int h) {
    final at = [for (var y = 1; y < h - 1; y++) for (var x = 1; x < w - 1; x++) if (part[y * w + x] > 0) y * w + x];
    if (at.isEmpty || at.length > w * h * .97) return;
    // Chênh quá nhiều thì không phải lệch tông mà là hai vật khác nhau (tượng cạnh trời): bù hết sẽ loang ra thành vệt màu.
    double tone(int o, int q) {
      final d = [for (var c = 0; c < 3; c++) (px[q * 4 + c] - px[o * 4 + c]).abs()].reduce(math.max);
      return d <= 36 ? 1 : 36 * 36 / (d * d);
    }

    final ease = Float32List(at.length * 4);
    for (final (i, o) in at.indexed) {
      for (final (j, q) in [o - 1, o + 1, o - w, o + w].indexed) {
        if (part[o] != part[q] || part[o] == 3) ease[i * 4 + j] = tone(o, q);
      }
    }
    for (var c = 0; c < 3; c++) {
      // Lệch màu cần bù: ở mép bằng đúng chỗ gãy, vào trong lan đều ra.
      final fix = Float32List(w * h), turn = Float32List(at.length);
      for (final (i, o) in at.indexed) {
        for (final (j, q) in [o - 1, o + 1, o - w, o + w].indexed) {
          final a = part[o], b = part[q], step = px[q * 4 + c] - px[o * 4 + c];
          if (a == b && a != 3) continue;
          // Hai bên đều tự thấy mà chênh nhiều thì đó là nét thật (mép cửa, đường gạch), không phải lệch tông.
          bool seen(int v) => v == 0 || v == 4 || v >= 10;
          if (seen(a) && seen(b) && step.abs() > 20) continue;
          turn[i] += step * ease[i * 4 + j];
        }
      }
      for (var pass = 0; pass < 160; pass++) {
        final back = pass.isOdd;
        for (var t = 0; t < at.length; t++) {
          final i = back ? at.length - 1 - t : t, o = at[i];
          final v = (fix[o - 1] + fix[o + 1] + fix[o - w] + fix[o + w] + turn[i]) / 4;
          fix[o] += (v - fix[o]) * 1.8;
        }
      }
      for (final o in at) {
        px[o * 4 + c] = (px[o * 4 + c] + fix[o]).round().clamp(0, 255);
      }
    }
  }

  /// Khung ([seen]) sáng hơn tấm nền ([have]) bao nhiêu lần ở mỗi hướng, và màu nền ở hướng đó.
  /// Đèn đổi thì mọi điểm trong một hướng cùng sáng lên như nhau. Mỗi điểm nói một kiểu là hai bên đang nhìn hai vật khác nhau
  /// (vật gần trôi lệch với nền xa), không phải ánh sáng: hướng đó theo mức chung.
  /// Số cuối: ở hướng đó tấm nền có khớp với hình thật không (0..1).
  static (Float32List, Uint8List, Float32List) lightOf(Float32List seen, Float32List have) {
    const n = Focus.dots;
    final top = Float64List(ways * 3), low = Float64List(ways * 3), many = Float64List(ways), sum = Float64List(ways), square = Float64List(ways), own = Float64List(ways), rich = Float64List(ways);
    final all = <double>[];
    for (var k = 0; k < ways; k++) {
      var got = 0;
      final t = [0.0, 0.0, 0.0], l = [0.0, 0.0, 0.0];
      var s = 0.0, q = 0.0, u = 0.0, v = 0.0;
      for (var j = k * n; j < (k + 1) * n; j++) {
        if (seen[j * 3] < 0 || have[j * 3] < 0) continue;
        got++;
        var a = 0.0, b = 0.0;
        for (var c = 0; c < 3; c++) {
          t[c] += seen[j * 3 + c] + 6;
          l[c] += have[j * 3 + c] + 6;
          a += seen[j * 3 + c] + 6;
          b += have[j * 3 + c] + 6;
        }
        final e = math.log(a / b);
        s += e;
        q += e * e;
        u += math.log(a);
        v += math.log(a) * math.log(a);
      }
      if (got < 5) continue;
      many[k] = got + 0.0;
      sum[k] = s;
      square[k] = q;
      own[k] = u;
      rich[k] = v;
      all.add(s / got);
      for (var c = 0; c < 3; c++) {
        top[k * 3 + c] = t[c] / got;
        low[k * 3 + c] = l[c] / got;
      }
    }
    final g = Float32List(ways * 3)..fillRange(0, ways * 3, 1), near = Uint8List(ways * 3), fit = Float32List(ways)..fillRange(0, ways, 1);
    if (all.isEmpty) return (g, near, fit);
    all.sort();
    final mid = math.exp(all[all.length ~/ 2]);
    for (var k = 0; k < ways; k++) {
      final t = [0.0, 0.0, 0.0], l = [0.0, 0.0, 0.0];
      var w = 0.0, m = 0.0, s = 0.0, q = 0.0, a = 0.0, b = 0.0;
      for (var d = -ways ~/ 2; d < ways ~/ 2; d++) {
        final j = (k + d + ways) % ways;
        if (many[j] == 0) continue;
        final v = math.exp(-d * d / 3.0) + 1e-4;
        for (var c = 0; c < 3; c++) {
          t[c] += v * top[j * 3 + c];
          l[c] += v * low[j * 3 + c];
        }
        w += v;
        m += v * many[j];
        s += v * sum[j];
        q += v * square[j];
        a += v * own[j];
        b += v * rich[j];
      }
      final off = math.sqrt(math.max(0, q / m - s * s / (m * m))), sure = 1 - smoothstep(.32, .6, off);
      // Lệch nhiều so với chính nét của nền ở đó: tấm nền đang kê sai chỗ.
      final full = math.sqrt(math.max(0, b / m - a * a / (m * m)));
      fit[k] = 1 - smoothstep(.2, .4, off) * smoothstep(.45, .8, off / math.max(.05, full));
      _seen?.add('$k:${off.toStringAsFixed(2)}/${full.toStringAsFixed(2)}');
      for (var c = 0; c < 3; c++) {
        g[k * 3 + c] = (mid * math.pow(t[c] / l[c] / mid, sure)).clamp(.2, 4).toDouble();
        near[k * 3 + c] = (t[c] / w - 6).round().clamp(0, 255);
      }
    }
    return (g, near, fit);
  }
  static List<String>? _seen;

  /// Mỗi khung sáng tối mỗi khác, quanh đầu lại có hướng sáng hướng tối: so nền sát viền đầu với tấm để biết phải chỉnh bao nhiêu.
  void _shade(int index) {
    final p = plates[index], raw = <(int, int), Float32List>{}, all = <(int, int), Spot>{}, tone = <(int, int), Uint8List>{}, fits = <(int, int), Float32List>{};
    for (final (who, m) in spots.indexed) {
      for (final e in m.entries) {
        if (e.value.plate == index) all[(who, e.key)] = e.value;
      }
    }
    for (final e in tail.entries) {
      for (final s in e.value) {
        if (s.plate == index) all[e.key] = s;
      }
    }
    all.forEach((key, s) {
      final ring = _rings[key];
      if (ring == null) return;
      final (focus, seen) = ring;
      final have = focus.ring((x, y) {
        final (a, b) = s.from(x, y);
        final u = a.round() - p.x0, v = b.round() - p.y0;
        return u < 0 || v < 0 || u >= p.w || v >= p.h || p._made[v * p.w + u] == 1 ? null : (p._px, (v * p.w + u) * 4);
      });
      _seen = trace == null ? null : [];
      final (g, near, fit) = lightOf(seen, have);
      fits[key] = fit;
      trace?.call('khớp ${focus is HeadFocus ? 'đầu' : 'thân'} ${key.$1}:${key.$2} t$index ${_seen!.join(' ')}');
      for (var c = 0; c < 3; c++) {
        // Một hướng lệch hẳn các hướng khác là đo trúng tóc hay đồ vật, không phải ánh sáng.
        final mid = ([for (var k = 0; k < ways; k++) g[k * 3 + c]]..sort())[ways ~/ 2];
        for (var k = 0; k < ways; k++) {
          g[k * 3 + c] = g[k * 3 + c].clamp(mid * .3, mid * 2.5);
        }
      }
      raw[key] = g;
      tone[key] = near;
    });
    raw.forEach((key, g) {
      // Làm êm theo thời gian, khung gần tính nhiều hơn. Khung sáng khác hẳn là đèn vừa chớp: không trộn vào, kẻo nền lệch nhịp đèn.
      double apart(Float32List v) {
        var d = 0.0;
        for (var i = 0; i < g.length; i++) {
          d += math.log(v[i] / g[i]).abs() / g.length;
        }
        return d / .12;
      }

      final near = [for (var d = -3; d <= 3; d++) if (raw[(key.$1, key.$2 + d)] case final v?) (v, math.exp(-d * d / 4 - math.pow(apart(v), 2)))];
      final sum = near.fold(0.0, (s, e) => s + e.$2);
      final halo = [for (var d = -4; d <= 4; d++) if (_rings[(key.$1, key.$2 + d)] case (final f, _)?) f.glow];
      all[key]!.gain = Uint8List.fromList([
        for (var i = 0; i < g.length; i++) (near.fold(0.0, (s, e) => s + e.$1[i] * e.$2) / sum * one).round().clamp(0, 255),
        ...tone[key]!,
        for (var k = 0; k < ways; k++)
          () {
            // Đổi dần qua mấy khung chứ không bật tắt.
            final all = [for (var d = -3; d <= 3; d++) if (fits[(key.$1, key.$2 + d)] case final v?) v[k]];
            return (smoothstep(.3, .8, all.reduce((a, b) => a + b) / all.length) * 255).round();
          }(),
        halo.isEmpty ? 0 : (halo.reduce((a, b) => a + b) / halo.length * 255).round(),
      ]);
    });
  }

  /// Dò xong một đoạn: hoàn thiện các tấm vừa đổi và mở ra để vẽ.
  /// [whole] = đoạn từ mẫu này tới mẫu kia có trọn cả cảnh không.
  Future<void> develop([bool Function(int from, int to)? whole]) async {
    // Đoạn có nền ngắn quá mà lại nằm giữa cảnh thì thôi: vừa hiện dần đã phải tan dần, quanh đầu thành một quầng mờ.
    for (final (who, m) in spots.indexed) {
      final at = m.keys.toList()..sort();
      for (var a = 0, b = 0; a < at.length; a = b) {
        for (b = a + 1; b < at.length && at[b] - at[b - 1] < 4 && (m[at[b]]!.plate == m[at[b - 1]]!.plate || plates[m[at[b]]!.plate].linked); b++) {}
        if (at[b - 1] - at[a] < (whole?.call(at[a], at[b - 1]) ?? true ? _worth : _full)) _forget(who, at[a], at[b - 1]);
      }
    }
    // Nền thật thấy ở tấm sau truyền ngược về trước; phần vẽ thêm thì đi xuôi, tấm sau giữ y tấm trước.
    for (final p in plates.reversed) {
      if (p._next case (final q, final l)? when p._work != null && q._work != null) _borrow(p._work!, q._work!, l.there);
    }
    for (var k = 0; k < plates.length; k++) {
      await _settle(k, done: plates[k]._next != null);
    }
    for (final p in plates) {
      if (p.image != null || p.file.isEmpty) continue;
      final codec = await ui.instantiateImageCodec(p.file);
      p.image = (await codec.getNextFrame()).image;
      codec.dispose();
    }
  }

  // Để lưu cùng bản dò: phần mô tả (JSON) đi trước, ảnh và độ sáng đi sau theo đúng thứ tự.
  static final _even = Uint8List(row)..fillRange(0, ways * 3, 64)..fillRange(ways * 6, ways * 7, 255), _flat = Uint8List(Bend.size);

  Spot _spot(int p, List<int> m, Uint8List Function(int n) next) => Spot(p, Shift.of(m), next(row), Bend(plates[p].fw, plates[p].fh, Int8List.fromList(next(Bend.size))));

  Map<String, Object> outline(String name) => {
        '${name}plates': [for (final p in plates) [p.x0, p.y0, p.w, p.h, p.fw, p.fh, p.file.length, p.since, p.linked ? 1 : 0]],
        '${name}spots': [
          for (final m in spots) [for (final e in m.entries) [e.key, e.value.plate, ...e.value.m.row]],
        ],
        '${name}flash': [for (final e in flash.entries) [e.key, e.value]],
        '${name}tails': [for (final e in tail.entries) for (final s in e.value) [e.key.$1, e.key.$2, s.plate, ...s.m.row]],
      };

  void write(void Function(Uint8List bytes) add) {
    for (final p in plates) {
      add(p.file);
    }
    for (final s in [for (final m in spots) ...m.values, for (final t in tail.values) ...t]) {
      add(s.gain ?? _even);
      add(s.bend == null ? _flat : Uint8List.fromList(s.bend!.raw));
    }
  }

  /// Đọc lại cho [count] người. [next] trả về đúng số byte kế tiếp của tệp.
  void read(Map<dynamic, dynamic> h, String name, int count, Uint8List Function(int n) next) {
    List<List<dynamic>> rows(Object? v) => (v as List? ?? const []).cast<List<dynamic>>();
    for (final p in rows(h['${name}plates'])) {
      final [x0, y0, w, hh, fw, fh, n, since, linked] = p.cast<int>();
      plates.add(Plate(x0, y0, w, hh, fw, fh, since: since, linked: linked == 1)..file = next(n));
    }
    flash.clear();
    for (final e in rows(h['${name}flash'])) {
      flash[e[0] as int] = e[1] as int;
    }
    final all = rows(h['${name}spots']);
    spots.clear();
    for (var k = 0; k < count; k++) {
      add();
      if (k >= all.length) continue;
      for (final s in rows(all[k])) {
        final [i, p, ...m] = s.cast<int>();
        spots[k][i] = _spot(p, m, next);
      }
    }
    for (final s in rows(h['${name}tails'])) {
      final [who, i, p, ...m] = s.cast<int>();
      (tail[(who, i)] ??= []).add(_spot(p, m, next));
    }
  }

  void dispose() {
    for (final p in plates) {
      p.image?.dispose();
      p.image = null;
    }
  }
}

/// Hai hình cùng một nền sáng tối khác nhau ra sao, đổi dần theo từng vùng.
class _Light {
  _Light._(this._gw, this._gh, this._g);
  static const _cell = 24;
  final int _gw, _gh;
  final Float32List _g;

  /// [pair] ghi màu của hình này và hình kia ở một điểm, false = không so được.
  static _Light between(int w, int h, bool Function(int x, int y, Float64List a, Float64List b) pair) {
    final gw = w ~/ _cell + 2, gh = h ~/ _cell + 2, a = Float64List(3), b = Float64List(3);
    final top = [for (var c = 0; c < 3; c++) Float32List(gw * gh)], low = [for (var c = 0; c < 3; c++) Float32List(gw * gh)];
    final at = List.filled(3, 0.0), bt = List.filled(3, 0.0);
    final apart = <double>[], rows = (h + 1) ~/ 4, cols = (w + 1) ~/ 4, skip = Float32List(rows * cols)..fillRange(0, rows * cols, double.infinity);
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < cols; i++) {
        if (i * 4 + 2 < w && j * 4 + 2 < h && pair(i * 4 + 2, j * 4 + 2, a, b)) apart.add(skip[j * cols + i] = math.log((a[0] + a[1] + a[2] + 24) / (b[0] + b[1] + b[2] + 24)));
      }
    }
    // Một góc nhỏ lệch hẳn phần còn lại là có người, có vật chắn ở một trong hai hình, không phải ánh sáng.
    apart.sort();
    final mid = apart.isEmpty ? 0.0 : apart[apart.length ~/ 2], few = apart.where((v) => (v - mid).abs() > .4).length < apart.length * .25;
    var n = 0;
    for (var y = 2; y < h; y += 4) {
      for (var x = 2; x < w; x += 4) {
        final v = skip[(y ~/ 4) * cols + x ~/ 4];
        if (v == double.infinity || few && (v - mid).abs() > .4 || !pair(x, y, a, b)) continue;
        final o = ((y + _cell ~/ 2) ~/ _cell) * gw + (x + _cell ~/ 2) ~/ _cell;
        n++;
        for (var c = 0; c < 3; c++) {
          top[c][o] += a[c] + 8;
          low[c][o] += b[c] + 8;
          at[c] += a[c] + 8;
          bt[c] += b[c] + 8;
        }
      }
    }
    final g = Float32List(gw * gh * 3)..fillRange(0, gw * gh * 3, 1);
    if (n > 0) {
      for (var c = 0; c < 3; c++) {
        var t = top[c], l = low[c];
        for (var k = 0; k < 2; k++) {
          t = boxBlur(t, gw, gh, 2);
          l = boxBlur(l, gw, gh, 2);
        }
        // Chỗ không so được thì theo mức chung.
        final all = at[c] / bt[c], some = 1.5 * bt[c] / n;
        for (var o = 0; o < gw * gh; o++) {
          g[o * 3 + c] = ((t[o] + some * all) / (l[o] + some)).clamp(.55, 1.8);
        }
      }
    }
    return _Light._(gw, gh, g);
  }

  double at(int x, int y, int c) {
    final int i = math.min(_gw - 2, x ~/ _cell), j = math.min(_gh - 2, y ~/ _cell), o = (j * _gw + i) * 3 + c;
    final fx = x % _cell / _cell, fy = y % _cell / _cell;
    return (_g[o] * (1 - fx) + _g[o + 3] * fx) * (1 - fy) + (_g[o + _gw * 3] * (1 - fx) + _g[o + _gw * 3 + 3] * fx) * fy;
  }
}

/// Thứ đứng chắn trước nền: một cái đầu, hoặc cả người.
abstract class Focus {
  /// Đủ rõ để tách khỏi nền không.
  bool get any;

  /// Phần khung hình cần có nền: trái, trên, phải, dưới.
  (double, double, double, double) get box;

  /// Điểm này chắc là nền tới đâu (0..1).
  double at(double x, double y);

  /// Điểm này có phải nền để đo độ sáng không.
  bool clear(double x, double y);

  /// Tâm và tầm của phần có thể lộ nền ra.
  (double, double, double) get spot;

  /// Mốc ở đây đáng nghe tới đâu khi bám nền: gần thì hơn, vì chỉ cần khít ở quanh đầu.
  double near(double x, double y);

  /// Quầng sáng loá ra quanh người mạnh tới đâu (0..1): ngược sáng, đèn gắt. Quầng đi theo người chứ không thuộc về nền.
  double get glow => 0;

  /// Bản nhẹ để giữ lại lâu, không ôm theo hình.
  Focus get bare;

  /// Màu của nền sát ngoài viền: mỗi hướng [dots] điểm. Âm = điểm đó không thấy nền.
  Float32List ring((Uint8List, int)? Function(double x, double y) at);
  static const dots = 20;
}

class HeadFocus extends Focus {
  HeadFocus(this.w, this.h, this.head, this.others, this.back, [this.glow = 0]);

  /// Quầng sáng: hầu hết các hướng, nền sát đầu đều sáng hơn nền xa hơn một chút.
  /// Nền nhiều vân, nhiều mảng nắng thì hướng sáng hướng tối: đó không phải quầng.
  static double halo(RgbaImage im, HeadLayer l, double? Function(double x, double y) back) {
    double? light(double angle, double r) {
      final (x, y) = l.m.at(angle, r);
      if (x < 0 || y < 0 || x >= im.width || y >= im.height || (back(x, y) ?? 0) < .9) return null;
      final d = math.max(1, l.m.fs * .03).round();
      var sum = 0.0;
      for (var j = -1; j <= 1; j++) {
        for (var i = -1; i <= 1; i++) {
          final o = ((y.toInt() + j * d).clamp(0, im.height - 1) * im.width + (x.toInt() + i * d).clamp(0, im.width - 1)) * 4;
          sum += .3 * im.pixels[o] + .59 * im.pixels[o + 1] + .11 * im.pixels[o + 2];
        }
      }
      return sum / 9 + 10;
    }

    final all = <double>[];
    for (var k = 0; k < 48; k++) {
      final angle = k * math.pi / 24;
      final (e, open) = l.edge(angle);
      if (open < .5) continue;
      final near = light(angle, e + l.soft * 2 + l.m.fs * .02), far = light(angle, e + l.soft * 2 + l.m.fs * .5);
      if (near != null && far != null) all.add(math.log(near / far));
    }
    if (all.length < 10) return 0;
    all.sort();
    return smoothstep(.06, .22, all[all.length ~/ 2]) * smoothstep(-.25, -.08, all[all.length ~/ 5]);
  }

  @override
  final double glow;
  final int w, h;
  final HeadLayer head;
  final List<HeadLayer> others;
  final double? Function(double x, double y) back;

  @override
  bool get any => head.any && head.m.fs >= 12;

  @override
  (double, double, double, double) get box {
    final reach = head.m.fs * 2.3;
    return (head.m.cx - reach, head.m.cy - reach, head.m.cx + reach, head.m.cy + reach);
  }

  @override
  bool clear(double x, double y) => (back(x, y) ?? 0) >= .8;

  @override
  double at(double x, double y) {
    if (x < 0 || y < 0 || x >= w || y >= h) return 0;
    final b = back(x, y);
    // Ngoài vùng đã xem: phía trên cằm coi là nền, phía dưới có thể là người.
    final above = (x - head.m.hx) * head.m.uy - (y - head.m.hy) * head.m.ux;
    var t = b != null ? smoothstep(.7, .97, b) : above > 0 ? .4 : 0.0;
    for (final l in [head, ...others]) {
      if (t <= 0) return 0;
      final (angle, r) = l.m.polar(x, y);
      // Dưới cằm người bên cạnh là thân của họ.
      if (!identical(l, head) && (x - l.m.hx) * l.m.uy - (y - l.m.hy) * l.m.ux < 0 && ((x - l.m.hx) * l.m.ux + (y - l.m.hy) * l.m.uy).abs() < l.m.fs * 1.7) return 0;
      if (r > l.m.fs * 2) continue;
      t *= smoothstep(0, l.m.fs * .15, r - l.edge(angle).$1 - l.soft * 2 - l.m.fs * (.03 + .1 * l.loose + .4 * glow));
    }
    return t;
  }

  @override
  (double, double, double) get spot {
    var r = 0.0;
    for (var k = 0; k < HeadEdge.rays; k++) {
      if (head.open(k) > 0) r = math.max(r, head.radius(k));
    }
    return (head.m.cx, head.m.cy, r + head.m.fs * .3);
  }

  @override
  double near(double x, double y) {
    final dx = x - head.m.cx, dy = y - head.m.cy, r = head.m.fs * 2.5;
    return .15 + math.exp(-(dx * dx + dy * dy) / (r * r));
  }

  @override
  Focus get bare => HeadFocus(w, h, head, const [], (x, y) => null, glow);

  @override
  Float32List ring((Uint8List, int)? Function(double x, double y) at) {
    const ways = Backdrop.ways;
    final l = head;
    final out = Float32List(ways * Focus.dots * 3)..fillRange(0, ways * Focus.dots * 3, -1);
    for (var k = 0; k < ways; k++) {
      for (var a = -2; a <= 2; a++) {
        final angle = (k + a / 5) * 2 * math.pi / ways;
        final (e, open) = l.edge(angle);
        if (open < .5) continue;
        for (var j = 0; j < 4; j++) {
          final (x, y) = l.m.at(angle, e + l.soft * 2 + l.m.fs * (.01 + .4 * glow + .02 * j));
          final px = at(x, y);
          if (px == null) continue;
          for (var c = 0; c < 3; c++) {
            out[(k * Focus.dots + (a + 2) * 4 + j) * 3 + c] = px.$1[px.$2 + c] + 0.0;
          }
        }
      }
    }
    return out;
  }
}

/// Mọi người trong một khung, tách khỏi nền theo đúng mép áo, mép tay. Giữ ở dạng nén cho nhẹ máy.
class Cutout {
  Cutout(this.w, this.h, this.file);
  final int w, h;
  final Uint8List file;

  /// 16 mức là đủ mịn, mà nén còn chừng một hai KB.
  factory Cutout.of(Matte m) => Cutout(m.w, m.h, Uint8List.fromList(zlib.encode(Uint8List.fromList([for (final v in m.a) (v * 15).round() * 17]))));

  Person open() {
    final raw = zlib.decode(file);
    return Person(w, h, Float32List.fromList([for (final v in raw) v / 255]));
  }
}

/// [Cutout] đã mở ra để dùng. Tọa độ hỏi vào tính theo phần của khung hình (0..1).
class Person {
  Person(this.w, this.h, this.a) : wide = boxBlur(a, w, h, 2) {
    var s = 1e-6, x = 0.0, y = 0.0;
    for (var o = 0; o < a.length; o++) {
      s += a[o];
      x += a[o] * (o % w + .5);
      y += a[o] * (o ~/ w + .5);
    }
    mid = (x / s / w, y / s / h);
  }
  final int w, h;

  /// Độ chắc là người, và bản nới rộng để che hết màu áo, màu tóc lem ra nền.
  final Float32List a, wide;
  late final (double, double) mid;

  double at(double u, double v) => sampleBilinear(a, w, h, u * w - .5, v * h - .5);
  double near(double u, double v) => sampleBilinear(wide, w, h, u * w - .5, v * h - .5);
}

class BodyFocus extends Focus {
  /// [heads]: chỗ các đầu (tâm, bề rộng mặt), tính bằng điểm ảnh.
  BodyFocus(this.w, this.h, Person p, [this._heads = const []]) : _far = boxBlur(p.wide, p.w, p.h, 2), _mw = p.w, _mh = p.h, _mid = (p.mid.$1 * w, p.mid.$2 * h) {
    var l = p.w, t = p.h, r = -1, b = -1;
    for (var y = 0, o = 0; y < p.h; y++) {
      for (var x = 0; x < p.w; x++, o++) {
        if (_far![o] < .02) continue;
        l = math.min(l, x);
        r = math.max(r, x);
        t = math.min(t, y);
        b = math.max(b, y);
      }
    }
    any = r > l && b > t;
    final kx = w / p.w, ky = h / p.h;
    box = any ? (l * kx, t * ky, (r + 1) * kx, (b + 1) * ky) : (0, 0, 0, 0);
    _points = any ? _rim() : Float32List(0);
  }
  BodyFocus._(this.w, this.h, this.box, this._mid, this._points) : _heads = const [], _far = null, _mw = 0, _mh = 0, any = true;

  final int w, h, _mw, _mh;
  final Float32List? _far;
  final (double, double) _mid;

  /// Những điểm nền sát ngoài người, [_each] điểm cho mỗi hướng. Âm = hướng đó hết khung.
  late final Float32List _points;
  static const _each = Focus.dots;

  @override
  late final bool any;
  @override
  late final (double, double, double, double) box;

  double _body(double x, double y) => sampleBilinear(_far!, _mw, _mh, (x + .5) * _mw / w - .5, (y + .5) * _mh / h - .5);

  Float32List _rim() {
    final out = Float32List(Backdrop.ways * _each * 2)..fillRange(0, Backdrop.ways * _each * 2, -1), step = w / _mw * 1.5, most = math.sqrt(w * w + h * h);
    for (var k = 0; k < Backdrop.ways; k++) {
      for (var a = 0; a < 5; a++) {
        final angle = (k + (a - 2) / 5) * 2 * math.pi / Backdrop.ways, cx = math.cos(angle), cy = math.sin(angle);
        var last = 0.0;
        for (var r = 0.0; r < most; r += step) {
          final x = _mid.$1 + cx * r, y = _mid.$2 + cy * r;
          if (x < 0 || y < 0 || x >= w || y >= h) break;
          if (_body(x, y) > .02) last = r;
        }
        for (var j = 0; j < 4; j++) {
          final r = last + step * (1.5 + j * 1.5), x = _mid.$1 + cx * r, y = _mid.$2 + cy * r, o = (k * _each + a * 4 + j) * 2;
          if (x < 1 || y < 1 || x >= w - 1 || y >= h - 1) continue;
          out[o] = x;
          out[o + 1] = y;
        }
      }
    }
    return out;
  }

  @override
  bool clear(double x, double y) => _bare(x, y) >= .8;

  double _bare(double x, double y) => x < 0 || y < 0 || x >= w || y >= h || _far == null ? 0 : 1 - smoothstep(.01, .2, _body(x, y));

  /// Quanh đầu có tóc bay mà mặt nạ không thấy: chỉ tạm tin, có khung khác thấy rõ hơn thì thay.
  final List<(double, double, double)> _heads;
  @override
  double at(double x, double y) {
    var v = _bare(x, y);
    for (final (cx, cy, wide) in _heads) {
      if (v <= .35) break;
      final d = math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy)) / wide;
      v = math.min(v, .35 + .65 * smoothstep(1.1, 1.4, d));
    }
    return v;
  }

  @override
  (double, double, double) get spot {
    final (l, t, r, b) = box;
    return ((l + r) / 2, (t + b) / 2, math.sqrt((r - l) * (r - l) + (b - t) * (b - t)) / 2);
  }

  @override
  double near(double x, double y) {
    // Càng gần người càng cần khít.
    final (l, t, r, b) = box;
    final dx = math.max(0.0, math.max(l - x, x - r)), dy = math.max(0.0, math.max(t - y, y - b)), k = w * .2;
    return .15 + math.exp(-(dx * dx + dy * dy) / (k * k));
  }

  @override
  Focus get bare => BodyFocus._(w, h, box, _mid, _points);

  @override
  Float32List ring((Uint8List, int)? Function(double x, double y) at) {
    final out = Float32List(Backdrop.ways * _each * 3)..fillRange(0, Backdrop.ways * _each * 3, -1);
    for (var j = 0; j < Backdrop.ways * _each; j++) {
      if (_points[j * 2] < 0) continue;
      final px = at(_points[j * 2], _points[j * 2 + 1]);
      if (px == null) continue;
      for (var c = 0; c < 3; c++) {
        out[j * 3 + c] = px.$1[px.$2 + c] + 0.0;
      }
    }
    return out;
  }
}

/// Nét của hình: độ sáng trừ đi mức chung quanh đó. Đèn sáng lên hay tối đi thì nét vẫn vậy, nên bám được nền khi ánh sáng đổi.
class Fine {
  Fine(RgbaImage im) : w = im.width, h = im.height, _v = Float32List(im.width * im.height), _raw = Float32List(im.width * im.height) {
    final raw = _raw, px = im.pixels;
    for (var i = 0, o = 0; i < raw.length; i++, o += 4) {
      raw[i] = px[o] * .3 + px[o + 1] * .59 + px[o + 2] * .11;
    }
    final mean = boxBlur(raw, w, h, reach);
    for (var y = 1; y < h - 1; y++) {
      for (var x = 1, i = y * w + 1; x < w - 1; x++, i++) {
        _v[i] = (raw[i] * 2 + raw[i - 1] + raw[i + 1] + raw[i - w] + raw[i + w]) / 6 - mean[i];
      }
    }
  }

  // Trong hình có nhiều người thì khung này được hỏi mấy lần liền.
  static final _made = Expando<Fine>();
  static Fine of(RgbaImage im) => _made[im] ??= Fine(im);

  static const reach = 9, dim = 4, wide = 24;
  final int w, h;
  final Float32List _v;
  final Float32List _raw;

  /// Chỉ cần tới khi máy giật mạnh.
  late final Float32List _w = () {
    final a = boxBlur(_raw, w, h, dim), b = boxBlur(_raw, w, h, wide);
    for (var i = 0; i < a.length; i++) {
      a[i] -= b[i];
    }
    return a;
  }();
  double rough(double x, double y) => _w[y.round() * w + x.round()];
  bool inside(double x, double y) => x >= 2 && y >= 2 && x < w - 3 && y < h - 3;
  double near(double x, double y) => _v[y.round() * w + x.round()];
  double at(double x, double y) {
    final i = x.floor(), j = y.floor(), fx = x - i, fy = y - j, o = j * w + i;
    return (_v[o] * (1 - fx) + _v[o + 1] * fx) * (1 - fy) + (_v[o + w] * (1 - fx) + _v[o + w + 1] * fx) * fy;
  }
}
