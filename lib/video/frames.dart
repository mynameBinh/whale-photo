import 'dart:io';
import 'dart:math' as math;

import 'ffmpeg.dart';

const videoFps = 30;

/// Các khung hình của một clip, tách ra JPEG theo từng khúc 2 giây khi cần tới.
/// Nhờ vậy clip dài mấy phút vẫn chọn được đoạn bất kỳ mà không phải tách cả clip.
class FrameStore {
  FrameStore(this.path, this.dir, {required this.short, required this.quality, this.cube, this.maxChunks});
  final String path;
  final Directory dir;

  /// Cạnh ngắn (px) và chất lượng JPEG (2 nét nhất).
  final int short, quality;

  /// Tệp .cube của bộ lọc màu, null = giữ màu gốc.
  final String? cube;

  /// Chỉ giữ chừng này khúc trên đĩa (khi xuất). Null = giữ hết.
  final int? maxChunks;

  static const chunkSeconds = 2;
  static const _per = chunkSeconds * videoFps;
  final _done = <int>[]; // cũ nhất đứng trước
  Future<void> _tail = Future.value();
  bool _closed = false;

  int _chunk(double t) => math.max(0, (t + 1e-6) ~/ chunkSeconds);
  bool has(double t) => _done.contains(_chunk(t));

  /// Tách đủ các khúc phủ đoạn [from]..[to]. [stop] trả về true thì dừng giữa chừng.
  Future<void> ensure(double from, double to, {bool Function()? stop}) {
    final next = _tail.catchError((_) {}).then((_) => _ensure(from, to, stop));
    _tail = next;
    return next;
  }

  Future<void> _ensure(double from, double to, bool Function()? stop) async {
    final last = _chunk(math.max(from, to - .001));
    for (var c = _chunk(from); c <= last;) {
      if (_closed || (stop?.call() ?? false)) return;
      if (_done.remove(c)) {
        _done.add(c);
        c++;
        continue;
      }
      var n = 1;
      while (n < 3 && maxChunks == null && c + n <= last && !_done.contains(c + n)) {
        n++;
      }
      final (ok, _) = await runFFmpeg([
        '-y', '-ss', '${c * chunkSeconds}', '-t', '${n * chunkSeconds}', '-i', path, '-an', //
        '-vf', lookFilter(short, cube), '-frames:v', '${n * _per}', '-q:v', '$quality', '-start_number', '${c * _per}', '${dir.path}/f_%06d.jpg',
      ]);
      if (_closed) return;
      if (!ok && _done.isEmpty && !File(_name(c * _per)).existsSync()) throw const FormatException('Không đọc được clip này.');
      for (var k = 0; k < n; k++) {
        _done.add(c + k);
      }
      c += n;
      final most = maxChunks;
      while (most != null && _done.length > most) {
        final old = _done.removeAt(0);
        for (var i = old * _per; i < (old + 1) * _per; i++) {
          final f = File(_name(i));
          if (f.existsSync()) f.deleteSync();
        }
      }
    }
  }

  static int indexOf(double t) => math.max(0, (t * videoFps + 1e-6).floor());
  String _name(int i) => '${dir.path}/f_${i.toString().padLeft(6, '0')}.jpg';

  /// Tệp khung ứng với chỉ số [i]; cuối clip thiếu vài khung thì lấy khung liền trước.
  String? file(int i) {
    for (var k = i; k >= 0 && k > i - _per; k--) {
      final p = _name(k);
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  /// Xóa thư mục khung hình. Đợi lượt tách đang chạy xong đã: xóa lúc còn ghi dở thì sẽ sót lại.
  void close() {
    if (_closed) return;
    _closed = true;
    _tail.catchError((_) {}).then((_) => _wipe()).ignore();
  }

  Future<void> _wipe() async {
    for (var i = 0; i < 5; i++) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
        return;
      } catch (_) {
        // Có nơi còn đang đọc một khung: chờ chút rồi xóa lại.
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }
  }
}

/// Bộ lọc FFmpeg: 30 hình/giây, thu về cạnh ngắn [short], áp màu.
String lookFilter(int short, String? cube) => [
      'fps=$videoFps',
      'scale=$short:$short:force_original_aspect_ratio=increase:force_divisible_by=2',
      if (cube != null) "lut3d=file='${cube.replaceAll('\\', '/').replaceAll(':', r'\:')}'",
    ].join(',');
