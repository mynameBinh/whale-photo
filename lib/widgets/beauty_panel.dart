import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../engine/ai/makeup.dart';
import '../engine/ai/reshape.dart';
import '../engine/pipeline.dart';
import '../model/tools.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
import 'beauty_desk.dart';
import 'color_pick.dart';
import 'common.dart';
import 'slim_slider.dart';
import 'ic.dart';

/// Công cụ dùng bảng riêng này thay cho thanh trượt + hàng thông số chung.
const beautyTools = {'blemish', 'makeup', 'shape', 'match'};

/// Bảng màu của từng phần trang điểm.
const makeupPalette = <String, List<int>>{
  'lip': [0xB8505A, 0xC45A6C, 0xD26A70, 0xC4625A, 0xA8473C, 0xB0303C, 0x8E2436, 0x7A2E40, 0xD9806C, 0xC08878, 0xE07C98],
  'blush': [0xE58C88, 0xEC8E98, 0xEE9A80, 0xE8A890, 0xD97A84, 0xC86C6E, 0xE6A0B4],
  'eye': [0xA8705E, 0xB07A5E, 0xB07C80, 0x8A5A4A, 0xC99A6A, 0x7A6A78, 0xC08090, 0x6E5A4E, 0x5E6E7A, 0x8A7A50],
  'liner': [0x1C1614, 0x4A3228, 0x6A3A34, 0x2C3650, 0x5C5C5C],
  'lash': [0x1A1412, 0x4A3228, 0x2C3650],
  'brow': [0x5A4034, 0x3A2C26, 0x7A5A44, 0x8A7060, 0x4A4442, 0xA07C58],
  'lens': [0x7A5A3C, 0x4A3426, 0x8A7A50, 0x6E8A6A, 0x5C86A4, 0x7C8C98, 0x8A7CA6, 0xA06A5C],
  'contour': [0x8A5F4A, 0x6E4C3E, 0xA07660],
  'glow': [0xFFE9D2, 0xFFD9C8, 0xF6E2EE, 0xFFF4DC],
  'base': [0xE8C3A6, 0xF2D3BC, 0xDDB08E, 0xC8946E, 0xA8755A, 0xEBC4B8],
};

class BeautyPanel extends StatefulWidget {
  const BeautyPanel({super.key, required this.tool, this.wide = false});
  final ToolDef tool;

  /// Máy tính: các lựa chọn xuống dòng thay vì vuốt ngang.
  final bool wide;

  @override
  State<BeautyPanel> createState() => _BeautyPanelState();
}

class _BeautyPanelState extends State<BeautyPanel> {
  ToolDef get t => widget.tool;

  @override
  void initState() {
    super.initState();
    if (t.id == 'match') context.read<EditorState>().loadRefs();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    if (t.id == 'makeup' || t.id == 'shape') return BeautyBoard(desk: PhotoDesk(s), tool: t, mode: s.modeFor(t.id), wide: widget.wide, brush: s);
    final (Widget top, Widget? mid, List<Widget> items) = switch (t.id) {
      'blemish' => _blemish(s),
      _ => _match(s),
    };
    return _panel(widget.wide, top, mid, items);
  }

  // ── Mảnh ghép chung ──
  Widget _auto(EditorState s) => _Tile(label: 'Tự động', strong: true, busy: s.busy || (s.photo?.analyzing ?? false), onTap: () => s.runPrimary(t), child: const Icon(Ic.sparkle, size: 21));
  Widget get _line => Center(widthFactor: 1, child: Container(width: 1, height: 34, margin: const EdgeInsets.symmetric(horizontal: 6), color: context.tk.border));

  Widget _icon(IconData i, bool on, {double size = 24}) => Icon(i, size: size, color: on ? context.tk.accent : context.tk.text);

  Widget _param(EditorState s, SliderDef d) => SlimSlider(
        key: ValueKey('${t.id}.${d.id}'),
        label: d.label,
        value: s.value(t.id, d),
        min: d.min,
        max: d.max,
        def: d.def,
        onStart: s.beginEdit,
        onReset: () => s.resetSlider(t.id, d),
        onChanged: (v) => s.setValue(t.id, d.id, v),
      );

  Widget? _missing(EditorState s) => switch (PhotoDesk(s).missing(t.id, 0)) { final String m => _Note(m), _ => null };

  bool _set(EditorState s, SliderDef d) => (s.value(t.id, d) - d.def).abs() > 1e-6;

