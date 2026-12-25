import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../engine/pipeline.dart';

/// Một dự án video đang làm, như hiện ở trang Video.
class VideoProjectInfo {
  const VideoProjectInfo(this.id, this.name, this.edited, this.seconds, this.count, this.cover, this.bytes, {this.daily, this.named = true});
  final String id, name;
  final DateTime edited;
  final double seconds;
  final int count;
  final Uint8List? cover;

  /// Dung lượng dự án chiếm trong app.
  final int bytes;

  /// Ngày của daily; null là dự án thường.
  final DateTime? daily;

  /// Người dùng đã tự đặt tên.
  final bool named;
}

/// Một đoạn vừa quay trong app: tệp, lúc bấm quay và độ dài.
typedef Recorded = ({String path, DateTime at, double seconds});

/// Ngày viết kiểu 05/12/2026.
String dmy(DateTime d) => '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

String dayKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Kho dự án video: mỗi dự án một thư mục gồm project.json, cover.png, nhạc và (trên điện thoại) bản chép ảnh, clip.
abstract final class VideoProjects {
  static Future<void> _tail = Future.value();

  /// Bài thử dùng đồng hồ giả có thể bỏ dở một lần ghi: bắt đầu lại hàng đợi.
  @visibleForTesting
  static void reset() => _tail = _queue = Future.value();

  /// Việc ghi chạy lần lượt, để đọc danh sách ngay sau khi đóng dự án vẫn thấy bản mới nhất.
  static Future<T> _run<T>(Future<T> Function() f) {
    final next = _tail.then((_) => f());
    _tail = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// Việc gồm nhiều lần đọc ghi (thêm, bỏ cảnh của daily) chạy lần lượt: hai đoạn tới cùng lúc không đè lên nhau.
  static Future<void> _queue = Future.value();
  static Future<T> alone<T>(Future<T> Function() f) {
    final next = _queue.then((_) => f());
    _queue = next.then((_) {}, onError: (_) {});
    return next;
  }

  static Future<Directory> _root() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}${Platform.pathSeparator}SERENE${Platform.pathSeparator}video_projects');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  static String newId() => DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  static Future<Directory> folder(String id) async {
    final d = Directory('${(await _root()).path}${Platform.pathSeparator}$id');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  static Future<List<VideoProjectInfo>> list() => _run(() async {
        final out = <VideoProjectInfo>[];
        for (final d in (await _root()).listSync().whereType<Directory>()) {
          try {
            final m = jsonDecode(await File('${d.path}/project.json').readAsString()) as Map<String, dynamic>;
            final cover = File('${d.path}/cover.png');
            out.add(VideoProjectInfo(
              d.path.split(RegExp(r'[/\\]')).last,
              m['name'] as String? ?? 'Video',
              DateTime.fromMillisecondsSinceEpoch(m['edited'] as int? ?? 0),
              (m['seconds'] as num?)?.toDouble() ?? 0,
              (m['items'] as List?)?.length ?? 0,
              cover.existsSync() ? await cover.readAsBytes() : null,
              await sizeOf(d),
              daily: DateTime.tryParse(m['daily'] as String? ?? ''),
              named: m['named'] as bool? ?? false,
            ));
          } catch (_) {
            // Thư mục dở dang hoặc hỏng: bỏ qua, không chặn các dự án khác.
          }
        }
        return out..sort((a, b) => b.edited.compareTo(a.edited));
      });

  /// Daily của ngày [day] còn chỗ cho [more] đoạn nữa. Null khi ngày đó chưa có.
  static Future<String?> dailyOf(DateTime day, {int more = 1, int most = 60}) => _run(() async {
        String? best;
        var newest = -1;
        for (final d in (await _root()).listSync().whereType<Directory>()) {
          try {
            final m = jsonDecode(await File('${d.path}/project.json').readAsString()) as Map<String, dynamic>;
            final at = m['edited'] as int? ?? 0;
            if (m['daily'] != dayKey(day) || (m['items'] as List).length + more > most || at <= newest) continue;
            newest = at;
            best = d.path.split(RegExp(r'[/\\]')).last;
          } catch (_) {}
        }
        return best;
      });

  /// Lúc quay của mọi cảnh trong các daily của ngày [day].
  static Future<List<int>> shotsOf(DateTime day) => _run(() async {
        final out = <int>[];
        for (final d in (await _root()).listSync().whereType<Directory>()) {
          try {
            final m = jsonDecode(await File('${d.path}/project.json').readAsString()) as Map<String, dynamic>;
            if (m['daily'] != dayKey(day)) continue;
            out.addAll([for (final x in m['items'] as List) if ((x as Map)['shotAt'] case final int ms) ms]);
          } catch (_) {}
        }
        return out;
      });

