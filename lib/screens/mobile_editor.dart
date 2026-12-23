import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../engine/filters.dart';
import '../model/tools.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
import '../widgets/batch_progress.dart';
import '../widgets/common.dart';
import '../widgets/gray_pick.dart';
import '../widgets/photo_stage.dart';
import '../widgets/preset_panel.dart';
import '../widgets/tool_body.dart';

/// Màn chỉnh ảnh trên điện thoại, kiểu Xingtu / Meitu:
/// ảnh chiếm gần hết màn hình; dưới đáy là dải công cụ (biểu tượng tròn) và hàng nhóm.
/// Bấm một công cụ → bảng riêng: một thanh trượt, hàng thông số dạng biểu tượng
/// (mục đầu là "Tự động"), và thanh ✕ Hủy · tên · ✓ Xong.
class MobileEditor extends StatefulWidget {
  const MobileEditor({super.key});

  @override
  State<MobileEditor> createState() => _MobileEditorState();
}

const mobileTabs = [ToolGroup.adjust, ToolGroup.beauty, ToolGroup.color, ToolGroup.correct, ToolGroup.erase, ToolGroup.preset];

const toolIcons = <String, IconData>{
  'norm': Icons.auto_fix_normal,
  'match': Icons.compare,
  'crop': Icons.crop_rotate,
  'frame': Icons.crop_din,
  'text': Icons.text_fields,
  'local': Icons.gradient,
  'skin': Icons.face_retouching_natural,
  'blemish': Icons.healing,
  'makeup': Icons.brush_outlined,
  'shape': Icons.accessibility_new,
  'erase': Icons.cleaning_services_outlined,
  'bokeh': Icons.blur_circular,
  'basic': Icons.tune,
  'curve': Icons.show_chart,
  'mixer': Icons.palette_outlined,
  'grading': Icons.invert_colors,
  'calib': Icons.science_outlined,
  'detail': Icons.details,
  'lens': Icons.camera_outlined,
  'transform': Icons.transform,
  'effects': Icons.blur_on,
};

const paramIcons = <String, IconData>{
  'keep': Icons.wb_twilight,
  'temp': Icons.thermostat,
  'tint': Icons.colorize,
  'exposure': Icons.exposure,
  'contrast': Icons.contrast,
  'highlights': Icons.wb_sunny_outlined,
  'shadows': Icons.nights_stay_outlined,
  'whites': Icons.brightness_high,
  'blacks': Icons.brightness_low,
  'vibrance': Icons.water_drop_outlined,
  'saturation': Icons.water_drop,
  'strength': Icons.tune,
  'keepSkin': Icons.face,
  'angle': Icons.straighten,
  'light': Icons.wb_sunny_outlined,
  'rosy': Icons.favorite_border,
  'warm': Icons.thermostat,
  'smooth': Icons.blur_on,
  'pores': Icons.grain,
  'even': Icons.gradient,
  'sensitivity': Icons.center_focus_weak,
  'eyeBags': Icons.visibility_outlined,
  'wrinkles': Icons.waves,
  'autoAmount': Icons.opacity,
  'natural': Icons.spa_outlined,
  'lip': Icons.favorite_border,
  'gloss': Icons.flare,
  'blush': Icons.circle_outlined,
  'brow': Icons.horizontal_rule,
  'eye': Icons.remove_red_eye_outlined,
  'contour': Icons.architecture,
  'slim': Icons.accessibility_new,
  'waist': Icons.unfold_less,
  'legs': Icons.height,
  'keepBg': Icons.landscape_outlined,
  'face': Icons.face_retouching_natural,
  'jaw': Icons.change_history,
  'eyes': Icons.visibility,
  'grow': Icons.open_in_full,
  'brush': Icons.brush,
  'eraser': Icons.cleaning_services,
  'texture': Icons.texture,
  'clarity': Icons.details,
  'dehaze': Icons.cloud_outlined,
  'sharpen': Icons.change_history,
  'radius': Icons.radio_button_unchecked,
  'size': Icons.border_outer,
  'soft': Icons.blur_linear,
  'round': Icons.rounded_corner,
  'masking': Icons.layers_outlined,
  'feather': Icons.gradient,
  'bgLight': Icons.light_mode_outlined,
  'noise': Icons.grain,
  'colorNoise': Icons.blur_circular,
  'distortion': Icons.panorama_fish_eye,
  'vignette': Icons.vignette,
  'vertical': Icons.swap_vert,
  'horizontal': Icons.swap_horiz,
  'rotate': Icons.rotate_right,
  'scale': Icons.zoom_out_map,
  'midpoint': Icons.adjust,
  'grain': Icons.grain,
  'grainSize': Icons.scatter_plot_outlined,
  'shadowTint': Icons.contrast,
  'redHue': Icons.circle,
  'redSat': Icons.circle_outlined,
  'greenHue': Icons.circle,
  'greenSat': Icons.circle_outlined,
  'blueHue': Icons.circle,
  'blueSat': Icons.circle_outlined,
};

