import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart' show Matrix4;

import 'media.dart';
import 'music.dart';
import 'templates.dart';

/// Một cảnh trên dòng thời gian: các ảnh/clip hiện trong cảnh và lúc mỗi cái xuất hiện.
class Shot {
  Shot(this.index, this.start, this.end, this.items, this.appear);
  final int index;
  final double start, end;
  final List<int> items;

  /// Giây (tính từ đầu cảnh) mỗi item xuất hiện.
  final List<double> appear;
  double get length => end - start;
}

class Timeline {
  Timeline(this.shots, this.grid);
  final List<Shot> shots;
  final BeatGrid grid;
  double get duration => shots.isEmpty ? 0 : shots.last.end;

  Shot? shotAt(double t) {
    if (shots.isEmpty) return null;
    for (final s in shots) {
      if (t < s.end) return s;
    }
    return shots.last;
  }
}

/// Dựng dòng thời gian. Cảnh để tự động thì kết thúc đúng phách; cảnh người dùng đã đặt độ dài thì giữ đúng số giây.
Timeline buildTimeline(List<MediaItem> items, VideoLayout layout, int beatsPerShot, BeatGrid grid) {
  final shots = <Shot>[];
  if (items.isEmpty) return Timeline(shots, grid);
  final bps = math.max(1, beatsPerShot);

  if (layout == VideoLayout.single) {
    var t = 0.0;
    for (var i = 0; i < items.length; i++) {
      final end = t + _shotSeconds(items[i], t, bps, grid);
      shots.add(Shot(i, t, end, [i], const [0]));
      t = end;
    }
    return Timeline(shots, grid);
  }

  var b = 0;
  void add(List<int> idx, int n, List<int> appearBeats) {
    final start = shots.isEmpty ? 0.0 : shots.last.end, end = grid.at(b + n);
    shots.add(Shot(shots.length, start, end, idx, [for (final a in appearBeats) a == 0 ? 0 : math.max(0, grid.at(b + a) - start)]));
    b += n;
  }

  List<int> group(int from, int most) => [for (var k = from; k < math.min(from + most, items.length); k++) k];

  switch (layout) {
    case VideoLayout.single:
      break;
    case VideoLayout.split:
      for (var i = 0; i < items.length; i += 2) {
        final idx = group(i, 2);
        final n = math.max(2, bps * 2);
        add(idx, n, [0, if (idx.length > 1) math.max(1, n ~/ 2)]);
      }
    case VideoLayout.grid || VideoLayout.polaroid:
      final most = layout == VideoLayout.grid ? 4 : 5;
      for (var i = 0; i < items.length; i += most) {
        final idx = group(i, most);
        add(idx, idx.length * bps + 2, [for (var k = 0; k < idx.length; k++) k * bps]);
      }
    case VideoLayout.strip:
      add(group(0, items.length), items.length * bps + 2, [for (var k = 0; k < items.length; k++) k * bps]);
  }
  return Timeline(shots, grid);
}

double _shotSeconds(MediaItem m, double t, int bps, BeatGrid grid) {
  // Clip chưa đọc xong thì coi như đủ dài.
  final most = m.isVideo && m.source.total > 0 ? math.max(minShotSeconds, m.usable) : double.infinity;
  if (m.length != null) return m.length!.clamp(minShotSeconds, most).toDouble();
  final step = grid.interval;
  var n = m.beats ?? bps;
  // Clip dài hơn một cảnh thì để chạy lâu hơn (tối đa 4 lần).
  if (m.beats == null && most.isFinite) n = (most / step).floor().clamp(bps, 4 * bps);
  var len = grid.nearest(t + n * step) - t;
  if (len < step * .5) len += step;
  // Clip ngắn hơn: lùi về phách trước, không được nữa thì chạy hết clip.
  while (len > most + 1e-6) {
    final back = grid.nearest(t + len - step) - t;
    if (back < math.max(minShotSeconds, step * .5) || back >= len) return most;
    len = back;
  }
  return math.max(minShotSeconds, len);
}