  static Future<Map<String, dynamic>> read(String id) =>
      _run(() async => jsonDecode(await File('${(await folder(id)).path}/project.json').readAsString()) as Map<String, dynamic>);

  /// [lut]: LUT riêng của dự án và tên tệp cất nó, chỉ ghi lần đầu.
  static Future<void> write(String id, Map<String, dynamic> json, {Future<Uint8List?>? cover, (String, CubeLut)? lut}) => _run(() async {
        final dir = await folder(id);
        if (lut case (final file, final own) when !File('${dir.path}/$file').existsSync()) await _safely('${dir.path}/$file', own.fade(1).pack());
        await _safely('${dir.path}/project.json', utf8.encode(jsonEncode(json)));
        final png = await cover;
        if (png != null) await _safely('${dir.path}/cover.png', png);
      });

  /// Ghi ra tệp tạm rồi đổi tên: app bị tắt giữa chừng không làm hỏng bản đang có.
  static Future<void> _safely(String path, List<int> bytes) async {
    final tmp = File('$path.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(path);
  }

  static Future<void> rename(String id, String name) async {
    final m = await read(id);
    await write(id, {...m, 'name': name, 'named': true});
  }

  static Future<void> delete(String id) => _run(() async => (await folder(id)).delete(recursive: true));

  /// Điện thoại chỉ đưa bản chép tạm của ảnh, clip: giữ lại trong thư mục dự án. Máy tính dùng thẳng tệp gốc.
  /// Clip vừa quay ([own]) là của app nên luôn chuyển hẳn vào dự án.
  static Future<String> keep(String id, String path, {bool own = false}) async {
    if (!own && !(Platform.isIOS || Platform.isAndroid)) return path;
    final dir = Directory('${(await folder(id)).path}/media')..createSync();
    final name = path.split(RegExp(r'[/\\]')).last;
    final to = '${dir.path}/${newId()}_$name';
    final tmp = (await getTemporaryDirectory()).path;
    if (own || path.startsWith(tmp) || path.contains('/tmp/') || path.toLowerCase().contains('/cache')) {
      try {
        return (await File(path).rename(to)).path;
      } catch (_) {}
    }
    return (await File(path).copy(to)).path;
  }

  /// iOS đổi đường dẫn app sau mỗi lần cài: lưu đường dẫn tương đối với thư mục dự án.
  static String relative(Directory dir, String path) {
    final p = path.replaceAll('\\', '/'), d = '${dir.path.replaceAll('\\', '/')}/';
    return p.startsWith(d) ? p.substring(d.length) : path;
  }

  static String absolute(Directory dir, String path) => path.startsWith('/') || path.contains(':') ? path : '${dir.path}/$path';

  /// Bỏ các bản chép ảnh, clip, nhạc không còn cảnh nào dùng.
  static void clean(Directory dir, Set<String> used, {String? music, String? lut, Set<String> tracks = const {}}) {
    final media = Directory('${dir.path}/media');
    if (media.existsSync()) {
      for (final f in media.listSync().whereType<File>()) {
        if (!used.contains(relative(dir, f.path))) f.deleteSync();
      }
    }
    final song = music == null ? null : relative(dir, music);
    for (final f in dir.listSync().whereType<File>()) {
      final n = relative(dir, f.path);
      if (n.startsWith('music_') && n != song || n.startsWith('lut_') && n != lut || n.startsWith('mat_') && !tracks.contains(n)) f.deleteSync();
    }
  }

  static Future<int> sizeOf(Directory d) async {
    var n = 0;
    await for (final f in d.list(recursive: true, followLinks: false)) {
      if (f is File) n += await f.length();
    }
    return n;
  }

  /// Dọn trong kho: thư mục dở dang (chưa kịp lưu) và bản chép không dự án nào còn dùng.
  static Future<void> tidy() => _run(() async {
        for (final d in (await _root()).listSync().whereType<Directory>()) {
          final id = d.path.split(RegExp(r'[/\\]')).last;
          if (_open.contains(id)) continue;
          try {
            final f = File('${d.path}/project.json');
            if (!f.existsSync()) {
              await d.delete(recursive: true);
              continue;
            }
            final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
            final song = (m['music'] as Map?)?['path'] as String?;
            clean(d, {for (final x in m['items'] as List) (x as Map)['path'] as String}, music: song == null ? null : absolute(d, song), lut: (m['lut'] as Map?)?['file'] as String?, tracks: {...?(m['tracks'] as Map?)?.values.cast<String>()});
          } catch (_) {}
        }
      });

  /// Các dự án đang mở: không được dọn.
  static final _open = <String>{};
  static bool isOpen(String id) => _open.contains(id);
  static void opened(String id) => _open.add(id);
  static void closed(String id) => _open.remove(id);
}
