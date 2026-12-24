import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../engine/filters.dart';
import '../engine/image_io.dart';
import '../engine/photo_file.dart';
import '../engine/pipeline.dart';
import '../state/editor_state.dart';
import '../theme/tokens.dart';
import '../video/composer.dart';
import '../video/effects.dart';
import '../video/look.dart';
import '../video/media.dart';
import '../video/music.dart';
import '../video/notes.dart';
import '../video/scenes.dart';
import '../video/speed.dart';
import '../video/templates.dart';
import '../video/transitions.dart';
import '../video/video_state.dart';
import 'color_pick.dart';
import 'common.dart';
import 'lut_strip.dart';
import 'preset_panel.dart' show importLutFile;
import 'video_timeline.dart';
import 'ic.dart';

/// Khung chung của một bảng công cụ: tiêu đề, nút phụ, nút xong; nội dung bên dưới.
class ToolPanel extends StatelessWidget {
  const ToolPanel({super.key, required this.title, this.heading, required this.onClose, required this.child, this.actions = const []});
  final String title;

  /// Thay cho dòng tiêu đề.
  final Widget? heading;
  final VoidCallback? onClose;
  final List<Widget> actions;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Column(children: [
      SizedBox(
        height: 46,
        child: Row(children: [
          const SizedBox(width: 16),
          Expanded(child: heading ?? Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: tk.text))),
          for (final a in actions) Padding(padding: const EdgeInsets.only(left: 6), child: a),
          if (onClose == null) const SizedBox(width: 12) else IconButton(tooltip: 'Xong', onPressed: onClose, icon: Icon(Ic.check, color: tk.text)),
        ]),
      ),
      Expanded(child: child),
    ]);
  }
}

/// Nút tự động của các bảng video: khác hẳn nút thường.
class AutoPill extends StatelessWidget {
  const AutoPill({super.key, required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    void go() {
      HapticFeedback.mediumImpact();
      onTap();
    }

    // Máy hẹp: chỉ còn biểu tượng.
    if (MediaQuery.sizeOf(context).width < 360) {
      return IconButton.filled(
        style: IconButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(38, 34), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius))),
        tooltip: label,
        onPressed: go,
        icon: const Icon(Ic.sparkle, size: 16),
      );
    }
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: tk.accent,
        foregroundColor: tk.onAccent,
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w700, fontSize: 12.5),
      ),
      onPressed: go,
      icon: const Icon(Ic.sparkle, size: 15),
      label: Text(label),
    );
  }
}

class PanelButton extends StatelessWidget {
  const PanelButton(this.label, this.onTap, {super.key, this.on = false});
  final String label;
  final VoidCallback onTap;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: tk.text,
        side: BorderSide(color: on ? tk.accent : tk.border, width: on ? 1.5 : 1),
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: 11),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontFamily: 'WhaleSans', fontWeight: FontWeight.w600, fontSize: 12.5),
      ),
      onPressed: onTap,
      child: Text(label),
    );
  }
}

/// Hàng tên nhóm trên dải thẻ.
class GroupTabs<T> extends StatelessWidget {
  const GroupTabs({super.key, required this.values, required this.selected, required this.label, required this.onPick});
  final List<T> values;
  final T selected;
  final String Function(T v) label;
  final ValueChanged<T> onPick;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return SizedBox(
      height: 34,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
        for (final g in values)
          Padding(
            padding: const EdgeInsets.only(right: 18),
            child: InkWell(
              onTap: () => onPick(g),
              child: Center(child: Text(label(g), style: TextStyle(fontSize: 13, fontWeight: selected == g ? FontWeight.w700 : FontWeight.w500, color: selected == g ? tk.accent : tk.muted))),
            ),
          ),
      ]),
    );
  }
}

/// Dải thẻ cuộn ngang, mỗi thẻ tự chạy cho xem trước. [paint] nhận giây trôi của vòng xem trước.
class LiveStrip<T> extends StatefulWidget {
  const LiveStrip({super.key, required this.values, required this.selected, required this.label, required this.paint, required this.onTap, this.size = const Size(68, 90), this.repaint, this.still = false});
  final List<T> values;
  final T? selected;
  final String Function(T v) label;
  final void Function(Canvas c, Size size, T v, double seconds) paint;
  final ValueChanged<T> onTap;
  final Size size;
  final Listenable? repaint;

  /// Thẻ đứng yên, không cần đồng hồ.
  final bool still;

  @override
  State<LiveStrip<T>> createState() => _LiveStripState<T>();
}

class _LiveStripState<T> extends State<LiveStrip<T>> {
  final _t = ValueNotifier<double>(0);

  /// Thẻ mẫu nhỏ chạy 15 hình mỗi giây là đủ thấy chuyển động; chạy theo tần số màn hình chỉ làm nóng máy.
  Timer? _timer;
  late final ScrollController _scroll;

  @override
  void initState() {
    super.initState();
    final i = widget.selected == null ? 0 : widget.values.indexOf(widget.selected as T);
    // Mở ra là thấy ngay kiểu đang dùng.
    _scroll = ScrollController(initialScrollOffset: math.max(0, (i - 1) * (widget.size.width + 10)));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = widget.still || MediaQuery.disableAnimationsOf(context);
    final on = !still && TickerMode.valuesOf(context).enabled;
    if (!on) _timer?.cancel();
    if (still) _t.value = .8;
    if (on && _timer?.isActive != true) _timer = Timer.periodic(const Duration(microseconds: 1000000 ~/ 15), (_) => _t.value += 1 / 15);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _t.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.sizeOf(context).width >= 900) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Wrap(spacing: 10, runSpacing: 10, children: [for (var i = 0; i < widget.values.length; i++) SizedBox(height: widget.size.height + 26, child: _card(context, i))]),
      );
    }
    return SizedBox(
      height: widget.size.height + 26,
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: widget.values.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: _card,
      ),
    );
  }

  Widget _card(BuildContext context, int i) {
    final tk = context.tk;
          final v = widget.values[i], on = v == widget.selected;
          return Semantics(
            button: true,
            selected: on,
            label: widget.label(v),
            excludeSemantics: true,
            child: GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                widget.onTap(v);
              },
              child: SizedBox(
                width: widget.size.width,
                child: Column(children: [
                  Container(
                    height: widget.size.height,
                    foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: on ? tk.accent : tk.border, width: on ? 2.5 : 1)),
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius)),
                    child: RepaintBoundary(child: CustomPaint(size: widget.size, painter: _LivePainter<T>(v, widget.paint, Listenable.merge([_t, widget.repaint]), _t))),
                  ),
                  const SizedBox(height: 6),
                  FittedBox(fit: BoxFit.scaleDown, child: Text(widget.label(v), maxLines: 1, style: TextStyle(fontSize: 11.5, height: 1.2, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? tk.text : tk.muted))),
                ]),
              ),
            ),
          );
  }
}

