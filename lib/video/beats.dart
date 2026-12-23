import 'dart:math' as math;
import 'dart:typed_data';

/// Lưới phách: thời điểm (giây) của từng phách và phách mạnh (đầu ô nhịp).
class BeatGrid {
  BeatGrid(this.beats, {this.barLength = 4, this.down = 0, this.heard = true});
  final List<double> beats;

  /// Phách nghe được từ nhạc thật (không phải lưới đều khi không có nhạc).
  final bool heard;
  final int barLength;

  /// Thứ tự của phách mạnh đầu tiên.
  final int down;

  factory BeatGrid.fromBpm(double bpm, double seconds, {double offset = 0}) {
    final step = 60 / bpm;
    return BeatGrid([for (var t = offset; t < seconds + step * 64; t += step) t]);
  }

  /// Phách cách đều (khi tắt khớp nhịp hoặc không có nhạc).
  factory BeatGrid.even(double step) => BeatGrid([for (var i = 0; i < 2000; i++) i * step], heard: false);

  /// Lưới nhìn từ giây [offset] của bài.
  BeatGrid from(double offset) {
    var skip = 0;
    while (skip < beats.length && beats[skip] < offset - .02) {
      skip++;
    }
    if (beats.length - skip < 2) return BeatGrid.even(.6);
    return BeatGrid([for (final t in beats.skip(skip)) math.max(0.0, t - offset)], barLength: barLength, down: (down - skip) % barLength);
  }

  double get interval => beats.length > 1 ? (beats.last - beats.first) / (beats.length - 1) : .6;

  /// Thời điểm của phách thứ [i] (tự kéo dài đều nếu vượt quá danh sách).
  double at(int i) {
    if (i < 0) return beats.first + i * interval;
    if (i < beats.length) return beats[i];
    return beats.last + (i - beats.length + 1) * interval;
  }

  /// Thứ tự của phách gần thời điểm [t] nhất.
  int indexAt(double t) {
    if (t >= beats.last) return beats.length - 1 + ((t - beats.last) / interval).round();
    var lo = 0, hi = beats.length - 1;
    while (hi - lo > 1) {
      final m = (lo + hi) ~/ 2;
      beats[m] <= t ? lo = m : hi = m;
    }
    return (t - beats[lo]).abs() <= (beats[hi] - t).abs() ? lo : hi;
  }

  /// Phách gần thời điểm [t] nhất.
  double nearest(double t) => at(indexAt(t));

  bool isDownbeat(int i) => (i - down) % barLength == 0;

  /// Hết cảnh dài [n] phách bắt đầu ở [t]. [bar]: cảnh dài tròn ô nhịp thì kết thúc đúng đầu ô nhịp.
  double after(double t, int n, {bool bar = false}) {
    final i = indexAt(t);
    var j = i + n;
    if (bar && heard && n % barLength == 0) {
      final r = (j - down) % barLength;
      j += r * 2 <= barLength ? -r : barLength - r;
      if (j <= i) j += barLength;
    }
    return at(j);
  }

  /// Phách mạnh gần thời điểm [t] nhất.
  double nearestDown(double t) {
    final i = indexAt(t), r = (i - down) % barLength;
    final a = i - r, b = a + barLength;
    return a >= 0 && (t - at(a)).abs() <= (at(b) - t).abs() ? at(a) : at(b);
  }
}

const _hop = 128, _win = 512, _bands = 36;

