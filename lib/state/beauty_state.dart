part of 'editor_state.dart';

/// Ảnh mẫu của Match màu: bản thu nhỏ, giữ lại vài tấm gần nhất để dùng lại bằng một chạm.
class RefPhoto {
  RefPhoto(this.key, this.image, {this.file});
  final String key;
  final RgbaImage image;
  final File? file;
}

/// Cọ trang điểm: mỗi loại nhớ riêng màu, cỡ, độ đậm.
class BrushSet {
  int kind = 0;
  final colors = [0xE58C88, 0xB8505A, 0x1C1614, 0xFFFFFF];

  /// Đường kính trên màn hình (điểm); phóng to ảnh thì nét nhỏ lại theo ảnh.
  final sizes = [46.0, 20.0, 5.0, 34.0];
  final opacity = [35.0, 70.0, 85.0, 100.0];
}

/// Nét đang vẽ hoặc vừa vẽ xong mà ảnh chưa kịp vẽ lại. Tọa độ 0..1 theo ảnh đang xem.
class LiveStroke {
  LiveStroke(this.kind, this.color, this.width, this.opacity);

  /// Như [PaintStroke.kind]; -1 = nét chấm khuyết điểm.
  final int kind;
  final int color;

  /// Bề rộng theo phần của cạnh ngang ảnh đang xem.
  final double width, opacity;
  final List<double> pts = [];

  /// Ảnh có từng này nét cọ thì nét này đã nằm trong ảnh. null = đang vẽ.
  int? until;
}

extension BeautyTools on EditorState {
  // ── Chọn người ──
  /// Các khuôn mặt chỉnh riêng được, từ trái sang phải. Rỗng khi ảnh chỉ có một người.
  List<int> get people {
    final ph = photo, a = ph?.ai, f = a?.faces ?? const <FaceInfo>[], pv = ph?.loaded?.preview;
    if (a == null || pv == null) return const [];
    if (bodyTab) return a.bodies.length < 2 ? const [] : (a.bodies.keys.toList()..sort((x, y) => a.bodies[x]!.u(0).compareTo(a.bodies[y]!.u(0))));
    if (f.length < 2) return const [];
    final ok = [for (final i in peopleIn(f)) if (f[i].frontal(pv.width / pv.height)) i];
    return ok.length < 2 ? const [] : ok;
  }

  /// Bảng đang mở là phần dáng người (không phải khuôn mặt).
  bool get bodyTab => (activeTool ?? openTool) == 'shape' && modeFor('shape') == 0;

  /// Người đang chỉnh; null = mọi người. Chưa chọn thì là người chính (mặt lớn nhất).
  int? get who {
    final ph = photo, all = people;
    if (ph == null || all.isEmpty || ph.everyone) return null;
    if (all.contains(ph.person)) return ph.person;
    if (!bodyTab) return leadFace(ph.ai!.faces, all);
    final b = ph.ai!.bodies;
    double tall(int i) => (b[i]!.v(23) - b[i]!.v(11)).abs();
    return all.reduce((x, y) => tall(y) > tall(x) ? y : x);
  }

  void pickPerson(int? i) {
    photo
      ?..person = i
      ..everyone = i == null;
    _tell();
  }

  /// Công cụ chỉnh riêng được từng người.
  bool isFaceTool(String id) => id == 'makeup' || id == 'shape';

  /// Đang chỉnh khuôn mặt trong ảnh nhiều người: hiện vòng chọn người ngay trên ảnh.
  bool get choosing {
    final id = activeTool ?? openTool;
    return id != null && isFaceTool(id) && touchTool == null && people.isNotEmpty;
  }

  /// Thông số đang thấy trong bảng của [tool].
  ParamMap deskParams(String tool) => paramsFor(photo?.params ?? const {}, tool, isFaceTool(tool) ? who : null);