/// Công cụ có bảng đặc biệt (không dùng một thanh trượt chung).
const _customPanels = {'curve', 'mixer', 'grading', 'text'};

/// Công cụ có nút "Tự động".
bool hasAuto(ToolDef t) => const {'norm', 'match', 'crop', 'skin', 'blemish', 'makeup', 'shape', 'bokeh', 'basic', 'detail', 'lens', 'transform'}.contains(t.id);

/// Chiều cao bảng dưới mà ảnh chừa sẵn. Cố định cho mọi công cụ để ảnh không co giãn khi mở bảng;
/// bảng nào cao hơn thì phủ lên phần dưới của ảnh.
const _panelRoom = 232.0;

class _MobileEditorState extends State<MobileEditor> {
  double _panelH = 0;

  Future<void> _export(EditorState s) async {
    if (s.photo == null) return;
    final r = await showModalBottomSheet<_SaveChoice>(context: context, showDragHandle: true, isScrollControlled: true, builder: (_) => const _SaveSheet());
    if (r == null || !mounted) return;
    final dir = await getTemporaryDirectory();
    try {
      if (r == _SaveChoice.all) {
        final (ok, bad) = await s.exportAll(dir.path, onSaved: (p) async {
          await Gal.putImage(p, album: 'Whale Photo');
          await File(p).delete();
        });
        if (mounted) showSereneMessage(context, bad == 0 ? 'Đã lưu $ok ảnh vào album Whale Photo.' : 'Đã lưu $ok ảnh, $bad ảnh không lưu được.');
        return;
      }
      final share = r == _SaveChoice.share;
      final out = '${dir.path}${Platform.pathSeparator}${EditorState.exportName(s.photo!)}.jpg';
      await s.exportCurrent(out, keepPlace: !share);
      if (share) {
        if (!mounted) return;
        final box = context.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(ShareParams(
          files: [XFile(out, mimeType: 'image/jpeg')],
          sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
        ));
      } else {
        await Gal.putImage(out, album: 'Whale Photo');
        await File(out).delete();
        if (mounted) showSereneMessage(context, 'Đã lưu vào album Whale Photo trong Ảnh.');
      }
    } catch (e) {
      if (mounted) showSereneMessage(context, 'Chưa lưu được ảnh: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final m = s.takeMessage();
    if (m != null) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? showSereneMessage(context, m) : null);
    final ph = s.photo;
    final active = s.activeTool == null ? null : toolById(s.activeTool!);

    return PopScope(
      canPop: active == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) s.closeMobileTool(cancel: true);
      },
      child: Scaffold(
        backgroundColor: tk.bg,
        // Bàn phím hiện lên (thêm chữ) không được đẩy ảnh co lại.
        resizeToAvoidBottomInset: false,
        body: Stack(children: [
          SafeArea(
          bottom: false,
          child: Column(children: [
            // Thanh trên: đóng · hoàn tác / làm lại · Lưu.
            SizedBox(
              height: 52,
              // Đang chấm điểm xám: dòng hướng dẫn thay chỗ thanh trên để không che ảnh.
              child: s.grayPicking ? const Padding(padding: EdgeInsets.fromLTRB(12, 2, 12, 4), child: GrayPickBar()) : Row(children: [
                IconButton(
                  tooltip: 'Về trang chủ',
                  onPressed: () {
                    s.closeMobileTool();
                    Navigator.of(context).maybePop();
                  },
                  icon: const Icon(Icons.close),
                ),
                const Spacer(),
                IconButton(tooltip: 'Hoàn tác', onPressed: ph?.undo.isNotEmpty == true ? s.undo : null, icon: const Icon(Icons.undo)),
                IconButton(tooltip: 'Làm lại', onPressed: ph?.redo.isNotEmpty == true ? s.redoEdit : null, icon: const Icon(Icons.redo)),
                const Spacer(),
                PopupMenuButton<String>(
                  tooltip: 'Thêm',
                  enabled: ph != null && active == null,
                  icon: const Icon(Icons.more_horiz),
                  onSelected: (v) => switch (v) {
                    'copy' => s.copySettings(),
                    'paste' => s.pasteSettings(),
                    'all' => s.applyToAll(),
                    'last' => s.useLastLook(),
                    'reset' => s.resetPhoto(),
                    _ => null,
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'copy', child: ListTile(leading: Icon(Icons.copy), title: Text('Sao chép chỉnh sửa'), contentPadding: EdgeInsets.zero)),
                    PopupMenuItem(value: 'paste', enabled: s.clipboard != null, child: const ListTile(leading: Icon(Icons.paste), title: Text('Dán chỉnh sửa'), contentPadding: EdgeInsets.zero)),
                    if (s.lastLook != null) const PopupMenuItem(value: 'last', child: ListTile(leading: Icon(Icons.history), title: Text('Chỉnh như ảnh vừa lưu'), contentPadding: EdgeInsets.zero)),
                    if (s.photos.length > 1)
                      PopupMenuItem(value: 'all', enabled: s.edited, child: ListTile(leading: const Icon(Icons.library_add_check_outlined), title: Text('Áp cho cả ${s.photos.length} ảnh'), contentPadding: EdgeInsets.zero)),
                    const PopupMenuItem(value: 'reset', child: ListTile(leading: Icon(Icons.restart_alt), title: Text('Bỏ mọi chỉnh sửa'), contentPadding: EdgeInsets.zero)),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: tk.accent,
                      foregroundColor: tk.onAccent,
                      minimumSize: const Size(72, 36),
                      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(kRadius))),
                      textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700),
                    ),
                    onPressed: ph == null || s.busy ? null : () => _export(s),
                    child: s.busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Lưu'),
                  ),
                ),
              ]),
            ),
            Expanded(
              child: ClipRect(
                child: LayoutBuilder(builder: (context, c) {
                  final room = math.min(_panelRoom + bottomGap(context), c.maxHeight * .5);
                  return Stack(children: [
                    Positioned.fill(
                      child: PhotoStage(
                        holdToCompare: true,
                        zoomable: true,
                        // Bảng thường: ảnh đứng yên. Bảng cao hơn: ảnh thu êm vừa phần còn trống.
                        inset: EdgeInsets.only(bottom: math.min(math.max(room, _panelH), c.maxHeight * .72)),
                        grayPicking: s.grayPicking,
                        eraseMode: s.eraseActive(desktop: false), textMode: s.textActive(desktop: false), localMode: s.localActive(desktop: false),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                        if (ph != null && !s.eraseActive(desktop: false) && !s.cropping && !s.grayPicking)
                          const Padding(padding: EdgeInsets.fromLTRB(0, 0, 16, 10), child: CompareButton()),
                        MeasureHeight(
                          onChange: (h) {
                            if (mounted && (h - _panelH).abs() > .5) setState(() => _panelH = h);
                          },
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 160),
                            // Bảng cũ đứng yên phía sau cho tới khi bảng mới hiện hẳn, ảnh không lóe qua giữa hai bảng.
                            switchOutCurve: const Interval(0, .01),
                            layoutBuilder: (now, old) => Stack(alignment: Alignment.bottomCenter, children: [...old, if (now != null) now]),
                            child: active == null ? const _ToolPicker(key: ValueKey('picker')) : _ToolPanel(key: ValueKey(active.id), tool: active),
                          ),
                        ),
                      ]),
                    ),
                  ]);
                }),
              ),
            ),
          ]),
          ),
          const BatchProgress(),
        ]),
      ),
    );
  }
}

