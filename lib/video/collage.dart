part of 'composer.dart';

double _back(double x) {
  final y = x.clamp(0.0, 1.0) - 1;
  return 1 + 2.4 * y * y * y + 1.4 * y * y;
}

double _log2Lerp(double a, double b, double p) => a * math.pow(b / a, p);

/// Số ngẫu nhiên cố định cho một chỗ, để xem trước và xuất ra giống nhau.
double _dice(int a, [int b = 0]) => math.Random(a * 7919 + b * 104729 + 17).nextDouble();

/// Các kiểu ghép dựng thành cảnh thiết kế: khung chéo, tường ảnh, zoom ngược, trang tạp chí...
extension CollageScenes on VideoComposer {
  /// Màu chữ đọc được trên màu nền.
  Color get _onColor {
    final a = style.ink.computeLuminance(), b = style.background.computeLuminance();
    if ((a - b).abs() > .3) return style.ink;
    return b > .4 ? const Color(0xFF1D1D1F) : const Color(0xFFFFFFFF);
  }

  /// Màu chữ đặt thẳng lên nền: nền ảnh mờ luôn tối nên chữ trắng.
  Color get _ink => style.backdrop == VideoBackdrop.blur ? const Color(0xFFFFFFFF) : _onColor;

  /// Chữ nằm trong bố cục. Mẫu đã có lớp chữ riêng thì thôi, để không hiện hai lần.
  String? get _headline => style.showTitle && title.trim().isNotEmpty && template.overlay == VideoOverlay.none ? title.trim() : null;

  void _collage(Canvas c, Size size, Rect r, Shot s, double t) {
    final u = math.min(size.width, size.height) / 1080, local = math.max(0.0, t - s.start), n = s.items.length;
    final ready = into(s).$2 > 0;
    double since(int k) => local - s.appear[k % n];
    // Ảnh mở cảnh đã được chuyển cảnh dẫn vào thì không hiện dần thêm lần nữa.
    double enter(int k, double seconds) => k == 0 && ready ? 1 : (since(k) / seconds).clamp(0.0, 1.0);
    ui.Image? pic(int k) => since(k) < 0 && s.appear[k % n] > 0 ? null : _imageFor(s.items[k % n], math.max(0, since(k)));
    final live = local / math.max(.01, s.length);
    c.save();
    c.clipRect(r);
    switch (s.layout) {
      case SceneLayout.trio:
        _trio(c, r, s, live, pic, enter);
      case SceneLayout.slant:
        _slant(c, r, s, live, u, pic, enter);
      case SceneLayout.mosaic:
        _mosaic(c, r, s, live, u, pic, enter);
      case SceneLayout.nine:
        _nine(c, r, s, live, u, pic, since);
      case SceneLayout.wall:
        _wall(c, r, s, local, u);
      case SceneLayout.zoomout:
        _zoomOut(c, r, s, local, live, u);
      case SceneLayout.carousel:
        _carousel(c, r, s, local, u);
      case SceneLayout.before:
        _before(c, r, s, local, u);
      case SceneLayout.scatter:
        _scatter(c, r, s, u, pic, enter);
      case SceneLayout.prints:
        _prints(c, r, s, local, live, u, pic, enter);
      case SceneLayout.booth:
        _booth(c, r, s, local, u);
      case SceneLayout.scrap:
        _scrap(c, r, s, u, pic, enter);
      case SceneLayout.page:
        _page(c, r, s, live, u, pic, enter);
      case SceneLayout.calendar:
        _calendar(c, r, s, u, pic, enter);
      case SceneLayout.echo:
        _echo(c, r, s, local, live, u);
      case SceneLayout.slices:
        _slices(c, r, s, local, live, u, t);
      case SceneLayout.tiles:
        _tiles(c, r, s, live, u, t);
      default:
        break;
    }
    c.restore();
  }

  // ── Nền ──

  /// Nền phía sau cảnh [s], phủ cả khung.
  void _ground(Canvas c, Size size, Rect content, Shot s, double t) {
    final kind = style.backdropOf(s.layout), full = Offset.zero & size;
    if (kind != VideoBackdrop.blur) return paintBackdrop(c, size, kind, null);
    // Ảnh đã che kín khung thì khỏi làm nhòe cho tốn máy.
    if (s.layout.covers && content == full) return;
    final u = math.min(size.width, size.height) / 1080, local = math.max(0.0, t - s.start), live = local / math.max(.01, s.length);
    var k = 0;
    if (s.layout == SceneLayout.carousel) k = _stepped(s, local, .6).round().clamp(0, s.items.length - 1);
    final im = _imageFor(s.items[k], math.max(0, local - s.appear[k]));
    if (im == null) return;
    final (veil, zoom) = switch (s.layout) {
      SceneLayout.card => (const Color(0x5CFFFFFF), 1.0),
      SceneLayout.blur => (const Color(0x40000000), 1.0),
      SceneLayout.carousel => (const Color(0x80000000), 1.0),
      SceneLayout.prints || SceneLayout.echo => (const Color(0x4F000000), 1.08 + .12 * live),
      _ => (const Color(0x61000000), 1.0),
    };
    _blurred(c, s.items[k], im, full, 40 * u, zoom: zoom);
    c.drawRect(full, Paint()..color = veil);
  }

  /// Vẽ một kiểu nền lên khung [size] bằng màu nền đang chọn. [photo] dùng cho kiểu ảnh mờ.
  void paintBackdrop(Canvas c, Size size, VideoBackdrop kind, ui.Image? photo) {
    final r = Offset.zero & size, u = r.shortestSide / 1080, base = style.background, dark = base.computeLuminance() < .18;
    // Hoa văn cùng tông với màu nền: nền tối thì sáng lên, nền sáng thì đậm xuống.
    final mark = dark ? const Color(0xFFFFFFFF) : Color.lerp(base, const Color(0xFF000000), .72)!;
    if (kind != VideoBackdrop.blur) c.drawRect(r, Paint()..color = base);
    // Thẻ mẫu nhỏ: hoa văn to lên cho nhìn ra.
    final k = r.shortestSide < 160 ? 4.2 : 1.0;
    switch (kind) {
      case VideoBackdrop.plain:
        break;
      case VideoBackdrop.fade:
        c.drawRect(r, Paint()..shader = ui.Gradient.linear(r.topLeft, r.bottomRight, dark ? [base, _tone(base, .07), _tone(base, .24)] : [_tone(base, .07), base, _tone(base, -.16)], const [0, .45, 1]));
      case VideoBackdrop.glow:
        c.drawRect(r, Paint()..color = _tone(base, dark ? 0 : -.09));
        c.drawRect(r, Paint()..shader = ui.Gradient.radial(Offset(r.width * .5, r.height * .42), r.longestSide * .62, [_tone(base, dark ? .26 : .10), _tone(base, dark ? .08 : 0), _tone(base, dark ? 0 : -.09)], const [0, .5, 1]));
      case VideoBackdrop.paper:
        _paper(c, size);
      case VideoBackdrop.lines:
        final step = 54 * u * k, pen = Paint()
          ..color = mark.withValues(alpha: dark ? .20 : .17)
          ..strokeWidth = math.max(.6, 1.8 * u);
        for (var x = step / 2; x < r.width; x += step) {
          c.drawLine(Offset(x, 0), Offset(x, r.height), pen);
        }
        for (var y = step / 2; y < r.height; y += step) {
          c.drawLine(Offset(0, y), Offset(r.width, y), pen);
        }
        _paper(c, size);
      case VideoBackdrop.dots:
        final step = 62 * u * k;
        c.drawPoints(
            ui.PointMode.points,
            [
              for (var (y, row) = (step / 2, 0); y < r.height + step; y += step * .86, row++)
                for (var x = row.isEven ? step / 2 : 0.0; x < r.width + step; x += step) Offset(x, y),
            ],
            Paint()
              ..color = mark.withValues(alpha: dark ? .20 : .18)
              ..strokeCap = StrokeCap.round
              ..strokeWidth = step * .26);
      case VideoBackdrop.stripes:
        final step = 96 * u * k, band = Paint()..color = mark.withValues(alpha: dark ? .10 : .09);
        for (var x = -r.height; x < r.width; x += step) {
          c.drawPath(Path()..addPolygon([Offset(x, r.height), Offset(x + step / 2, r.height), Offset(x + step / 2 + r.height, 0), Offset(x + r.height, 0)], true), band);
        }
      case VideoBackdrop.blur:
        if (photo == null) return;
        _blurred(c, 0, photo, r, 40 * u * (k > 1 ? 1.6 : 1));
        c.drawRect(r, Paint()..color = const Color(0x40000000));
    }
  }

