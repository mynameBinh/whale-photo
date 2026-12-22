import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/return_code.dart';
import 'package:path_provider/path_provider.dart';

/// Chạy FFmpeg với danh sách tham số. Trả về (thành công, nhật ký lỗi).
/// Mặc định dùng FFmpegKit trong app; test có thể thay bằng ffmpeg.exe của máy.
typedef FFmpegRunner = Future<(bool, String)> Function(List<String> args);

FFmpegRunner runFFmpeg = _kit;

/// Thư mục tạm (test có thể thay).
Future<Directory> Function() videoTempDir = getTemporaryDirectory;

/// Dừng mọi lệnh FFmpeg đang chạy.
Future<void> Function() cancelFFmpeg = FFmpegKit.cancel;

/// Thông tin cơ bản của một tệp video / âm thanh.
class MediaInfo {
  const MediaInfo(this.seconds, {required this.hasVideo, required this.hasAudio});
  final double seconds;
  final bool hasVideo, hasAudio;
}

/// Đọc thời lượng và các luồng (test có thể thay). Null khi không đọc được.
Future<MediaInfo?> Function(String path) probeMedia = _probe;

Future<(bool, String)> _kit(List<String> args) async {
  final s = await FFmpegKit.executeWithArguments(args);
  final ok = ReturnCode.isSuccess(await s.getReturnCode());
  if (ok) return (true, '');
  final logs = await s.getLogsAsString();
  return (false, logs.length > 600 ? logs.substring(logs.length - 600) : logs);
}

Future<MediaInfo?> _probe(String path) async {
  final info = (await FFprobeKit.getMediaInformation(path)).getMediaInformation();
  if (info == null) return null;
  final kinds = {for (final s in info.getStreams()) s.getType()};
  return MediaInfo(double.tryParse(info.getDuration() ?? '') ?? 0, hasVideo: kinds.contains('video'), hasAudio: kinds.contains('audio'));
}
