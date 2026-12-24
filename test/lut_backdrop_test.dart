import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/engine/filters.dart';
import 'package:serene/engine/pipeline.dart';
import 'package:serene/video/composer.dart';
import 'package:serene/video/look.dart';
import 'package:serene/video/media.dart';
import 'package:serene/video/music.dart';
import 'package:serene/video/scenes.dart';
import 'package:serene/video/templates.dart';

/// Tên các LUT tìm được, hợp nhất đứng trước.
List<String> find(String q) {
  final hits = [for (final i in filterOrder) if (lutScore(q, filters[i].name, lutWords(i)) case final n when n > 0) (n, filters[i].name)];
  final top = [...hits]..sort((a, b) => b.$1.compareTo(a.$1));
  return [for (final h in top) h.$2];
}

Future<ui.Image> flat(ui.Color c) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(const ui.Rect.fromLTWH(0, 0, 60, 80), ui.Paint()..color = c);
  return rec.endRecording().toImage(60, 80);
}

void main() {
  test('tìm LUT: có dấu, không dấu, gõ dở, theo màu và cảnh', () {
    expect(find('phố đèn').first, 'Phố đèn');
    expect(find('pho den').first, 'Phố đèn');
    expect(find('BOM'), ['Bom tấn']);
    expect(find('teal'), containsAll(['Bom tấn', 'Cam lam']));
    expect(find('chan dung'), containsAll(['Da trong', 'Da ấm', 'Tạp chí']));
    expect(find('đen trắng').first, 'Đen trắng');
    expect(find('xanh lạnh'), containsAll(['Lạnh trong', 'Đêm xanh', 'Phim lạnh']));
    expect(find('zzz'), isEmpty);
    expect(find('  ').length, filterOrder.length);
    // Dấu gõ rời (tổ hợp) từ bàn phím máy tính.
    expect(find('pho\u0302\u0301 đe\u0300n').first, 'Phố đèn');
    for (final h in lutHints) {
      expect(find(h).length, inInclusiveRange(2, 14), reason: h);
    }
    // LUT người dùng đặt tên.
    expect(lutScore('da lat', 'Đà Lạt 2026', 'Đà Lạt 2026 của tôi'), greaterThan(0));
    // Mọi LUT đều có từ khóa riêng ngoài tên và nhóm.
    for (final i in filterOrder) {
      expect(lutWords(i).length, greaterThan('${filters[i].name} ${filters[i].group} '.length), reason: filters[i].name);
    }
  });

  test('LUT của video: độ đậm trộn đúng, gói rồi mở lại vẫn cùng màu', () {
    final lut = filterLut(filterOrder[3])!, half = lut.fade(.5);
    final a = lut.apply(.2, .5, .8), b = half.apply(.2, .5, .8);
    for (final (k, v) in [.2, .5, .8].indexed) {
      expect(b[k], closeTo((a[k] + v) / 2, .01));
    }
    final back = CubeLut.unpack(lut.pack(), title: 'x')!;
    expect(back.sameAs(lut), isTrue);
    expect(back.sameAs(half), isFalse);
    expect(CubeLut.unpack(Uint8List.fromList([1, 2, 3])), isNull);
    expect(CubeLut.parse(half.toText()).sameAs(half), isTrue);
    expect(VideoLook(3, amount: 0).table(), isNull);
    expect(const VideoLook(0).plain, isTrue);
    expect(VideoLook(0, own: lut, name: 'a') == VideoLook(0, own: lut, name: 'a', amount: .5), isFalse);
  });

  test('nền: lưu và mở lại, dự án cũ không có mục nền', () {
    final s = VideoStyle.of(videoTemplates.first);
    expect(s.backdropOf(SceneLayout.grid), VideoBackdrop.plain);
    expect(s.background, const ui.Color(0xFF000000));
    s
      ..backdrop = VideoBackdrop.dots
      ..background = const ui.Color(0xFFFDE2E4);
    final b = VideoStyle.of(videoTemplates.first)..readJson(s.toJson());
    expect((b.backdrop, b.background), (VideoBackdrop.dots, s.background));
    final old = s.toJson()..remove('backdrop');
    expect((VideoStyle.of(videoTemplates.first)..readJson(old)).backdrop, isNull);
    // Không mẫu nào lấy ảnh làm nền cho các ô hiện lần lượt.
    for (final t in videoTemplates) {
      final st = VideoStyle.of(t);
      for (final l in {t.layout, ...t.mix}.where((l) => l.group == LayoutGroup.grid)) {
        expect(st.backdropOf(l), isNot(VideoBackdrop.blur), reason: '${t.id} $l');
      }
    }
  });

  testWidgets('nền: ô chưa tới lượt thì thấy màu nền chứ không thấy ảnh đầu', (t) async {
    await t.runAsync(() async {
      await ensureComposerResources();
      const red = ui.Color(0xFFE02020);
      final first = await flat(red), other = await flat(const ui.Color(0xFF2060E0));
      Future<Uint8List> draw(SceneLayout l, VideoStyle st) async {
        final items = [for (var i = 0; i < l.most.clamp(2, 9); i++) MediaItem('$i.jpg')];
        arrange(items, l);
        final tl = buildTimeline(items, 2, BeatGrid.even(.5));
        final c = VideoComposer(template: videoTemplates.first, transition: VideoTransition.cut, timeline: tl, items: items, title: '', date: DateTime(2026), style: st, showDate: false, frames: {for (var i = 0; i < items.length; i++) i: i == 0 ? first : other});
        final rec = ui.PictureRecorder();
        // Ngay trước khi ô thứ hai hiện, ô đầu đã vào xong.
        c.paint(ui.Canvas(rec), const ui.Size(270, 480), tl.shots.first.appear[1] - .001);
        final im = await rec.endRecording().toImage(270, 480);
        return (await im.toByteData())!.buffer.asUint8List();
      }

      double share(Uint8List px, bool Function(int r, int g, int b) f) {
        var n = 0;
        for (var i = 0; i < px.length; i += 4) {
          if (f(px[i], px[i + 1], px[i + 2])) n++;
        }
        return n / (px.length / 4);
      }

      for (final l in [SceneLayout.split, SceneLayout.rows3, SceneLayout.hero, SceneLayout.grid, SceneLayout.six, SceneLayout.trio, SceneLayout.slant, SceneLayout.mosaic, SceneLayout.nine]) {
        final px = await draw(l, VideoStyle.of(videoTemplates.first));
        expect(share(px, (r, g, b) => r < 6 && g < 6 && b < 6), greaterThan(.35), reason: '$l: nền đen');
        expect(share(px, (r, g, b) => r > 180 && g < 80), inInclusiveRange(.05, .65), reason: '$l: ảnh đầu chỉ nằm trong ô của nó');
        // Màu nền khác thì phần trống theo màu ấy.
        final pink = await draw(l, VideoStyle.of(videoTemplates.first)..background = const ui.Color(0xFF00FF00));
        expect(share(pink, (r, g, b) => g > 240 && r < 10 && b < 10), greaterThan(.35), reason: '$l: nền theo màu chọn');
      }
      // Kiểu nền nào cũng ra hình khác nhau, trên nền tối lẫn nền sáng.
      for (final c in [const ui.Color(0xFF000000), const ui.Color(0xFFF3EDE2)]) {
        final seen = <int>{};
        for (final b in VideoBackdrop.values) {
          final px = await draw(SceneLayout.grid, VideoStyle.of(videoTemplates.first)
            ..background = c
            ..backdrop = b);
          seen.add(Object.hashAll(px));
        }
        expect(seen.length, VideoBackdrop.values.length, reason: '$c');
      }
    });
  });
}
