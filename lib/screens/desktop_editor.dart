import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../engine/photo_file.dart';
import '../model/tools.dart';
import '../state/editor_state.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import '../widgets/batch_progress.dart';
import '../widgets/common.dart';
import '../widgets/photo_stage.dart';
import '../widgets/preset_panel.dart';
import '../widgets/tool_body.dart';
import 'settings_screen.dart';

final photoExtensions = ['jpg', 'jpeg', 'png', 'tif', 'tiff', 'webp', 'bmp', 'heic', 'heif', ...rawExtensions];

Future<void> pickAndAddPhotos(BuildContext context) async {
  final r = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.custom, allowedExtensions: photoExtensions);
  if (r == null || !context.mounted) return;
  await context.read<EditorState>().addPhotos([for (final f in r.files) if (f.path != null) f.path!]);
}

/// Màn chỉnh ảnh trên Windows: ảnh ở giữa, lô ảnh ở dưới, panel công cụ bên phải.
class DesktopEditor extends StatefulWidget {
  const DesktopEditor({super.key});

  @override
  State<DesktopEditor> createState() => _DesktopEditorState();
}

class _DesktopEditorState extends State<DesktopEditor> {
  bool _compare = false, _grayPicking = false;
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _flushMessage(EditorState s) {
    final m = s.takeMessage();
    if (m != null) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? showSereneMessage(context, m) : null);
  }

  Future<void> _exportOne(EditorState s) async {
    final ph = s.photo;
    if (ph == null) return;
    final out = await FilePicker.platform.saveFile(dialogTitle: 'Xuất ảnh', fileName: '${EditorState.exportName(ph)}.jpg', type: FileType.custom, allowedExtensions: ['jpg']);
    if (out == null) return;
    try {
      await s.exportCurrent(out);
      if (mounted) showSereneMessage(context, 'Đã xuất $out');
    } catch (e) {
      if (mounted) showSereneMessage(context, 'Chưa xuất được ảnh: $e');
    }
  }

  Future<void> _exportAll(EditorState s) async {
    final dir = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Chọn thư mục xuất cả lô');
    if (dir == null) return;
    final (ok, bad) = await s.exportAll(dir);
    if (mounted) showSereneMessage(context, bad == 0 ? 'Đã xuất $ok ảnh vào $dir' : 'Đã xuất $ok ảnh vào $dir, $bad ảnh không xuất được');
  }

  Future<void> _project(EditorState s) async {
    final choice = await showMenu<String>(
      context: context,
      position: const RelativeRect.fromLTRB(200, 56, 200, 0),
      items: const [PopupMenuItem(value: 'save', child: Text('Lưu dự án…')), PopupMenuItem(value: 'open', child: Text('Mở dự án…'))],
    );
    if (choice == 'save') {
      final out = await FilePicker.platform.saveFile(dialogTitle: 'Lưu dự án', fileName: 'du-an.serene', type: FileType.custom, allowedExtensions: ['serene']);
      if (out != null) await File(out).writeAsString(s.projectJson());
    } else if (choice == 'open') {
      final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['serene']);
      final path = r?.files.single.path;
      if (path != null) await s.loadProject(await File(path).readAsString());
    }
  }

  Future<void> _sync(EditorState s) async {
    if (s.selected.where((i) => i != s.current).isEmpty) {
      showSereneMessage(context, 'Chọn thêm ảnh ở dải lô ảnh trước (nhấp vào ảnh nhỏ).');
      return;
    }
    final picked = <String>{for (final t in tools) if (!EditorState.perPhotoTools.contains(t.id)) t.id};
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        final tk = c.tk;
        return AlertDialog(
          title: Text('Đồng bộ cho ${s.selected.where((i) => i != s.current).length} ảnh'),
          content: SizedBox(
            width: 420,
            child: ListView(shrinkWrap: true, children: [
              for (final t in tools)
                CheckboxListTile(
                  dense: true,
                  value: picked.contains(t.id),
                  onChanged: (v) => set(() => v == true ? picked.add(t.id) : picked.remove(t.id)),
                  secondary: Container(width: 10, height: 10, decoration: BoxDecoration(color: t.hue.of(c), shape: t.isAI ? BoxShape.circle : BoxShape.rectangle)),
                  title: Text(t.name),
                  subtitle: EditorState.perPhotoTools.contains(t.id) ? Text('Thường khác nhau giữa các ảnh', style: TextStyle(color: tk.muted)) : null,
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Hủy')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Đồng bộ')),
          ],
        );
      }),
    );
    if (ok == true) s.syncTo(picked);
  }

  void _openShortcut(EditorState s, String key) {
    if (key == 'P') {
      s.toggleOpen('preset');
      return;
    }
    for (final t in tools) {
      if (t.shortcut == key) s.toggleOpen(t.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    _flushMessage(s);
    final ph = s.photo;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): s.undo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): s.redoEdit,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): s.redoEdit,
        const SingleActivator(LogicalKeyboardKey.backslash): () => setState(() => _compare = !_compare),
        const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true): s.copySettings,
        const SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true): s.pasteSettings,
        const SingleActivator(LogicalKeyboardKey.bracketLeft): () => s.open(s.current - 1),
        const SingleActivator(LogicalKeyboardKey.bracketRight): () => s.open(s.current + 1),
        for (final k in ['1', '2', '3', '4', '5', '6', '7']) SingleActivator(LogicalKeyboardKey(0x00000000030 + int.parse(k))): () => _openShortcut(s, k),
        const SingleActivator(LogicalKeyboardKey.keyR): () => _openShortcut(s, 'R'),
        const SingleActivator(LogicalKeyboardKey.keyP): () => _openShortcut(s, 'P'),
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: Scaffold(
          body: Stack(children: [
            Column(children: [
            _header(context, s),
            Expanded(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(
                  child: Column(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                      child: Row(children: [
                        Expanded(
                          child: Text(
                            ph == null ? '' : '${ph.name} · ${ph.loaded?.fullWidth ?? '…'}×${ph.loaded?.fullHeight ?? '…'}',
                            style: TextStyle(fontSize: 12, color: tk.muted),
                          ),
                        ),
                        if (_grayPicking) Text('Nhấp vào vùng lẽ ra màu xám/trắng trên ảnh', style: TextStyle(fontSize: 12, color: hueNormalize.of(context), fontWeight: FontWeight.w600)),
                        if (s.busy) const Padding(padding: EdgeInsets.only(left: 12), child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))),
                      ]),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
                        child: PhotoStage(compare: _compare, grayPicking: _grayPicking, onGrayPicked: () => setState(() => _grayPicking = false), eraseMode: context.watch<EditorState>().eraseActive(desktop: true), textMode: context.watch<EditorState>().textActive(desktop: true), localMode: context.watch<EditorState>().localActive(desktop: true)),
                      ),
                    ),
                    _BatchStrip(onSync: () => _sync(s)),
                  ]),
                ),
                _ToolPanel(onGrayPick: () => setState(() => _grayPicking = true)),
              ]),
            ),
            ]),
            const BatchProgress(),
          ]),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, EditorState s) {
    final tk = context.tk;
    ButtonStyle ghost() => OutlinedButton.styleFrom(foregroundColor: tk.text, side: BorderSide(color: tk.border), minimumSize: const Size(0, 36), padding: const EdgeInsets.symmetric(horizontal: 14));
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(color: tk.panel, border: Border(bottom: BorderSide(color: tk.border))),
      child: Row(children: [
        SereneLogo(onTap: () => Navigator.of(context).maybePop()),
        const SizedBox(width: 18),
        OutlinedButton(style: ghost(), onPressed: () => pickAndAddPhotos(context), child: const Text('Mở ảnh')),
        const SizedBox(width: 6),
        OutlinedButton(style: ghost(), onPressed: () => _project(s), child: const Text('Dự án')),
        const SizedBox(width: 6),
        OutlinedButton(style: ghost(), onPressed: () => s.toggleOpen('preset'), child: const Text('Preset & LUT')),
        const SizedBox(width: 12),
        IconButton(tooltip: 'Hoàn tác (Ctrl+Z)', onPressed: s.photo?.undo.isNotEmpty == true ? s.undo : null, icon: const Icon(Icons.undo)),
        IconButton(tooltip: 'Làm lại (Ctrl+Y)', onPressed: s.photo?.redo.isNotEmpty == true ? s.redoEdit : null, icon: const Icon(Icons.redo)),
        const SizedBox(width: 6),
        Tooltip(message: 'Tự cân bằng trắng', child: FilledButton.tonalIcon(onPressed: s.photo == null || s.busy ? null : s.autoAll, icon: const Icon(Icons.auto_awesome, size: 17), label: const Text('Tự động'))),
        const Spacer(),
        OutlinedButton(
          style: ghost().copyWith(backgroundColor: WidgetStatePropertyAll(_compare ? tk.sunk : null), side: WidgetStatePropertyAll(BorderSide(color: _compare ? tk.accent : tk.border))),
          onPressed: () => setState(() => _compare = !_compare),
          child: const Text('Trước / Sau  \\'),
        ),
        const SizedBox(width: 8),
        OutlinedButton(style: ghost(), onPressed: s.photos.isEmpty || s.busy ? null : () => _exportAll(s), child: Text('Xuất cả lô (${s.photos.length})')),
        const SizedBox(width: 8),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(0, 38), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700)),
          onPressed: s.photo == null || s.busy ? null : () => _exportOne(s),
          child: const Text('Xuất ảnh'),
        ),
        const SizedBox(width: 4),
        IconButton(tooltip: 'Cài đặt', onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())), icon: const Icon(Icons.settings_outlined)),
      ]),
    );
  }
}

