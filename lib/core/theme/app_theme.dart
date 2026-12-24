import 'package:material_ui/material_ui.dart';

/// 全局主题：Material 3，单一色种子派生深浅两套配色。
abstract final class AppTheme {
  static const Color _seed = Color(0xFF3D5AFE);

  static ThemeData get light => _build(Brightness.light);

  static ThemeData get dark => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    return ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: _seed, brightness: brightness),
    );
  }
}
