import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../model/tools.dart';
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

/// Whale: ba cách chọn vùng. [wide]: trải đều hết bề ngang (điện thoại).
class WhaleModes extends StatelessWidget {
  const WhaleModes({super.key, this.wide = false});
  final bool wide;

  static const _icons = [Ic.selection, Ic.tilde, Ic.eraser];

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>(), tk = context.tk, now = s.modeFor('whale');
    final kids = [
      for (final (i, m) in toolById('whale').modes.indexed)
        Semantics(
          button: true,
          selected: i == now,
          child: InkWell(
            borderRadius: BorderRadius.circular(kRadius),
            onTap: () => s.setMode('whale', i),
            child: SizedBox(
              height: 62,
              width: 84,
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(_icons[i], size: 25, color: i == now ? tk.accent : tk.text),
                const SizedBox(height: 6),
                Text(m.label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: i == now ? tk.accent : tk.text)),
              ]),
            ),
          ),
        ),
    ];
    return wide ? Row(children: [for (final w in kids) Expanded(child: w)]) : Row(mainAxisSize: MainAxisSize.min, children: kids);
  }
}

/// Whale: dòng nhập câu lệnh và nút gửi. Vừa sửa xong thì có thêm nút vẽ lại kiểu khác.
class WhalePrompt extends StatefulWidget {
  const WhalePrompt({super.key});

  @override
  State<WhalePrompt> createState() => _WhalePromptState();
}

class _WhalePromptState extends State<WhalePrompt> {
  static var _kept = '';
  late final _text = TextEditingController(text: _kept);
  final _focus = FocusNode();

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final s = context.read<EditorState>(), text = _text.text.trim();
    if (s.busy) return;
    if (text.isEmpty) return _focus.requestFocus();
    _focus.unfocus();
    if (s.hasSelection && !await askCloud(context, s)) return;
    if (!await s.whaleEdit(text)) return;
    _kept = '';
    if (mounted) _text.clear();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>(), tk = context.tk;
    return Container(
      constraints: const BoxConstraints(minHeight: 50),
      decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
      padding: const EdgeInsets.fromLTRB(0, 4, 5, 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          child: TextField(
            controller: _text,
            focusNode: _focus,
            minLines: 1,
            maxLines: 3,
            maxLength: 500,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.send,
            textCapitalization: TextCapitalization.sentences,
            style: const TextStyle(fontSize: 15, height: 1.35),
            decoration: const InputDecoration(
              counterText: '',
              hintText: 'Nhập câu lệnh',
              isDense: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.fromLTRB(14, 11, 8, 11),
            ),
            onChanged: (v) => _kept = v,
            onSubmitted: (_) => _go(),
          ),
        ),
        if (s.canRepaintAgain(whale: true)) IconButton(tooltip: 'Vẽ lại kiểu khác', constraints: const BoxConstraints.tightFor(width: 42, height: 42), onPressed: s.repaintAgain, icon: Icon(Ic.arrowClockwise, size: 21, color: tk.text)),
        Semantics(
          button: true,
          label: 'Gửi câu lệnh',
          child: Material(
            color: tk.accent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: _go,
              child: SizedBox.square(
                dimension: 42,
                child: Center(child: s.busy ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: tk.onAccent)) : Icon(Ic.arrowUp, size: 21, color: tk.onAccent)),
              ),
            ),
          ),
        ),
      ]),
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
