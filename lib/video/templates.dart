import 'package:flutter/painting.dart';

import 'scenes.dart';
import 'transitions.dart';

export 'scenes.dart' show SceneLayout;
export 'transitions.dart' show VideoTransition;

/// Lớp trang trí trên cùng của mẫu.
enum VideoOverlay { none, vlog, film, polaroid, soft, grid, beat }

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
    this.filter = 0,
    this.kenBurns = .5,
    this.punch = false,
    this.flash = false,
    this.grain = 0,
    this.background = const Color(0xFF000000),
    this.ink = const Color(0xFFFFFFFF),
    this.title = '',
    this.thumbColors = const [Color(0xFF6E8FB5), Color(0xFF1E2A3A)],
  });

  final String id, name, tagline, title;
  final SceneLayout layout;
  final VideoTransition transition;
  final int beatsPerShot, filter;
  final VideoOverlay overlay;
  final double kenBurns, grain;
  final bool punch, flash;
  final Color background, ink;
  final List<Color> thumbColors;
}

/// Các mẫu daily. Chỉ số bộ lọc theo danh sách trong engine/filters.dart.
const videoTemplates = [
  // Mặc định: không chuyển cảnh, không hiệu ứng, cắt gắt từng ảnh / clip đúng phách nhạc.
  VideoTemplate(
    id: 'cut',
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
  Color(0xFF141210),
  Color(0xFFFFFFFF),
  Color(0xFFFAF8F5),
  Color(0xFFF3EDE2),
  Color(0xFFFDE2E4),
  Color(0xFFDDEBF7),
  Color(0xFFE3F1E1),
];

/// Phần người dùng chỉnh trong mẫu. Mặc định lấy từ mẫu; đổi mẫu thì về lại mặc định của mẫu mới.
class VideoStyle {
  VideoStyle.of(VideoTemplate t)
      : kenBurns = t.kenBurns,
        grain = t.grain,
        flash = t.flash,
        punch = t.punch,
        background = t.background,
        ink = t.ink;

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

  /// Khoảng cách và góc bo giữa các ô (cảnh ghép nhiều ảnh), 0..1.
  double gap = .3, corner = .25;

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
  }
}
