import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../engine/frame.dart';
import '../engine/pipeline.dart';
import '../model/tools.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'crop_overlay.dart';
import 'text_layer.dart';

/// Nút phụ (bên phải) của từng công cụ: chấm điểm xám, chọn ảnh mẫu, bỏ chọn, tô vùng, đặt lại.
Future<void> runSecondary(BuildContext context, EditorState s, ToolDef t) async {
  switch (t.id) {
    case 'norm':
      s.grayPicking ? s.stopGrayPick() : await s.startGrayPick();
    case 'match':
      final r = await FilePicker.platform.pickFiles(type: FileType.image, allowCompression: false);
      final path = r?.files.single.path;
      if (path != null) await s.setReference(path);
    case 'preset':
      break;
    case 'erase':
      s.clearSelection();
    case 'blemish':
      // Tô tay vùng cần xóa: chuyển sang công cụ Xóa vật, chế độ cọ nhỏ.
      s.openBrushFor('blemish');
    default:
      s.resetTool(t);
  }
}


/// Nội dung của một công cụ đang mở: nút hành động, điều khiển riêng, thanh trượt.
/// Dùng chung cho panel Windows và bảng chỉnh trên mobile.
class ToolBody extends StatefulWidget {
  const ToolBody({super.key, required this.tool, this.compact = false, this.panel = false});
  final ToolDef tool;
  final bool compact;

  /// Bảng công cụ kiểu điện thoại: chỉ phần điều khiển riêng (nút và thanh trượt do bảng lo).
  final bool panel;

  @override
  State<ToolBody> createState() => _ToolBodyState();
}

class _ToolBodyState extends State<ToolBody> {
  int _channel = 0, _mixColor = 1, _part = 0;

  ToolDef get t => widget.tool;

  Future<void> _secondary(EditorState s) => runSecondary(context, s, t);

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final hue = t.hue.of(context);
    final mode = s.modeFor(t.id);
    final gap = widget.compact ? 10.0 : 14.0;

