import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Kiểu chữ daily. Tên được lưu trong dự án: đừng đổi.
enum NoteLook {
  clock('Giờ và chú thích', 'cà phê sáng', .5, .5),
  daily('Tiêu đề daily', 'một ngày của tôi', .5, .42),
  subtitle('Phụ đề', 'hôm nay trời đẹp ghê', .5, .82),
  tag('Nhãn trắng', 'đi làm thôi', .5, .7),
  bigDate('Ngày lớn', 'một ngày bình thường', .5, .46),
  hand('Viết tay', 'xinh quá trời', .5, .3),
  place('Địa điểm', 'Đà Lạt', .5, .86),
  stamp('Dấu ngày film', '', .78, .92),
  typer('Máy chữ', 'ngày thứ bảy, không vội', .5, .55),
  number('Đánh số', 'dậy sớm tập thể dục', .5, .3),
  marker('Bút dạ', 'nhớ khoảnh khắc này', .5, .6),
  poster('Chữ lớn', 'TODAY', .5, .5),
  quote('Trích dẫn', 'chậm lại một chút', .5, .5),
  chat('Tin nhắn', 'đi chơi không?', .62, .4);

  const NoteLook(this.label, this.sample, this.x, this.y);
  final String label, sample;

  /// Chỗ đặt hợp mắt nhất lúc mới thêm (0..1).
  final double x, y;

  /// Có phần giờ hoặc ngày điền theo lúc quay.
  bool get timed => const {clock, daily, bigDate, stamp}.contains(this);
}

/// Cách chữ hiện ra. Tên được lưu trong dự án: đừng đổi.
enum NoteAnim {
  none('Không'),
  fade('Hiện dần'),
  rise('Trồi lên'),
  pop('Bật nảy'),
  type('Gõ chữ'),
  words('Từng từ'),
  wave('Nhún nhảy');

  const NoteAnim(this.label);
  final String label;
}

/// Phông thay cho phông của kiểu chữ. Tên được lưu trong dự án: đừng đổi.
enum NoteFont {
  sans('WhaleSans', 'Gọn'),
  serif('WhaleSerif', 'Báo chí'),
  hand('WhaleHand', 'Viết tay'),
  cond('WhaleCond', 'Áp phích'),
  mono('WhaleMono', 'Máy chữ');

  const NoteFont(this.family, this.label);
  final String family, label;
}

const noteColors = [
  Color(0xFFFFFFFF),
  Color(0xFF1D1D1F),
  Color(0xFFFFE27A),
  Color(0xFFFFB38A),
  Color(0xFFFF7E9D),
  Color(0xFFA8E6CF),
  Color(0xFF9CCBFF),
  Color(0xFFCDB8FF),
];

/// Một dòng chữ trên video, có chỗ đứng riêng trên timeline.
class TextNote {
  TextNote(this.text, this.look, {this.start = 0, this.length = 3, DateTime? at})
      : at = at ?? DateTime.now(),
        x = look.x,
        y = look.y,
        anim = look == NoteLook.typer ? NoteAnim.type : (look == NoteLook.subtitle ? NoteAnim.fade : NoteAnim.rise);
  String text;
  NoteLook look;
  double start, length;

  /// Giờ, ngày hiện trong các kiểu có giờ ngày.
  DateTime at;
  double x, y, scale = 1, angle = 0;
  Color? color;
  NoteAnim anim;

  /// Phông, cách canh hàng (0 trái, .5 giữa, 1 phải), nền phía sau. Null = theo kiểu chữ.
  NoteFont? font;
  double? align;
  Color? plate;
  double opacity = 1;

  /// Bề ngang tối đa trước khi xuống hàng, so với bề ngang khung. Null = theo kiểu chữ.
  double? wide;

  /// Số thứ tự của kiểu đánh số.
  int number = 1;

  double get end => start + length;
  bool showsAt(double t) => t >= start && t < end;
  bool get blank => text.trim().isEmpty && !look.timed;

  TextNote copy() => TextNote(text, look, start: start, length: length, at: at)
    ..x = x
    ..y = y
    ..scale = scale
    ..angle = angle
    ..color = color
    ..anim = anim
    ..font = font
    ..align = align
    ..plate = plate
    ..opacity = opacity
    ..wide = wide
    ..number = number;

