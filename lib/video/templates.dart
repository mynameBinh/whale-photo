import 'package:flutter/painting.dart';

import 'media.dart';
import 'scenes.dart';
import 'transitions.dart';

export 'scenes.dart' show SceneLayout, LayoutGroup;
export 'transitions.dart' show VideoTransition;

/// Lớp trang trí trên cùng của mẫu.
enum VideoOverlay {
  none, vlog, film, polaroid, soft, grid, beat, recap, cover, script, stomp, typed, stamp;

  /// Chừa lề hoặc có nhãn dùng màu nền, nên nền luôn thấy được.
  bool get roomy => const {soft, grid, typed}.contains(this);
}

/// Kiểu nền phía sau các ô ảnh. Tên được lưu trong dự án: đừng đổi.
enum VideoBackdrop {
  plain('Trơn'),
  fade('Chuyển màu'),
  glow('Vầng sáng'),
  paper('Giấy'),
  lines('Ô ly'),
  dots('Chấm bi'),
  stripes('Sọc'),
  blur('Ảnh mờ');

  const VideoBackdrop(this.label);
  final String label;
}

/// Nhóm mẫu trong bảng chọn.
enum TemplateGroup {
  hot('Thịnh hành'),
  magazine('Tạp chí'),
  film('Film'),
  beat('Theo nhịp'),
  daily('Hằng ngày');

  const TemplateGroup(this.label);
  final String label;
}

/// Tỉ lệ khung video.
enum VideoAspect {
  story('9:16', 1080, 1920),
  portrait('4:5', 1080, 1350),
  square('1:1', 1080, 1080),
  wide('16:9', 1920, 1080);

  const VideoAspect(this.label, this.width, this.height);
  final String label;
  final int width, height;
  double get ratio => width / height;
}

/// Mẫu video dựng sẵn: kiểu ghép, chuyển cảnh, nhịp, bộ lọc và chữ.
class VideoTemplate {
  const VideoTemplate({
    required this.id,
    required this.name,
    required this.tagline,
    required this.layout,
    required this.transition,
    required this.beatsPerShot,
    required this.overlay,
    this.group = TemplateGroup.daily,
    this.mix = const [],
    this.gap = .3,
    this.corner = .25,
    this.filter = 0,
    this.kenBurns = .5,
    this.punch = false,
    this.flash = false,
    this.grain = 0,
    this.background = const Color(0xFF000000),
    this.backdrop,
    this.ink = const Color(0xFFFFFFFF),
    this.title = '',
    this.thumbColors = const [Color(0xFF6E8FB5), Color(0xFF1E2A3A)],
  });

  final String id, name, tagline, title;
  final SceneLayout layout;
  final VideoTransition transition;
  final int beatsPerShot, filter;
  final VideoOverlay overlay;
  final TemplateGroup group;

  /// Các bố cục thay nhau từ cảnh này sang cảnh khác. Trống = mọi cảnh theo [layout].
  final List<SceneLayout> mix;
  final double gap, corner;

  /// Tiêu đề có sẵn, điền năm và tháng của video.
  String titleFor(DateTime d) => title.replaceAll('{năm}', '${d.year}').replaceAll('{tháng}', '${d.month}');

  /// Xếp ảnh thành các cảnh theo bố cục của mẫu.
  void place(List<MediaItem> items) => arrangeMix(items, mix.isEmpty ? [layout] : mix);
  final double kenBurns, grain;
  final bool punch, flash;
  final Color background, ink;

  /// Kiểu nền riêng của mẫu. Null = theo từng kiểu ghép.
  final VideoBackdrop? backdrop;
  final List<Color> thumbColors;
}