    if (widget.panel) {
      final kids = <Widget>[
        if (t.isAI && t.group != ToolGroup.adjust && t.id != 'erase') _aiStatus(s, tk),
        ..._extras(context, s, hue, mode),
        if (t.id == 'mixer' || t.id == 'grading') ..._sliders(s, hue, mode),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [for (var i = 0; i < kids.length; i++) ...[if (i > 0) const SizedBox(height: 10), kids[i]]],
      );
    }
    final children = <Widget>[
      if (!widget.compact) Text(t.desc, style: TextStyle(fontSize: 12.5, height: 1.5, color: tk.muted)),
      if (t.hasActions) ToolActions(tool: t, height: widget.compact ? 44 : 40, onPrimary: () => s.runPrimary(t), onSecondary: () => _secondary(s)),
      if (t.isAI && t.group != ToolGroup.adjust && t.id != 'erase') _aiStatus(s, tk),
      ..._extras(context, s, hue, mode),
      ..._sliders(s, hue, mode),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [for (var i = 0; i < children.length; i++) ...[if (i > 0) SizedBox(height: gap), children[i]]],
    );
  }

  List<Widget> _sliders(EditorState s, Color hue, int mode) {
    if (t.id == 'mixer') {
      final ph = s.photo;
      final band = ph?.extras.mixer[_mixColor] ?? [0.0, 0.0, 0.0];
      return [
        for (var k = 0; k < 3; k++)
          ToolSlider(
            def: t.sliders[k],
            value: band[k],
            hue: hue,
            onStart: s.beginEdit,
            onReset: () => s.updateExtras((x) => x.mixer[_mixColor][k] = 0),
            onChanged: (v) => s.updateExtras((x) => x.mixer[_mixColor][k] = v, record: false),
          ),
      ];
    }
    return [
      for (final d in t.slidersFor(mode))
        ToolSlider(
          def: d,
          value: s.value(t.id, d),
          hue: hue,
          onStart: s.beginEdit,
          onReset: () => s.resetSlider(t.id, d),
          onChanged: (v) => s.setValue(t.id, d.id, v),
        ),
    ];
  }

  Widget _aiStatus(EditorState s, SereneTokens tk) {
    final ph = s.photo;
    final a = ph?.ai;
    String text;
    if (ph == null) {
      text = 'Mở ảnh để tìm khuôn mặt.';
    } else if (ph.analyzing || a == null) {
      text = 'Đang tìm khuôn mặt và dáng người…';
    } else if (a.problem != null && !a.hasFace) {
      text = t.id == 'skin' ? 'Chưa dò được mặt, app tìm da theo màu. (${a.problem})' : 'Bộ tìm khuôn mặt chưa chạy được: ${a.problem}. Bấm Tự động để thử lại.';
    } else {
      final f = a.faces.length;
      text = f == 0 && a.pose == null
          ? (t.id == 'skin' ? 'Không thấy khuôn mặt, app tìm da theo màu.' : 'Không thấy khuôn mặt nhìn rõ trong ảnh nên mục này không có tác dụng.')
          : [if (f > 0) 'Thấy $f khuôn mặt', if (a.pose != null) 'thấy dáng người'].join(', ');
    }
    return Row(children: [
      if (ph != null && (ph.analyzing || a == null)) ...[
        const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: 8),
      ],
      Expanded(child: Text(text, maxLines: widget.panel ? 2 : null, overflow: widget.panel ? TextOverflow.ellipsis : null, style: TextStyle(fontSize: 12, color: tk.muted))),
    ]);
  }

  double _pv(EditorState s, String k, [double d = 0]) => s.photo?.params[k] ?? d;

  /// Bảng điện thoại: các lựa chọn nằm một hàng vuốt ngang, để bảng thấp và ít che ảnh.
  Widget _wrap(List<Widget> chips) => widget.panel
      ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [for (final c in chips) Padding(padding: const EdgeInsets.only(right: 6), child: c)]))
      : Wrap(spacing: 6, runSpacing: 6, children: chips);

  List<Widget> _extras(BuildContext context, EditorState s, Color hue, int mode) {
    final tk = context.tk;
    switch (t.id) {
      case 'norm':
        final l = s.light;
        if (widget.panel) {
          return [
            if (l != null && !s.grayPicking)
              Row(children: [
                Container(width: 16, height: 16, decoration: const BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [Color(0xFFFFF6E2), Color(0xFFF1C983)]))),
                const SizedBox(width: 8),
                Expanded(child: Text('Ánh sáng ≈ ${l.kelvin}K · ${l.description}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: tk.muted))),
              ]),
          ];
        }
        return [
          if (l != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: tk.border)),
              child: Row(children: [
                Container(width: 34, height: 34, decoration: const BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [Color(0xFFFFF6E2), Color(0xFFF1C983)]))),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text.rich(TextSpan(children: [TextSpan(text: 'Ánh sáng ≈ ${l.kelvin}K', style: const TextStyle(fontWeight: FontWeight.w700)), TextSpan(text: ' · ${l.description}')]), style: const TextStyle(fontSize: 12.5)),
                    Text('Nhận diện theo vùng sáng trung tính · tin cậy ${(l.confidence * 100).round()}%', style: TextStyle(fontSize: 11.5, color: tk.muted)),
                  ]),
                ),
              ]),
            ),
        ];
      case 'match':
        return [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: tk.border)),
            child: Row(children: [
              Container(
                width: 48,
                height: 60,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(6)),
                child: s.reference == null ? Icon(Icons.image_outlined, color: tk.muted) : RgbaImageView(image: s.reference, fit: BoxFit.cover),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(s.referenceName ?? 'Chưa có ảnh mẫu. Bấm "Chọn ảnh mẫu" hoặc kéo ảnh vào đây.', style: TextStyle(fontSize: 12.5, color: tk.muted))),
            ]),
          ),
        ];
      case 'crop':
        final ratio = _pv(s, 'crop.ratio').round(), free = s.photo?.params.containsKey('crop.r') ?? false;
        final sel = ratio > 0 ? ratio : (free ? 0 : -1);
        final chips = [
          for (final (i, label) in const [(-1, 'Cả ảnh'), (0, 'Tự do'), (1, '1:1'), (2, '4:5'), (6, '3:4'), (3, '2:3'), (4, '9:16'), (9, '5:4'), (7, '4:3'), (8, '3:2'), (5, '16:9')])
            PickChip(label: label, selected: i == sel, onTap: () => s.setCropRatio(i)),
        ];
        return [
          _wrap(chips),
          if (!widget.panel) Row(children: [
            for (final (i, (icon, label, on)) in [
              (Icons.rotate_left, 'Xoay trái', () => s.rotateCrop(right: false)),
              (Icons.rotate_right, 'Xoay phải', () => s.rotateCrop(right: true)),
              (Icons.flip, 'Lật ngang', s.flipCrop),
            ].indexed) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: tk.text, side: BorderSide(color: tk.border), minimumSize: const Size.fromHeight(40), padding: const EdgeInsets.symmetric(horizontal: 6)),
                  onPressed: on,
                  icon: Icon(icon, size: 16),
                  label: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, style: const TextStyle(fontSize: 12.5))),
                ),
              ),
            ],
          ]),
        ];
      case 'text':
        final cur = s.currentText;
        Future<void> input({String initial = ''}) async {
          final ctrl = TextEditingController(text: initial);
          final v = await showDialog<String>(
            context: context,
            builder: (c) => AlertDialog(
              title: Text(initial.isEmpty ? 'Thêm chữ' : 'Sửa chữ'),
              content: TextField(controller: ctrl, autofocus: true, maxLines: 3, minLines: 1, textCapitalization: TextCapitalization.sentences),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Hủy')),
                FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Xong')),
              ],
            ),
          );
          if (v == null || v.trim().isEmpty) return;
          if (initial.isEmpty) {
            s.addText(v);
          } else {
            s.editText((t) => t.text = v.trim());
          }
        }

        final btn = OutlinedButton.styleFrom(foregroundColor: tk.text, side: BorderSide(color: tk.border), minimumSize: const Size.fromHeight(38), padding: const EdgeInsets.symmetric(horizontal: 8));
        return [
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size.fromHeight(38)),
                onPressed: () => input(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Thêm chữ'),
              ),
            ),
            if (cur != null) ...[
              const SizedBox(width: 6),
              Expanded(child: OutlinedButton.icon(style: btn, onPressed: () => input(initial: cur.text), icon: const Icon(Icons.edit, size: 16), label: const Text('Sửa'))),
              const SizedBox(width: 6),
              Expanded(child: OutlinedButton.icon(style: btn, onPressed: s.removeText, icon: const Icon(Icons.delete_outline, size: 16), label: const Text('Xóa'))),
            ],
          ]),
          if (cur == null)
            Text((s.photo?.extras.texts.isEmpty ?? true) ? 'Bấm Thêm chữ, rồi kéo chữ trên ảnh để đặt chỗ.' : 'Chạm vào chữ trên ảnh để chọn và sửa.',
                style: TextStyle(fontSize: 12.5, color: tk.muted))
          else ...[
            _wrap([
              for (final (i, name) in textFontNames.indexed) PickChip(label: name, selected: cur.font == i, onTap: () => s.editText((t) => t.font = i)),
            ]),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final c in textColors)
                GestureDetector(
                  onTap: () => s.editText((t) => t.color = c),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: cur.color == c ? tk.accent : tk.border, width: cur.color == c ? 3 : 1)),
                  ),
                ),
              PickChip(label: 'Nền chữ', selected: cur.box, onTap: () => s.editText((t) => t.box = !t.box)),
            ]),
            Row(children: [
              Text('Cỡ chữ', style: TextStyle(fontSize: 13, color: tk.muted)),
              Expanded(
                child: Slider(
                  value: cur.size.clamp(.02, .25),
                  min: .02,
                  max: .25,
                  onChangeStart: (_) => s.beginEdit(),
                  onChanged: (v) => s.editText((t) => t.size = v, record: false),
                ),
              ),
            ]),
          ],
        ];
      case 'local':
        return [
          _wrap([
            PickChip(label: 'Chuyển thẳng', selected: _pv(s, 'local.shape') < 1, onTap: () => s.setValue('local', 'shape', 0, record: true)),
            PickChip(label: 'Vùng tròn', selected: _pv(s, 'local.shape') >= 1, onTap: () => s.setValue('local', 'shape', 1, record: true)),
            PickChip(label: 'Đảo vùng', selected: _pv(s, 'local.invert') >= 1, onTap: () => s.setValue('local', 'invert', _pv(s, 'local.invert') >= 1 ? 0 : 1, record: true)),
          ]),
          Text('Chạm hoặc kéo trên ảnh để đặt vùng.', style: TextStyle(fontSize: 12.5, color: tk.muted)),
        ];
      case 'frame':
        return [
          _wrap([
            for (final (i, r) in frameRatioNames.indexed)
              PickChip(label: r, selected: i == _pv(s, 'frame.ratio').round(), onTap: () => s.setValue('frame', 'ratio', i.toDouble(), record: true)),
          ]),
          _wrap([
            for (final (i, name) in frameColorNames.indexed)
              PickChip(label: name, selected: i == _pv(s, 'frame.color').round(), onTap: () => s.setValue('frame', 'color', i.toDouble(), record: true)),
          ]),
        ];
      case 'erase':
        final hint = switch (mode) {
          _ when s.selecting => 'Đang tìm vật…',
          0 => widget.panel ? 'Chạm hoặc khoanh quanh vật, chọn được nhiều vật.' : 'Chạm vào vật, hoặc khoanh quanh vật. Chạm lại để bỏ chọn; chọn được nhiều vật.',
          1 => 'Kéo cọ tô lên vật cần xóa (hợp với dây điện, vết bẩn).',
          _ => 'Kéo để tẩy bớt phần đã tô.',
        };
        return [
          if (!(widget.panel && (s.hasPick || s.canEraseAgain) && mode == 0 && !s.selecting)) Text(hint, style: TextStyle(fontSize: 12.5, height: 1.4, color: tk.muted)),
          if (mode == 0 && s.hasPick)
            _wrap([
              PickChip(label: 'Hẹp hơn', selected: false, enabled: s.canPickNarrower, onTap: s.pickNarrower),
              PickChip(label: 'Rộng hơn', selected: false, enabled: s.canPickWider, onTap: s.pickWider),
              PickChip(label: 'Bỏ lần chọn này', selected: false, onTap: s.dropPick),
            ]),
          if (s.canEraseAgain && !s.hasPick)
            _wrap([PickChip(label: 'Chưa ưng? Vẽ lại kiểu khác', selected: false, onTap: s.eraseAgain)]),
        ];
      case 'blemish':
        return [
          _wrap([
            for (final (k, label) in const [('acne', 'Mụn'), ('marks', 'Vết thâm'), ('red', 'Đốm đỏ')])
              PickChip(label: label, hue: hue, selected: _pv(s, 'blemish.$k', 1) > 0, onTap: () => s.setValue('blemish', k, _pv(s, 'blemish.$k', 1) > 0 ? 0 : 1, record: true)),
            PickChip(label: 'Tự xóa khuyết điểm', hue: hue, selected: _pv(s, 'blemish.auto') > 0, onTap: () => s.setValue('blemish', 'auto', _pv(s, 'blemish.auto') > 0 ? 0 : 1, record: true)),
          ]),
        ];
      case 'makeup':
        if (mode == 0) {
          return [
            _wrap([
              for (final (i, (n, c)) in const [('Tự nhiên', 0xFFC98A7A), ('Trong veo', 0xFFE3A2A6), ('Cô dâu', 0xFFC4566A), ('Tiệc tối', 0xFF8E2F45)].indexed)
                PickChip(label: n, swatch: Color(c), hue: hue, selected: s.photo?.params['makeup.look']?.round() == i, onTap: () => s.setValue('makeup', 'look', i.toDouble(), record: true)),
            ]),
          ];
        }
        return [
          Text('Chọn màu cho', style: TextStyle(fontSize: 12, color: tk.muted)),
          _wrap([for (final (i, n) in ['Son môi', 'Má hồng', 'Phấn mắt'].indexed) PickChip(label: n, selected: i == _part, onTap: () => setState(() => _part = i))]),
          Row(children: [
            for (final (i, (n, c)) in const [('Đỏ gạch', 0xFFA8453A), ('Hồng đất', 0xFFB8676B), ('Cam đào', 0xFFD98A6C), ('Đỏ rượu', 0xFF7E2D3C), ('Nude', 0xFFC79C86)].indexed)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Tooltip(
                  message: n,
                  child: GestureDetector(
                    onTap: () => s.setValue('makeup', 'c_${const ['lip', 'blush', 'eye'][_part]}', i.toDouble(), record: true),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: Color(c),
                        shape: BoxShape.circle,
                        border: i == _pv(s, 'makeup.c_${const ['lip', 'blush', 'eye'][_part]}', 1).round() ? Border.all(color: tk.text, width: 2) : null,
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ];
      case 'curve':
        final channels = [('RGB', tk.text), ('Đỏ', const Color(0xFFD64A3B)), ('Lục', const Color(0xFF4F9A45)), ('Lam', const Color(0xFF4A74D0))];
        final x = s.photo?.extras;
        final pts = switch (_channel) {
          1 => x?.curveR,
          2 => x?.curveG,
          3 => x?.curveB,
          _ => x?.curveRgb,
        } ?? Extras.identityCurve();
        void setCurve(Extras e, List<List<double>> p) {
          switch (_channel) {
            case 1:
              e.curveR = p;
            case 2:
              e.curveG = p;
            case 3:
              e.curveB = p;
            default:
              e.curveRgb = p;
          }
        }
        return [
          Row(children: [
            for (final (i, (n, c)) in channels.indexed) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(child: PickChip(label: n, swatch: MediaQuery.sizeOf(context).width < 350 ? null : c, selected: i == _channel, onTap: () => setState(() => _channel = i))),
            ],
          ]),
          AspectRatio(
            aspectRatio: widget.panel ? 2.05 : (widget.compact ? 1.35 : 1),
            child: _CurveEditor(
              points: pts,
              color: channels[_channel].$2,
              histogram: s.photo?.rendered,
              onStart: s.beginEdit,
              onChanged: (p) => s.updateExtras((e) => setCurve(e, p), record: false),
            ),
          ),
          Row(children: [
            Expanded(child: Text(widget.panel ? 'Chạm để thêm điểm, chạm đúp để xóa.' : 'Chạm vào đường cong để thêm điểm và kéo. Kéo điểm ra ngoài khung hoặc chạm đúp để xóa.', style: TextStyle(fontSize: 12, height: 1.4, color: tk.muted))),
            TextButton(onPressed: () => s.updateExtras((e) => setCurve(e, Extras.identityCurve())), child: const Text('Đặt lại')),
          ]),
        ];
      case 'mixer':
        const colors = [0xFFD64A3B, 0xFFE58A3A, 0xFFE3C14B, 0xFF5AA04A, 0xFF3FB0A8, 0xFF4A74D0, 0xFF8A5BC8, 0xFFC85AA8];
        const names = ['Đỏ', 'Cam', 'Vàng', 'Lục', 'Xanh ngọc', 'Lam', 'Tím', 'Hồng tím'];
        return [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            for (var i = 0; i < 8; i++)
              Tooltip(
                message: names[i],
                child: GestureDetector(
                  onTap: () => setState(() => _mixColor = i),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(color: Color(colors[i]), shape: BoxShape.circle, border: i == _mixColor ? Border.all(color: tk.text, width: 2.5) : null),
                  ),
                ),
              ),
          ]),
        ];
      case 'grading':
        final g = s.photo?.extras.grading ?? List.generate(3, (_) => [0.0, 0.0]);
        return [
          Row(children: [
            for (final (i, n) in ['Vùng tối', 'Trung tính', 'Vùng sáng'].indexed)
              Expanded(
                child: Column(children: [
                  _ColorWheel(size: widget.compact ? 72 : 84, hueDeg: g[i][0], amount: g[i][1], onStart: s.beginEdit, onChanged: (h, a) => s.updateExtras((x) => x.grading[i] = [h, a], record: false)),
                  const SizedBox(height: 4),
                  Text(n, style: const TextStyle(fontSize: 12)),
                ]),
              ),
          ]),
        ];
      case 'lens':
        return [
          Text('Méo hình: kéo sang phải để sửa méo phình (góc rộng), sang trái để sửa méo gối (tele).', style: TextStyle(fontSize: 12, height: 1.45, color: tk.muted)),
        ];
      case 'transform':
        return [
          Row(children: [
            for (final (i, n) in ['Ngang', 'Dọc', 'Đầy đủ'].indexed) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: tk.text, side: BorderSide(color: tk.border), padding: EdgeInsets.zero, minimumSize: const Size.fromHeight(34)),
                  onPressed: () => s.autoUpright(i + 1),
                  child: Text(n, style: const TextStyle(fontSize: 12)),
                ),
              ),
            ],
          ]),
        ];
      default:
        return const [];
    }
  }
}

