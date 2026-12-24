import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../engine/filters.dart';
import '../engine/pipeline.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'ic.dart';
import 'preset_panel.dart';

/// Một LUT trong dải chọn và trong ô tìm kiếm.
class LutChoice {
  const LutChoice({required this.name, required this.words, required this.on, required this.onTap, this.image, this.group});
  final String name;

  /// Các từ tìm ra LUT này.
  final String words;
  final bool on;
  final RgbaImage? image;
  final VoidCallback onTap;

  /// Nhóm dựng sẵn; null là LUT của người dùng.
  final String? group;
}

/// Mọi LUT cho ảnh đang mở: của người dùng đứng trước, rồi tới các nhóm dựng sẵn.
List<LutChoice> photoLuts(EditorState s) {
  final thumbs = s.filterPreviews, sel = s.filterIndex;
  final used = s.presets.where((p) => p.mine && s.isUsing(p)).firstOrNull;
  return [
    for (final p in s.presets)
      if (p.mine) LutChoice(name: p.name, words: '${p.name} của tôi', on: identical(p, used), image: s.presetPreviews[p], onTap: () => s.applyPreset(s.presets.indexOf(p))),
    for (final g in filterGroups)
      for (final i in filterOrder)
        if (filters[i].group == g)
          LutChoice(name: filters[i].name, words: lutWords(i), group: g, on: i == sel, image: thumbs == null || i >= thumbs.length ? null : thumbs[i], onTap: () => i == sel ? null : s.applyFilter(i)),
  ];
}

/// Dải LUT chung cho ảnh và video: hàng nhóm có nút tìm, dải ảnh nhỏ, thanh độ đậm.
class LutRail extends StatefulWidget {
  const LutRail({super.key, required this.choices, required this.plain, required this.onPlain, this.plainImage, required this.onImport, required this.amount, this.onAmountStart, required this.onAmount, this.onAmountEnd, this.trailing, this.onRemove, this.tile = const Size(66, 72)});

  /// Đọc lại mỗi lần vẽ, nên ô tìm kiếm đang mở cũng thấy ảnh nhỏ mới.
  final List<LutChoice> Function(BuildContext context) choices;

  /// Đang để màu gốc.
  final bool plain;
  final VoidCallback onPlain;
  final RgbaImage? plainImage;
  final Future<String?> Function(BuildContext context) onImport;

  /// Độ đậm 0..100. Null khi chưa dùng LUT nào.
  final double? amount;
  final VoidCallback? onAmountStart;
  final ValueChanged<double> onAmount;
  final ValueChanged<double>? onAmountEnd;

  /// Nút ở cuối hàng nhóm.
  final Widget? trailing;

  /// Xóa LUT của người dùng đang chọn.
  final VoidCallback? onRemove;
  final Size tile;

  @override
  State<LutRail> createState() => _LutRailState();
}

class _LutRailState extends State<LutRail> {
  static const _gap = 6.0, _groupGap = 12.0;
  static const _mine = 'Của tôi';

  final _scroll = ScrollController(), _tabs = ScrollController();
  final _tabKeys = {for (final g in [_mine, ...filterGroups]) g: GlobalKey()};