/// Dải công cụ (biểu tượng tròn cuộn ngang) + hàng nhóm.
class _ToolPicker extends StatelessWidget {
  const _ToolPicker({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final list = toolsIn(s.group);
    final touched = s.photo?.touchedTools ?? const <String>{};
    return Container(
      decoration: BoxDecoration(
        color: tk.panel,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(kRadius)),
        boxShadow: [BoxShadow(color: (tk.isDark ? Colors.black : tk.text).withValues(alpha: .06), blurRadius: 18, offset: const Offset(0, -4))],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (s.photos.length > 1) const _PhotoStrip(),
        if (s.group == ToolGroup.preset)
          const _FilterStrip()
        else
          SizedBox(
            height: 98,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              children: [
                // Một chạm: chuẩn hóa ảnh gốc (cân trắng, phơi sáng, tương phản). Da có công cụ riêng.
                if (s.group == ToolGroup.adjust) ...[
                  _ActionPill(icon: Icons.auto_awesome, label: 'Tự động', filled: true, busy: s.busy, onTap: s.autoAll),
                  Center(child: Container(width: 1, height: 36, margin: const EdgeInsets.symmetric(horizontal: 6), color: tk.border)),
                ],
                for (final t in list)
                  _RoundTool(
                    icon: toolIcons[t.id] ?? Icons.tune,
                    label: t.short,
                    dot: touched.contains(t.id),
                    onTap: () => s.openMobileTool(t),
                  ),
              ],
            ),
          ),
        const _GroupDock(),
        SizedBox(height: bottomGap(context)),
      ]),
    );
  }
}

