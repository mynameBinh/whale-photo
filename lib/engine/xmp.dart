import 'pipeline.dart';

/// Đọc preset Lightroom / Camera Raw (.xmp, các thuộc tính crs:…) thành thông số SERENE.
class XmpPreset {
  XmpPreset(this.name, this.params, this.extras);
  final String name;
  final ParamMap params;
  final Extras extras;

  static XmpPreset parse(String text, {String fallbackName = 'Preset XMP'}) {
    final vals = <String, String>{};
    for (final m in RegExp(r'crs:(\w+)="([^"]*)"').allMatches(text)) {
      vals[m.group(1)!] = m.group(2)!;
    }
    for (final m in RegExp(r'<crs:(\w+)>([^<]*)</crs:\1>').allMatches(text)) {
      vals[m.group(1)!] = m.group(2)!.trim();
    }
    if (vals.isEmpty) throw const FormatException('File .xmp này không có thông số Lightroom (crs:…).');
    double? n(String k) => double.tryParse((vals[k] ?? '').replaceAll('+', ''));

    final p = <String, double>{};
    void map(String crs, String key, [double k = 1]) {
      final v = n(crs);
      if (v != null && v != 0) p[key] = v * k;
    }

    map('Exposure2012', 'basic.exposure');
    map('Contrast2012', 'basic.contrast');
    map('Highlights2012', 'basic.highlights');
    map('Shadows2012', 'basic.shadows');
    map('Whites2012', 'basic.whites');
    map('Blacks2012', 'basic.blacks');
    map('Texture', 'basic.texture');
    map('Clarity2012', 'basic.clarity');
    map('Dehaze', 'basic.dehaze');
    map('Vibrance', 'basic.vibrance');
    map('Saturation', 'basic.saturation');
    map('IncrementalTemperature', 'norm.temp', 20);
    map('IncrementalTint', 'norm.tint');
    map('Sharpness', 'detail.sharpen');
    map('SharpenRadius', 'detail.radius');
    map('SharpenEdgeMasking', 'detail.masking');
    map('LuminanceSmoothing', 'detail.noise');
    map('ColorNoiseReduction', 'detail.colorNoise');
    map('PostCropVignetteAmount', 'effects.vignette');
    map('PostCropVignetteMidpoint', 'effects.midpoint');
    map('GrainAmount', 'effects.grain');
    map('GrainSize', 'effects.grainSize');
    map('LensManualDistortionAmount', 'lens.distortion', -1);
    map('VignetteAmount', 'lens.vignette');
    map('PerspectiveVertical', 'transform.vertical');
    map('PerspectiveHorizontal', 'transform.horizontal');
    map('PerspectiveRotate', 'transform.rotate');
    map('ShadowTint', 'calib.shadowTint');
    for (final (c, k) in const [('Red', 'red'), ('Green', 'green'), ('Blue', 'blue')]) {
      map('${c}Hue', 'calib.${k}Hue');
      map('${c}Saturation', 'calib.${k}Sat');
    }
    final sc = n('PerspectiveScale');
    if (sc != null && sc != 100) p['transform.scale'] = sc;

    final x = Extras();
    // Trộn màu (HSL) theo 8 dải.
    const bands = ['Red', 'Orange', 'Yellow', 'Green', 'Aqua', 'Blue', 'Purple', 'Magenta'];
    for (var i = 0; i < 8; i++) {
      x.mixer[i] = [n('HueAdjustment${bands[i]}') ?? 0, n('SaturationAdjustment${bands[i]}') ?? 0, n('LuminanceAdjustment${bands[i]}') ?? 0];
    }
    // Chỉnh màu theo vùng (mới) hoặc tách tông (cũ).
    final grade = [
      [n('ColorGradeShadowHue') ?? n('SplitToningShadowHue') ?? 0, n('ColorGradeShadowSat') ?? n('SplitToningShadowSaturation') ?? 0],
      [n('ColorGradeMidtoneHue') ?? 0, n('ColorGradeMidtoneSat') ?? 0],
      [n('ColorGradeHighlightHue') ?? n('SplitToningHighlightHue') ?? 0, n('ColorGradeHighlightSat') ?? n('SplitToningHighlightSaturation') ?? 0],
    ];
    x.grading = grade;
    final blend = n('ColorGradeBlending');
    if (blend != null) p['grading.blend'] = blend;
    final bal = n('ColorGradeBalance') ?? n('SplitToningBalance');
    if (bal != null && bal != 0) p['grading.balance'] = bal;

    // Đường cong tông (điểm 0..255).
    List<List<double>>? curve(String tag) {
      final m = RegExp('<crs:$tag>\\s*<rdf:Seq>(.*?)</rdf:Seq>', dotAll: true).firstMatch(text);
      if (m == null) return null;
      final pts = <List<double>>[];
      for (final li in RegExp(r'<rdf:li>\s*([\d.]+)\s*,\s*([\d.]+)\s*</rdf:li>').allMatches(m.group(1)!)) {
        pts.add([double.parse(li.group(1)!) / 255, double.parse(li.group(2)!) / 255]);
      }
      if (pts.length < 2) return null;
      final identity = pts.every((q) => (q[0] - q[1]).abs() < 1e-3);
      return identity ? null : pts;
    }

    final rgb = curve('ToneCurvePV2012');
    if (rgb != null) x.curveRgb = rgb;
    x.curveR = curve('ToneCurvePV2012Red');
    x.curveG = curve('ToneCurvePV2012Green');
    x.curveB = curve('ToneCurvePV2012Blue');

    final title = RegExp(r'<rdf:Alt>\s*<rdf:li[^>]*>([^<]+)</rdf:li>').firstMatch(text)?.group(1)?.trim();
    return XmpPreset(title == null || title.isEmpty ? fallbackName : title, p, x);
  }
}
