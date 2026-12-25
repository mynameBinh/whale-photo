import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/services.dart';

import 'package:provider/provider.dart';

import '../engine/pipeline.dart';
import '../state/editor_state.dart';
import '../state/theme_controller.dart';
import '../model/tools.dart';
import '../theme/serene_theme.dart';
import '../theme/tokens.dart';
import 'ic.dart';

/// Logo chữ S + tên SERENE. Bấm để về màn hình chính.
class SereneLogo extends StatelessWidget {
  const SereneLogo({super.key, this.onTap, this.subtitle, this.size = 30});
  final VoidCallback? onTap;
  final String? subtitle;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Semantics(
      button: onTap != null,
      label: 'Whale Photo – về màn hình chính',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(kRadius),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            // Cá voi cầm máy ảnh, đổi màu theo theme.
            Container(
              width: size * 1.25,
              height: size * 1.25,
              padding: EdgeInsets.all(size * .12),
              decoration: BoxDecoration(color: tk.accent.withValues(alpha: .14), shape: BoxShape.circle),
              child: Image.asset(context.watch<ThemeController>().preset.avatar, fit: BoxFit.contain, filterQuality: FilterQuality.medium),
            ),
            const SizedBox(width: 10),
            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Whale Photo', style: serifTitle(context, size: size * .62)),
              if (subtitle != null) Text(subtitle!, style: TextStyle(fontSize: 11, color: tk.muted)),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Hiện một RgbaImage (ảnh đã xử lý) bằng ui.Image.
class RgbaImageView extends StatefulWidget {
  const RgbaImageView({super.key, required this.image, this.fit = BoxFit.contain, this.onShown});

  /// Gọi khi ảnh vừa đổi đã giải mã xong và lên hình.
  final void Function(RgbaImage im)? onShown;
  final RgbaImage? image;
  final BoxFit fit;

  @override
  State<RgbaImageView> createState() => _RgbaImageViewState();
}

class _RgbaImageViewState extends State<RgbaImageView> {
  ui.Image? _ui;
  RgbaImage? _for;

  @override
  void initState() {
    super.initState();
    _convert();
  }

  @override
  void didUpdateWidget(RgbaImageView old) {
    super.didUpdateWidget(old);
    if (!identical(widget.image, _for)) _convert();
  }

  void _convert() {
    final im = widget.image;
    _for = im;
    if (im == null) {
      _show(null);
      return;
    }
    ui.decodeImageFromPixels(im.pixels, im.width, im.height, ui.PixelFormat.rgba8888, (out) {
      if (!mounted || !identical(_for, im)) {
        out.dispose();
        return;
      }
      _show(out);
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onShown?.call(im));
    });
  }

  void _show(ui.Image? im) {
    final old = _ui;
    setState(() => _ui = im);
    // RawImage giữ bản sao riêng nên trả ngay bộ nhớ của ảnh cũ được.
    old?.dispose();
  }

  @override
  void dispose() {
    _ui?.dispose();
    _ui = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final u = _ui;
    if (u == null) return const SizedBox.shrink();
    return RawImage(image: u, fit: widget.fit, filterQuality: FilterQuality.medium);
  }
}

/// Thanh trượt: nhãn, nút đặt lại (khi đã chỉnh), ô giá trị bấm để gõ số, vạch mặc định.
class ToolSlider extends StatelessWidget {
  const ToolSlider({
    super.key,
    required this.def,
    required this.value,
    required this.hue,
    required this.onChanged,
    required this.onStart,
    required this.onReset,
  });

  final SliderDef def;
  final double value;
  final Color hue;
  final ValueChanged<double> onChanged;
  final VoidCallback onStart, onReset;

