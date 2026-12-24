import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/editor_state.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'ic.dart';
import 'lut_strip.dart';

bool get _phone => Platform.isIOS || Platform.isAndroid;

/// Chọn và nhập LUT .cube / preset .xmp (nhiều tệp một lần). Trả về câu báo kết quả, null nếu không chọn gì.
///
/// iOS và Android không biết đuôi .cube nên lọc theo đuôi là hộp chọn không mở được.
/// Trên điện thoại vì vậy cho chọn mọi tệp rồi tự kiểm tra nội dung.
Future<String?> importLutFile(BuildContext context, {bool apply = true}) async {
  final s = context.read<EditorState>();
  try {
    final r = _phone
        ? await FilePicker.platform.pickFiles(type: FileType.any, allowMultiple: true)
        : await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['cube', 'xmp'], allowMultiple: true);
    final files = [
      for (final f in r?.files ?? const <PlatformFile>[])
        if (f.path != null) (f.name, await File(f.path!).readAsBytes()),
    ];
    return files.isEmpty ? null : await s.importPresets(files, apply: apply);
  } catch (e) {
    return 'Không mở được tệp: $e';
  }
}

/// Trả về câu báo kết quả, null nếu người dùng hủy.
Future<String?> saveLookAsCube(BuildContext context) async {
  final text = context.read<EditorState>().exportCube();
  try {
    // Điện thoại cần đưa sẵn nội dung, hộp lưu tự ghi tệp.
    final out = await FilePicker.platform.saveFile(
      dialogTitle: 'Lưu look thành LUT .cube',
      fileName: 'whale-look.cube',
      type: _phone ? FileType.any : FileType.custom,
      allowedExtensions: _phone ? null : ['cube'],
      bytes: _phone ? utf8.encode(text) : null,
    );
    if (out == null) return null;
    if (!_phone) await File(out).writeAsString(text);
    return 'Đã lưu thành tệp .cube.';
  } catch (e) {
    return 'Không lưu được: $e';
  }
}

/// Hỏi tên cho LUT, look sắp lưu. Null khi hủy hoặc để trống.
Future<String?> askLookName(BuildContext context, String title, String hint) async {
  final ctrl = TextEditingController(text: hint);
  final name = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(controller: ctrl, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Hủy')),
        FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Lưu')),
      ],
    ),
  );
  return name == null || name.trim().isEmpty ? null : name.trim();
}

/// Lưới preset: thêm (Lưu look này), sửa (hiện × trên preset của bạn), độ mạnh.
class PresetPanel extends StatefulWidget {
  const PresetPanel({super.key});

  @override
  State<PresetPanel> createState() => _PresetPanelState();
}

class _PresetPanelState extends State<PresetPanel> {
  bool _editing = false, _working = false;
  String? _note;

  String _query = '';

  Future<void> _run(Future<String?> Function(BuildContext) job) async {
    setState(() => _working = true);
    final n = await job(context);
    if (mounted) {
      setState(() {
        _working = false;
        _note = n ?? _note;
      });
    }
  }

  Future<void> _saveLook(EditorState s) async {
    final name = await askLookName(context, 'Lưu look này', 'Look của tôi ${s.presets.where((p) => p.mine).length + 1}');
    if (name != null) s.saveLook(name);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    s.ensurePresetPreviews();
    Widget tile({required Widget child, required String label, required bool selected, VoidCallback? onTap, VoidCallback? onRemove}) => Stack(clipBehavior: Clip.none, children: [
          InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(kRadius),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              AspectRatio(
                aspectRatio: 1,
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: selected ? Border.all(color: tk.accent, width: 2) : null),
                  child: child,
                ),
              ),
              const SizedBox(height: 4),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11.5, fontWeight: selected ? FontWeight.w700 : FontWeight.w500, color: selected ? tk.text : tk.muted)),
            ]),
          ),
          if (onRemove != null)
            Positioned(
              right: -6,
              top: -6,
              child: Material(
                color: tk.danger,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onRemove,
                  child: Padding(padding: const EdgeInsets.all(4), child: Icon(Ic.x, size: 14, color: tk.isDark ? tk.bg : Colors.white, semanticLabel: 'Xóa preset $label')),
                ),
              ),
            ),
        ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        Expanded(child: Text('Preset', style: serifTitle(context))),
        IconButton(
          tooltip: 'Tìm LUT',
          onPressed: s.photo == null
              ? null
              : () {
                  s.ensureFilterPreviews();
                  showLutSearch(context, (_) => photoLuts(s), query: _query, onQuery: (q) => _query = q);
                },
          icon: const Icon(Ic.magnifyingGlass, size: 20),
        ),
        TextButton(onPressed: () => setState(() => _editing = !_editing), child: Text(_editing ? 'Xong' : 'Sửa')),
      ]),
      const SizedBox(height: 6),
      GridView.count(
        crossAxisCount: 4,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: .78,
        children: [
          tile(
            label: 'Lưu look này',
            selected: false,
            onTap: () => _saveLook(s),
            child: Container(
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: tk.border, width: 1.5)),
              child: Icon(Ic.plus, color: tk.muted),
            ),
          ),
          for (var i = 0; i < s.presets.length; i++)
            tile(
              label: s.presets[i].name,
              selected: s.presets[i].mine ? s.isUsing(s.presets[i]) : i == s.presetIndex,
              onTap: () => s.applyPreset(i),
              onRemove: _editing && s.presets[i].mine ? () => s.removePreset(i) : null,
              child: ColoredBox(color: Color(s.presets[i].swatch), child: RgbaImageView(image: s.presetPreviews[s.presets[i]], fit: BoxFit.cover)),
            ),
        ],
      ),
      if (s.photo?.extras.lut != null)
        Row(children: [
          const Text('Độ đậm', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          Expanded(child: Slider(value: (s.photo!.params['preset.amount'] ?? 100).clamp(0.0, 100.0).toDouble(), max: 100, onChangeStart: (_) => s.beginEdit(), onChanged: (v) => s.setValue('preset', 'amount', v))),
        ]),
      const SizedBox(height: 8),
      if (_note != null)
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: tk.accent.withValues(alpha: .12), borderRadius: BorderRadius.circular(kRadius)),
          child: Text(_note!, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
        ),
      Text(_editing ? 'Bấm dấu × để xóa preset bạn đã tạo. Preset có sẵn không xóa được.' : 'Nhập LUT .cube hay preset .xmp, chọn được nhiều tệp một lần. Tệp .zip thì giải nén trước.',
          style: TextStyle(fontSize: 12, color: tk.muted)),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: OutlinedButton.icon(onPressed: _working ? null : () => _run(importLutFile), icon: const Icon(Ic.fileArrowDown, size: 18), label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Nhập .xmp / .cube', maxLines: 1)))),
        const SizedBox(width: 8),
        Expanded(child: OutlinedButton.icon(onPressed: _working ? null : () => _run(saveLookAsCube), icon: const Icon(Ic.floppyDisk, size: 18), label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Lưu thành .cube', maxLines: 1)))),
      ]),
    ]);
  }
}
