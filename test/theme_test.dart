import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:serene/state/storage.dart';
import 'package:serene/theme/tokens.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/video/project_store.dart';

import 'support.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + .05, y = b.computeLuminance() + .05;
  return x > y ? x / y : y / x;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('mọi bộ màu đọc được chữ, sáng lẫn tối', () {
    for (final p in themePresets) {
      expect(File('assets/brand/avatar_${p.key}.png').existsSync(), isTrue);
      for (final dark in [false, true]) {
        final tk = SereneTokens.of(p, dark: dark), who = '${p.name} ${dark ? 'tối' : 'sáng'}';
        for (final (what, a, b, least) in [
          ('chữ trên nền', tk.text, tk.bg, 7.0),
          ('chữ trên bảng', tk.text, tk.panel, 7.0),
          ('chữ phụ trên bảng', tk.muted, tk.panel, 4.5),
          ('chữ phụ trên nền lõm', tk.muted, tk.sunk, 3.9),
          ('chữ trên màu phụ', tk.onSecond, tk.second, 4.5),
          if (p.trio != null) ('chữ trên màu nhấn', tk.onAccent, tk.accent, 3.2),
          if (p.trio != null) ('màu nhấn trên bảng', tk.accent, tk.panel, 2.3),
        ]) {
          expect(_contrast(a, b), greaterThanOrEqualTo(least), reason: '$who: $what ${_contrast(a, b).toStringAsFixed(2)}');
        }
      }
    }
  });

  test('dọn: tệp tạm cũ bị xóa, dự án và tệp người khác còn nguyên', () async {
    final dir = Directory.systemTemp.createTempSync('whale_store');
    await fakeDevice(dir);
    final was = videoTempDir;
    final tmp = Directory('${dir.path}/tam')..createSync();
    videoTempDir = () async => tmp;
    final old = Directory('${tmp.path}/whale_export_1')..createSync();
    File('${old.path}/video.mp4').writeAsBytesSync(List.filled(200000, 1));
    final still = File('${tmp.path}/whale_still_1.jpg')..writeAsBytesSync(List.filled(1000, 1));
    still.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 3)));
    final other = File('${tmp.path}/cua_app_khac.txt')..writeAsStringSync('x');
    // Dự án: một clip đang dùng, một clip đã bỏ.
    final home = await VideoProjects.folder('p1');
    Directory('${home.path}/media').createSync();
    File('${home.path}/media/dung.mp4').writeAsBytesSync(List.filled(5000, 1));
    File('${home.path}/media/bo.mp4').writeAsBytesSync(List.filled(90000, 1));
    await VideoProjects.write('p1', {'name': 'a', 'items': [{'path': 'media/dung.mp4'}]});

    final use = await AppStorage.measure();
    expect(use.temp, 201000);
    expect(use.videos, greaterThan(95000));
    await AppStorage.tidy();
    expect(still.existsSync(), isFalse);
    expect(old.existsSync(), isTrue, reason: 'tệp mới trong ngày có thể của cửa sổ khác');
    expect(File('${home.path}/media/dung.mp4').existsSync(), isTrue);
    expect(File('${home.path}/media/bo.mp4').existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
    expect(fmtBytes(1536 << 10), '1,5 MB');
    videoTempDir = was;
    dir.deleteSync(recursive: true);
  }, skip: !Platform.isWindows);
}
