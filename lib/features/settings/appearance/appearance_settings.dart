import 'package:material_ui/material_ui.dart';

import '../../../core/theme/zmo_style.dart';

/// 外观偏好：风格、明暗、玻璃、字号、减少动态。
///
/// 存储键固定为 `appearance.*`；旧快照缺字段时逐项回落默认值，不整包丢弃，
/// 保证从 M2 升级上来的用户仍能启动。字体只接受 1.0 / 1.15 / 1.3 三档。
@immutable
class AppearanceSettings {
  const AppearanceSettings({
    this.style = ZmoStyle.paper,
    this.themeMode = ThemeMode.system,
    this.glass = ZmoGlassMode.standard,
    this.glassExplicit = false,
    this.fontScale = 1,
    this.reduceMotion = false,
  });

  static const AppearanceSettings defaults = AppearanceSettings();

  static const String styleKey = 'appearance.style';
  static const String themeKey = 'appearance.themeMode';
  static const String glassKey = 'appearance.glass';
  static const String glassExplicitKey = 'appearance.glassExplicit';
  static const String fontScaleKey = 'appearance.fontScale';
  static const String reduceMotionKey = 'appearance.reduceMotion';

  /// 可选字号档位；持久化值会就近吸附到这三档。
  static const List<double> fontScales = <double>[1, 1.15, 1.3];

  final ZmoStyle style;
  final ThemeMode themeMode;
  final ZmoGlassMode glass;

  /// 用户是否显式改过玻璃档；否则切换风格时套用该风格默认档。
  final bool glassExplicit;
  final double fontScale;
  final bool reduceMotion;

  AppearanceSettings copyWith({
    ZmoStyle? style,
    ThemeMode? themeMode,
    ZmoGlassMode? glass,
    bool? glassExplicit,
    double? fontScale,
    bool? reduceMotion,
  }) {
    return AppearanceSettings(
      style: style ?? this.style,
      themeMode: themeMode ?? this.themeMode,
      glass: glass ?? this.glass,
      glassExplicit: glassExplicit ?? this.glassExplicit,
      fontScale: fontScale ?? this.fontScale,
      reduceMotion: reduceMotion ?? this.reduceMotion,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
    styleKey: style.name,
    themeKey: themeModeWire(themeMode),
    glassKey: glass.name,
    glassExplicitKey: glassExplicit,
    fontScaleKey: fontScale,
    reduceMotionKey: reduceMotion,
  };

  /// 逐项解析；未知值回落默认，不抛异常。
  static AppearanceSettings fromMap(Map<Object?, Object?>? raw) {
    if (raw == null) return defaults;
    final Object? style = raw[styleKey] ?? raw['style'];
    final Object? theme = raw[themeKey] ?? raw['themeMode'] ?? raw['theme'];
    final Object? glass = raw[glassKey] ?? raw['glass'];
    final Object? explicit = raw[glassExplicitKey] ?? raw['glassExplicit'] ?? raw['glassSet'];
    final Object? font = raw[fontScaleKey] ?? raw['fontScale'] ?? raw['font'];
    final Object? motion = raw[reduceMotionKey] ?? raw['reduceMotion'] ?? raw['motion'];
    return AppearanceSettings(
      style: ZmoStyle.fromWire(style),
      themeMode: themeModeFromWire(theme),
      glass: ZmoGlassMode.fromWire(glass),
      glassExplicit: explicit == true,
      fontScale: normalizeFontScale(font),
      reduceMotion: motion == true,
    );
  }

  static String themeModeWire(ThemeMode mode) => switch (mode) {
    ThemeMode.light => 'light',
    ThemeMode.dark => 'dark',
    ThemeMode.system => 'system',
  };

  static ThemeMode themeModeFromWire(Object? value) => switch ('$value') {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  /// 未知/越界字号吸附到最近的合法档；非数字回落 1.0。
  static double normalizeFontScale(Object? value) {
    if (value is! num || value.isNaN || value.isInfinite) return 1;
    double best = fontScales.first;
    for (final double candidate in fontScales) {
      if ((candidate - value).abs() < (best - value).abs()) best = candidate;
    }
    return best;
  }

  @override
  bool operator ==(Object other) {
    return other is AppearanceSettings &&
        other.style == style &&
        other.themeMode == themeMode &&
        other.glass == glass &&
        other.glassExplicit == glassExplicit &&
        other.fontScale == fontScale &&
        other.reduceMotion == reduceMotion;
  }

  @override
  int get hashCode => Object.hash(style, themeMode, glass, glassExplicit, fontScale, reduceMotion);

  @override
  String toString() {
    return 'AppearanceSettings(style: ${style.name}, theme: ${themeModeWire(themeMode)}, '
        'glass: ${glass.name}, explicit: $glassExplicit, font: $fontScale, reduceMotion: $reduceMotion)';
  }
}