  // ── Khuyết điểm ──
  (Widget, Widget?, List<Widget>) _blemish(EditorState s) {
    final it = s.itemOf(t), heals = s.photo?.extras.heals.length ?? 0;
    final d = t.sliders.where((e) => e.id == it).firstOrNull;
    final top = d != null
        ? _missing(s) ?? _param(s, d)
        : SlimSlider(
            key: const ValueKey('heal.size'),
            label: 'Cỡ cọ',
            leading: Ic.circle,
            value: s.healSize,
            min: 10,
            max: 90,
            def: 10,
            text: '${s.healSize.round()}',
            onStart: () => s.setSizing(s.healSize),
            onEnd: () => s.setSizing(null),
            onChanged: (v) {
              s.setHealSize(v);
              s.setSizing(v);
            },
          );
    return (
      top,
      null,
      [
        _auto(s),
        _line,
        _Tile(label: 'Chấm', on: it == 'dot', dot: heals > 0, onTap: () => s.pickItem(t, 'dot'), child: _icon(Ic.handTap, it == 'dot')),
        if (heals > 0 || it == 'back') _Tile(label: 'Trả lại', on: it == 'back', onTap: () => s.pickItem(t, 'back'), child: _icon(Ic.clockCounterClockwise, it == 'back')),
        for (final (e, icon) in [(t.sliders[0], Ic.darkCircles), (t.sliders[1], Ic.faceWrinkles), (t.sliders[2], Ic.drop)])
          _Tile(label: e.label, on: it == e.id, dot: _set(s, e), onTap: () => s.pickItem(t, e.id), child: _icon(icon, it == e.id)),
        _line,
        _Tile(label: 'Giữ nốt ruồi', check: s.keepMoles, onTap: s.toggleMoles, child: Container(width: 9, height: 9, decoration: BoxDecoration(color: context.tk.text, shape: BoxShape.circle))),
        if (heals > 0 || t.sliders.any((e) => _set(s, e))) _Tile(label: 'Gỡ hết', onTap: () => s.resetTool(t), child: _icon(Ic.arrowCounterClockwise, false)),
      ]
    );
  }

  // ── Match màu ──
  Future<void> _add(EditorState s) async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image, allowCompression: false);
    final path = r?.files.single.path;
    if (path != null) await s.setReference(path);
  }

  (Widget, Widget?, List<Widget>) _match(EditorState s) {
    final tk = context.tk, on = s.photo?.extras.match != null, it = s.itemOf(t);
    final d = t.sliders.firstWhere((e) => e.id == it, orElse: () => t.sliders.first);
    final others = [for (final ph in s.photos) if (!identical(ph, s.photo) && ph.thumb != null) ph];
    return (
      IgnorePointer(ignoring: !on, child: AnimatedOpacity(opacity: on ? 1 : .4, duration: const Duration(milliseconds: 180), child: _param(s, d))),
      Row(children: [for (final e in t.sliders) _Style(e.label, on && e.id == d.id, on ? () => s.pickItem(t, e.id) : null)]),
      [
        _Shot(label: 'Thêm ảnh mẫu', onTap: () => _add(s), child: Icon(Ic.plus, size: 26, color: tk.accent)),
        _Shot(label: 'Không dùng mẫu', on: !on, onTap: on ? s.clearMatch : null, child: Icon(Ic.prohibit, size: 20, color: tk.muted)),
        for (final r in s.refs) _Shot(label: 'Ảnh mẫu', on: on && s.referenceKey == r.key, image: r.image, onTap: () => s.matchWith(r.image, r.key), onLongPress: () => _drop(s, r)),
        if (others.isNotEmpty) _line,
        for (final ph in others) _Shot(label: ph.name, on: on && s.referenceKey == ph.path, image: ph.thumb, onTap: () => s.matchWith(ph.thumb!, ph.path)),
      ]
    );
  }

  void _drop(EditorState s, RefPhoto r) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(
          child: ListTile(
            leading: Icon(Ic.trash, color: context.tk.danger),
            title: const Text('Bỏ ảnh mẫu này'),
            onTap: () {
              Navigator.pop(c);
              s.dropRef(r);
            },
          ),
        ),
      );
}

