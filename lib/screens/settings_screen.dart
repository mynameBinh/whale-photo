import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/editor_state.dart';
import '../state/storage.dart';
import '../state/theme_controller.dart';
import '../video/camera_roll.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import '../widgets/common.dart';
import '../widgets/preset_panel.dart';
import '../widgets/ic.dart';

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
        leading: IconButton(tooltip: 'Về trang chủ', onPressed: () => Navigator.of(context).pop(), icon: const Icon(Ic.arrowLeft)),
        title: Text('Cài đặt', style: serifTitle(context, size: 20)),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(padding: const EdgeInsets.all(18), children: [
            // Thẻ đầu trang: cá voi theo màu đang chọn (giống trang Tôi của Whale check-in).
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: tk.border)),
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
              decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: tk.border)),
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
                      Icon(Ic.palette, color: tk.accent),
                      const SizedBox(width: 16),
                      const Expanded(child: Text('Màu chủ đạo', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                      Text(th.preset.name, style: TextStyle(fontSize: 13.5, color: tk.muted)),
                    ]),
                    const SizedBox(height: 14),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      for (var i = 0; i < trioPresetStart; i++) Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: _Solo(preset: themePresets[i], on: i == th.presetIndex, onTap: () => th.setPreset(i)))),
                    ]),
                    const SizedBox(height: 18),
                    const Text('Bộ ba màu', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text('Nền, màu phụ và một màu nhấn.', style: TextStyle(fontSize: 12.5, color: tk.muted)),
                    const SizedBox(height: 12),
                    LayoutBuilder(
                      builder: (context, box) {
                        final n = box.maxWidth > 460 ? 6 : 3;
                        return Wrap(spacing: 10, runSpacing: 12, children: [
                          for (var i = trioPresetStart; i < themePresets.length; i++)
                            SizedBox(width: (box.maxWidth - 10 * (n - 1)) / n - .01, child: _Trio(preset: themePresets[i], on: i == th.presetIndex, onTap: () => th.setPreset(i))),
                        ]);
                      },
                    ),
                    if (Platform.isIOS) ...[
                      const SizedBox(height: 12),
                      Text('Biểu tượng app trên màn hình chính cũng đổi theo màu này.', style: TextStyle(fontSize: 12.5, color: tk.muted)),
                    ],
                  ]),
                ),
              ]),
            ),
            if (RollSync.instance.here) ...[
              const SizedBox(height: 22),
              label('Daily'),
              const _RollCard(),
            ],
            const SizedBox(height: 22),
            label('Dung lượng'),
            const _StorageCard(),
            const SizedBox(height: 22),
            label('Preset của tôi'),
            Card(
              elevation: 0,
              color: tk.panel,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: BorderSide(color: tk.border)),
              child: ListTile(leading: const Icon(Ic.plus), title: const Text('Nhập preset .xmp / LUT .cube'), onTap: () async {
                final n = await importLutFile(context);
                if (n != null && context.mounted) showSereneMessage(context, n);
              }),
            ),
            const SizedBox(height: 22),
            label('Xuất ảnh'),
            Card(
              elevation: 0,
              color: tk.panel,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: BorderSide(color: tk.border)),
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

IconData _modeIcon(ThemeMode m) => switch (m) { ThemeMode.light => Ic.sun, ThemeMode.dark => Ic.moon, _ => Ic.circleHalfTilt };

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
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: BorderSide(color: th.mode == m ? tk.accent : tk.border)),
                    child: ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius)),
                      leading: Icon(_modeIcon(m), color: th.mode == m ? tk.accent : tk.muted),
                      title: Text(_modeName(m), style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: m == ThemeMode.system ? const Text('Tự đổi sáng / tối theo máy') : null,
                      trailing: th.mode == m ? Icon(Ic.checkCircleFill, color: tk.accent) : null,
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
      borderRadius: BorderRadius.circular(kRadius),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(children: [
          Icon(icon, color: tk.accent),
          const SizedBox(width: 16),
          Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
          Text(value, style: TextStyle(fontSize: 13.5, color: tk.muted)),
          const SizedBox(width: 4),
          Icon(Ic.caretRight, color: tk.muted),
        ]),
      ),
    );
  }
}

