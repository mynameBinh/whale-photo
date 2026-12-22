import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'ffmpeg.dart';

/// Nhạc nền của video: tiếng lấy từ một video người dùng chọn, kèm phách đã nghe được.
class VideoMusic {
  VideoMusic({required this.path, required this.name, required this.seconds, required this.beats, required this.peaks, this.offset = 0, this.volume = 1});
  final String path, name;
  final double seconds;
  final List<double> beats;

  /// Độ to theo thời gian (0..1), [peaksPerSecond] điểm mỗi giây, để vẽ sóng nhạc.
  final List<double> peaks;

  /// Nhạc bắt đầu từ giây này của bài.
  double offset;
  double volume;

  /// Phần nhạc còn lại kể từ [offset]; video dài hơn thì phần này lặp lại.
  double get span => math.max(.5, seconds - offset);

  /// Phách theo giờ của video (0 = đầu video).
  BeatGrid get grid {
    final b = [for (final t in beats) if (t >= offset - .02) math.max(0.0, t - offset)];
    return b.length < 2 ? BeatGrid.even(.6) : BeatGrid(b);
  }

  int get bpm => beats.length < 2 ? 0 : (60 / BeatGrid(beats).interval).round();

  double peakAt(double videoTime) {
    if (peaks.isEmpty) return 0;
    return peaks[((offset + videoTime % span) * peaksPerSecond).floor().clamp(0, peaks.length - 1)];
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'seconds': seconds,
        'offset': offset,
        'volume': volume,
        'beats': [for (final b in beats) (b * 1000).round()],
        'peaks': [for (final p in peaks) (p * 100).round()],
      };

  static VideoMusic fromJson(Map<String, dynamic> m, String path) => VideoMusic(
        path: path,
        name: m['name'] as String,
        seconds: (m['seconds'] as num).toDouble(),
        offset: (m['offset'] as num?)?.toDouble() ?? 0,
        volume: (m['volume'] as num?)?.toDouble() ?? 1,
        beats: [for (final b in m['beats'] as List) (b as num) / 1000],
        peaks: [for (final p in m['peaks'] as List) (p as num) / 100],
      );
}

const peaksPerSecond = 10;

/// Lấy tiếng của video [source] ra tệp [out] (M4A) rồi nghe nhịp.
Future<VideoMusic> musicFromVideo(String source, String name, String out) async {
  final info = await probeMedia(source);
  if (info != null && !info.hasAudio) throw const FormatException('Video này không có tiếng. Chọn video khác có nhạc.');
  final (ok, _) = await runFFmpeg(['-y', '-i', source, '-vn', '-map', '0:a:0', '-c:a', 'aac', '-b:a', '192k', out]);
  if (!ok) throw const FormatException('Không lấy được nhạc từ video này.');
  final (grid, seconds, peaks) = await analyzeMusic(out);
  return VideoMusic(path: out, name: name, seconds: seconds, beats: grid.beats, peaks: peaks);
}

/// Lưới phách: thời điểm (giây) của từng phách và phách mạnh (đầu ô nhịp).
class BeatGrid {
  BeatGrid(this.beats, {this.barLength = 4});
  final List<double> beats;
  final int barLength;

  factory BeatGrid.fromBpm(double bpm, double seconds, {double offset = 0}) {
    final step = 60 / bpm;
    return BeatGrid([for (var t = offset; t < seconds + step * 64; t += step) t]);
  }

  /// Phách cách đều (khi tắt khớp nhịp hoặc không có nhạc).
  factory BeatGrid.even(double step) => BeatGrid([for (var i = 0; i < 2000; i++) i * step]);

  double get interval => beats.length > 1 ? (beats.last - beats.first) / (beats.length - 1) : .6;

  /// Thời điểm của phách thứ [i] (tự kéo dài đều nếu vượt quá danh sách).
  double at(int i) {
    if (i < beats.length) return beats[i];
    return beats.last + (i - beats.length + 1) * interval;
  }

  /// Phách gần thời điểm [t] nhất.
  double nearest(double t) {
    if (t >= beats.last) return beats.last + ((t - beats.last) / interval).round() * interval;
    var lo = 0, hi = beats.length - 1;
    while (hi - lo > 1) {
      final m = (lo + hi) ~/ 2;
      beats[m] <= t ? lo = m : hi = m;
    }
    return (t - beats[lo]).abs() <= (beats[hi] - t).abs() ? beats[lo] : beats[hi];
  }

  bool isDownbeat(int i) => i % barLength == 0;
}

/// Phân tích nhạc: giải mã bằng FFmpeg ra PCM, rồi tìm tempo, phách và độ to.
Future<(BeatGrid, double, List<double>)> analyzeMusic(String path) async {
  final dir = await videoTempDir();
  final pcm = '${dir.path}/whale_beat_${DateTime.now().microsecondsSinceEpoch}.raw';
  final (ok, _) = await runFFmpeg(['-y', '-i', path, '-vn', '-ac', '1', '-ar', '$_rate', '-f', 's16le', pcm]);
  if (!ok) {
    throw const FormatException('Không đọc được tệp nhạc này.');
  }
  final bytes = await File(pcm).readAsBytes();
  File(pcm).delete().ignore();
  return Isolate.run(() {
    final s = bytes.buffer.asInt16List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 2);
    final (grid, seconds) = detectBeats(s, _rate);
    return (grid, seconds, loudness(s, _rate));
  });
}