class _RoundTool extends StatelessWidget {
  const _RoundTool({required this.icon, required this.label, required this.onTap, this.dot = false, this.selected = false, this.size = 50});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool dot, selected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(kRadius),
        child: SizedBox(
          width: size + 22,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Stack(clipBehavior: Clip.none, children: [
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  color: selected ? tk.accent.withValues(alpha: .16) : tk.sunk,
                  shape: BoxShape.circle,
                  border: Border.all(color: selected ? tk.accent : Colors.transparent, width: 1.5),
                ),
                child: Icon(icon, size: size * .44, color: selected ? tk.accent : tk.text),
              ),
              if (dot)
                Positioned(
                  left: size / 2 - 3,
                  bottom: -7,
                  child: Container(width: 6, height: 6, decoration: BoxDecoration(color: tk.accent, shape: BoxShape.circle)),
                ),
            ]),
            const SizedBox(height: 10),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, fontWeight: selected ? FontWeight.w700 : FontWeight.w500, color: selected ? tk.accent : tk.muted)),
          ]),
        ),
      ),
    );
  }
}

/// Bảng của một công cụ: điều khiển riêng → thanh trượt → hàng thông số → ✕ tên ✓.
class _ToolPanel extends StatelessWidget {
  const _ToolPanel({super.key, required this.tool});
  final ToolDef tool;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final t = tool;
    final hue = t.hue.of(context);
    final mode = s.modeFor(t.id);
    final sliders = t.slidersFor(mode);
    final custom = _customPanels.contains(t.id);
    final current = custom ? null : sliders.where((d) => d.id == s.activeParam).firstOrNull ?? sliders.firstOrNull;
    final maxH = MediaQuery.sizeOf(context).height * (custom ? .4 : .28);
    final secondary = t.hasActions && t.secondary != 'Đặt lại' ? t.secondary : null;