/// Khung chung: thanh kéo, hàng kiểu và màu, hàng món.
/// [first]: thanh kéo nằm trên các món, cho cột thấp phải cuộn (màn video trên máy tính).
Widget _panel(bool wide, Widget top, Widget? mid, List<Widget> items, {Widget? people, bool first = false}) {
  if (wide) {
    final row = mid == null ? null : SingleChildScrollView(scrollDirection: Axis.horizontal, child: mid);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (people != null) ...[people, const SizedBox(height: 8)],
      if (first) ...[top, if (row != null) row, const SizedBox(height: 6)],
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 4, children: items),
      if (!first) ...[if (row != null) ...[const SizedBox(height: 6), row], top],
    ]);
  }
  return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    const SizedBox(height: 6),
    if (people != null) people,
    Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: top),
    if (mid != null) SizedBox(height: 42, child: SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 14), child: mid)),
    SizedBox(height: 82, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: items)),
  ]);
}

/// Một dòng báo ở chỗ thanh kéo.
class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => SizedBox(height: 40, child: Center(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: context.tk.muted))));
}

/// Trang điểm và nắn dáng: dùng chung cho ảnh và video, khác nhau ở [desk].
class BeautyBoard extends StatelessWidget {
  const BeautyBoard({super.key, required this.desk, required this.tool, required this.mode, this.wide = false, this.sliderFirst = false, this.brush});
  final BeautyDesk desk;
  final ToolDef tool;
  final int mode;
  final bool wide, sliderFirst;

  /// Cọ vẽ tay (chỉ có ở chỉnh ảnh).
  final EditorState? brush;

  @override
  Widget build(BuildContext context) {
    final (top, mid, items) = tool.id == 'makeup' ? _makeup(context) : _shape(context);
    final people = desk.people;
    return _panel(wide, top, mid, items, first: sliderFirst, people: people.isEmpty ? null : PeopleRow(people: people, selected: desk.who, onPick: desk.pickPerson, wide: wide));
  }

  Widget _icon(BuildContext context, IconData i, bool on, {double size = 24}) => Icon(i, size: size, color: on ? context.tk.accent : context.tk.text);
  Widget _line(BuildContext context) => Center(widthFactor: 1, child: Container(width: 1, height: 34, margin: const EdgeInsets.symmetric(horizontal: 6), color: context.tk.border));
  Widget _auto() => _Tile(label: 'Tự động', strong: true, busy: desk.busy, onTap: () => desk.auto(tool, mode), child: const Icon(Ic.sparkle, size: 21));
  Widget _clear(BuildContext context) => _Tile(label: 'Gỡ hết', onTap: () => desk.clear(tool, mode), child: _icon(context, Ic.arrowCounterClockwise, false));
  bool _set(SliderDef d) => (desk.value(tool.id, d) - d.def).abs() > 1e-6;

  Widget _param(SliderDef d) => switch (desk.missing(tool.id, mode)) {
        final String m => _Note(m),
        _ => SlimSlider(
            key: ValueKey('${tool.id}.${d.id}.${desk.who}'),
            label: d.label,
            value: desk.value(tool.id, d),
            min: d.min,
            max: d.max,
            def: d.def,
            onStart: desk.begin,
            onReset: () => desk.resetSlider(tool.id, d),
            onChanged: (v) => desk.change(tool.id, d.id, v),
          ),
      };