/// Các mẫu daily. Chỉ số bộ lọc theo danh sách trong engine/filters.dart.
const videoTemplates = [
  // Mặc định: không chuyển cảnh, không hiệu ứng, cắt gắt từng ảnh / clip đúng phách nhạc.
  VideoTemplate(
    id: 'cut',
    group: TemplateGroup.hot,
    name: 'Cắt nhịp',
    tagline: 'Không chuyển cảnh, cắt gắt theo nhạc',
    layout: SceneLayout.full,
    transition: VideoTransition.cut,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    kenBurns: 0,
    thumbColors: [Color(0xFF2C2C2E), Color(0xFF0A0A0B)],
  ),
  VideoTemplate(
    id: 'daily',
    name: 'Nhật ký',
    tagline: 'Vlog hằng ngày, có ngày giờ và REC',
    layout: SceneLayout.full,
    transition: VideoTransition.zoom,
    beatsPerShot: 2,
    overlay: VideoOverlay.vlog,
    filter: 1,
    kenBurns: .6,
    title: 'daily vlog',
    thumbColors: [Color(0xFFF2B880), Color(0xFF4A5D7A)],
  ),
  VideoTemplate(
    id: 'film',
    group: TemplateGroup.film,
    name: 'Film 35mm',
    tagline: 'Viền phim, dấu ngày cam, hạt film',
    layout: SceneLayout.full,
    transition: VideoTransition.flash,
    beatsPerShot: 4,
    overlay: VideoOverlay.film,
    filter: 5,
    kenBurns: .35,
    grain: .5,
    thumbColors: [Color(0xFFE0A15E), Color(0xFF2B211B)],
  ),
  VideoTemplate(
    id: 'polaroid',
    group: TemplateGroup.film,
    name: 'Polaroid',
    tagline: 'Ảnh rơi thành chồng trên giấy',
    layout: SceneLayout.polaroid,
    transition: VideoTransition.cut,
    beatsPerShot: 2,
    overlay: VideoOverlay.polaroid,
    filter: 12,
    kenBurns: 0,
    background: Color(0xFFF3EDE2),
    ink: Color(0xFF3A3632),
    title: 'những ngày đẹp',
    thumbColors: [Color(0xFFF3EDE2), Color(0xFFD8C8B0)],
  ),
  VideoTemplate(
    id: 'beat',
    group: TemplateGroup.beat,
    name: 'Nhịp nhanh',
    tagline: 'Cắt theo từng phách, chớp sáng',
    layout: SceneLayout.full,
    transition: VideoTransition.cut,
    beatsPerShot: 1,
    overlay: VideoOverlay.beat,
    filter: 14,
    kenBurns: .3,
    punch: true,
    flash: true,
    title: 'TODAY',
    thumbColors: [Color(0xFFFF5A7A), Color(0xFF1B1035)],
  ),
  VideoTemplate(
    id: 'grid',
    name: 'Lưới ngày',
    tagline: 'Bốn khoảnh khắc mỗi khung',
    layout: SceneLayout.grid,
    transition: VideoTransition.slide,
    beatsPerShot: 1,
    overlay: VideoOverlay.grid,
    filter: 9,
    kenBurns: .2,
    background: Color(0xFFFFFFFF),
    ink: Color(0xFF1D1D1F),
    title: 'một ngày của tôi',
    thumbColors: [Color(0xFFFFFFFF), Color(0xFFBFD4EA)],
  ),
  VideoTemplate(
    id: 'soft',
    name: 'Nhẹ nhàng',
    tagline: 'Viền trắng, chữ có chân, mờ dần',
    layout: SceneLayout.full,
    transition: VideoTransition.fade,
    beatsPerShot: 4,
    overlay: VideoOverlay.soft,
    filter: 12,
    kenBurns: .5,
    background: Color(0xFFFAF8F5),
    ink: Color(0xFF2F2B28),
    title: 'một chút bình yên',
    thumbColors: [Color(0xFFFAF8F5), Color(0xFFCFC4B8)],
  ),
  VideoTemplate(
    id: 'split',
    name: 'Đôi khung',
    tagline: 'Hai ảnh song song, trượt vào',
    layout: SceneLayout.split,
    transition: VideoTransition.slide,
    beatsPerShot: 2,
    overlay: VideoOverlay.vlog,
    filter: 2,
    kenBurns: .4,
    title: 'weekend',
    thumbColors: [Color(0xFF8FD3C1), Color(0xFF26465A)],
  ),
  VideoTemplate(
    id: 'reel',
    group: TemplateGroup.film,
    name: 'Cuộn phim',
    tagline: 'Dải phim trôi theo nhạc',
    layout: SceneLayout.strip,
    transition: VideoTransition.cut,
    beatsPerShot: 2,
    overlay: VideoOverlay.film,
    filter: 7,
    kenBurns: 0,
    grain: .35,
    background: Color(0xFF141210),
    thumbColors: [Color(0xFF3A332C), Color(0xFF0E0C0A)],
  ),
  VideoTemplate(
    id: 'year',
    name: 'Năm của tôi',
    tagline: 'Ảnh nằm trong ảnh, máy lùi ra mãi',
    group: TemplateGroup.hot,
    layout: SceneLayout.zoomout,
    transition: VideoTransition.cut,
    beatsPerShot: 2,
    overlay: VideoOverlay.stamp,
    filter: 28,
    kenBurns: 0,
    grain: .35,
    title: '{năm} của tôi',
  ),
  VideoTemplate(
    id: 'recent',
    name: 'Dạo gần đây',
    tagline: 'Ảnh nhỏ rải quanh nhãn gõ chữ',
    group: TemplateGroup.hot,
    layout: SceneLayout.scatter,
    transition: VideoTransition.cut,
    beatsPerShot: 2,
    overlay: VideoOverlay.typed,
    filter: 1,
    kenBurns: .2,
    background: Color(0xFFF1ECE4),
    ink: Color(0xFF26221E),
    title: 'dạo gần đây',
  ),
  VideoTemplate(
    id: 'moments',
    name: 'Khoảnh khắc',
    tagline: 'Tường ảnh trôi, chữ hai kiểu',
    group: TemplateGroup.hot,
    layout: SceneLayout.wall,
    transition: VideoTransition.zoom,
    beatsPerShot: 2,
    overlay: VideoOverlay.recap,
    mix: [SceneLayout.wall, SceneLayout.full, SceneLayout.full, SceneLayout.trio],
    filter: 12,
    kenBurns: .5,
    gap: .2,
    corner: .2,
    title: 'những ngày vui',
  ),
  VideoTemplate(
    id: 'orbit',
    name: 'Băng chuyền',
    tagline: 'Thẻ ảnh xoay ba chiều',
    group: TemplateGroup.hot,
    layout: SceneLayout.carousel,
    backdrop: VideoBackdrop.blur,
    transition: VideoTransition.blur,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    filter: 20,
    kenBurns: 0,
    corner: .35,
  ),
  VideoTemplate(
    id: 'month',
    name: 'Tháng này',
    tagline: 'Ảnh bật vào từng ngày trên lịch',
    group: TemplateGroup.hot,
    layout: SceneLayout.calendar,
    transition: VideoTransition.cut,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    filter: 9,
    kenBurns: 0,
    background: Color(0xFFF7F4EE),
    ink: Color(0xFF23201D),
  ),
  VideoTemplate(
    id: 'cover',
    name: 'Bìa tạp chí',
    tagline: 'Tên báo lớn, dòng phụ, mã vạch',
    group: TemplateGroup.magazine,
    layout: SceneLayout.full,
    transition: VideoTransition.flash,
    beatsPerShot: 4,
    overlay: VideoOverlay.cover,
    filter: 27,
    kenBurns: .5,
    title: 'phong cách',
  ),
  VideoTemplate(
    id: 'editorial',
    name: 'Bài báo ảnh',
    tagline: 'Chữ có chân, đường kẻ, số trang',
    group: TemplateGroup.magazine,
    layout: SceneLayout.page,
    transition: VideoTransition.page,
    beatsPerShot: 4,
    overlay: VideoOverlay.none,
    filter: 25,
    kenBurns: .4,
    background: Color(0xFFF6F3EE),
    ink: Color(0xFF1C1A18),
    title: 'một ngày đẹp trời',
  ),
  VideoTemplate(
    id: 'mosaic',
    name: 'Khảm chữ',
    tagline: 'Ô to nhỏ đan nhau, một ô là chữ',
    group: TemplateGroup.magazine,
    layout: SceneLayout.mosaic,
    transition: VideoTransition.whipUp,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    mix: [SceneLayout.mosaic, SceneLayout.full, SceneLayout.slant, SceneLayout.full],
    filter: 22,
    kenBurns: .5,
    gap: .22,
    corner: 0,
    background: Color(0xFF0E0E0F),
    title: 'chuyện của mình',
  ),
  VideoTemplate(
    id: 'triptych',
    name: 'Ba dải',
    tagline: 'Ba ảnh ngang liền mạch',
    group: TemplateGroup.magazine,
    layout: SceneLayout.trio,
    transition: VideoTransition.whip,
    beatsPerShot: 4,
    overlay: VideoOverlay.recap,
    mix: [SceneLayout.trio, SceneLayout.full, SceneLayout.trio, SceneLayout.split],
    filter: 14,
    kenBurns: .7,
    gap: 0,
    corner: 0,
    title: 'đi đâu đó',
  ),
  VideoTemplate(
    id: 'precious',
    name: 'Ngày quý giá',
    tagline: 'Ảnh in viền trắng, vệt nắng, chữ viết tay',
    group: TemplateGroup.film,
    layout: SceneLayout.prints,
    backdrop: VideoBackdrop.blur,
    transition: VideoTransition.burn,
    beatsPerShot: 4,
    overlay: VideoOverlay.script,
    mix: [SceneLayout.prints, SceneLayout.echo, SceneLayout.prints, SceneLayout.full],
    filter: 23,
    kenBurns: .5,
    grain: .4,
    title: 'ngày bình yên',
  ),
  VideoTemplate(
    id: 'echo',
    name: 'Khung lặp',
    tagline: 'Một ảnh trong ba khung phim xếp lệch',
    group: TemplateGroup.film,
    layout: SceneLayout.echo,
    backdrop: VideoBackdrop.blur,
    transition: VideoTransition.flicker,
    beatsPerShot: 2,
    overlay: VideoOverlay.script,
    filter: 29,
    kenBurns: .4,
    grain: .35,
    title: 'mùa cũ',
  ),
  VideoTemplate(
    id: 'booth',
    name: 'Photobooth',
    tagline: 'Dải ảnh lấy liền nhả từng tấm',
    group: TemplateGroup.film,
    layout: SceneLayout.booth,
    transition: VideoTransition.cut,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    filter: 12,
    kenBurns: 0,
    background: Color(0xFFE9DDD3),
    ink: Color(0xFF3A3632),
    title: 'tụi mình',
  ),
  VideoTemplate(
    id: 'street',
    name: 'Nhịp phố',
    tagline: 'Mỗi cảnh một bố cục, chữ đập theo phách',
    group: TemplateGroup.beat,
    layout: SceneLayout.full,
    transition: VideoTransition.glitch,
    beatsPerShot: 2,
    overlay: VideoOverlay.stomp,
    mix: [SceneLayout.full, SceneLayout.slant, SceneLayout.tiles, SceneLayout.nine, SceneLayout.slices, SceneLayout.echo],
    filter: 24,
    kenBurns: .5,
    punch: true,
    gap: .1,
    corner: 0,
    title: 'sống hết mình đi',
  ),
  VideoTemplate(
    id: 'shutter',
    name: 'Chụp liên tiếp',
    tagline: 'Chín ô chớp sáng theo nhịp',
    group: TemplateGroup.beat,
    layout: SceneLayout.nine,
    transition: VideoTransition.flash,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    mix: [SceneLayout.nine, SceneLayout.full, SceneLayout.full, SceneLayout.nine],
    filter: 20,
    kenBurns: .3,
    flash: true,
    gap: .12,
    corner: 0,
  ),
  VideoTemplate(
    id: 'slant',
    name: 'Khung chéo',
    tagline: 'Mảnh cắt chéo khe trắng lao vào',
    group: TemplateGroup.beat,
    layout: SceneLayout.slant,
    transition: VideoTransition.whip,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    mix: [SceneLayout.slant, SceneLayout.full, SceneLayout.slant, SceneLayout.slices],
    filter: 20,
    kenBurns: .6,
    gap: .25,
    corner: 0,
    background: Color(0xFFFFFFFF),
    ink: Color(0xFF151515),
  ),
  VideoTemplate(
    id: 'scrap',
    name: 'Sổ dán',
    tagline: 'Giấy xé, băng dính, nét vẽ tay',
    group: TemplateGroup.daily,
    layout: SceneLayout.scrap,
    transition: VideoTransition.tear,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    filter: 10,
    kenBurns: 0,
    background: Color(0xFFF4EFE6),
    ink: Color(0xFF3A3632),
    title: 'nhật ký nhỏ',
  ),
  VideoTemplate(
    id: 'before',
    name: 'Trước và sau',
    tagline: 'Vạch chia quét qua hai ảnh',
    group: TemplateGroup.daily,
    layout: SceneLayout.before,
    transition: VideoTransition.cut,
    beatsPerShot: 2,
    overlay: VideoOverlay.none,
    kenBurns: 0,
  ),
];