/// Một màu nhấn.
class _Solo extends StatelessWidget {
  const _Solo({required this.preset, required this.on, required this.onTap});
  final ThemePreset preset;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: on,
        label: 'Màu ${preset.name}',
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius + 3), border: Border.all(color: on ? preset.swatch : Colors.transparent, width: 2.5)),
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(color: preset.swatch, borderRadius: BorderRadius.circular(kRadius)),
              child: on ? const Icon(Ic.check, color: Colors.white, size: 20) : null,
            ),
          ),
        ),
      );
}

/// Bộ ba màu, vẽ đúng tỉ lệ dùng trong app: nền nhiều nhất, màu phụ vừa, màu nhấn ít mà nổi.
class _Trio extends StatelessWidget {
  const _Trio({required this.preset, required this.on, required this.onTap});
  final ThemePreset preset;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, c = preset.trio!;
    return Semantics(
      button: true,
      selected: on,
      label: 'Bộ màu ${preset.name}',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        child: Column(children: [
          Container(
            height: 58,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius)),
            foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: on ? tk.accent : tk.border, width: on ? 2.5 : 1)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(flex: 5, child: ColoredBox(color: Color(c[0]))),
              Expanded(flex: 3, child: ColoredBox(color: Color(c[1]))),
              Expanded(flex: 2, child: ColoredBox(color: Color(c[2]))),
            ]),
          ),
          const SizedBox(height: 5),
          Text(preset.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? tk.text : tk.muted)),
        ]),
      ),
    );
  }
}

/// Bật, tắt việc tự đưa video quay bằng camera của máy vào Daily.
class _RollCard extends StatelessWidget {
  const _RollCard();

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, roll = RollSync.instance;
    return ListenableBuilder(
      listenable: roll,
      builder: (context, _) => Material(
        color: tk.panel,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: BorderSide(color: tk.border)),
        child: SwitchListTile(
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 10, 4),
          secondary: Icon(Ic.videoCameraFill, color: tk.accent),
          title: const Text('Tự thêm video quay trong ngày', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          activeThumbColor: tk.onAccent,
          activeTrackColor: tk.accent,
          value: roll.on,
          onChanged: roll.setOn,
        ),
      ),
    );
  }
}

/// App đang chiếm bao nhiêu và nút dọn.
class _StorageCard extends StatefulWidget {
  const _StorageCard();
  @override
  State<_StorageCard> createState() => _StorageCardState();
}

class _StorageCardState extends State<_StorageCard> {
  StorageUse? _use;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    try {
      final u = await AppStorage.measure();
      if (mounted) setState(() => _use = u);
    } catch (_) {}
  }

  Future<void> _clean() async {
    setState(() => _busy = true);
    final before = _use?.total ?? 0;
    await AppStorage.clean();
    await _measure();
    if (!mounted) return;
    setState(() => _busy = false);
    final got = before - (_use?.total ?? before);
    showSereneMessage(context, got > 100 << 10 ? 'Đã dọn ${fmtBytes(got)}.' : 'App đang gọn, không có gì để dọn.');
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, u = _use;
    Widget row(String name, int? v, String note) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                Text(note, style: TextStyle(fontSize: 12, color: tk.muted)),
              ]),
            ),
            Text(v == null ? '…' : fmtBytes(v), style: TextStyle(fontSize: 14, color: tk.muted, fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: tk.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        row('Dự án video', u?.videos, 'Xóa dự án đã xong ở trang Video để lấy lại chỗ'),
        row('Ảnh đang chỉnh', u?.photos, 'Bỏ ảnh khỏi danh sách ở trang Chỉnh ảnh để lấy lại chỗ'),
        row('Tệp tạm', u?.temp, 'Tự dọn mỗi lần mở app'),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: _busy || u == null ? null : _clean, child: Text(_busy ? 'Đang dọn…' : 'Dọn ngay')),
      ]),
    );
  }
}