/// Nghe nhịp từ tín hiệu mono 16-bit.
///
/// 1. Đường khởi âm: chỗ phổ âm bật lên (spectral flux có lọc rung giọng), chia theo dải trầm, trung, cao.
/// 2. Tempo theo thời gian: tự tương quan từng khúc 10 giây, chỉ được đổi từ từ.
/// 3. Quy hoạch động (Ellis 2007) tìm chuỗi phách vừa trúng tiếng gõ vừa đều. Thử vài tempo gấp đôi, một nửa
///    rồi giữ chuỗi mà tiếng trống nằm trên phách chứ không nằm giữa hai phách.
/// 4. Nắn thẳng chuỗi phách, tìm đầu ô nhịp theo tiếng trầm và chỗ đổi hòa âm.
(BeatGrid, double) detectBeats(Int16List pcm, int rate) {
  final seconds = pcm.length / rate;
  final n = (pcm.length - _win) ~/ _hop;
  if (n < 200) return (BeatGrid.fromBpm(100, seconds), seconds);
  final fps = rate / _hop;
  final x = Float64List(pcm.length);
  var power = 0.0;
  for (var i = 0; i < pcm.length; i++) {
    x[i] = pcm[i] / 32768;
    power += x[i] * x[i];
  }
  final gain = .1 / math.sqrt(power / x.length + 1e-9);
  final (low, mid, high) = _onsets(x, n, rate, gain);
  final drums = Float64List(n), all = Float64List(n);
  for (var f = 0; f < n; f++) {
    drums[f] = low[f] * 1.5 + mid[f];
    all[f] = drums[f] + high[f] * .6;
  }
  final e = _level(all, fps), d = _level(drums, fps), bass = _level(low, fps);

  // Tempo chung của bài, rồi vài mức họ hàng của nó.
  final tempi = _tempi(e, fps);
  final cand = <double>[];
  void add(double bpm) {
    if (bpm >= 62 && bpm <= 200 && cand.every((c) => (c / bpm - 1).abs() > .04)) cand.add(bpm);
  }

  final first = tempi.best;
  for (final k in const [1, 2, .5, 1.5, 2 / 3]) {
    add(first * k);
  }
  List<int>? beats;
  var top = double.negativeInfinity;
  for (final bpm in cand) {
    final path = tempi.near(bpm);
    final b = _track(e, (f) => fps * 60 / path[math.min(path.length - 1, (f / fps / _Tempi.step).floor())]);
    if (b.length < 4) continue;
    // Phách và điểm giữa hai phách, bên nào có trống rõ hơn thì bên đó mới là phách (hi-hat hay gõ lệch).
    for (final path in [b, _halves(b)]) {
      final hit = _mean(d, path) + _mean(bass, path), miss = _mean(d, _halves(path)) + _mean(bass, _halves(path));
      // Phách chẵn và lẻ mạnh yếu quá khác nhau là đang đếm gấp đôi.
      final even = _mean(d, [for (var i = 0; i < path.length; i += 2) path[i]]), odd = _mean(d, [for (var i = 1; i < path.length; i += 2) path[i]]);
      final uneven = (even - odd).abs() / (even.abs() + odd.abs() + .2);
      final oct = math.log(bpm / 112) / math.ln2;
      final score = (hit - .7 * miss) * (1 - .75 * uneven) * math.exp(-oct * oct / (2 * .8 * .8)) * (.75 + .25 * tempi.support(bpm)) * _explained(d, path);
      if (score <= top) continue;
      top = score;
      beats = path;
    }
  }
  if (beats == null || beats.length < 4 || top <= 0) return (BeatGrid.fromBpm(100, seconds), seconds);

  final times = _straighten(beats, e, fps);
  // Kéo lưới về tận đầu và cuối bài.
  final lead = times[math.min(4, times.length - 1)] - times[0], step = lead / math.min(4, times.length - 1);
  while (times.first - step > -.02) {
    times.insert(0, math.max(0, times.first - step));
  }
  final (bar, down) = _bars(x, times, bass, fps, rate);
  return (BeatGrid(times, barLength: bar, down: down), seconds);
}

/// Giữa cửa sổ của khung [f], tính bằng giây.
double _time(double f, double fps) => f / fps + _win / 2 / (fps * _hop);

/// Phần tiếng gõ nằm đúng trên phách hoặc phần tư phách. Tempo sai kiểu 2/3, 3/4 để sót nhiều tiếng gõ bên ngoài.
double _explained(Float64List d, List<int> b) {
  var on = 0.0, all = 1e-9;
  for (var i = 0; i + 1 < b.length; i++) {
    final len = b[i + 1] - b[i];
    for (var f = b[i]; f < b[i + 1]; f++) {
      final x = (f - b[i]) * 4 / len, off = (x - x.round()).abs() * len / 4;
      all += d[f];
      if (off <= 2.5) on += d[f];
    }
  }
  return math.pow(on / all, 1.5).toDouble();
}

List<int> _halves(List<int> b) => [for (var i = 0; i + 1 < b.length; i++) (b[i] + b[i + 1]) ~/ 2];

/// Trung bình đường [e] quanh các khung [at] (lấy đỉnh trong ±2 khung).
double _mean(Float64List e, List<int> at) {
  if (at.isEmpty) return 0;
  var s = 0.0;
  for (final f in at) {
    var m = 0.0;
    for (var k = math.max(0, f - 2); k <= math.min(e.length - 1, f + 2); k++) {
      m = math.max(m, e[k]);
    }
    s += m;
  }
  return s / at.length;
}