class _BatchStrip extends StatelessWidget {
  const _BatchStrip({required this.onSync});
  final VoidCallback onSync;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    TextButton act(String label, VoidCallback? on, {Color? color}) => TextButton(style: TextButton.styleFrom(foregroundColor: color ?? tk.text), onPressed: on, child: Text(label, style: const TextStyle(fontSize: 12.5)));
    return Container(
      height: 168,
      decoration: BoxDecoration(color: tk.panel, border: Border(top: BorderSide(color: tk.border))),
      child: Column(children: [
        SizedBox(
          height: 42,
          child: Row(children: [
            const SizedBox(width: 12),
            Text('Lô ảnh · ${s.photos.length}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            if (s.selected.isNotEmpty) Text('  ·  đã chọn ${s.selected.length}', style: TextStyle(color: tk.muted, fontSize: 12.5)),
            const Spacer(),
            act('Thêm ảnh', () => pickAndAddPhotos(context)),
            act('Chọn tất cả', s.photos.isEmpty ? null : s.selectAll),
            act('Sao chép thông số', s.photo == null ? null : s.copySettings),
            act('Dán', s.clipboard == null ? null : () => s.pasteSettings(to: s.selected.isEmpty ? null : s.selected)),
            if (s.photos.length > 1) act('Áp cho cả lô', s.edited ? s.applyToAll : null),
            act('Đồng bộ cho ảnh đã chọn…', s.selected.isEmpty ? null : onSync, color: tk.accent),
            act('Bỏ khỏi danh sách', s.selected.isEmpty ? null : s.removeSelected, color: tk.danger),
            const SizedBox(width: 8),
          ]),
        ),
        Expanded(
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            itemCount: s.photos.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, i) => _Thumb(index: i),
          ),
        ),
      ]),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.index});
  final int index;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final ph = s.photos[index];
    final isCur = index == s.current, sel = s.selected.contains(index);
    final touched = ph.touchedTools.where((id) => toolById(id).isAI).take(4).toList();
    return GestureDetector(
      onTap: () => s.open(index),
      child: SizedBox(
        width: 96,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Stack(fit: StackFit.expand, children: [
              Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(8), border: isCur ? Border.all(color: tk.accent, width: 2) : null),
                child: ph.thumb == null ? (ph.error == null ? null : Icon(Icons.broken_image_outlined, color: tk.muted)) : RgbaImageView(image: ph.thumb, fit: BoxFit.cover),
              ),
              Positioned(
                top: 4,
                right: 4,
                child: Semantics(
                  label: 'Chọn ${ph.name}',
                  checked: sel,
                  child: GestureDetector(
                    onTap: () => s.toggleSelect(index),
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: sel ? tk.accent : const Color(0x59141210), border: Border.all(color: Colors.white, width: 2)),
                      child: sel ? Icon(Icons.check, size: 13, color: tk.onAccent) : null,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 5,
                bottom: 5,
                child: Row(children: [
                  for (final id in touched)
                    Container(
                      margin: const EdgeInsets.only(right: 3),
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: toolById(id).hue.of(context), shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.2)),
                    ),
                ]),
              ),
            ]),
          ),
          const SizedBox(height: 4),
          Text(ph.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: isCur ? tk.text : tk.muted)),
        ]),
      ),
    );
  }
}

