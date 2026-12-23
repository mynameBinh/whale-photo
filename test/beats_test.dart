// Bắt beat trên nhạc tự dựng: biết trước từng phách, phách mạnh nên đo được độ trúng.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/video/beats.dart';

const rate = 11025;

class Song {
  Song(this.name, this.pcm, this.beats, this.downs);
  final String name;
  final Int16List pcm;
  final List<double> beats, downs;
}

/// Dựng một bài: tempo theo giờ, kiểu trống, hòa âm đổi đầu ô nhịp.
Song make(String name, double Function(double t) bpm, String style, {int bar = 4, double start = .3, int secs = 50, double noise = .01, double human = 0, int seed = 1, double swing = 0, double voice = 0}) {
  final r = math.Random(seed), n = rate * secs, x = Float64List(n);
  void tone(double at, double hz, double amp, double decay, {double drop = 0, double attack = .003}) {
    final a = (at * rate).round();
    var ph = r.nextDouble() * 6;
    for (var i = 0; i < decay * 6 * rate && a + i < n; i++) {
      final t = i / rate;
      ph += 2 * math.pi * (hz + drop * math.exp(-t / .02)) / rate;
      if (a + i >= 0) x[a + i] += amp * math.sin(ph) * math.exp(-t / decay) * math.min(1, t / attack);
    }
  }

  void burst(double at, double amp, double decay, double bright) {
    final a = (at * rate).round();
    var was = 0.0;
    for (var i = 0; i < decay * 6 * rate && a + i < n; i++) {
      final w = r.nextDouble() * 2 - 1, v = bright > .5 ? (w - was) * .7 : (w + was) * .6;
      was = w;
      if (a + i >= 0) x[a + i] += amp * v * math.exp(-i / rate / decay);
    }
  }

  void kick(double t, [double a = .55]) => tone(t, 52, a, .09, drop: 90);
  void snare(double t, [double a = .3]) {
    burst(t, a, .06, .2);
    tone(t, 190, a * .6, .05);
  }

  void hat(double t, [double a = .1]) => burst(t, a, .018, 1);
  void chord(double t, int root, double a, double d, {double attack = .01}) {
    for (final k in const [0, 4, 7, 12]) {
      tone(t, 220 * math.pow(2, (root + k) / 12).toDouble(), a, d, attack: attack);
    }
    tone(t, 110 * math.pow(2, root / 12).toDouble() / 1, a * 1.2, d, attack: attack);
  }

  const roots = [0, -5, -3, 5, 2, -3, 5, -5];
  final beats = <double>[], downs = <double>[];
  var t = start;
  for (var i = 0; t < secs - .5; i++) {
    final step = 60 / bpm(t), b = i % bar, off = t + step * (.5 + swing);
    beats.add(t);
    if (b == 0) downs.add(t);
    final h = human == 0 ? 0.0 : (r.nextDouble() - .5) * 2 * human, at = t + h;
    if (b == 0) chord(at, roots[(i ~/ bar) % 8], .09, step * bar * .5);
    switch (style) {
      case 'house':
        kick(at);
        hat(off, .22);
        if (b.isOdd) snare(at, .2);
      case 'pop':
        if (b == 0 || b == 2) kick(at);
        if (b == 1 || b == 3) snare(at);
        if (i % 8 == 5) kick(off, .4);
        hat(at);
        hat(off);
      case 'rock':
        b.isEven ? kick(at) : snare(at, .45);
        if (b == 2) kick(off, .5);
        hat(at, .16);
        hat(off, .16);
      case 'trap':
        if (b == 0) kick(at, .7);
        if (b == 2) snare(at, .4);
        if (i % 8 == 3) kick(off, .5);
        for (var k = 0; k < 4; k++) {
          hat(t + step * k / 4, k == 0 ? .12 : .07);
        }
      case 'ballad':
        chord(at, roots[(i ~/ bar) % 8] + (b == 0 ? 0 : 12), .06, step * .6);
        if (b == 2) snare(at, .08);
      case 'waltz':
        b == 0 ? kick(at) : chord(at, roots[(i ~/ bar) % 8] + 12, .06, .12);
        if (b > 0) hat(at, .08);
      case 'latin':
        kick(at, b.isEven ? .5 : .35);
        // Tresillo: gõ lệch phách 3-3-2.
        if (i.isEven) {
          for (final k in const [.75, 1.5]) {
            snare(t + step * k, .22);
          }
        }
        hat(off, .08);
    }
    t += step;
  }
  if (voice > 0) {
    // Giọng nói, tiếng hát đè lên: âm có họa âm, đổi cao độ, vào ra không theo nhịp.
    var at = .0;
    while (at < secs - 1) {
      final d = .08 + r.nextDouble() * .3, f0 = 140 + r.nextDouble() * 120;
      for (var h = 1; h < 9; h++) {
        tone(at, f0 * h, voice / h, d, attack: .03, drop: 20.0 * (r.nextDouble() - .5));
      }
      at += .1 + r.nextDouble() * .45;
    }
  }
  final top = x.fold(.0, (m, v) => math.max(m, v.abs()));
  return Song(name, Int16List.fromList([for (final v in x) ((v / top * .8 + (r.nextDouble() - .5) * noise) * 32767).round().clamp(-32768, 32767)]), beats, downs);
}

