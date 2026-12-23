import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../engine/ai/heal.dart';
import '../engine/ai/inpaint.dart';
import '../engine/ai/makeup.dart';
import '../engine/filters.dart';
import '../engine/pipeline.dart';

/// Chuyển chỉnh sửa của một ảnh sang JSON và ngược lại.
/// Dữ liệu lớn (miếng vá xóa vật, LUT nhập từ ngoài) nằm ở tệp riêng trong [dir],
/// ghi một lần; khi [embed] = true thì nhúng thẳng vào JSON (tệp dự án mang đi máy khác).
class EditsStore {
  EditsStore(this.dir);
  final Directory dir;

  static final _ids = Expando<String>();
  final _writing = <Future<void>>[];

  /// Đợi các tệp dữ liệu đang ghi xong (gọi trước khi ghi JSON trỏ tới chúng).
  Future<void> settle() async {
    final w = [..._writing];
    _writing.clear();
    await Future.wait(w);
  }

  File _file(String id) => File('${dir.path}/$id.bin');

  Object _save(Object owner, Uint8List bytes, bool embed) {
    if (embed) return 'z:${base64Encode(zlib.encode(bytes))}';
    final known = _ids[owner];
    if (known != null) return known;
    final id = 'd${DateTime.now().microsecondsSinceEpoch}_${math.Random().nextInt(1 << 20)}';
    _ids[owner] = id;
    if (!dir.existsSync()) dir.createSync(recursive: true);
    _writing.add(_write(_file(id).path, bytes));
    return id;
  }

  static Future<void> _write(String path, Uint8List bytes) => Isolate.run(() => File(path).writeAsBytesSync(ZLibCodec(level: 3).encode(bytes)));

  Uint8List _load(String ref) => Uint8List.fromList(zlib.decode(ref.startsWith('z:') ? base64Decode(ref.substring(2)) : _file(ref).readAsBytesSync()));

  Map<String, Object?> toJson(ParamMap params, Extras x, {bool embed = false}) => {
        'params': params,
        'curve': x.curveRgb,
        'mixer': x.mixer,
        'grading': x.grading,
        if (x.curveR != null) 'curveR': x.curveR,
        if (x.curveG != null) 'curveG': x.curveG,
        if (x.curveB != null) 'curveB': x.curveB,
        if (x.texts.isNotEmpty) 'texts': [for (final t in x.texts) t.toJson()],
        if (x.heals.isNotEmpty) 'heals': [for (final h in x.heals) h.toJson()],
        if (x.paints.isNotEmpty) 'paints': [for (final s in x.paints) s.toJson()],
        if (x.match case final m?) 'match': m.toJson(),
        // Bộ lọc dựng sẵn được dựng lại từ preset.filter, chỉ lưu LUT nhập từ ngoài.
        if (x.lut case final l? when (params['preset.filter'] ?? 0) < 1)
          'lut': {'size': l.size, 'title': l.title, 'data': _save(l, l.data.buffer.asUint8List(l.data.offsetInBytes, l.data.lengthInBytes), embed)},
        if (x.patches.isNotEmpty)
          'patches': [
            for (final p in x.patches) {'x': p.x, 'y': p.y, 'w': p.w, 'h': p.h, 'pw': p.pw, 'ph': p.ph, 'data': _save(p, p.rgba, embed)}
          ],
      };

  (ParamMap, Extras) fromJson(Map e) {
    List<List<double>> pts(dynamic v) => [for (final p in (v as List)) [for (final x in (p as List)) (x as num).toDouble()]];
    final params = <String, double>{for (final kv in (e['params'] as Map).entries) kv.key as String: (kv.value as num).toDouble()};
    // Thông số của bản cũ nay không còn (trang điểm theo kiểu có sẵn, tự xóa mụn).
    params.removeWhere((k, _) => const {'makeup.look', 'makeup.mode', 'makeup.autoAmount', 'makeup.natural', 'makeup.gloss', 'blemish.auto', 'blemish.sensitivity', 'blemish.acne', 'blemish.marks', 'blemish.red'}.contains(k));
    final x = Extras(
      curveRgb: e['curve'] == null ? null : pts(e['curve']),
      mixer: e['mixer'] == null ? null : pts(e['mixer']),
      grading: e['grading'] == null ? null : pts(e['grading']),
      curveR: e['curveR'] == null ? null : pts(e['curveR']),
      curveG: e['curveG'] == null ? null : pts(e['curveG']),
      curveB: e['curveB'] == null ? null : pts(e['curveB']),
      match: e['match'] == null ? null : MatchTransfer.fromJson(e['match'] as Map),
      texts: [for (final t in (e['texts'] as List? ?? const [])) TextItem.fromJson(t as Map)],
      heals: [for (final h in (e['heals'] as List? ?? const [])) HealSpot.fromJson(h as List)],
      paints: [for (final s in (e['paints'] as List? ?? const [])) PaintStroke.fromJson(s as Map)],
    );
    x.lut = filterLut((params['preset.filter'] ?? 0).round());
    // Thiếu một tệp dữ liệu thì bỏ riêng phần đó, giữ các chỉnh sửa khác.
    if (e['lut'] case final Map l) {
      try {
        final ref = l['data'] as String;
        x.lut = CubeLut(l['size'] as int, Float32List.sublistView(_load(ref)), title: l['title'] as String? ?? '');
        if (!ref.startsWith('z:')) _ids[x.lut!] = ref;
      } catch (_) {}
    }
    double n(Map m, String k) => (m[k] as num).toDouble();
    for (final p in (e['patches'] as List? ?? const []).cast<Map>()) {
      try {
        final ref = p['data'] as String;
        final patch = ErasePatch(n(p, 'x'), n(p, 'y'), n(p, 'w'), n(p, 'h'), p['pw'] as int, p['ph'] as int, _load(ref));
        if (!ref.startsWith('z:')) _ids[patch] = ref;
        x.patches.add(patch);
      } catch (_) {}
    }
    return (params, x);
  }

  /// Xóa tệp dữ liệu không còn được nhắc tới trong [jsons].
  void clean(Iterable<String> jsons) {
    if (!dir.existsSync()) return;
    for (final f in dir.listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      if (!name.endsWith('.bin')) continue;
      final id = name.substring(0, name.length - 4);
      if (!jsons.any((j) => j.contains(id))) f.deleteSync();
    }
  }
}
