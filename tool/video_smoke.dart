// Chạy thử xuất video trên máy tính: flutter run -d windows -t tool/video_smoke.dart
// (FX = thư mục ảnh PNG/JPG thử; CLIP = một clip MP4/MOV; MUSIC = một video có nhạc, đều tùy chọn).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:serene/video/exporter.dart';
import 'package:serene/video/video_state.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('Đang xuất thử…')))));
  final fx = Platform.environment['FX'] ?? '';
  final clip = Platform.environment['CLIP'];
  final paths = [
    for (final f in Directory(fx).listSync()) if (RegExp(r'\.(png|jpg)$').hasMatch(f.path)) f.path,
  ]..sort();
  for (final tpl in (Platform.environment['TPL'] ?? 'daily').split(',')) {
    final s = VideoState(templateId: tpl);
    await s.addMedia([...paths.take(5), if (clip != null) clip]);
    final sw = Stopwatch()..start();
    if (Platform.environment['MUSIC'] case final m?) await s.musicFrom(m, 'nhạc');
    final out = await exportVideo(
      composerFor: (f) => s.composer(frames: f.isEmpty ? null : f),
      duration: s.duration,
      width: 720,
      height: 1280,
      music: s.music,
      onProgress: (_) {},
    );
    stdout.writeln('SMOKE $tpl ${s.items.length} items ${s.duration.toStringAsFixed(1)}s -> $out in ${sw.elapsed.inSeconds}s');
  }
  exit(0);
}