VideoTemplate templateById(String id) => videoTemplates.firstWhere((t) => t.id == id, orElse: () => videoTemplates.first);

/// Vị trí tiêu đề.
enum TitlePos {
  auto('Theo mẫu'),
  top('Trên'),
  center('Giữa'),
  bottom('Dưới');

  const TitlePos(this.label);
  final String label;
}

/// Phông chữ cho tiêu đề, chú thích (đóng gói trong assets/fonts).
class VideoFont {
  const VideoFont(this.label, this.family, this.weight, {this.italic = false});
  final String label, family;
  final int weight;
  final bool italic;
}

const videoFonts = [
  VideoFont('Hiện đại', 'WhaleSans', 800),
  VideoFont('Có chân', 'WhaleSerif', 500, italic: true),
  VideoFont('Viết tay', 'WhaleHand', 700),
  VideoFont('Chữ đứng', 'WhaleCond', 600),
  VideoFont('Máy chữ', 'WhaleMono', 500),
];

const videoInkColors = [
  Color(0xFFFFFFFF),
  Color(0xFF1D1D1F),
  Color(0xFFFFD54A),
  Color(0xFFFF8A65),
  Color(0xFFFF5A7A),
  Color(0xFF8FD3C1),
  Color(0xFF6EA8FF),
  Color(0xFFB79CFF),
];