class _LivePainter<T> extends CustomPainter {
  _LivePainter(this.v, this.f, Listenable repaint, this.t) : super(repaint: repaint);
  final T v;
  final void Function(Canvas c, Size size, T v, double seconds) f;
  final ValueNotifier<double> t;

  @override
  void paint(Canvas c, Size size) {
    c.clipRect(Offset.zero & size);
    f(c, size, v, t.value);
  }

  @override
  bool shouldRepaint(_LivePainter<T> old) => true;
}

/// Hình nhỏ của một cảnh, giữ sẵn để các thẻ vẽ lại liên tục mà không tốn sức.
class _Stills {
  final _made = <String, ui.Image>{};
  static const size = Size(68, 90);

  ui.Image? of(VideoState s, Shot shot, double t) {
    if (!s.items[shot.items.first].ready) return null;
    final key = '${shot.index}|${t.toStringAsFixed(2)}|${s.timeline.hashCode}';
    final had = _made[key];
    if (had != null) return had;
    if (_made.length > 5) dispose();
    return _made[key] = s.composer(pixelRatio: 2.5).still(shot, t, size);
  }

  void dispose() {
    for (final im in _made.values) {
      im.dispose();
    }
    _made.clear();
  }
}

void _fill(Canvas c, Size size, ui.Image im) => c.drawImageRect(im, Offset.zero & Size(im.width.toDouble(), im.height.toDouble()), Offset.zero & size, Paint()..filterQuality = FilterQuality.medium);

double _fakeBeat(double t) => math.exp(-(t % .55) / .13);

// ───────────────────────── Chuyển cảnh ─────────────────────────

class TransitionPanel extends StatefulWidget {
  const TransitionPanel({super.key, required this.state, required this.onClose, required this.onPlay});
  final VideoState state;
  final VoidCallback? onClose;

  /// Phát thử từ giây này tới giây kia.
  final void Function(double from, double to) onPlay;

  @override
  State<TransitionPanel> createState() => _TransitionPanelState();
}

class _TransitionPanelState extends State<TransitionPanel> {
  final _stills = _Stills();
  TransitionGroup? _group;

  VideoState get s => widget.state;

  @override
  void dispose() {
    _stills.dispose();
    super.dispose();
  }

  void _show(Shot shot) {
    final (_, d) = s.transitionInto(shot);
    widget.onPlay(math.max(0, shot.start - d / 2 - .5), math.min(s.duration, shot.start + d / 2 + .5));
  }

  @override
  Widget build(BuildContext context) {
    final m = s.cut;
    final i = m == null ? -1 : s.items.indexOf(m);
    final shot = i < 0 ? null : s.shotOf(i);
    if (shot == null || shot.index == 0) return const SizedBox();
    final prev = s.timeline.shots[shot.index - 1];
    final (kind, d) = s.transitionInto(shot);
    final values = [for (final t in VideoTransition.values) if (t == VideoTransition.cut || _group == null || t.group == _group) t];
    return ToolPanel(
      title: 'Chuyển cảnh',
      onClose: widget.onClose,
      actions: [
        AutoPill(
          label: 'Tự chọn',
          onTap: () async {
            await s.autoTransitions();
            if (!context.mounted) return;
            final n = s.timeline.shots.skip(1).where((x) => s.transitionInto(x).$2 > 0).length;
            showSereneMessage(context, n == 0 ? 'Các cảnh hợp với cắt thẳng, app giữ nguyên.' : 'Đã chọn cho cả video: $n chỗ có hiệu ứng, còn lại cắt thẳng.');
            _show(shot);
          },
        ),
        PanelButton('Cho tất cả', () {
          s.setTransition(kind);
          HapticFeedback.mediumImpact();
          showSereneMessage(context, 'Mọi chỗ cắt đều dùng "${kind.label}".');
        }),
      ],
      child: ListView(padding: EdgeInsets.only(bottom: 8 + bottomGap(context)), children: [
        GroupTabs<TransitionGroup?>(values: const [null, ...TransitionGroup.values], selected: _group, label: (g) => g?.label ?? 'Tất cả', onPick: (g) => setState(() => _group = g)),
        const SizedBox(height: 4),
        LiveStrip<VideoTransition>(
          key: ValueKey(_group),
          values: values,
          selected: kind,
          label: (t) => t.label,
          repaint: s.repaint,
          paint: (c, size, t, sec) {
            final a = _stills.of(s, prev, prev.end - .05), b = _stills.of(s, shot, shot.start + shot.length * .6);
            if (a == null || b == null) return;
            final p = ((sec % 1.9) - .35) / .9;
            if (p <= 0) return _fill(c, size, a);
            if (p >= 1) return _fill(c, size, b);
            TransitionPainter.paint(c, Offset.zero & size, a, b, t, p);
          },
          onTap: (t) {
            s.setTransition(t, into: m);
            _show(shot);
          },
        ),
        if (kind != VideoTransition.cut)
          _SliderRow(
            label: 'Độ dài',
            value: d.clamp(.15, 1.6).toDouble(),
            min: .15,
            max: 1.6,
            text: '${d.toStringAsFixed(1)} giây',
            onChanged: (v) => s.setTransitionSeconds(m!, v),
            onEnd: (_) => _show(shot),
          ),
      ]),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({required this.label, required this.value, required this.onChanged, this.min = 0, this.max = 1, required this.text, this.onEnd});
  final String label, text;
  final double value, min, max;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onEnd;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(children: [
        SizedBox(width: 92, child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tk.text))),
        Expanded(child: Slider(value: value.clamp(min, max), min: min, max: max, semanticFormatterCallback: (_) => text, onChanged: onChanged, onChangeEnd: onEnd)),
        SizedBox(width: 58, child: Text(text, textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: tk.muted, fontFeatures: const [FontFeature.tabularFigures()]))),
      ]),
    );
  }
}

/// Chọn áp cho cảnh đang đứng hay cả video.
class _ScopePick extends StatelessWidget {
  const _ScopePick(this.all, this.onChange);
  final bool all;
  final ValueChanged<bool> onChange;
  @override
  Widget build(BuildContext context) => ModeToggle(labels: const ['Cảnh này', 'Cả video'], selected: all ? 1 : 0, onSelect: (i) => onChange(i == 1));
}

// ───────────────────────── Hiệu ứng, chuyển động ─────────────────────────

class EffectPanel extends StatefulWidget {
  const EffectPanel({super.key, required this.state, required this.scene, required this.motion, required this.onClose, required this.onPlay});
  final VideoState state;

