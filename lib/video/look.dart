import 'dart:io';

import 'package:flutter/foundation.dart';

import '../engine/filters.dart';
import '../engine/pipeline.dart';

/// Màu của cả video: một LUT dựng sẵn ([filter]) hoặc LUT của người dùng ([own]), cùng độ đậm.
@immutable
class VideoLook {
  const VideoLook(this.filter, {this.own, this.name = '', this.amount = 1});
  final int filter;
  final CubeLut? own;

  /// Tên LUT của người dùng.
  final String name;

  /// 0..1.
  final double amount;

  bool get plain => (own == null && filter <= 0) || amount <= 0;

  /// Kéo độ đậm về 0 vẫn nhớ LUT đang chọn.
  VideoLook withAmount(double v) => VideoLook(filter, own: own, name: name, amount: v);

  /// Bảng màu đã tính độ đậm. Null khi để nguyên màu gốc.
  CubeLut? table() => plain ? null : (own ?? filterLut(filter))?.fade(amount);

  @override
  bool operator ==(Object other) => other is VideoLook && other.filter == filter && identical(other.own, own) && other.name == name && (plain && other.plain || other.amount == amount);

  @override
  int get hashCode => Object.hash(filter, identityHashCode(own), name);
}

/// Ghi bảng màu thành tệp .cube cho FFmpeg. Null khi để nguyên màu.
Future<String?> writeLook(Directory dir, VideoLook look) async {
  if (look.plain) return null;
  final text = await compute(_text, look);
  if (text == null) return null;
  final cube = File('${dir.path}/look.cube');
  await cube.writeAsString(text);
  return cube.path;
}

String? _text(VideoLook look) => look.table()?.toText();
