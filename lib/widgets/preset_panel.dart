import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/editor_state.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import 'common.dart';

Future<void> importLutFile(BuildContext context) async {
  final s = context.read<EditorState>();
  final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['cube', 'xmp']);
  final f = r?.files.single;
  if (f?.path == null) return;
  final path = f!.path!;
  if (path.toLowerCase().endsWith('.xmp')) {
    s.importXmp(f.name.replaceAll(RegExp(r'\.xmp$', caseSensitive: false), ''), await File(path).readAsString());
    return;
  }
  s.importCube(f.name.replaceAll(RegExp(r'\.cube$', caseSensitive: false), ''), await File(path).readAsString());
}

Future<void> saveLookAsCube(BuildContext context) async {
  final s = context.read<EditorState>();
  final out = await FilePicker.platform.saveFile(dialogTitle: 'Lưu look thành LUT .cube', fileName: 'whale-look.cube', type: FileType.custom, allowedExtensions: ['cube']);
  if (out == null) return;
  await File(out).writeAsString(s.exportCube());
  if (context.mounted) showSereneMessage(context, 'Đã lưu $out');
}

/// Lưới preset: thêm (Lưu look này), sửa (hiện × trên preset của bạn), độ mạnh.
class PresetPanel extends StatefulWidget {
  const PresetPanel({super.key, this.compact = false});
  final bool compact;

  @override
  State<PresetPanel> createState() => _PresetPanelState();
}

class _PresetPanelState extends State<PresetPanel> {
  bool _editing = false;

  Future<void> _saveLook(EditorState s) async {
    final ctrl = TextEditingController(text: 'Look của tôi ${s.presets.where((p) => p.mine).length + 1}');
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Lưu look này'),
        content: TextField(controller: ctrl, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Hủy')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Lưu')),
        ],
      ),
    );
    if (name != null && name.trim().isNotEmpty) s.saveLook(name.trim());
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    s.ensurePresetPreviews();
    Widget tile({required Widget child, required String label, required bool selected, VoidCallback? onTap, VoidCallback? onRemove}) => Stack(clipBehavior: Clip.none, children: [
          InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              AspectRatio(
                aspectRatio: 1,
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: selected ? Border.all(color: tk.accent, width: 2) : null),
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
                  child: Padding(padding: const EdgeInsets.all(4), child: Icon(Icons.close, size: 14, color: tk.isDark ? tk.bg : Colors.white, semanticLabel: 'Xóa preset $label')),
                ),
              ),
            ),
        ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        Expanded(child: Text('Preset', style: serifTitle(context))),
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
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: tk.border, width: 1.5)),
              child: Icon(Icons.add, color: tk.muted),
            ),
          ),
          for (var i = 0; i < s.presets.length; i++)
            tile(
              label: s.presets[i].name,
              selected: i == s.presetIndex,
              onTap: () => s.applyPreset(i),
              onRemove: _editing && s.presets[i].mine ? () => s.removePreset(i) : null,
              child: ColoredBox(color: Color(s.presets[i].swatch), child: RgbaImageView(image: s.presetPreviews[s.presets[i]], fit: BoxFit.cover)),
            ),
        ],
      ),
      const SizedBox(height: 8),
      Text(_editing ? 'Bấm dấu × để xóa preset bạn đã tạo. Preset có sẵn không xóa được.' : 'Nhập LUT .cube hoặc lưu look hiện tại thành .cube để dùng ở app khác.',
          style: TextStyle(fontSize: 12, color: tk.muted)),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: OutlinedButton.icon(onPressed: () => importLutFile(context), icon: const Icon(Icons.file_open_outlined, size: 18), label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Nhập .xmp / .cube', maxLines: 1)))),
        const SizedBox(width: 8),
        Expanded(child: OutlinedButton.icon(onPressed: () => saveLookAsCube(context), icon: const Icon(Icons.save_alt, size: 18), label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Lưu thành .cube', maxLines: 1)))),
      ]),
    ]);
  }
}