/// Khung đường cong: chạm để thêm điểm, kéo điểm, kéo ra ngoài để xóa.
class _CurveEditor extends StatefulWidget {
  const _CurveEditor({required this.points, required this.color, required this.onStart, required this.onChanged, this.histogram});
  final List<List<double>> points;
  final Color color;
  final VoidCallback onStart;
  final ValueChanged<List<List<double>>> onChanged;
  final RgbaImage? histogram;

  @override
  State<_CurveEditor> createState() => _CurveEditorState();
}

class _CurveEditorState extends State<_CurveEditor> {
  int? _drag;
  List<List<double>> _work = [];
  Offset _start = Offset.zero;
  List<double> _startPt = [0, 0];
  bool _removing = false;
  List<int>? _hist;
  RgbaImage? _histFor;

  static List<List<double>> _sorted(List<List<double>> p) => [for (final q in p) [...q]]..sort((a, b) => a[0].compareTo(b[0]));

  List<int>? _histogram() {
    final im = widget.histogram;
    if (im == null) return null;
    if (identical(im, _histFor)) return _hist;
    final h = List<int>.filled(64, 0);
    final px = im.pixels;
    for (var o = 0; o < px.length; o += 4 * 13) {
      final l = (.299 * px[o] + .587 * px[o + 1] + .114 * px[o + 2]).round().clamp(0, 255);
      h[l >> 2]++;
    }
    _histFor = im;
    _hist = h;
    return h;
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth, c.maxHeight);
      Offset toPx(List<double> p) => Offset(p[0] * size.width, (1 - p[1]) * size.height);
      final pts = _drag != null ? _work : _sorted(widget.points);