/// Độ to (0..1) của từng 1/[peaksPerSecond] giây.
List<double> loudness(Int16List pcm, int rate) {
  final step = rate ~/ peaksPerSecond;
  final out = <double>[];
  for (var i = 0; i < pcm.length; i += step) {
    var p = 0;
    for (var k = i; k < math.min(pcm.length, i + step); k++) {
      p = math.max(p, pcm[k].abs());
    }
    out.add(p / 32768);
  }
  final top = out.fold(.05, math.max);
  return [for (final p in out) p / top];
}

const _rate = 11025;

/// Tìm phách từ tín hiệu mono 16-bit: đường năng lượng khởi âm (spectral flux đơn giản theo dải),
/// tự tương quan để ra tempo 70–170 BPM, rồi chọn pha khớp nhất và tinh chỉnh từng phách theo đỉnh gần nhất.
(BeatGrid, double) detectBeats(Int16List pcm, int rate) {
  const hop = 256;
  final frames = math.max(0, pcm.length ~/ hop);
  final seconds = pcm.length / rate;
  if (frames < 50) return (BeatGrid.fromBpm(100, seconds), seconds);
  // Năng lượng theo 3 dải thô (thấp / giữa / cao) bằng lọc IIR một cực, rồi lấy phần tăng (flux).
  final env = Float64List(frames);
  var lo = 0.0, prevLo = 0.0, prevMid = 0.0, prevHi = 0.0;
  final a = math.exp(-2 * math.pi * 200 / rate), b = math.exp(-2 * math.pi * 2500 / rate);
  var l2 = 0.0;
  final bandLo = Float64List(frames), bandMid = Float64List(frames), bandHi = Float64List(frames);
  for (var f = 0; f < frames; f++) {
    var eLo = 0.0, eMid = 0.0, eHi = 0.0;
    for (var i = f * hop; i < f * hop + hop; i++) {
      final x = pcm[i] / 32768;
      lo = a * lo + (1 - a) * x;
      l2 = b * l2 + (1 - b) * x;
      eLo += lo * lo;
      eMid += (l2 - lo) * (l2 - lo);
      eHi += (x - l2) * (x - l2);
    }
    bandLo[f] = math.log(1 + 100 * eLo);
    bandMid[f] = math.log(1 + 100 * eMid);
    bandHi[f] = math.log(1 + 100 * eHi);
  }
  for (var f = 0; f < frames; f++) {
    final dLo = math.max(0.0, bandLo[f] - prevLo), dMid = math.max(0.0, bandMid[f] - prevMid), dHi = math.max(0.0, bandHi[f] - prevHi);
    env[f] = dLo * 1.4 + dMid + dHi * .6;
    prevLo = bandLo[f];
    prevMid = bandMid[f];
    prevHi = bandHi[f];
  }
  // Bỏ phần nền trôi chậm.
  final smooth = Float64List(frames);
  var acc = 0.0;
  const w = 16;
  for (var f = 0; f < frames; f++) {
    acc += env[f];
    if (f >= w) acc -= env[f - w];
    smooth[f] = math.max(0, env[f] - acc / math.min(f + 1, w));
  }
  final fps = rate / hop;
  // Tự tương quan, ưu tiên quanh 110 BPM.
  var bestLag = 0, bestScore = -1.0;
  final minLag = (fps * 60 / 170).floor(), maxLag = (fps * 60 / 70).ceil();
  for (var lag = minLag; lag <= maxLag; lag++) {
    var s = 0.0;
    for (var f = lag; f < frames; f++) {
      s += smooth[f] * smooth[f - lag];
    }
    final bpm = 60 * fps / lag;
    final prior = math.exp(-math.pow(math.log(bpm / 110) / math.ln2, 2) / (2 * .6 * .6));
    s = s / (frames - lag) * prior;
    if (s > bestScore) {
      bestScore = s;
      bestLag = lag;
    }
  }
  // Tinh chỉnh chu kỳ tới phần lẻ của khung cùng với pha, trên phút đầu của bài:
  // làm tròn chu kỳ thì sau nửa phút phách đã lệch cả nhịp.
  final head = math.min(frames, (fps * 60).round());
  double level(double x) {
    final i = x.floor();
    if (i < 0 || i + 1 >= frames) return 0;
    return smooth[i] + (smooth[i + 1] - smooth[i]) * (x - i);
  }

  var period = bestLag.toDouble(), phase = 0.0, top = -1.0;
  for (var p = bestLag - 1.0; p <= bestLag + 1.0; p += .04) {
    for (var o = 0.0; o < p; o += .5) {
      var s = 0.0;
      var n = 0;
      for (var x = o; x < head; x += p) {
        s += level(x);
        n++;
      }
      if (n > 0 && s / n > top) {
        top = s / n;
        period = p;
        phase = o;
      }
    }
  }
  // Đi theo bài: mỗi phách nhích dần về tiếng gõ gần nhất, để nhạc thu trực tiếp nhanh chậm chút vẫn khớp.
  final beats = <double>[];
  final tol = math.max(1, (period * .12).round());
  final base = period;
  for (var x = phase; x < frames; x += period) {
    final c = x.round();
    var best = -1;
    for (var k = math.max(0, c - tol); k <= math.min(frames - 1, c + tol); k++) {
      if (best < 0 || smooth[k] > smooth[best]) best = k;
    }
    if (best >= 0 && smooth[best] > top * .4) {
      final err = best - x;
      x += err * .3;
      period = (period + err * .02).clamp(base * .97, base * 1.03);
    }
    beats.add((x + .5) * hop / rate);
  }
  if (beats.length < 4) return (BeatGrid.fromBpm(100, seconds), seconds);
  return (BeatGrid(beats), seconds);
}
