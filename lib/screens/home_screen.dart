import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../model/tools.dart';
import '../state/editor_state.dart';
import '../state/storage.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import '../widgets/common.dart';
import 'desktop_editor.dart';
import 'mobile_editor.dart';
import 'pick_photos.dart';
import 'settings_screen.dart';
import 'video_editor.dart';
import '../video/camera_roll.dart';
import '../video/project_store.dart';
import '../widgets/ic.dart';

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
  int _shelf = 0; // trong Video: 0 Daily, 1 Đang chỉnh

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _fetch());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Vừa quay xong rồi mở lại app. Đang ở màn khác thì đợi về trang chủ.
    if (state == AppLifecycleState.resumed && (ModalRoute.of(context)?.isCurrent ?? true)) _fetch();
    // iOS có thể tắt app bất cứ lúc nào khi ở nền: ghi chỉnh sửa ngay.
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused || state == AppLifecycleState.hidden) context.read<EditorState>().flush();
  }

  @override
  void didHaveMemoryPressure() => context.read<EditorState>().trimMemory();

  Future<void> _openEditor() async {
    final wide = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final s = context.read<EditorState>();
    unawaited(RollSync.instance.hold());
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => wide ? const DesktopEditor() : const MobileEditor()));
    s.leaveEditor();
    if (mounted) unawaited(_fetch());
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

  /// Video quay bằng camera của máy tự vào daily của ngày đó.
  Future<void> _fetch() async {
    final n = await RollSync.instance.run();
    if (n > 0 && mounted && _mode == 1) showSereneMessage(context, 'Đã thêm $n video vào Daily.');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    keepUpright(context);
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
                  const Expanded(child: Align(alignment: Alignment.centerLeft, child: FittedBox(fit: BoxFit.scaleDown, child: SereneLogo(size: 32)))),
                  IconButton(tooltip: 'Cài đặt', onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())), icon: Icon(Ic.gearSix, color: tk.muted)),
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
              if (_mode == 1) Expanded(child: _VideoHome(shelf: _shelf, onFetch: _fetch, onShelf: (i) => setState(() => _shelf = i))),
              if (_mode == 0)
              Expanded(
                child: CustomScrollView(slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 22),
                    sliver: SliverToBoxAdapter(
                      child: Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(kRadius), boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 20, offset: Offset(0, 6))]),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Text('Chọn ảnh để bắt đầu', style: serifTitle(context, size: 22)),
                          const SizedBox(height: 4),
                          Text('Mở ảnh rồi chọn công cụ. Mỗi mục có nút Tự động khi bạn cần.', style: TextStyle(fontSize: 13, height: 1.5, color: tk.muted)),
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size.fromHeight(52), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius)), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700, fontSize: 15)),
                            onPressed: _fromLibrary,
                            icon: const Icon(Ic.images),
                            label: Text(wide ? 'Mở ảnh từ máy' : 'Chọn từ thư viện ảnh'),
                          ),
                          const SizedBox(height: 10),
                          Row(children: [
                            if (!wide) ...[
                              Expanded(child: _outlined(context, Ic.camera, 'Chụp ảnh', _fromCamera)),
                              const SizedBox(width: 10),
                            ],
                            Expanded(child: _outlined(context, Ic.fileImage, 'Tệp RAW', _fromRaw)),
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
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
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
                          icon: const Icon(Ic.trash, size: 18),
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
      style: OutlinedButton.styleFrom(foregroundColor: tk.text, side: BorderSide(color: tk.border), minimumSize: const Size.fromHeight(48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius)), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w600)),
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
              decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius), border: sel ? Border.all(color: tk.accent, width: 2) : null),
              child: ph.thumb == null
                  ? (ph.error != null ? Icon(Ic.imageBroken, color: tk.muted) : const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))))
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
                  child: sel ? Icon(Ic.check, size: 14, color: tk.onAccent) : null,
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
    const items = [(Ic.image, 'Chỉnh ảnh'), (Ic.filmSlate, 'Video')];
    return Container(
      height: 54,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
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
                borderRadius: BorderRadius.circular(kRadius),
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

/// Trang Video: ngăn Daily (mỗi ngày một dự án từ các đoạn quay) và ngăn Đang chỉnh.
class _VideoHome extends StatefulWidget {
  const _VideoHome({required this.shelf, required this.onShelf, required this.onFetch});
  final int shelf;
  final Future<void> Function() onFetch;
  final ValueChanged<int> onShelf;
  @override
  State<_VideoHome> createState() => _VideoHomeState();
}

class _VideoHomeState extends State<_VideoHome> {
  List<VideoProjectInfo>? _projects;
  late final _pages = PageController(initialPage: widget.shelf);
  final _roll = RollSync.instance;
  int _had = 0;

  @override
  void initState() {
    super.initState();
    _roll.addListener(_onRoll);
    _had = _roll.done;
    reload();
    WidgetsBinding.instance.addPostFrameCallback((_) => _greet());
  }

  /// Lần đầu tới Daily thì hỏi quyền xem thư viện, ngay ở chỗ thấy nó dùng để làm gì.
  Future<void> _greet() async {
    if (widget.shelf == 0 && await _roll.greet() && mounted) await widget.onFetch();
  }

  /// Thêm xong video nào thì hiện ngay video đó.
  void _onRoll() {
    if (!mounted) return;
    if (_roll.done != _had) {
      _had = _roll.done;
      reload();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _roll.removeListener(_onRoll);
    _pages.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_VideoHome old) {
    super.didUpdateWidget(old);
    if (_pages.hasClients && _pages.page?.round() != widget.shelf) _go(widget.shelf);
  }

  void _go(int i) => _pages.animateToPage(i, duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic);

  Future<void> reload() async {
    List<VideoProjectInfo> list;
    try {
      list = await VideoProjects.list();
    } catch (_) {
      list = const [];
    }
    if (mounted) setState(() => _projects = list);
  }

  /// Làm việc với một dự án: đợi video đang chép dở vào xong, xong việc thì lấy tiếp.
  Future<void> _after(Future<void> Function() f) async {
    await _roll.hold();
    if (!mounted) return;
    await f();
    // Trình làm video ghi lần cuối khi màn của nó đóng hẳn.
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await reload();
    if (mounted) await widget.onFetch();
  }

  Future<void> _rename(VideoProjectInfo p) async {
    final v = await askName(context, p.daily == null ? 'Đổi tên dự án' : 'Đặt tên cho ngày này', p.daily != null && !p.named ? '' : p.name);
    if (v == null) return;
    await VideoProjects.rename(p.id, v);
    await reload();
  }

  Future<void> _delete(VideoProjectInfo p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => AlertDialog(
        title: Text('Xóa "${p.daily != null && !p.named ? 'Daily ${dmy(p.daily!)}' : p.name}"?'),
        content: Text('Dự án bị xóa hẳn, trả lại ${fmtBytes(p.bytes)}. Ảnh, clip trong thư viện và video đã xuất vẫn còn. Đoạn quay ngay trong app chỉ nằm ở dự án này nên sẽ mất theo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Giữ lại')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: context.tk.danger), onPressed: () => Navigator.pop(x, true), child: const Text('Xóa dự án')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await VideoProjects.delete(p.id);
    } catch (_) {
      if (mounted) showSereneMessage(context, 'Chưa xóa được dự án này.');
    }
    await reload();
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final list = _projects ?? const <VideoProjectInfo>[];
    final days = [for (final p in list) if (p.daily != null) p]..sort((a, b) => b.daily!.compareTo(a.daily!));
    final works = [for (final p in list) if (p.daily == null) p];
    if (wide) {
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: Column(children: [_ShelfTabs(counts: [days.length], selected: 0, onSelect: null), Expanded(child: _daily(days))])),
        Expanded(child: Column(children: [_ShelfTabs(from: 1, counts: [works.length], selected: 1, onSelect: null), Expanded(child: _works(works))])),
      ]);
    }
    return Column(children: [
      _ShelfTabs(counts: [days.length, works.length], selected: widget.shelf, onSelect: widget.onShelf),
      Expanded(child: PageView(controller: _pages, onPageChanged: widget.onShelf, children: [_daily(days), _works(works)])),
    ]);
  }

  Widget _daily(List<VideoProjectInfo> days) => Column(children: [
        AnimatedSize(
          duration: kMove,
          curve: kEase,
          alignment: Alignment.topCenter,
          child: _roll.busy ? _RollBusy(done: _roll.done, total: _roll.total) : (_roll.blocked ? _RollAsk(onAllow: _allow, onClose: () => _roll.setOn(false)) : const SizedBox(width: double.infinity)),
        ),
        Expanded(child: _days(days)),
      ]);

  Future<void> _allow() async {
    await _roll.allow(again: true);
    if (mounted) await widget.onFetch();
  }

  Widget _days(List<VideoProjectInfo> days) {
    final tk = context.tk;
    if (_projects == null) return const SizedBox();
    if (days.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 60),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Ic.calendarBlank, size: 40, color: tk.muted),
            const SizedBox(height: 12),
            Text('Chưa có daily nào', style: serifTitle(context, size: 17)),
          ]),
        ),
      );
    }
    // Gom theo tháng, mới nhất ở trên.
    final months = <(int, int), List<VideoProjectInfo>>{};
    for (final p in days) {
      (months[(p.daily!.year, p.daily!.month)] ??= []).add(p);
    }
    return CustomScrollView(slivers: [
      for (final MapEntry(key: (y, m), value: ps) in months.entries) ...[
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
          sliver: SliverToBoxAdapter(child: Text('Tháng $m, $y', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tk.muted))),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 132, crossAxisSpacing: 10, mainAxisSpacing: 14, childAspectRatio: .56),
            itemCount: ps.length,
            itemBuilder: (context, i) => _DayCard(project: ps[i], onOpen: () => _after(() => openVideoProject(context, ps[i].id)), onRename: () => _after(() => _rename(ps[i])), onDelete: () => _after(() => _delete(ps[i]))),
          ),
        ),
      ],
      const SliverToBoxAdapter(child: SizedBox(height: 28)),
    ]);
  }

  Widget _works(List<VideoProjectInfo> list) {
    if (_projects == null) return const SizedBox();
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 210, crossAxisSpacing: 12, mainAxisSpacing: 14, childAspectRatio: .66),
      itemCount: list.length + 1,
      itemBuilder: (context, i) => i == 0
          ? _NewCard(onTap: () => _after(() => newVideoProject(context)))
          : _ProjectCard(project: list[i - 1], onOpen: () => _after(() => openVideoProject(context, list[i - 1].id)), onRename: () => _rename(list[i - 1]), onDelete: () => _delete(list[i - 1])),
    );
  }
}