/// Chữ ngày kiểu Việt: "THỨ HAI · 21.12.2026".
String vnDate(DateTime d, {bool weekday = true}) {
  const days = ['THỨ HAI', 'THỨ BA', 'THỨ TƯ', 'THỨ NĂM', 'THỨ SÁU', 'THỨ BẢY', 'CHỦ NHẬT'];
  final s = '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
  return weekday ? '${days[d.weekday - 1]} · $s' : s;
}

double _ease(double x) {
  x = x.clamp(0.0, 1.0);
  return x < .5 ? 4 * x * x * x : 1 - math.pow(-2 * x + 2, 3) / 2;
}

double _out(double x) {
  x = x.clamp(0.0, 1.0);
  return 1 - math.pow(1 - x, 3).toDouble();
}

/// Ảnh nhiễu dùng cho hạt film (tạo một lần).
ui.Image? _grain;
Future<void> ensureComposerResources() async {
  if (_grain == null) {
    const n = 256;
    final r = math.Random(3);
    final px = Uint8List(n * n * 4);
    for (var i = 0; i < n * n; i++) {
      final v = r.nextInt(256);
      px[i * 4] = v;
      px[i * 4 + 1] = v;
      px[i * 4 + 2] = v;
      px[i * 4 + 3] = 255;
    }
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, n, n, ui.PixelFormat.rgba8888, c.complete);
    _grain = await c.future;
  }
}

/// Phông chữ đóng gói sẵn trong app (assets/fonts, giấy phép OFL), không cần mạng.
TextStyle _font(String family, {required double fontSize, int weight = 400, Color? color, double? letterSpacing, List<Shadow>? shadows, FontStyle? fontStyle}) => TextStyle(
      fontFamily: family,
      fontSize: fontSize,
      fontWeight: FontWeight.values[((weight ~/ 100) - 1).clamp(0, 8)],
      fontVariations: [ui.FontVariation('wght', weight.toDouble())],
      color: color,
      letterSpacing: letterSpacing,
      shadows: shadows,
      fontStyle: fontStyle,
    );

/// Vẽ một khung hình của video tại thời điểm [t]. Dùng chung cho xem trước và xuất,
/// nên video xuất ra giống hệt bản xem trước.
class VideoComposer {
  VideoComposer({
    required this.template,
    required this.layout,
    required this.transition,
    required this.timeline,
    required this.items,
    required this.title,
    required this.date,
    required this.style,
    this.showDate = true,
    this.frames,
  });

  final VideoTemplate template;
  final VideoLayout layout;
  final VideoTransition transition;
  final Timeline timeline;
  final List<MediaItem> items;
  final String title;
  final DateTime date;
  final VideoStyle style;
  final bool showDate;

  /// Khung chính xác cho từng item (khi xuất). Không có thì dùng khung xem trước.
  final Map<int, ui.Image>? frames;

  double get transDur => switch (transition) {
        VideoTransition.cut || VideoTransition.flash => 0,
        VideoTransition.whip => math.min(.28, timeline.grid.interval * .6),
        _ => math.min(.5, timeline.grid.interval * .8),
      };

  /// Các item cần khung (và thời điểm trong clip) tại [t], để bên xuất nạp khung chính xác trước.
  Map<int, double> needed(double t) {
    final out = <int, double>{};
    final s = timeline.shotAt(t);
    if (s == null) return out;
    void take(Shot sh) {
      for (var k = 0; k < sh.items.length; k++) {
        final m = items[sh.items[k]];
        if (!m.isVideo) continue;
        out[sh.items[k]] = m.clipTime(t - sh.start - sh.appear[k]);
      }
    }

    take(s);
    if (s.index > 0 && t - s.start < transDur) take(timeline.shots[s.index - 1]);
    return out;
  }

  ui.Image? _imageFor(int i, double local) => frames?[i] ?? items[i].previewFrame(local);

  Offset _focus(int i, Offset kb) => Offset((items[i].focusX + kb.dx).clamp(-1.0, 1.0), (items[i].focusY + kb.dy).clamp(-1.0, 1.0));

  /// Thời điểm làm ảnh đại diện: trong cảnh đầu, sau khi hình và chữ đã hiện.
  double get posterTime => timeline.shots.isEmpty ? 0 : math.min(1.2, timeline.shots.first.end * .9);

