import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/tokens.dart';

/// Chế độ giao diện (Sáng / Tối / Theo hệ thống) và bộ theme, lưu giữa các lần mở app.
class ThemeController extends ChangeNotifier {
  ThemeMode mode = ThemeMode.system;
  int presetIndex = 0;

  ThemePreset get preset => themePresets[presetIndex];

  Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    mode = ThemeMode.values[(sp.getInt('themeMode') ?? ThemeMode.system.index).clamp(0, 2)];
    presetIndex = (sp.getInt('themePreset') ?? 0).clamp(0, themePresets.length - 1);
    notifyListeners();
  }

  Future<void> setMode(ThemeMode m) async {
    mode = m;
    notifyListeners();
    (await SharedPreferences.getInstance()).setInt('themeMode', m.index);
  }

  static const _icon = MethodChannel('serene/app_icon');

  Future<void> setPreset(int i) async {
    presetIndex = i;
    notifyListeners();
    (await SharedPreferences.getInstance()).setInt('themePreset', i);
    // iOS: biểu tượng app đổi theo màu (Đại dương = icon chính). iOS tự hiện thông báo "Đã đổi biểu tượng".
    if (Platform.isIOS) {
      final key = themePresets[i].key;
      try {
        await _icon.invokeMethod('set', key == 'ocean' ? null : 'AppIcon-$key');
      } catch (_) {}
    }
  }
}