const videoBackgrounds = [
  Color(0xFF000000),
  Color(0xFFFFFFFF),
  Color(0xFF141210),
  Color(0xFF2B2D33),
  Color(0xFFFAF8F5),
  Color(0xFFF3EDE2),
  Color(0xFFE4D3BE),
  Color(0xFFFDE2E4),
  Color(0xFFF2A7B4),
  Color(0xFFE2725B),
  Color(0xFFF3C969),
  Color(0xFFE3F1E1),
  Color(0xFF8FA98A),
  Color(0xFF1F3D34),
  Color(0xFFDDEBF7),
  Color(0xFF7FA6CC),
  Color(0xFF1D2F4E),
  Color(0xFFCFC3E6),
  Color(0xFF5B2A3C),
];

/// Phần người dùng chỉnh trong mẫu. Mặc định lấy từ mẫu; đổi mẫu thì về lại mặc định của mẫu mới.
class VideoStyle {
  VideoStyle.of(VideoTemplate t)
      : kenBurns = t.kenBurns,
        grain = t.grain,
        flash = t.flash,
        punch = t.punch,
        background = t.background,
        backdrop = t.backdrop,
        ink = t.ink,
        gap = t.gap,
        corner = t.corner;

  bool showTitle = true;
  int? font; // chỉ số trong videoFonts; null = phông của mẫu
  Color? titleColor;
  double titleScale = 1;
  TitlePos titlePos = TitlePos.auto;