  /// Vị trí bắt đầu của từng nhóm trên dải.
  final _starts = <String, double>{};
  double? _usedAt;
  String _at = _mine, _query = '';
  bool _working = false, _jumping = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_follow);
    // Mở tab ra thì thấy ngay LUT đang dùng.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showUsed(glide: false));
  }

  @override
  void dispose() {
    _scroll.dispose();
    _tabs.dispose();
    super.dispose();
  }

  void _showUsed({bool glide = true}) {
    final at = _usedAt;
    if (!mounted || !_scroll.hasClients || at == null) return;
    final x = (at - _scroll.position.viewportDimension / 2 + widget.tile.width / 2).clamp(0.0, _scroll.position.maxScrollExtent);
    glide ? _scroll.animateTo(x, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic) : _scroll.jumpTo(x);
  }

  void _follow() {
    if (_jumping) return;
    final x = _scroll.offset + 40;
    var g = _mine;
    for (final e in _starts.entries) {
      if (e.value <= x) g = e.key;
    }
    if (_scroll.offset >= _scroll.position.maxScrollExtent - 2 && _scroll.offset > 0) g = filterGroups.last;
    _light(g);
  }

  void _light(String g) {
    if (g == _at) return;
    setState(() => _at = g);
    final c = _tabKeys[g]?.currentContext;
    if (c != null) Scrollable.ensureVisible(c, alignment: .5, duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic);
  }

  Future<void> _goTo(String g) async {
    _light(g);
    _jumping = true;
    await _scroll.animateTo((g == _mine ? 0.0 : _starts[g]! - 10).clamp(0, _scroll.position.maxScrollExtent), duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);
    _jumping = false;
  }

  Future<void> _import() async {
    if (_working) return;
    setState(() => _working = true);
    final said = await widget.onImport(context);
    if (!mounted) return;
    setState(() => _working = false);
    if (said != null) showSereneMessage(context, said);
  }

  Future<void> _search() async {
    final picked = await showLutSearch(context, widget.choices, query: _query, onQuery: (q) => _query = q);
    if (picked != true || !mounted) return;
    // Đợi dải vẽ lại với LUT mới rồi đưa nó vào giữa.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showUsed());
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, tile = widget.tile, all = widget.choices(context);
    final mine = [for (final c in all) if (c.group == null) c];

    final row = <Widget>[];
    var x = 10.0;
    void put(Widget w, [double gap = _gap]) {
      row.add(Padding(padding: EdgeInsets.only(right: gap), child: w));
      x += tile.width + gap;
    }

    void choice(LutChoice c, double gap) {
      if (c.on) _usedAt = x;
      put(_Lut(size: tile, label: c.name, on: c.on, onTap: c.onTap, image: c.image), gap);
    }

    _starts.clear();
    _usedAt = null;
    put(_Lut(size: tile, label: 'Nhập .cube', on: false, onTap: _working ? null : _import, child: _working ? const Center(child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))) : Icon(Ic.plus, color: tk.accent)));
    put(_Lut(size: tile, label: 'Gốc', on: widget.plain, onTap: widget.onPlain, image: widget.plainImage), mine.isEmpty ? _groupGap : _gap);
    for (final c in mine) {
      choice(c, identical(c, mine.last) ? _groupGap : _gap);
    }
    for (final g in filterGroups) {
      _starts[g] = x;
      final mates = [for (final c in all) if (c.group == g) c];
      for (final c in mates) {
        choice(c, identical(c, mates.last) ? _groupGap : _gap);
      }
    }

    final amount = widget.amount;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        height: 40,
        child: Row(children: [
          const SizedBox(width: 4),
          IconButton(tooltip: 'Tìm LUT', onPressed: _search, icon: Icon(Ic.magnifyingGlass, size: 20, color: tk.text)),
          Container(width: 1, height: 20, color: tk.border),
          Expanded(
            child: SingleChildScrollView(
              controller: _tabs,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 4),
              child: Row(children: [
                for (final g in [_mine, ...filterGroups])
                  Semantics(
                    key: _tabKeys[g],
                    button: true,
                    selected: g == _at,
                    child: InkWell(
                      onTap: () => _goTo(g),
                      borderRadius: BorderRadius.circular(kRadius),
                      child: Container(
                        height: 40,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Text(g, style: TextStyle(fontSize: 13, fontWeight: g == _at ? FontWeight.w800 : FontWeight.w600, color: g == _at ? tk.accent : tk.muted)),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
          if (widget.trailing case final w?) ...[Container(width: 1, height: 20, color: tk.border), w, const SizedBox(width: 4)],
        ]),
      ),
      SizedBox(
        height: tile.height + 26,
        child: ListView(controller: _scroll, scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 10), children: row),
      ),
      SizedBox(
        height: 38,
        child: Row(children: [
          const SizedBox(width: 6),
          Expanded(
            child: Semantics(
              label: 'Độ đậm LUT',
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(trackHeight: 3),
                child: Slider(
                  value: amount ?? 0,
                  max: 100,
                  onChangeStart: (_) => widget.onAmountStart?.call(),
                  onChanged: amount == null ? null : widget.onAmount,
                  onChangeEnd: widget.onAmountEnd,
                ),
              ),
            ),
          ),
          SizedBox(width: 34, child: Text(amount == null ? '' : '${amount.round()}', textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tk.text))),
          if (widget.onRemove case final f?) IconButton(tooltip: 'Xóa LUT này', onPressed: f, icon: Icon(Ic.trash, size: 19, color: tk.muted)) else const SizedBox(width: 12),
        ]),
      ),
    ]);
  }
}

