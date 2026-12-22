import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../model/tools.dart';
import '../state/editor_state.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import '../widgets/common.dart';
import 'desktop_editor.dart';
import 'mobile_editor.dart';
import 'pick_photos.dart';
import 'settings_screen.dart';
import 'video_editor.dart';
import '../video/templates.dart';

const desktopBreakpoint = 1000.0;

/// Trang chủ: chọn ảnh để bắt đầu + các ảnh đang chỉnh. Màn đầu tiên trên mọi nền tảng.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  bool _selecting = false;
  int _mode = 0; // 0 Chỉnh ảnh, 1 Video

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // iOS có thể tắt app bất cứ lúc nào khi ở nền: ghi chỉnh sửa ngay.
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused || state == AppLifecycleState.hidden) context.read<EditorState>().flush();
  }

  @override
  void didHaveMemoryPressure() => context.read<EditorState>().trimMemory();

  Future<void> _openEditor() async {
    final wide = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final s = context.read<EditorState>();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => wide ? const DesktopEditor() : const MobileEditor()));
    s.leaveEditor();
  }

  Future<void> _add(List<String> paths) async {
    if (paths.isEmpty || !mounted) return;
    await context.read<EditorState>().addPhotos(paths);
    if (mounted) await _openEditor();
  }

  Future<void> _fromLibrary() async => _add(await pickPhotoPaths());

  Future<void> _fromRaw() async {
    final r = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.custom, allowedExtensions: photoExtensions, allowCompression: false);
    await _add([for (final f in r?.files ?? <PlatformFile>[]) if (f.path != null) f.path!]);
  }

  Future<void> _fromCamera() async {
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 100, requestFullMetadata: false);
      if (x != null) await _add([x.path]);
    } catch (_) {
      if (mounted) showSereneMessage(context, 'Máy này không có camera hoặc chưa cho phép Whale Photo dùng camera.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final wide = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final cols = wide ? 6 : 3;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1100),
            child: Column(children: [
              SizedBox(
                height: 60,
                child: Row(children: [
                  const SizedBox(width: 12),
                  const SereneLogo(size: 32),
                  const Spacer(),
                  IconButton(tooltip: 'Cài đặt', onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())), icon: Icon(Icons.settings_outlined, color: tk.muted)),
                  const SizedBox(width: 4),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: _ModeSwitch(selected: _mode, onSelect: (i) => setState(() {
                      _mode = i;
                      _selecting = false;
                    })),
              ),
              if (_mode == 1) const Expanded(child: _VideoHome()),
              if (_mode == 0)
              Expanded(
                child: CustomScrollView(slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 22),
                    sliver: SliverToBoxAdapter(
                      child: Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(18), boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 20, offset: Offset(0, 6))]),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Text('Chọn ảnh để bắt đầu', style: serifTitle(context, size: 22)),
                          const SizedBox(height: 4),
                          Text('Mở ảnh rồi chọn công cụ. Mỗi mục có nút Tự động khi bạn cần.', style: TextStyle(fontSize: 13, height: 1.5, color: tk.muted)),
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size.fromHeight(52), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700, fontSize: 15)),
                            onPressed: _fromLibrary,
                            icon: const Icon(Icons.photo_library_outlined),
                            label: Text(wide ? 'Mở ảnh từ máy' : 'Chọn từ thư viện ảnh'),
                          ),
                          const SizedBox(height: 10),
                          Row(children: [
                            if (!wide) ...[
                              Expanded(child: _outlined(context, Icons.photo_camera_outlined, 'Chụp ảnh', _fromCamera)),
                              const SizedBox(width: 10),
                            ],
                            Expanded(child: _outlined(context, Icons.raw_on_outlined, 'Tệp RAW', _fromRaw)),
                          ]),
                        ]),
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverToBoxAdapter(
                      child: Row(children: [
                        Expanded(child: Text(_selecting ? 'Đã chọn ${s.selected.length}' : 'Đang chỉnh sửa', style: serifTitle(context, size: 18))),
                        if (_selecting) TextButton(onPressed: s.selectAll, child: const Text('Chọn tất cả')),
                        if (s.photos.isNotEmpty)
                          FilledButton.tonal(
                            onPressed: () => setState(() {
                              _selecting = !_selecting;
                              s.selected.clear();
                            }),
                            child: Text(_selecting ? 'Xong' : 'Chọn'),
                          ),
                      ]),
                    ),
                  ),
                  if (s.photos.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text('Ảnh bạn mở sẽ hiện ở đây để chỉnh tiếp.', textAlign: TextAlign.center, style: TextStyle(color: tk.muted)),
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    sliver: SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, crossAxisSpacing: 8, mainAxisSpacing: 8, childAspectRatio: .72),
                      itemCount: s.photos.length,
                      itemBuilder: (context, i) => _HomeTile(
                        index: i,
                        selecting: _selecting,
                        onOpen: () {
                          s.open(i);
                          _openEditor();
                        },
                      ),
                    ),
                  ),
                ]),
              ),
              if (_mode == 0 && _selecting && s.selected.isNotEmpty)
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  decoration: BoxDecoration(color: tk.panel, border: Border(top: BorderSide(color: tk.border))),
                  child: Row(children: [
                    if (s.clipboard != null) ...[
                      Expanded(
                        child: FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size.fromHeight(46)),
                          onPressed: () => s.pasteSettings(to: s.selected),
                          child: const Text('Dán chỉnh sửa', maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Tooltip(
                        message: 'Ảnh gốc trong máy vẫn còn',
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(foregroundColor: tk.danger, side: BorderSide(color: tk.border), minimumSize: const Size.fromHeight(46)),
                          onPressed: s.removeSelected,
                          icon: const Icon(Icons.delete_outline, size: 18),
                          label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Bỏ khỏi danh sách', maxLines: 1)),
                        ),
                      ),
                    ),
                  ]),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _outlined(BuildContext context, IconData icon, String label, VoidCallback on) {
    final tk = context.tk;
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(foregroundColor: tk.text, side: BorderSide(color: tk.border), minimumSize: const Size.fromHeight(48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w600)),
      onPressed: on,
      icon: Icon(icon, size: 19),
      label: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1)),
    );
  }
}