      int? hit(Offset o, List<List<double>> list) {
        var best = -1;
        var bestD = 26.0;
        for (var i = 0; i < list.length; i++) {
          final d = (toPx(list[i]) - o).distance;
          if (d < bestD) {
            bestD = d;
            best = i;
          }
        }
        return best >= 0 ? best : null;
      }

      void begin(Offset o) {
        final list = _sorted(widget.points);
        var i = hit(o, list);
        if (i == null) {
          // Thêm điểm mới nằm đúng trên đường cong tại vị trí x đã chạm.
          final x = (o.dx / size.width).clamp(0.01, .99);
          final y = buildCurveLut(list)[(x * 1023).round()];
          list.add([x, y]);
          list.sort((a, b) => a[0].compareTo(b[0]));
          i = list.indexWhere((p) => p[0] == x);
        }
        widget.onStart();
        setState(() {
          _work = list;
          _drag = i;
          _start = o;
          _startPt = [...list[i!]];
          _removing = false;
        });
        widget.onChanged(_sorted(list));
      }

      void move(Offset o) {
        final i = _drag;
        if (i == null) return;
        final d = o - _start;
        final list = _work;
        final first = i == 0, last = i == list.length - 1;
        // Ra ngoài khung quá xa → đánh dấu xóa (trừ hai điểm đầu cuối).
        final outside = o.dy < -30 || o.dy > size.height + 30 || o.dx < -30 || o.dx > size.width + 30;
        _removing = outside && !first && !last && list.length > 2;
        var x = _startPt[0] + d.dx / size.width, y = _startPt[1] - d.dy / size.height;
        if (first) {
          x = 0;
        } else if (last) {
          x = 1;
        } else {
          x = x.clamp(list[i - 1][0] + .01, list[i + 1][0] - .01);
        }
        list[i] = [x, y.clamp(0.0, 1.0)];
        setState(() {});
        widget.onChanged(_removing ? ([...list]..removeAt(i)) : _sorted(list));
      }