(Float64List, Float64List, Float64List) _onsets(Float64List x, int n, int rate, double gain) {
  final fft = _Fft(_win), re = Float64List(_win), im = Float64List(_win);
  final hann = [for (var i = 0; i < _win; i++) .5 - .5 * math.cos(2 * math.pi * i / _win)];
  // Dải chia theo tai nghe: dưới 500 Hz đều nhau, trên đó theo quãng.
  final edge = [for (var b = 0; b <= _bands + 1; b++) _hz(_mel(30) + (_mel(math.min(5200, rate * .48)) - _mel(30)) * b / (_bands + 1)) * _win / rate];
  final hist = [for (var i = 0; i < 3; i++) Float64List(_bands)];
  final out = [for (var i = 0; i < 3; i++) Float64List(n)];
  final mag = Float64List(_win ~/ 2 + 1);
  for (var f = 0; f < n; f++) {
    for (var i = 0; i < _win; i++) {
      re[i] = x[f * _hop + i] * hann[i] * gain;
      im[i] = 0;
    }
    fft.run(re, im);
    for (var i = 0; i < mag.length; i++) {
      mag[i] = math.sqrt(re[i] * re[i] + im[i] * im[i]);
    }
    final now = hist[f % 3], was = hist[(f + 1) % 3];
    for (var b = 0; b < _bands; b++) {
      final lo = edge[b], c = edge[b + 1], hi = math.max(edge[b + 2], c + 1);
      var s = 0.0, w = 0.0;
      for (var i = lo.floor(); i <= math.min(mag.length - 1, hi.ceil()); i++) {
        final k = i < c ? (i - lo) / math.max(.5, c - lo) : (hi - i) / (hi - c);
        if (k <= 0) continue;
        s += mag[i] * k;
        w += k;
      }
      now[b] = math.log(1 + 20 * (w > 0 ? s / w : 0));
    }
    if (f < 2) continue;
    for (var b = 0; b < _bands; b++) {
      // So với dải to nhất kề bên của hai khung trước: giọng rung, nốt trượt không bị tính là gõ.
      final prev = math.max(was[b], math.max(was[math.max(0, b - 1)], was[math.min(_bands - 1, b + 1)]));
      final up = now[b] - prev;
      if (up <= 0) continue;
      final hz = edge[b + 1] * rate / _win;
      out[hz < 160 ? 0 : (hz < 2200 ? 1 : 2)][f] += up;
    }
  }
  return (out[0], out[1], out[2]);
}

double _mel(num hz) => 1127 * math.log(1 + hz / 700);
double _hz(double mel) => 700 * (math.exp(mel / 1127) - 1);

/// Trừ nền, rồi chia theo độ mạnh của khúc nhạc quanh đó: đoạn êm và đoạn mạnh có tiếng nói như nhau.
Float64List _level(Float64List v, double fps) {
  final n = v.length, sum = Float64List(n + 1);
  for (var i = 0; i < n; i++) {
    sum[i + 1] = sum[i] + v[i];
  }
  final near = (fps * .3).round(), wide = (fps * 4).round();
  final out = Float64List(n), sq = Float64List(n + 1);
  for (var i = 0; i < n; i++) {
    final a = math.max(0, i - near), b = math.min(n, i + near + 1);
    out[i] = math.max(0, v[i] - (sum[b] - sum[a]) / (b - a));
    sq[i + 1] = sq[i] + out[i] * out[i];
  }
  final whole = math.sqrt(sq[n] / n) + 1e-9;
  final res = Float64List(n);
  for (var i = 0; i < n; i++) {
    final a = math.max(0, i - wide), b = math.min(n, i + wide + 1);
    res[i] = math.min(8, out[i] / (math.sqrt((sq[b] - sq[a]) / (b - a)) * .8 + whole * .2));
  }
  return res;
}

/// Tempo nghe được ở từng khúc của bài.
class _Tempi {
  _Tempi(this.score);

  /// Mỗi khúc cách nhau ngần này giây.
  static const step = 1.0;
  static const low = 45.0, ratio = 1.01;
  static final count = (math.log(240 / low) / math.log(ratio)).floor();
  static double bpm(int i) => low * math.pow(ratio, i);
  static int index(double bpm) => (math.log(bpm / low) / math.log(ratio)).round().clamp(0, count - 1);

