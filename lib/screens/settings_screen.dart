import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/editor_state.dart';
import '../state/theme_controller.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import '../widgets/common.dart';
import '../widgets/preset_panel.dart';

/// Cài đặt: chế độ giao diện, bộ theme, preset, xuất ảnh.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final th = context.watch<ThemeController>();
    final s = context.watch<EditorState>();
    final tk = context.tk;
    Widget label(String t) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(t, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tk.muted)));

    return Scaffold(
      appBar: AppBar(
        backgroundColor: tk.panel,
        surfaceTintColor: Colors.transparent,
        leading: IconButton(tooltip: 'Về trang chủ', onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.arrow_back)),
        title: Text('Cài đặt', style: serifTitle(context, size: 20)),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(padding: const EdgeInsets.all(18), children: [
            // Thẻ đầu trang: cá voi theo màu đang chọn (giống trang Tôi của Whale check-in).
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(24), border: Border.all(color: tk.border)),
              child: Row(children: [
                Container(
                  width: 76,
                  height: 76,
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(color: tk.accent.withValues(alpha: .14), shape: BoxShape.circle, border: Border.all(color: tk.accent.withValues(alpha: .35), width: 2)),
                  child: Image.asset(th.preset.avatar, fit: BoxFit.contain),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Whale Photo', style: serifTitle(context, size: 22)),
                    const SizedBox(height: 2),
                    Text('Màu ${th.preset.name} · ${_modeName(th.mode)}', style: TextStyle(fontSize: 13, color: tk.muted)),
                  ]),
                ),
              ]),
            ),
            const SizedBox(height: 18),
            label('Giao diện'),
            Container(
              decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(20), border: Border.all(color: tk.border)),
              child: Column(children: [
                _Row(
                  icon: _modeIcon(th.mode),
                  title: 'Chế độ hiển thị',
                  value: _modeName(th.mode),
                  onTap: () => _pickMode(context, th),
                ),
                Divider(height: 1, color: tk.border, indent: 56),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.palette_outlined, color: tk.accent),
                      const SizedBox(width: 16),
                      const Expanded(child: Text('Màu chủ đạo', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                      Text(th.preset.name, style: TextStyle(fontSize: 13.5, color: tk.muted)),
                    ]),
                    const SizedBox(height: 14),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      for (var i = 0; i < themePresets.length; i++)
                        Semantics(
                          button: true,
                          selected: i == th.presetIndex,
                          label: 'Màu ${themePresets[i].name}',
                          child: GestureDetector(
                            onTap: () => th.setPreset(i),
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: i == th.presetIndex ? themePresets[i].swatch : Colors.transparent, width: 2.5)),
                              child: Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(color: themePresets[i].swatch, shape: BoxShape.circle),
                                child: i == th.presetIndex ? const Icon(Icons.check, color: Colors.white, size: 20) : null,
                              ),
                            ),
                          ),
                        ),
                    ]),
                    if (Platform.isIOS) ...[
                      const SizedBox(height: 12),
                      Text('Biểu tượng app trên màn hình chính cũng đổi theo màu này.', style: TextStyle(fontSize: 12.5, color: tk.muted)),
                    ],
                  ]),
                ),
              ]),
            ),
            const SizedBox(height: 22),
            label('Preset của tôi'),
            Card(
              elevation: 0,
              color: tk.panel,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: tk.border)),
              child: ListTile(leading: const Icon(Icons.add), title: const Text('Nhập preset .xmp / LUT .cube'), onTap: () async {
                final n = await importLutFile(context);
                if (n != null && context.mounted) showSereneMessage(context, n);
              }),
            ),
            const SizedBox(height: 22),
            label('Xuất ảnh'),
            Card(
              elevation: 0,
              color: tk.panel,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: tk.border)),
              child: Column(children: [
                ListTile(
                  title: const Text('Chất lượng JPEG'),
                  trailing: DropdownButton<int>(
                    value: s.saveQuality,
                    underline: const SizedBox.shrink(),
                    items: [for (final q in {80, 85, 90, 95, 100, s.saveQuality}) DropdownMenuItem(value: q, child: Text('$q'))],
                    onChanged: (v) => s.setSaveOptions(quality: v),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

String _modeName(ThemeMode m) => switch (m) { ThemeMode.light => 'Sáng', ThemeMode.dark => 'Tối', _ => 'Theo hệ thống' };

IconData _modeIcon(ThemeMode m) => switch (m) { ThemeMode.light => Icons.light_mode_outlined, ThemeMode.dark => Icons.dark_mode_outlined, _ => Icons.brightness_auto_outlined };

/// Bảng chọn chế độ hiển thị (giống Whale check-in): chọn xong tự đóng.
Future<void> _pickMode(BuildContext context, ThemeController th) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) {
        final tk = c.tk;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Padding(padding: EdgeInsets.only(left: 4, bottom: 10), child: Text('Chế độ hiển thị', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
              for (final m in const [ThemeMode.light, ThemeMode.dark, ThemeMode.system])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Material(
                    color: th.mode == m ? tk.accent.withValues(alpha: .14) : tk.bg,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: th.mode == m ? tk.accent : tk.border)),
                    child: ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      leading: Icon(_modeIcon(m), color: th.mode == m ? tk.accent : tk.muted),
                      title: Text(_modeName(m), style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: m == ThemeMode.system ? const Text('Tự đổi sáng / tối theo máy') : null,
                      trailing: th.mode == m ? Icon(Icons.check_circle, color: tk.accent) : null,
                      onTap: () {
                        th.setMode(m);
                        Future.delayed(const Duration(milliseconds: 220), () {
                          if (c.mounted) Navigator.pop(c);
                        });
                      },
                    ),
                  ),
                ),
            ]),
          ),
        );
      },
    );

class _Row extends StatelessWidget {
  const _Row({required this.icon, required this.title, required this.value, required this.onTap});
  final IconData icon;
  final String title, value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(children: [
          Icon(icon, color: tk.accent),
          const SizedBox(width: 16),
          Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
          Text(value, style: TextStyle(fontSize: 13.5, color: tk.muted)),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right, color: tk.muted),
        ]),
      ),
    );
  }
}
