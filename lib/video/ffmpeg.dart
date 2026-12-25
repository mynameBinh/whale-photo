import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/return_code.dart';
import 'package:path_provider/path_provider.dart';

import 'tone.dart' show Hdr;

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
  const MediaInfo(this.seconds, {required this.hasVideo, required this.hasAudio, this.width = 0, this.height = 0, this.codec = '', this.deep = false, this.transfer = '', this.space = ''});
  final double seconds;

  /// Cỡ hình như ghi trong tệp (chưa tính xoay), 0 khi không rõ.
  final int width, height;

  /// Kiểu mã hóa hình: h264, hevc...
  final String codec;

  /// Màu trên 8 bit (clip HDR).
  final bool deep;

  /// Đường cong sáng và cách trộn màu ghi trong tệp, '' khi không ghi.
  final String transfer, space;

  /// Clip HDR kiểu gì, null khi là clip thường. iPhone luôn quay HDR kiểu HLG, kể cả khi tệp mất phần ghi chuẩn màu.
  Hdr? get hdr => transfer == Hdr.pq.tag
      ? Hdr.pq
      : transfer == Hdr.hlg.tag || transfer.isEmpty && deep && codec == 'hevc'
          ? Hdr.hlg
          : null;

  /// Cùng hình này sau khi nén lại bằng [codec].
  MediaInfo recoded(String codec) => MediaInfo(seconds, hasVideo: hasVideo, hasAudio: hasAudio, width: width, height: height, codec: codec, deep: deep, transfer: transfer, space: space);
  final bool hasVideo, hasAudio;
}

/// FFprobe ghi "unknown" khi tệp không nói gì về màu.
String colour(String? v) => v == null || v == 'unknown' || v == 'unspecified' ? '' : v;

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
      hasVideo: kinds.contains('video'), hasAudio: kinds.contains('audio'), width: v?.getWidth() ?? 0, height: v?.getHeight() ?? 0, codec: v?.getCodec() ?? '', deep: (v?.getFormat() ?? '').contains('10'), transfer: colour(v?.getStringProperty('color_transfer')), space: colour(v?.getStringProperty('color_space')));
}
