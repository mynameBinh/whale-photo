import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/pipeline.dart';
import '../model/tools.dart';
import '../theme/tokens.dart';
import '../video/composer.dart';
import '../video/media.dart';
import '../video/video_state.dart';
import 'beauty_desk.dart';
import 'beauty_panel.dart';
import 'common.dart';
import 'video_panels.dart';

/// Cảnh trong video đang được trang điểm, nắn dáng.
class VideoDesk extends BeautyDesk {
  VideoDesk(this.s, this.m);
  final VideoState s;
  final MediaItem m;

  @override
  bool get busy => s.beautyBusy;
  @override
  ParamMap params(String tool) => s.beautyParams(m, tool);
  @override
  String itemOf(ToolDef t, int mode) => s.beautyItem(t);
  @override
  void pickItem(ToolDef t, int mode, String id) => s.pickBeautyItem(id);
  @override
  void begin() => s.beginBeauty();
  @override
  void change(String tool, String id, double v) => s.setBeauty(m, tool, id, v);
  @override
  void resetSlider(String tool, SliderDef d) {
    s.beginBeauty();
    s.setBeauty(m, tool, d.id, null);
  }

  @override
  void setMakeup(String part, {int? color, int? style, bool live = false}) => s.setBeautyColor(m, part, color: color, style: style, live: live);
  @override
  void setShapeLook(List<(String, Map<String, double>)> looks, List<String> keys, int i, int mode) {
    final p = params('shape'), look = looks[i].$2, on = keys.every((k) => (p['shape.$k'] ?? 0) == (look[k] ?? 0));
    s.setBeautyLook(m, keys, on ? null : look);
  }

  @override
  void clear(ToolDef t, int mode) => s.clearBeauty(m);
  @override
  void auto(ToolDef t, int mode) => s.autoBeauty(m);
  @override
  String? missing(String tool, int mode) => s.beautyAll ? null : s.beautyMissing(m);

  @override
  List<BeautyPerson> get people => [for (final i in s.beautyPeople(m)) BeautyPerson(i, _face(i))];
  Widget _face(int i) {
    final im = m.source.beauty.avatar(i);
    return im == null ? const ColoredBox(color: Color(0x33808080)) : RawImage(image: im, fit: BoxFit.cover, width: 44, height: 44);
  }

  @override
  Object? get who => s.beautyWho(m);
  @override
  void pickPerson(Object? id) => s.pickBeautyWho(m, id as int?);
}

/// Làm đẹp trong video: trang điểm, khuôn mặt, dáng trong cùng một bảng.
class BeautyPanelVideo extends StatefulWidget {
  const BeautyPanelVideo({super.key, required this.state, required this.item, required this.onClose, this.wide = false});
  final VideoState state;
  final MediaItem? item;
  final VoidCallback? onClose;
  final bool wide;

  @override
  State<BeautyPanelVideo> createState() => _BeautyPanelVideoState();
}

class _BeautyPanelVideoState extends State<BeautyPanelVideo> {
  @override
  void initState() {
    super.initState();
    widget.state.openBeauty(widget.item);
  }

  @override
  void didUpdateWidget(BeautyPanelVideo old) {
    super.didUpdateWidget(old);
    if (old.item != widget.item) widget.state.openBeauty(widget.item);
  }

  @override
  void dispose() {
    widget.state.openBeauty(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state, m = widget.item, tk = context.tk, tab = s.beautyTab;
    return ToolPanel(
      title: '',
      heading: PanelHeads(labels: [for (final t in BeautyTab.values) t.label], selected: tab.index, onPick: (i) => s.openBeauty(m, tab: BeautyTab.values[i])),
      onClose: widget.onClose,
      actions: [if (m != null) PanelButton('Cả video', () => s.openBeauty(m, all: !s.beautyAll), on: s.beautyAll)],
      child: m == null
          ? Center(child: Text('Thêm ảnh hoặc clip trước đã.', style: TextStyle(color: tk.muted)))
          : ListenableBuilder(
              listenable: s.beautyTick,
              builder: (context, _) => Stack(children: [
                SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(widget.wide ? 16 : 0, 0, widget.wide ? 16 : 0, 6 + bottomGap(context)),
                  child: BeautyBoard(desk: VideoDesk(s, m), tool: toolById(tab.tool), mode: tab.mode, wide: widget.wide, sliderFirst: true),
                ),
                if (s.beautyProgress(m) case final p?)
                  Positioned(left: 16, right: 16, top: 0, child: LinearProgressIndicator(value: p, minHeight: 2, color: tk.accent, backgroundColor: tk.track)),
              ]),
            ),
    );
  }
}

/// Vòng quanh khuôn mặt của mỗi người trong cảnh [m], theo chỗ hình vừa được vẽ.
List<(int, Rect)> peopleRings(VideoState s, MediaItem m, List<DrawnSpot> spots) {
  final all = s.beautyPeople(m), at = spots.where((e) => identical(e.item, m)).lastOrNull, im = m.source.cover;
  if (all.isEmpty || at == null || im == null) return const [];
  final track = m.source.beauty.track, w = im.width, h = im.height, body = s.beautyTab == BeautyTab.body;
  final out = <(int, Rect)>[];
  for (final i in all) {
    final b = body ? track.body(i, at.time) : null, f = b == null ? track.face(i, at.time, w / h) : null;
    final box = b != null ? headBox(b.$1, w, h) : f != null ? faceBox(f.face, w, h) : null;
    if (box == null) continue;
    final (x, y, side) = box;
    final c = at.place(x / w, y / h), r = (at.place((x + side / 2) / w, y / h) - c).distance;
    if (at.box.isEmpty || r <= 0) continue;
    out.add((i, Rect.fromCircle(center: c, radius: r)));
  }
  return out;
}

class PeopleRingPainter extends CustomPainter {
  PeopleRingPainter(this.state, this.item, this.spots, this.accent, Listenable repaint) : super(repaint: repaint);
  final VideoState state;
  final MediaItem item;
  final List<DrawnSpot> spots;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final who = state.beautyWho(item);
    canvas.clipRect(Offset.zero & size);
    for (final (i, r) in peopleRings(state, item, spots)) {
      canvas.drawOval(r, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = i == who ? 2.2 : 1.4
        ..color = i == who || who == null ? accent : const Color(0xB3FFFFFF));
    }
  }

  @override
  bool shouldRepaint(PeopleRingPainter old) => true;
}

/// Chạm lên hình lúc đang làm đẹp: chọn người, hoặc chuyển sang ảnh, clip vừa chạm. False = chạm ra ngoài.
bool tapPeople(VideoState s, MediaItem m, List<DrawnSpot> spots, Offset p) {
  (int, Rect)? best;
  for (final e in peopleRings(s, m, spots)) {
    if (!e.$2.inflate(8).contains(p)) continue;
    if (best == null || (e.$2.center - p).distance < (best.$2.center - p).distance) best = e;
  }
  if (best != null) {
    HapticFeedback.selectionClick();
    s.pickBeautyWho(m, best.$1);
    return true;
  }
  for (final e in spots.reversed) {
    final a = e.place(0, 0), b = e.place(1, 1);
    if (!Rect.fromPoints(a, b).contains(p) || !e.box.contains(p)) continue;
    if (identical(e.item, m)) return false;
    HapticFeedback.selectionClick();
    s.pick(e.item);
    return true;
  }
  return false;
}
