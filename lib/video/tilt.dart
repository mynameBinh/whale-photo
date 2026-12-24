import 'package:flutter/services.dart';

/// Máy đang được cầm nghiêng mấy phần tư vòng ngược chiều kim đồng hồ: 0 cầm đứng, 1 đầu máy quay sang trái, 3 sang phải.
/// Đọc từ cảm biến nên vẫn đúng khi người dùng khóa xoay màn hình, giống camera của iPhone.
Stream<int> Function() deviceTurns = () => const EventChannel('whale/tilt').receiveBroadcastStream().map((e) => (e as num).toInt() % 4);