/// Panel công cụ dạng xổ xuống, chia nhóm giống các tab trên mobile.
class _ToolPanel extends StatelessWidget {
  const _ToolPanel({required this.onGrayPick});
  final VoidCallback onGrayPick;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final items = <Widget>[];
    for (final g in desktopGroups) {
      items.add(Padding(
        padding: const EdgeInsets.fromLTRB(6, 14, 6, 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
          Text(g.label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Flexible(child: Text(g.note, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: tk.muted))),
        ]),
      ));
      for (final t in toolsIn(g)) {
        items.add(_Section(
          id: t.id,
          title: t.englishName == null ? t.name : '${t.name} · ${t.englishName}',
          hue: t.hue.of(context),
          round: t.isAI,
          shortcut: t.shortcut,
          trailing: t.modes.isEmpty ? null : ModeToggle(labels: [for (final m in t.modes) m.label], selected: s.modeFor(t.id), onSelect: (m) => s.setMode(t.id, m)),
          body: ToolBody(tool: t, onGrayPick: onGrayPick),
        ));
      }
      if (g == ToolGroup.adjust) {
        items.add(_Section(id: 'preset', title: 'Preset / LUT', hue: tk.accent, round: false, shortcut: 'P', body: const PresetPanel()));
      }
    }

    return Container(
      width: 372,
      decoration: BoxDecoration(color: tk.panel, border: Border(left: BorderSide(color: tk.border))),
      child: Column(children: [
        Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: tk.border))),
          child: Row(children: [
            Expanded(child: Text('Công cụ', style: serifTitle(context, size: 17))),
            TextButton(onPressed: s.collapseAll, child: Text('Thu gọn', style: TextStyle(color: tk.muted, fontSize: 12.5))),
          ]),
        ),
        Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(10, 0, 10, 16), children: items)),
      ]),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.id, required this.title, required this.hue, required this.round, required this.body, this.shortcut, this.trailing});
  final String id, title;
  final Color hue;
  final bool round;
  final String? shortcut;
  final Widget body;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final open = s.openTool == id;
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(color: open ? tk.sunk : Colors.transparent, borderRadius: BorderRadius.circular(10), border: Border.all(color: open ? hue : Colors.transparent)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => s.toggleOpen(id),
          child: SizedBox(
            height: 44,
            child: Row(children: [
              const SizedBox(width: 12),
              Container(width: 10, height: 10, decoration: BoxDecoration(color: hue, borderRadius: BorderRadius.circular(round ? 5 : 2.5))),
              const SizedBox(width: 10),
              Expanded(child: Text(title, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: open ? FontWeight.w700 : FontWeight.w500))),
              if (shortcut != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(border: Border.all(color: tk.border), borderRadius: BorderRadius.circular(4)),
                  child: Text(shortcut!, style: TextStyle(fontSize: 10.5, color: tk.muted)),
                ),
              AnimatedRotation(turns: open ? .5 : 0, duration: const Duration(milliseconds: 180), child: Icon(Icons.expand_more, size: 18, color: tk.muted)),
              const SizedBox(width: 8),
            ]),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (trailing != null) ...[Align(alignment: Alignment.centerLeft, child: trailing!), const SizedBox(height: 12)],
              body,
              if (id != 'preset' && id != 'erase' && toolById(id).secondary != 'Đặt lại')
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => s.resetTool(toolById(id)),
                    icon: Icon(Icons.restart_alt, size: 15, color: tk.muted),
                    label: Text('Đặt lại ${toolById(id).name}', style: TextStyle(fontSize: 12.5, color: tk.muted)),
                  ),
                ),
            ]),
          ),
      ]),
    );
  }
}