  /// Cảnh đang đứng (ở vạch phát, hoặc cảnh đang chọn).
  final Shot? scene;
  final bool motion;
  final VoidCallback? onClose;
  final void Function(double from, double to) onPlay;

  @override
  State<EffectPanel> createState() => _EffectPanelState();
}

class _EffectPanelState extends State<EffectPanel> {
  final _stills = _Stills();
  bool _all = false;
  late bool _motion = widget.motion;

  @override
  void dispose() {
    _stills.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state, shot = widget.scene;
    if (shot == null) return ToolPanel(title: widget.motion ? 'Chuyển động' : 'Hiệu ứng', onClose: widget.onClose, child: const _NoScene());
    final lead = s.items[shot.items.first], scene = _all ? null : lead;
    void play() => _all ? widget.onPlay(0, math.min(s.duration, 5)) : widget.onPlay(shot.start, math.min(shot.end, shot.start + 3));
    ui.Image? still() => _stills.of(s, shot, shot.start + shot.length * .6);
    return ToolPanel(
      title: '',
      heading: PanelHeads(labels: const ['Hiệu ứng', 'Chuyển động'], selected: _motion ? 1 : 0, onPick: (i) => setState(() => _motion = i == 1)),
      onClose: widget.onClose,
      actions: [_ScopePick(_all, (v) => setState(() => _all = v))],
      child: ListView(padding: EdgeInsets.only(top: 6, bottom: 8 + bottomGap(context)), children: [
        if (_motion) ...[
          LiveStrip<ClipMotion>(
            values: ClipMotion.values,
            selected: lead.motion,
            label: (m) => m.label,
            repaint: s.repaint,
            paint: (c, size, m, t) {
              final im = still();
              if (im == null) return;
              final loop = m.loop ? 3.0 : 1.7, at = t % loop;
              final show = applyMotion(c, Offset.zero & size, m, at, loop, _fakeBeat(t));
              if (show < 1) c.saveLayer(Offset.zero & size, Paint()..color = Color.fromRGBO(0, 0, 0, show));
              _fill(c, size, im);
              if (show < 1) c.restore();
            },
            onTap: (m) {
              s.setMotion(m, scene: scene);
              play();
            },
          ),
        ] else ...[
          LiveStrip<ClipEffect>(
            values: ClipEffect.values,
            selected: lead.effect,
            label: (e) => e.label,
            repaint: s.repaint,
            paint: (c, size, e, t) {
              final im = still();
              if (im != null) EffectPainter.paint(c, Offset.zero & size, im, e, t, _fakeBeat(t), .9);
            },
            onTap: (e) {
              s.setEffect(e, scene: scene);
              play();
            },
          ),
          if (lead.effect != ClipEffect.none)
            _SliderRow(label: 'Mức độ', value: lead.effectAmount, text: '${(lead.effectAmount * 100).round()}%', onChanged: (v) => s.setEffectAmount(v, scene: scene)),
        ],
      ]),
    );
  }
}

class _NoScene extends StatelessWidget {
  const _NoScene();
  @override
  Widget build(BuildContext context) => Center(child: Text('Thêm ảnh hoặc clip trước đã.', style: TextStyle(color: context.tk.muted)));
}

// ───────────────────────── Kiểu ghép ─────────────────────────

class LayoutPanel extends StatefulWidget {
  const LayoutPanel({super.key, required this.state, required this.scene, required this.onClose, required this.onPlay});
  final VideoState state;
  final Shot? scene;
  final VoidCallback? onClose;
  final void Function(double from, double to) onPlay;

  @override
  State<LayoutPanel> createState() => _LayoutPanelState();
}

class _LayoutPanelState extends State<LayoutPanel> {
  late bool _all = widget.state.picked == null;
  LayoutGroup? _group;

