import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'beats.dart';
import 'ffmpeg.dart';

export 'beats.dart';

/// Nhạc nền của video: tiếng lấy từ một video người dùng chọn, kèm phách đã nghe được.
class VideoMusic {
  VideoMusic({required this.path, required this.name, required this.seconds, required this.beats, required this.peaks, this.bar = 4, this.down = 0, this.offset = 0, this.volume = 1});
  final String path, name;
  final double seconds;
  final List<double> beats;

  /// Số phách mỗi ô nhịp và thứ tự phách mạnh đầu tiên.
  final int bar, down;
  late final BeatGrid whole = BeatGrid(beats, barLength: bar, down: down);

  /// Độ to theo thời gian (0..1), [peaksPerSecond] điểm mỗi giây, để vẽ sóng nhạc.
  final List<double> peaks;

  /// Nhạc bắt đầu từ giây này của bài.
  double offset;
  double volume;

  /// Phần nhạc còn lại kể từ [offset]; video dài hơn thì phần này lặp lại.
  double get span => math.max(.5, seconds - offset);

  /// Phách theo giờ của video (0 = đầu video).
  BeatGrid get grid => whole.from(offset);

  /// Chỗ hay nhất để làm nhạc cho video dài [length] giây: đầu ô nhịp mà từ đó nhạc to, đầy,
  /// nhất là vừa bật lên so với đoạn ngay trước nó (vào điệp khúc).
  double best(double length) {
    double mean(double a, double b) {
      final i = (a * peaksPerSecond).round().clamp(0, peaks.length), j = (b * peaksPerSecond).round().clamp(i, peaks.length);
      return j == i ? 0 : peaks.sublist(i, j).fold(0.0, (m, v) => m + v) / (j - i);
    }

    final room = math.max(0.0, seconds - math.min(length, seconds * .9));
    var top = -1.0, out = offset;
    for (var i = down; i < beats.length && beats[i] <= room; i += bar) {
      final t = beats[i], jump = t < 4 ? 0.0 : mean(t, t + 4) - mean(t - 4, t);
      final v = mean(t, t + math.max(4, math.min(length, 30))) + jump * 1.2;
      if (v > top) {
        top = v;
        out = t;
      }
    }
    return out;
  }

  int get bpm => beats.length < 2 ? 0 : (60 / whole.interval).round();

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
        'bar': bar,
        'down': down,
        'peaks': [for (final p in peaks) (p * 100).round()],
      };

  static VideoMusic fromJson(Map<String, dynamic> m, String path) => VideoMusic(
        path: path,
        name: m['name'] as String,
        seconds: (m['seconds'] as num).toDouble(),
        offset: (m['offset'] as num?)?.toDouble() ?? 0,
        volume: (m['volume'] as num?)?.toDouble() ?? 1,
        beats: [for (final b in m['beats'] as List) (b as num) / 1000],
        bar: m['bar'] as int? ?? 4,
        down: m['down'] as int? ?? 0,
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
  return VideoMusic(path: out, name: name, seconds: seconds, beats: grid.beats, bar: grid.barLength, down: grid.down, peaks: peaks);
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