  (Widget, Widget?, List<Widget>) _makeup(BuildContext context) {
    final it = desk.itemOf(tool, mode), s = brush, p = desk.params('makeup');
    final paints = s?.photo?.extras.paints.isNotEmpty ?? false;
    final Widget top, mid;
    if (it == 'brush' && s != null) {
      final b = s.brush, k = b.kind;
      top = Row(children: [
        Expanded(
          child: SlimSlider(
            key: const ValueKey('brush.size'),
            label: 'Cỡ cọ',
            leading: Ic.circle,
            value: b.sizes[k],
            min: 2,
            max: 90,
            def: 2,
            onStart: () => s.setSizing(b.sizes[k]),
            onEnd: () => s.setSizing(null),
            onChanged: (v) {
              s.setBrush(size: v);
              s.setSizing(v);
            },
          ),
        ),
        if (k != PaintStroke.eraser) Expanded(child: SlimSlider(key: const ValueKey('brush.opacity'), label: 'Độ đậm nét', leading: Ic.dropHalf, value: b.opacity[k], min: 5, max: 100, def: 5, onChanged: (v) => s.setBrush(opacity: v))),
      ]);
      mid = Row(children: [
        for (final (i, (name, icon)) in const [('Phấn', Ic.blushBrush), ('Son', Ic.lipstick), ('Kẻ', Ic.pencilSimple), ('Tẩy', Ic.eraser)].indexed) _Style(name, i == k, () => s.setBrush(kind: i), icon: icon),
        if (k != PaintStroke.eraser) ...[
          const SizedBox(width: 6),
          SwatchRow(colors: makeupPalette[const ['blush', 'lip', 'liner'][k]]!, selected: b.colors[k], onPick: (c) => s.setBrush(color: c), onCustom: (c, _) => s.setBrush(color: c)),
        ],
      ]);
    } else {
      final part = makeupPart(it), pal = makeupPalette[it];
      top = _param(tool.sliders.firstWhere((d) => d.id == it));
      final on = (p['makeup.$it'] ?? 0) > 0;
      mid = Row(children: [
        for (final (i, name) in part.styles.indexed) _Style(name, on && (p['makeup.s_$it'] ?? 0).round() == i, () => desk.setMakeup(it, style: i)),
        if (part.styles.isNotEmpty) const SizedBox(width: 6),
        if (pal != null)
          SwatchRow(
            colors: pal,
            selected: on ? makeupColor(p, it) : null,
            onPick: (c) => desk.setMakeup(it, color: c),
            onCustom: (c, live) => desk.setMakeup(it, color: c, live: live),
          ),
      ]);
    }
    return (
      top,
      mid,
      [
        _auto(),
        _line(context),
        if (s != null) _Tile(label: 'Cọ vẽ', on: it == 'brush', dot: paints, onTap: () => desk.pickItem(tool, mode, 'brush'), child: _icon(context, Ic.paintBrush, it == 'brush')),
        for (final d in tool.sliders)
          _Tile(
            label: d.label,
            on: it == d.id,
            dot: _set(d),
            onTap: () => desk.pickItem(tool, mode, d.id),
            child: _icon(context, _makeupIcons[d.id] ?? Ic.paintBrush, it == d.id),
          ),
        if (paints || tool.sliders.any(_set)) ...[_line(context), _clear(context)],
      ]
    );
  }

  (Widget, Widget?, List<Widget>) _shape(BuildContext context) {
    final face = mode == 1, defs = tool.slidersFor(mode), it = desk.itemOf(tool, mode);
    final d = defs.firstWhere((e) => e.id == it, orElse: () => defs.first);
    final looks = face ? faceLooks : bodyLooks, keys = face ? faceShapeKeys : bodyShapeKeys, p = desk.params('shape');
    // Kiểu có sẵn đang khớp đúng các thanh kéo.
    final cur = looks.indexWhere((l) => keys.every((k) => (p['shape.$k'] ?? 0) == (l.$2[k] ?? 0)));
    return (
      _param(d),
      Row(children: [for (final (i, l) in looks.indexed) _Style(l.$1, i == cur, () => desk.setShapeLook(looks, keys, i, mode))]),
      [
        _auto(),
        _line(context),
        for (final e in defs)
          _Tile(
            label: e.label,
            on: e.id == d.id,
            dot: _set(e),
            onTap: () => desk.pickItem(tool, mode, e.id),
            child: _icon(context, Ic.parts[e.id == 'brow' ? 'browShape' : e.id] ?? Ic.person, e.id == d.id, size: 27),
          ),
        if (defs.any(_set)) ...[_line(context), _clear(context)],
      ]
    );
  }
}

/// Ảnh nhiều người: chọn đang chỉnh cho ai.
class PeopleRow extends StatelessWidget {
  const PeopleRow({super.key, required this.people, required this.selected, required this.onPick, this.wide = false});
  final List<BeautyPerson> people;
  final Object? selected;
  final ValueChanged<Object?> onPick;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, all = selected == null;
    void pick(Object? id) {
      HapticFeedback.selectionClick();
      onPick(id);
    }

    return SizedBox(
      height: 50,
      child: ListView(scrollDirection: Axis.horizontal, padding: EdgeInsets.symmetric(horizontal: wide ? 0 : 14), children: [
        for (final (i, p) in people.indexed)
          Semantics(
            button: true,
            selected: p.id == selected,
            label: 'Người ${i + 1}',
            excludeSemantics: true,
            child: GestureDetector(
              key: ValueKey(('nguoi', i)),
              behavior: HitTestBehavior.opaque,
              onTap: () => pick(p.id),
              child: Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Center(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: 44,
                    height: 44,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: p.id == selected ? tk.accent : Colors.transparent, width: 2)),
                    child: AnimatedOpacity(duration: const Duration(milliseconds: 160), opacity: all || p.id == selected ? 1 : .55, child: ClipOval(child: p.face)),
                  ),
                ),
              ),
            ),
          ),
        Center(child: _Style('Tất cả', all, () => pick(null))),
      ]),
    );
  }
}