  @override
  Widget build(BuildContext context) {
    final s = widget.state, shot = widget.scene, tk = context.tk;
    if (shot == null) return ToolPanel(title: 'Kiểu ghép', onClose: widget.onClose, child: const _NoScene());
    final lead = s.items[shot.items.first], now = _all ? s.layout : lead.layout;
    final many = s.items.any((m) => m.joined);
    void play() {
      if (_all) return widget.onPlay(0, math.min(s.duration, 6));
      final x = s.shotOf(s.items.indexOf(lead));
      if (x != null) widget.onPlay(x.start, math.min(x.end, x.start + 5));
    }

    // Thẻ mẫu dựng từ chính ảnh của người dùng, bắt đầu ở cảnh đang đứng.
    final from = _all ? 0 : shot.items.first;
    final group = _group ?? now.group, values = [for (final l in SceneLayout.values) if (l.group == group) l];
    final shows = {for (final l in values) l: _sample(s, l, from)};
    return ToolPanel(
      title: 'Kiểu ghép',
      heading: Align(alignment: Alignment.centerLeft, child: _ScopePick(_all, (v) => setState(() => _all = v))),
      onClose: widget.onClose,
      actions: [
        AutoPill(
          label: 'Tự ghép',
          onTap: () {
            s.autoLayout();
            setState(() => _all = true);
            showSereneMessage(context, 'Đã ghép theo chiều từng ảnh. Không hợp thì bấm Hoàn tác.');
            widget.onPlay(0, math.min(s.duration, 6));
          },
        ),
      ],
      child: ListView(padding: EdgeInsets.only(top: 6, bottom: 8 + bottomGap(context)), children: [
        GroupTabs<LayoutGroup>(values: LayoutGroup.values, selected: group, label: (g) => g.label, onPick: (g) => setState(() => _group = g)),
        const SizedBox(height: 4),
        LiveStrip<SceneLayout>(
          key: ValueKey(group),
          values: values,
          selected: now,
          label: (l) => l.label,
          repaint: s.repaint,
          paint: (c, size, l, t) {
            final x = shows[l]!;
            x.paint(c, size, math.min(t % (x.timeline.duration + 1.2), x.timeline.duration - .01));
          },
          onTap: (l) {
            s.setLayout(l, scene: _all ? null : lead);
            // "Nền mờ" là chọn nền ảnh mờ: nền riêng chọn trước đó nhường lại.
            if (l == SceneLayout.blur && s.style.backdrop != null) s.editStyle((x) => x.backdrop = null);
            play();
          },
        ),
        if (!_all && shot.items.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              PanelButton('Đổi chỗ các ô', () {
                s.turnCells(lead);
                HapticFeedback.selectionClick();
              }),
              PanelButton('Tách thành từng cảnh', () => s.unjoin(lead)),
            ]),
          ),
        if (s.timeline.shots.any((x) => !x.layout.covers) || s.template.overlay.roomy) ..._backdrop(s, shot, tk),
        if (many) ...[
          _SliderRow(label: 'Khoảng cách', value: s.style.gap, text: '${(s.style.gap * 100).round()}', onChanged: (v) => s.editStyle((x) => x.gap = v)),
          _SliderRow(label: 'Bo góc', value: s.style.corner, text: '${(s.style.corner * 100).round()}', onChanged: (v) => s.editStyle((x) => x.corner = v)),
          _SwitchRow('Hiện lần lượt theo nhịp', s.style.stagger, (v) {
            s.setStagger(v);
            play();
          }),
        ],
      ]),
    );
  }

  /// Chọn nền phía sau các ô: kiểu nền rồi màu nền.
  List<Widget> _backdrop(VideoState s, Shot shot, SereneTokens tk) {
    final kind = s.style.backdropOf(shot.layout), ink = s.style.background.toARGB32() & 0xFFFFFF;
    final lead = s.items[shot.items.first], blur = kind == VideoBackdrop.blur;
    // Chọn màu khi đang dùng nền ảnh mờ là muốn đổi sang nền màu.
    void paint(int c) => s.editStyle((x) {
          x.background = Color(0xFF000000 | c);
          if (blur) x.backdrop = VideoBackdrop.plain;
        }, key: 'background');
    Widget name(String t) => Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8), child: Text(t, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tk.text)));
    return [
      name('Kiểu nền'),
      LiveStrip<VideoBackdrop>(
        values: VideoBackdrop.values,
        selected: kind,
        label: (b) => b.label,
        size: const Size(58, 58),
        repaint: s.repaint,
        still: true,
        paint: (c, size, b, _) => _backdropSample(s, b, lead).paintBackdrop(c, size, b, lead.cover),
        onTap: (b) => s.editStyle((x) => x.backdrop = b, key: 'backdrop'),
      ),
      name('Màu nền'),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: SwatchRow(
          colors: [for (final c in videoBackgrounds) c.toARGB32() & 0xFFFFFF],
          selected: blur ? null : ink,
          onPick: paint,
          onCustom: (c, _) => paint(c),
        ),
      ),
      const SizedBox(height: 4),
    ];
  }

  static VideoComposer _backdropSample(VideoState s, VideoBackdrop b, MediaItem lead) => VideoComposer(
        template: videoTemplates.first,
        transition: VideoTransition.cut,
        timeline: Timeline(const [], BeatGrid.even(1)),
        items: [lead],
        title: '',
        date: s.date,
        style: s.style,
      );

  static VideoComposer _sample(VideoState s, SceneLayout l, int from) {
    final n = math.min(l.most, l.designed ? 9 : 5);
    final items = [for (var k = 0; k < n; k++) MediaItem('', source: s.items[(from + k) % s.items.length].source)];
    arrange(items, l);
    return VideoComposer(
      template: videoTemplates.first,
      transition: VideoTransition.cut,
      timeline: buildTimeline(items, 1, BeatGrid.even(.4), stagger: s.style.stagger),
      items: items,
      title: '',
      date: s.date,
      // Thẻ "Nền mờ" luôn cho thấy nền mờ, dù video đang dùng nền khác.
      style: l == SceneLayout.blur ? (VideoStyle.of(videoTemplates.first)..readJson(s.style.toJson())..backdrop = null) : s.style,
      showDate: false,
      frames: {
        for (final (k, m) in items.indexed) if (m.cover case final im?) k: im,
      },
      pixelRatio: 2,
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow(this.title, this.value, this.onChanged);
  final String title;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        title: Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        value: value,
        activeThumbColor: context.tk.onAccent,
        activeTrackColor: context.tk.accent,
        onChanged: onChanged,
      );
}

class ColorDot extends StatelessWidget {
  const ColorDot({super.key, required this.color, required this.selected, required this.onTap});
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Màu',
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 31,
          height: 31,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: selected ? tk.accent : tk.border, width: selected ? 3 : 1)),
        ),
      ),
    );
  }
}

// ───────────────────────── LUT, tỉ lệ ─────────────────────────

// Hàm rời, không phải closure: closure trong State kéo theo cả màn hình nên không gửi sang luồng khác được.
List<RgbaImage> _filterThumbs(RgbaImage im) => filterThumbs(im, edge: 150);

/// LUT cho cả video: cùng bộ LUT và "Của tôi" với phần chỉnh ảnh.
class LutPanel extends StatefulWidget {
  const LutPanel({super.key, required this.state, required this.scene, required this.onClose});
  final VideoState state;
  final Shot? scene;
  final VoidCallback? onClose;

  @override
  State<LutPanel> createState() => _LutPanelState();
}

class _LutPanelState extends State<LutPanel> {
  /// Ảnh nhỏ của cảnh đang đứng, và qua từng LUT.
  RgbaImage? _base;
  List<RgbaImage>? _thumbs;
  final _mine = <UserPreset, RgbaImage>{};
  bool _baking = false;

  /// Độ đậm đang kéo; thả tay mới áp vào video.
  double? _drag;

  @override
  void initState() {
    super.initState();
    _make();
  }

  Future<void> _make() async {
    final shot = widget.scene;
    if (shot == null) return;
    final src = widget.state.items[shot.items.first].source;
    try {
      RgbaImage im;
      if (src.isVideo) {
        final f = src.thumbs.isNotEmpty ? src.thumbs[src.thumbs.length ~/ 2] ?? src.thumbs.first : null;
        final use = f ?? src.cover;
        if (use == null) return;
        im = RgbaImage(use.width, use.height, (await use.toByteData())!.buffer.asUint8List());
      } else {
        im = await loadThumb(src.path);
      }
      final out = await compute(_filterThumbs, im);
      if (!mounted) return;
      setState(() {
        _thumbs = out;
        _base = out.first;
      });
    } catch (_) {}
  }

  Future<void> _bakeMine(EditorState ed) async {
    final base = _base;
    if (base == null || _baking) return;
    final todo = [for (final p in ed.presets) if (p.mine && !_mine.containsKey(p)) p];
    if (todo.isEmpty) return;
    _baking = true;
    for (final p in todo) {
      try {
        _mine[p] = await renderPreview(base, const {}, Extras(lut: await ed.lutOf(p)));
      } catch (_) {
        _mine[p] = base;
      }
      if (!mounted) return;
    }
    _baking = false;
    setState(() {});
  }

  /// LUT mới giữ độ đậm đang dùng.
  double get _amount => widget.state.look.plain ? 1 : widget.state.look.amount;

  Future<void> _useMine(EditorState ed, UserPreset p) async {
    final lut = await ed.lutOf(p);
    if (mounted) widget.state.setLook(VideoLook(0, own: lut, name: p.name, amount: _amount));
  }

