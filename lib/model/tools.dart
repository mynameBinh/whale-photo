import '../theme/tokens.dart';

/// Nhóm công cụ = tab dưới đáy trên mobile = nhóm trong panel trên Windows.
enum ToolGroup {
  adjust('Chỉnh ảnh', 'chuẩn hóa, match, cắt, preset'),
  beauty('Trang điểm', 'da, khuyết điểm, son phấn, dáng'),
  erase('Tẩy', ''),
  whale('Whale', ''),
  color('Màu', 'cơ bản, đường cong, trộn màu…'),
  correct('Hiệu chỉnh', 'chi tiết, ống kính, biến đổi, hiệu ứng'),
  preset('LUT', '');

  const ToolGroup(this.label, this.note);
  final String label, note;
}

enum ValueFormat { plain, signed, ev, kelvin, percent, degree, pixels, decimal }

class SliderDef {
  const SliderDef(this.id, this.label, {this.min = -100, this.max = 100, this.def = 0, this.fmt = ValueFormat.signed});
  final String id, label;
  final double min, max, def;
  final ValueFormat fmt;

  String format(double v) {
    switch (fmt) {
      case ValueFormat.plain:
        return v.round().toString();
      case ValueFormat.signed:
        final r = v.round();
        return r > 0 ? '+$r' : r < 0 ? '−${-r}' : '0';
      case ValueFormat.ev:
        final s = v.abs().toStringAsFixed(2);
        return v > 0.004 ? '+$s' : v < -0.004 ? '−$s' : '0.00';
      case ValueFormat.kelvin:
        final r = v.round();
        return r == 0 ? '0' : (r > 0 ? '+${r}K' : '−${-r}K');
      case ValueFormat.percent:
        return '${v.round()}%';
      case ValueFormat.degree:
        return '${v.toStringAsFixed(1)}°';
      case ValueFormat.pixels:
        return '${v.round()} px';
      case ValueFormat.decimal:
        return v.toStringAsFixed(1);
    }
  }
}

/// Chế độ phụ hiện ở hàng tiêu đề công cụ (vd. Trang điểm: Tự động / Tự chỉnh).
class ToolMode {
  const ToolMode(this.label, this.sliders);
  final String label;
  final List<SliderDef> sliders;
}

class ToolDef {
  const ToolDef({
    required this.id,
    required this.name,
    required this.short,
    required this.group,
    required this.desc,
    this.hue = hueNeutral,
    this.isAI = false,
    this.primary = 'Tự động',
    this.secondary = 'Đặt lại',
    this.hasActions = true,
    this.shortcut,
    this.englishName,
    this.sliders = const [],
    this.modes = const [],
  });

  final String id, name, short, desc;
  final ToolGroup group;
  final Hue hue;
  final bool isAI, hasActions;
  final String primary, secondary;
  final String? shortcut, englishName;
  final List<SliderDef> sliders;
  final List<ToolMode> modes;

  List<SliderDef> slidersFor(int mode) => modes.isEmpty ? sliders : modes[mode.clamp(0, modes.length - 1)].sliders;
  List<SliderDef> get allSliders => [...sliders, for (final m in modes) ...m.sliders];
}

const _k = ValueFormat.kelvin, _ev = ValueFormat.ev, _p = ValueFormat.plain, _pct = ValueFormat.percent;