  Future<void> _type(BuildContext context) async {
    final ctrl = TextEditingController(text: value.toStringAsFixed(def.fmt == ValueFormat.ev || def.fmt == ValueFormat.decimal ? 2 : 0));
    final v = await showDialog<double>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(def.label),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
          decoration: InputDecoration(helperText: 'Từ ${def.min.toStringAsFixed(0)} đến ${def.max.toStringAsFixed(0)}'),
          onSubmitted: (s) => Navigator.pop(c, double.tryParse(s.replaceAll(',', '.').replaceAll('−', '-'))),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Hủy')),
          FilledButton(onPressed: () => Navigator.pop(c, double.tryParse(ctrl.text.replaceAll(',', '.').replaceAll('−', '-'))), child: const Text('Xong')),
        ],
      ),
    );
    if (v != null) {
      onStart();
      onChanged(v.clamp(def.min, def.max));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final changed = (value - def.def).abs() > 1e-6;
    final frac = (def.def - def.min) / (def.max - def.min);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        Expanded(child: Text(def.label, style: const TextStyle(fontSize: 13))),
        if (changed)
          IconButton(
            tooltip: 'Đặt lại ${def.label}',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            color: tk.muted,
            onPressed: onReset,
            icon: const Icon(Ic.arrowCounterClockwise),
          ),
        Material(
          color: tk.sunk,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _type(context),
            child: Container(
              constraints: const BoxConstraints(minWidth: 52),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              alignment: Alignment.center,
              child: Text(def.format(value),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    fontWeight: changed ? FontWeight.w700 : FontWeight.w400,
                    color: changed ? hue : tk.muted,
                  )),
            ),
          ),
        ),
      ]),
      SizedBox(
        height: 34,
        child: LayoutBuilder(builder: (context, c) {
          const pad = 24.0; // lề mặc định của Slider
          final x = pad + (c.maxWidth - pad * 2) * frac;
          return Stack(alignment: Alignment.centerLeft, children: [
            Positioned.fill(
              // Chạm đúp để về mặc định; kéo qua mốc mặc định thì hít nhẹ + rung (như app Ảnh của iOS).
              child: GestureDetector(
                onDoubleTap: () {
                  HapticFeedback.mediumImpact();
                  onReset();
                },
                child: Slider(
                  value: value.clamp(def.min, def.max),
                  min: def.min,
                  max: def.max,
                  onChangeStart: (_) => onStart(),
                  onChanged: (v) {
                    final snap = (def.max - def.min) * .015;
                    final atDef = (v - def.def).abs() <= snap;
                    final wasDef = (value - def.def).abs() < 1e-6;
                    if (atDef && !wasDef) HapticFeedback.selectionClick();
                    onChanged(atDef ? def.def : v);
                  },
                ),
              ),
            ),
            if (changed) Positioned(left: x - 1, top: 9, child: IgnorePointer(child: Container(width: 2, height: 16, color: hue))),
          ]);
        }),
      ),
    ]);
  }
}

/// Hai nút hành động của công cụ: "Tự động" (tô màu) và thao tác tay (viền).
class ToolActions extends StatelessWidget {
  const ToolActions({super.key, required this.tool, required this.onPrimary, required this.onSecondary, this.height = 44});
  final ToolDef tool;
  final VoidCallback onPrimary, onSecondary;
  final double height;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius));
    return Row(children: [
      Expanded(
        child: FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: Size.fromHeight(height), backgroundColor: tk.accent, foregroundColor: tk.onAccent, shape: shape, textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700)),
          onPressed: onPrimary,
          icon: Icon(tool.id == 'erase' ? Ic.eraser : Ic.sparkle, size: 17),
          label: FittedBox(fit: BoxFit.scaleDown, child: Text(tool.primary, maxLines: 1)),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(minimumSize: Size.fromHeight(height), foregroundColor: tk.text, side: BorderSide(color: tk.border, width: 1.5), shape: shape, textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w600)),
          onPressed: onSecondary,
          child: Text(tool.secondary, overflow: TextOverflow.ellipsis),
        ),
      ),
    ]);
  }
}

/// Tab chữ có gạch chân (tầng thứ hai), cuộn ngang khi nhiều.
class UnderlineTabs extends StatelessWidget {
  const UnderlineTabs({super.key, required this.labels, required this.selected, required this.onSelect, this.dots});
  final List<String> labels;
  final List<Color?>? dots;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final scroll = labels.length > 4;
    Widget tab(int i) {
      final on = i == selected;
      final dot = dots?[i];
      return InkWell(
        onTap: () => onSelect(i),
        child: Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: on ? tk.text : Colors.transparent, width: 2.5))),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (dot != null) ...[Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)), const SizedBox(width: 6)],
            Text(labels[i], style: TextStyle(fontSize: 13, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? tk.text : tk.muted)),
          ]),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: tk.border))),
      child: scroll
          ? SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), child: Row(children: [for (var i = 0; i < labels.length; i++) tab(i)]))
          : Row(children: [for (var i = 0; i < labels.length; i++) Expanded(child: tab(i))]),
    );
  }
}

/// Công tắc chế độ nhỏ (vd. Tự động / Tự chỉnh).
class ModeToggle extends StatelessWidget {
  const ModeToggle({super.key, required this.labels, required this.selected, required this.onSelect});
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < labels.length; i++)
          GestureDetector(
            onTap: () => onSelect(i),
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: i == selected ? tk.panel : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                boxShadow: i == selected ? const [BoxShadow(color: Color(0x29000000), blurRadius: 3, offset: Offset(0, 1))] : null,
              ),
              child: Text(labels[i], style: TextStyle(fontSize: 12.5, fontWeight: i == selected ? FontWeight.w700 : FontWeight.w500, color: i == selected ? tk.text : tk.muted)),
            ),
          ),
      ]),
    );
  }
}

