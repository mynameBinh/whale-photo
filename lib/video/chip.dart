import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'ffmpeg.dart';

/// Hệ máy đang chạy, để chọn cách dùng chip video (bài thử thay được).
enum ChipKind { apple, android, windows, none }

/// Giải mã và mã hóa bằng chip video của máy: mát hơn và nhanh hơn CPU nhiều lần.
/// Máy nào không làm được, hoặc làm ra hình sai, thì tự về CPU và nhớ luôn cho lần sau.
abstract final class Chip {
  static ChipKind kind = Platform.environment.containsKey('FLUTTER_TEST')
      ? ChipKind.none
      : Platform.isIOS
          ? ChipKind.apple
          : Platform.isAndroid
              ? ChipKind.android
              : Platform.isWindows
                  ? ChipKind.windows
                  : ChipKind.none;

  static final _codecs = <String, MediaInfo>{};
  static final _bad = <String>{}, _good = <String>{};
  static final _encoders = <(int, int), Future<String?>>{};

  static void reset() {
    _codecs.clear();
    _bad.clear();
    _good.clear();
    _encoders.clear();
  }

  /// Ghi lại clip [path] mã hóa kiểu gì, để chọn đúng bộ giải mã.
  static void know(String path, MediaInfo info) => _codecs[path] = info;
  static MediaInfo? infoOf(String path) => _codecs[path];

  static List<String> _decoder(MediaInfo? i) => switch (kind) {
        ChipKind.apple => const ['-hwaccel', 'videotoolbox'],
        ChipKind.windows => const ['-hwaccel', 'd3d11va'],
        ChipKind.android when i != null && !i.deep && const {'h264', 'hevc'}.contains(i.codec) => ['-c:v', '${i.codec}_mediacodec'],
        _ => const [],
      };

  /// Chạy một lệnh đọc clip [path]. [args] nhận các tham số phải đặt trước `-i`.
  static Future<(bool, String)> read(String path, List<String> Function(List<String> how) args) async {
    final info = _codecs[path], how = _decoder(info), key = '${info?.codec}${info?.deep}';
    if (how.isEmpty || _bad.contains(key)) return runFFmpeg(args(const []));
    // Android có quá nhiều loại chip: lần đầu gặp mỗi kiểu mã hóa thì so một khung với CPU đã.
    if (kind == ChipKind.android && !_good.contains(key)) {
      if (!await sameLook(path, how)) {
        _bad.add(key);
        return runFFmpeg(args(const []));
      }
      _good.add(key);
    }
    final r = await runFFmpeg(args(how));
    if (r.$1) return r;
    final slow = await runFFmpeg(args(const []));
    if (slow.$1) _bad.add(key); // tại chip, không phải tại tệp
    return slow;
  }

  static Future<Uint8List?> _peek(String path, List<String> how) async {
    final f = File('${(await videoTempDir()).path}/whale_peek_${DateTime.now().microsecondsSinceEpoch}.raw');
    try {
      final (ok, _) = await runFFmpeg(['-y', ...how, '-i', path, '-an', '-frames:v', '1', '-vf', 'scale=32:32', '-pix_fmt', 'rgb24', '-f', 'rawvideo', f.path]);
      return ok && f.existsSync() && f.lengthSync() == 3072 ? await f.readAsBytes() : null;
    } finally {
      if (f.existsSync()) f.delete().ignore();
    }
  }

  /// Khung đầu của [path] đọc theo cách [how] có giống khi đọc bằng CPU không.
  static Future<bool> sameLook(String path, List<String> how) async {
    final a = await _peek(path, how), b = a == null ? null : await _peek(path, const []);
    return a != null && b != null && _close(a, b);
  }

  static bool _close(Uint8List a, Uint8List b) {
    var sum = 0;
    for (var i = 0; i < a.length; i++) {
      sum += (a[i] - b[i]).abs();
    }
    return sum / a.length < 9;
  }

  /// Bộ mã hóa H.264 bằng chip dùng được cho cỡ [w]×[h]. Null thì dùng x264.
  /// Mỗi cỡ được thử một lần: nén một khung màu rồi đọc lại xem có đúng hình không.
  static Future<String?> encoder(int w, int h) => _encoders[(w, h)] ??= () async {
        for (final name in switch (kind) {
          ChipKind.apple => const ['h264_videotoolbox'],
          ChipKind.android => const ['h264_mediacodec'],
          ChipKind.windows => const ['h264_nvenc', 'h264_qsv', 'h264_amf', 'h264_mf'],
          ChipKind.none => const <String>[],
        }) {
          if (await _tryOut(name, w, h).catchError((_) => false)) return name;
        }
        return null;
      }();