  /// Mục đang chọn trong bảng làm đẹp.
  String itemOf(ToolDef t) => beautyItem['${t.id}${modeFor(t.id)}'] ?? switch (t.id) { 'blemish' => 'dot', 'makeup' => 'lip', _ => t.slidersFor(modeFor(t.id)).first.id };

  void pickItem(ToolDef t, String id) {
    final was = touchTool != null;
    beautyItem['${t.id}${modeFor(t.id)}'] = id;
    final ph = photo;
    // Có khung viền: lúc chấm / vẽ thì tạm bỏ khung để tay chạm đúng chỗ.
    ph != null && was != (touchTool != null) && ph.params.keys.any((k) => k.startsWith('frame.')) ? _schedule(ph) : _tell();
  }

  /// Đang chấm khuyết điểm / vẽ cọ trên ảnh: 'dot', 'back' (trả lại), 'brush'; null = không.
  String? get touchTool {
    final id = activeTool ?? openTool;
    if (id != 'blemish' && id != 'makeup') return null;
    final it = itemOf(toolById(id!));
    return const {'dot', 'back', 'brush'}.contains(it) ? it : null;
  }

  ViewMap? get viewMap {
    final ph = photo, pv = ph?.loaded?.preview;
    if (ph == null || pv == null) return null;
    final key = EditorState._keyOf(ph.params, (k) => isGeometryKey(k) || k.startsWith('shape.'), [identityHashCode(ph.ai), identityHashCode(pv)]);
    if (_viewMap == null || _viewMapKey != key) {
      _viewMap = ViewMap(ph.params, ph.ai, pv.width, pv.height);
      _viewMapKey = key;
    }
    return _viewMap;
  }

  // ── Khuyết điểm ──
  /// Các đốm đã chấm, tính theo ảnh đang xem (để hiện vòng tròn).
  List<(double, double, double)> get healRings {
    final m = viewMap;
    if (m == null) return const [];
    return [
      for (final h in photo!.extras.heals)
        () {
          final (u, v) = m.toView(h.u, h.v);
          return (u, v, m.lengthToView(u, v, h.r) * m.viewLong / m.outW);
        }()
    ];
  }

  void touchStart(double u, double v, double radius) {
    final ph = photo;
    if (ph?.rendered == null || touchTool == null) return;
    if (touchTool == 'brush') {
      final b = brush, k = b.kind;
      live.add(LiveStroke(k, b.colors[k], radius * 2, b.opacity[k] / 100)..pts.addAll([u, v]));
    } else {
      live.add(LiveStroke(-1, 0xFFFFFF, radius * 2, .35)..pts.addAll([u, v]));
    }
    _tell();
  }

  void touchMove(double u, double v) {
    final s = live.lastOrNull;
    if (s == null || s.until != null) return;
    final n = s.pts.length, k = photo!.rendered!, dx = u - s.pts[n - 2], dy = (v - s.pts[n - 1]) * k.height / k.width;
    if (dx * dx + dy * dy < s.width * s.width * .01) return;
    s.pts.addAll([u, v]);
    _tell();
  }

  /// Ngón thứ hai chạm vào (phóng to) hoặc hệ thống ngắt: bỏ nét đang vẽ.
  void touchCancel() {
    if (live.isEmpty || live.last.until != null) return;
    live.removeLast();
    _tell();
  }

  void touchEnd() {
    final s = live.lastOrNull, ph = photo, m = viewMap;
    if (s == null || s.until != null || ph == null || m == null) return;
    if (s.kind >= 0) {
      _commitStroke(ph, m, s);
      return;
    }
    live.removeLast();
    touchTool == 'back' ? _healBack(ph, m, s) : _healStroke(ph, m, s);
  }