const tools = <ToolDef>[
  // ── Chỉnh ảnh ──
  ToolDef(
    id: 'norm', name: 'Chuẩn hóa ảnh gốc', short: 'Chuẩn hóa', group: ToolGroup.adjust, hue: hueNormalize, isAI: true, shortcut: '1',
    secondary: 'Hiện vùng xám',
    desc: 'Cân bằng trắng, phơi sáng, tương phản… cho ảnh (nhất là RAW) về chuẩn trước khi match màu.',
    sliders: [
      SliderDef('keep', 'Giữ không khí ánh sáng', min: 0, max: 100, def: 100, fmt: _p),
      SliderDef('temp', 'Nhiệt độ', min: -2000, max: 2000, fmt: _k),
      SliderDef('tint', 'Tint'),
      SliderDef('exposure', 'Phơi sáng', min: -3, max: 3, fmt: _ev),
      SliderDef('contrast', 'Tương phản'),
      SliderDef('highlights', 'Vùng sáng'),
      SliderDef('shadows', 'Vùng tối'),
      SliderDef('whites', 'Điểm trắng'),
      SliderDef('blacks', 'Điểm đen'),
      SliderDef('vibrance', 'Vibrance'),
    ],
  ),
  ToolDef(
    id: 'match', name: 'Match màu', short: 'Match', group: ToolGroup.adjust, hue: hueMatch, isAI: true, shortcut: '2',
    secondary: 'Chọn ảnh mẫu',
    desc: 'Chép tông màu từ ảnh mẫu sang ảnh này. Tông da được giữ riêng để không bị ám màu.',
    sliders: [
      SliderDef('strength', 'Độ đậm', min: 0, max: 100, def: 0, fmt: _p),
      SliderDef('keepSkin', 'Giữ màu da', min: 0, max: 100, def: 50, fmt: _p),
      SliderDef('saturation', 'Độ rực'),
    ],
  ),
  ToolDef(
    id: 'crop', name: 'Cắt & xoay', short: 'Cắt', group: ToolGroup.adjust, shortcut: 'R',
    primary: 'Tự cân ngang',
    desc: 'Kéo khung trên ảnh hoặc chọn tỉ lệ, xoay 90°, lật. Tự cân ngang sửa đường chân trời bị nghiêng.',
    sliders: [SliderDef('angle', 'Xoay thẳng', min: -45, max: 45, fmt: ValueFormat.degree)],
  ),
  ToolDef(
    id: 'frame', name: 'Khung & viền', short: 'Khung', group: ToolGroup.adjust, hasActions: false,
    desc: 'Thêm viền quanh ảnh, đặt ảnh dọc vào khung vuông để đăng Instagram không bị cắt, bo góc ảnh.',
    sliders: [
      SliderDef('size', 'Độ dày viền', min: 0, max: 30, def: 0, fmt: _p),
      SliderDef('round', 'Bo góc ảnh', min: 0, max: 100, def: 0, fmt: _p),
    ],
  ),
  ToolDef(
    id: 'text', name: 'Chữ', short: 'Chữ', group: ToolGroup.adjust, hasActions: false,
    desc: 'Thêm chữ lên ảnh: chọn phông, màu, nền chữ; kéo chữ trên ảnh để đặt chỗ.',
  ),
  // ── Trang điểm ──
  ToolDef(
    id: 'skin', name: 'Màu da & làm mịn', short: 'Màu da', group: ToolGroup.beauty, hue: hueSkin, isAI: true, shortcut: '3',
    desc: 'Tìm da trên mặt, cổ, tay (bỏ mắt, mày, môi) rồi chỉnh sáng, hồng hào, ấm lạnh, làm mịn và đều màu.',
    sliders: [
      SliderDef('light', 'Sáng da'),
      SliderDef('rosy', 'Hồng hào', min: 0, max: 100, fmt: _p),
      SliderDef('warm', 'Lạnh – Ấm'),
      SliderDef('smooth', 'Làm mịn', min: 0, max: 100, fmt: _p),
      SliderDef('even', 'Làm đều màu da', min: 0, max: 100, fmt: _p),
      SliderDef('pores', 'Giữ lỗ chân lông'),
    ],
  ),
  ToolDef(
    id: 'blemish', name: 'Xóa khuyết điểm', short: 'Khuyết điểm', group: ToolGroup.beauty, hue: hueBlemish, isAI: true, shortcut: '4',
    desc: 'Chạm vào mụn, vết thâm để xóa; kéo dọc theo sẹo hoặc sợi tóc. Tự động tìm và xóa mọi đốm trên mặt, giữ nốt ruồi.',
    sliders: [
      SliderDef('eyeBags', 'Quầng mắt', min: 0, max: 100, fmt: _p),
      SliderDef('wrinkles', 'Nếp nhăn', min: 0, max: 100, fmt: _p),
      SliderDef('shine', 'Bóng dầu', min: 0, max: 100, fmt: _p),
    ],
  ),
  ToolDef(
    id: 'makeup', name: 'Trang điểm', short: 'Trang điểm', group: ToolGroup.beauty, hue: hueMakeup, isAI: true, shortcut: '5',
    desc: 'Chọn từng phần, đổi kiểu và màu, hoặc tự vẽ bằng cọ.',
    sliders: [
      SliderDef('lip', 'Son môi', min: 0, max: 100, fmt: _p),
      SliderDef('blush', 'Má hồng', min: 0, max: 100, fmt: _p),
      SliderDef('eye', 'Phấn mắt', min: 0, max: 100, fmt: _p),
      SliderDef('liner', 'Kẻ mắt', min: 0, max: 100, fmt: _p),
      SliderDef('lash', 'Mi', min: 0, max: 100, fmt: _p),
      SliderDef('brow', 'Mày', min: 0, max: 100, fmt: _p),
      SliderDef('lens', 'Kính màu', min: 0, max: 100, fmt: _p),
      SliderDef('contour', 'Tạo khối', min: 0, max: 100, fmt: _p),
      SliderDef('glow', 'Bắt sáng', min: 0, max: 100, fmt: _p),
      SliderDef('base', 'Phấn nền', min: 0, max: 100, fmt: _p),
      SliderDef('bright', 'Mắt sáng', min: 0, max: 100, fmt: _p),
      SliderDef('teeth', 'Trắng răng', min: 0, max: 100, fmt: _p),
    ],
  ),
  ToolDef(
    id: 'shape', name: 'Nắn dáng', short: 'Nắn dáng', group: ToolGroup.beauty, hue: hueShape, isAI: true, shortcut: '6',
    desc: 'Tìm khung người và khuôn mặt rồi nắn theo thanh kéo. Nền quanh người được giữ thẳng.',
    modes: [
      ToolMode('Dáng người', [
        SliderDef('slim', 'Thon người'),
        SliderDef('shoulder', 'Vai'),
        SliderDef('trap', 'Cầu vai'),
        SliderDef('neck', 'Cổ'),
        SliderDef('chest', 'Ngực'),
        SliderDef('arms', 'Bắp tay'),
        SliderDef('forearm', 'Cẳng tay'),
        SliderDef('waist', 'Eo'),
        SliderDef('belly', 'Bụng'),
        SliderDef('hips', 'Hông'),
        SliderDef('thigh', 'Đùi'),
        SliderDef('calf', 'Bắp chân'),
        SliderDef('legs', 'Chân dài'),
        SliderDef('keepBg', 'Giữ nền', min: 0, max: 100, def: 40, fmt: _p),
      ]),
      ToolMode('Khuôn mặt', [
        SliderDef('face', 'Thon mặt'),
        SliderDef('jaw', 'Hàm'),
        SliderDef('cheek', 'Gò má'),
        SliderDef('chin', 'Cằm'),
        SliderDef('forehead', 'Trán'),
        SliderDef('head', 'Đầu nhỏ'),
        SliderDef('eyes', 'Mắt to'),
        SliderDef('eyeGap', 'Khoảng mắt'),
        SliderDef('eyeTilt', 'Đuôi mắt'),
        SliderDef('brow', 'Chân mày'),
        SliderDef('nose', 'Cánh mũi'),
        SliderDef('noseLen', 'Dài mũi'),
        SliderDef('mouth', 'Miệng'),
        SliderDef('lips', 'Dày môi'),
        SliderDef('smile', 'Cười'),
      ]),
    ],
  ),
  // ── Tẩy ──
  ToolDef(
    id: 'erase', name: 'Tẩy vật', short: 'Tẩy vật', group: ToolGroup.erase, hue: hueErase, isAI: true, shortcut: '7',
    primary: 'Tẩy', secondary: 'Bỏ chọn',
    desc: 'Chạm vào vật (người lạ, biển báo…) hoặc khoanh quanh vật, app tự chọn trọn vật. Dây điện, vết bẩn thì tô tay. Rồi bấm Tẩy.',
    modes: [
      ToolMode('Thông minh', [SliderDef('grow', 'Mở rộng vùng chọn', min: 0, max: 40, def: 8, fmt: ValueFormat.pixels)]),
      ToolMode('Tô tay', [SliderDef('brush', 'Cỡ cọ', min: 4, max: 200, def: 40, fmt: ValueFormat.pixels)]),
      ToolMode('Bớt vùng', [SliderDef('eraser', 'Cỡ cọ', min: 4, max: 200, def: 40, fmt: ValueFormat.pixels)]),
    ],
  ),
  ToolDef(
    id: 'bokeh', name: 'Xóa phông', short: 'Xóa phông', group: ToolGroup.erase, hue: hueErase, isAI: true,
    desc: 'Tách người ra khỏi nền rồi làm mờ hậu cảnh như chụp bằng máy ảnh khẩu lớn.',
    sliders: [
      SliderDef('amount', 'Độ mờ nền', min: 0, max: 100, def: 0, fmt: _p),
      SliderDef('feather', 'Mép mềm', min: 0, max: 100, def: 30, fmt: _p),
      SliderDef('bgLight', 'Sáng nền', min: -100, max: 100, def: 0),
    ],
  ),
  // ── Whale ──
  ToolDef(
    id: 'whale', name: 'Sửa vùng', short: 'Sửa vùng', group: ToolGroup.whale, hue: hueMatch, isAI: true, shortcut: 'W',
    primary: 'Mô tả', secondary: 'Bỏ chọn',
    desc: 'Chọn một vùng trên ảnh rồi mô tả muốn đổi gì. Ngoài vùng chọn, ảnh giữ nguyên.',
    modes: [
      ToolMode('Bút', [SliderDef('brush', 'Cỡ bút', min: 4, max: 200, def: 50, fmt: ValueFormat.pixels)]),
      ToolMode('Chữ nhật', []),
      ToolMode('Tròn', []),
      ToolMode('Tự do', []),
      ToolMode('Bớt', [SliderDef('eraser', 'Cỡ bút', min: 4, max: 200, def: 50, fmt: ValueFormat.pixels)]),
    ],
  ),
  // ── Màu ──
  ToolDef(
    id: 'basic', name: 'Cơ bản', short: 'Cơ bản', group: ToolGroup.color, englishName: 'Basic',
    desc: 'Ánh sáng và độ rõ cho toàn ảnh, áp sau các công cụ AI.',
    sliders: [
      SliderDef('exposure', 'Phơi sáng', min: -5, max: 5, fmt: _ev),
      SliderDef('contrast', 'Tương phản'),
      SliderDef('highlights', 'Vùng sáng'),
      SliderDef('shadows', 'Vùng tối'),
      SliderDef('whites', 'Điểm trắng'),
      SliderDef('blacks', 'Điểm đen'),
      SliderDef('texture', 'Kết cấu'),
      SliderDef('clarity', 'Độ rõ'),
      SliderDef('dehaze', 'Khử sương'),
      SliderDef('vibrance', 'Vibrance'),
      SliderDef('saturation', 'Độ bão hòa'),
    ],
  ),
  ToolDef(
    id: 'curve', name: 'Đường cong', short: 'Đường cong', group: ToolGroup.color, englishName: 'Tone Curve', hasActions: false,
    desc: 'Kéo điểm trên đường cong để chỉnh từng vùng sáng tối, hoặc từng kênh màu.',
  ),
  ToolDef(
    id: 'mixer', name: 'Trộn màu', short: 'Trộn màu', group: ToolGroup.color, englishName: 'Color Mixer', hasActions: false,
    desc: 'Chỉnh riêng từng màu: đổi sắc, tăng giảm độ đậm và độ sáng.',
    sliders: [SliderDef('hue', 'Sắc độ'), SliderDef('sat', 'Độ bão hòa'), SliderDef('lum', 'Độ sáng')],
  ),
  ToolDef(
    id: 'grading', name: 'Chỉnh màu theo vùng', short: 'Màu theo vùng', group: ToolGroup.color, englishName: 'Color Grading', hasActions: false,
    desc: 'Nhuộm màu riêng cho vùng tối, vùng trung tính và vùng sáng.',
    sliders: [SliderDef('blend', 'Hòa trộn', min: 0, max: 100, def: 50, fmt: _p), SliderDef('balance', 'Cân bằng')],
  ),
  ToolDef(
    id: 'local', name: 'Chỉnh theo vùng', short: 'Theo vùng', group: ToolGroup.color, hasActions: false,
    desc: 'Chỉnh riêng một vùng: chuyển dần thẳng (vd. tối trời, sáng đất) hoặc vùng tròn (làm sáng chủ thể). Chạm hoặc kéo trên ảnh để đặt vùng.',
    sliders: [
      SliderDef('exposure', 'Phơi sáng'),
      SliderDef('contrast', 'Tương phản'),
      SliderDef('temp', 'Nhiệt độ màu'),
      SliderDef('saturation', 'Bão hòa'),
      SliderDef('size', 'Cỡ vùng', min: 5, max: 100, def: 40, fmt: _p),
      SliderDef('angle', 'Góc nghiêng', min: -90, max: 90, def: 0, fmt: ValueFormat.degree),
      SliderDef('soft', 'Độ chuyển', min: 0, max: 100, def: 50, fmt: _p),
    ],
  ),
  ToolDef(
    id: 'calib', name: 'Hiệu chỉnh màu gốc', short: 'Màu gốc', group: ToolGroup.color, englishName: 'Calibration', hasActions: false,
    desc: 'Chỉnh màu cơ bản của máy ảnh: vùng tối và ba màu chính.',
    sliders: [
      SliderDef('shadowTint', 'Vùng tối – tint'),
      SliderDef('redHue', 'Đỏ chính – sắc'),
      SliderDef('redSat', 'Đỏ chính – bão hòa'),
      SliderDef('greenHue', 'Lục chính – sắc'),
      SliderDef('greenSat', 'Lục chính – bão hòa'),
      SliderDef('blueHue', 'Lam chính – sắc'),
      SliderDef('blueSat', 'Lam chính – bão hòa'),
    ],
  ),
  // ── Hiệu chỉnh ──
  ToolDef(
    id: 'detail', name: 'Chi tiết', short: 'Chi tiết', group: ToolGroup.correct, englishName: 'Detail',
    desc: 'Làm nét và giảm nhiễu. Tự động đo mức nhiễu và độ nét của ảnh rồi đặt thanh trượt.',
    sliders: [
      SliderDef('sharpen', 'Độ nét', min: 0, max: 150, def: 40, fmt: _p),
      SliderDef('radius', 'Bán kính', min: 0.5, max: 3, def: 1, fmt: ValueFormat.decimal),
      SliderDef('masking', 'Mặt nạ', min: 0, max: 100, fmt: _p),
      SliderDef('noise', 'Giảm nhiễu', min: 0, max: 100, fmt: _p),
      SliderDef('colorNoise', 'Giảm nhiễu màu', min: 0, max: 100, def: 25, fmt: _p),
    ],
  ),
  ToolDef(
    id: 'lens', name: 'Hiệu chỉnh ống kính', short: 'Ống kính', group: ToolGroup.correct, englishName: 'Lens Corrections',
    desc: 'Sửa méo hình và tối góc. Tự động đo độ tối ở góc ảnh để bù.',
    sliders: [SliderDef('distortion', 'Méo hình'), SliderDef('vignette', 'Tối góc')],
  ),
  ToolDef(
    id: 'transform', name: 'Biến đổi', short: 'Biến đổi', group: ToolGroup.correct, englishName: 'Transform',
    desc: 'Dựng thẳng đường dọc, ngang (kiến trúc, nội thất). Tự động xoay theo đường thẳng chính.',
    sliders: [
      SliderDef('vertical', 'Dọc'),
      SliderDef('horizontal', 'Ngang'),
      SliderDef('rotate', 'Xoay', min: -10, max: 10, fmt: ValueFormat.degree),
      SliderDef('scale', 'Tỉ lệ', min: 50, max: 150, def: 100, fmt: _pct),
    ],
  ),
  ToolDef(
    id: 'effects', name: 'Hiệu ứng', short: 'Hiệu ứng', group: ToolGroup.correct, englishName: 'Effects', hasActions: false,
    desc: 'Tối góc sau khi cắt và hạt phim.',
    sliders: [
      SliderDef('vignette', 'Tối góc'),
      SliderDef('midpoint', 'Điểm giữa', min: 0, max: 100, def: 50, fmt: _p),
      SliderDef('grain', 'Hạt phim', min: 0, max: 100, fmt: _p),
      SliderDef('grainSize', 'Cỡ hạt', min: 0, max: 100, def: 25, fmt: _p),
    ],
  ),
];

ToolDef toolById(String id) => tools.firstWhere((t) => t.id == id);
List<ToolDef> toolsIn(ToolGroup g) => tools.where((t) => t.group == g).toList();

/// Thứ tự nhóm trong panel Windows (Preset đứng cùng nhóm Chỉnh ảnh).
const desktopGroups = [ToolGroup.adjust, ToolGroup.beauty, ToolGroup.erase, ToolGroup.whale, ToolGroup.color, ToolGroup.correct];

/// Công cụ làm việc trên một vùng chọn (tô, khoanh trên ảnh).
const maskTools = {'erase', 'whale'};