  /// [khúc][mức tempo]
  final List<Float64List> score;
  late final Float64List total = () {
    final t = Float64List(count);
    for (final s in score) {
      for (var i = 0; i < count; i++) {
        t[i] += s[i] / score.length;
      }
    }
    return t;
  }();

  double get best {
    var k = 0;
    var top = -1.0;
    for (var i = 0; i < count; i++) {
      final o = math.log(bpm(i) / 115) / math.ln2;
      final v = total[i] * math.exp(-o * o / (2 * .8 * .8));
      if (v > top) {
        top = v;
        k = i;
      }
    }
    return bpm(k);
  }

  double support(double b) {
    final k = index(b);
    var m = 0.0;
    for (var i = math.max(0, k - 3); i <= math.min(count - 1, k + 3); i++) {
      m = math.max(m, total[i]);
    }
    return m / (total.reduce(math.max) + 1e-9);
  }

  /// Tempo từng khúc, quanh [b] và đổi từ từ (Viterbi).
  List<double> near(double b) {
    final a = index(b / 1.13), z = index(b * 1.13), w = z - a + 1;
    var cost = Float64List(w);
    final from = <Int32List>[];
    for (final s in score) {
      final next = Float64List(w), src = Int32List(w);
      for (var i = 0; i < w; i++) {
        var top = double.negativeInfinity;
        for (var k = math.max(0, i - 4); k <= math.min(w - 1, i + 4); k++) {
          final v = cost[k] - .035 * (i - k).abs();
          if (v > top) {
            top = v;
            src[i] = k;
          }
        }
        next[i] = top + s[a + i] - .002 * (a + i - index(b)).abs();
      }
      cost = next;
      from.add(src);
    }
    var k = 0;
    for (var i = 1; i < w; i++) {
      if (cost[i] > cost[k]) k = i;
    }
    final out = List.filled(score.length, 0.0);
    for (var t = score.length - 1; t >= 0; t--) {
      out[t] = bpm(a + k);
      k = from[t][k];
    }
    return out;
  }
}

_Tempi _tempi(Float64List e, double fps) {
  final w = (fps * 10).round(), jump = (fps * _Tempi.step).round();
  final size = 1 << (math.log(w * 1.55) / math.ln2).ceil();
  final fft = _Fft(size), re = Float64List(size), im = Float64List(size);
  final out = <Float64List>[];
  for (var c = 0; c < e.length; c += jump) {
    re.fillRange(0, size, 0);
    im.fillRange(0, size, 0);
    for (var i = 0; i < w; i++) {
      final f = c - w ~/ 2 + i;
      if (f >= 0 && f < e.length) re[i] = e[f] * (.5 - .5 * math.cos(2 * math.pi * i / w));
    }
    var mean = 0.0;
    for (var i = 0; i < w; i++) {
      mean += re[i] / w;
    }
    for (var i = 0; i < w; i++) {
      re[i] -= mean;
    }
    fft.run(re, im);
    for (var i = 0; i < size; i++) {
      re[i] = re[i] * re[i] + im[i] * im[i];
      im[i] = 0;
    }
    fft.run(re, im);
    final top = re[0] + 1e-9;
    double ac(double lag) {
      // Lấy đỉnh quanh đó một khung: tiếng gõ rất hẹp.
      final i = lag.round();
      if (i + 1 >= size ~/ 2) return 0;
      return math.max(0, math.max(re[i], math.max(re[i - 1], re[i + 1]) * .9) / top);
    }

    final s = Float64List(_Tempi.count);
    for (var i = 0; i < s.length; i++) {
      final lag = fps * 60 / _Tempi.bpm(i);
      s[i] = (ac(lag) + .7 * ac(lag * 2) + .5 * ac(lag * 3) + .5 * ac(lag * 4)) / 2.7;
    }
    out.add(s);
  }
  return _Tempi(out);
}