  Future<String?> _import(BuildContext context) async {
    final ed = context.read<EditorState>(), had = ed.presets.length;
    final said = await importLutFile(context, apply: false);
    if (mounted && ed.presets.length > had) await _useMine(ed, ed.presets.last);
    return said;
  }

  @override
  Widget build(BuildContext context) {
    final ed = context.watch<EditorState>(), s = widget.state, look = s.look, thumbs = _thumbs;
    _bakeMine(ed);
    // Mở lại dự án thì LUT là bản đọc từ tệp, có khi đã thu nhỏ: so tên trước, cùng cỡ mới so màu.
    bool uses(UserPreset p) {
      final a = p.extras.lut, b = look.own;
      return b != null && look.name == p.name && (a == null || p.full || p.params.isNotEmpty || a.size != b.size || b.sameAs(a));
    }

    final used = ed.presets.where((p) => p.mine && uses(p)).firstOrNull;
    List<LutChoice> choices() => [
          for (final p in ed.presets)
            if (p.mine) LutChoice(name: p.name, words: '${p.name} của tôi', on: identical(p, used), image: _mine[p], onTap: () => _useMine(ed, p)),
          // LUT riêng của dự án đã xóa khỏi "Của tôi" vẫn hiện để biết video đang dùng gì.
          if (look.own != null && used == null) LutChoice(name: look.name, words: '${look.name} của tôi', on: true, onTap: () {}),
          for (final g in filterGroups)
            for (final i in filterOrder)
              if (filters[i].group == g)
                LutChoice(name: filters[i].name, words: lutWords(i), group: g, on: look.own == null && look.filter == i, image: thumbs?[i], onTap: () => s.setLook(VideoLook(i, amount: _amount))),
        ];
    return ToolPanel(
      title: 'LUT',
      onClose: widget.onClose,
      child: SingleChildScrollView(
        padding: EdgeInsets.only(bottom: bottomGap(context)),
        child: LutRail(
          tile: const Size(72, 100),
          choices: (_) => choices(),
          plain: look.own == null && look.filter <= 0,
          onPlain: () => s.setLook(const VideoLook(0)),
          plainImage: thumbs?.first,
          onImport: _import,
          amount: look.own == null && look.filter <= 0 ? null : (_drag ?? look.amount) * 100,
          onAmount: (v) => setState(() => _drag = v / 100),
          onAmountEnd: (v) {
            _drag = null;
            s.setLook(look.withAmount((v / 100 * 20).round() / 20));
          },
          onRemove: used == null ? null : () => removeLut(context, ed, used, kept: 'Video đã dùng LUT này vẫn giữ nguyên màu.'),
        ),
      ),
    );
  }
}

class AspectPanel extends StatelessWidget {
  const AspectPanel({super.key, required this.state, required this.onClose});
  final VideoState state;
  final VoidCallback? onClose;

  static const _use = {VideoAspect.story: 'TikTok, Reels', VideoAspect.portrait: 'Bài Instagram', VideoAspect.square: 'Vuông', VideoAspect.wide: 'YouTube'};

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return ToolPanel(
      title: 'Tỉ lệ khung',
      onClose: onClose,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 14 + bottomGap(context)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final a in VideoAspect.values)
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: a == VideoAspect.values.last ? 0 : 10),
                child: Material(
                  color: state.aspect == a ? tk.chip : tk.sunk,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius), side: BorderSide(color: state.aspect == a ? tk.accent : Colors.transparent, width: 2)),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(kRadius),
                    onTap: () => state.setAspect(a),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      SizedBox(
                        width: 46,
                        height: 46,
                        child: Center(child: AspectRatio(aspectRatio: a.ratio, child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: state.aspect == a ? tk.accent : tk.muted, width: 2), borderRadius: BorderRadius.circular(3))))),
                      ),
                      const SizedBox(height: 8),
                      Text(a.label, style: TextStyle(fontWeight: FontWeight.w700, color: tk.text)),
                      FittedBox(fit: BoxFit.scaleDown, child: Text(_use[a]!, style: TextStyle(fontSize: 11, color: tk.muted))),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

// ───────────────────────── Tốc độ, tiếng, khung hình của một cảnh ─────────────────────────

class SpeedPanel extends StatelessWidget {
  const SpeedPanel({super.key, required this.state, required this.item, required this.onClose, required this.onPlay});
  final VideoState state;
  final MediaItem item;
  final VoidCallback? onClose;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, m = item;
    const lo = .25, hi = 4.0;
    final v = math.log(m.speed.clamp(lo, hi) / lo) / math.log(hi / lo);
    return ToolPanel(
      title: 'Tốc độ',
      onClose: onClose,
      actions: [Text('còn ${state.secondsOf(m).toStringAsFixed(1)} giây', style: TextStyle(fontSize: 12, color: tk.muted))],
      child: ListView(padding: EdgeInsets.only(top: 4, bottom: 8 + bottomGap(context)), children: [
        LiveStrip<SpeedCurve>(
          values: SpeedCurve.values,
          selected: m.curve,
          label: (c) => c.label,
          size: const Size(84, 62),
          paint: (c, size, curve, t) {
            // Đường tốc độ, chấm chạy cho thấy lúc nhanh lúc chậm.
            final steps = curve.steps.length == 1 ? [1.0, 1.0] : curve.steps;
            Offset at(double x) {
              final f = x * (steps.length - 1), i = math.min(f.floor(), steps.length - 2);
              final y = steps[i] + (steps[i + 1] - steps[i]) * Curves.easeInOut.transform(f - i);
              return Offset(8 + x * (size.width - 16), size.height / 2 - math.log(y) / math.log(4) * (size.height / 2 - 10));
            }

            c.drawLine(Offset(8, size.height / 2), Offset(size.width - 8, size.height / 2), Paint()..color = tk.track);
            final path = Path()..moveTo(at(0).dx, at(0).dy);
            for (var i = 1; i <= 40; i++) {
              path.lineTo(at(i / 40).dx, at(i / 40).dy);
            }
            c.drawPath(path, Paint()
              ..color = tk.second
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.5
              ..strokeJoin = StrokeJoin.round);
            c.drawCircle(at(curve.progress((t % 2) / 2)), 4.5, Paint()..color = tk.accent);
          },
          onTap: (c) {
            state.setSpeed(m, curve: c);
            onPlay();
          },
        ),
        _SliderRow(
          label: 'Nhanh, chậm',
          value: v,
          text: '${m.speed.toStringAsFixed(m.speed < 1 ? 2 : 1)}x',
          onChanged: (x) {
            var sp = lo * math.pow(hi / lo, x).toDouble();
            for (final snap in const [.5, 1.0, 2.0]) {
              if ((sp / snap - 1).abs() < .05) sp = snap;
            }
            if (sp != m.speed) state.setSpeed(m, speed: sp);
          },
          onEnd: (_) => onPlay(),
        ),
      ]),
    );
  }
}