  void _commitStroke(Photo ph, ViewMap m, LiveStroke s) {
    // Tẩy khi chưa có gì để tẩy thì thôi, khỏi ghi một bước hoàn tác thừa.
    if (s.kind == PaintStroke.eraser && ph.extras.paints.isEmpty && !makeupOn(ph.params)) {
      live.removeLast();
      _tell();
      return;
    }
    _snapshot(ph);
    final pts = <double>[];
    for (var i = 0; i + 1 < s.pts.length; i += 2) {
      final (u, v) = m.toSource(s.pts[i], s.pts[i + 1]);
      pts.addAll([u, v]);
    }
    final mid = s.pts.length ~/ 4 * 2;
    final size = m.lengthAt(s.pts[mid], s.pts[mid + 1], s.width * m.outW / m.viewLong);
    ph.extras.paints = [...ph.extras.paints, PaintStroke(kind: s.kind, color: s.color, size: size, opacity: s.opacity, pts: pts)];
    s.until = ph.extras.paints.length;
    ph.edited = DateTime.now();
    _schedule(ph);
  }

  void _healBack(Photo ph, ViewMap m, LiveStroke s) {
    // Chạm hoặc quét qua đốm nào thì trả lại đốm đó.
    final rings = healRings, k = m.outH / m.outW, gone = <int>{};
    for (var i = 0; i < rings.length; i++) {
      final (u, v, r) = rings[i];
      for (var j = 0; j + 1 < s.pts.length; j += 2) {
        final dx = s.pts[j] - u, dy = (s.pts[j + 1] - v) * k;
        if (math.sqrt(dx * dx + dy * dy) < r + s.width / 2) gone.add(i);
      }
    }
    if (gone.isEmpty) return _tell();
    _snapshot(ph);
    ph.extras.heals = [for (var i = 0; i < rings.length; i++) if (!gone.contains(i)) ph.extras.heals[i]];
    ph.edited = DateTime.now();
    _schedule(ph);
  }

  /// Đốm trên ảnh đang xem → đốm trên ảnh gốc.
  HealSpot _toSource(ViewMap m, HealSpot s) {
    if (m.plain) return s;
    final (u, v) = m.toSource(s.u, s.v);
    final (a, b) = m.toSource(s.u + s.du * m.viewLong / m.outW, s.v + s.dv * m.viewLong / m.outH);
    return HealSpot(u, v, m.lengthAt(s.u, s.v, s.r), (a - u) * m.w / m.srcLong, (b - v) * m.h / m.srcLong, kind: s.kind);
  }

  void _healStroke(Photo ph, ViewMap m, LiveStroke s) {
    var im = ph.rendered!;
    final r = s.width / 2 * m.outW / m.viewLong, k = m.outH / m.outW;
    var len = 0.0;
    for (var i = 2; i + 1 < s.pts.length; i += 2) {
      final dx = s.pts[i] - s.pts[i - 2], dy = (s.pts[i + 1] - s.pts[i - 1]) * k;
      len += math.sqrt(dx * dx + dy * dy);
    }
    _snapshot(ph);
    if (len < s.width * .6) {
      final u = s.pts[0], v = s.pts[1];
      // Chạm lại đúng đốm vừa chấm: lấy miếng da khác.
      final rings = healRings;
      var again = -1;
      for (var i = rings.length - 1; i >= 0 && again < 0; i--) {
        final dx = rings[i].$1 - u, dy = (rings[i].$2 - v) * k;
        if (math.sqrt(dx * dx + dy * dy) < rings[i].$3 * .8) again = i;
      }
      if (again >= 0) {
        final (cu, cv, cr) = rings[again];
        _healTry = _healTryOf == again ? _healTry + 1 : 1;
        _healTryOf = again;
        final spot = healTap(im, cu, cv, cr * m.outW / m.viewLong, skip: _healTry, snap: false);
        im = healPreview(im, spot);
        final old = ph.extras.heals[again], t = _toSource(m, spot);
        ph.extras.heals = [...ph.extras.heals]..[again] = HealSpot(old.u, old.v, old.r, t.du, t.dv, kind: old.kind);
      } else {
        _healTryOf = -1;
        final spot = healTap(im, u, v, r);
        im = healPreview(im, spot);
        ph.extras.heals = [...ph.extras.heals, _toSource(m, spot)];
      }
    } else {
      // Kéo dọc vết sẹo, sợi tóc: chuỗi đốm sát nhau, không lấy da nằm ngay trên đường kéo.
      final n = math.max(2, (len / (s.width * .38)).ceil());
      final (xs, ys) = resamplePath([for (var i = 0; i < s.pts.length; i += 2) s.pts[i]], [for (var i = 1; i < s.pts.length; i += 2) s.pts[i] * k], n);
      final path = [for (var i = 0; i < n; i++) HealSpot(xs[i], ys[i] / k, r, 0, 0)];
      final add = <HealSpot>[];
      for (var i = 0; i < n; i++) {
        final spot = healTap(im, path[i].u, path[i].v, r, taken: [...path.take(i), ...path.skip(i + 1)], snap: false);
        im = healPreview(im, spot);
        add.add(_toSource(m, spot));
      }
      ph.extras.heals = [...ph.extras.heals, ...add];
    }
    ph.rendered = im;
    ph.edited = DateTime.now();
    _schedule(ph);
  }

