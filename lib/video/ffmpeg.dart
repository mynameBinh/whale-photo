import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit_config.dart';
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

/// Ống dẫn dữ liệu thẳng vào FFmpeg (xem Feed trong chip.dart).
Future<String?> openPipe() => FFmpegKitConfig.registerNewFFmpegPipe();
Future<void> closePipe(String path) => FFmpegKitConfig.closeFFmpegPipe(path);

/// Thông tin cơ bản của một tệp video / âm thanh.
class MediaInfo {
  const MediaInfo(this.seconds, {required this.hasVideo, required this.hasAudio, this.width = 0, this.height = 0, this.codec = '', this.deep = false});
  final double seconds;

  /// Cỡ hình như ghi trong tệp (chưa tính xoay), 0 khi không rõ.
  final int width, height;

  /// Kiểu mã hóa hình: h264, hevc...
  final String codec;

  /// Màu trên 8 bit (clip HDR).
  final bool deep;
  final bool hasVideo, hasAudio;
}

/// Đọc thời lượng và các luồng (test có thể thay). Null khi không đọc được.
Future<MediaInfo?> Function(String path) probeMedia = _probe;

bool _calm = false;

Future<(bool, String)> _kit(List<String> args) async {
  if (!_calm) {
    // Nhật ký và số liệu từng khung gửi về giao diện chỉ tốn máy: chỉ giữ dòng lỗi.
    _calm = true;
    FFmpegKitConfig.setSessionHistorySize(4).ignore();
    FFmpegKitConfig.disableStatistics().ignore();
  }
  final s = await FFmpegKit.executeWithArguments(['-hide_banner', '-loglevel', 'error', ...args]);
  final ok = ReturnCode.isSuccess(await s.getReturnCode());
  if (ok) return (true, '');
  final logs = await s.getLogsAsString();
  return (false, logs.length > 600 ? logs.substring(logs.length - 600) : logs);
}

Future<MediaInfo?> _probe(String path) async {
  final info = (await FFprobeKit.getMediaInformation(path)).getMediaInformation();
  if (info == null) return null;
  final kinds = {for (final s in info.getStreams()) s.getType()};
  final v = info.getStreams().where((s) => s.getType() == 'video').firstOrNull;
  return MediaInfo(double.tryParse(info.getDuration() ?? '') ?? 0,
      hasVideo: kinds.contains('video'), hasAudio: kinds.contains('audio'), width: v?.getWidth() ?? 0, height: v?.getHeight() ?? 0, codec: v?.getCodec() ?? '', deep: (v?.getFormat() ?? '').contains('10'));
}