class ClipSoundPanel extends StatelessWidget {
  const ClipSoundPanel({super.key, required this.state, required this.item, required this.onClose});
  final VideoState state;
  final MediaItem item;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final m = item;
    return ToolPanel(
      title: 'Tiếng của clip',
      onClose: onClose,
      child: !m.source.hasAudio
          ? Center(child: Text('Clip này không có tiếng.', style: TextStyle(color: context.tk.muted)))
          : ListView(padding: EdgeInsets.only(top: 4, bottom: 8 + bottomGap(context)), children: [
              _SliderRow(label: 'Âm lượng', value: m.volume, max: 2, text: '${(m.volume * 100).round()}%', onChanged: (v) => state.editItem(m, (x) => x.volume = (v - 1).abs() < .04 ? 1 : v)),
              _SwitchRow('Lọc ồn, rõ giọng', m.clean, (v) => state.editItem(m, (x) => x.clean = v)),
            ]),
    );
  }
}

class FramePanel extends StatelessWidget {
  Future<void> _caption(BuildContext context) async {
    final c = TextEditingController(text: item.caption);
    final v = await showDialog<String>(
      context: context,
      builder: (x) => AlertDialog(
        title: const Text('Chú thích'),
        content: TextField(controller: c, autofocus: true, maxLength: 60, decoration: const InputDecoration(hintText: 'vd. cà phê sáng'), onSubmitted: (t) => Navigator.pop(x, t)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x), child: const Text('Hủy')),
          FilledButton(onPressed: () => Navigator.pop(x, c.text), child: const Text('Xong')),
        ],
      ),
    );
    if (v != null) state.editItem(item, (x) => x.caption = v.trim());
  }

  const FramePanel({super.key, required this.state, required this.item, required this.onClose, required this.onSeek});
  final VideoState state;
  final MediaItem item;
  final VoidCallback? onClose;
  final ValueChanged<double> onSeek;

  @override
  Widget build(BuildContext context) {
    final s = state, m = item, tk = context.tk, lead = s.leadOf(m), len = s.secondsOf(lead);
    return ToolPanel(
      title: m.isVideo ? 'Chỉnh clip' : 'Chỉnh ảnh',
      onClose: onClose,
      actions: [
        PanelButton('Chú thích', () => _caption(context), on: m.caption.isNotEmpty),
        PanelButton('Lật ngang', () => s.editItem(m, (x) => x.flip = !x.flip), on: m.flip),
        if (m.zoom != 1 || m.focusX != 0 || m.focusY != 0 || m.flip)
          PanelButton('Đặt lại', () => s.editItem(m, (x) => x
            ..zoom = 1
            ..focusX = 0
            ..focusY = 0
            ..flip = false)),
      ],
      child: ListView(padding: EdgeInsets.only(bottom: 8 + bottomGap(context)), children: [
        _SliderRow(label: 'Phóng', value: m.zoom, min: 1, max: 4, text: '${m.zoom.toStringAsFixed(1)}x', onChanged: (v) => s.editItem(m, (x) => x.zoom = v)),
        if (m.isVideo && m.source.total > 0 && m == lead) ...[
          Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 4), child: Text('${fmtTenth(m.start)} – ${fmtTenth(m.start + len * m.rate)}', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tk.text))),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: RangeTrim(state: s, item: m, onShow: (t) {
              final at = s.shotOf(s.items.indexOf(m));
              if (at != null) onSeek((at.start + (t - m.start) / m.rate).clamp(at.start, at.end - .02));
            }),
          ),
        ] else
          _SliderRow(label: 'Thời gian', value: len.clamp(minShotSeconds, 12).toDouble(), min: minShotSeconds, max: 12, text: '${len.toStringAsFixed(1)} giây', onChanged: (v) => s.setLength(lead, v)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            PickChip(label: 'Tự theo nhịp', selected: lead.beats == null && lead.length == null, onTap: () => s.setItemBeats(lead, null)),
            for (final (n, label) in const [(1, '1 phách'), (2, '2 phách'), (4, '4 phách'), (8, '8 phách')]) PickChip(label: label, selected: lead.beats == n, onTap: () => s.setItemBeats(lead, n)),
          ]),
        ),
      ]),
    );
  }
}

/// Giờ có phần mười giây: 0:07.4
String fmtTenth(double s) => '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';

// ───────────────────────── Chữ ─────────────────────────

/// Thẻ các kiểu chữ, viết bằng chính câu của người dùng.
class LookStrip extends StatefulWidget {
  const LookStrip({super.key, required this.note, required this.onPick, this.size = const Size(92, 84)});
  final TextNote note;
  final ValueChanged<NoteLook> onPick;
  final Size size;

  @override
  State<LookStrip> createState() => _LookStripState();
}

class _LookStripState extends State<LookStrip> {
  late final _scroll = ScrollController(initialScrollOffset: math.max(0, (widget.note.look.index - 1) * (widget.size.width + 8)));

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tk = context.tk, n = widget.note;
    return SizedBox(
      height: widget.size.height,
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: NoteLook.values.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final look = NoteLook.values[i], on = look == n.look;
          return Semantics(
            button: true,
            selected: on,
            label: 'Kiểu chữ ${look.label}',
            excludeSemantics: true,
            child: GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                widget.onPick(look);
              },
              child: Container(
                width: widget.size.width,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius)),
                foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: on ? tk.accent : Colors.transparent, width: 2.5)),
                child: CustomPaint(size: widget.size, painter: _LookPainter(look, n.text, n.at, n.number)),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _LookPainter extends CustomPainter {
  _LookPainter(this.look, this.text, this.at, this.number);
  final NoteLook look;
  final String text;
  final DateTime at;
  final int number;

  @override
  void paint(Canvas c, Size size) {
    c.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF3B424B));
    // Câu dài thì chỉ lấy vài chữ đầu cho còn đọc được trên thẻ nhỏ.
    final own = text.trim().replaceAll('\n', ' '), chars = own.characters;
    final n = TextNote(own.isEmpty || own == NoteLook.subtitle.sample ? look.sample : (chars.length > 22 ? '${chars.take(21)}…' : own), look, at: at)
      ..x = .5
      ..y = .43
      ..number = number;
    // Chữ dài mấy cũng vừa thẻ.
    const full = Size(1080, 1920);
    final want = noteSize(n, full), k = math.min(size.width * .86 / want.width, size.height * .62 / want.height).clamp(.05, .30);
    c.save();
    c.translate(size.width / 2 - full.width * .5 * k, size.height * .43 - full.height * .43 * k);
    c.scale(k);
    paintNote(c, full, n, n.start, settled: true);
    c.restore();
    final tp = TextPainter(text: TextSpan(text: look.label, style: const TextStyle(fontFamily: 'WhaleSans', fontSize: 10.5, fontWeight: FontWeight.w600, color: Color(0xCCFFFFFF))), textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: size.width - 8);
    tp.paint(c, Offset((size.width - tp.width) / 2, size.height - tp.height - 5));
    tp.dispose();
  }

  @override
  bool shouldRepaint(_LookPainter old) => old.look != look || old.text != text || old.at != at || old.number != number;
}

