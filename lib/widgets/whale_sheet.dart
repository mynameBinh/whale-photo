import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../engine/ai/cloud.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'ic.dart';

/// Hỏi một lần trước khi gửi gì lên mạng.
Future<bool> askCloud(BuildContext context, EditorState s) async {
  if (await s.cloudAllowed()) return true;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Dùng AI trên mạng?'),
      content: const Text('Khi bạn bấm nút, phần ảnh quanh vùng chọn và mô tả được gửi tới máy chủ của app trên Cloudflare để AI vẽ lại. Máy chủ của app không lưu ảnh.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Để sau')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Đồng ý')),
      ],
    ),
  );
  if (ok == true) await s.allowCloud();
  return ok == true;
}

/// Nút Tẩy: tẩy ngay trong máy, hoặc bằng AI trên mạng nếu đang chọn AI.
Future<void> runErase(BuildContext context, EditorState s) async {
  if (s.cloudErase && s.hasSelection && !await askCloud(context, s)) return;
  await s.eraseSelection();
}

/// Whale, sửa vùng: gõ mô tả rồi vẽ lại vùng đã chọn.
Future<void> openWhaleEdit(BuildContext context, EditorState s) async {
  if (!s.hasSelection) return s.whaleEdit('');
  final text = await _open(context, create: false);
  if (text == null || !context.mounted || !await askCloud(context, s)) return;
  await s.whaleEdit(text);
}

/// Whale, tạo ảnh: gõ mô tả, chọn tỉ lệ; ảnh mới mở ra như một ảnh vừa thêm.
Future<void> openWhaleCreate(BuildContext context) => _open(context, create: true);

Future<String?> _open(BuildContext context, {required bool create}) => showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 620),
      builder: (_) => WhaleSheet(create: create),
    );

class WhaleSheet extends StatefulWidget {
  const WhaleSheet({super.key, required this.create});
  final bool create;

  /// Tỉ lệ và cỡ ảnh tạo mới, đều quanh một triệu điểm ảnh.
  static const ratios = [('1:1', (1024, 1024)), ('3:4', (864, 1152)), ('4:3', (1152, 864)), ('9:16', (720, 1280)), ('16:9', (1280, 720))];

  @override
  State<WhaleSheet> createState() => _WhaleSheetState();
}

class _WhaleSheetState extends State<WhaleSheet> {
  static final _kept = {false: '', true: ''};
  static var _ratio = 1;
  static const _ideas = {
    false: ['Đổi áo thành màu đỏ', 'Thêm bó hoa', 'Bầu trời hoàng hôn', 'Thay bằng bãi cỏ'],
    true: ['Cá voi bơi giữa mây, tranh màu nước', 'Quán cà phê Đà Lạt buổi sáng, ảnh phim', 'Bãi biển hoàng hôn, nhìn từ trên cao'],
  };

  late final _text = TextEditingController(text: _kept[widget.create]);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _set(String v) => setState(() {
        _text.value = TextEditingValue(text: v, selection: TextSelection.collapsed(offset: v.length));
        _kept[widget.create] = v;
      });