      void end() {
        setState(() => _drag = null);
        _removing = false;
      }

      return RawGestureDetector(
        gestures: {
          ImmediatePan: GestureRecognizerFactoryWithHandlers<ImmediatePan>(
            ImmediatePan.new,
            (r) {
              r
                ..onStart = (d) {
                  begin(d.localPosition);
                }
                ..onUpdate = (d) {
                  move(d.localPosition);
                }
                ..onEnd = (_) {
                  end();
                }
                ..onCancel = end;
            },
          ),
          DoubleTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
            DoubleTapGestureRecognizer.new,
            (r) => r.onDoubleTapDown = (d) {
              final list = _sorted(widget.points);
              final i = hit(d.localPosition, list);
              if (i == null || i == 0 || i == list.length - 1) return;
              widget.onStart();
              widget.onChanged(list..removeAt(i));
            },
          ),
        },
        child: Container(
          decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(8), border: Border.all(color: tk.border)),
          child: CustomPaint(
            painter: _CurvePainter(_removing ? ([...pts]..removeAt(_drag!)) : pts, widget.color, tk.border, tk.muted, _histogram(), _removing ? null : _drag),
            size: size,
          ),
        ),
      );
    });
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter(this.points, this.color, this.grid, this.muted, this.hist, this.active);
  final List<List<double>> points;
  final Color color, grid, muted;
  final List<int>? hist;
  final int? active;

  @override
  void paint(Canvas canvas, Size size) {
    final h = hist;
    if (h != null) {
      final mx = h.reduce((a, b) => a > b ? a : b).toDouble();
      if (mx > 0) {
        final path = Path()..moveTo(0, size.height);
        for (var i = 0; i < h.length; i++) {
          path.lineTo((i + .5) / h.length * size.width, size.height - (h[i] / mx) * size.height * .85);
        }
        path
          ..lineTo(size.width, size.height)
          ..close();
        canvas.drawPath(path, Paint()..color = muted.withValues(alpha: .18));
      }
    }
    final g = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(Offset(size.width * i / 4, 0), Offset(size.width * i / 4, size.height), g);
      canvas.drawLine(Offset(0, size.height * i / 4), Offset(size.width, size.height * i / 4), g);
    }
    canvas.drawLine(Offset(0, size.height), Offset(size.width, 0), Paint()..color = muted.withValues(alpha: .4));
    final lut = buildCurveLut(points);
    final path = Path();
    for (var i = 0; i <= 200; i++) {
      final x = i / 200;
      final y = lut[(x * 1023).round()];
      final o = Offset(x * size.width, (1 - y) * size.height);
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke);
    for (var i = 0; i < points.length; i++) {
      final o = Offset(points[i][0] * size.width, (1 - points[i][1]) * size.height);
      if (i == active) canvas.drawCircle(o, 11, Paint()..color = color.withValues(alpha: .25));
      canvas.drawCircle(o, 6, Paint()..color = color);
      canvas.drawCircle(
          o,
          6,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
    }
  }

  @override
  bool shouldRepaint(_CurvePainter old) => true;
}