/// Đang thêm video từ thư viện vào daily.
class _RollBusy extends StatelessWidget {
  const _RollBusy({required this.done, required this.total});
  final int done, total;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Row(children: [
        SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2.2, value: total > 1 ? (done - .5) / total : null, backgroundColor: tk.border, color: tk.accent)),
        const SizedBox(width: 10),
        Expanded(child: Text('Đang thêm video $done/$total', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: tk.muted, fontFeatures: const [FontFeature.tabularFigures()]))),
      ]),
    );
  }
}

/// Chưa được xem thư viện: một nút để cho phép.
class _RollAsk extends StatelessWidget {
  const _RollAsk({required this.onAllow, required this.onClose});
  final VoidCallback onAllow, onClose;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.fromLTRB(14, 8, 2, 8),
      decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: tk.border)),
      child: Row(children: [
        Icon(Ic.videoCameraFill, size: 22, color: tk.accent),
        const SizedBox(width: 12),
        Expanded(child: Text('Tự thêm video quay trong ngày', style: TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w700, color: tk.text))),
        const SizedBox(width: 8),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius)), textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700, fontSize: 13.5)),
          onPressed: onAllow,
          child: const Text('Cho phép'),
        ),
        IconButton(tooltip: 'Không dùng', onPressed: onClose, icon: Icon(Ic.x, size: 18, color: tk.muted)),
      ]),
    );
  }
}

