import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'capture.dart' show lastFrame;
import 'ffmpeg.dart';
import 'media.dart' show minShotSeconds;
import 'project_store.dart';
import 'scenes.dart';
import 'templates.dart';

/// Một đoạn quay đã nằm trong daily: dự án [id], cảnh thứ [index].
class SavedTake {
  SavedTake(this.id, this.path, this.index, this.seconds, this.turns);
  final String id, path;
  final int index, turns;
  final double seconds;

  /// Khung cuối, để làm ảnh nhỏ và phủ mờ canh cảnh sau.
  ui.Image? last;
}

/// Camera luôn thu theo chiều cầm đứng; cầm ngang thì ghi chiều xoay vào tệp như camera của máy. Không mã hóa lại.
Future<String> turnClip(String path, int turns) async {
  if (turns % 4 == 0) return path;
  final out = '${path.substring(0, path.lastIndexOf('.'))}_x.mp4';
  final deg = const [0, 90, 180, -90][turns % 4];
  final (ok, _) = await runFFmpeg(['-y', '-display_rotation:v:0', '$deg', '-i', path, '-map', '0', '-c', 'copy', out]);
  if (!ok) {
    File(out).delete().ignore();
    return path;
  }
  try {
    await File(path).delete();
  } catch (_) {}
  return out;
}

/// Daily của ngày [at] đã có đoạn quay đúng lúc đó chưa.
Future<bool> hasTake(DateTime at) async => (await VideoProjects.shotsOf(at)).any((ms) => (ms - at.millisecondsSinceEpoch).abs() < 1000);

/// Đưa một đoạn quay vào daily của ngày hôm đó, đúng thứ tự giờ quay; chưa có daily thì tạo. Ghi thẳng vào kho, không cần mở màn chỉnh.
/// [unlessOpen]: daily đó đang mở trong màn chỉnh thì thôi, trả về null.
Future<SavedTake?> saveTake(String clip, DateTime at, {double seconds = 0, int turns = 0, bool unlessOpen = false}) => VideoProjects.alone(() => _saveTake(clip, at, seconds, turns, unlessOpen));

Future<SavedTake?> _saveTake(String clip, DateTime at, double seconds, int turns, bool unlessOpen) async {
  if (unlessOpen) {
    final id = await VideoProjects.dailyOf(at);
    if (id != null && VideoProjects.isOpen(id)) return null;
  }
  final path = await turnClip(clip, turns);
  final total = (await probeMedia(path))?.seconds ?? seconds;
  final old = await VideoProjects.dailyOf(at), id = old ?? VideoProjects.newId();
  VideoProjects.opened(id);
  try {
    final kept = await VideoProjects.keep(id, path, own: true);
    final last = await lastFrame(kept);
    final lying = last == null ? turns.isOdd : last.width > last.height;
    final day = DateTime(at.year, at.month, at.day);
    final m = old != null
        ? await VideoProjects.read(old)
        : <String, dynamic>{
            'version': 2,
            'name': 'Daily ${dmy(day)}',
            'named': false,
            'daily': dayKey(day),
            'template': 'cut',
            'date': day.millisecondsSinceEpoch,
            'aspect': (lying ? VideoAspect.wide : VideoAspect.story).name,
            'items': <dynamic>[],
          };
    final items = m['items'] as List, length = math.max(minShotSeconds, total);
    final wide = (VideoAspect.values.asNameMap()[m['aspect']] ?? VideoAspect.story).ratio > 1;
    // Chữ đặt theo giây của video: đã có chữ thì chỉ nối vào cuối để chữ không lệch cảnh.
    var index = items.length;
    if ((m['notes'] as List? ?? const []).isEmpty) {
      while (index > 0 && ((items[index - 1] as Map)['shotAt'] as int? ?? 0) > at.millisecondsSinceEpoch) {
        index--;
      }
    }
    items.insert(index, <String, dynamic>{
      'path': VideoProjects.relative(await VideoProjects.folder(id), kept),
      'length': length,
      // Đoạn quay ngang trong daily dọc (hoặc ngược lại): giữ trọn hình, nền mờ hai bên.
      'layout': (lying == wide ? SceneLayout.full : SceneLayout.blur).name,
      'shotAt': at.millisecondsSinceEpoch,
    });
    m['edited'] = DateTime.now().millisecondsSinceEpoch;
    m['seconds'] = ((m['seconds'] as num?)?.toDouble() ?? 0) + length;
    await VideoProjects.write(id, m, cover: old == null && last != null ? _cover(last) : null);
    return SavedTake(id, kept, index, length, turns)..last = last;
  } finally {
    VideoProjects.closed(id);
  }
}

/// Bỏ một đoạn vừa quay khỏi daily. Daily không còn gì thì xóa luôn.
Future<void> dropTake(SavedTake t) => VideoProjects.alone(() async {
  final m = await VideoProjects.read(t.id), items = m['items'] as List;
  final name = VideoProjects.relative(await VideoProjects.folder(t.id), t.path);
  items.removeWhere((x) => (x as Map)['path'] == name);
  if (items.isEmpty && m['music'] == null && (m['notes'] as List? ?? const []).isEmpty) {
    await VideoProjects.delete(t.id);
    return;
  }
  m['seconds'] = math.max(0.0, ((m['seconds'] as num?)?.toDouble() ?? 0) - t.seconds);
  await VideoProjects.write(t.id, m);
  File(t.path).delete().ignore();
});

Future<Uint8List?> _cover(ui.Image im) async {
  final k = 320 / math.min(im.width, im.height), w = (im.width * k).round(), h = (im.height * k).round();
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawImageRect(im, ui.Rect.fromLTWH(0, 0, im.width * 1.0, im.height * 1.0), ui.Rect.fromLTWH(0, 0, w * 1.0, h * 1.0), ui.Paint()..filterQuality = ui.FilterQuality.medium);
  final pic = rec.endRecording(), small = await pic.toImage(w, h);
  pic.dispose();
  final png = await small.toByteData(format: ui.ImageByteFormat.png);
  small.dispose();
  return png?.buffer.asUint8List();
}