  bool showRec = true; // REC và giờ (mẫu vlog)
  bool showFrame = true; // viền phim / viền trắng
  bool showStamp = true; // dấu ngày kiểu máy film
  double kenBurns, grain;
  bool flash, punch;
  Color background, ink;

  /// Kiểu nền người dùng (hoặc mẫu) chọn. Null = theo từng kiểu ghép.
  VideoBackdrop? backdrop;

  /// Nền dùng cho cảnh ghép kiểu [l]. Chưa chọn gì thì các kiểu ghép đều nằm trên màu trơn.
  VideoBackdrop backdropOf(SceneLayout l) =>
      backdrop ??
      switch (l) {
        SceneLayout.blur || SceneLayout.card => VideoBackdrop.blur,
        SceneLayout.polaroid || SceneLayout.scatter || SceneLayout.booth || SceneLayout.calendar => VideoBackdrop.paper,
        SceneLayout.scrap => VideoBackdrop.lines,
        _ => VideoBackdrop.plain,
      };

  /// Khoảng cách và góc bo giữa các ô (cảnh ghép nhiều ảnh), 0..1.
  double gap, corner;

  /// Các ô hiện lần lượt theo phách thay vì cùng lúc.
  bool stagger = true;

  Map<String, dynamic> toJson() => {
        'showTitle': showTitle,
        if (font != null) 'font': font,
        if (titleColor != null) 'titleColor': titleColor!.toARGB32(),
        'titleScale': titleScale,
        'titlePos': titlePos.name,
        'showRec': showRec,
        'showFrame': showFrame,
        'showStamp': showStamp,
        'kenBurns': kenBurns,
        'grain': grain,
        'flash': flash,
        'punch': punch,
        'background': background.toARGB32(),
        'backdrop': backdrop?.name,
        'gap': gap,
        'corner': corner,
        'stagger': stagger,
      };

