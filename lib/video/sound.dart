import 'dart:math' as math;

import 'ffmpeg.dart';
import 'music.dart';
import 'speed.dart';

/// Tiếng của một đoạn clip trên timeline.
class SoundClip {
  const SoundClip(this.path, this.from, this.span, this.at, this.length, this.volume, {this.clean = false, this.curve = SpeedCurve.none});
  final String path;

  /// Đoạn lấy trong clip: từ giây [from], dài [span]. Đặt ở giây [at] của video, dài [length].
  final double from, span, at, length, volume;
  final bool clean;
  final SpeedCurve curve;

  String get key => '$path|${from.toStringAsFixed(3)}|${span.toStringAsFixed(3)}|${at.toStringAsFixed(3)}|${length.toStringAsFixed(3)}|${volume.toStringAsFixed(2)}|$clean|${curve.name}';
}

String _n(double v) => v.toStringAsFixed(4);

/// Đổi tốc độ mà không đổi giọng. atempo chỉ nhận từ 0,5 nên chậm hơn thì nối nhiều lần.
String _tempo(double v) {
  final out = <String>[];
  while (v < .5) {
    out.add('atempo=0.5');
    v /= .5;
  }
  out.add('atempo=${_n(math.min(v, 100))}');
  return out.join(',');
}

/// Trộn tiếng gốc của các clip với nhạc nền thành một tệp dài đúng [duration] giây.
/// Bản xem trước và bản xuất dùng chung tệp này nên nghe giống hệt nhau. False khi không có tiếng nào.
Future<bool> mixSound(List<SoundClip> clips, VideoMusic? music, {required double duration, required String out, bool duck = true}) async {
  if (clips.isEmpty && music == null) return false;
  final args = <String>['-y'], graph = <String>[];
  const same = 'aresample=44100,aformat=sample_fmts=fltp:channel_layouts=stereo';
  for (final (i, c) in clips.indexed) {
    args.addAll(['-ss', _n(c.from), '-t', _n(c.span + .05), '-i', c.path]);
    final clean = c.clean ? ',highpass=f=90,afftdn=nf=-25,acompressor=threshold=0.08:ratio=3:attack=8:release=160:makeup=2' : '';
    final steps = c.curve.steps, rate = c.span / c.length;
    final tail = 'volume=${_n(c.volume)},atrim=0:${_n(c.length)},afade=t=in:d=0.03,afade=t=out:st=${_n(math.max(0, c.length - .05))}:d=0.05,adelay=${(c.at * 1000).round()}:all=1[c$i]';
    if (steps.length == 1) {
      graph.add('[$i:a:0]$same$clean,${_tempo(rate)},$tail');
      continue;
    }
    // Đường cong: cắt thành từng khúc đều tốc độ rồi nối lại.
    final n = steps.length, k = rate / c.curve.mean, part = c.span / n;
    graph.add('[$i:a:0]$same$clean,asplit=$n${[for (var j = 0; j < n; j++) '[s${i}_$j]'].join()}');
    for (var j = 0; j < n; j++) {
      graph.add('[s${i}_$j]atrim=${_n(j * part)}:${_n((j + 1) * part)},asetpts=PTS-STARTPTS,${_tempo(steps[j] * k)}[t${i}_$j]');
    }
    graph.add('${[for (var j = 0; j < n; j++) '[t${i}_$j]'].join()}concat=n=$n:v=0:a=1,$tail');
  }
  final last = <String>[];
  if (clips.isNotEmpty) {
    graph.add('${[for (var i = 0; i < clips.length; i++) '[c$i]'].join()}amix=inputs=${clips.length}:duration=longest:normalize=0,apad[voice]');
  }
  if (music != null) {
    final m = clips.length, span = math.min(duration, music.span);
    args.addAll(['-ss', _n(music.offset), '-t', _n(span), '-i', music.path]);
    final loop = span < duration - .01 ? ',aloop=loop=-1:size=${(span * 44100).round()}' : '';
    graph.add('[$m:a:0]$same,atrim=0:${_n(span)},asetpts=PTS-STARTPTS$loop,atrim=0:${_n(duration)},volume=${_n(music.volume)},'
        'afade=t=in:d=0.05,afade=t=out:st=${_n(math.max(0, duration - 1.2))}:d=1.2,apad[music]');
    if (clips.isNotEmpty && duck) {
      // Có tiếng nói thì nhạc tự nhỏ lại, hết tiếng thì lên dần.
      graph.add('[voice]asplit=2[v1][v2]');
      graph.add('[music][v2]sidechaincompress=threshold=0.04:ratio=6:attack=40:release=500[low]');
      last.addAll(['[v1]', '[low]']);
    } else {
      last.addAll([if (clips.isNotEmpty) '[voice]', '[music]']);
    }
  } else {
    last.add('[voice]');
  }
  graph.add('${last.join()}${last.length > 1 ? 'amix=inputs=2:duration=first:normalize=0,' : ''}alimiter=limit=0.95:level=false,atrim=0:${_n(duration)}[out]');
  args.addAll(['-filter_complex', graph.join(';'), '-map', '[out]', '-vn', '-t', _n(duration), '-c:a', 'aac', '-b:a', '192k', out]);
  final (ok, log) = await runFFmpeg(args);
  if (!ok) throw Exception('Trộn tiếng lỗi: $log');
  return true;
}
