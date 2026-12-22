import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/home_screen.dart';
import 'state/editor_state.dart';
import 'state/theme_controller.dart';
import 'theme/serene_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final theme = ThemeController();
  await theme.load();
  runApp(SereneApp(theme: theme));
}

class SereneApp extends StatelessWidget {
  const SereneApp({super.key, required this.theme});
  final ThemeController theme;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: theme),
        ChangeNotifierProvider(create: (_) => EditorState()..restore()),
      ],
      child: Consumer<ThemeController>(
        builder: (context, th, _) => MaterialApp(
          title: 'Whale Photo',
          debugShowCheckedModeBanner: false,
          themeMode: th.mode,
          theme: buildSereneTheme(dark: false, preset: th.preset),
          darkTheme: buildSereneTheme(dark: true, preset: th.preset),
          home: const HomeScreen(),
        ),
      ),
    );
  }
}