/// Hai ngăn của trang Video, gạch chân chạy theo ngăn đang xem.
class _ShelfTabs extends StatelessWidget {
  const _ShelfTabs({this.from = 0, required this.counts, required this.selected, required this.onSelect});
  final int from, selected;
  final List<int> counts;
  final ValueChanged<int>? onSelect;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    const names = ['Daily', 'Đang chỉnh'];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: DecoratedBox(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: tk.border))),
        child: SizedBox(
          height: 46,
          child: Row(children: [
            for (var k = 0; k < counts.length; k++)
              Expanded(
                child: Semantics(
                  button: onSelect != null,
                  selected: from + k == selected,
                  child: InkWell(
                    onTap: onSelect == null
                        ? null
                        : () {
                            HapticFeedback.selectionClick();
                            onSelect!(from + k);
                          },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(border: Border(bottom: BorderSide(width: 2.5, color: from + k == selected ? tk.accent : tk.accent.withValues(alpha: 0)))),
                      child: Text.rich(
                        TextSpan(text: names[from + k], children: [if (counts[k] > 0) TextSpan(text: '  ${counts[k]}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tk.muted))]),
                        maxLines: 1,
                        style: TextStyle(fontSize: 15, fontWeight: from + k == selected ? FontWeight.w800 : FontWeight.w600, color: from + k == selected ? tk.text : tk.muted),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Ô đầu của ngăn Đang chỉnh.
class _NewCard extends StatelessWidget {
  const _NewCard({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Column(children: [
      Expanded(
        child: Material(
          color: tk.accent,
          borderRadius: BorderRadius.circular(kRadius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Ic.plus, size: 38, color: tk.onAccent),
                const SizedBox(height: 6),
                Text('Tạo video mới', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: tk.onAccent)),
              ]),
            ),
          ),
        ),
      ),
      const SizedBox(height: 46),
    ]);
  }
}

/// Một ngày: ảnh bìa, số ngày thật to, tên người dùng đặt.
class _DayCard extends StatelessWidget {
  const _DayCard({required this.project, required this.onOpen, required this.onRename, required this.onDelete});
  final VideoProjectInfo project;
  final VoidCallback onOpen, onRename, onDelete;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, p = project, d = p.daily!;
    final secs = p.seconds.round();
    return GestureDetector(
      onTap: onOpen,
      onLongPress: onRename,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(kRadius),
            child: Stack(fit: StackFit.expand, children: [
              ColoredBox(color: tk.sunk),
              if (p.cover != null) Image.memory(p.cover!, fit: BoxFit.cover, gaplessPlayback: true),
              const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.center, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0xB3000000)]))),
              Positioned(
                left: 9,
                right: 6,
                bottom: 5,
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('${d.day}', style: const TextStyle(color: Colors.white, fontSize: 30, height: 1.1, fontWeight: FontWeight.w800)),
                  const Spacer(),
                  Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}', style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700))),
                ]),
              ),
              Positioned(top: 0, right: 0, child: _More(onRename: onRename, onDelete: onDelete, onPhoto: true)),
            ]),
          ),
        ),
        SizedBox(
          height: 42,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.named ? p.name : weekdays[d.weekday - 1], maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tk.text)),
            Text(dmy(d), maxLines: 1, style: TextStyle(fontSize: 11.5, color: tk.muted)),
          ]),
        ),
      ]),
    );
  }
}