/// Hỏi rồi xóa một LUT của người dùng.
Future<void> removeLut(BuildContext context, EditorState s, UserPreset p, {String kept = 'Ảnh đã dùng LUT này vẫn giữ nguyên màu.'}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (x) => AlertDialog(
      title: Text('Xóa "${p.name}"?'),
      content: Text(kept),
      actions: [
        TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Giữ lại')),
        FilledButton(style: FilledButton.styleFrom(backgroundColor: x.tk.danger), onPressed: () => Navigator.pop(x, true), child: const Text('Xóa')),
      ],
    ),
  );
  final i = s.presets.indexOf(p);
  if (ok == true && i >= 0) s.removePreset(i);
}

/// Tab LUT của phần chỉnh ảnh.
class LutStrip extends StatefulWidget {
  const LutStrip({super.key});

  @override
  State<LutStrip> createState() => _LutStripState();
}

class _LutStripState extends State<LutStrip> {
  bool _working = false;

  Future<void> _save(EditorState s) async {
    final what = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Ic.floppyDisk), title: const Text('Lưu màu đang chỉnh vào Của tôi'), onTap: () => Navigator.pop(c, 0)),
          ListTile(leading: const Icon(Ic.export), title: const Text('Xuất thành tệp .cube'), onTap: () => Navigator.pop(c, 1)),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (!mounted || what == null) return;
    if (what == 1) {
      setState(() => _working = true);
      final said = await saveLookAsCube(context);
      if (!mounted) return;
      setState(() => _working = false);
      if (said != null) showSereneMessage(context, said);
      return;
    }
    final name = await askLookName(context, 'Lưu thành LUT', 'LUT của tôi ${s.presets.where((p) => p.mine).length + 1}');
    if (name != null) await s.saveLut(name);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    s.ensureFilterPreviews();
    s.ensurePresetPreviews();
    final used = s.presets.where((p) => p.mine && s.isUsing(p)).firstOrNull;
    final hasLut = s.photo?.extras.lut != null;
    return LutRail(
      choices: (c) => photoLuts(s),
      plain: !hasLut && used == null,
      onPlain: () => s.applyFilter(0),
      plainImage: s.filterPreviews?.firstOrNull,
      onImport: importLutFile,
      amount: hasLut ? (s.photo?.params['preset.amount'] ?? 100).clamp(0.0, 100.0).toDouble() : null,
      onAmountStart: s.beginEdit,
      onAmount: (v) => s.setValue('preset', 'amount', v),
      trailing: IconButton(tooltip: 'Lưu thành LUT', onPressed: s.edited && !_working ? () => _save(s) : null, icon: const Icon(Ic.floppyDisk, size: 20)),
      onRemove: used == null ? null : () => removeLut(context, s, used),
    );
  }
}

class _Lut extends StatelessWidget {
  const _Lut({required this.size, required this.label, required this.on, required this.onTap, this.image, this.child});
  final Size size;
  final String label;
  final bool on;
  final VoidCallback? onTap;
  final RgbaImage? image;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Semantics(
      button: true,
      selected: on,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: size.width,
          child: Column(children: [
            Container(
              width: size.width,
              height: size.height,
              decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
              foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: on ? tk.accent : Colors.transparent, width: 2.5)),
              clipBehavior: Clip.antiAlias,
              child: child ?? (image == null ? null : RgbaImageView(image: image!, fit: BoxFit.cover)),
            ),
            const SizedBox(height: 5),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, height: 1.25, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? tk.accent : tk.muted)),
          ]),
        ),
      ),
    );
  }
}

