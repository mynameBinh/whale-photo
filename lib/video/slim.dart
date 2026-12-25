import 'dart:async';
import 'dart:io';

import 'chip.dart';
import 'ffmpeg.dart';

/// Lệnh nén clip bằng chip video. Null = máy này không làm (nén bằng CPU thì nóng máy hơn là được lợi).
FutureOr<List<String>?> Function(MediaInfo i)? slimCodec = Platform.isIOS
    ? (i) => ['-c:v', 'hevc_videotoolbox', '-allow_sw', '0', '-b:v', '10M', '-tag:v', 'hvc1', if (i.deep) ...['-profile:v', 'main10', '-pix_fmt', 'p010le'] else ...['-pix_fmt', 'nv12']]
    : Platform.isAndroid
        // Clip HDR trên Android để yên: chip mỗi máy xử lý màu 10 bit một kiểu.
        ? (i) async => i.deep || i.width <= 0 || await Chip.encoder(i.width > i.height ? 1920 : 1080, i.width > i.height ? 1080 : 1920) == null ? null : Chip.encode('h264_mediacodec', 10000000)
        : null;

/// Clip nặng hơn mức này (byte mỗi giây, khoảng 16 Mbps) mới đáng thu gọn: 4K, 60 hình/giây.
const slimAbove = 2000000;

/// Bản gọn của clip [path]: cạnh ngắn 1080, 30 hình/giây, đúng thứ video xuất ra dùng tới, nên hình xuất không kém đi.
/// Trả về tệp mới cạnh tệp cũ, hoặc null khi không đáng hay không chắc bản mới trọn vẹn. Không đụng tệp cũ.
Future<String?> slimClip(String path, MediaInfo info) async {
  final how = slimCodec;
  if (how == null || info.seconds <= 0) return null;
  final was = await File(path).length();
  if (was / info.seconds < slimAbove || was < 20 << 20) return null;
  final codec = await how(info);
  if (codec == null) return null;
  final cut = path.lastIndexOf('.');
  final out = '${cut > path.lastIndexOf('/') ? path.substring(0, cut) : path}_gon.mp4';
  var keep = false;
  // Clip HDR phải giữ phần ghi chuẩn màu, mất nó là màu bị nhạt.
  final hdr = info.hdr, tag = hdr == null ? '' : ',setparams=color_primaries=bt2020:color_trc=${hdr.tag}:colorspace=bt2020nc';
  try {
    final (ok, _) = await Chip.read(path, (fast) => [
      '-y', ...fast, '-i', path, '-map', '0:v:0', '-map', '0:a:0?', '-map_metadata', '0', //
      '-vf', "fps=30,scale='if(gt(iw,ih),-2,min(iw,1080))':'if(gt(iw,ih),min(ih,1080),-2)'$tag", ...codec, //
      '-g', '30', '-c:a', 'aac', '-b:a', '160k', '-movflags', '+faststart', out,
    ]);
    if (!ok) return null;
    final now = await probeMedia(out);
    keep = now != null && now.hasVideo && now.hasAudio == info.hasAudio && now.hdr == hdr && (now.seconds - info.seconds).abs() < .2 && await File(out).length() < was * .75;
    return keep ? out : null;
  } finally {
    if (!keep) File(out).delete().ignore();
  }
}
