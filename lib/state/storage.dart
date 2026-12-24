import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../engine/ai/models.dart';
import '../video/ffmpeg.dart';
import '../video/project_store.dart';

/// Dung lượng app chiếm trong máy (byte).
class StorageUse {
  const StorageUse(this.videos, this.photos, this.temp);
  final int videos, photos, temp;
  int get total => videos + photos + temp;
}

/// Giữ app không phình ra theo năm tháng: tệp tạm được dọn mỗi lần mở app, dự án chỉ giữ những gì còn dùng.
abstract final class AppStorage {
  static final _started = DateTime.now();

  /// Thư mục tạm trên điện thoại là của riêng app nên dọn được hết; trên máy tính dùng chung, chỉ đụng tệp của mình.
  /// iPhone có hai chỗ tạm: Caches, và tmp là nơi camera cùng bộ chọn ảnh để lại bản chép.
  static Future<List<FileSystemEntity>> _temp() async {
    final d = await videoTempDir();
    return [
      for (final at in {d.path, if (Platform.isIOS) Directory.systemTemp.path})
        if (Directory(at).existsSync())
          for (final e in Directory(at).listSync(followLinks: false))
            if (Platform.isIOS || Platform.isAndroid || e.path.split(RegExp(r'[/\\]')).last.startsWith('whale_')) e,
    ];
  }

  /// Chạy lúc mở app: xóa tệp tạm sót từ các lần trước và bản chép không dự án nào dùng nữa.
  static Future<void> tidy() async {
    // Trên máy tính có thể đang mở hai cửa sổ: chừa tệp mới trong ngày.
    final before = Platform.isWindows ? _started.subtract(const Duration(days: 1)) : _started;
    try {
      final models = Platform.isAndroid ? File('${(await videoTempDir()).path}/models_${AiModels.edition}') : null;
      final fresh = models?.existsSync() ?? false;
      for (final e in await _temp()) {
        // Android phải chép mô hình ra ngoài mới đọc được: giữ lại, đừng để lần mở app nào cũng chép lại 100 MB.
        if (fresh && (e.path.endsWith('.onnx') || e.path == models!.path)) continue;
        await _drop(e, before);
      }
      if (models != null && !fresh) await models.create();
      await VideoProjects.tidy();
    } catch (_) {}
  }

  /// Nút Dọn trong Cài đặt.
  static Future<void> clean() async {
    for (final e in await _temp()) {
      await _drop(e, Platform.isWindows ? DateTime.now().subtract(const Duration(hours: 1)) : null);
    }
    await VideoProjects.tidy();
  }

  static Future<void> _drop(FileSystemEntity e, DateTime? before) async {
    try {
      if (before != null && !(await e.stat()).modified.isBefore(before)) return;
      await e.delete(recursive: true);
    } catch (_) {
      // Tệp còn đang mở: lần sau dọn tiếp.
    }
  }

  static Future<StorageUse> measure() async {
    final root = Directory('${(await getApplicationDocumentsDirectory()).path}${Platform.pathSeparator}SERENE');
    final all = root.existsSync() ? await VideoProjects.sizeOf(root) : 0;
    final films = Directory('${root.path}${Platform.pathSeparator}video_projects');
    final videos = films.existsSync() ? await VideoProjects.sizeOf(films) : 0;
    var temp = 0;
    for (final e in await _temp()) {
      try {
        temp += e is Directory ? await VideoProjects.sizeOf(e) : await (e as File).length();
      } catch (_) {}
    }
    return StorageUse(videos, all - videos, temp);
  }
}

/// 12,3 MB · 1,2 GB
String fmtBytes(int b) {
  if (b < 1 << 20) return '${(b / 1024).ceil()} KB';
  if (b < 1 << 30) return '${(b / (1 << 20)).toStringAsFixed(b < 100 << 20 ? 1 : 0).replaceAll('.', ',')} MB';
  return '${(b / (1 << 30)).toStringAsFixed(1).replaceAll('.', ',')} GB';
}
