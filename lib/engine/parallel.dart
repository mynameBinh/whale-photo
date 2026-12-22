import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'pipeline.dart';

/// Ảnh RGBA nằm ngoài bộ nhớ Dart, để nhiều isolate cùng đọc / ghi mà không phải chép ảnh.
/// Ai tạo thì phải gọi [free]. Chỉ gửi [ref] (số) sang isolate khác, không gửi đối tượng này.
class SharedImage {
  SharedImage(this.width, this.height) : _ptr = malloc<Uint8>(math.max(1, width * height * 4));

  factory SharedImage.from(RgbaImage im) => SharedImage(im.width, im.height)..pixels.setAll(0, im.pixels);

  final int width, height;
  final Pointer<Uint8> _ptr;

  late final Uint8List pixels = _ptr.asTypedList(width * height * 4);

  ImageRef get ref => (address: _ptr.address, width: width, height: height);

  RgbaImage toImage() => RgbaImage(width, height, Uint8List.fromList(pixels));

  void free() => malloc.free(_ptr);
}

typedef ImageRef = ({int address, int width, int height});

extension ImageRefView on ImageRef {
  Uint8List get pixels => Pointer<Uint8>.fromAddress(address).asTypedList(width * height * 4);
}

/// Số luồng xử lý ảnh: chừa một nhân cho giao diện, điện thoại tối đa 4 để không nóng máy.
final int workerCount = (Platform.numberOfProcessors - 1).clamp(1, Platform.isIOS || Platform.isAndroid ? 4 : 6);

/// Chia [rows] hàng thành các dải (mỗi dải tối đa [maxRows]) và chạy [body] trên nhiều isolate.
/// Trả về kết quả của từng dải. [body] chỉ được giữ dữ liệu gửi được giữa các isolate.
Future<List<T>> forRows<T>(int rows, int maxRows, T Function(int y0, int y1) body) async {
  final chunks = math.max((rows / math.max(1, maxRows)).ceil(), math.min(workerCount, (rows / 64).ceil()));
  final step = (rows / math.max(1, chunks)).ceil();
  final tasks = [for (var y = 0; y < rows; y += step) (y, math.min(rows, y + step))];
  final n = math.min(workerCount, tasks.length);
  final parts = await Future.wait([for (var k = 0; k < n; k++) _runShare(tasks, k, n, body)]);
  return [for (var i = 0; i < tasks.length; i++) parts[i % n][i ~/ n]];
}

Future<List<T>> _runShare<T>(List<(int, int)> tasks, int k, int n, T Function(int, int) body) =>
    Isolate.run(() => [for (var i = k; i < tasks.length; i += n) body(tasks[i].$1, tasks[i].$2)]);
