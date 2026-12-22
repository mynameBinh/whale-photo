import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'ffmpeg.dart';

/// Nhạc nền dựng sẵn (tự tổng hợp bằng tool/make_music.py, không vướng bản quyền).
/// Tempo cố định, phách đầu ở 0 s, nên vị trí phách biết chính xác.
class MusicTrack {
  const MusicTrack(this.id, this.name, this.mood, this.bpm, this.seconds);
  final String id, name, mood;
  final double bpm, seconds;
  String get asset => 'assets/music/$id.m4a';
}

const musicTracks = [
  MusicTrack('lofi', 'Lofi sáng', 'Nhẹ · 84 BPM', 84, 47.2),
  MusicTrack('acoustic', 'Acoustic', 'Mộc · 100 BPM', 100, 49.5),
  MusicTrack('pop', 'Pop vui', 'Tươi · 118 BPM', 118, 50.3),
  MusicTrack('edm', 'Nhịp mạnh', 'Sôi động · 128 BPM', 128, 46.5),
  MusicTrack('piano', 'Piano nhẹ', 'Lắng · 72 BPM', 72, 48.2),
  MusicTrack('summer', 'Chill hè', 'Vui · 96 BPM', 96, 46.5),
];

MusicTrack? trackById(String? id) {
  for (final t in musicTracks) {
    if (t.id == id) return t;
  }
  return null;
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

  bool isDownbeat(int i) => i % barLength == 0;
}

/// Lấy đường dẫn tệp thật cho nhạc dựng sẵn (FFmpeg và trình phát cần tệp).
Future<String> trackFile(MusicTrack t) async {
  final dir = await videoTempDir();
  final f = File('${dir.path}/whale_music_${t.id}.m4a');
  if (!f.existsSync()) {
    final data = await rootBundle.load(t.asset);
    await f.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
  }
  return f.path;
}

/// Phân tích nhạc người dùng chọn: giải mã bằng FFmpeg ra PCM, rồi tìm tempo và phách.
Future<(BeatGrid, double)> analyzeMusic(String path) async {
  final dir = await videoTempDir();
  final pcm = '${dir.path}/whale_beat_${DateTime.now().microsecondsSinceEpoch}.raw';
  final (ok, _) = await runFFmpeg(['-y', '-i', path, '-vn', '-ac', '1', '-ar', '$_rate', '-f', 's16le', pcm]);
  if (!ok) {
    throw const FormatException('Không đọc được tệp nhạc này.');
  }
  final bytes = await File(pcm).readAsBytes();
  File(pcm).delete().ignore();
  return Isolate.run(() => detectBeats(bytes.buffer.asInt16List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 2), _rate));
}

const _rate = 11025;

/// Tìm phách từ tín hiệu mono 16-bit: đường năng lượng khởi âm (spectral flux đơn giản theo dải),
/// tự tương quan để ra tempo 70–170 BPM, rồi chọn pha khớp nhất và tinh chỉnh từng phách theo đỉnh gần nhất.
(BeatGrid, double) detectBeats(Int16List pcm, int rate) {
  const hop = 256, win = 1024;
  final frames = math.max(0, (pcm.length - win) ~/ hop);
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
  // Nội suy để lấy chu kỳ lẻ chính xác hơn.
  final period = bestLag.toDouble();
  // Pha: dịch nào cho tổng năng lượng ở các vị trí phách lớn nhất.
  var bestPhase = 0, phaseScore = -1.0;
  for (var p = 0; p < bestLag; p++) {
    var s = 0.0;
    for (var x = p.toDouble(); x < frames; x += period) {
      s += smooth[x.round().clamp(0, frames - 1)];
    }
    if (s > phaseScore) {
      phaseScore = s;
      bestPhase = p;
    }
  }
  // Tinh chỉnh từng phách về đỉnh gần nhất (±10% chu kỳ), giữ nhịp đều.
  final beats = <double>[];
  final tol = math.max(1, (period * .1).round());
  for (var x = bestPhase.toDouble(); x < frames; x += period) {
    final c = x.round();
    var best = c;
    for (var k = c - tol; k <= c + tol; k++) {
      if (k >= 0 && k < frames && smooth[k] > smooth[best.clamp(0, frames - 1)]) best = k;
    }
    final snapped = c + (best - c) * .5;
    beats.add((snapped * hop + win / 2) / rate);
  }
  if (beats.length < 4) return (BeatGrid.fromBpm(100, seconds), seconds);
  return (BeatGrid(beats), seconds);
}
