import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/video/composer.dart';
import 'package:serene/video/media.dart';
import 'package:serene/video/music.dart';
import 'package:serene/video/templates.dart';

void main() {
  test('dòng thời gian: mỗi cảnh bắt đầu và kết thúc đúng phách', () {
    final grid = BeatGrid.fromBpm(120, 60);
    final items = [for (var i = 0; i < 5; i++) MediaItem('a$i.jpg')];
    for (final layout in VideoLayout.values) {
      final tl = buildTimeline(items, layout, 2, grid);
      expect(tl.shots, isNotEmpty);
      for (final s in tl.shots) {
        expect((s.start / .5 - (s.start / .5).round()).abs(), lessThan(1e-9), reason: '$layout');
        expect((s.end / .5 - (s.end / .5).round()).abs(), lessThan(1e-9), reason: '$layout');
      }
      final used = {for (final s in tl.shots) ...s.items};
      expect(used, {0, 1, 2, 3, 4}, reason: '$layout');
    }
    // Ít ảnh thì lặp lại cho đủ ~8 giây.
    final short = buildTimeline(items.take(2).toList(), VideoLayout.single, 1, grid);
    expect(short.duration, greaterThanOrEqualTo(2));
  });

  test('nhận nhịp: nhạc trống 100 BPM ra gần 100 BPM', () {
    const rate = 11025;
    final n = rate * 20;
    final pcm = Int16List(n);
    final r = math.Random(1);
    for (var b = 0.0; b < 20; b += .6) {
      final s0 = (b * rate).round();
      for (var i = 0; i < 1500 && s0 + i < n; i++) {
        final t = i / rate;
        pcm[s0 + i] = (12000 * math.sin(2 * math.pi * 60 * t) * math.exp(-t / .05) + r.nextInt(400) - 200).round();
      }
    }
    final (g, secs) = detectBeats(pcm, rate);
    expect(secs, closeTo(20, .01));
    expect(60 / g.interval, closeTo(100, 3));
  });

  test('mọi mẫu trỏ tới nhạc có thật', () {
    for (final t in videoTemplates) {
      expect(trackById(t.track), isNotNull, reason: t.id);
    }
  });
}