    return Container(
      decoration: BoxDecoration(
        color: tk.panel,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(kRadius)),
        boxShadow: [BoxShadow(color: (tk.isDark ? Colors.black : tk.text).withValues(alpha: .06), blurRadius: 18, offset: const Offset(0, -4))],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // Điều khiển riêng của công cụ (kiểu trang điểm, tỉ lệ cắt, đường cong, vòng màu…).
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: ToolBody(tool: t, compact: true, panel: true),
          ),
        ),
        if (current != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: ToolSlider(
              def: current,
              value: s.value(t.id, current),
              hue: hue,
              onStart: s.beginEdit,
              onReset: () => s.resetSlider(t.id, current),
              onChanged: (v) => s.setValue(t.id, current.id, v),
            ),
          ),
        // Hàng thông số: Tự động · nút phụ · từng thanh trượt.
        if (hasAuto(t) || t.id == 'erase' || secondary != null || (!custom && sliders.length > 1)) SizedBox(
          height: 80,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [
              // Nút hành động (Tự động, Xóa…) là viên thuốc, tách khỏi các nút thông số bằng vạch.
              if (hasAuto(t)) _ActionPill(icon: Icons.auto_awesome, label: t.primary, filled: true, busy: s.busy, onTap: () => s.runPrimary(t)),
              if (t.id == 'erase') _ActionPill(icon: Icons.auto_fix_high, label: 'Xóa', filled: true, busy: s.busy, onTap: s.eraseSelection),
              if (secondary != null) _ActionPill(icon: _secondaryIcon(t.id), label: secondary, filled: t.id == 'norm' && s.grayPicking, onTap: () => runSecondary(context, s, t)),
              if ((hasAuto(t) || t.id == 'erase' || secondary != null) && !custom && sliders.length > 1)
                Center(child: Container(width: 1, height: 36, margin: const EdgeInsets.symmetric(horizontal: 8), color: tk.border)),
              if (t.id == 'crop') ...[
                Center(child: Container(width: 1, height: 36, margin: const EdgeInsets.symmetric(horizontal: 8), color: tk.border)),
                for (final (icon, label, on) in [
                  (Icons.rotate_left, 'Xoay trái', () => s.rotateCrop(right: false)),
                  (Icons.rotate_right, 'Xoay phải', () => s.rotateCrop(right: true)),
                  (Icons.flip, 'Lật ngang', s.flipCrop),
                ])
                  _RoundTool(icon: icon, label: label, size: 42, onTap: on),
              ],
              // Chỉ một thông số thì thanh trượt phía trên đã đủ.
              if (!custom && sliders.length > 1)
                for (final d in sliders)
                  _RoundTool(
                    icon: paramIcons[d.id] ?? Icons.tune,
                    label: d.label,
                    size: 42,
                    selected: d.id == current?.id,
                    dot: (s.value(t.id, d) - d.def).abs() > 1e-6,
                    onTap: () => s.setActiveParam(d.id),
                  ),
            ],
          ),
        ),
        Container(
          height: 50,
          decoration: BoxDecoration(border: Border(top: BorderSide(color: tk.border))),
          child: Row(children: [
            IconButton(tooltip: 'Hủy', onPressed: () => s.closeMobileTool(cancel: true), icon: const Icon(Icons.close)),
            Expanded(
              child: Center(
                child: t.modes.isEmpty
                    ? Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))
                    : FittedBox(fit: BoxFit.scaleDown, child: ModeToggle(labels: [for (final m in t.modes) m.label], selected: mode, onSelect: (m) => s.setMode(t.id, m))),
              ),
            ),
            IconButton(tooltip: 'Xong', onPressed: s.closeMobileTool, icon: Icon(Icons.check, color: tk.accent)),
          ]),
        ),
        SizedBox(height: bottomGap(context)),
      ]),
    );
  }

  IconData _secondaryIcon(String id) => switch (id) {
        'norm' => Icons.colorize,
        'match' => Icons.add_photo_alternate_outlined,
        'blemish' => Icons.brush,
        'makeup' => Icons.cleaning_services_outlined,
        'erase' => Icons.deselect,
        _ => Icons.restart_alt,
      };
}

enum _SaveChoice { save, share, all }

/// Bảng lưu ảnh: chọn kích cỡ + chất lượng (nhớ cho lần sau), rồi Lưu vào Ảnh / Chia sẻ / Lưu cả lô.
class _SaveSheet extends StatelessWidget {
  const _SaveSheet();