class _HomeTile extends StatelessWidget {
  const _HomeTile({required this.index, required this.selecting, required this.onOpen});
  final int index;
  final bool selecting;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final tk = context.tk;
    final ph = s.photos[index];
    final sel = s.selected.contains(index);
    final dots = ph.touchedTools.where((id) => toolById(id).isAI).take(4).toList();
    final ago = DateTime.now().difference(ph.edited);
    final when = ago.inMinutes < 1 ? 'Vừa xong' : ago.inHours < 1 ? '${ago.inMinutes} phút trước' : ago.inDays < 1 ? '${ago.inHours} giờ trước' : '${ph.edited.day}/${ph.edited.month}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: GestureDetector(
          onTap: selecting ? () => s.toggleSelect(index) : onOpen,
          child: Stack(fit: StackFit.expand, children: [
            Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(10), border: sel ? Border.all(color: tk.accent, width: 2) : null),
              child: ph.thumb == null
                  ? (ph.error != null ? Icon(Icons.broken_image_outlined, color: tk.muted) : const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))))
                  : RgbaImageView(image: ph.thumb, fit: BoxFit.cover),
            ),
            Positioned(
              left: 6,
              bottom: 6,
              child: Row(children: [
                for (final id in dots)
                  Container(margin: const EdgeInsets.only(right: 3), width: 8, height: 8, decoration: BoxDecoration(color: toolById(id).hue.of(context), shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.5))),
              ]),
            ),
            if (selecting)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: sel ? tk.accent : const Color(0x59141210), border: Border.all(color: Colors.white, width: 2)),
                  child: sel ? Icon(Icons.check, size: 14, color: tk.onAccent) : null,
                ),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 4),
      Text(when, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: tk.muted)),
    ]);
  }
}

/// Công tắc lớn ở trang chủ: Chỉnh ảnh · Video (viên trượt kiểu dock của Whale).
class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({required this.selected, required this.onSelect});
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    const items = [(Icons.auto_fix_high_outlined, 'Chỉnh ảnh'), (Icons.movie_creation_outlined, 'Video')];
    return Container(
      height: 54,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(27)),
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth / items.length;
        return Stack(children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            left: selected * w,
            top: 0,
            bottom: 0,
            width: w,
            child: Container(
              decoration: BoxDecoration(
                color: tk.panel,
                borderRadius: BorderRadius.circular(22),
                boxShadow: const [BoxShadow(color: Color(0x1F000000), blurRadius: 8, offset: Offset(0, 2))],
              ),
            ),
          ),
          Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onSelect(i);
                  },
                  child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(items[i].$1, size: 19, color: i == selected ? tk.accent : tk.muted),
                    const SizedBox(width: 6),
                    Text(items[i].$2, style: TextStyle(fontSize: 13.5, fontWeight: i == selected ? FontWeight.w800 : FontWeight.w600, color: i == selected ? tk.text : tk.muted)),
                  ]))),
                ),
              ),
          ]),
        ]);
      }),
    );
  }
}

/// Trang Video: tạo video mới hoặc bắt đầu từ một mẫu daily.
class _VideoHome extends StatelessWidget {
  const _VideoHome();

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final wide = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 22),
        sliver: SliverToBoxAdapter(
          child: Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(18), boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 20, offset: Offset(0, 6))]),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Ghép ảnh, clip thành video', style: serifTitle(context, size: 22)),
              const SizedBox(height: 4),
              Text('Chọn ảnh và clip, chọn mẫu, app tự cắt cảnh theo nhịp nhạc.', style: TextStyle(fontSize: 13, height: 1.5, color: tk.muted)),
              const SizedBox(height: 14),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size.fromHeight(52), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700, fontSize: 15)),
                onPressed: () => openVideoEditor(context),
                icon: const Icon(Icons.add_photo_alternate_outlined),
                label: const Text('Chọn ảnh, clip'),
              ),
            ]),
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverToBoxAdapter(child: Text('Mẫu daily', style: serifTitle(context, size: 18))),
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
        sliver: SliverToBoxAdapter(child: Text('Chạm một mẫu rồi chọn ảnh, clip. Đổi mẫu, nhạc, chữ được trong lúc làm.', style: TextStyle(fontSize: 12.5, color: tk.muted))),
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: wide ? 5 : 2, crossAxisSpacing: 12, mainAxisSpacing: 16, childAspectRatio: .52),
          itemCount: videoTemplates.length,
          itemBuilder: (context, i) => TemplateCard(
            template: videoTemplates[i],
            selected: false,
            width: double.infinity,
            onTap: () => openVideoEditor(context, templateId: videoTemplates[i].id),
          ),
        ),
      ),
    ]);
  }
}