  Map<String, dynamic> toJson() => {
        'text': text,
        'look': look.name,
        'start': start,
        'length': length,
        'at': at.millisecondsSinceEpoch,
        'x': x,
        'y': y,
        'scale': scale,
        'angle': angle,
        if (color != null) 'color': color!.toARGB32(),
        'anim': anim.name,
        if (font != null) 'font': font!.name,
        if (align != null) 'align': align,
        if (plate != null) 'plate': plate!.toARGB32(),
        if (opacity != 1) 'opacity': opacity,
        if (wide != null) 'wide': wide,
        'number': number,
      };

  static TextNote fromJson(Map<String, dynamic> m) {
    double n(String k, double d) => (m[k] as num?)?.toDouble() ?? d;
    return TextNote(m['text'] as String? ?? '', NoteLook.values.asNameMap()[m['look']] ?? NoteLook.subtitle,
        start: n('start', 0), length: n('length', 3), at: DateTime.fromMillisecondsSinceEpoch(m['at'] as int? ?? 0))
      ..x = n('x', .5)
      ..y = n('y', .5)
      ..scale = n('scale', 1)
      ..angle = n('angle', 0)
      ..color = switch (m['color']) { final int v => Color(v), _ => null }
      ..anim = NoteAnim.values.asNameMap()[m['anim']] ?? NoteAnim.fade
      ..font = NoteFont.values.asNameMap()[m['font']]
      ..align = (m['align'] as num?)?.toDouble()
      ..plate = switch (m['plate']) { final int v => Color(v), _ => null }
      ..opacity = n('opacity', 1)
      ..wide = (m['wide'] as num?)?.toDouble()
      ..number = m['number'] as int? ?? 1;
  }
}

String _two(int v) => v.toString().padLeft(2, '0');
String clockOf(DateTime d) => '${_two(d.hour)}:${_two(d.minute)}';
const _days = ['thứ hai', 'thứ ba', 'thứ tư', 'thứ năm', 'thứ sáu', 'thứ bảy', 'chủ nhật'];

TextStyle _f(String family, double size, int weight, Color color, {double? spacing, double height = 1.2, bool italic = false, List<Shadow>? shadows}) => TextStyle(
      fontFamily: family,
      fontSize: size,
      fontWeight: FontWeight.values[(weight ~/ 100 - 1).clamp(0, 8)],
      fontVariations: [ui.FontVariation('wght', weight.toDouble())],
      letterSpacing: spacing,
      height: height,
      color: color,
      fontStyle: italic ? FontStyle.italic : null,
      shadows: shadows,
    );

/// Một mảnh của kiểu chữ: chữ đã dàn, chỗ đặt, và nền phía sau (nếu có).
class _Piece {
  _Piece(this.text, this.style, this.maxWidth, {this.align = TextAlign.center, this.fixed = false});
  final String text;
  final TextStyle style;
  final double maxWidth;
  TextAlign align;

  /// Phần giờ, ngày: hiện ngay, không gõ từng chữ.
  final bool fixed;
  late final TextPainter full = _lay(TextSpan(text: text, style: style));

  TextPainter _lay(InlineSpan s) => TextPainter(text: s, textAlign: align, textDirection: TextDirection.ltr)..layout(maxWidth: maxWidth);

  Size get size => full.size;

  /// [show] phần chữ đã hiện (0..1). Phần chưa hiện vẫn chiếm chỗ nên chữ không nhảy hàng.
  void paint(Canvas c, Offset at, double show, {bool byWord = false}) {
    if (fixed || show >= 1) return full.paint(c, at);
    final chars = text.characters.toList();
    var n = (chars.length * show).floor();
    if (byWord) {
      final words = text.split(' ');
      final k = (words.length * show).ceil();
      n = words.take(k).join(' ').characters.length;
    }
    if (n <= 0) return;
    final tp = _lay(TextSpan(children: [
      TextSpan(text: chars.take(n).join(), style: style),
      TextSpan(text: chars.skip(n).join(), style: style.copyWith(color: const Color(0x00000000), shadows: const [])),
    ]));
    tp.paint(c, at);
    tp.dispose();
  }

  void dispose() => full.dispose();
}

class _Laid {
  _Laid(this.size, this.pieces, this.places, {this.under, this.over});
  final Size size;
  final List<_Piece> pieces;
  final List<Offset> places;
  final void Function(Canvas c)? under, over;
}