  bool get keepMoles => (photo?.params['blemish.moles'] ?? 0) < 1;

  /// Tìm rồi xóa mụn, thâm, đốm đỏ trên mọi khuôn mặt. Đốm người dùng tự chấm được giữ nguyên.
  Future<void> _autoBlemish(Photo ph, RgbaImage pv, Analysis a, {bool extras = true}) async {
    final own = [for (final h in ph.extras.heals) if (h.kind == 0) h];
    final spots = await compute(_spotsOf, (pv, ph.extras.patches, own, a.faces, keepMoles));
    if (!photos.contains(ph)) return;
    _snapshot(ph);
    ph.extras.heals = [...own, ...spots];
    if (extras) {
      if ((ph.params['blemish.eyeBags'] ?? 0) == 0) ph.params['blemish.eyeBags'] = 35;
      if ((ph.params['blemish.shine'] ?? 0) == 0) ph.params['blemish.shine'] = 25;
      _say(spots.isEmpty ? 'Da sạch, không thấy đốm nào.' : 'Đã xóa ${spots.length} đốm.');
    }
    ph.edited = DateTime.now();
    _schedule(ph);
  }

  Future<void> toggleMoles() async {
    final ph = photo, pv = ph?.loaded?.preview;
    if (ph == null || pv == null) return;
    ph.params['blemish.moles'] = keepMoles ? 1 : 0;
    _tell();
    if (ph.extras.heals.any((h) => h.kind != 0) && (ph.ai?.hasFace ?? false)) await _autoBlemish(ph, pv, ph.ai!, extras: false);
  }

  // ── Trang điểm ──
  int colorOf(String part) => makeupColor(deskParams('makeup'), part);
  int styleOf(String part) => (deskParams('makeup')['makeup.s_$part'] ?? 0).round();

  /// Chọn màu hoặc kiểu. Phần chưa bật thì bật luôn ở mức vừa phải.
  /// [live] = đang kéo trên bảng màu: không ghi thêm bước hoàn tác.
  void setMakeup(String part, {int? color, int? style, bool live = false}) {
    final ph = photo;
    if (ph == null) return;
    if (!live) _snapshot(ph);
    if (color != null) putParam(ph.params, 'makeup', who, 'c_$part', color.toDouble());
    if (style != null) putParam(ph.params, 'makeup', who, 's_$part', style.toDouble());
    if ((deskParams('makeup')['makeup.$part'] ?? 0) <= 0) putParam(ph.params, 'makeup', who, part, 50);
    ph.edited = DateTime.now();
    _schedule(ph, live: live);
  }

  void setBrush({int? kind, int? color, double? size, double? opacity}) {
    final b = brush;
    if (kind != null) b.kind = kind;
    if (color != null) b.colors[b.kind] = color;
    if (size != null) b.sizes[b.kind] = size;
    if (opacity != null) b.opacity[b.kind] = opacity;
    _tell();
  }