/// Kiểu, màu, chuyển động, giờ của dòng chữ đang chọn. Cỡ, chỗ đặt, độ nghiêng thì kéo thẳng trên hình.
class NotePanel extends StatefulWidget {
  const NotePanel({super.key, required this.state, required this.note, required this.onClose, this.page = 0});
  final VideoState state;
  final TextNote note;
  final VoidCallback? onClose;
  final int page;

  @override
  State<NotePanel> createState() => _NotePanelState();
}

class _NotePanelState extends State<NotePanel> {
  late int _page = widget.page;

  static List<int> _ints(Iterable<Color> cs) => [for (final c in cs) c.toARGB32() & 0xFFFFFF];

  @override
  Widget build(BuildContext context) {
    final s = widget.state, n = widget.note, tk = context.tk;
    if (_page == 3 && !n.look.timed) _page = 0;
    Widget colors(String label, Color? now, void Function(TextNote n, Color? c) set, {int alpha = 255}) => Row(children: [
          Padding(padding: const EdgeInsets.only(left: 16), child: SizedBox(width: 44, child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tk.text)))),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 16),
              child: Row(children: [
                Semantics(
                  button: true,
                  selected: now == null,
                  label: '$label theo kiểu',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => s.editNote(n, (x) => set(x, null)),
                    child: SizedBox(
                      width: 38,
                      height: 40,
                      child: Center(
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: now == null ? tk.accent : tk.border, width: 2)),
                          child: Icon(Ic.prohibit, size: 17, color: now == null ? tk.accent : tk.muted),
                        ),
                      ),
                    ),
                  ),
                ),
                SwatchRow(
                  colors: _ints(noteColors),
                  selected: now == null ? null : now.toARGB32() & 0xFFFFFF,
                  onPick: (c) => s.editNote(n, (x) => set(x, Color(alpha << 24 | c))),
                  onCustom: (c, live) => s.editNote(n, (x) => set(x, Color(alpha << 24 | c)), key: 'color'),
                ),
              ]),
            ),
          ),
        ]);
    return ToolPanel(
      title: '',
      heading: PanelHeads(labels: ['Kiểu', 'Màu', 'Chuyển động', if (n.look.timed) 'Ngày giờ'], selected: _page, onPick: (i) => setState(() => _page = i)),
      onClose: widget.onClose,
      child: ListView(padding: EdgeInsets.only(top: 4, bottom: 10 + bottomGap(context)), children: switch (_page) {
        0 => [
            LookStrip(note: n, onPick: (v) => s.editNote(n, (x) => x.look = v)),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                for (final (a, icon, label) in const [(0.0, Ic.textAlignLeft, 'Canh trái'), (.5, Ic.textAlignCenter, 'Canh giữa'), (1.0, Ic.textAlignRight, 'Canh phải')])
                  _Square(label: label, on: n.align == a, onTap: () => s.editNote(n, (x) => x.align = x.align == a ? null : a), child: Icon(icon, size: 20, color: tk.text)),
                Container(width: 1, height: 24, margin: const EdgeInsets.fromLTRB(4, 0, 12, 0), color: tk.border),
                for (final f in NoteFont.values)
                  _Square(label: 'Phông ${f.label}', on: n.font == f, onTap: () => s.editNote(n, (x) => x.font = x.font == f ? null : f), child: Text('Aa', style: TextStyle(fontFamily: f.family, fontSize: 19, height: 1.1, color: tk.text))),
              ]),
            ),
            if (n.look == NoteLook.number)
              _SliderRow(label: 'Số', value: n.number.toDouble().clamp(1, 20), min: 1, max: 20, text: '${n.number}', onChanged: (v) => s.editNote(n, (x) => x.number = v.round())),
          ],
        1 => [
            colors('Chữ', n.color, (x, c) => x.color = c),
            const SizedBox(height: 6),
            colors('Nền', n.plate, (x, c) => x.plate = c, alpha: 0xCC),
            const SizedBox(height: 4),
            _SliderRow(label: 'Độ rõ', value: n.opacity, min: .1, text: '${(n.opacity * 100).round()}%', onChanged: (v) => s.editNote(n, (x) => x.opacity = v)),
          ],
        2 => [
            LiveStrip<NoteAnim>(
              values: NoteAnim.values,
              selected: n.anim,
              label: (a) => a.label,
              size: const Size(92, 84),
              repaint: s.repaint,
              paint: (c, size, a, t) {
                c.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF3B424B));
                final x = TextNote(a.label, NoteLook.subtitle, length: 2.4)
                  ..anim = a
                  ..x = .5
                  ..y = .5
                  ..scale = 2.6;
                paintNote(c, size, x, t % 2.8, beat: _fakeBeat(t));
              },
              onTap: (a) => s.editNote(n, (x) => x.anim = a),
            ),
          ],
        _ => [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                    onPressed: () async {
                      final d = await showDatePicker(context: context, initialDate: n.at, firstDate: DateTime(2000), lastDate: DateTime(2100));
                      if (d != null) s.editNote(n, (x) => x.at = DateTime(d.year, d.month, d.day, x.at.hour, x.at.minute));
                    },
                    icon: const Icon(Ic.calendarDots, size: 18),
                    label: Text('${n.at.day}/${n.at.month}/${n.at.year}'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                    onPressed: () async {
                      final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(n.at));
                      if (t != null) s.editNote(n, (x) => x.at = DateTime(x.at.year, x.at.month, x.at.day, t.hour, t.minute));
                    },
                    icon: const Icon(Ic.clock, size: 18),
                    label: Text(clockOf(n.at)),
                  ),
                ),
              ]),
            ),
          ],
      }),
    );
  }
}

