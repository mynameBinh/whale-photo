part of 'video_state.dart';

/// Ba thẻ của công cụ Làm đẹp.
enum BeautyTab {
  makeup('Trang điểm'),
  face('Khuôn mặt'),
  body('Dáng');

  const BeautyTab(this.label);
  final String label;

  String get tool => this == makeup ? 'makeup' : 'shape';

  /// Trang thông số trong công cụ chỉnh ảnh cùng tên.
  int get mode => this == face ? 1 : 0;
  BeautyNeed get need => BeautyNeed(cover: this == makeup, body: this == body, edge: this == face);
}

/// Những gì công cụ Làm đẹp đang mở nhớ lại. Chỉnh sửa thì nằm trong từng cảnh ([MediaItem.beauty]).
class _BeautyDraft {
  BeautyTab tab = BeautyTab.makeup;
  bool all = false; // chỉnh cho cả video
  final item = <BeautyTab, String>{};

  /// Người đang chọn của mỗi clip; -1 = tất cả.
  final who = Map<MediaSource, int>.identity();

  /// Cảnh đang mở bảng, để dò trước cả khi chưa kéo thanh nào.
  MediaItem? open;
  bool auto = false;

  /// Đã thử dò mà không được (tệp hỏng…): đừng thử mãi.
  final failed = <(MediaSource, bool, bool, bool)>{};
  bool finding = false, again = false;
  Timer? timer;

  /// Tệp cất kết quả dò của mỗi clip trong thư mục dự án.
  final files = Map<MediaSource, String>.identity();
}

extension VideoBeauty on VideoState {
  BeautyTab get beautyTab => _beauty.tab;
  bool get beautyAll => _beauty.all;
  bool get beautyBusy => _beauty.auto;

  void openBeauty(MediaItem? m, {BeautyTab? tab, bool? all}) {
    final b = _beauty;
    if (tab == null && all == null && identical(b.open, m)) return;
    b
      ..open = m
      ..tab = tab ?? b.tab
      ..all = all ?? b.all;
    _beautySoon();
    if (tab != null || all != null) _tell();
  }

  // ── Người ──
  /// Khoảng của clip mà cảnh [m] dùng tới, kể cả lúc chuyển cảnh.
  (double, double) _span(MediaItem m) => m.isVideo ? (m.clipTime(-.5, slack: .5), m.clipTime(secondsOf(m) + .5, slack: .5)) : (0, 0);

  /// Những người chỉnh được trong cảnh [m] ở thẻ [tab], từ trái sang phải.
  List<int> beautyFound(MediaItem m, [BeautyTab? tab]) {
    if (!m.ready) return const [];
    final (a, b) = _span(m);
    final st = m.source.beauty;
    return st.track.peopleIn(a, b, st.aspect, body: (tab ?? beautyTab) == BeautyTab.body);
  }

  /// Hàng chọn người: rỗng khi chỉ có một người, hoặc đang chỉnh cho cả video.
  List<int> beautyPeople(MediaItem m) {
    if (beautyAll) return const [];
    final all = beautyFound(m);
    return all.length < 2 ? const [] : all;
  }

  /// Người đang chỉnh; null = mọi người. Chưa chọn thì là người to nhất trong hình.
  int? beautyWho(MediaItem m) {
    final all = beautyPeople(m), w = _beauty.who[m.source];
    if (all.isEmpty || w == -1) return null;
    return all.contains(w) ? w : m.source.beauty.track.lead(all, body: beautyTab == BeautyTab.body);
  }

  void pickBeautyWho(MediaItem m, int? who) {
    _beauty.who[m.source] = who ?? -1;
    _tell();
  }

  /// Đang dò dở cảnh này thì là phần đã xong (0..1).
  double? beautyProgress(MediaItem m) => m.source.beauty.progress;

  /// Vì sao chưa chỉnh được mục đang mở. Null = chỉnh được.
  String? beautyMissing(MediaItem m) {
    if (beautyFound(m).isNotEmpty) return null;
    final body = beautyTab == BeautyTab.body;
    if (m.source.beauty.progress case final p?) return 'Đang tìm ${body ? 'dáng người' : 'khuôn mặt'}… ${(p * 100).round()}%';
    if (m.source.beauty.problem != null) return 'Chưa đọc được ${m.isVideo ? 'clip' : 'ảnh'} này';
    final (a, b) = _span(m);
    if (!m.ready || !m.source.beauty.covers(a, b, beautyTab.need)) return 'Đang tìm ${body ? 'dáng người' : 'khuôn mặt'}…';
    return body ? 'Không thấy dáng người trong cảnh này' : 'Không thấy khuôn mặt nhìn rõ trong cảnh này';
  }