/// Chip lựa chọn (tỉ lệ, kiểu trang điểm, loại khuyết điểm…).
class PickChip extends StatelessWidget {
  const PickChip({super.key, required this.label, required this.selected, required this.onTap, this.swatch, this.hue, this.enabled = true});
  final String label;
  final bool selected, enabled;
  final VoidCallback onTap;
  final Color? swatch, hue;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Material(
      color: selected ? tk.panel : Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: BorderSide(color: selected ? (hue ?? tk.accent) : tk.border, width: 1.5)),
      child: InkWell(
        borderRadius: BorderRadius.circular(kRadius),
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (swatch != null) ...[Container(width: 12, height: 12, decoration: BoxDecoration(color: swatch, shape: BoxShape.circle)), const SizedBox(width: 6)],
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: enabled ? null : tk.muted.withValues(alpha: .5), fontWeight: selected ? FontWeight.w700 : FontWeight.w500))),
          ]),
        ),
      ),
    );
  }
}

const weekdays = ['Thứ Hai', 'Thứ Ba', 'Thứ Tư', 'Thứ Năm', 'Thứ Sáu', 'Thứ Bảy', 'Chủ Nhật'];

/// Điện thoại luôn dựng đứng (trừ màn quay); máy tính bảng xoay tự do.
void keepUpright(BuildContext context) => SystemChrome.setPreferredOrientations(MediaQuery.sizeOf(context).shortestSide < 600 ? const [DeviceOrientation.portraitUp] : const []);

/// Hỏi tên mới. Null khi thôi hoặc để trống.
Future<String?> askName(BuildContext context, String title, String now) async {
  final c = TextEditingController(text: now);
  final v = await showDialog<String>(
    context: context,
    builder: (x) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true, maxLength: 40, textCapitalization: TextCapitalization.sentences, onSubmitted: (t) => Navigator.pop(x, t)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(x), child: const Text('Hủy')),
        FilledButton(onPressed: () => Navigator.pop(x, c.text), child: const Text('Lưu')),
      ],
    ),
  );
  final t = v?.trim() ?? '';
  return t.isEmpty ? null : t;
}

OverlayEntry? _toast;

/// Lời báo ngắn nổi ở phía trên, tự tan; không che nút bấm và không chặn chạm.
void showSereneMessage(BuildContext context, String text) {
  final over = Overlay.maybeOf(context, rootOverlay: true);
  if (over == null) return;
  if (_toast?.mounted ?? false) _toast!.remove();
  late final OverlayEntry e;
  e = OverlayEntry(
    builder: (_) => _Toast(
      text: text,
      onDone: () {
        if (e.mounted) e.remove();
      },
    ),
  );
  _toast = e;
  over.insert(e);
}

class _Toast extends StatefulWidget {
  const _Toast({required this.text, required this.onDone});
  final String text;
  final VoidCallback onDone;

  @override
  State<_Toast> createState() => _ToastState();
}