  /// Màu [c] sáng lên hoặc tối đi [d], giữ sắc.
  Color _tone(Color c, double d) {
    final h = HSLColor.fromColor(c);
    return h.withLightness((h.lightness + d).clamp(0.0, 1.0)).toColor();
  }

  // ── Dùng chung ──

  void _shade(Canvas c, Path p, double u, {double depth = 1, double alpha = .34}) => c.drawPath(
      p.shift(Offset(0, 12 * u * depth)),
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, alpha)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 20 * u * depth));

  /// Một tấm ảnh in viền giấy, xoay quanh tâm.
  void _printed(Canvas c, int item, ui.Image im, Rect r, double u,
      {double angle = 0, double border = 14, double foot = 0, Color paper = const Color(0xFFFDFCF9), double scale = 1, double alpha = 1, double zoom = 1, double radius = 0}) {
    c.save();
    c.translate(r.center.dx, r.center.dy);
    c.rotate(angle);
    c.scale(scale);
    final box = Rect.fromCenter(center: Offset.zero, width: r.width, height: r.height), b = border * u;
    final sheet = RRect.fromRectAndRadius(Rect.fromLTRB(box.left - b, box.top - b, box.right + b, box.bottom + b + foot * u), Radius.circular(radius > 0 ? radius + b : 3 * u));
    if (alpha < 1) c.saveLayer(sheet.outerRect.inflate(70 * u), Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
    _shade(c, Path()..addRRect(sheet), u);
    if (border > 0) c.drawRRect(sheet, Paint()..color = paper);
    if (border > 0 && paper.computeLuminance() < .1) {
      c.drawRRect(sheet, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6 * u
        ..color = const Color(0x59FFFFFF));
    }
    _item(c, item, im, box, zoom: zoom, radius: radius);
    if (alpha < 1) c.restore();
    c.restore();
  }

  /// Chữ phóng cho vừa khít [box]. Mỗi dòng trong [lines] một hàng.
  void _fit(Canvas c, List<String> lines, TextStyle ts, Rect box, {TextAlign align = TextAlign.center, double leading = 1.12, double most = double.infinity, Paint? paint}) {
    if (lines.isEmpty || box.width <= 0 || box.height <= 0) return;
    var st = ts.copyWith(fontSize: 100, height: leading, letterSpacing: (ts.letterSpacing ?? 0) / math.max(1, ts.fontSize ?? 100) * 100);
    if (paint != null) st = _paintedWith(st, paint);
    final tp = TextPainter(text: TextSpan(text: lines.join('\n'), style: st), textAlign: align, textDirection: TextDirection.ltr)..layout();
    final k = math.min(math.min(box.width / tp.width, box.height / tp.height), most / 100) * style.titleScale.clamp(.5, 1.0);
    final x = switch (align) {
      TextAlign.left => box.left,
      TextAlign.right => box.right - tp.width * k,
      _ => box.center.dx - tp.width * k / 2,
    };
    c.save();
    c.translate(x, box.center.dy - tp.height * k / 2);
    c.scale(k);
    tp.paint(c, Offset.zero);
    c.restore();
    tp.dispose();
  }

  TextStyle _paintedWith(TextStyle s, Paint p) =>
      TextStyle(fontFamily: s.fontFamily, fontSize: s.fontSize, fontWeight: s.fontWeight, fontVariations: s.fontVariations, fontStyle: s.fontStyle, letterSpacing: s.letterSpacing, height: s.height, foreground: p);

  /// Chia tiêu đề thành ít dòng cân nhau: chữ to hơn hẳn so với một dòng dài.
  static List<String> linesOf(String s, int most) {
    final words = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.length <= most) return words;
    // Thử từng độ rộng, lấy cách ngắt gọn nhất còn đủ số dòng.
    for (var width = words.map((w) => w.length).reduce(math.max);; width++) {
      final out = <String>[];
      for (final w in words) {
        if (out.isNotEmpty && out.last.length + 1 + w.length <= width) {
          out.last = '${out.last} $w';
        } else {
          out.add(w);
        }
      }
      if (out.length <= most) return out;
    }
  }

  // ── Lưới ──

  /// Ba dải liền nhau không khe, mỗi dải trôi một hướng.
  void _trio(Canvas c, Rect r, Shot s, double live, ui.Image? Function(int) pic, double Function(int, double) enter) {
    final n = s.items.length, tall = r.height >= r.width;
    for (var k = 0; k < n; k++) {
      final im = pic(k);
      if (im == null) continue;
      final b = tall ? Rect.fromLTWH(r.left, r.top + r.height * k / n, r.width, r.height / n) : Rect.fromLTWH(r.left + r.width * k / n, r.top, r.width / n, r.height);
      final e = _out(enter(k, .5)), way = k.isEven ? -1.0 : 1.0;
      c.save();
      // Kéo rèm từ mép vào, ảnh đi ngược lại một chút cho có chiều sâu.
      final shut = (tall ? b.width : b.height) * (1 - e);
      c.clipRect(tall ? Rect.fromLTRB(b.left + (way > 0 ? shut : 0), b.top, b.right - (way > 0 ? 0 : shut), b.bottom) : Rect.fromLTRB(b.left, b.top + (way > 0 ? shut : 0), b.right, b.bottom - (way > 0 ? 0 : shut)));
      c.translate(tall ? way * shut * .35 : 0, tall ? 0 : way * shut * .35);
      final drift = way * (live - .5) * style.kenBurns * 1.6;
      _item(c, s.items[k], im, b, zoom: 1.02 + .12 * style.kenBurns + .1 * (1 - e), pan: tall ? Offset(drift, 0) : Offset(0, drift));
      c.restore();
      _caption(c, items[s.items[k]].caption, Offset(b.center.dx, b.bottom - b.height * .16), b.width * .86, math.min(r.width, r.height) / 1080 * .8);
    }
  }

  /// Khung cắt chéo, khe trắng, mỗi mảnh lao vào theo đường chéo.
  void _slant(Canvas c, Rect r, Shot s, double live, double u, ui.Image? Function(int) pic, double Function(int, double) enter) {
    final n = s.items.length, tall = r.height >= r.width, gap = math.max(10.0, style.gap * 44) * u;
    final len = tall ? r.height : r.width, skew = len * (n == 2 ? .075 : .055);
    // Đường cắt nghiêng xen kẽ hai chiều.
    (double, double) edge(int k) {
      if (k == 0) return (-gap - skew, -gap - skew);
      if (k == n) return (len + gap + skew, len + gap + skew);
      final way = k.isOdd ? 1 : -1;
      return (len * k / n + skew * way, len * k / n - skew * way);
    }

    for (var k = 0; k < n; k++) {
      final im = pic(k);
      if (im == null) continue;
      final (a0, a1) = edge(k);
      final (b0, b1) = edge(k + 1);
      Offset at(double along, bool far) => tall ? Offset(far ? r.right : r.left, r.top + along) : Offset(r.left + along, far ? r.bottom : r.top);
      final path = Path()..addPolygon([at(a0 + gap / 2, false), at(a1 + gap / 2, true), at(b1 - gap / 2, true), at(b0 - gap / 2, false)], true);
      final e = _out(enter(k, .55)), way = k.isEven ? -1.0 : 1.0;
      final slope = (a1 + b1 - a0 - b0) / 2 / (tall ? r.width : r.height);
      final go = way * (1 - e) * (tall ? r.width : r.height);
      c.save();
      c.translate(tall ? go : go * slope, tall ? go * slope : go);
      c.clipPath(path);
      final b = path.getBounds().intersect(r.inflate(gap + skew));
      final (z, p) = _kenBurns(s.index * 4 + k, live);
      _item(c, s.items[k], im, b, zoom: z * (1 + .18 * (1 - e)), pan: p);
      c.restore();
    }
  }

  /// Ô to nhỏ đan nhau, một ô là chữ.
  void _mosaic(Canvas c, Rect r, Shot s, double live, double u, ui.Image? Function(int) pic, double Function(int, double) enter) {
    // Tọa độ theo khung đứng; khung ngang thì đổi trục.
    const cells = [
      Rect.fromLTRB(0, 0, .60, .38),
      Rect.fromLTRB(.40, .60, 1, 1),
      Rect.fromLTRB(.60, .15, 1, .38),
      Rect.fromLTRB(0, .38, .34, .60),
      Rect.fromLTRB(.34, .38, .67, .60),
      Rect.fromLTRB(0, .60, .40, .82),
      Rect.fromLTRB(.67, .38, 1, .60),
      Rect.fromLTRB(0, .82, .40, 1),
      Rect.fromLTRB(.60, 0, 1, .15),
    ];
    final n = s.items.length, tall = r.height >= r.width, gap = style.gap * 40 * u, head = _headline;
    final area = r.deflate(gap);
    for (final (i, q) in cells.indexed) {
      final f = tall ? q : Rect.fromLTRB(q.top, q.left, q.bottom, q.right);
      double edge(double v, bool start) => v <= 0 || v >= 1 ? 0 : (start ? gap / 2 : -gap / 2);
      final b = Rect.fromLTRB(area.left + area.width * f.left + edge(f.left, true), area.top + area.height * f.top + edge(f.top, true), area.left + area.width * f.right + edge(f.right, false), area.top + area.height * f.bottom + edge(f.bottom, false));
      final round = style.corner * 56 * u;
      if (i == cells.length - 1 && head != null) {
        c.drawRRect(RRect.fromRectAndRadius(b, Radius.circular(round)), Paint()..color = _onColor);
        _fit(c, linesOf(head.toUpperCase(), 3), _titleStyle('WhaleCond', 100, 700, style.background), b.deflate(b.shortestSide * .13), leading: 1.16);
        continue;
      }
      // Ít ảnh hơn số ô thì một ảnh hiện ở vài ô, cùng lúc.
      final im = pic(i % n);
      if (im == null) continue;
      final e = _out(enter(i % n, .5));
      c.save();
      // Mở từ cạnh ra như cửa trập, ảnh bên trong thu lại.
      final up = i.isEven, open = Rect.fromLTRB(b.left, up ? b.bottom - b.height * e : b.top, b.right, up ? b.bottom : b.top + b.height * e);
      c.clipRect(open);
      final (z, p) = _kenBurns(s.index * 3 + i, live);
      _item(c, s.items[i % n], im, b, zoom: z * (1 + .3 * (1 - e)) * (i >= n ? 1.35 : 1), pan: p, radius: round);
      c.restore();
    }
  }

  /// Chín ô chớp lên như chụp liên tiếp.
  void _nine(Canvas c, Rect r, Shot s, double live, double u, ui.Image? Function(int) pic, double Function(int) since) {
    final n = s.items.length, gap = style.gap * 30 * u, area = r.deflate(gap), round = style.corner * 44 * u;
    for (var k = 0; k < 9; k++) {
      final i = n >= 9 ? k : (k + (n % 3 == 0 ? k ~/ 3 : 0)) % n;
      final w = (area.width - gap * 2) / 3, h = (area.height - gap * 2) / 3;
      final b = Rect.fromLTWH(area.left + (k % 3) * (w + gap), area.top + (k ~/ 3) * (h + gap), w, h);
      final im = pic(i);
      if (im == null) continue;
      final a = since(i), e = _out(a / .3);
      final (z, p) = _kenBurns(s.index * 5 + k, live);
      _item(c, s.items[i], im, b, zoom: z * (1.22 - .22 * e), pan: p, radius: round);
      if (a < .22) c.drawRRect(RRect.fromRectAndRadius(b, Radius.circular(round)), Paint()..color = Color.fromRGBO(255, 255, 255, .85 * (1 - a / .22)));
    }
  }

  // ── Chuyển động ──

  /// Các cột ảnh nghiêng trôi ngược chiều nhau, không bao giờ hết.
  void _wall(Canvas c, Rect r, Shot s, double local, double u) {
    final n = s.items.length, tall = r.height >= r.width, cols = tall ? 3 : 5, gap = (6 + style.gap * 44) * u, round = style.corner * 56 * u;
    final w = r.width * 1.22 / cols, h = w * 1.32, half = r.longestSide * .72;
    final open = _out(local / .9);
    c.save();
    c.translate(r.center.dx, r.center.dy);
    c.rotate(-.13);
    c.scale(1.22 - .22 * open);
    for (var col = 0; col < cols; col++) {
      final x = (col - (cols - 1) / 2) * w, way = col.isEven ? -1 : 1;
      final slip = way * (local * h * .34 + (1 - open) * h * 1.2) + col * h * .37;
      final from = ((-half - slip) / h).floor(), to = ((half - slip) / h).ceil();
      for (var i = from; i <= to; i++) {
        // Bước lệch theo cột để ảnh giống nhau không nằm cạnh nhau.
        final k = (i * (cols % n == 0 ? cols + 1 : cols) + col * (n > 4 ? 1 : 2)) % n;
        final im = _imageFor(s.items[k], local);
        if (im == null) continue;
        _item(c, s.items[k], im, Rect.fromCenter(center: Offset(x, i * h + slip), width: w - gap, height: h - gap), radius: round);
      }
    }
    c.restore();
  }

  /// Vị trí (ảnh thứ mấy) của cảnh đi từng bước theo phách.
  double _stepped(Shot s, double local, double most) {
    var pos = 0.0;
    for (var k = 1; k < s.items.length && local >= s.appear[k]; k++) {
      final next = k + 1 < s.items.length ? s.appear[k + 1] - s.appear[k] : s.appear[k] - s.appear[k - 1];
      pos = k - 1 + _ease((local - s.appear[k]) / math.max(.05, math.min(most, next * .85)));
    }
    return pos;
  }

  /// Mỗi ảnh là một ô nhỏ trong ảnh kế, máy quay lùi ra mãi.
  void _zoomOut(Canvas c, Rect r, Shot s, double local, double live, double u) {
    const f = .36;
    final pos = _stepped(s, local, 1.1), top = math.min(s.items.length - 1, pos.ceil()), e = top == 0 ? 1.0 : pos - (top - 1);
    Rect win(int k) {
      final seed = s.items[k];
      return Rect.fromCenter(center: Offset(r.left + r.width * (.5 + .22 * (_dice(seed, 1) - .5) * 2), r.top + r.height * (.36 + .10 * _dice(seed, 2))), width: r.width * f, height: r.height * f);
    }

    void draw(int k, int deep) {
      final im = _imageFor(s.items[k], math.max(0, local - s.appear[k]));
      if (im != null) _item(c, s.items[k], im, r);
      if (k == 0 || deep == 3) return;
      final w = win(k), frame = w.inflate(7 * u);
      _shade(c, Path()..addRect(frame), u, alpha: .4);
      c.drawRect(frame, Paint()..color = const Color(0xFFFFFFFF));
      c.save();
      c.clipRect(w);
      c.translate(w.left - r.left * f, w.top - r.top * f);
      c.scale(f);
      draw(k - 1, deep + 1);
      c.restore();
    }

    c.save();
    // Lúc đứng yên vẫn lùi rất chậm cho hình có hơi thở.
    _scaleAbout(c, r.center, 1 + .05 * (1 - live.clamp(0.0, 1.0)));
    if (top > 0) {
      final w = win(top);
      // Điểm đứng yên khi phóng ô nhỏ lên đầy khung.
      final still = Offset((w.left - f * r.left) / (1 - f), (w.top - f * r.top) / (1 - f));
      _scaleAbout(c, still, _log2Lerp(1 / f, 1, e));
    }
    draw(top, 0);
    c.restore();
  }

  /// Thẻ ảnh xoay vòng trong không gian ba chiều.
  void _carousel(Canvas c, Rect r, Shot s, double local, double u) {
    final n = s.items.length, pos = _stepped(s, local, .6), now = pos.round().clamp(0, n - 1);
    final tall = r.height >= r.width, w = tall ? r.width * .68 : r.height * .58, h = w * (tall ? 1.42 : 1.3), round = (10 + style.corner * 60) * u;
    final order = [for (var k = 0; k < n; k++) if ((k - pos).abs() < 3.2) k]..sort((a, b) => (b - pos).abs().compareTo((a - pos).abs()));
    for (final k in order) {
      final im = _imageFor(s.items[k], math.max(0, local - s.appear[k]));
      if (im == null) continue;
      final d = k - pos, far = d.abs(), side = d.sign;
      final x = side * (math.min(far, 1) * w * .66 + math.max(0, far - 1) * w * .26), z = math.min(far, 1) * w * .55 + math.max(0, far - 1) * w * .3;
      final m = Matrix4.identity()..translateByDouble(r.center.dx, r.center.dy, 0, 1);
      m.multiply(Matrix4.identity()..setEntry(3, 2, 1 / (w * 2.6)));
      m.translateByDouble(x, 0, z, 1);
      m.rotateY(-side * math.min(far, 1) * .72 + math.sin(local * 1.3) * .035);
      c.save();
      c.transform(m.storage);
      final b = Rect.fromCenter(center: Offset.zero, width: w, height: h), rr = RRect.fromRectAndRadius(b, Radius.circular(round));
      _shade(c, Path()..addRRect(rr), u, depth: 1.8, alpha: .5);
      _item(c, s.items[k], im, b, radius: round, zoom: 1.04);
      if (far > .02) c.drawRRect(rr, Paint()..color = Color.fromRGBO(0, 0, 0, math.min(.6, far * .36)));
      c.drawRRect(rr, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 * u
        ..color = const Color(0x40FFFFFF));
      c.restore();
    }
    _caption(c, items[s.items[now]].caption, Offset(r.center.dx, r.center.dy + h / 2 + 80 * u), r.width * .8, u);
  }

  /// Hai ảnh cùng khung, vạch chia quét qua lại.
  void _before(Canvas c, Rect r, Shot s, double local, double u) {
    final a = s.items.first, b = s.items.last;
    final one = _imageFor(a, local), two = _imageFor(b, math.max(0, local - s.appear.last));
    if (one != null) _item(c, a, one, r);
    final q = local - s.appear.last;
    if (q < 0 || two == null) return _mark(c, _named(a, 'Trước'), Offset(r.left + 48 * u, r.top + r.height * .1), u, false);
    final x = r.left + r.width * (1 - .5 * _ease(q / .7) + .2 * math.sin(math.max(0, q - .8) * 1.5) * _out((q - .8) / 1.2));
    c.save();
    c.clipRect(Rect.fromLTRB(x, r.top, r.right, r.bottom));
    _item(c, b, two, r);
    c.restore();
    c.drawRect(Rect.fromCenter(center: Offset(x, r.center.dy), width: 6 * u, height: r.height), Paint()..color = const Color(0xFFFFFFFF));
    final knob = Offset(x, r.top + r.height * .62);
    _shade(c, Path()..addOval(Rect.fromCircle(center: knob, radius: 44 * u)), u, depth: .6);
    c.drawCircle(knob, 44 * u, Paint()..color = const Color(0xFFFFFFFF));
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 5 * u
      ..color = const Color(0xFF1D1D1F);
    for (final way in [-1.0, 1.0]) {
      c.drawPath(Path()..addPolygon([knob + Offset(way * 12, -10) * u, knob + Offset(way * 22, 0) * u, knob + Offset(way * 12, 10) * u], false), pen);
    }
    _mark(c, _named(a, 'Trước'), Offset(r.left + 48 * u, r.top + r.height * .1), u, false);
    _mark(c, _named(b, 'Sau'), Offset(r.right - 48 * u, r.top + r.height * .1), u, true, alpha: _out((q - .3) / .4));
  }

  String _named(int item, String other) => items[item].caption.trim().isEmpty ? other : items[item].caption.trim();

  void _mark(Canvas c, String s, Offset at, double u, bool right, {double alpha = 1}) {
    if (alpha <= 0) return;
    final tp = TextPainter(text: TextSpan(text: s, style: _font('WhaleSans', fontSize: 38 * u, weight: 600, color: const Color(0xFF1D1D1F).withValues(alpha: alpha))), textDirection: TextDirection.ltr, maxLines: 1)..layout();
    final box = Rect.fromLTWH(right ? at.dx - tp.width - 44 * u : at.dx, at.dy, tp.width + 44 * u, tp.height + 22 * u);
    c.drawRRect(RRect.fromRectAndRadius(box, Radius.circular(9 * u)), Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: alpha));
    tp.paint(c, box.topLeft + Offset(22 * u, 11 * u));
    tp.dispose();
  }

  // ── Thủ công ──

  /// Ảnh nhỏ rải quanh khung, chừa chỗ giữa cho chữ.
  void _scatter(Canvas c, Rect r, Shot s, double u, ui.Image? Function(int) pic, double Function(int, double) enter) {
    const spots = [
      Offset(.25, .17), Offset(.75, .83), Offset(.75, .20), Offset(.25, .80), //
      Offset(.50, .09), Offset(.50, .92), Offset(.13, .36), Offset(.88, .64),
      Offset(.87, .37), Offset(.13, .63), Offset(.46, .29), Offset(.55, .72),
    ];
    final n = s.items.length, tall = r.height >= r.width, side = math.min(r.width, r.height * 1.1) * (n <= 4 ? .50 : (n <= 8 ? .42 : .37));
    for (var k = 0; k < n; k++) {
      final im = pic(k);
      if (im == null) continue;
      final p = spots[k % spots.length], at = tall ? p : Offset(p.dy, p.dx);
      final shape = (im.width / im.height).clamp(.72, 1.4), w = side * math.sqrt(shape), h = side / math.sqrt(shape);
      final e = enter(k, .42), turn = (_dice(s.items[k], 5) - .5) * .30;
      _printed(c, s.items[k], im, Rect.fromCenter(center: Offset(r.left + r.width * at.dx, r.top + r.height * at.dy), width: w, height: h), u, angle: turn * (2 - _out(e)), border: 9, scale: e >= 1 ? 1 : math.max(.01, 1.35 - .35 * _back(e)), alpha: (e * 3).clamp(0.0, 1.0));
    }
  }

  /// Ảnh in viền trắng thả lên nền là ảnh nhòe, có vệt nắng.
  void _prints(Canvas c, Rect r, Shot s, double local, double live, double u, ui.Image? Function(int) pic, double Function(int, double) enter) {
    final n = s.items.length;
    final spots = switch (n) {
      1 => const [(Offset(.5, .47), -.045, .70)],
      2 => const [(Offset(.38, .28), -.11, .60), (Offset(.62, .60), .07, .60)],
      _ => const [(Offset(.35, .22), -.12, .54), (Offset(.66, .44), .08, .54), (Offset(.36, .655), -.05, .54)],
    };
    for (var k = 0; k < n; k++) {
      final im = pic(k);
      if (im == null) continue;
      final (p0, turn, size) = spots[k];
      final tall = r.height >= r.width, p = tall ? p0 : Offset(.5 + (p0.dy - (n == 1 ? .47 : .44)) * 1.15, .44 + (p0.dx - .5) * .3);
      final w = (tall ? r.width : r.height * .80) * size, shape = (im.width / im.height).clamp(.85, 1.25), e = enter(k, .7), o = _out(e);
      // Tấm gần trôi nhanh hơn tấm xa.
      final float = Offset(math.sin(local * .7 + k * 2) * 8, (live - .5) * -26 * (k + 1)) * u;
      final from = Offset((k.isEven ? -1 : 1) * r.width * .5, r.height * .35) * (1 - o);
      _printed(c, s.items[k], im, Rect.fromCenter(center: Offset(r.left + r.width * p.dx, r.top + r.height * p.dy) + float + from, width: w, height: w / shape), u,
          angle: turn + (1 - o) * (k.isEven ? -.5 : .5) + math.sin(local * .5 + k) * .008, border: 16, foot: n == 1 ? 74 : 0, alpha: (e * 4).clamp(0.0, 1.0), zoom: 1 + .08 * live);
      if (n == 1) _caption(c, items[s.items[k]].caption, Offset(r.center.dx, r.top + r.height * p.dy + w / shape / 2 + 52 * u) + float, w, u * .9, color: const Color(0xFF2B2722));
    }
    _leak(c, r, local);
  }

  /// Vệt nắng cam lọt vào phim, trôi chậm.
  void _leak(Canvas c, Rect r, double t) {
    final x = r.left + r.width * (1.05 + .25 * math.sin(t * .55)), y = r.top + r.height * (.25 + .2 * math.cos(t * .4));
    final o = Offset(x, y), rad = r.longestSide * .55;
    c.drawRect(r, Paint()
      ..blendMode = BlendMode.screen
      ..shader = ui.Gradient.radial(o, rad, const [Color(0x8CFF8A3C), Color(0x40E0482A), Color(0x00000000)], const [0, .45, 1]));
  }

  /// Dải ảnh chụp lấy liền nhả ra từng tấm.
  void _booth(Canvas c, Rect r, Shot s, double local, double u) {
    final n = s.items.length, w = math.min(r.width * .46, r.height * .30), pad = w * .055, ph = (w - pad * 2) * .80, foot = w * .30, h = pad + 4 * (ph + pad) + foot;
    void strip(Offset at, double turn, int shift) {
      c.save();
      c.translate(at.dx, at.dy);
      c.rotate(turn);
      final b = Rect.fromCenter(center: Offset.zero, width: w, height: h), sheet = RRect.fromRectAndRadius(b, Radius.circular(5 * u));
      _shade(c, Path()..addRRect(sheet), u);
      c.drawRRect(sheet, Paint()..color = const Color(0xFFFDFCF9));
      for (var k = 0; k < 4; k++) {
        final i = (k + shift) % n, im = _imageFor(s.items[i], math.max(0, local - s.appear[i]));
        final box = Rect.fromLTWH(b.left + pad, b.top + pad + k * (ph + pad), w - pad * 2, ph), age = local - s.appear[i];
        // Giấy còn trắng, tới phách thì ảnh hiện ra như đang tráng.
        c.drawRect(box, Paint()..color = const Color(0xFFDAD4CB));
        if (im == null || age < 0 && s.appear[i] > 0) continue;
        _item(c, s.items[i], im, box);
        final fresh = s.appear[i] > 0 ? 1 - _out(age / .7) : 0.0;
        if (fresh > 0) c.drawRect(box, Paint()..color = const Color(0xFFFFFDF8).withValues(alpha: fresh));
      }
      final low = Rect.fromLTRB(b.left + pad, b.bottom - foot, b.right - pad, b.bottom - pad * .6);
      final head = _headline;
      if (head != null) _fit(c, linesOf(head, 1), _titleStyle('WhaleHand', 100, 700, const Color(0xFF3A3632)), Rect.fromLTRB(low.left, low.top, low.right, low.top + low.height * (showDate ? .66 : 1)), most: 74 * u);
      if (showDate) _text(c, vnDate(date, weekday: false), _font('WhaleMono', fontSize: 22 * u, color: const Color(0xFF8A847C)), Offset(0, head == null ? low.center.dy : low.bottom - 16 * u));
      c.restore();
    }

    final tall = r.height >= r.width, ready = into(s).$2 > 0;
    double drop(double delay) => ready ? 0 : 1 - _out((local - delay) / .7);
    strip(Offset(r.left + r.width * (tall ? .70 : .62), r.center.dy + r.height * (.045 + 1.1 * drop(.18))), .075, 2);
    strip(Offset(r.left + r.width * (tall ? .32 : .40), r.center.dy - r.height * (.03 + 1.1 * drop(0))), -.055, 0);
  }

  /// Sổ dán: giấy ô ly, mảnh giấy xé, băng dính, nét vẽ tay.
  void _scrap(Canvas c, Rect r, Shot s, double u, ui.Image? Function(int) pic, double Function(int, double) enter) {
    final n = s.items.length, tall = r.height >= r.width, head = _headline;
    final spots = switch (n) {
      1 => const [(Offset(.5, .5), -.03)],
      2 => const [(Offset(.42, .31), -.06), (Offset(.58, .70), .05)],
      3 => const [(Offset(.35, .285), -.07), (Offset(.64, .54), .05), (Offset(.38, .80), -.03)],
      _ => const [(Offset(.32, .275), -.07), (Offset(.68, .44), .06), (Offset(.33, .64), .035), (Offset(.67, .83), -.05)],
    };
    final side = (tall ? r.width : r.height * .8) * const [.76, .62, .52, .47][math.min(n, 4) - 1];
    const tints = [Color(0xFFE9C9C3), Color(0xFFC9D6C3), Color(0xFFE8D7A9), Color(0xFFBFD0DC)];
    const tapes = [Color(0xB3EADFC4), Color(0xB3E7B9AE), Color(0xB3B9CDB8), Color(0xB3C9C2DC)];
    for (var k = 0; k < n; k++) {
      final im = pic(k);
      if (im == null) continue;
      final (p0, turn) = spots[k];
      final p = tall ? p0 : Offset(.5 + (p0.dy - (n == 1 ? .5 : .54)) * 1.25, .53 + (p0.dx - .5) * .7);
      final at = Offset(r.left + r.width * p.dx, r.top + r.height * p.dy), shape = (im.width / im.height).clamp(n > 2 ? .92 : .8, 1.25), w = side, h = w / shape;
      final e = enter(k, .45), stick = _back(e);
      c.save();
      c.translate(at.dx, at.dy);
      // Mảnh giấy xé lót phía sau, lệch góc.
      c.save();
      c.rotate(-turn * 1.6);
      c.scale(_out(e));
      final torn = _torn(Rect.fromCenter(center: Offset(w * .05, h * .05), width: w * 1.16, height: h * 1.10), s.items[k], 9 * u);
      _shade(c, torn, u, depth: .5, alpha: .2);
      c.drawPath(torn, Paint()..color = tints[k % 4]);
      c.restore();
      c.restore();
      _printed(c, s.items[k], im, Rect.fromCenter(center: at, width: w, height: h), u, angle: turn, border: 12, scale: e >= 1 ? 1 : 1.3 - .3 * stick, alpha: (e * 3).clamp(0.0, 1.0));
      // Băng dính dán sau cùng.
      final t = (e - .55) / .45;
      if (t > 0) {
        c.save();
        c.translate(at.dx, at.dy);
        c.rotate(turn);
        c.translate(k.isEven ? 0 : w * .32, -h / 2 - 8 * u);
        c.rotate(k.isEven ? -.05 : .5);
        final tape = _tape(Rect.fromCenter(center: Offset.zero, width: w * .34, height: 50 * u));
        c.drawPath(tape, Paint()..color = tapes[k % 4].withValues(alpha: .78 * _out(t)));
        c.restore();
      }
      if (e >= 1) _doodle(c, k + s.index, at + Offset((k.isEven ? 1 : -1) * w * .62, h * (k.isEven ? -.30 : .34)), 74 * u, enter(k, 1.1), u);
      final cap = items[s.items[k]].caption;
      if (cap.isNotEmpty) _text(c, cap, _font('WhaleHand', fontSize: 56 * u, weight: 700, color: _ink), at + Offset(0, h / 2 + 58 * u), maxWidth: w);
    }
    if (head != null) _fit(c, [head], _titleStyle('WhaleHand', 100, 700, _ink), Rect.fromLTWH(r.left + r.width * .08, r.top + r.height * .025, r.width * .84, r.height * .08), most: 112 * u);
  }

  Path _torn(Rect b, int seed, double rough) {
    final rnd = math.Random(seed * 31 + 5), p = <Offset>[];
    void side(Offset a, Offset z) {
      final steps = ((z - a).distance / (rough * 2.2)).ceil();
      for (var i = 0; i < steps; i++) {
        p.add(Offset.lerp(a, z, i / steps)! + Offset(rnd.nextDouble() - .5, rnd.nextDouble() - .5) * rough);
      }
    }

    side(b.topLeft, b.topRight);
    side(b.topRight, b.bottomRight);
    side(b.bottomRight, b.bottomLeft);
    side(b.bottomLeft, b.topLeft);
    return Path()..addPolygon(p, true);
  }

  Path _tape(Rect b) {
    const teeth = 5;
    final p = <Offset>[b.topLeft];
    for (var i = 0; i <= teeth * 2; i++) {
      p.add(Offset(b.right + (i.isOdd ? -b.height * .10 : 0), b.top + b.height * i / (teeth * 2)));
    }
    for (var i = teeth * 2; i >= 0; i--) {
      p.add(Offset(b.left + (i.isOdd ? b.height * .10 : 0), b.top + b.height * i / (teeth * 2)));
    }
    return Path()..addPolygon(p, true);
  }

  /// Nét vẽ tay hiện dần như đang vẽ: tim, sao, tia, vòng xoắn.
  void _doodle(Canvas c, int kind, Offset at, double size, double p, double u) {
    if (p <= 0) return;
    final path = Path();
    switch (kind % 4) {
      case 0:
        path
          ..moveTo(0, .38)
          ..cubicTo(-.75, -.10, -.42, -.62, 0, -.22)
          ..cubicTo(.42, -.62, .75, -.10, 0, .38);
      case 1:
        for (var i = 0; i <= 5; i++) {
          final a = -math.pi / 2 + i * 4 * math.pi / 5, o = Offset(math.cos(a), math.sin(a)) * .5;
          i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
        }
      case 2:
        for (final a in [-2.2, -1.57, -.94]) {
          path
            ..moveTo(math.cos(a) * .18, math.sin(a) * .18 + .3)
            ..lineTo(math.cos(a) * .62, math.sin(a) * .62 + .3);
        }
      default:
        for (var a = 0.0; a < 4 * math.pi; a += .3) {
          final o = Offset(a / 13 - .5 + math.cos(a) * .16, math.sin(a) * .22);
          a == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
        }
    }
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6 * u
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = const Color(0xFFC8553D);
    final m = Matrix4.identity()..translateByDouble(at.dx, at.dy, 0, 1);
    m.scaleByDouble(size, size, 1, 1);
    for (final l in path.transform(m.storage).computeMetrics()) {
      c.drawPath(l.extractPath(0, l.length * p.clamp(0.0, 1.0)), pen);
    }
  }

  /// Trang tạp chí: chữ có chân cỡ lớn, đường kẻ mảnh, số trang. Ba bố cục thay nhau.
  void _page(Canvas c, Rect r, Shot s, double live, double u, ui.Image? Function(int) pic, double Function(int, double) enter) {
    final ink = _ink, n = s.items.length, m = r.width * .07, in1 = Rect.fromLTRB(r.left + m, r.top + m * 1.2, r.right - m, r.bottom - m * 1.1);
    final small = _font('WhaleSans', fontSize: 23 * u, weight: 600, letterSpacing: 4 * u, color: ink.withValues(alpha: .7));
    final rule = Paint()
      ..color = ink.withValues(alpha: .55)
      ..strokeWidth = 1.6 * u;
    final head = _headline, cap = items[s.items.first].caption.trim(), no = 'N° ${(s.index + 1).toString().padLeft(2, '0')}';
    final serif = _titleStyle('WhaleSerif', 100, 500, ink, letterSpacing: -2);
    final show = _out(enter(0, .8));

    void photo(int k, Rect b, {bool up = true, double edge = 0}) {
      final im = k < n ? pic(k) : null;
      if (im == null) return;
      final e = _ease(enter(k, .75));
      if (edge > 0) c.drawRect(Rect.fromLTRB(b.left - edge, b.bottom - b.height * e - edge, b.right + edge, b.bottom + edge), Paint()..color = style.background);
      c.save();
      c.clipRect(up ? Rect.fromLTRB(b.left, b.bottom - b.height * e, b.right, b.bottom) : Rect.fromLTRB(b.left, b.top, b.left + b.width * e, b.bottom));
      _item(c, s.items[k], im, b, zoom: 1.02 + .25 * (1 - e) + .07 * style.kenBurns * live * 2);
      c.restore();
    }

    void top() {
      if (showDate) _text(c, vnDate(date, weekday: false), small, Offset(in1.left, in1.top + 12 * u), align: TextAlign.left);
      _text(c, no, small, Offset(in1.right, in1.top + 12 * u), align: TextAlign.right);
      c.drawLine(Offset(in1.left, in1.top + 40 * u), Offset(in1.left + in1.width * show, in1.top + 40 * u), rule);
    }

    void headline(Rect b, {TextAlign align = TextAlign.left, int lines = 2, FontStyle? slope}) {
      if (head == null) return;
      c.save();
      // Chữ trồi lên từ sau mép.
      c.clipRect(b.inflate(8 * u));
      c.translate(0, (1 - show) * b.height);
      _fit(c, linesOf(head, lines), slope == null ? serif : serif.copyWith(fontStyle: slope), b, align: align, leading: 1.14, most: 230 * u);
      c.restore();
    }

    void note(Offset at, {TextAlign align = TextAlign.left, double? width}) {
      if (cap.isNotEmpty) _text(c, cap, _font('WhaleSerif', fontSize: 34 * u, weight: 400, fontStyle: FontStyle.italic, color: ink.withValues(alpha: .85 * show)), at, align: align, maxWidth: width);
    }

    if (r.width > r.height) {
      // Khung ngang: ảnh lớn bên phải, chữ bên trái.
      photo(0, Rect.fromLTRB(r.left + r.width * .42, r.top, r.right, r.bottom), up: false);
      c.save();
      c.clipRect(Rect.fromLTRB(r.left, r.top, r.left + r.width * .40, r.bottom));
      _text(c, no, small, in1.topLeft + Offset(0, 12 * u), align: TextAlign.left);
      c.drawLine(Offset(in1.left, in1.top + 40 * u), Offset(r.left + r.width * .38, in1.top + 40 * u), rule);
      c.restore();
      headline(Rect.fromLTRB(in1.left, r.top + r.height * .22, r.left + r.width * .38, r.top + r.height * .58), lines: 3);
      note(Offset(in1.left, r.top + r.height * .64), width: r.width * .3);
      photo(1, Rect.fromLTWH(r.left + r.width * .24, r.top + r.height * .62, r.width * .26, r.height * .30), edge: 12 * u);
      return;
    }
    switch (s.index % 3) {
      case 0:
        top();
        headline(Rect.fromLTRB(in1.left, in1.top + 60 * u, in1.right, r.top + r.height * .25));
        photo(0, Rect.fromLTRB(in1.left, r.top + r.height * (head == null ? .10 : .27), in1.right, r.top + r.height * .86));
        photo(1, Rect.fromLTWH(r.left + r.width * .54, r.top + r.height * .68, r.width * .39, r.height * .25), edge: 14 * u);
        note(Offset(in1.left, r.top + r.height * .90), width: in1.width * (n > 1 ? .42 : .9));
      case 1:
        photo(0, Rect.fromLTRB(r.left + r.width * .22, r.top, r.right, r.top + r.height * .70), up: false);
        if (head != null) {
          c.save();
          c.translate(r.left + r.width * .11, r.top + r.height * .36);
          c.rotate(-math.pi / 2);
          _fit(c, [head], serif, Rect.fromCenter(center: Offset((1 - show) * -80 * u, 0), width: r.height * .62, height: r.width * .17), leading: 1.1, most: 150 * u);
          c.restore();
        }
        photo(1, Rect.fromLTWH(in1.left, r.top + r.height * .60, r.width * .48, r.height * .31), edge: 14 * u);
        _fit(c, [(s.index + 1).toString().padLeft(2, '0')], _font('WhaleSerif', fontSize: 100, weight: 400, color: ink), Rect.fromLTRB(r.left + r.width * .62, r.top + r.height * .73, in1.right, r.top + r.height * .86), align: TextAlign.right, most: 230 * u);
        c.drawLine(Offset(in1.right - r.width * .3 * show, r.top + r.height * .875), Offset(in1.right, r.top + r.height * .875), rule);
        if (showDate) _text(c, vnDate(date, weekday: false), small, Offset(in1.right, r.top + r.height * .90), align: TextAlign.right);
        note(Offset(in1.left, r.top + r.height * .95), width: in1.width);
      default:
        final two = n > 1;
        photo(0, Rect.fromLTRB(r.left, r.top, r.right, r.top + r.height * (two ? .46 : .70)));
        headline(Rect.fromLTRB(in1.left, r.top + r.height * (two ? .485 : .73), in1.right, r.top + r.height * (two ? .635 : .89)), align: TextAlign.center, slope: FontStyle.italic);
        if (two) photo(1, Rect.fromLTRB(r.left + r.width * .16, r.top + r.height * .665, r.right - r.width * .16, r.top + r.height * .925), up: false);
        final low = r.top + r.height * .955;
        c.drawLine(Offset(in1.left, low - 26 * u), Offset(in1.left + in1.width * show, low - 26 * u), rule);
        if (showDate) _text(c, vnDate(date, weekday: false), small, Offset(in1.left, low), align: TextAlign.left);
        _text(c, no, small, Offset(in1.right, low), align: TextAlign.right);
    }
  }

  /// Lịch tháng, ảnh bật vào từng ngày theo phách.
  void _calendar(Canvas c, Rect r, Shot s, double u, ui.Image? Function(int) pic, double Function(int, double) enter) {
    final ink = _ink, n = s.items.length, first = DateTime(date.year, date.month), days = DateTime(date.year, date.month + 1, 0).day, lead = first.weekday - 1, rows = ((lead + days) / 7).ceil();
    final tall = r.height >= r.width, m = (tall ? r.width : r.height) * .07;
    final w = (tall ? r.width - m * 2 : r.width * .66 - m) / 7, h = math.min((tall ? r.height * .66 : r.height - m * 2.6) / rows, w * 1.62), gap = 7 * u;
    // Tên tháng và lịch là một khối nằm giữa khung.
    final name = 190 * u, block = name + 90 * u + h * rows, y0 = tall ? r.top + (r.height - block) * .45 + name + 90 * u : r.top + m * 1.6;
    final grid = Rect.fromLTWH(tall ? r.left + m : r.left + r.width * .34, y0, w * 7, h * rows);
    final head = tall ? Rect.fromLTRB(grid.left, y0 - 90 * u - name, grid.right, y0 - 90 * u) : Rect.fromLTRB(r.left + m, r.top + r.height * .25, grid.left - m, r.top + r.height * .6);
    // Tháng cỡ lớn, năm nhỏ bên cạnh.
    _fit(c, ['Tháng ${date.month}'], _titleStyle('WhaleSerif', 100, 500, ink, fontStyle: FontStyle.italic), head, align: TextAlign.left, most: 190 * u);
    _text(c, _headline ?? '${date.year}', _font('WhaleSans', fontSize: 30 * u, weight: 600, letterSpacing: 3 * u, color: ink.withValues(alpha: .6)), tall ? Offset(grid.right, head.center.dy + 18 * u) : Offset(head.left, head.bottom + 20 * u), align: tall ? TextAlign.right : TextAlign.left, maxWidth: tall ? grid.width * .4 : head.width);
    for (final (i, d) in ['T2', 'T3', 'T4', 'T5', 'T6', 'T7', 'CN'].indexed) {
      _text(c, d, _font('WhaleSans', fontSize: 23 * u, weight: 600, color: i == 6 ? const Color(0xFFC8553D) : ink.withValues(alpha: .5)), Offset(grid.left + w * (i + .5), grid.top - 26 * u));
    }
    Rect cell(int day) {
      final i = lead + day - 1;
      return Rect.fromLTWH(grid.left + (i % 7) * w, grid.top + (i ~/ 7) * h, w, h).deflate(gap / 2);
    }

    final taken = {for (var k = 0; k < n; k++) 1 + ((k + .5) * days / n).floor().clamp(0, days - 1): k};
    final round = Radius.circular(9 * u);
    for (var day = 1; day <= days; day++) {
      final b = cell(day), k = taken[day];
      c.drawRRect(RRect.fromRectAndRadius(b, round), Paint()..color = ink.withValues(alpha: .05));
      if (k == null || pic(k) == null) _text(c, '$day', _font('WhaleSans', fontSize: 27 * u, weight: 600, color: ink.withValues(alpha: .4)), b.center);
    }
    for (final MapEntry(key: day, value: k) in taken.entries) {
      final im = pic(k), b = cell(day);
      if (im == null) continue;
      // Bật to rồi rơi vào ô ngày; tấm sau nằm trên tấm trước.
      final e = enter(k, .5), big = 1 + 1.7 * (1 - _out(e));
      c.save();
      _scaleAbout(c, b.center, big);
      if (e < 1) _shade(c, Path()..addRRect(RRect.fromRectAndRadius(b, round)), u / big);
      _item(c, s.items[k], im, b, radius: 9 * u);
      _text(c, '$day', _font('WhaleSans', fontSize: 21 * u, weight: 800, color: const Color(0xFFFFFFFF), shadows: [Shadow(color: const Color(0x99000000), blurRadius: 6 * u)]), b.topLeft + Offset(22 * u, 20 * u));
      c.restore();
    }
  }

  // ── Một ảnh ──

  /// Ảnh lặp trong ba khung phim xếp lệch, khung trước rõ nét.
  void _echo(Canvas c, Rect r, Shot s, double local, double live, double u) {
    final i = s.items.first, im = _imageFor(i, local);
    if (im == null) return;
    final tall = r.height >= r.width, w = tall ? r.width * .66 : r.height * .62, h = w * 1.28;
    for (final (k, (turn, size)) in const [(.16, .98), (-.10, 1.0), (.018, 1.0)].indexed) {
      final e = (local - k * .09) / .5, o = _back(e);
      if (e <= 0) continue;
      final b = Rect.fromCenter(center: r.center - Offset(0, h * .02), width: w * size, height: h * size);
      _printed(c, i, im, b, u, angle: turn * o + math.sin(local * .6 + k) * .006, border: 20, paper: const Color(0xFF0E0D0C), scale: (.72 + .28 * o) * (1 + .03 * live), alpha: (e * 3).clamp(0.0, 1.0), zoom: 1.0 + .10 * (2 - k));
    }
    _caption(c, items[i].caption, Offset(r.center.dx, r.center.dy + h / 2 + 96 * u), r.width * .84, u);
  }

  /// Một ảnh cắt thành các dải, trượt lệch rồi khớp lại, giật nhẹ theo nhịp.
  void _slices(Canvas c, Rect r, Shot s, double local, double live, double u, double t) {
    final i = s.items.first, im = _imageFor(i, local);
    if (im == null) return;
    final (z, p) = _kenBurns(s.index, live);
    _item(c, i, im, r, zoom: z, pan: p);
    const cuts = [0.0, .17, .31, .52, .70, .84, 1.0];
    final tall = r.height >= r.width, len = tall ? r.height : r.width, go = tall ? r.width : r.height, kick = pulseAt(t);
    for (var k = 0; k < cuts.length - 1; k++) {
      final way = k.isEven ? 1.0 : -1.0, e = _out((local - k * .045) / .6);
      final off = way * go * (.036 + .02 * _dice(s.index, k) + .30 * (1 - e) + .025 * kick);
      final a = len * cuts[k], b = len * cuts[k + 1];
      final band = tall ? Rect.fromLTRB(r.left, r.top + a, r.right, r.top + b) : Rect.fromLTRB(r.left + a, r.top, r.left + b, r.bottom);
      _shade(c, Path()..addRect(band), u, depth: .4, alpha: .28);
      c.save();
      c.clipRect(band);
      c.translate(tall ? off : 0, tall ? 0 : off);
      _item(c, i, im, r.inflate(go * .07), zoom: z * (1 + .10 * _dice(s.index + 3, k)), pan: p);
      c.restore();
    }
    _caption(c, items[i].caption, Offset(r.center.dx, r.top + r.height * .87), r.width * .86, u);
  }

  /// Một ảnh chia ô, mỗi phách vài ô phóng lệch rồi về chỗ.
  void _tiles(Canvas c, Rect r, Shot s, double live, double u, double t) {
    final i = s.items.first, im = _imageFor(i, math.max(0, t - s.start));
    if (im == null) return;
    final tall = r.height >= r.width, cols = tall ? 3 : 5, rows = tall ? 5 : 3, w = r.width / cols, h = r.height / rows, bi = math.max(0, _beatIndex(t)), kick = pulseAt(t);
    final hold = math.exp(-math.max(0.0, t - timeline.grid.at(bi)) / .32), gap = math.max(2.0, style.gap * 10) * u;
    final (z, p) = _kenBurns(s.index, live);
    for (var k = 0; k < cols * rows; k++) {
      final b = Rect.fromLTWH(r.left + (k % cols) * w, r.top + (k ~/ cols) * h, w, h), hit = _dice(bi * 31 + s.index, k) < .3;
      c.save();
      c.clipRect(b.deflate(gap / 2));
      if (hit) _scaleAbout(c, b.center, 1 + .55 * hold);
      _item(c, i, im, r, zoom: z * (1 + .05 * _dice(k, 9)), pan: p);
      if (hit) c.drawRect(b, Paint()..color = Color.fromRGBO(255, 255, 255, .30 * kick));
      c.restore();
    }
    _caption(c, items[i].caption, Offset(r.center.dx, r.top + r.height * .87), r.width * .86, u);
  }

  // ── Lớp chữ ──

  void _designed(Canvas c, Size size, Rect r, double t, double u) {
    final w = size.width, h = size.height, white = const Color(0xFFFFFFFF), shown = style.showTitle ? title.trim() : '';
    switch (template.overlay) {
      case VideoOverlay.recap:
        // Chữ to hai kiểu xen nhau giữa khung, từng dòng trồi lên.
        c.drawRect(Offset.zero & size, Paint()
          ..shader = ui.Gradient.radial(Offset(w / 2, h / 2), math.max(w, h) * .5, const [Color(0x99000000), Color(0x40000000), Color(0x14000000)], const [0, .55, 1]));
        if (shown.isNotEmpty) {
          final (at, _) = _titleAt(Offset(w / 2, h * .48), TextAlign.center, size);
          final lines = linesOf(shown, 3), lh = 128 * u * style.titleScale;
          for (final (k, l) in lines.indexed) {
            final e = _out((t - .15 - k * .12) / .6), y = at.dy + (k - (lines.length - 1) / 2) * lh;
            c.save();
            c.clipRect(Rect.fromCenter(center: Offset(at.dx, y), width: w, height: lh * 1.35));
            final soft = k.isEven;
            _text(c, soft ? l : l.toUpperCase(), _titleStyle(soft ? 'WhaleSerif' : 'WhaleSans', (soft ? 132 : 96) * u, soft ? 500 : 800, white, fontStyle: soft ? FontStyle.italic : null, letterSpacing: soft ? -1 * u : 2 * u, shadows: [Shadow(color: const Color(0x80000000), blurRadius: 24 * u)]), Offset(at.dx, y + (1 - e) * lh), maxWidth: w * .92);
            c.restore();
          }
          if (showDate) _text(c, vnDate(date, weekday: false), _font('WhaleSans', fontSize: 28 * u, weight: 600, letterSpacing: 8 * u, color: white.withValues(alpha: .85 * _out((t - .6) / .6))), Offset(at.dx, at.dy + lines.length / 2 * lh + 46 * u));
        }
      case VideoOverlay.cover:
        // Bìa tạp chí: tên báo hết bề ngang, dòng phụ, mã vạch.
        final e = _out(t / .7), low = Rect.fromLTRB(0, h * .66, w, h);
        c.drawRect(Rect.fromLTRB(0, 0, w, h * .26), Paint()..shader = ui.Gradient.linear(Offset.zero, Offset(0, h * .26), const [Color(0x73000000), Color(0x00000000)]));
        c.drawRect(low, Paint()..shader = ui.Gradient.linear(low.topLeft, low.bottomLeft, const [Color(0x00000000), Color(0x8C000000)]));
        final m = w * .055, small = _font('WhaleSans', fontSize: 25 * u, weight: 600, letterSpacing: 3 * u, color: white);
        if (shown.isNotEmpty) {
          final box = Rect.fromLTRB(m, h * .05, w - m, h * (w > h ? .30 : .19));
          c.save();
          c.translate(0, (1 - e) * -box.height);
          _fit(c, [shown.toUpperCase()], _titleStyle('WhaleCond', 100, 700, white), box, leading: 1.2);
          c.restore();
        }
        final lead = timeline.shotAt(t), no = (lead?.index ?? 0) + 1;
        _text(c, 'SỐ ${no.toString().padLeft(2, '0')}', small, Offset(m, h * .045), align: TextAlign.left);
        if (showDate) _text(c, 'THÁNG ${date.month} · ${date.year}', small, Offset(w - m, h * .045), align: TextAlign.right);
        // Mã vạch.
        final bar = Rect.fromLTWH(w - m - 190 * u, h - m - 120 * u, 190 * u, 120 * u);
        c.drawRect(bar, Paint()..color = white);
        var x = bar.left + 14 * u;
        for (var k = 0; x < bar.right - 16 * u; k++) {
          final b = (2 + 5 * _dice(k, 3)) * u;
          c.drawRect(Rect.fromLTWH(x, bar.top + 12 * u, b, 74 * u), Paint()..color = const Color(0xFF111111));
          x += b + (3 + 4 * _dice(k, 4)) * u;
        }
        _text(c, '${date.year} ${date.month.toString().padLeft(2, '0')}${date.day.toString().padLeft(2, '0')}', _font('WhaleMono', fontSize: 18 * u, color: const Color(0xFF111111)), Offset(bar.center.dx, bar.bottom - 17 * u));
      case VideoOverlay.script:
        // Chữ viết tay hiện dần từ trái qua, hạt film.
        if (style.grain > 0) _grainLayer(c, size, t, style.grain);
        if (shown.isNotEmpty) {
          final (at, _) = _titleAt(Offset(w / 2, h * .89), TextAlign.center, size);
          final p = _ease((t - .3) / 1.4), box = Rect.fromCenter(center: at, width: w * .86, height: 190 * u);
          c.save();
          c.clipRect(Rect.fromLTRB(box.left, box.top, box.left + box.width * p, box.bottom));
          _fit(c, [shown], _titleStyle('WhaleHand', 100, 700, white, shadows: [Shadow(color: const Color(0xB3000000), blurRadius: 14)]), box, most: 128 * u);
          c.restore();
          if (showDate) _text(c, vnDate(date, weekday: false), _font('WhaleSans', fontSize: 23 * u, weight: 600, letterSpacing: 7 * u, color: white.withValues(alpha: .8 * p)), at + Offset(0, 106 * u));
        }
      case VideoOverlay.stomp:
        // Mỗi phách một từ to hết khung, xen chữ đặc và chữ viền.
        final words = shown.toUpperCase().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList(), b = _beatIndex(t);
        if (words.isEmpty || b < 0) break;
        final k = b % 16, since = t - timeline.grid.at(b);
        if (k < words.length) {
          final (at, _) = _titleAt(Offset(w / 2, h / 2), TextAlign.center, size);
          final hit = 1 + .22 * math.exp(-since / .07), box = Rect.fromCenter(center: at, width: w * .90, height: h * .34);
          c.save();
          _scaleAbout(c, at, hit);
          final solid = k.isEven, st = _titleStyle('WhaleCond', 100, 700, white, shadows: solid ? [Shadow(color: const Color(0x66000000), blurRadius: 18)] : null);
          _fit(c, [words[k]], st, box, leading: 1.2, paint: solid ? null : (Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.6
            ..strokeJoin = StrokeJoin.round
            ..color = style.titleColor ?? white));
          c.restore();
        } else {
          _text(c, shown.toUpperCase(), _titleStyle('WhaleCond', 40 * u, 600, white, letterSpacing: 6 * u, shadows: [Shadow(color: const Color(0x99000000), blurRadius: 12 * u)]), Offset(48 * u, h - 104 * u), align: TextAlign.left, maxWidth: w * .7);
          if (showDate) _text(c, vnDate(date, weekday: false), _font('WhaleMono', fontSize: 25 * u, color: white.withValues(alpha: .85)), Offset(48 * u, h - 58 * u), align: TextAlign.left);
        }
      case VideoOverlay.typed:
        // Nhãn giấy, chữ gõ từng ký tự.
        if (shown.isEmpty) break;
        final chars = shown.runes.toList(), count = ((t - .3) * 14).floor().clamp(0, chars.length), said = String.fromCharCodes(chars.take(count));
        final (at, _) = _titleAt(Offset(w / 2, h / 2), TextAlign.center, size);
        final st = _titleStyle('WhaleMono', 58 * u, 500, _onColor);
        final full = TextPainter(text: TextSpan(text: shown, style: st), textAlign: TextAlign.center, textDirection: TextDirection.ltr, maxLines: 2)..layout(maxWidth: w * .74);
        final tag = Rect.fromCenter(center: at, width: full.width + 140 * u, height: full.height + (showDate ? 108 : 60) * u);
        full.dispose();
        _shade(c, Path()..addRect(tag), u, depth: .7, alpha: .22);
        c.drawRect(tag, Paint()..color = style.background);
        final caret = count < chars.length || (t % 1) < .5 ? '|' : ' ';
        _text(c, '$said$caret', st, at - Offset(0, showDate ? 22 * u : 0), maxWidth: w * .76);
        if (showDate) _text(c, vnDate(date, weekday: false), _font('WhaleMono', fontSize: 25 * u, color: _onColor.withValues(alpha: .6)), Offset(at.dx, tag.bottom - 38 * u));
      case VideoOverlay.stamp:
        // Tên năm nhỏ ở trên suốt video, dấu ngày cam ở góc.
        if (style.grain > 0) _grainLayer(c, size, t, style.grain);
        final shade = [Shadow(color: const Color(0xA6000000), blurRadius: 16 * u)];
        if (shown.isNotEmpty) {
          final (at, al) = _titleAt(Offset(w / 2, h * .085), TextAlign.center, size);
          _text(c, shown, _titleStyle('WhaleSerif', 66 * u, 500, white, alpha: _out(t / .6), fontStyle: FontStyle.italic, shadows: shade), at, align: al, maxWidth: w * .88);
        }
        if (showDate && style.showStamp) {
          final d = "'${(date.year % 100).toString().padLeft(2, '0')} ${date.month.toString().padLeft(2, '0')} ${date.day.toString().padLeft(2, '0')}";
          _text(c, d, _font('WhaleMono', fontSize: 42 * u, weight: 500, color: const Color(0xFFFFA040), shadows: [Shadow(color: const Color(0xCCFF7A1A), blurRadius: 14 * u)]), Offset(w - 54 * u, h - 86 * u), align: TextAlign.right);
        }
      default:
        break;
    }
  }
}