  Future<void> _go() async {
    final text = _text.text.trim();
    if (text.isEmpty || _busy) return;
    if (!widget.create) return Navigator.pop(context, text);
    final s = context.read<EditorState>();
    if (!await askCloud(context, s) || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    FocusScope.of(context).unfocus();
    try {
      await s.whaleCreate(text, WhaleSheet.ratios[_ratio].$2);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is CloudError ? e.message : 'Không tạo được ảnh. Thử lại nhé.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, view = MediaQuery.of(context), keys = view.viewInsets.bottom;
    final ready = _text.text.trim().isNotEmpty && !_busy;
    return Padding(
      padding: EdgeInsets.only(bottom: keys > 0 ? keys + 12 : view.padding.bottom + 16),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _text,
              autofocus: true,
              enabled: !_busy,
              minLines: 3,
              maxLines: 5,
              maxLength: 500,
              textCapitalization: TextCapitalization.sentences,
              style: const TextStyle(fontSize: 15, height: 1.4),
              decoration: InputDecoration(
                counterText: '',
                hintText: widget.create ? 'Tả bức ảnh muốn tạo…' : 'Muốn đổi vùng này thành gì?',
                filled: true,
                fillColor: tk.sunk,
                contentPadding: const EdgeInsets.all(14),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide.none),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide(color: tk.accent, width: 1.5)),
              ),
              onChanged: (v) => setState(() => _kept[widget.create] = v),
            ),
          ),
          SizedBox(
            height: 50,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9), children: [
              for (final h in _ideas[widget.create]!)
                Padding(
                  padding: const EdgeInsets.only(right: 7),
                  child: Material(
                    color: tk.chip,
                    borderRadius: BorderRadius.circular(kRadius),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(kRadius),
                      onTap: _busy ? null : () => _set(h),
                      child: Container(alignment: Alignment.center, padding: const EdgeInsets.symmetric(horizontal: 12), child: Text(h, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tk.text))),
                    ),
                  ),
                ),
            ]),
          ),
          if (widget.create)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
              child: Row(children: [
                for (final (i, (name, (w, h))) in WhaleSheet.ratios.indexed) ...[
                  if (i > 0) const SizedBox(width: 7),
                  Expanded(child: _Ratio(label: name, shape: w / h, on: i == _ratio, onTap: _busy ? null : () => setState(() => _ratio = i))),
                ],
              ]),
            ),
          if (_error case final e?)
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text(e, style: TextStyle(fontSize: 13, height: 1.4, color: tk.danger))),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: tk.accent,
                foregroundColor: tk.onAccent,
                minimumSize: const Size.fromHeight(48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius)),
                textStyle: const TextStyle(fontFamily: 'WhaleSans', fontSize: 15, fontWeight: FontWeight.w700),
              ),
              onPressed: ready ? _go : null,
              child: _busy
                  ? Row(mainAxisSize: MainAxisSize.min, children: [
                      SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: tk.accent)),
                      const SizedBox(width: 10),
                      const Text('Đang vẽ…'),
                    ])
                  : Text(widget.create ? 'Tạo ảnh' : 'Sửa vùng này'),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Một tỉ lệ ảnh: khung nhỏ đúng dáng và tên.
class _Ratio extends StatelessWidget {
  const _Ratio({required this.label, required this.shape, required this.on, required this.onTap});
  final String label;
  final double shape;
  final bool on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, c = on ? tk.accent : tk.muted;
    return Semantics(
      button: true,
      selected: on,
      label: 'Tỉ lệ $label',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(kRadius),
        child: Container(
          height: 58,
          decoration: BoxDecoration(color: on ? tk.accent.withValues(alpha: .12) : tk.sunk, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: on ? tk.accent : Colors.transparent, width: 1.5)),
          child: ExcludeSemantics(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              SizedBox(
                height: 22,
                child: Center(child: Container(width: shape >= 1 ? 22 : 22 * shape, height: shape >= 1 ? 22 / shape : 22, decoration: BoxDecoration(border: Border.all(color: c, width: 1.5), borderRadius: BorderRadius.circular(3)))),
              ),
              const SizedBox(height: 5),
              Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: on ? tk.accent : tk.text)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Hai kiểu tẩy, nằm trên cùng của công cụ Tẩy.
class EraseKind extends StatelessWidget {
  const EraseKind({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    return Center(child: ModeToggle(labels: const ['Thường', 'AI'], selected: s.cloudErase ? 1 : 0, onSelect: (i) => s.setCloudErase(i == 1)));
  }
}

/// Icon của năm cách chọn vùng trong Whale.
const whaleModeIcons = [Ic.paintBrush, Ic.rectangle, Ic.circle, Ic.lasso, Ic.eraser];