/// Dàn kiểu chữ quanh gốc (0,0) = góc trên trái. [u] là 1/1080 cạnh ngắn của khung.
_Laid _layout(TextNote n, double u, double width) {
  final ink = n.color ?? const Color(0xFFFFFFFF), max = math.max(width * (n.wide ?? .86), 260 * u);
  TextStyle f(String family, double size, int weight, Color color, {double? spacing, double height = 1.2, bool italic = false, List<Shadow>? shadows}) =>
      _f(n.font?.family ?? family, size, weight, color, spacing: spacing, height: height, italic: italic, shadows: shadows);
  final dark = ink.computeLuminance() < .4;
  final soft = [Shadow(color: dark ? const Color(0x66FFFFFF) : const Color(0x8C000000), blurRadius: 16 * u, offset: Offset(0, 2 * u))];
  final text = n.text.trim();

  _Laid column(List<_Piece> ps, double gap, {void Function(Canvas, Size)? under, void Function(Canvas, Size)? over, EdgeInsets pad = EdgeInsets.zero, double align = .5}) {
    ps = [for (final p in ps) if (p.text.isNotEmpty) p];
    if (n.align case final a?) {
      align = a;
      for (final p in ps) {
        p.align = a == 0 ? TextAlign.left : (a == 1 ? TextAlign.right : TextAlign.center);
      }
    }
    final w = ps.fold(0.0, (m, p) => math.max(m, p.size.width));
    final places = <Offset>[];
    var y = pad.top;
    for (final (i, p) in ps.indexed) {
      if (i > 0) y += gap;
      places.add(Offset(pad.left + (w - p.size.width) * align, y));
      y += p.size.height;
    }
    final size = Size(w + pad.horizontal, y + pad.bottom);
    return _Laid(size, ps, places, under: under == null ? null : (c) => under(c, size), over: over == null ? null : (c) => over(c, size));
  }

  switch (n.look) {
    case NoteLook.clock:
      return column([
        _Piece(clockOf(n.at), f('WhaleSans', 150 * u, 700, ink, spacing: -3 * u, height: 1.05, shadows: soft), max, fixed: true),
        _Piece(text, f('WhaleSans', 46 * u, 500, ink, shadows: soft), max),
      ], 6 * u);
    case NoteLook.daily:
      final line = 3 * u;
      return column([
        _Piece('${_days[n.at.weekday - 1]}, ${n.at.day} tháng ${n.at.month}', f('WhaleSans', 34 * u, 500, ink, spacing: 1 * u, shadows: soft), max, fixed: true),
        _Piece(text, f('WhaleSerif', 92 * u, 500, ink, italic: true, height: 1.12, shadows: soft), max),
      ], 26 * u, over: (c, s) => c.drawRect(Rect.fromCenter(center: Offset(s.width / 2, 34 * u * 1.2 + 13 * u), width: 90 * u, height: line), Paint()..color = ink));
    case NoteLook.subtitle:
      final p = _Piece(text, f('WhaleSans', 50 * u, 700, ink, shadows: [
        for (final o in const [Offset(-1, -1), Offset(1, -1), Offset(-1, 1), Offset(1, 1)]) Shadow(color: dark ? const Color(0xE6FFFFFF) : const Color(0xE6000000), offset: o * (2.6 * u), blurRadius: 3 * u),
      ]), max);
      return column([p], 0);
    case NoteLook.tag:
      // Nhãn ôm sát từng dòng như chữ trên story.
      final back = n.color ?? const Color(0xFFFFFFFF);
      final on = back.computeLuminance() > .45 ? const Color(0xFF17181A) : const Color(0xFFFFFFFF);
      final p = _Piece(text, f('WhaleSans', 50 * u, 700, on, height: 1.42), max - 60 * u);
      final padX = 26 * u, r = Radius.circular(16 * u);
      return column([p], 0, pad: EdgeInsets.symmetric(horizontal: padX, vertical: 8 * u), under: (c, s) {
        var path = Path();
        for (final m in p.full.computeLineMetrics()) {
          final top = 8 * u + m.baseline - m.ascent - 6 * u;
          path = Path.combine(PathOperation.union, path, Path()..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(padX + m.left - 24 * u, top, m.width + 48 * u, m.height + 9 * u), r)));
        }
        c.drawPath(path, Paint()..color = back);
      });
    case NoteLook.bigDate:
      return column([
        _Piece('${_two(n.at.day)}.${_two(n.at.month)}', f('WhaleCond', 300 * u, 600, ink, spacing: -4 * u, height: 1, shadows: soft), max, fixed: true),
        _Piece('${_days[n.at.weekday - 1]}  ${clockOf(n.at)}', f('WhaleMono', 36 * u, 500, ink, shadows: soft), max, fixed: true),
        _Piece(text, f('WhaleSans', 42 * u, 500, ink, shadows: soft), max),
      ], 10 * u);
    case NoteLook.hand:
      return column([_Piece(text, f('WhaleHand', 112 * u, 700, ink, height: 1.05, shadows: soft), max)], 0);
    case NoteLook.place:
      final p = _Piece(text, f('WhaleSans', 42 * u, 600, const Color(0xFFFFFFFF)), max - 100 * u);
      return column([p], 0, pad: EdgeInsets.fromLTRB(76 * u, 16 * u, 32 * u, 18 * u), under: (c, s) {
        c.drawRRect(RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(22 * u)), Paint()..color = const Color(0x8C101214));
        final o = Offset(46 * u, s.height / 2 - 4 * u), pin = Paint()..color = n.color ?? const Color(0xFFFF6B5E);
        c.drawPath(
            Path()
              ..addOval(Rect.fromCircle(center: o, radius: 14 * u))
              ..moveTo(o.dx - 12 * u, o.dy + 7 * u)
              ..lineTo(o.dx, o.dy + 25 * u)
              ..lineTo(o.dx + 12 * u, o.dy + 7 * u)
              ..close(),
            pin);
        c.drawCircle(o, 5 * u, Paint()..color = const Color(0xFFFFFFFF));
      });
    case NoteLook.stamp:
      final c0 = n.color ?? const Color(0xFFFFA040);
      return column([
        _Piece("'${_two(n.at.year % 100)} ${n.at.month} ${n.at.day}  ${clockOf(n.at)}", f('WhaleMono', 46 * u, 500, c0, shadows: [Shadow(color: c0.withValues(alpha: .8), blurRadius: 14 * u)]), max, fixed: true),
        _Piece(text, f('WhaleMono', 34 * u, 500, c0, shadows: [Shadow(color: c0.withValues(alpha: .8), blurRadius: 14 * u)]), max),
      ], 4 * u, align: 1);
    case NoteLook.typer:
      final paper = n.color ?? const Color(0xFFF7F1E5);
      final on = paper.computeLuminance() > .45 ? const Color(0xFF2B2722) : const Color(0xFFFFFFFF);
      return column([_Piece(text, f('WhaleMono', 42 * u, 500, on, height: 1.35), max - 80 * u)], 0, pad: EdgeInsets.symmetric(horizontal: 34 * u, vertical: 20 * u), under: (c, s) {
        c.drawRect((Offset.zero & s).shift(Offset(0, 6 * u)), Paint()
          ..color = const Color(0x40000000)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 12 * u));
        c.drawRect(Offset.zero & s, Paint()..color = paper);
      });
    case NoteLook.number:
      final num = _Piece('${n.number}', f('WhaleSerif', 150 * u, 500, ink, italic: true, height: 1, shadows: soft), max, fixed: true);
      final body = _Piece(text, f('WhaleSans', 48 * u, 600, ink, shadows: soft), max - 150 * u, align: TextAlign.left);
      final h = math.max(num.size.height, body.size.height), gap = 30 * u;
      return _Laid(Size(num.size.width + gap + body.size.width, h), [num, body], [Offset(0, (h - num.size.height) / 2), Offset(num.size.width + gap, (h - body.size.height) / 2)]);
    case NoteLook.marker:
      final p = _Piece(text, f('WhaleSans', 58 * u, 800, const Color(0xFF17181A), height: 1.45), max - 40 * u);
      return column([p], 0, pad: EdgeInsets.symmetric(horizontal: 20 * u), under: (c, s) {
        final pen = Paint()..color = n.color ?? const Color(0xFFFFE27A);
        for (final (i, m) in p.full.computeLineMetrics().indexed) {
          final l = 20 * u + m.left - 18 * u, r = l + m.width + 36 * u, top = m.baseline - m.ascent + 2 * u, b = m.baseline + m.descent;
          final k = i.isEven ? 1.0 : -1.0;
          c.drawPath(
              Path()
                ..moveTo(l + 6 * u, top + 5 * u * k)
                ..lineTo(r, top - 4 * u * k)
                ..lineTo(r - 7 * u, b + 3 * u * k)
                ..lineTo(l, b - 2 * u * k)
                ..close(),
              pen);
        }
      });
    case NoteLook.poster:
      return column([_Piece(text, f('WhaleCond', 230 * u, 600, ink, height: .98, spacing: 2 * u, shadows: soft), max)], 0);
    case NoteLook.quote:
      return column([
        _Piece('“', f('WhaleSerif', 130 * u, 500, ink, height: .7, shadows: soft), max, fixed: true),
        _Piece(text, f('WhaleSerif', 66 * u, 500, ink, italic: true, height: 1.25, shadows: soft), max * .9),
      ], 0);
    case NoteLook.chat:
      final bubble = n.color ?? const Color(0xFF2F8BFF);
      final on = bubble.computeLuminance() > .55 ? const Color(0xFF17181A) : const Color(0xFFFFFFFF);
      return column([_Piece(text, f('WhaleSans', 46 * u, 500, on), max * .7, align: TextAlign.left)], 0, pad: EdgeInsets.symmetric(horizontal: 36 * u, vertical: 24 * u), under: (c, s) {
        final p = Path()
          ..addRRect(RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(44 * u)))
          ..moveTo(s.width - 60 * u, s.height - 4 * u)
          ..quadraticBezierTo(s.width - 20 * u, s.height, s.width + 14 * u, s.height + 16 * u)
          ..quadraticBezierTo(s.width - 8 * u, s.height - 16 * u, s.width - 6 * u, s.height - 60 * u)
          ..close();
        c.drawPath(p, Paint()..color = bubble);
      });
  }
}

