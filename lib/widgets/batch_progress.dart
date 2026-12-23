import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/editor_state.dart';
import '../theme/tokens.dart';

/// Tấm phủ khi xuất cả lô: đang tới ảnh nào, bấm Dừng được.
class BatchProgress extends StatelessWidget {
  const BatchProgress({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<EditorState>();
    final b = s.batch;
    if (b == null) return const SizedBox.shrink();
    final tk = context.tk;
    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0x99000000),
        child: Center(
          child: Container(
            width: 280,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: tk.panel, borderRadius: BorderRadius.circular(kRadius)),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Đang lưu ảnh ${b.done + 1}/${b.total}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 14),
              LinearProgressIndicator(value: b.done / b.total, borderRadius: BorderRadius.circular(4), minHeight: 6),
              const SizedBox(height: 8),
              Align(alignment: Alignment.centerRight, child: TextButton(onPressed: s.stopBatch, child: const Text('Dừng'))),
            ]),
          ),
        ),
      ),
    );
  }
}