/// Chuỗi phách tốt nhất: tổng tiếng gõ trừ đi phần lệch khỏi khoảng cách [period] (số khung) tại chỗ.
List<int> _track(Float64List e, double Function(int f) period) {
  final n = e.length, best = Float64List(n), from = Int32List(n);
  // Làm mềm tiếng gõ một chút để phách không phải trúng đúng một khung.
  final soft = Float64List(n);
  for (var i = 0; i < n; i++) {
    soft[i] = e[i] * .5 + (i > 0 ? e[i - 1] * .25 : 0) + (i + 1 < n ? e[i + 1] * .25 : 0);
  }
  var tau = 0.0;
  var cost = Float64List(0);
  var a = 0, b = 0;
  for (var f = 0; f < n; f++) {
    final p = period(f);
    if (p != tau) {
      tau = p;
      a = math.max(1, (p * .55).round());
      b = (p * 1.9).round();
      cost = Float64List(b + 1);
      for (var k = a; k <= b; k++) {
        final l = math.log(k / p);
        cost[k] = 110 * l * l;
      }
    }
    var top = 0.0;
    var src = -1;
    for (var k = a; k <= b && k <= f; k++) {
      final v = best[f - k] - cost[k];
      if (v > top) {
        top = v;
        src = f - k;
      }
    }
    best[f] = top + soft[f];
    from[f] = src;
  }
  // Phách cuối: tốt nhất trong một nhịp rưỡi cuối bài.
  var k = n - 1;
  for (var f = math.max(0, n - (tau * 1.5).round()); f < n; f++) {
    if (best[f] > best[k]) k = f;
  }
  final out = <int>[];
  for (var f = k; f >= 0; f = from[f]) {
    out.add(f);
  }
  return out.reversed.toList();
}

/// Bài thu máy thì phách cách đều tuyệt đối: thay bằng một đường thẳng. Bài chơi tay thì chỉ làm mượt.
List<double> _straighten(List<int> beats, Float64List e, double fps) {
  final n = beats.length, t = List.filled(n, 0.0), w = List.filled(n, 0.0);
  for (var i = 0; i < n; i++) {
    // Đỉnh thật nằm giữa các khung.
    var f = beats[i];
    for (var k = math.max(1, f - 2); k <= math.min(e.length - 2, beats[i] + 2); k++) {
      if (e[k] > e[f]) f = k;
    }
    var at = f.toDouble();
    if (f > 0 && f + 1 < e.length) {
      final a = e[f - 1], b = e[f], c = e[f + 1], q = a - 2 * b + c;
      if (q < 0) at += (.5 * (a - c) / q).clamp(-.5, .5);
    }
    t[i] = _time(at, fps);
    w[i] = .05 + math.min(3, e[f]);
  }
  // Đường thẳng qua các điểm trong [a, b), bỏ dần điểm lệch.
  (double, double) line(int a, int b, double Function(int) weight) {
    var p = 0.0, q = 0.0;
    for (var round = 0; round < 3; round++) {
      var s = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0;
      for (var i = a; i < b; i++) {
        final r = round == 0 ? 0 : (t[i] - p - q * i).abs();
        final k = weight(i) / (1 + math.pow(r / .02, 2));
        s += k;
        sx += k * i;
        sy += k * t[i];
        sxx += k * i * i;
        sxy += k * i * t[i];
      }
      final d = s * sxx - sx * sx;
      if (d.abs() < 1e-12) return (t[a] - a * .5, .5);
      q = (s * sxy - sx * sy) / d;
      p = (sy - q * sx) / s;
    }
    return (p, q);
  }

  final (p, q) = line(0, n, (i) => w[i]);
  final off = [for (var i = 0; i < n; i++) if (w[i] > .6) (t[i] - p - q * i).abs()]..sort();
  if (off.isNotEmpty && off[(off.length * .85).floor()] < .03) return [for (var i = 0; i < n; i++) p + q * i];
  final out = <double>[];
  for (var i = 0; i < n; i++) {
    const h = 6;
    final a = math.max(0, math.min(i - h, n - 2 * h - 1)), b = math.min(n, math.max(i + h + 1, 2 * h + 1));
    final (c, m) = line(a, b, (k) => w[k] * math.exp(-math.pow((k - i) / 4, 2) / 2));
    out.add(c + m * i);
  }
  for (var i = 1; i < n; i++) {
    if (out[i] <= out[i - 1] + .1) return t;
  }
  return out;
}

