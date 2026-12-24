import '../pipeline.dart';
import 'reshape.dart' show bodyShapeKeys, faceShapeKeys;
import 'vision.dart';

/// Chỉnh riêng từng người trong ảnh, clip.
/// Bộ chung nằm ở khóa quen thuộc ("makeup.lip"). Người nào đã chỉnh riêng thì có trọn một bộ của mình
/// ("makeup.@2.lip", kèm dấu "makeup.@2.own") và không theo bộ chung nữa.

String _pre(String tool, int who) => '$tool.@$who.';

bool hasOwn(ParamMap p, String tool, int who) => p.containsKey('${_pre(tool, who)}own');

/// Khóa này có thể chỉnh riêng từng người không. "Chân dài" kéo cả khung hình nên luôn là chuyện chung.
bool isPersonal(String tool, String id) => tool == 'makeup' || tool == 'shape' && (faceShapeKeys.contains(id) || bodyShapeKeys.contains(id) && id != 'legs');

/// Thông số của [tool] áp cho người [who] (null = bộ chung), ở dạng khóa thường.
ParamMap paramsFor(ParamMap p, String tool, int? who) {
  final start = '$tool.', own = who == null ? null : _pre(tool, who), mine = who != null && hasOwn(p, tool, who);
  return {
    for (final e in p.entries)
      if (mine && e.key.startsWith(own!))
        '$start${e.key.substring(own.length)}': e.value
      else if (e.key.startsWith(start) && !e.key.startsWith('$start@') && !(mine && isPersonal(tool, e.key.substring(start.length))))
        e.key: e.value,
  }..remove('${start}own');
}

/// Người [who] tách ra một bộ riêng, bắt đầu từ những gì đang thấy.
void ownParams(ParamMap p, String tool, int who) {
  if (hasOwn(p, tool, who)) return;
  final start = '$tool.', own = _pre(tool, who);
  p.addAll({
    for (final e in p.entries.toList())
      if (e.key.startsWith(start) && !e.key.startsWith('$start@') && isPersonal(tool, e.key.substring(start.length))) '$own${e.key.substring(start.length)}': e.value,
    '${own}own': 1,
  });
}

/// Đặt một thông số cho người [who]; null = cho mọi người, kể cả người đã có bộ riêng. [v] null = về mặc định.
void putParam(ParamMap p, String tool, int? who, String id, double? v) {
  void put(String k) => v == null ? p.remove(k) : p[k] = v;
  if (who != null && isPersonal(tool, id)) {
    ownParams(p, tool, who);
    return put('${_pre(tool, who)}$id');
  }
  put('$tool.$id');
  if (!isPersonal(tool, id)) return;
  final mark = RegExp('^${RegExp.escape(tool)}\\.@(\\d+)\\.own\$');
  for (final k in p.keys.toList()) {
    if (mark.firstMatch(k) case final m?) put('${_pre(tool, int.parse(m[1]!))}$id');
  }
}

/// Gỡ hết của [tool]. [ids]: chỉ những mục này (vd. riêng khuôn mặt, giữ dáng người).
void clearParams(ParamMap p, String tool, int? who, {List<String>? ids}) {
  if (who != null) {
    final own = _pre(tool, who);
    ownParams(p, tool, who);
    p.removeWhere((k, _) => k.startsWith(own) && !k.endsWith('.own') && (ids == null || ids.contains(k.split('.').last)));
    if (ids != null) p.removeWhere((k, _) => k.startsWith('$tool.') && !k.contains('.@') && ids.contains(k.split('.').last) && !isPersonal(tool, k.split('.').last));
    return;
  }
  p.removeWhere((k, _) => k.startsWith('$tool.') && (ids == null || ids.contains(k.split('.').last)));
}

/// Bỏ các bộ riêng: khi đem chỉnh sửa sang ảnh khác thì không biết ai là ai.
ParamMap withoutPeople(ParamMap p) => Map.of(p)..removeWhere((k, _) => k.contains('.@'));

/// Các mặt trong ảnh theo thứ tự từ trái sang phải (số thứ tự trong [faces]).
List<int> peopleIn(List<FaceInfo> faces) => [for (var i = 0; i < faces.length; i++) i]..sort((a, b) => faces[a].u(1).compareTo(faces[b].u(1)));

/// Người chính: mặt lớn nhất.
int? leadFace(List<FaceInfo> faces, [Iterable<int>? among]) {
  int? best;
  for (final i in among ?? Iterable<int>.generate(faces.length)) {
    if (best == null || (faces[i].u(454) - faces[i].u(234)).abs() > (faces[best].u(454) - faces[best].u(234)).abs()) best = i;
  }
  return best;
}

/// Một mục có đang bật cho ai đó không.
bool anyParam(ParamMap p, String tool, bool Function(String id, double v) on) => p.entries.any((e) {
      if (!e.key.startsWith('$tool.')) return false;
      return on(e.key.split('.').last, e.value);
    });