class _More extends StatelessWidget {
  const _More({required this.onRename, required this.onDelete, this.onPhoto = false});
  final VoidCallback onRename, onDelete;
  final bool onPhoto;

  @override
  Widget build(BuildContext context) => PopupMenuButton<int>(
        tooltip: 'Tùy chọn',
        padding: EdgeInsets.zero,
        icon: Icon(Ic.dotsThree, color: onPhoto ? Colors.white : context.tk.muted, shadows: onPhoto ? const [Shadow(blurRadius: 6, color: Color(0xB3000000))] : null),
        onSelected: (v) => v == 0 ? onRename() : onDelete(),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 0, child: Text('Đổi tên')),
          PopupMenuItem(value: 1, child: Text('Xóa')),
        ],
      );
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({required this.project, required this.onOpen, required this.onRename, required this.onDelete});
  final VideoProjectInfo project;
  final VoidCallback onOpen, onRename, onDelete;

  String get _when {
    final now = DateTime.now(), d = project.edited;
    final days = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
    return switch (days) { 0 => 'hôm nay', 1 => 'hôm qua', _ => '${d.day}.${d.month}' };
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final p = project;
    final secs = p.seconds.round();
    return GestureDetector(
      onTap: onOpen,
      onLongPress: onRename,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(kRadius),
            child: Stack(fit: StackFit.expand, children: [
              ColoredBox(color: tk.sunk),
              if (p.cover != null) Image.memory(p.cover!, fit: BoxFit.cover, gaplessPlayback: true) else Icon(Ic.filmSlate, size: 34, color: tk.muted),
              Positioned(
                left: 8,
                bottom: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(color: const Color(0x99000000), borderRadius: BorderRadius.circular(8)),
                  child: Text('${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}  ·  ${fmtBytes(p.bytes)}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
                ),
              ),
            ]),
          ),
        ),
        SizedBox(
          height: 46,
          child: Row(children: [
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tk.text)),
                Text('${p.count} cảnh · $_when', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: tk.muted)),
              ]),
            ),
            _More(onRename: onRename, onDelete: onDelete),
          ]),
        ),
      ]),
    );
  }
}
