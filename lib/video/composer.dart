import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart' show Matrix4;

import 'beauty.dart' show frameTimeOf;
import 'effects.dart';
import 'media.dart';
import 'music.dart';
import 'notes.dart';
import 'scenes.dart';
import 'templates.dart';
import 'transitions.dart';

part 'collage.dart';

/// Một cảnh trên dòng thời gian: các ảnh/clip hiện trong cảnh và lúc mỗi cái xuất hiện.
class Shot {
  Shot(this.index, this.start, this.end, this.items, this.appear, {this.layout = SceneLayout.full});
  final SceneLayout layout;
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
Timeline buildTimeline(List<MediaItem> items, int beatsPerShot, BeatGrid grid, {bool stagger = true}) {
  final shots = <Shot>[];
  final step = grid.interval;
  var bps = math.max(1, beatsPerShot), t = 0.0;
  // Nhạc nhịp ba: một ô nhịp là ba phách.
  if (grid.barLength == 3 && bps > 1) bps = bps > 4 ? 6 : 3;
  for (final idx in scenesOf(items)) {
    final lead = items[idx.first], n = idx.length;
    if (n == 1) {
      final end = t + _shotSeconds(lead, t, bps, grid);
      shots.add(Shot(shots.length, t, end, idx, const [0], layout: lead.layout));
      t = end;
      continue;
    }
    // Cảnh nhiều ảnh: mỗi ảnh vào một phách, rồi giữ thêm chút cho kịp xem.
    final each = lead.layout.quick ? math.max(1, bps ~/ 2) : bps;
    final beats = lead.beats ?? (lead.layout == SceneLayout.before ? bps * 4 : (n == 2 ? math.max(2, bps * 2) : n * each + 2));
    var len = lead.length ?? math.max(minShotSeconds, grid.after(t, beats, bar: lead.beats == null) - t);
    if (len < step * .5 && lead.length == null) len += step;
    final each2 = math.min(each * step, len / (n + .5));
    final appear = [
      for (var k = 0; k < n; k++)
        if (k == 0 || !stagger && !lead.layout.steps) 0.0 else lead.length != null ? k * each2 : (grid.after(t, k * each) - t).clamp(0.0, len * .85).toDouble(),
    ];
    shots.add(Shot(shots.length, t, t + len, idx, appear, layout: lead.layout));
    t += len;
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
  if (m.beats == null && most.isFinite) n = (most / step).floor().clamp(bps, 4 * bps) ~/ bps * bps;
  var len = grid.after(t, n, bar: m.beats == null) - t;
  if (len < step * .5) len += step;
  // Clip ngắn hơn: lùi về phách trước, không được nữa thì chạy hết clip.
  while (len > most + 1e-6) {
    final back = grid.nearest(t + len - step) - t;
    if (back < math.max(minShotSeconds, step * .5) || back >= len) return most;
    len = back;
  }
  return math.max(minShotSeconds, len);
}

/// Kiểu và độ dài chuyển cảnh vào cảnh [s]. Không dài quá phần giữa của hai cảnh kề nó.
(VideoTransition, double) enterOf(Timeline tl, List<MediaItem> items, VideoTransition common, Shot s) {
  if (s.index == 0) return (VideoTransition.cut, 0);
  final m = items[s.items.first], kind = m.enter ?? common;
  if (kind == VideoTransition.cut) return (kind, 0);
  final room = math.min(s.length, tl.shots[s.index - 1].length) * .8;
  return (kind, math.min(m.enterSeconds ?? math.min(kind.seconds, tl.grid.interval * 1.6), room));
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
  await Future.wait([TransitionPainter.load(), EffectPainter.load()]);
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

/// Chỗ một ảnh, clip vừa được vẽ: [place] đổi tọa độ trong hình (0..1) ra tọa độ trên khung vẽ.
typedef DrawnSpot = ({MediaItem item, double time, Rect box, Offset Function(double u, double v) place});

/// Vẽ một khung hình của video tại thời điểm [t]. Dùng chung cho xem trước và xuất,
/// nên video xuất ra giống hệt bản xem trước.
class VideoComposer {
  VideoComposer({
    required this.template,
    required this.transition,
    required this.timeline,
    required this.items,
    required this.title,
    required this.date,
    required this.style,
    this.showDate = true,
    this.notes = const [],
    this.frames,
    this.pixelRatio = 1,
    this.focus,
    this.spots,
  });

  final VideoTemplate template;
  /// Chuyển cảnh chung, cho những chỗ người dùng chưa chọn riêng.
  final VideoTransition transition;
  final Timeline timeline;
  final List<MediaItem> items;
  final String title;
  final DateTime date;
  final VideoStyle style;
  final bool showDate;

  /// Khung chính xác cho từng item (khi xuất). Không có thì dùng khung xem trước.
  final Map<int, ui.Image>? frames;
  final List<TextNote> notes;

  /// Dòng chữ đang sửa lúc dừng hình: hiện đủ ngay, không chờ chuyển động.
  final TextNote? focus;

  /// Số điểm ảnh thật cho mỗi đơn vị của khung vẽ, để hình qua hiệu ứng vẫn nét.
  final double pixelRatio;

  /// Có thì mỗi lần vẽ ghi lại chỗ từng ảnh, clip vào đây.
  final List<DrawnSpot>? spots;

  /// Chuyển cảnh từ cảnh trước vào cảnh [s]: kiểu và độ dài (giây), cân đều hai bên chỗ cắt.
  (VideoTransition, double) into(Shot s) => enterOf(timeline, items, transition, s);

  /// Hai cảnh đang chuyển ở giây [t] và đã chuyển được bao nhiêu (0..1). Null = đang ở hẳn trong một cảnh.
  (Shot, Shot, VideoTransition, double)? _crossing(double t, Shot s) {
    for (final cur in [s, if (s.index + 1 < timeline.shots.length) timeline.shots[s.index + 1]]) {
      final (kind, d) = into(cur);
      if (d <= 0) continue;
      final p = (t - cur.start) / d + .5;
      if (p > 0 && p < 1) return (timeline.shots[cur.index - 1], cur, kind, p);
    }
    return null;
  }

  static const _slack = .6;

  /// Các item cần khung (và thời điểm trong clip) tại [t], để bên xuất nạp khung chính xác trước.
  Map<int, double> needed(double t) {
    final out = <int, double>{};
    final s = timeline.shotAt(t);
    if (s == null) return out;
    void take(Shot sh) {
      for (var k = 0; k < sh.items.length; k++) {
        final m = items[sh.items[k]];
        if (m.isVideo) out[sh.items[k]] = m.clipTime(t - sh.start - sh.appear[k], slack: _slack);
      }
    }

    final x = _crossing(t, s);
    if (x == null) {
      take(s);
    } else {
      take(x.$1);
      take(x.$2);
    }
    return out;
  }

  ui.Image? _imageFor(int i, double local) => frames?[i] ?? items[i].previewFrame(local, slack: _slack);

  /// Hình nhỏ của cảnh [s] ở giây [t] (chưa hiệu ứng, chưa chữ), cho các thẻ chọn.
  ui.Image still(Shot s, double t, Size size) => _picture(Offset.zero & size, (c) {
        _ground(c, size, Offset.zero & size, s, t);
        _shot(c, size, Offset.zero & size, s, t);
      });

  Offset _focus(int i, Offset kb) => Offset((items[i].focusX + kb.dx).clamp(-1.0, 1.0), (items[i].focusY + kb.dy).clamp(-1.0, 1.0));

  /// Thời điểm làm ảnh đại diện: trong cảnh đầu, sau khi hình và chữ đã hiện.
  double get posterTime => timeline.shots.isEmpty ? 0 : math.min(1.2, timeline.shots.first.end * .9);

  void paint(Canvas c, Size size, double t) {
    final w = size.width, h = size.height, u = math.min(w, h) / 1080;
    c.drawRect(Offset.zero & size, Paint()..color = style.background);
    final s = timeline.shotAt(t);
    final content = _contentRect(size, s?.layout);
    if (s != null) {
      final x = _crossing(t, s);
      if (x == null) {
        _ground(c, size, content, s, t);
        _shotWithBeat(c, size, content, s, t);
      } else {
        final (prev, cur, kind, p) = x;
        final from = _contentRect(size, prev.layout), to = _contentRect(size, cur.layout);
        final area = from == to ? from : Offset.zero & size;
        final a = _picture(area, (k) {
          _ground(k, size, from, prev, t);
          _shotWithBeat(k, size, from, prev, t);
        });
        final b = _picture(area, (k) {
          _ground(k, size, to, cur, t);
          _shotWithBeat(k, size, to, cur, t);
        });
        TransitionPainter.paint(c, area, a, b, kind, p, seed: (cur.index * .618) % 1);
        a.dispose();
        b.dispose();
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

    _overlay(c, size, content, t, u, s?.layout ?? SceneLayout.full);
    final beat = pulseAt(t);
    for (final n in notes) {
      paintNote(c, size, n, t, beat: beat, settled: n == focus);
    }

    // Mờ dần cuối video.
    final d = timeline.duration;
    if (d > 0 && t > d - .6 && transition != VideoTransition.cut) {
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

  /// 1 ngay lúc vào phách rồi tắt nhanh về 0: cho hình và chữ nhún theo nhạc.
  double pulseAt(double t) {
    final i = _beatIndex(t);
    return i < 0 ? 0 : math.exp(-(t - timeline.grid.at(i)) / .13);
  }

  /// Đang vẽ vào một hình trung gian: cách đổi tọa độ của nó ra khung vẽ chính.
  Offset Function(Offset o)? _up;

  /// Vẽ [f] ra ảnh phủ đúng vùng [area], để đưa qua chuyển cảnh, hiệu ứng.
  ui.Image _picture(Rect area, void Function(Canvas c) f) {
    final k = math.min(pixelRatio, 1080 / math.min(area.width, area.height));
    final w = math.max(1, (area.width * k).round()), h = math.max(1, (area.height * k).round());
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.scale(w / area.width, h / area.height);
    c.translate(-area.left, -area.top);
    c.clipRect(area);
    c.drawRect(area, Paint()..color = style.background);
    final up = _up;
    _up = (o) {
      final q = Offset(o.dx * area.width / w + area.left, o.dy * area.height / h + area.top);
      return up == null ? q : up(q);
    };
    f(c);
    _up = up;
    final pic = rec.endRecording();
    final im = pic.toImageSync(w, h);
    pic.dispose();
    return im;
  }

  Rect _contentRect(Size size, SceneLayout? layout) {
    final w = size.width, h = size.height, u = math.min(w, h) / 1080;
    switch (template.overlay) {
      case VideoOverlay.film:
        if (layout == SceneLayout.strip || !style.showFrame) return Offset.zero & size;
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
        _scene(c, size, content, s, t);
        c.restore();
        return;
      }
    }
    _scene(c, size, content, s, t);
  }

  /// Một cảnh cùng hiệu ứng và chuyển động của nó.
  void _scene(Canvas c, Size size, Rect content, Shot s, double t) {
    final lead = items[s.items.first], local = math.max(0.0, t - s.start), beat = pulseAt(t);
    void draw(Canvas k) {
      // Đã có chuyển cảnh dẫn vào thì thôi chuyển động lúc vào, hai thứ chồng nhau sẽ hở hình.
      final m = lead.motion.loop || into(s).$2 <= 0 ? lead.motion : ClipMotion.none;
      if (m == ClipMotion.none) return _shot(k, size, content, s, t);
      k.save();
      k.clipRect(content);
      final show = applyMotion(k, content, m, local, s.length, beat);
      if (show < 1) k.saveLayer(content, Paint()..color = Color.fromRGBO(0, 0, 0, show));
      _shot(k, size, content, s, t);
      if (show < 1) k.restore();
      k.restore();
    }

    if (lead.effect == ClipEffect.none || !EffectPainter.ready) return draw(c);
    final im = _picture(content, (k) {
      _ground(k, size, content, s, t);
      draw(k);
    });
    EffectPainter.paint(c, content, im, lead.effect, local, beat, lead.effectAmount);
    im.dispose();
  }

  void _scaleAbout(Canvas c, Offset o, double k) {
    c.translate(o.dx, o.dy);
    c.scale(k);
    c.translate(-o.dx, -o.dy);
  }

  /// Vẽ ảnh phủ kín [dst], có phóng / lia chậm (Ken Burns).
  void _cover(Canvas c, ui.Image im, Rect dst, {double zoom = 1, Offset pan = Offset.zero, double radius = 0, bool flip = false, Paint? paint, MediaItem? beauty}) {
    if (beauty != null) _note(c, im, dst, zoom, pan, flip, beauty);
    final iw = im.width.toDouble(), ih = im.height.toDouble();
    final k = math.max(dst.width / iw, dst.height / ih) * zoom;
    // Sai số làm tròn có thể khiến phần lấy nhỉnh hơn ảnh một chút.
    final sw = math.min(iw, dst.width / k), sh = math.min(ih, dst.height / k);
    final cx = iw / 2 + pan.dx * (iw - sw) / 2, cy = ih / 2 + pan.dy * (ih - sh) / 2;
    final src = Rect.fromCenter(center: Offset(cx.clamp(sw / 2, iw - sw / 2), cy.clamp(sh / 2, ih - sh / 2)), width: sw, height: sh);
    c.save();
    radius > 0 ? c.clipRRect(RRect.fromRectAndRadius(dst, Radius.circular(radius))) : c.clipRect(dst);
    if (flip) {
      c.translate(dst.center.dx * 2, 0);
      c.scale(-1, 1);
    }
    if (beauty == null || !_beautified(c, beauty, im, src, dst)) c.drawImageRect(im, src, dst, paint ?? (Paint()..filterQuality = FilterQuality.medium));
    c.restore();
  }

  /// Ghi lại chỗ mỗi ảnh, clip vừa được vẽ, để chạm vào khuôn mặt trên hình là chọn được người.
  void _note(Canvas c, ui.Image im, Rect dst, double zoom, Offset pan, bool flip, MediaItem m) {
    final out = spots, t = frameTimeOf(im);
    if (out == null || t == null) return;
    final iw = im.width.toDouble(), ih = im.height.toDouble(), k = math.max(dst.width / iw, dst.height / ih) * zoom;
    final sw = math.min(iw, dst.width / k), sh = math.min(ih, dst.height / k);
    final cx = (iw / 2 + pan.dx * (iw - sw) / 2).clamp(sw / 2, iw - sw / 2), cy = (ih / 2 + pan.dy * (ih - sh) / 2).clamp(sh / 2, ih - sh / 2);
    final s = c.getTransform(), up = _up;
    out.add((
      item: m,
      time: t,
      box: dst,
      place: (u, v) {
        final x = dst.center.dx + (u * iw - cx) * k * (flip ? -1 : 1), y = dst.center.dy + (v * ih - cy) * k;
        final o = Offset(s[0] * x + s[4] * y + s[12], s[1] * x + s[5] * y + s[13]);
        return up == null ? o : up(o);
      },
    ));
  }

  /// Vẽ [im] đã trang điểm, nắn dáng. False khi cảnh này không chỉnh gì.
  bool _beautified(Canvas c, MediaItem m, ui.Image im, Rect src, Rect dst) {
    if (m.beauty.isEmpty) return false;
    c.save();
    c.clipRect(dst);
    c.translate(dst.left, dst.top);
    c.scale(dst.width / src.width, dst.height / src.height);
    c.translate(-src.left, -src.top);
    final done = m.source.beauty.paint(c, im, m.beauty, FilterQuality.medium);
    c.restore();
    return done;
  }

  /// Ảnh của item [i] nhòe hẳn đi, phủ kín [r]. Làm nhòe trên hình thu nhỏ rồi phóng lên:
  /// mắt không thấy khác mà nhẹ hơn hẳn so với làm nhòe cả khung lớn.
  void _blurred(Canvas c, int i, ui.Image im, Rect r, double sigma, {double zoom = 1}) {
    final k = math.min(1.0, 180 / r.shortestSide), w = (r.width * k).ceil(), h = (r.height * k).ceil(), soft = math.max(.5, sigma * k);
    final rec = ui.PictureRecorder();
    _cover(Canvas(rec), im, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()).inflate(soft * 1.5), flip: items[i].flip, paint: Paint()
      ..filterQuality = FilterQuality.medium
      ..imageFilter = ui.ImageFilter.blur(sigmaX: soft, sigmaY: soft, tileMode: TileMode.clamp));
    final pic = rec.endRecording(), small = pic.toImageSync(w, h);
    pic.dispose();
    c.drawImageRect(small, Rect.fromCenter(center: Offset(w / 2, h / 2), width: w / math.max(1, zoom), height: h / math.max(1, zoom)), r, Paint()..filterQuality = FilterQuality.medium);
    small.dispose();
  }

  /// Ảnh của item [i] phủ kín [r], theo phần phóng, lật, điểm lấy khung người dùng đã chỉnh.
  void _item(Canvas c, int i, ui.Image im, Rect r, {double zoom = 1, Offset pan = Offset.zero, double radius = 0}) =>
      _cover(c, im, r, zoom: zoom * items[i].zoom, pan: _focus(i, pan), radius: radius, flip: items[i].flip, beauty: items[i]);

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
    if (s.layout.designed) return _collage(c, size, content, s, t);
    final local = t - s.start, first = s.items.first;
    final u = math.min(size.width, size.height) / 1080;
    // Đã có chuyển cảnh thì ô đầu tiên hiện sẵn.
    final ready = into(s).$2 > 0;
    final (z, pan) = _kenBurns(s.index, local / math.max(.01, s.length));
    double enter(int k, double seconds) => k == 0 && ready ? 1 : _out((local - s.appear[k]) / seconds);
    bool hidden(int k) => s.appear[k] > 0 && local < s.appear[k];

    switch (s.layout) {
      case SceneLayout.blur || SceneLayout.card when s.items.length == 1:
        final im = _imageFor(first, local);
        if (im == null) return;
        final card = s.layout == SceneLayout.card;
        c.save();
        c.clipRect(content);
        final pad = card ? 26 * u : 0.0, room = card ? content.deflate(content.shortestSide * .09) : content;
        final src = Size(im.width.toDouble(), im.height.toDouble());
        final fit = applyBoxFit(BoxFit.contain, src, Size(room.width - pad * 2, room.height - pad * (card ? 5 : 2))).destination;
        final photo = Rect.fromCenter(center: room.center.translate(0, card ? -pad * 1.5 : 0), width: fit.width, height: fit.height);
        if (card) {
          final paper = Rect.fromLTRB(photo.left - pad, photo.top - pad, photo.right + pad, photo.bottom + pad * 4);
          c.drawRect(paper.shift(Offset(0, 16 * u)), Paint()
            ..color = const Color(0x4D000000)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, 26 * u));
          c.drawRect(paper, Paint()..color = const Color(0xFFFCFAF6));
        }
        _item(c, first, im, photo, zoom: z, pan: pan);
        c.restore();
        _caption(c, items[first].caption, Offset(content.center.dx, card ? photo.bottom + pad * 2 : content.top + content.height * .87), content.width * .86, u, color: card ? const Color(0xFF2B2722) : null);
      case SceneLayout.polaroid:
        for (var k = 0; k < s.items.length; k++) {
          if (hidden(k)) continue;
          final cap = items[s.items[k]].caption;
          _polaroid(c, size, s.items[k], s.index * 5 + k, local - s.appear[k], enter(k, .38), cap.isNotEmpty ? cap : (k == 0 && style.showTitle && title.isNotEmpty ? title : (showDate ? vnDate(date, weekday: false) : '')), u);
        }
      case SceneLayout.strip:
        _strip(c, size, s, local, u);
      case SceneLayout.inset when s.items.length > 1:
        final im = _imageFor(first, local);
        if (im != null) _item(c, first, im, content, zoom: z, pan: pan);
        if (hidden(1)) return;
        final small = _imageFor(s.items[1], local - s.appear[1]);
        if (small == null) return;
        final w = content.shortestSide * .40, h = w * (small.height / small.width).clamp(.75, 1.5), m = 48 * u;
        final r = Rect.fromLTWH(content.right - w - m, content.top + m * 2.4, w, h), e = enter(1, .35), round = 12 * u + style.corner * 50 * u;
        c.save();
        _scaleAbout(c, r.center, math.max(.01, e));
        final frame = RRect.fromRectAndRadius(r.inflate(7 * u), Radius.circular(round + 6 * u));
        c.drawRRect(frame.shift(Offset(0, 10 * u)), Paint()
          ..color = const Color(0x59000000)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 20 * u));
        c.drawRRect(frame, Paint()..color = const Color(0xFFFFFFFF));
        _item(c, s.items[1], small, r, radius: round);
        c.restore();
      case final l when l.cells && s.items.length > 1:
        final gap = style.gap * 44 * u, area = content.deflate(gap);
        final cells = cellsOf(l, area, s.items.length, gap);
        for (var k = 0; k < s.items.length; k++) {
          if (hidden(k)) continue;
          final r = cells[k], im = _imageFor(s.items[k], local - s.appear[k]);
          if (im == null) continue;
          final e = enter(k, .36), round = style.corner * 64 * u;
          final (zz, pp) = _kenBurns(s.index * 4 + k, local / math.max(.01, s.length));
          c.save();
          if (l == SceneLayout.split) {
            c.clipRect(r);
            c.translate((1 - e) * (k.isEven ? -r.width : r.width), 0);
          } else if (e < 1) {
            c.saveLayer(r.inflate(20 * u), Paint()..color = Color.fromRGBO(0, 0, 0, e));
            _scaleAbout(c, r.center, .84 + .16 * e);
          }
          _item(c, s.items[k], im, r, zoom: zz, pan: pp, radius: round);
          _caption(c, items[s.items[k]].caption, Offset(r.center.dx, r.bottom - 46 * u), r.width * .88, u * (s.items.length > 2 ? .65 : .85));
          if (l != SceneLayout.split && e < 1) c.restore();
          c.restore();
        }
      default:
        final im = _imageFor(first, local);
        if (im == null) return;
        _item(c, first, im, content, zoom: z, pan: pan);
        _caption(c, items[first].caption, Offset(content.center.dx, content.top + content.height * .87), content.width * .86, u);
    }
  }

  void _polaroid(Canvas c, Size size, int item, int seed, double a, double e, String caption, double u) {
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
    _item(c, item, im, pr);
    c.restore();
    _text(c, caption, _font('WhaleHand', fontSize: 58 * u, weight: 700, color: const Color(0xFF3A3632).withValues(alpha: alpha)), Offset(0, pr.bottom + (card.bottom - pr.bottom) / 2), maxWidth: photo);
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
      _item(c, s.items[k], im, r);
      final dim = ((y - centerY).abs() / pitch).clamp(0.0, 1.0) * .45;
      if (dim > 0) c.drawRect(r, Paint()..color = Color.fromRGBO(0, 0, 0, dim));
    }
  }

  /// Vân giấy phủ lên màu nền: sợi tối trên nền sáng, sợi sáng trên nền tối.
  void _paper(Canvas c, Size size) {
    final g = _grain;
    if (g == null) return;
    final dark = style.background.computeLuminance() < .18;
    c.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ImageShader(g, TileMode.repeated, TileMode.repeated, Matrix4.identity().storage)
          ..blendMode = dark ? BlendMode.screen : BlendMode.multiply
          ..color = dark ? const Color(0x1C000000) : const Color(0x14000000));
  }