  void paint(Canvas c, Size size, double t) {
    final w = size.width, h = size.height, u = math.min(w, h) / 1080;
    c.drawRect(Offset.zero & size, Paint()..color = style.background);
    if (layout == VideoLayout.polaroid) _paper(c, size);

    final content = _contentRect(size);
    final s = timeline.shotAt(t);
    if (s != null) {
      final td = transDur;
      final inTrans = s.index > 0 && td > 0 && t - s.start < td;
      if (inTrans) {
        final e = _ease((t - s.start) / td);
        final prev = timeline.shots[s.index - 1];
        _transition(c, size, content, prev, s, t, e);
      } else {
        _shotWithBeat(c, size, content, s, t);
      }
      // Chớp sáng khi chuyển cảnh kiểu "Chớp sáng".
      if (transition == VideoTransition.flash && s.index > 0) {
        final p = (t - s.start) / .32;
        if (p < 1) c.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: .85 * (1 - p) * (1 - p)));
      }
      // Chớp theo phách mạnh.
      if (style.flash) {
        final bi = _beatIndex(t);
        if (bi >= 0 && timeline.grid.isDownbeat(bi)) {
          final p = (t - timeline.grid.at(bi)) / .16;
          if (p < 1) c.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: .4 * (1 - p)));
        }
      }
    }

    _overlay(c, size, content, t, u);

    // Mờ dần cuối video.
    final d = timeline.duration;
    if (d > 0 && t > d - .6) {
      final p = ((t - (d - .6)) / .6).clamp(0.0, 1.0);
      final end = style.background.computeLuminance() > .5 ? style.background : const Color(0xFF000000);
      c.drawRect(Offset.zero & size, Paint()..color = end.withValues(alpha: p));
    }
    // Hiện dần đầu video (kiểu cắt gắt thì vào hình ngay).
    if (t < .25 && transition != VideoTransition.cut) c.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF000000).withValues(alpha: 1 - t / .25));
  }

  int _beatIndex(double t) {
    final g = timeline.grid;
    var lo = 0, hi = g.beats.length - 1;
    if (hi < 0 || t < g.beats[0]) return -1;
    if (t >= g.beats[hi]) return hi + ((t - g.beats[hi]) / g.interval).floor();
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (g.beats[mid] <= t) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  Rect _contentRect(Size size) {
    final w = size.width, h = size.height, u = math.min(w, h) / 1080;
    switch (template.overlay) {
      case VideoOverlay.film:
        if (layout == VideoLayout.strip || !style.showFrame) return Offset.zero & size;
        final bar = (w > h ? h * .1 : h * .085);
        return Rect.fromLTRB(0, bar, w, h - bar);
      case VideoOverlay.soft:
        if (!style.showFrame) return Rect.fromLTRB(0, 0, w, h - 54 * u * 2.6);
        final m = 54 * u;
        return Rect.fromLTRB(m, m, w - m, h - m * 2.6);
      case VideoOverlay.grid:
        return Rect.fromLTRB(28 * u, h * (w > h ? .2 : .15), w - 28 * u, h - 28 * u);
      default:
        return Offset.zero & size;
    }
  }

  void _shotWithBeat(Canvas c, Size size, Rect content, Shot s, double t) {
    if (style.punch) {
      final bi = _beatIndex(t);
      if (bi >= 0) {
        final k = 1 + .06 * math.exp(-(t - timeline.grid.at(bi)) / .09);
        c.save();
        c.translate(content.center.dx, content.center.dy);
        c.scale(k);
        c.translate(-content.center.dx, -content.center.dy);
        _shot(c, size, content, s, t);
        c.restore();
        return;
      }
    }
    _shot(c, size, content, s, t);
  }

  void _transition(Canvas c, Size size, Rect content, Shot prev, Shot cur, double t, double e) {
    final w = size.width;
    switch (transition) {
      case VideoTransition.fade:
        _shot(c, size, content, prev, t);
        c.saveLayer(Offset.zero & size, Paint()..color = Color.fromRGBO(0, 0, 0, e));
        _shot(c, size, content, cur, t);
        c.restore();
      case VideoTransition.zoom:
        c.save();
        _scaleAbout(c, content.center, 1 + .18 * e);
        _shot(c, size, content, prev, t);
        c.restore();
        c.saveLayer(Offset.zero & size, Paint()..color = Color.fromRGBO(0, 0, 0, _out(e * 1.4)));
        _scaleAbout(c, content.center, 1.25 - .25 * e);
        _shot(c, size, content, cur, t);
        c.restore();
      case VideoTransition.slide || VideoTransition.whip:
        final blur = transition == VideoTransition.whip ? 40 * math.sin(math.pi * e) : 0.0;
        void layer(Shot sh, double dx) {
          if (blur > .5) {
            c.saveLayer(Offset.zero & size, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: 0, tileMode: TileMode.decal));
          } else {
            c.save();
          }
          c.clipRect(content);
          c.translate(dx, 0);
          _shot(c, size, content, sh, t);
          c.restore();
        }

        layer(prev, -w * e);
        layer(cur, w * (1 - e));
      default:
        _shot(c, size, content, cur, t);
    }
  }

  void _scaleAbout(Canvas c, Offset o, double k) {
    c.translate(o.dx, o.dy);
    c.scale(k);
    c.translate(-o.dx, -o.dy);
  }

  /// Vẽ ảnh phủ kín [dst], có phóng / lia chậm (Ken Burns).
  void _cover(Canvas c, ui.Image im, Rect dst, {double zoom = 1, Offset pan = Offset.zero, double radius = 0}) {
    final iw = im.width.toDouble(), ih = im.height.toDouble();
    final k = math.max(dst.width / iw, dst.height / ih) * zoom;
    final sw = dst.width / k, sh = dst.height / k;
    final cx = iw / 2 + pan.dx * (iw - sw) / 2, cy = ih / 2 + pan.dy * (ih - sh) / 2;
    final src = Rect.fromCenter(center: Offset(cx.clamp(sw / 2, iw - sw / 2), cy.clamp(sh / 2, ih - sh / 2)), width: sw, height: sh);
    final p = Paint()..filterQuality = FilterQuality.medium;
    if (radius > 0) {
      c.save();
      c.clipRRect(RRect.fromRectAndRadius(dst, Radius.circular(radius)));
      c.drawImageRect(im, src, dst, p);
      c.restore();
    } else {
      c.save();
      c.clipRect(dst);
      c.drawImageRect(im, src, dst, p);
      c.restore();
    }
  }

  (double, Offset) _kenBurns(int index, double progress) {
    final kb = style.kenBurns;
    if (kb <= 0) return (1.0, Offset.zero);
    final p = progress.clamp(0.0, 1.0);
    final zin = index.isEven;
    final z = zin ? 1 + .14 * kb * p : 1 + .14 * kb * (1 - p);
    const dirs = [Offset(-1, 0), Offset(1, -.5), Offset(0, 1), Offset(.6, .6)];
    final d = dirs[index % dirs.length];
    return (z, Offset(d.dx * (p - .5) * kb, d.dy * (p - .5) * kb));
  }

  void _shot(Canvas c, Size size, Rect content, Shot s, double t) {
    final local = t - s.start;
    final u = math.min(size.width, size.height) / 1080;
    switch (layout) {
      case VideoLayout.single:
        final im = _imageFor(s.items[0], local);
        if (im == null) return;
        final (z, pan) = _kenBurns(s.index, local / math.max(.01, s.length));
        _cover(c, im, content, zoom: z, pan: _focus(s.items[0], pan));
        _caption(c, items[s.items[0]].caption, Offset(content.center.dx, content.top + content.height * .87), content.width * .86, u);
      case VideoLayout.split:
        final gap = 10 * u;
        final portrait = content.height >= content.width;
        for (var k = 0; k < s.items.length; k++) {
          final a = local - s.appear[k];
          if (a < 0) continue;
          final r = portrait
              ? Rect.fromLTWH(content.left, content.top + k * (content.height + gap) / 2, content.width, (content.height - gap) / 2)
              : Rect.fromLTWH(content.left + k * (content.width + gap) / 2, content.top, (content.width - gap) / 2, content.height);
          final im = _imageFor(s.items[k], a);
          if (im == null) continue;
          final e = _out(a / .4);
          c.save();
          c.clipRect(r);
          c.translate((1 - e) * (k.isEven ? -r.width : r.width), 0);
          final (z, pan) = _kenBurns(s.index * 2 + k, local / math.max(.01, s.length));
          _cover(c, im, r, zoom: z, pan: _focus(s.items[k], pan));
          _caption(c, items[s.items[k]].caption, Offset(r.center.dx, r.bottom - 60 * u), r.width * .86, u * .85);
          c.restore();
        }
      case VideoLayout.grid:
        final gap = 12 * u;
        final cw = (content.width - gap) / 2, ch = (content.height - gap) / 2;
        for (var k = 0; k < s.items.length; k++) {
          final a = local - s.appear[k];
          if (a < 0) continue;
          final r = Rect.fromLTWH(content.left + (k % 2) * (cw + gap), content.top + (k ~/ 2) * (ch + gap), cw, ch);
          final im = _imageFor(s.items[k], a);
          if (im == null) continue;
          final e = _out(a / .3);
          c.saveLayer(r.inflate(20 * u), Paint()..color = Color.fromRGBO(0, 0, 0, e));
          _scaleAbout(c, r.center, .86 + .14 * e);
          final (z, pan) = _kenBurns(s.index * 4 + k, local / math.max(.01, s.length));
          _cover(c, im, r, zoom: z, pan: _focus(s.items[k], pan), radius: 14 * u);
          _caption(c, items[s.items[k]].caption, Offset(r.center.dx, r.bottom - 36 * u), r.width * .9, u * .6);
          c.restore();
        }
      case VideoLayout.polaroid:
        for (var k = 0; k < s.items.length; k++) {
          final a = local - s.appear[k];
          if (a < 0) continue;
          final cap = items[s.items[k]].caption;
          _polaroid(c, size, s.items[k], s.index * 5 + k, a, cap.isNotEmpty ? cap : (k == 0 && style.showTitle ? title : (showDate ? vnDate(date, weekday: false) : '')), u);
        }
      case VideoLayout.strip:
        _strip(c, size, s, local, u);
    }
  }

  void _polaroid(Canvas c, Size size, int item, int seed, double a, String caption, double u) {
    final im = _imageFor(item, a);
    if (im == null) return;
    final r = math.Random(seed * 7919 + 13);
    final w = size.width, h = size.height;
    final cardW = (w > h ? h * .62 : w * .74);
    final pad = cardW * .055;
    final photo = cardW - pad * 2;
    final cardH = pad + photo + cardW * .2;
    final cx = w / 2 + (r.nextDouble() - .5) * w * (w > h ? .35 : .18);
    final cy = h * .5 + (r.nextDouble() - .5) * h * .14;
    final rot = (r.nextDouble() - .5) * .26;
    final e = _out(a / .38);
    c.save();
    c.translate(cx, cy - (1 - e) * 40 * u);
    c.rotate(rot * (0.6 + .4 * e));
    c.scale(1.28 - .28 * e);
    final card = Rect.fromCenter(center: Offset.zero, width: cardW, height: cardH);
    final alpha = e;
    c.drawRRect(RRect.fromRectAndRadius(card.shift(Offset(0, 14 * u)), Radius.circular(6 * u)),
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, .22 * alpha)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 22 * u));
    c.drawRRect(RRect.fromRectAndRadius(card, Radius.circular(4 * u)), Paint()..color = Color.fromRGBO(255, 255, 255, alpha));
    final pr = Rect.fromLTWH(card.left + pad, card.top + pad, photo, photo);
    c.saveLayer(pr, Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
    _cover(c, im, pr, pan: _focus(item, Offset.zero));
    c.restore();
    _text(c, caption, _font('WhaleHand', fontSize: 58 * u, weight: 700, color: style.ink.withValues(alpha: alpha)), Offset(0, pr.bottom + (card.bottom - pr.bottom) / 2), maxWidth: photo);
    c.restore();
  }

  void _strip(Canvas c, Size size, Shot s, double local, double u) {
    final w = size.width, h = size.height;
    final stripW = (w > h ? h * .78 : w * .8);
    final frameH = stripW * .78;
    final gap = 26 * u;
    final pitch = frameH + gap;
    // Mỗi cụm phách: trôi sang ảnh kế rồi dừng (cảm giác "tách" theo nhịp).
    var pos = 0.0;
    for (var k = 1; k < s.items.length; k++) {
      if (local < s.appear[k]) break;
      final seg = math.max(.01, s.appear[k] - s.appear[k - 1]);
      pos = (k - 1) + _ease((local - s.appear[k]) / math.min(.45, seg * .5));
    }
    final left = w / 2 - stripW / 2;
    final bandL = left - 70 * u, bandR = left + stripW + 70 * u;
    c.drawRect(Rect.fromLTRB(bandL, 0, bandR, h), Paint()..color = const Color(0xFF0B0A09));
    // Lỗ răng cưa.
    final holeW = 30 * u, holeH = 44 * u, holeGap = 80 * u;
    final off = (pos * pitch) % holeGap;
    for (var y = -holeGap - off; y < h + holeGap; y += holeGap) {
      for (final x in [bandL + 20 * u, bandR - 20 * u - holeW]) {
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, holeW, holeH), Radius.circular(6 * u)), Paint()..color = const Color(0xFFE9E1D2));
      }
    }
    final centerY = h / 2;
    for (var k = 0; k < s.items.length; k++) {
      final y = centerY + (k - pos) * pitch;
      if (y < -frameH || y > h + frameH) continue;
      final im = _imageFor(s.items[k], math.max(0, local - s.appear[k]));
      if (im == null) continue;
      final r = Rect.fromCenter(center: Offset(w / 2, y), width: stripW, height: frameH);
      _cover(c, im, r, pan: _focus(s.items[k], Offset.zero));
      final dim = ((y - centerY).abs() / pitch).clamp(0.0, 1.0) * .45;
      if (dim > 0) c.drawRect(r, Paint()..color = Color.fromRGBO(0, 0, 0, dim));
    }
  }

  void _paper(Canvas c, Size size) {
    final g = _grain;
    if (g == null) return;
    c.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ImageShader(g, TileMode.repeated, TileMode.repeated, Matrix4.identity().storage)
          ..blendMode = BlendMode.multiply
          ..color = const Color(0x14000000));
  }

  void _overlay(Canvas c, Size size, Rect content, double t, double u) {
    final tpl = template;
    final w = size.width, h = size.height;
    final dateStr = vnDate(date);
    final titleIn = _out(t / .6) * (1 - _ease((t - 2.6) / .5));
    switch (tpl.overlay) {
      case VideoOverlay.vlog:
        final shadow = [Shadow(color: const Color(0x99000000), blurRadius: 10 * u)];
        if (style.showRec) {
          // REC nhấp nháy theo giây.
          final on = (t % 1.0) < .6;
          if (on) c.drawCircle(Offset(54 * u, 72 * u), 11 * u, Paint()..color = const Color(0xFFFF3B30));
          _text(c, 'REC', _font('WhaleMono', fontSize: 30 * u, weight: 500, color: const Color(0xFFFFFFFF), shadows: shadow), Offset(78 * u, 72 * u), align: TextAlign.left);
          final secs = t.floor();
          final tc = '00:${(secs ~/ 60).toString().padLeft(2, '0')}:${(secs % 60).toString().padLeft(2, '0')}';
          _text(c, tc, _font('WhaleMono', fontSize: 30 * u, weight: 500, color: const Color(0xFFFFFFFF), shadows: shadow), Offset(w - 40 * u, 72 * u), align: TextAlign.right);
        }
        if (showDate) {
          _text(c, dateStr, _font('WhaleSans', fontSize: 30 * u, weight: 600, letterSpacing: 2 * u, color: const Color(0xFFFFFFFF), shadows: shadow), Offset(40 * u, h - 70 * u), align: TextAlign.left);
        }
        if (titleIn > 0) {
          _title(c, size, _titleStyle('WhaleSans', 92 * u, 800, const Color(0xFFFFFFFF), alpha: titleIn, shadows: shadow), Offset(w / 2, h * .78 + (1 - titleIn) * 30 * u), maxWidth: w * .86);
        }
      case VideoOverlay.film:
        if (layout != VideoLayout.strip && style.showFrame) {
          final black = Paint()..color = const Color(0xFF0B0A09);
          c.drawRect(Rect.fromLTRB(0, 0, w, content.top), black);
          c.drawRect(Rect.fromLTRB(0, content.bottom, w, h), black);
          final holeW = 34 * u, holeH = 24 * u, step = 72 * u;
          for (var x = 18 * u; x < w; x += step) {
            for (final y in [content.top / 2, content.bottom + (h - content.bottom) / 2]) {
              c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x + holeW / 2, y), width: holeW, height: holeH), Radius.circular(5 * u)), Paint()..color = const Color(0xFFE9E1D2));
            }
          }
        }
        if (style.grain > 0) _grainLayer(c, size, t, style.grain);
        if (titleIn > 0) _title(c, size, _titleStyle('WhaleSerif', 64 * u, 500, const Color(0xFFFFFFFF), alpha: titleIn, fontStyle: FontStyle.italic, shadows: [Shadow(color: const Color(0x99000000), blurRadius: 12 * u)]), Offset(w / 2, h * .5));
        if (showDate && style.showStamp) {
          final d = "'${(date.year % 100).toString().padLeft(2, '0')} ${date.month.toString().padLeft(2, '0')} ${date.day.toString().padLeft(2, '0')}";
          final glow = [Shadow(color: const Color(0xCCFF7A1A), blurRadius: 14 * u)];
          final at = layout == VideoLayout.strip ? Offset(w - 60 * u, h - 90 * u) : Offset(content.right - 40 * u, content.bottom - 52 * u);
          _text(c, d, _font('WhaleMono', fontSize: 44 * u, weight: 500, color: const Color(0xFFFFA040), shadows: glow), at, align: TextAlign.right);
        }
      case VideoOverlay.polaroid:
        _title(c, size, _titleStyle('WhaleHand', 96 * u, 700, style.ink, alpha: .9), Offset(w / 2, h * .1));
        if (showDate) {
          _text(c, dateStr, _font('WhaleSans', fontSize: 26 * u, weight: 600, letterSpacing: 3 * u, color: style.ink.withValues(alpha: .55)), Offset(w / 2, h * .92));
        }
      case VideoOverlay.soft:
        final below = content.bottom + (h - content.bottom) / 2;
        _title(c, size, _titleStyle('WhaleSerif', 46 * u, 500, style.ink, fontStyle: FontStyle.italic), Offset(w / 2, below - (showDate ? 18 * u : 0)));
        if (showDate) _text(c, dateStr, _font('WhaleSans', fontSize: 22 * u, weight: 600, letterSpacing: 4 * u, color: style.ink.withValues(alpha: .5)), Offset(w / 2, below + 34 * u));
      case VideoOverlay.grid:
        final top = content.top;
        _title(c, size, _titleStyle('WhaleSans', 64 * u, 800, style.ink), Offset(w / 2, top * .46));
        if (showDate) _text(c, dateStr, _font('WhaleSans', fontSize: 24 * u, weight: 600, letterSpacing: 3 * u, color: style.ink.withValues(alpha: .5)), Offset(w / 2, top * .78));
      case VideoOverlay.beat:
        // Tiêu đề lớn đập theo 4 phách đầu, sau đó thu nhỏ xuống góc.
        final g = timeline.grid;
        if (t < g.at(4)) {
          final bi = math.max(0, _beatIndex(t));
          final k = 1 + .25 * math.exp(-(t - g.at(bi)) / .08);
          final (at, _) = _titleAt(Offset(w / 2, h / 2), TextAlign.center, size);
          c.save();
          _scaleAbout(c, at, k);
          _title(c, size, _titleStyle('WhaleCond', 210 * u, 600, const Color(0xFFFFFFFF), letterSpacing: 6 * u, shadows: [Shadow(color: const Color(0x88000000), blurRadius: 30 * u)]), Offset(w / 2, h / 2), maxWidth: w * .95);
          c.restore();
        } else {
          _title(c, size, _titleStyle('WhaleCond', 44 * u, 600, const Color(0xFFFFFFFF), letterSpacing: 4 * u, shadows: [Shadow(color: const Color(0x88000000), blurRadius: 12 * u)]), Offset(40 * u, h - 110 * u), align: TextAlign.left);
        }
        if (showDate) _text(c, vnDate(date, weekday: false), _font('WhaleMono', fontSize: 26 * u, color: const Color(0xDDFFFFFF)), Offset(40 * u, h - 62 * u), align: TextAlign.left);
      case VideoOverlay.none:
        break;
    }
  }

  /// Chú thích riêng của một ảnh / clip (chữ trắng có bóng, theo phông người dùng chọn).
  void _caption(Canvas c, String text, Offset at, double maxWidth, double u) {
    if (text.trim().isEmpty) return;
    final f = style.font == null ? videoFonts.first : videoFonts[style.font!];
    _text(
        c,
        text,
        _font(f.family, fontSize: 46 * u * style.titleScale.clamp(.6, 1.6), weight: f.weight == 800 ? 700 : f.weight, fontStyle: f.italic ? FontStyle.italic : null, color: style.titleColor ?? const Color(0xFFFFFFFF), shadows: [
          Shadow(color: const Color(0xAA000000), blurRadius: 12 * u),
        ]),
        at,
        maxWidth: maxWidth);
  }

  /// Kiểu chữ tiêu đề: mặc định của mẫu, đè bằng phông / màu / cỡ người dùng chọn.
  TextStyle _titleStyle(String family, double size, int weight, Color color, {double alpha = 1, List<Shadow>? shadows, double? letterSpacing, FontStyle? fontStyle}) {
    final f = style.font == null ? null : videoFonts[style.font!];
    final col = (style.titleColor ?? color);
    return _font(
      f?.family ?? family,
      fontSize: size * style.titleScale,
      weight: f?.weight ?? weight,
      color: col.withValues(alpha: col.a * alpha),
      shadows: shadows,
      letterSpacing: f == null ? letterSpacing : null,
      fontStyle: f == null ? fontStyle : (f.italic ? FontStyle.italic : null),
    );
  }

  /// Vị trí tiêu đề: mặc định của mẫu, hoặc trên / giữa / dưới.
  (Offset, TextAlign) _titleAt(Offset def, TextAlign align, Size size) => switch (style.titlePos) {
        TitlePos.auto => (def, align),
        TitlePos.top => (Offset(size.width / 2, size.height * .15), TextAlign.center),
        TitlePos.center => (Offset(size.width / 2, size.height * .5), TextAlign.center),
        TitlePos.bottom => (Offset(size.width / 2, size.height * .8), TextAlign.center),
      };

  void _title(Canvas c, Size size, TextStyle ts, Offset def, {TextAlign align = TextAlign.center, double? maxWidth}) {
    if (!style.showTitle || title.trim().isEmpty) return;
    final (at, al) = _titleAt(def, align, size);
    _text(c, title, ts, at, align: al, maxWidth: maxWidth ?? size.width * .9);
  }

  void _grainLayer(Canvas c, Size size, double t, double amount) {
    final g = _grain;
    if (g == null) return;
    final f = (t * 12).floor();
    final r = math.Random(f);
    final m = Matrix4.identity()..translateByDouble(r.nextDouble() * 256, r.nextDouble() * 256, 0, 1);
    final k = math.min(size.width, size.height) / 1080 * 1.6;
    m.scaleByDouble(k, k, 1, 1);
    c.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ImageShader(g, TileMode.repeated, TileMode.repeated, m.storage)
          ..blendMode = BlendMode.overlay
          ..color = Color.fromRGBO(0, 0, 0, .35 * amount));
  }

  /// Vẽ chữ có tâm (hoặc mép trái/phải với [align]) tại [at].
  void _text(Canvas c, String s, TextStyle style, Offset at, {TextAlign align = TextAlign.center, double? maxWidth}) {
    final tp = TextPainter(text: TextSpan(text: s, style: style), textAlign: align, textDirection: TextDirection.ltr, maxLines: 2, ellipsis: '…');
    tp.layout(maxWidth: maxWidth ?? double.infinity);
    final dx = switch (align) {
      TextAlign.left => at.dx,
      TextAlign.right => at.dx - tp.width,
      _ => at.dx - tp.width / 2,
    };
    tp.paint(c, Offset(dx, at.dy - tp.height / 2));
    tp.dispose();
  }
}