  // ── Chỉnh ──
  List<MediaItem> _beautyTargets(MediaItem m) => beautyAll ? items : [m];
  ParamMap beautyParams(MediaItem m, String tool) => paramsFor(m.beauty, tool, beautyWho(m));
  String beautyItem(ToolDef t) => _beauty.item[beautyTab] ?? t.slidersFor(beautyTab.mode).first.id;
  void pickBeautyItem(String id) {
    _beauty.item[beautyTab] = id;
    _tell();
  }

  void beginBeauty() => _remember();

  void _beautyPut(MediaItem m, String tool, String id, double? v) {
    final who = beautyWho(m);
    for (final x in _beautyTargets(m)) {
      putParam(x.beauty, tool, isPersonal(tool, id) ? who : null, id, v);
    }
  }

  void setBeauty(MediaItem m, String tool, String id, double? v) {
    _beautyPut(m, tool, id, v);
    _beautyChanged();
  }

  void setBeautyColor(MediaItem m, String part, {int? color, int? style, bool live = false}) {
    if (!live) _remember();
    if (color != null) _beautyPut(m, 'makeup', 'c_$part', color.toDouble());
    if (style != null) _beautyPut(m, 'makeup', 's_$part', style.toDouble());
    if ((beautyParams(m, 'makeup')['makeup.$part'] ?? 0) <= 0) _beautyPut(m, 'makeup', part, 50);
    _beautyChanged();
  }

  /// Áp một kiểu có sẵn; [look] null = bỏ kiểu đang dùng.
  void setBeautyLook(MediaItem m, List<String> keys, Map<String, double>? look) {
    _remember();
    for (final k in keys) {
      _beautyPut(m, 'shape', k, look?[k]);
    }
    if (look != null) _beauty.item[beautyTab] = look.keys.first;
    _beautyChanged();
  }

  void clearBeauty(MediaItem m) {
    _remember();
    final who = beautyWho(m), ids = switch (beautyTab) { BeautyTab.makeup => null, BeautyTab.face => faceShapeKeys, BeautyTab.body => const [...bodyShapeKeys, 'keepBg'] };
    for (final x in _beautyTargets(m)) {
      clearParams(x.beauty, beautyTab.tool, who, ids: ids);
    }
    _beautyChanged();
  }

  /// "Tự động": đo từng người trong cảnh rồi chọn mức hợp với họ.
  Future<void> autoBeauty(MediaItem m) async {
    if (_beauty.auto) return;
    final tab = beautyTab, one = beautyWho(m), done = <MediaSource, Map<int, ParamMap>>{};
    _beauty.auto = true;
    _tell();
    try {
      for (final x in _beautyTargets(m).toList()) {
        if (!x.ready) continue;
        final (a, b) = _span(x);
        final st = x.source.beauty;
        await st.ensure(a, b, tab.need, stop: () => _closed || exporting, onStep: _beautyStep);
        if (_closed) return;
        final got = done[x.source] ??= {};
        for (final i in one != null ? [one] : beautyFound(x, tab)) {
          if (got.containsKey(i)) continue;
          final look = switch (tab) { BeautyTab.makeup => await st.suggest(i), BeautyTab.face => await st.suggestFace(i), BeautyTab.body => st.suggestBody(i) };
          if (_closed) return;
          if (look != null) got[i] = look;
        }
      }
      if (done.values.every((g) => g.isEmpty)) return;
      _remember();
      for (final x in one != null ? [m] : _beautyTargets(m).toList()) {
        // Hoàn tác giữa chừng thì cảnh cũ không còn trong danh sách nữa.
        final found = beautyFound(x, tab), got = done[x.source];
        if (got == null || !items.contains(x)) continue;
        for (final i in one != null ? [one] : found) {
          final look = got[i], who = found.length < 2 ? null : i;
          if (look == null) continue;
          if (tab == BeautyTab.makeup) clearParams(x.beauty, 'makeup', who);
          look.forEach((k, v) => putParam(x.beauty, tab.tool, who, k.split('.').last, v));
        }
      }
      _beautyChanged();
    } finally {
      _beauty.auto = false;
      if (!_closed) _tell();
    }
  }

  void _beautyChanged() {
    _beautySoon();
    _changed();
    _onFrame();
  }