  static const sizes = [(0, 'Gốc'), (4096, '4K'), (2048, '2048'), (1080, '1080')];
  static const qualities = [(95, 'Cao nhất'), (85, 'Nhẹ hơn')];

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final label = TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tk.muted);
    Widget chips(List<(int, String)> items, bool Function(int v) on, ValueChanged<int> pick) => Wrap(spacing: 8, children: [
          for (final (v, name) in items)
            ChoiceChip(
              label: Text(name),
              selected: on(v),
              onSelected: (_) => pick(v),
              selectedColor: tk.accent.withValues(alpha: .18),
              side: BorderSide(color: on(v) ? tk.accent : tk.border),
              showCheckmark: false,
            ),
        ]);
    final n = s.photos.length;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Lưu ảnh', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 14),
          Text('Kích cỡ (cạnh dài)', style: label),
          const SizedBox(height: 6),
          chips(sizes, (v) => v == s.saveEdge, (v) => s.setSaveOptions(edge: v)),
          const SizedBox(height: 12),
          Text('Chất lượng', style: label),
          const SizedBox(height: 6),
          chips(qualities, (v) => (s.saveQuality >= 90) == (v >= 90), (v) => s.setSaveOptions(quality: v)),
          const SizedBox(height: 18),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size.fromHeight(48)),
                onPressed: () => Navigator.pop(context, _SaveChoice.save),
                icon: const Icon(Icons.download),
                label: const Text('Lưu vào Ảnh'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: tk.text, side: BorderSide(color: tk.border), minimumSize: const Size.fromHeight(48)),
                onPressed: () => Navigator.pop(context, _SaveChoice.share),
                icon: const Icon(Icons.ios_share),
                label: const Text('Chia sẻ'),
              ),
            ),
          ]),
          const SizedBox(height: 8),
          Text('Ảnh lưu giữ ngày chụp và vị trí. Ảnh chia sẻ bỏ vị trí.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: tk.muted)),
          if (n > 1) TextButton(onPressed: () => Navigator.pop(context, _SaveChoice.all), child: Text('Lưu cả $n ảnh vào Ảnh')),
        ]),
      ),
    );
  }
}

/// Dải ảnh nhỏ khi mở nhiều ảnh: chạm để chuyển ảnh.
class _PhotoStrip extends StatelessWidget {
  const _PhotoStrip();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    return SizedBox(
      height: 60,
      child: Row(children: [
        Expanded(child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        itemCount: s.photos.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (_, i) {
          final ph = s.photos[i];
          final im = ph.thumb;
          final sel = i == s.current;
          return Semantics(
            button: true,
            selected: sel,
            label: 'Ảnh ${i + 1}',
            child: GestureDetector(
              onTap: () => s.open(i),
              child: Container(
                width: 48,
                decoration: BoxDecoration(
                  color: tk.sunk,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: sel ? tk.accent : Colors.transparent, width: 2),
                ),
                clipBehavior: Clip.antiAlias,
                child: im == null ? (ph.error == null ? null : Icon(Icons.broken_image_outlined, size: 18, color: tk.muted)) : RgbaImageView(image: im, fit: BoxFit.cover),
              ),
            ),
          );
        },
        )),
        if (s.edited)
          Padding(
            padding: const EdgeInsets.only(right: 8, top: 4),
            child: TextButton.icon(onPressed: s.applyToAll, icon: const Icon(Icons.library_add_check_outlined, size: 18), label: Text('Áp cả ${s.photos.length}')),
          ),
      ]),
    );
  }
}