class _ToastState extends State<_Toast> with SingleTickerProviderStateMixin {
  // Câu dài thì để lâu hơn cho kịp đọc.
  late final _c = AnimationController(vsync: this, duration: Duration(milliseconds: 1500 + widget.text.length * 45))..forward().whenCompleteOrCancel(() => mounted ? widget.onDone() : null);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    final ms = _c.duration!.inMilliseconds, edge = 180 / ms;
    return Positioned(
      left: 20,
      right: 20,
      top: MediaQuery.paddingOf(context).top + 58,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, child) {
            final t = (_c.value / edge).clamp(0.0, 1.0), out = ((1 - _c.value) / edge).clamp(0.0, 1.0);
            return Opacity(opacity: math.min(Curves.easeOut.transform(t), out), child: Transform.translate(offset: Offset(0, -10 * (1 - Curves.easeOutCubic.transform(t))), child: child));
          },
          child: Center(
            child: Semantics(
              liveRegion: true,
              child: Material(
                color: tk.isDark ? tk.sunk : tk.text,
                elevation: 6,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: tk.isDark ? BorderSide(color: tk.border) : BorderSide.none),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                    child: Text(widget.text, textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5, height: 1.35, fontWeight: FontWeight.w600, color: tk.isDark ? tk.text : tk.panel)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Nút giữ để xem ảnh gốc. Nghe thẳng ngón tay (không qua bộ nhận cử chỉ) nên giữ bao lâu, xê dịch
/// bao nhiêu cũng không tự nhả.
class CompareButton extends StatefulWidget {
  const CompareButton({super.key});

  @override
  State<CompareButton> createState() => _CompareButtonState();
}

class _CompareButtonState extends State<CompareButton> {
  int? _finger;
  EditorState? _s;

  void _end(PointerEvent e) {
    if (e.pointer != _finger) return;
    _finger = null;
    _s?.setShowOriginal(false);
  }

  @override
  void dispose() {
    final s = _s;
    if (_finger != null && s != null) WidgetsBinding.instance.addPostFrameCallback((_) => s.setShowOriginal(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = context.select<EditorState, bool>((s) => s.showOriginal);
    return Semantics(
      button: true,
      label: 'Giữ để xem ảnh gốc',
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_finger != null) return;
          _finger = e.pointer;
          (_s = context.read<EditorState>()).setShowOriginal(true);
        },
        onPointerUp: _end,
        onPointerCancel: _end,
        // Giữ chỗ trong đấu trường cử chỉ để ảnh bên dưới không bị kéo hay phóng theo.
        child: GestureDetector(
          onTap: () {},
          onLongPress: () {},
          child: Container(
            height: 40,
            constraints: const BoxConstraints(minWidth: 40),
            padding: EdgeInsets.symmetric(horizontal: on ? 14 : 10),
            decoration: BoxDecoration(color: const Color(0xCC141210), borderRadius: BorderRadius.circular(kRadius)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(on ? Ic.eye : Ic.squareSplitHorizontal, color: Colors.white, size: 20),
              if (on) const Padding(padding: EdgeInsets.only(left: 6), child: Text('Ảnh gốc', style: TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600))),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Đổi bảng trong cùng một khung: bảng cũ mờ đi nhanh ngay tại chỗ, bảng mới lướt nhẹ vào.
/// Cỡ của khung theo bảng mới ngay, nên bọc bằng [AnimatedSize] thì chiều cao cũng đổi êm.
class PanelSwap extends StatelessWidget {
  const PanelSwap({super.key, required this.child, this.shift = const Offset(0, 18), this.fill = false});

  /// Phải có key riêng cho từng bảng.
  final Widget child;

  /// Bảng mới lướt vào từ chỗ lệch này.
  final Offset shift;

  /// Khung có chiều cao cố định, các bảng đều phủ kín.
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context), now = child.key;
    return AnimatedSwitcher(
      duration: still ? Duration.zero : kMove,
      reverseDuration: still ? Duration.zero : const Duration(milliseconds: 110),
      layoutBuilder: (top, old) => Stack(fit: StackFit.passthrough, alignment: Alignment.bottomCenter, children: [
        for (final w in old) Positioned(key: w.key, left: 0, right: 0, bottom: 0, top: fill ? 0 : null, child: w),
        if (top != null) Positioned(key: top.key, child: top),
      ]),
      transitionBuilder: (child, a) {
        final came = child.key == now;
        return AnimatedBuilder(
          animation: a,
          builder: (_, child) {
            final v = a.value;
            return Opacity(
              opacity: came ? ((v - .18) / .55).clamp(0.0, 1.0) : v * v,
              child: Transform.translate(offset: came ? shift * (1 - kEase.transform(v)) : Offset.zero, child: child),
            );
          },
          child: RepaintBoundary(child: child),
        );
      },
      child: child,
    );
  }
}

/// Nút lún nhẹ dưới ngón tay, kéo đi thì nhả ra.
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.child});
  final Widget child;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  Offset? _down;

  void _set(Offset? p) {
    if ((p == null) != (_down == null)) setState(() => _down = p);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (e) => _set(e.position),
        onPointerMove: (e) {
          if (_down case final p? when (e.position - p).distance > 10) _set(null);
        },
        onPointerUp: (_) => _set(null),
        onPointerCancel: (_) => _set(null),
        child: AnimatedScale(scale: _down == null ? 1 : .92, duration: Duration(milliseconds: _down == null ? 200 : 90), curve: Curves.easeOut, child: widget.child),
      );
}

/// Báo chiều cao của [child] mỗi khi đổi.
class MeasureHeight extends SingleChildRenderObjectWidget {
  const MeasureHeight({super.key, required this.onChange, super.child});
  final ValueChanged<double> onChange;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasure(onChange);

  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) => (renderObject as _RenderMeasure).onChange = onChange;
}

class _RenderMeasure extends RenderProxyBox {
  _RenderMeasure(this.onChange);
  ValueChanged<double> onChange;
  double _last = -1;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == _last) return;
    final h = _last = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) => onChange(h));
  }
}

/// Phần thanh vạch dưới đáy iPhone: bảng tô kín xuống tận mép màn hình, nút nằm trên vạch.
double bottomGap(BuildContext context) => math.max(0, MediaQuery.viewPaddingOf(context).bottom - 8);