double _spring(double x) => x >= 1 ? 1 : 1 - math.exp(-6 * x) * math.cos(9 * x);

/// Vẽ chữ lên khung [size] ở giây [t] của video.
/// [settled]: hiện đủ, đứng yên (lúc đang sửa).
void paintNote(Canvas c, Size size, TextNote n, double t, {double beat = 0, bool settled = false}) {
  if (n.blank || !n.showsAt(t) && !(settled && (t - n.start).abs() < .05)) return;
  final u = math.min(size.width, size.height) / 1080, l = _layout(n, u, size.width);
  final a = t - n.start, left = n.end - t;
  final d = math.min(.45, n.length * .35), p = d <= 0 ? 1.0 : (a / d).clamp(0.0, 1.0), e = 1 - math.pow(1 - p, 3).toDouble();
  final out = (left / math.min(.25, n.length * .25)).clamp(0.0, 1.0);
  var alpha = 1.0, dy = 0.0, k = 1.0, turn = 0.0, show = 1.0;
  switch (settled ? NoteAnim.none : n.anim) {
    case NoteAnim.none:
      break;
    case NoteAnim.fade:
      alpha = e * out;
    case NoteAnim.rise:
      alpha = e * out;
      dy = (1 - e) * 60 * u;
    case NoteAnim.pop:
      k = math.max(.01, _spring(p));
      alpha = (p * 5).clamp(0.0, 1.0) * out;
    case NoteAnim.type || NoteAnim.words:
      show = (a / math.min(n.length * .6, math.max(.5, n.text.length * .055))).clamp(0.0, 1.0);
      alpha = out;
    case NoteAnim.wave:
      alpha = e * out;
      turn = .035 * math.sin(a * 5);
      k = 1 + .05 * beat;
      dy = math.sin(a * 3.2) * 8 * u;
  }
  alpha *= n.opacity;
  c.save();
  c.translate(n.x * size.width, n.y * size.height + dy);
  c.rotate(n.angle + turn);
  c.scale(n.scale * k);
  c.translate(-l.size.width / 2, -l.size.height / 2);
  if (alpha < 1) c.saveLayer((Offset.zero & l.size).inflate(80 * u), Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
  if (n.plate case final p?) c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(-28 * u, -16 * u, l.size.width + 28 * u, l.size.height + 18 * u), Radius.circular(18 * u)), Paint()..color = p);
  l.under?.call(c);
  for (final (i, piece) in l.pieces.indexed) {
    piece.paint(c, l.places[i], show, byWord: n.anim == NoteAnim.words);
  }
  l.over?.call(c);
  if (alpha < 1) c.restore();
  c.restore();
  for (final piece in l.pieces) {
    piece.dispose();
  }
}

/// Cỡ của chữ trên khung [size] (chưa xoay), để chạm chọn và vẽ khung.
Size noteSize(TextNote n, Size size) {
  final l = _layout(n, math.min(size.width, size.height) / 1080, size.width);
  for (final p in l.pieces) {
    p.dispose();
  }
  return l.size * n.scale;
}

/// Chữ nằm dưới điểm [p] của khung [size] không.
bool hitsNote(TextNote n, Size size, Offset p) {
  final d = p - Offset(n.x * size.width, n.y * size.height), s = noteSize(n, size);
  final q = Offset(math.cos(-n.angle) * d.dx - math.sin(-n.angle) * d.dy, math.sin(-n.angle) * d.dx + math.cos(-n.angle) * d.dy);
  return q.dx.abs() < math.max(22, s.width / 2 + 10) && q.dy.abs() < math.max(22, s.height / 2 + 10);
}