  // ── Dò mặt, dáng ──
  void _beautyStep() {
    if (!_closed) beautyTick.value++;
  }

  /// Xuất xong hoặc hủy giữa chừng: dò tiếp phần còn thiếu.
  void resumeBeauty() => _beautySoon();

  void _beautySoon() {
    if (_closed) return;
    _beauty.timer?.cancel();
    _beauty.timer = Timer(const Duration(milliseconds: 200), _findBeauty);
  }

  /// Dò lần lượt những cảnh có làm đẹp, cảnh đang mở bảng và cảnh gần vạch phát làm trước.
  Future<void> _findBeauty() async {
    final b = _beauty;
    if (b.finding) {
      b.again = true;
      return;
    }
    if (_closed || preparing) return;
    b.finding = true;
    bool stop() => _closed || exporting || b.again;
    try {
      final here = timeline.shotAt(_eye)?.items ?? const <int>[];
      final jobs = <(MediaItem, BeautyNeed)>[
        if (b.open case final m? when items.contains(m)) (m, b.tab.need),
        for (final i in here) if (i < items.length && beautyOn(items[i].beauty)) (items[i], BeautyNeed.of(items[i].beauty)),
        for (final m in items) if (beautyOn(m.beauty)) (m, BeautyNeed.of(m.beauty)),
      ];
      for (final (m, need) in jobs) {
        if (stop()) break;
        final (from, to) = m.ready ? _span(m) : (0.0, 0.0);
        final st = m.source.beauty, key = (m.source, need.cover, need.body, need.edge);
        if (!m.ready || b.failed.contains(key) || st.covers(from, to, need)) {
          if (m.ready && identical(m, b.open)) await _beautyFaces(m);
          continue;
        }
        // Từ chỗ đang xem trở đi trước, để thấy ngay.
        final shot = shotOf(items.indexOf(m)), eye = shot == null ? 0.0 : (_eye - shot.start).clamp(0.0, secondsOf(m));
        final mid = m.isVideo ? m.clipTime(eye, slack: .5).clamp(from, to) : from;
        for (final (p, q) in [(mid, to), if (mid > from) (from, mid)]) {
          var n = 0;
          await st.ensure(p, q, need, stop: stop, onStep: () {
            _beautyStep();
            if (++n % 8 == 0) _onFrame();
          });
          if (st.problem != null) break;
        }
        if (st.problem != null) b.failed.add(key);
        if (_closed) return;
        await _beautyFaces(m);
        _onFrame();
        _saveSoon();
        _tell();
      }
    } finally {
      b.finding = false;
      if (b.again && !_closed) {
        b.again = false;
        _beautySoon();
      }
    }
  }

  Future<void> _beautyFaces(MediaItem m) async {
    if (!identical(m, _beauty.open)) return;
    final all = beautyPeople(m);
    if (all.isEmpty) return;
    await m.source.beauty.faces(all);
    _beautyStep();
  }

  /// Trước khi xuất: dò nốt những đoạn còn thiếu và tính sẵn mọi lớp trang điểm.
  Future<void> readyBeauty({void Function(double p)? onProgress, bool Function()? stop}) async {
    final jobs = [for (final m in items) if (m.ready && beautyOn(m.beauty)) m];
    final looks = <MediaSource, Set<String>>{};
    for (final (n, m) in jobs.indexed) {
      if (stop?.call() ?? false) return;
      final (from, to) = _span(m);
      final st = m.source.beauty;
      await st.ensure(from, to, BeautyNeed.of(m.beauty), stop: stop, onStep: () => onProgress?.call((n + (st.progress ?? 1)) / jobs.length));
      if (st.problem case final e?) throw Exception(e);
      if (!makeupOn(m.beauty)) continue;
      for (var i = 0; i < st.track.people.length; i++) {
        final own = paramsFor(m.beauty, 'makeup', i);
        if (!makeupOn(own)) continue;
        final all = looks[m.source] ??= {};
        all.add('$i $own');
        st.keep = math.max(st.keep, all.length);
        await st.bake(i, own);
      }
    }
  }

  /// Các tệp kết quả dò cần cất: chỉ của clip còn dùng làm đẹp.
  Map<MediaSource, String> _beautyFiles() => {
        for (final m in items)
          if (m.isVideo && beautyOn(m.beauty)) m.source: _beauty.files[m.source] ??= 'mat_${VideoProjects.newId()}${_beauty.files.length}.bin',
      };
}