/// Bộ lọc kiểu Xingtu: dải ảnh xem trước, chạm để áp, thanh độ đậm; nút mở Preset & LUT của bạn.
class _FilterStrip extends StatelessWidget {
  const _FilterStrip();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    s.ensureFilterPreviews();
    final thumbs = s.filterPreviews;
    final sel = s.filterIndex;
    final amount = s.photo?.params['preset.amount'] ?? 100;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        height: 40,
        child: Row(children: [
          const SizedBox(width: 16),
          Expanded(
            child: sel > 0 || s.photo?.extras.lut != null
                ? SliderTheme(
                    data: SliderTheme.of(context).copyWith(trackHeight: 3),
                    child: Slider(
                      value: amount.clamp(0, 100),
                      max: 100,
                      onChangeStart: (_) => s.beginEdit(),
                      onChanged: (v) => s.setValue('preset', 'amount', v),
                    ),
                  )
                : Text('Chọn một bộ lọc', style: TextStyle(fontSize: 12.5, color: tk.muted)),
          ),
          if (sel > 0 || s.photo?.extras.lut != null) SizedBox(width: 34, child: Text('${amount.round()}', style: TextStyle(fontSize: 12.5, color: tk.muted))),
          TextButton.icon(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (_) => const SafeArea(child: Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 16), child: SingleChildScrollView(child: PresetPanel(compact: true)))),
            ),
            icon: const Icon(Icons.layers_outlined, size: 18),
            label: const Text('Preset & .cube'),
          ),
          const SizedBox(width: 6),
        ]),
      ),
      SizedBox(
        height: 104,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          itemCount: filters.length,
          itemBuilder: (_, i) {
            final f = filters[i];
            final on = i == sel;
            final newGroup = i > 0 && (i == 1 || filters[i - 1].group != f.group);
            return Padding(
              padding: EdgeInsets.only(left: newGroup ? 10 : 3, right: 3),
              child: Semantics(
                button: true,
                selected: on,
                label: 'Bộ lọc ${f.name}',
                child: GestureDetector(
                  onTap: () => on && i > 0 ? null : s.applyFilter(i),
                  child: SizedBox(
                    width: 66,
                    child: Column(children: [
                      Container(
                        width: 66,
                        height: 74,
                        decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(8), border: Border.all(color: on ? tk.accent : Colors.transparent, width: 2)),
                        clipBehavior: Clip.antiAlias,
                        child: thumbs == null || i >= thumbs.length ? null : RgbaImageView(image: thumbs[i], fit: BoxFit.cover),
                      ),
                      const SizedBox(height: 5),
                      Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? tk.accent : tk.muted)),
                    ]),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ]);
  }
}

const _groupIcons = {
  ToolGroup.adjust: Icons.crop_rotate,
  ToolGroup.beauty: Icons.face_retouching_natural,
  ToolGroup.color: Icons.palette_outlined,
  ToolGroup.correct: Icons.tune,
  ToolGroup.erase: Icons.auto_fix_high,
  ToolGroup.preset: Icons.filter_vintage_outlined,
};

/// Thanh nhóm nổi bo tròn, viên chọn trượt theo nhóm đang mở (giống dock của Whale check-in).
class _GroupDock extends StatelessWidget {
  const _GroupDock();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final sel = mobileTabs.indexOf(s.group);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Container(
        height: 62,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: tk.panel,
          borderRadius: BorderRadius.circular(kRadius),
          border: Border.all(color: tk.border),
          boxShadow: [BoxShadow(color: (tk.isDark ? Colors.black : tk.text).withValues(alpha: .1), blurRadius: 16, offset: const Offset(0, 6))],
        ),
        child: LayoutBuilder(builder: (context, c) {
          final w = c.maxWidth / mobileTabs.length;
          return Stack(children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              left: w * sel,
              top: 0,
              bottom: 0,
              width: w,
              child: Container(decoration: BoxDecoration(color: tk.accent.withValues(alpha: tk.isDark ? .22 : .15), borderRadius: BorderRadius.circular(kRadius))),
            ),
            Row(children: [
              for (final g in mobileTabs)
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: s.group == g,
                    label: g.label,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => s.setGroup(g),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Icon(_groupIcons[g], size: 21, color: s.group == g ? tk.accent : tk.muted),
                        const SizedBox(height: 2),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(g.label, maxLines: 1, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: s.group == g ? tk.accent : tk.muted)),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
            ]),
          ]);
        }),
      ),
    );
  }
}

/// Nút hành động dạng viên thuốc: "Tự động" tô màu nhấn, nút phụ chỉ có viền.
class _ActionPill extends StatelessWidget {
  const _ActionPill({required this.icon, required this.label, required this.onTap, this.filled = false, this.busy = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool filled, busy;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final fg = filled ? tk.onAccent : tk.text;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Material(
          color: filled ? tk.accent : Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: filled ? BorderSide.none : BorderSide(color: tk.border, width: 1.2)),
          child: InkWell(
            customBorder: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(kRadius))),
            onTap: busy ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                busy && filled
                    ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
                    : Icon(icon, size: 18, color: filled ? fg : tk.accent),
                const SizedBox(width: 7),
                Text(label, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: fg)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
