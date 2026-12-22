import 'dart:typed_data';

/// Lấy ảnh JPEG lớn nhất nhúng sẵn trong tệp RAW (máy ảnh luôn kèm một bản để xem trên màn hình).
/// Trả về null nếu không có bản nào đủ lớn. Đã gắn chiều xoay của tệp RAW vào JPEG.
Uint8List? embeddedJpeg(Uint8List raw, {int minSide = 640}) {
  var best = -1, bestArea = 0;
  for (var i = 0; i + 4 < raw.length; i++) {
    if (raw[i] != 0xFF || raw[i + 1] != 0xD8 || raw[i + 2] != 0xFF) continue;
    final s = _jpegSize(raw, i);
    if (s == null) continue;
    final (w, h) = s;
    if ((w > h ? w : h) >= minSide && w * h > bestArea) {
      best = i;
      bestArea = w * h;
    }
  }
  if (best < 0) return null;
  final jpg = Uint8List.sublistView(raw, best);
  final o = _tiffOrientation(raw);
  return o > 1 && !_hasExif(jpg) ? _withOrientation(jpg, o) : Uint8List.fromList(jpg);
}

/// Cỡ ảnh đọc từ đầu JPEG tại [at]; null nếu không phải JPEG thường (vd. JPEG không mất dữ liệu chứa ảnh thô).
(int, int)? _jpegSize(Uint8List d, int at) {
  var p = at + 2;
  while (p + 9 < d.length) {
    if (d[p] != 0xFF) return null;
    final m = d[p + 1];
    if (m == 0xFF) {
      p++;
      continue;
    }
    if (m == 0xC0 || m == 0xC1 || m == 0xC2) {
      return ((d[p + 7] << 8) | d[p + 8], (d[p + 5] << 8) | d[p + 6]);
    }
    if (m == 0xC3 || m == 0xDA || m == 0xD9 || m == 0xD8 || m < 0xC0) return null;
    final len = (d[p + 2] << 8) | d[p + 3];
    if (len < 2) return null;
    p += 2 + len;
  }
  return null;
}

bool _hasExif(Uint8List j) {
  var p = 2;
  while (p + 10 < j.length && j[p] == 0xFF && j[p + 1] >= 0xE0 && j[p + 1] <= 0xEF) {
    if (j[p + 1] == 0xE1 && j[p + 4] == 0x45 && j[p + 5] == 0x78 && j[p + 6] == 0x69 && j[p + 7] == 0x66) return true;
    p += 2 + ((j[p + 2] << 8) | j[p + 3]);
  }
  return false;
}

/// Chiều xoay (thẻ 0x0112) trong thư mục đầu của tệp kiểu TIFF (CR2, NEF, ARW, DNG, PEF…).
int _tiffOrientation(Uint8List d) {
  if (d.length < 16) return 1;
  final little = d[0] == 0x49 && d[1] == 0x49;
  if (!little && !(d[0] == 0x4D && d[1] == 0x4D)) return 1;
  final e = little ? Endian.little : Endian.big;
  final b = ByteData.sublistView(d);
  final ifd = b.getUint32(4, e);
  if (ifd + 2 > d.length) return 1;
  final n = b.getUint16(ifd, e);
  for (var i = 0; i < n; i++) {
    final at = ifd + 2 + i * 12;
    if (at + 12 > d.length) return 1;
    if (b.getUint16(at, e) == 0x0112) {
      final v = b.getUint16(at + 8, e);
      return v >= 1 && v <= 8 ? v : 1;
    }
  }
  return 1;
}

Uint8List _withOrientation(Uint8List jpg, int o) {
  final app1 = [
    0xFF, 0xE1, 0x00, 0x22, 0x45, 0x78, 0x69, 0x66, 0, 0, // "Exif"
    0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8, // TIFF, big endian
    0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, o, 0, 0, 0, 0, 0, 0, //
  ];
  final out = Uint8List(jpg.length + app1.length)
    ..setRange(0, 2, jpg)
    ..setRange(2, 2 + app1.length, app1);
  return out..setRange(2 + app1.length, out.length, jpg, 2);
}
