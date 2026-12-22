import 'dart:typed_data';

/// Chép khối EXIF của ảnh gốc [from] sang JPEG [jpg] mới: giữ ngày chụp, máy ảnh, vị trí.
/// Đặt lại chiều xoay về 1 (điểm ảnh đã xoay sẵn), bỏ ảnh nhỏ cũ; [keepPlace] = false thì xóa vị trí GPS.
Uint8List copyExif(Uint8List from, Uint8List jpg, {bool keepPlace = true}) {
  final seg = _exifSegment(from);
  if (seg == null) return jpg;
  final s = Uint8List.fromList(seg);
  try {
    _patch(ByteData.sublistView(s, 10), keepPlace);
  } catch (_) {
    return jpg; // EXIF hỏng thì thôi, không để lỗi ảnh
  }
  return (BytesBuilder(copy: false)
        ..add(Uint8List.sublistView(jpg, 0, 2))
        ..add(s)
        ..add(Uint8List.sublistView(jpg, 2)))
      .toBytes();
}

/// Đoạn APP1 "Exif" (kể cả FF E1 và độ dài).
Uint8List? _exifSegment(Uint8List j) {
  if (j.length < 4 || j[0] != 0xFF || j[1] != 0xD8) return null;
  var p = 2;
  while (p + 18 < j.length && j[p] == 0xFF) {
    final m = j[p + 1];
    if (m == 0xDA || m == 0xD9) return null;
    final len = (j[p + 2] << 8) | j[p + 3];
    if (m == 0xE1 && j[p + 4] == 0x45 && j[p + 5] == 0x78 && j[p + 6] == 0x69 && j[p + 7] == 0x66) {
      final end = p + 2 + len;
      return end <= j.length && len > 16 ? Uint8List.sublistView(j, p, end) : null;
    }
    p += 2 + len;
  }
  return null;
}

const _typeSize = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8];

void _patch(ByteData d, bool keepPlace) {
  final e = d.getUint16(0) == 0x4949 ? Endian.little : Endian.big;
  final ifd0 = d.getUint32(4, e);
  final n = d.getUint16(ifd0, e);
  for (var i = 0; i < n; i++) {
    final at = ifd0 + 2 + i * 12;
    final tag = d.getUint16(at, e);
    if (tag == 0x0112) d.setUint16(at + 8, 1, e);
    if (tag == 0x8825 && !keepPlace) _wipe(d, d.getUint32(at + 8, e), e);
  }
  d.setUint32(ifd0 + 2 + n * 12, 0, e); // không còn ảnh nhỏ
}

/// Xóa sạch một thư mục EXIF: cả giá trị nằm ngoài lẫn các mục.
void _wipe(ByteData d, int ifd, Endian e) {
  final n = d.getUint16(ifd, e);
  for (var i = 0; i < n; i++) {
    final at = ifd + 2 + i * 12;
    final type = d.getUint16(at + 2, e), size = (type < _typeSize.length ? _typeSize[type] : 1) * d.getUint32(at + 4, e);
    if (size > 4) {
      final o = d.getUint32(at + 8, e);
      for (var k = o; k < o + size && k < d.lengthInBytes; k++) {
        d.setUint8(k, 0);
      }
    }
    for (var k = 0; k < 12; k++) {
      d.setUint8(at + k, 0);
    }
  }
  d.setUint16(ifd, 0, e);
}