/// Tỉ lệ trúng (F) trong ±[tol] giây.
double score(List<double> got, List<double> want, {double tol = .05}) {
  final a = want.where((t) => t > 3).toList(), b = got.where((t) => t > 3 && t < want.last + .2).toList();
  var hit = 0, k = 0;
  for (final t in a) {
    while (k < b.length && b[k] < t - tol) {
      k++;
    }
    if (k < b.length && (b[k] - t).abs() <= tol) {
      hit++;
      k++;
    }
  }
  return a.isEmpty || b.isEmpty ? 0 : 2 * hit / (a.length + b.length);
}

final songs = <Song Function()>[
  () => make('house 124', (_) => 124, 'house'),
  () => make('house 128 vào muộn', (_) => 128, 'house', start: 1.83, seed: 2),
  () => make('pop 96', (_) => 96, 'pop', seed: 3),
  () => make('pop 112 có hát', (_) => 112, 'pop', voice: .16, seed: 4),
  () => make('rock 142', (_) => 142, 'rock', human: .012, seed: 5),
  () => make('rock 76', (_) => 76, 'rock', seed: 6),
  () => make('trap 140', (_) => 140, 'trap', seed: 7),
  () => make('trap 72', (_) => 72, 'trap', seed: 8),
  () => make('ballad 68', (_) => 68, 'ballad', noise: .02, seed: 9),
  () => make('ballad 84 có hát', (_) => 84, 'ballad', voice: .05, seed: 10),
  () => make('ballad chơi tay', (t) => 92 + 6 * math.sin(t / 7), 'ballad', human: .015, seed: 11),
  () => make('pop nhanh dần', (t) => 100 + t * .35, 'pop', human: .008, seed: 12),
  () => make('waltz 132', (_) => 132, 'waltz', bar: 3, seed: 13),
  () => make('latin 98', (_) => 98, 'latin', seed: 14),
  () => make('swing 118', (_) => 118, 'pop', swing: .16, seed: 15),
  () => make('ồn đường phố', (_) => 120, 'pop', noise: .35, voice: .1, seed: 16),
];

void main() {
  test('bắt beat: trúng phách, đúng đầu ô nhịp trên nhiều kiểu nhạc', () {
    var sum = 0.0, bars = 0, fine = 0;
    final weak = <String>[];
    for (final f in songs) {
      final s = f(), sw = Stopwatch()..start();
      final (g, _) = detectBeats(s.pcm, rate);
      final ms = sw.elapsedMilliseconds;
      final v = score(g.beats, s.beats), d = score([for (var i = 0; i < g.beats.length; i++) if (g.isDownbeat(i)) g.beats[i]], s.downs);
      sum += v;
      if (d > .9) bars++;
      if (v > .9) fine++;
      if (v < .85) weak.add(s.name);
      stdout.writeln('${s.name.padRight(22)} phách ${v.toStringAsFixed(2)}  đầu ô ${d.toStringAsFixed(2)}  ${(60 / g.interval).toStringAsFixed(1)} bpm  $ms ms');
    }
    stdout.writeln('Trung bình ${(sum / songs.length).toStringAsFixed(3)}, đúng phách $fine/${songs.length}, đúng đầu ô nhịp $bars/${songs.length}');
    expect(sum / songs.length, greaterThan(.9), reason: '$weak');
  });
}