  void _overlay(Canvas c, Size size, Rect content, double t, double u, SceneLayout layout) {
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
        if (layout != SceneLayout.strip && style.showFrame) {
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
          final at = layout == SceneLayout.strip ? Offset(w - 60 * u, h - 90 * u) : Offset(content.right - 40 * u, content.bottom - 52 * u);
          _text(c, d, _font('WhaleMono', fontSize: 44 * u, weight: 500, color: const Color(0xFFFFA040), shadows: glow), at, align: TextAlign.right);
        }
      case VideoOverlay.polaroid:
        _title(c, size, _titleStyle('WhaleHand', 96 * u, 700, _ink, alpha: .9), Offset(w / 2, h * .1));
        if (showDate) {
          _text(c, dateStr, _font('WhaleSans', fontSize: 26 * u, weight: 600, letterSpacing: 3 * u, color: _ink.withValues(alpha: .55)), Offset(w / 2, h * .92));
        }
      case VideoOverlay.soft:
        final below = content.bottom + (h - content.bottom) / 2;
        _title(c, size, _titleStyle('WhaleSerif', 46 * u, 500, _ink, fontStyle: FontStyle.italic), Offset(w / 2, below - (showDate ? 18 * u : 0)));
        if (showDate) _text(c, dateStr, _font('WhaleSans', fontSize: 22 * u, weight: 600, letterSpacing: 4 * u, color: _ink.withValues(alpha: .5)), Offset(w / 2, below + 34 * u));
      case VideoOverlay.grid:
        final top = content.top;
        _title(c, size, _titleStyle('WhaleSans', 64 * u, 800, _ink), Offset(w / 2, top * .46));
        if (showDate) _text(c, dateStr, _font('WhaleSans', fontSize: 24 * u, weight: 600, letterSpacing: 3 * u, color: _ink.withValues(alpha: .5)), Offset(w / 2, top * .78));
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
      default:
        _designed(c, size, content, t, u);
    }
  }

  /// Chú thích riêng của một ảnh / clip (chữ trắng có bóng, theo phông người dùng chọn).
  void _caption(Canvas c, String text, Offset at, double maxWidth, double u, {Color? color}) {
    if (text.trim().isEmpty) return;
    final f = style.font == null ? videoFonts.first : videoFonts[style.font!];
    _text(
        c,
        text,
        _font(f.family, fontSize: 46 * u * style.titleScale.clamp(.6, 1.6), weight: f.weight == 800 ? 700 : f.weight, fontStyle: f.italic ? FontStyle.italic : null, color: color ?? style.titleColor ?? const Color(0xFFFFFFFF), shadows: [
          if (color == null) Shadow(color: const Color(0xAA000000), blurRadius: 12 * u),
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