/// Mở ô tìm LUT. Trả về true khi đã chọn một LUT.
Future<bool?> showLutSearch(BuildContext context, List<LutChoice> Function(BuildContext context) choices, {String query = '', required ValueChanged<String> onQuery}) => showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 620),
      builder: (_) => _LutSearch(choices: choices, query: query, onQuery: onQuery),
    );

class _LutSearch extends StatefulWidget {
  const _LutSearch({required this.choices, required this.query, required this.onQuery});
  final List<LutChoice> Function(BuildContext context) choices;
  final String query;
  final ValueChanged<String> onQuery;

  @override
  State<_LutSearch> createState() => _LutSearchState();
}

class _LutSearchState extends State<_LutSearch> {
  late final _text = TextEditingController(text: widget.query);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _set(String v) {
    _text.value = TextEditingValue(text: v, selection: TextSelection.collapsed(offset: v.length));
    _changed(v);
  }

  void _changed(String v) {
    widget.onQuery(v);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // Ảnh nhỏ có thể tới sau khi ô tìm đã mở.
    context.watch<EditorState>();
    final tk = context.tk, q = _text.text.trim(), all = widget.choices(context);
    final hits = [for (final (i, c) in all.indexed) if (lutScore(q, c.name, c.words) case final n when n > 0) (n, i, c)];
    if (q.isNotEmpty) hits.sort((a, b) => a.$1 != b.$1 ? b.$1.compareTo(a.$1) : a.$2.compareTo(b.$2));
    final view = MediaQuery.of(context), keys = view.viewInsets.bottom;
    // Cao vừa tầm tay, chừa phần trên để vẫn thấy ảnh; có bàn phím thì nằm gọn phía trên bàn phím.
    final high = ((view.size.height - keys) * (keys > 0 ? .88 : .66)).clamp(220.0, 620.0);
    return Padding(
      padding: EdgeInsets.only(bottom: keys),
      child: SizedBox(
        height: high - 48,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _text,
              autofocus: true,
              textInputAction: TextInputAction.search,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontSize: 15),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Tên, màu, cảnh…',
                filled: true,
                fillColor: tk.sunk,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                prefixIcon: Icon(Ic.magnifyingGlass, size: 20, color: tk.muted),
                suffixIcon: _text.text.isEmpty ? null : IconButton(tooltip: 'Xóa chữ tìm', onPressed: () => _set(''), icon: Icon(Ic.x, size: 18, color: tk.muted)),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide.none),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide(color: tk.accent, width: 1.5)),
              ),
              onChanged: _changed,
            ),
          ),
          SizedBox(
            height: 50,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9), children: [
              for (final h in lutHints)
                Padding(
                  padding: const EdgeInsets.only(right: 7),
                  child: Semantics(
                    button: true,
                    selected: plainText(h) == plainText(q),
                    child: Material(
                      color: plainText(h) == plainText(q) ? tk.accent : tk.chip,
                      borderRadius: BorderRadius.circular(kRadius),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(kRadius),
                        onTap: () => _set(plainText(h) == plainText(q) ? '' : h),
                        child: Container(alignment: Alignment.center, padding: const EdgeInsets.symmetric(horizontal: 12), child: Text(h, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: plainText(h) == plainText(q) ? tk.onAccent : tk.text))),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          Expanded(
            child: hits.isEmpty
                ? Center(child: Text('Không có LUT nào hợp với "$q".', textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5, color: tk.muted)))
                : GridView.builder(
                    padding: EdgeInsets.fromLTRB(16, 2, 16, 12 + (keys > 0 ? 0 : view.padding.bottom)),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 96, mainAxisExtent: 118, crossAxisSpacing: 8, mainAxisSpacing: 8),
                    itemCount: hits.length,
                    itemBuilder: (context, i) {
                      final c = hits[i].$3;
                      return LayoutBuilder(
                        builder: (_, box) => _Lut(
                          size: Size(box.maxWidth, 92),
                          label: c.name,
                          on: c.on,
                          image: c.image,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            c.onTap();
                            Navigator.pop(context, true);
                          },
                        ),
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }
}
