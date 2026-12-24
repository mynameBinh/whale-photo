import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/video/notes.dart';
import 'package:serene/video/composer.dart';
import 'package:serene/video/media.dart';
import 'package:serene/video/music.dart';
import 'package:serene/video/scenes.dart';
import 'package:serene/video/speed.dart';
import 'package:serene/video/templates.dart' show videoTemplates;

void main() {
  test('chữ: tùy biến lưu và mở lại đủ, dự án cũ thiếu mục mới vẫn mở được', () {
    final n = TextNote('xin chào', NoteLook.subtitle)
      ..font = NoteFont.hand
      ..align = 1
      ..plate = const Color(0xCC1D1D1F)
      ..opacity = .4
      ..wide = .3
      ..scale = 6;
    final m = n.toJson(), b = TextNote.fromJson(m);
    expect((b.font, b.align, b.plate, b.opacity, b.wide, b.scale), (n.font, n.align, n.plate, n.opacity, n.wide, n.scale));
    expect(b.toJson(), n.copy().toJson());
    final old = TextNote.fromJson({...m}..removeWhere((k, _) => const {'font', 'align', 'plate', 'opacity', 'wide'}.contains(k)));
    expect((old.font, old.align, old.plate, old.opacity, old.wide), (null, null, null, 1.0, null));
  });

  test('nhạc nhịp ba và đoạn hay nhất', () {
    final beats = [for (var i = 0; i < 160; i++) .3 + i * .5];
    // Điệp khúc to hẳn lên từ giây 40.
    final m = VideoMusic(path: '', name: '', seconds: 80, beats: beats, bar: 4, down: 1, peaks: [for (var i = 0; i < 800; i++) i < 400 ? .3 : .9]);
    final at = m.best(15);
    expect(at, closeTo(40, 1.1));
    expect(m.whole.isDownbeat(m.whole.indexAt(at)), isTrue);

    final waltz = BeatGrid([for (var i = 0; i < 200; i++) i * .5], barLength: 3);
    final tl = buildTimeline([for (var i = 0; i < 4; i++) MediaItem('$i.jpg')], 4, waltz);
    for (final s in tl.shots) {
      expect(waltz.isDownbeat(waltz.indexAt(s.end)), isTrue);
    }
  });

  test('dòng thời gian: mỗi cảnh bắt đầu và kết thúc đúng phách', () {
    final grid = BeatGrid.fromBpm(120, 60);
    for (final layout in SceneLayout.values) {
      final items = [for (var i = 0; i < 5; i++) MediaItem('a$i.jpg')];
      arrange(items, layout);
      normalise(items);
      final tl = buildTimeline(items, 2, grid);
      expect(tl.shots, isNotEmpty);
      for (final s in tl.shots) {
        expect((s.start / .5 - (s.start / .5).round()).abs(), lessThan(1e-9), reason: '$layout');
        expect((s.end / .5 - (s.end / .5).round()).abs(), lessThan(1e-9), reason: '$layout');
      }
      final used = {for (final s in tl.shots) ...s.items};
      expect(used, {0, 1, 2, 3, 4}, reason: '$layout');
    }
  });

  test('cảnh đã đặt độ dài thì giữ đúng số giây, cảnh sau lại bắt vào phách', () {
    final grid = BeatGrid.fromBpm(120, 60);
    final items = [for (var i = 0; i < 3; i++) MediaItem('a$i.jpg')];
    items[0].length = 1.23;
    final tl = buildTimeline(items, 2, grid);
    expect(tl.shots[0].length, closeTo(1.23, 1e-9));
    expect(tl.shots[1].end, closeTo(2, 1e-9));
    expect(tl.shots[2].end, closeTo(3, 1e-9));
  });

  test('ghép: ô phủ kín khung, không chồng nhau, thiếu ảnh vẫn không trống', () {
    const r = Rect.fromLTWH(0, 0, 900, 1600);
    for (final l in SceneLayout.values.where((l) => l.cells)) {
      for (var n = 1; n <= l.most; n++) {
        final cells = cellsOf(l, r, n, 0);
        expect(cells.length, n, reason: '$l $n');
        expect(cells.fold(0.0, (s, c) => s + c.width * c.height), closeTo(900 * 1600, 1), reason: '$l $n');
        for (var i = 0; i < n; i++) {
          for (var k = i + 1; k < n; k++) {
            final x = cells[i].intersect(cells[k]);
            expect(x.width <= .01 || x.height <= .01, isTrue, reason: '$l $n');
          }
        }
      }
    }
  });

  test('mẫu: mọi mẫu xếp hết ảnh, số ảnh nào cũng ra cảnh hợp lệ, tiêu đề điền đủ', () {
    expect({for (final t in videoTemplates) t.id}.length, videoTemplates.length);
    expect(videoTemplates.first.id, 'cut');
    for (final t in videoTemplates) {
      for (final n in [1, 2, 3, 5, 8, 12, 23]) {
        final items = [for (var i = 0; i < n; i++) MediaItem('a$i.jpg')];
        t.place(items);
        final before = [for (final m in items) (m.layout, m.joined)];
        normalise(items);
        expect([for (final m in items) (m.layout, m.joined)], before, reason: '${t.id} $n');
        for (final s in scenesOf(items)) {
          expect(s.length, inInclusiveRange(items[s.first].layout.least, items[s.first].layout.most), reason: '${t.id} $n');
        }
        final tl = buildTimeline(items, t.beatsPerShot, BeatGrid.fromBpm(120, 60));
        expect([for (final s in tl.shots) ...s.items], [for (var i = 0; i < n; i++) i]);
        for (final s in tl.shots) {
          expect(s.appear.every((a) => a >= 0 && a < s.length), isTrue, reason: '${t.id} $n');
        }
      }
      expect(t.titleFor(DateTime(2027)), isNot(contains('{')));
    }
  });

  test('ghép: tắt hiện lần lượt thì các ô cùng vào, riêng kiểu đi từng ảnh vẫn lần lượt', () {
    for (final l in SceneLayout.values.where((l) => l.most > 1)) {
      final items = [for (var i = 0; i < l.most.clamp(2, 6); i++) MediaItem('a$i.jpg')];
      arrange(items, l);
      final s = buildTimeline(items, 2, BeatGrid.fromBpm(120, 60), stagger: false).shots.first;
      expect(s.appear.skip(1).every((a) => l.steps ? a > 0 : a == 0), isTrue, reason: '$l');
    }
  });

  test('ghép: bớt ảnh đầu cảnh hay ghép quá số ô vẫn ra các cảnh hợp lệ', () {
    final items = [for (var i = 0; i < 7; i++) MediaItem('a$i.jpg')];
    for (final m in items) {
      m
        ..joined = true
        ..layout = SceneLayout.grid;
    }
    normalise(items);
    expect([for (final s in scenesOf(items)) s.length], [4, 3]);
    items.removeRange(4, 6);
    normalise(items);
    expect([for (final s in scenesOf(items)) s.length], [4, 1]);
    expect(items.last.layout, SceneLayout.full);
  });

  test('tốc độ: đường cong đi hết clip, không lùi; đoạn hình dùng không đổi', () {
    for (final c in SpeedCurve.values) {
      expect(c.progress(0), 0);
      expect(c.progress(1), closeTo(1, 1e-9));
      for (var x = 0.0; x < 1; x += .01) {
        expect(c.progress(x + .01), greaterThan(c.progress(x)));
      }
    }
    final m = MediaItem('a.mp4')..source.total = 10;
    m
      ..speed = 2
      ..length = 3;
    expect(m.clipTime(1.5), closeTo(3, 1e-9));
    expect(m.usable, 5);
    m.start = 4;
    expect(m.clipTime(-.2, slack: .5), closeTo(3.6, 1e-9));
    expect(m.clipTime(-.2), closeTo(4, 1e-9));
  });

  test('clip ngắn hơn một cảnh: không kéo dài quá clip', () {
    final grid = BeatGrid.fromBpm(120, 60);
    final m = MediaItem('a.mp4')..source.total = 1.7;
    m.start = 1.2;
    final tl = buildTimeline([m, MediaItem('b.jpg')], 4, grid);
    expect(tl.shots[0].length, lessThanOrEqualTo(.5 + 1e-9));
    expect(tl.shots[0].length, greaterThanOrEqualTo(minShotSeconds));
    expect(m.clipTime(9), lessThan(1.7));
  });

  test('phách theo chỗ nhạc bắt đầu', () {
    final m = VideoMusic(path: '', name: '', seconds: 20, beats: [for (var i = 0; i < 40; i++) .1 + i * .5], peaks: const [], offset: 3);
    expect(m.grid.at(0), closeTo(.1, 1e-9));
    expect(m.grid.nearest(1.0), closeTo(1.1, 1e-9));
    expect(m.span, 17);
  });

  for (final bpm in [84.0, 100.0, 117.3, 120.0, 128.0]) {
    test('nhận nhịp $bpm: phách không trôi sau hơn một phút', () {
      const rate = 11025, secs = 80;
      final step = 60 / bpm;
      const n = rate * secs;
      final pcm = Int16List(n);
      final r = math.Random(1);
      for (var b = .21; b < secs; b += step) {
        final s0 = (b * rate).round();
        for (var i = 0; i < 1500 && s0 + i < n; i++) {
          final t = i / rate;
          pcm[s0 + i] = (12000 * math.sin(2 * math.pi * 60 * t) * math.exp(-t / .05) + r.nextInt(400) - 200).round();
        }
      }
      final (g, total) = detectBeats(pcm, rate);
      expect(total, closeTo(secs, .01));
      expect(60 / g.interval, closeTo(bpm, .6));
      for (final b in g.beats.skip(2).where((b) => b < secs - 1)) {
        final off = ((b - .21) / step - ((b - .21) / step).round()).abs() * step;
        expect(off, lessThan(.04), reason: 'phách ở $b');
      }
    });
  }
}