  void setHealSize(double v) {
    healSize = v;
    _tell();
  }

  /// Đang kéo cỡ cọ: hiện vòng cỡ thật giữa ảnh.
  void setSizing(double? v) {
    sizing = v;
    _tell();
  }

  // ── Nắn dáng ──
  /// Kiểu có sẵn đang khớp đúng thanh kéo hiện tại (-1 = không).
  int lookOf(List<(String, Map<String, double>)> looks, List<String> keys) {
    final p = deskParams('shape');
    return looks.indexWhere((l) => keys.every((k) => (p['shape.$k'] ?? 0) == (l.$2[k] ?? 0)));
  }

  /// Áp một kiểu dáng; chạm lại kiểu đang dùng thì bỏ.
  void setShapeLook(List<(String, Map<String, double>)> looks, List<String> keys, int i) {
    final ph = photo;
    if (ph == null) return;
    final off = lookOf(looks, keys) == i;
    _snapshot(ph);
    final one = isFaceTool('shape') ? who : null;
    for (final k in keys) {
      putParam(ph.params, 'shape', one, k, off ? null : looks[i].$2[k]);
    }
    if (!off) {
      beautyItem['shape${modeFor('shape')}'] = looks[i].$2.keys.first;
    }
    ph.edited = DateTime.now();
    _schedule(ph);
  }

  // ── Match màu: ảnh mẫu ──
  static const _keepRefs = 8;

  Future<Directory> _refDir() async => Directory('${(await EditorState._appDir()).path}${Platform.pathSeparator}refs');

  Future<void> loadRefs() async {
    if (_refsLoaded) return;
    _refsLoaded = true;
    try {
      final d = await _refDir();
      if (!d.existsSync()) return;
      final files = d.listSync().whereType<File>().where((f) => f.path.endsWith('.jpg')).toList()..sort((a, b) => b.path.compareTo(a.path));
      for (final f in files) {
        refs.add(RefPhoto(f.path, (await loadPhoto(f.path)).preview, file: f));
      }
      _tell();
    } catch (_) {}
  }

  Future<void> _keepRef(RefPhoto r, RgbaImage small) async {
    try {
      final d = await _refDir();
      if (!d.existsSync()) d.createSync(recursive: true);
      final f = File(r.key);
      await f.writeAsBytes(await compute(_jpegOf, small), flush: true);
      while (refs.length > _keepRefs) {
        final old = refs.removeLast();
        if (old.file?.existsSync() ?? false) old.file!.deleteSync();
      }
    } catch (_) {}
  }

  void dropRef(RefPhoto r) {
    refs.remove(r);
    try {
      if (r.file?.existsSync() ?? false) r.file!.deleteSync();
    } catch (_) {}
    _tell();
  }

  /// Match theo [im] ngay; [key] để đánh dấu ảnh mẫu đang dùng.
  Future<void> matchWith(RgbaImage im, String key) async {
    reference = im;
    referenceKey = key;
    _tell();
    await runPrimary(toolById('match'));
  }

  void clearMatch() {
    referenceKey = null;
    resetTool(toolById('match'));
  }
}

List<HealSpot> _spotsOf((RgbaImage, List<ErasePatch>, List<HealSpot>, List<FaceInfo>, bool) a) {
  final (pv, patches, own, faces, keepMoles) = a;
  final im = Planes.of(applyFixes(pv, patches, own));
  final found = [for (final s in findSpots(im, faces)) if (!keepMoles || !s.mole) s];
  return planHeals(im, [for (final s in found) (u: s.u, v: s.v, r: s.r, kind: s.mole ? 2 : 1)], taken: own);
}

Uint8List _jpegOf(RgbaImage im) => img.encodeJpg(img.Image.fromBytes(width: im.width, height: im.height, bytes: im.pixels.buffer, bytesOffset: im.pixels.offsetInBytes, numChannels: 4).convert(numChannels: 3), quality: 88);