/// Các trang của một bảng, nằm ngay ở chỗ tiêu đề.
class PanelHeads extends StatelessWidget {
  const PanelHeads({super.key, required this.labels, required this.selected, required this.onPick});
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Align(
      alignment: Alignment.centerLeft,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(children: [
          for (final (i, label) in labels.indexed)
            Semantics(
              button: true,
              selected: i == selected,
              child: InkWell(
                onTap: () => onPick(i),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 10, 16, 10),
                  child: Text(label, style: TextStyle(fontSize: 15, fontWeight: i == selected ? FontWeight.w700 : FontWeight.w500, color: i == selected ? tk.text : tk.muted)),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

class _Square extends StatelessWidget {
  const _Square({required this.label, required this.on, required this.onTap, required this.child});
  final String label;
  final bool on;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tk = context.tk;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Semantics(
        button: true,
        selected: on,
        label: label,
        excludeSemantics: true,
        child: GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Container(
            width: 44,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: tk.sunk, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: on ? tk.accent : Colors.transparent, width: 2)),
            child: child,
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── Nhạc ─────────────────────────

class MusicPanel extends StatelessWidget {
  const MusicPanel({super.key, required this.state, required this.onChoose, required this.onRestart, required this.onPause, required this.onClose});
  final VideoState state;

  /// Mở bộ chọn video để lấy nhạc.
  final VoidCallback onChoose;
  final VoidCallback onRestart, onPause;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final s = state, tk = context.tk, m = s.music;
    final voices = s.items.any((x) => x.isVideo && x.source.hasAudio);
    final clip = voices ? _SliderRow(label: 'Tiếng gốc', value: s.clipVolume, text: '${(s.clipVolume * 100).round()}%', onChanged: s.setClipVolume) : null;
    if (s.loadingMusic || m == null) {
      return ToolPanel(
        title: 'Nhạc',
        onClose: onClose,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          if (s.loadingMusic)
            const CircularProgressIndicator()
          else
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: tk.accent, foregroundColor: tk.onAccent, minimumSize: const Size(220, 48)),
              onPressed: onChoose,
              icon: const Icon(Ic.filmStrip),
              label: const Text('Chọn video có nhạc'),
            ),
          if (clip != null && !s.loadingMusic) ...[const SizedBox(height: 14), clip],
          SizedBox(height: 12 + bottomGap(context)),
        ]),
      );
    }
    return ToolPanel(
      title: m.name,
      onClose: onClose,
      actions: [
        AutoPill(
          label: 'Đoạn hay',
          onTap: () {
            s.setMusicOffset(m.best(s.duration));
            onRestart();
          },
        ),
        IconButton(visualDensity: VisualDensity.compact, tooltip: 'Đổi nhạc', onPressed: onChoose, icon: const Icon(Ic.arrowsLeftRight, size: 22)),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Bỏ nhạc',
          onPressed: () {
            onPause();
            s.removeMusic();
          },
          icon: Icon(Ic.trash, size: 21, color: tk.danger),
        ),
      ],
      child: ListView(padding: EdgeInsets.only(top: 2, bottom: 10 + bottomGap(context)), children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: MusicWave(state: s, onDone: onRestart)),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Padding(padding: const EdgeInsets.only(right: 8), child: PickChip(label: 'Khớp nhịp', selected: s.beatSync, onTap: () => s.setBeatSync(!s.beatSync))),
            Container(width: 1, height: 24, margin: const EdgeInsets.only(right: 8), color: tk.border),
            for (final (n, label) in const [(1, 'Mỗi phách'), (2, '2 phách'), (4, '1 ô nhịp'), (8, '2 ô nhịp')])
              Padding(padding: const EdgeInsets.only(right: 8), child: PickChip(label: label, selected: s.beatSync && s.effectiveBeats == n, onTap: () => s.setBeats(n))),
          ]),
        ),
        const SizedBox(height: 4),
        _SliderRow(label: 'Nhạc', value: m.volume, text: '${(m.volume * 100).round()}%', onChanged: s.setMusicVolume),
        if (clip != null) ...[clip, _SwitchRow('Nhường giọng nói', s.duck, s.setDuck)],
      ]),
    );
  }
}

/// Gõ chữ ngay trên khung hình thật: thấy đúng kiểu, đúng chỗ trong lúc gõ. Trả về false khi hủy.
class NoteEntry extends StatefulWidget {
  const NoteEntry({super.key, required this.state, required this.note, required this.time, this.fresh = false});
  final VideoState state;
  final TextNote note;
  final double time;

  /// Dòng vừa thêm: chữ mẫu chỉ để gợi ý.
  final bool fresh;

  @override
  State<NoteEntry> createState() => _NoteEntryState();
}

class _NoteEntryState extends State<NoteEntry> {
  late final _c = TextEditingController(text: widget.fresh ? '' : widget.note.text);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state, n = widget.note;
    const white = Color(0xFFF4F5F6);
    return Scaffold(
      backgroundColor: const Color(0xFF101214),
      body: SafeArea(
        child: Column(children: [
          SizedBox(
            height: 52,
            child: Row(children: [
              const SizedBox(width: 6),
              TextButton(style: TextButton.styleFrom(foregroundColor: white), onPressed: () => Navigator.pop(context, false), child: const Text('Hủy')),
              const Spacer(),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Xong')),
              const SizedBox(width: 12),
            ]),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Center(
                child: AspectRatio(
                  aspectRatio: s.aspect.ratio,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(kRadius),
                    child: ListenableBuilder(
                      listenable: Listenable.merge([s, s.repaint]),
                      builder: (context, _) => CustomPaint(painter: _FramePainter(s.composer(pixelRatio: MediaQuery.devicePixelRatioOf(context), focus: n), widget.time)),
                    ),
                  ),
                ),
              ),
            ),
          ),
          ListenableBuilder(listenable: s, builder: (context, _) => LookStrip(note: n, size: const Size(84, 64), onPick: (v) => s.editNote(n, (x) => x.look = v))),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: TextField(
              controller: _c,
              autofocus: true,
              minLines: 1,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              style: const TextStyle(fontSize: 17, color: white),
              cursorColor: white,
              decoration: InputDecoration(
                hintText: n.look.sample.isEmpty ? 'Có thể để trống' : n.look.sample,
                hintStyle: const TextStyle(color: Color(0x99F4F5F6)),
                filled: true,
                fillColor: const Color(0xFF22262A),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide.none),
              ),
              onChanged: (v) => s.editNote(n, (x) => x.text = v.isEmpty && widget.fresh ? n.look.sample : v),
            ),
          ),
        ]),
      ),
    );
  }
}

class _FramePainter extends CustomPainter {
  _FramePainter(this.composer, this.time);
  final VideoComposer composer;
  final double time;
  @override
  void paint(Canvas c, Size size) {
    c.clipRect(Offset.zero & size);
    composer.paint(c, size, time);
  }

  @override
  bool shouldRepaint(_FramePainter old) => true;
}