/// Số phách mỗi ô nhịp (4 hoặc 3) và phách mạnh đầu tiên: nơi tiếng trầm nặng và hòa âm hay đổi.
(int, int) _bars(Float64List x, List<double> beats, Float64List bass, double fps, int rate) {
  const size = 2048;
  final n = beats.length;
  if (n < 12) return (4, 0);
  final fft = _Fft(size), re = Float64List(size), im = Float64List(size);
  final hann = [for (var i = 0; i < size; i++) .5 - .5 * math.cos(2 * math.pi * i / size)];
  final note = [for (var i = 0; i < size ~/ 2; i++) i * rate / size < 75 || i * rate / size > 1800 ? -1 : (12 * math.log(i * rate / size / 440) / math.ln2).round() % 12];
  var before = Float64List(12);
  final turn = Float64List(n), hit = Float64List(n);
  for (var i = 0; i < n; i++) {
    final a = (beats[i] * rate).round(), room = ((i + 1 < n ? beats[i + 1] - beats[i] : .5) * rate).round();
    final now = Float64List(12);
    for (final from in {a + 300, math.max(a + 300, a + room - size)}) {
      for (var k = 0; k < size; k++) {
        re[k] = from + k >= 0 && from + k < x.length ? x[from + k] * hann[k] : 0;
        im[k] = 0;
      }
      fft.run(re, im);
      for (var k = 0; k < size ~/ 2; k++) {
        if (note[k] >= 0) now[note[k]] += math.sqrt(re[k] * re[k] + im[k] * im[k]);
      }
    }
    var ab = 0.0, aa = 1e-9, bb = 1e-9;
    final m = now.reduce((a, b) => a + b) / 12;
    for (var k = 0; k < 12; k++) {
      now[k] = math.max(0, now[k] - m * .7);
      ab += now[k] * before[k];
      aa += now[k] * now[k];
      bb += before[k] * before[k];
    }
    turn[i] = i == 0 ? 0 : 1 - ab / math.sqrt(aa * bb);
    before = now;
    final f = ((beats[i] - _win / 2 / rate) * fps).round();
    for (var k = math.max(0, f - 3); k <= math.min(bass.length - 1, f + 3); k++) {
      hit[i] = math.max(hit[i], bass[k]);
    }
  }
  void norm(Float64List v) {
    final m = v.reduce((a, b) => a + b) / n;
    var s = 0.0;
    for (final a in v) {
      s += (a - m) * (a - m);
    }
    s = math.sqrt(s / n) + .05;
    for (var i = 0; i < n; i++) {
      v[i] = (v[i] - m) / s;
    }
  }

  norm(turn);
  norm(hit);
  (double, int) phase(int m) {
    var top = double.negativeInfinity, at = 0;
    for (var p = 0; p < m; p++) {
      var s = 0.0, c = 0;
      for (var i = p; i < n; i += m) {
        s += turn[i] + .7 * hit[i];
        c++;
      }
      if (s / c > top) {
        top = s / c;
        at = p;
      }
    }
    // Ô nhịp dài hơn thì trội hơn sẵn: đưa về cùng thước.
    return (top / math.sqrt(m - 1), at);
  }

  final (four, a) = phase(4);
  final (three, b) = phase(3);
  return three > four * 1.3 && three > .3 ? (3, b) : (4, a);
}

/// FFT cơ số 2 tại chỗ.
class _Fft {
  _Fft(this.n)
      : _cos = Float64List.fromList([for (var i = 0; i < n ~/ 2; i++) math.cos(2 * math.pi * i / n)]),
        _sin = Float64List.fromList([for (var i = 0; i < n ~/ 2; i++) math.sin(2 * math.pi * i / n)]),
        _rev = Int32List(n) {
    for (var i = 1, j = 0; i < n; i++) {
      var bit = n >> 1;
      for (; j & bit != 0; bit >>= 1) {
        j ^= bit;
      }
      j ^= bit;
      _rev[i] = j;
    }
  }
  final int n;
  final Float64List _cos, _sin;
  final Int32List _rev;

  void run(Float64List re, Float64List im) {
    for (var i = 0; i < n; i++) {
      final j = _rev[i];
      if (i < j) {
        final a = re[i], b = im[i];
        re[i] = re[j];
        im[i] = im[j];
        re[j] = a;
        im[j] = b;
      }
    }
    for (var len = 2; len <= n; len <<= 1) {
      final half = len >> 1, step = n ~/ len;
      for (var i = 0; i < n; i += len) {
        for (var k = 0; k < half; k++) {
          final c = _cos[k * step], s = -_sin[k * step], p = i + k, q = p + half;
          final a = re[q] * c - im[q] * s, b = re[q] * s + im[q] * c;
          re[q] = re[p] - a;
          im[q] = im[p] - b;
          re[p] += a;
          im[p] += b;
        }
      }
    }
  }
}