const _makeupIcons = <String, IconData>{
  'lip': Ic.lipstick,
  'blush': Ic.blushBrush,
  'eye': Ic.eyeshadowPalette,
  'liner': Ic.eyeliner,
  'lash': Ic.eyelashes,
  'brow': Ic.eyebrow,
  'lens': Ic.contactLens,
  'contour': Ic.headSide,
  'glow': Ic.starFour,
  'base': Ic.foundationBottle,
  'bright': Ic.eye,
  'teeth': Ic.teethWhitening,
};

/// Ô chọn: hình trong khung bo góc, tên ở dưới, chấm báo đã chỉnh.
class _Tile extends StatelessWidget {
  const _Tile({required this.label, required this.child, required this.onTap, this.on = false, this.dot = false, this.strong = false, this.busy = false, this.check});
  final String label;
  final Widget child;
  final VoidCallback onTap;
  final bool on, dot, strong, busy;

  /// Công tắc bật / tắt (null = không phải công tắc).
  final bool? check;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final lit = on || strong;
    return Semantics(
      button: true,
      selected: on,
      toggled: check,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: busy ? null : onTap,
        child: SizedBox(
          width: 66,
          height: 80,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Stack(clipBehavior: Clip.none, children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: strong ? tk.accent : on ? tk.accent.withValues(alpha: .16) : tk.sunk,
                  borderRadius: BorderRadius.circular(kRadius),
                  border: Border.all(color: on ? tk.accent : Colors.transparent, width: 1.5),
                ),
                child: IconTheme(
                  data: IconThemeData(color: strong ? tk.onAccent : tk.text),
                  child: busy && strong ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: tk.onAccent)) : child,
                ),
              ),
              if (dot) Positioned(right: -3, top: -3, child: Container(width: 9, height: 9, decoration: BoxDecoration(color: tk.accent, shape: BoxShape.circle, border: Border.all(color: tk.panel, width: 1.5)))),
              if (check != null) Positioned(right: -4, top: -4, child: Icon(check! ? Ic.checkCircleFill : Ic.circle, size: 17, color: check! ? tk.accent : tk.muted)),
            ]),
            const SizedBox(height: 5),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, style: TextStyle(fontSize: 11.5, fontWeight: lit ? FontWeight.w700 : FontWeight.w500, color: lit ? tk.accent : tk.muted))),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Chọn kiểu: chữ gọn, kiểu đang dùng có nền màu nhấn nhạt.
class _Style extends StatelessWidget {
  const _Style(this.label, this.on, this.onTap, {this.icon});
  final String label;
  final bool on;
  final VoidCallback? onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final fg = on ? tk.accent : (onTap == null ? tk.muted.withValues(alpha: .6) : tk.text);
    return Semantics(
      button: true,
      selected: on,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 32,
          margin: const EdgeInsets.only(right: 4),
          padding: const EdgeInsets.symmetric(horizontal: 11),
          alignment: Alignment.center,
          decoration: BoxDecoration(color: on ? tk.accent.withValues(alpha: .16) : Colors.transparent, borderRadius: BorderRadius.circular(kRadius)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 16, color: fg), const SizedBox(width: 5)],
            Text(label, style: TextStyle(fontSize: 13, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: fg)),
          ]),
        ),
      ),
    );
  }
}

/// Ảnh mẫu trong dải Match màu.
class _Shot extends StatelessWidget {
  const _Shot({required this.label, required this.onTap, this.onLongPress, this.image, this.child, this.on = false});
  final String label;
  final VoidCallback? onTap, onLongPress;
  final RgbaImage? image;
  final Widget? child;
  final bool on;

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
        onLongPress: onLongPress,
        child: Center(
          widthFactor: 1,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 56,
            height: 70,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            clipBehavior: Clip.antiAlias,
            alignment: Alignment.center,
            foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: on ? tk.accent : Colors.transparent, width: 2.5)),
            decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
            child: image == null ? child : SizedBox.expand(child: RgbaImageView(image: image, fit: BoxFit.cover)),
          ),
        ),
      ),
    );
  }
}
