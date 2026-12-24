import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../engine/filters.dart';
import '../engine/pipeline.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'ic.dart';
import 'preset_panel.dart';

/// Tab LUT: dải LUT xem trước trên chính ảnh đang mở, LUT nhập từ ngoài nằm ở "Của tôi", thanh độ đậm.
class LutStrip extends StatefulWidget {
  const LutStrip({super.key});

  @override
  State<LutStrip> createState() => _LutStripState();
}

class _LutStripState extends State<LutStrip> {
  static const _tile = 66.0, _gap = 6.0, _groupGap = 12.0;
  static const _mine = 'Của tôi';

  final _scroll = ScrollController(), _tabs = ScrollController();
  final _tabKeys = {for (final g in [_mine, ...filterGroups]) g: GlobalKey()};

  /// Vị trí bắt đầu của từng nhóm trên dải.
  final _starts = <String, double>{};
  String _at = _mine;
  bool _working = false, _jumping = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_follow);
    WidgetsBinding.instance.addPostFrameCallback((_) => _showUsed());
  }

  @override
  void dispose() {
    _scroll.dispose();
    _tabs.dispose();
    super.dispose();
  }

  /// Mở tab ra thì thấy ngay LUT ảnh đang dùng.
  void _showUsed() {
    if (!mounted || !_scroll.hasClients) return;
    final s = context.read<EditorState>(), i = s.filterIndex;
    if (i <= 0) return;
    final g = filters[i].group, mates = [for (final k in filterOrder) if (filters[k].group == g) k];
    final x = (_starts[g] ?? 0) + mates.indexOf(i) * (_tile + _gap) - _scroll.position.viewportDimension / 2 + _tile / 2;
    _scroll.jumpTo(x.clamp(0, _scroll.position.maxScrollExtent));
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

  Future<void> _run(Future<String?> Function(BuildContext) job) async {
    if (_working) return;
    setState(() => _working = true);
    final said = await job(context);
    if (!mounted) return;
    setState(() => _working = false);
    if (said != null) showSereneMessage(context, said);
  }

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
    if (what == 1) return _run(saveLookAsCube);
    final name = await askLookName(context, 'Lưu thành LUT', 'LUT của tôi ${s.presets.where((p) => p.mine).length + 1}');
    if (name != null) await s.saveLut(name);
  }

  Future<void> _remove(EditorState s, UserPreset p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => AlertDialog(
        title: Text('Xóa "${p.name}"?'),
        content: const Text('Ảnh đã dùng LUT này vẫn giữ nguyên màu.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Giữ lại')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: x.tk.danger), onPressed: () => Navigator.pop(x, true), child: const Text('Xóa')),
        ],
      ),
    );
    final i = s.presets.indexOf(p);
    if (ok == true && i >= 0) s.removePreset(i);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    s.ensureFilterPreviews();
    s.ensurePresetPreviews();
    final thumbs = s.filterPreviews, sel = s.filterIndex;
    final mine = [for (final p in s.presets) if (p.mine) p];
    final used = mine.where(s.isUsing).firstOrNull;
    final hasLut = s.photo?.extras.lut != null;
    final amount = (s.photo?.params['preset.amount'] ?? 100).clamp(0.0, 100.0).toDouble();

    final row = <Widget>[];
    var x = 10.0;
    void put(Widget w, [double gap = _gap]) {
      row.add(Padding(padding: EdgeInsets.only(right: gap), child: w));
      x += _tile + gap;
    }

    _starts.clear();
    put(_Lut(label: 'Nhập .cube', on: false, onTap: _working ? null : () => _run(importLutFile), child: _working ? const Center(child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))) : Icon(Ic.plus, color: tk.accent)));
    put(_Lut(label: 'Gốc', on: !hasLut && used == null, onTap: () => s.applyFilter(0), image: thumbs?.firstOrNull), mine.isEmpty ? _groupGap : _gap);
    for (final p in mine) {
      put(_Lut(label: p.name, on: identical(p, used), onTap: () => s.applyPreset(s.presets.indexOf(p)), image: s.presetPreviews[p]), identical(p, mine.last) ? _groupGap : _gap);
    }
    for (final g in filterGroups) {
      _starts[g] = x;
      final mates = [for (final i in filterOrder) if (filters[i].group == g) i];
      for (final i in mates) {
        put(_Lut(label: filters[i].name, on: i == sel, onTap: () => i == sel ? null : s.applyFilter(i), image: thumbs == null || i >= thumbs.length ? null : thumbs[i]), i == mates.last ? _groupGap : _gap);
      }
    }

    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        height: 40,
        child: Row(children: [
          Expanded(
            child: SingleChildScrollView(
              controller: _tabs,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 6),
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
          Container(width: 1, height: 20, color: tk.border),
          IconButton(tooltip: 'Lưu thành LUT', onPressed: s.edited && !_working ? () => _save(s) : null, icon: const Icon(Ic.floppyDisk, size: 20)),
          const SizedBox(width: 4),
        ]),
      ),
      SizedBox(
        height: 98,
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
                  value: hasLut ? amount : 0,
                  max: 100,
                  onChangeStart: (_) => s.beginEdit(),
                  onChanged: hasLut ? (v) => s.setValue('preset', 'amount', v) : null,
                ),
              ),
            ),
          ),
          SizedBox(width: 34, child: Text(hasLut ? '${amount.round()}' : '', textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tk.text))),
          if (used != null) IconButton(tooltip: 'Xóa LUT này', onPressed: () => _remove(s, used), icon: Icon(Ic.trash, size: 19, color: tk.muted)) else const SizedBox(width: 12),
        ]),
      ),
    ]);
  }
}

class _Lut extends StatelessWidget {
  const _Lut({required this.label, required this.on, required this.onTap, this.image, this.child});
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
        onTap: onTap,
        child: SizedBox(
          width: _LutStripState._tile,
          child: Column(children: [
            Container(
              width: _LutStripState._tile,
              height: 72,
              decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
              foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: on ? tk.accent : Colors.transparent, width: 2.5)),
              clipBehavior: Clip.antiAlias,
              child: child ?? (image == null ? null : RgbaImageView(image: image!, fit: BoxFit.cover)),
            ),
            const SizedBox(height: 5),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? tk.accent : tk.muted)),
          ]),
        ),
      ),
    );
  }
}