  static List<String> encode(String name, int bits) => [
        '-c:v', name, if (name == 'h264_videotoolbox') ...['-allow_sw', '1'], if (name == 'h264_mf') ...['-hw_encoding', '1'], //
        '-b:v', '$bits', '-maxrate', '${bits * 3 ~/ 2}', '-bufsize', '${bits * 2}', '-pix_fmt', 'nv12', '-g', '$videoRate',
      ];
  static const videoRate = 30;

  static Future<bool> _tryOut(String name, int w, int h) async {
    final base = '${(await videoTempDir()).path}/whale_chip_${DateTime.now().microsecondsSinceEpoch}';
    final raw = File('$base.raw'), out = File('$base.mp4');
    try {
      final px = Uint8List(w * h * 4);
      for (var y = 0, o = 0; y < h; y++) {
        for (var x = 0; x < w; x++, o += 4) {
          px[o] = x * 255 ~/ w;
          px[o + 1] = y * 255 ~/ h;
          px[o + 2] = (x * 4 ~/ w + y * 4 ~/ h).isEven ? 200 : 60;
          px[o + 3] = 255;
        }
      }
      await raw.writeAsBytes(px);
      final src = ['-f', 'rawvideo', '-pixel_format', 'rgba', '-video_size', '${w}x$h', '-framerate', '30'];
      final (ok, _) = await runFFmpeg(['-y', ...src, '-stream_loop', '9', '-i', raw.path, ...encode(name, 8000000), out.path]);
      if (!ok || !out.existsSync()) return false;
      final want = await _peek(raw.path, src), got = await _peek(out.path, const []);
      return want != null && got != null && _close(want, got);
    } finally {
      for (final f in [raw, out]) {
        if (f.existsSync()) f.delete().ignore();
      }
    }
  }
}

/// Đường đưa khung hình thô thẳng vào FFmpeg, không ghi qua bộ nhớ máy.
/// iPhone và Windows dùng cổng nội bộ trong máy; Android dùng ống dẫn, vì mở cổng thì app phải xin quyền Internet.
abstract class Feed {
  String get url;

  /// Chờ FFmpeg nối vào. False khi [job] kết thúc trước đó.
  Future<bool> ready(Future<void> job);
  Future<void> add(Uint8List px);
  Future<void> close();

  static Future<Feed?> open() async {
    if (!Platform.isAndroid) {
      try {
        return _PortFeed(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
      } catch (_) {
        return null;
      }
    }
    final pipe = await openPipe();
    return pipe == null ? null : _PipeFeed(pipe);
  }
}

class _PortFeed implements Feed {
  _PortFeed(this._server);
  final ServerSocket _server;
  Socket? _to;

  @override
  String get url => 'tcp://127.0.0.1:${_server.port}';

  @override
  Future<bool> ready(Future<void> job) async {
    _to = await Future.any<Socket?>([_server.first, job.then((_) => null)]).catchError((_) => null);
    _to?.listen((_) {}, onError: (_) {});
    _to?.done.ignore();
    return _to != null;
  }

  @override
  Future<void> add(Uint8List px) {
    _to!.add(px);
    return _to!.flush();
  }

  @override
  Future<void> close() async {
    final to = _to;
    _to = null;
    try {
      await to?.close();
    } catch (_) {}
    await _server.close();
  }
}

class _PipeFeed implements Feed {
  _PipeFeed(this.url);
  @override
  final String url;
  RandomAccessFile? _to;

  @override
  Future<bool> ready(Future<void> job) async {
    final opening = File(url).open(mode: FileMode.writeOnly);
    _to = await Future.any<RandomAccessFile?>([opening, job.then((_) => null)]);
    if (_to == null) {
      // FFmpeg tắt trước khi đọc: tự mở đầu kia để lệnh mở ở trên không treo mãi.
      opening.then((f) => f.close()).ignore();
      File(url).open().then((f) => f.close()).ignore();
    }
    return _to != null;
  }

  @override
  Future<void> add(Uint8List px) => _to!.writeFrom(px);

  @override
  Future<void> close() async {
    final to = _to;
    _to = null;
    try {
      await to?.close();
    } catch (_) {}
    closePipe(url).ignore();
  }
}