/// Vòng màu cho Chỉnh màu theo vùng: kéo chấm để chọn góc màu và độ đậm.
class _ColorWheel extends StatelessWidget {
  const _ColorWheel({required this.size, required this.hueDeg, required this.amount, required this.onStart, required this.onChanged});
  final double size, hueDeg, amount;
  final VoidCallback onStart;
  final void Function(double hue, double amount) onChanged;

  void _at(Offset o) {
    final c = Offset(size / 2, size / 2);
    final d = o - c;
    final r = (d.distance / (size / 2)).clamp(0.0, 1.0);
    var h = d.direction * 180 / 3.141592653589793;
    if (h < 0) h += 360;
    onChanged(h, r * 100);
  }

  @override
  Widget build(BuildContext context) {
    final rad = hueDeg * 3.141592653589793 / 180;
    final r = amount / 100 * size / 2;
    return GestureDetector(
      onPanDown: (d) {
        onStart();
        _at(d.localPosition);
      },
      onPanUpdate: (d) => _at(d.localPosition),
      onDoubleTap: () {
        onStart();
        onChanged(0, 0);
      },
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(children: [
          Container(
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(colors: [Color(0xFFE24A4A), Color(0xFFE2C14A), Color(0xFF5AC85A), Color(0xFF4AC8C8), Color(0xFF4A5AE2), Color(0xFFC84AC8), Color(0xFFE24A4A)]),
            ),
          ),
          Container(decoration: const BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [Color(0xDDFFFFFF), Color(0x00FFFFFF)]))),
          Positioned(
            left: size / 2 + r * _cos(rad) - 6,
            top: size / 2 + r * _sin(rad) - 6,
            child: Container(width: 12, height: 12, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2), boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 1)])),
          ),
        ]),
      ),
    );
  }
}

double _cos(double a) => Offset.fromDirection(a).dx;
double _sin(double a) => Offset.fromDirection(a).dy;
