import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../engine/ai/makeup.dart';
import '../engine/ai/reshape.dart';
import '../engine/pipeline.dart';
import '../model/tools.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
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
    final (Widget top, Widget? mid, List<Widget> items) = switch (t.id) {
      'blemish' => _blemish(s),
      'makeup' => _makeup(s),
      'shape' => _shape(s),
      _ => _match(s),
    };
    if (widget.wide) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 4, children: items),
        if (mid != null) ...[const SizedBox(height: 6), SingleChildScrollView(scrollDirection: Axis.horizontal, child: mid)],
        top,
      ]);
    }
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 6),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: top),
      if (mid != null) SizedBox(height: 42, child: SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 14), child: mid)),
      SizedBox(height: 82, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: items)),
    ]);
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

  /// Mục cần thấy mặt / dáng người mà ảnh không có: nói thẳng ở chỗ thanh kéo.
  Widget? _missing(EditorState s, {bool body = false}) {
    final a = s.photo?.ai;
    if (s.photo == null || a == null || (body ? a.pose != null : a.hasFace)) return null;
    return SizedBox(
      height: 40,
      child: Center(child: Text(body ? 'Không thấy dáng người trong ảnh' : 'Không thấy khuôn mặt nhìn rõ trong ảnh', style: TextStyle(fontSize: 12.5, color: context.tk.muted))),
    );
  }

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

  // ── Trang điểm ──
  (Widget, Widget?, List<Widget>) _makeup(EditorState s) {
    final it = s.itemOf(t);
    final paints = s.photo?.extras.paints.isNotEmpty ?? false;
    final Widget top, mid;
    if (it == 'brush') {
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
      top = _missing(s) ?? _param(s, t.sliders.firstWhere((d) => d.id == it));
      final on = (s.photo?.params['makeup.$it'] ?? 0) > 0;
      mid = Row(children: [
        for (final (i, name) in part.styles.indexed) _Style(name, on && s.styleOf(it) == i, () => s.setMakeup(it, style: i)),
        if (part.styles.isNotEmpty) const SizedBox(width: 6),
        if (pal != null)
          SwatchRow(
            colors: pal,
            selected: on ? s.colorOf(it) : null,
            onPick: (c) => s.setMakeup(it, color: c),
            onCustom: (c, live) => s.setMakeup(it, color: c, live: live),
          ),
      ]);
    }
    return (
      top,
      mid,
      [
        _auto(s),
        _line,
        _Tile(label: 'Cọ vẽ', on: it == 'brush', dot: paints, onTap: () => s.pickItem(t, 'brush'), child: _icon(Ic.paintBrush, it == 'brush')),
        for (final d in t.sliders)
          _Tile(
            label: d.label,
            on: it == d.id,
            dot: _set(s, d),
            onTap: () => s.pickItem(t, d.id),
            child: _icon(_makeupIcons[d.id] ?? Ic.paintBrush, it == d.id),
          ),
        if (paints || t.sliders.any((e) => _set(s, e))) ...[_line, _Tile(label: 'Gỡ hết', onTap: () => s.resetTool(t), child: _icon(Ic.arrowCounterClockwise, false))],
      ]
    );
  }

  // ── Nắn dáng ──
  (Widget, Widget?, List<Widget>) _shape(EditorState s) {
    final face = s.modeFor(t.id) == 1, defs = t.slidersFor(s.modeFor(t.id)), it = s.itemOf(t);
    final d = defs.firstWhere((e) => e.id == it, orElse: () => defs.first);
    final looks = face ? faceLooks : bodyLooks, keys = face ? faceShapeKeys : bodyShapeKeys, cur = s.lookOf(looks, keys);
    return (
      _missing(s, body: !face) ?? _param(s, d),
      Row(children: [for (final (i, l) in looks.indexed) _Style(l.$1, i == cur, () => s.setShapeLook(looks, keys, i))]),
      [
        _auto(s),
        _line,
        for (final e in defs)
          _Tile(
            label: e.label,
            on: e.id == d.id,
            dot: _set(s, e),
            onTap: () => s.pickItem(t, e.id),
            child: _icon(Ic.parts[e.id == 'brow' ? 'browShape' : e.id] ?? Ic.person, e.id == d.id, size: 27),
          ),
        if (defs.any((e) => _set(s, e))) ...[_line, _Tile(label: 'Gỡ hết', onTap: () => s.resetTool(t), child: _icon(Ic.arrowCounterClockwise, false))],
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