  void readJson(Map<String, dynamic> m) {
    showTitle = m['showTitle'] as bool? ?? showTitle;
    font = (m['font'] as int?)?.clamp(0, videoFonts.length - 1);
    titleColor = switch (m['titleColor']) { final int v => Color(v), _ => null };
    titleScale = (m['titleScale'] as num?)?.toDouble() ?? titleScale;
    titlePos = TitlePos.values.asNameMap()[m['titlePos']] ?? titlePos;
    showRec = m['showRec'] as bool? ?? showRec;
    showFrame = m['showFrame'] as bool? ?? showFrame;
    showStamp = m['showStamp'] as bool? ?? showStamp;
    kenBurns = (m['kenBurns'] as num?)?.toDouble() ?? kenBurns;
    grain = (m['grain'] as num?)?.toDouble() ?? grain;
    flash = m['flash'] as bool? ?? flash;
    punch = m['punch'] as bool? ?? punch;
    gap = (m['gap'] as num?)?.toDouble() ?? gap;
    corner = (m['corner'] as num?)?.toDouble() ?? corner;
    stagger = m['stagger'] as bool? ?? stagger;
    if (m['background'] case final int v) background = Color(v);
    if (m.containsKey('backdrop')) backdrop = VideoBackdrop.values.asNameMap()[m['backdrop']];
  }
}
