import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/zmo_style.dart';
import '../../onboarding/device_check.dart';
import '../../onboarding/device_check_channel.dart';
import 'appearance_settings.dart';
import 'appearance_store.dart';

/// 外观状态源：启动时读快照，修改后立即生效并顺序落盘。
///
/// 玻璃默认规则：用户手动改过（[AppearanceSettings.glassExplicit]）后，切风格不再覆盖；
/// 低端机（内存 ≤ 3GB）在未显式设置时默认弱档。
class AppearanceController extends ChangeNotifier {
  AppearanceController({
    AppearanceStore? store,
    Future<bool> Function()? lowEndProbe,
    AppearanceSettings? initialSettings,
  }) : _store = store ?? const ChannelAppearanceStore(),
       _lowEndProbe = lowEndProbe ?? _detectLowEnd,
       _settings = initialSettings ?? AppearanceSettings.defaults,
       _loaded = initialSettings != null;

  final AppearanceStore _store;
  final Future<bool> Function() _lowEndProbe;

  AppearanceSettings _settings;
  bool _loaded;
  bool _lowEnd = false;
  Future<void> _writeChain = Future<void>.value();

  AppearanceSettings get settings => _settings;

  bool get loaded => _loaded;

  bool get lowEndDevice => _lowEnd;

  ZmoStyle get style => _settings.style;

  ThemeMode get themeMode => _settings.themeMode;

  ZmoGlassMode get glass => _settings.glass;

  double get fontScale => _settings.fontScale;

  bool get reduceMotion => _settings.reduceMotion;

  /// 读快照 + 探测低端机；重复调用只生效一次。
  Future<void> load() async {
    if (_loaded) return;
    final Map<Object?, Object?>? raw = await _store.read();
    AppearanceSettings next = AppearanceSettings.fromMap(raw);
    try {
      _lowEnd = await _lowEndProbe();
    } on Object {
      _lowEnd = false;
    }
    if (!next.glassExplicit && _lowEnd) {
      next = next.copyWith(glass: ZmoGlassMode.weak);
    }
    _settings = next;
    _loaded = true;
    notifyListeners();
  }

  void chooseStyle(ZmoStyle next) {
    if (next == _settings.style) return;
    _apply(
      _settings.copyWith(
        style: next,
        glass: _settings.glassExplicit ? _settings.glass : _defaultGlassFor(next),
      ),
    );
  }

  void chooseThemeMode(ThemeMode next) {
    if (next == _settings.themeMode) return;
    _apply(_settings.copyWith(themeMode: next));
  }

  void chooseGlass(ZmoGlassMode next) {
    if (next == _settings.glass && _settings.glassExplicit) return;
    _apply(_settings.copyWith(glass: next, glassExplicit: true));
  }

  void chooseFontScale(double next) {
    final double normalized = AppearanceSettings.normalizeFontScale(next);
    if (normalized == _settings.fontScale) return;
    _apply(_settings.copyWith(fontScale: normalized));
  }

  void setReduceMotion(bool value) {
    if (value == _settings.reduceMotion) return;
    _apply(_settings.copyWith(reduceMotion: value));
  }

  /// 供设置页统一恢复默认（当前 UI 未暴露，保留给 B 阶段快照恢复）。
  void reset() => _apply(AppearanceSettings.defaults);

  ZmoGlassMode _defaultGlassFor(ZmoStyle style) {
    return _lowEnd ? ZmoGlassMode.weak : style.defaultGlass;
  }

  void _apply(AppearanceSettings next) {
    if (next == _settings) return;
    _settings = next;
    notifyListeners();
    final Map<String, Object?> snapshot = next.toMap();
    _writeChain = _writeChain.then((_) => _store.write(snapshot));
  }

  /// 等待已排队的写入完成（冷启动/退出前使用，测试也用它断言落盘）。
  Future<void> flush() => _writeChain;

  static Future<bool> _detectLowEnd() async {
    try {
      final DeviceFacts? facts = await DeviceCheckChannel().facts();
      return facts != null && facts.totalMemBytes > 0
          ? facts.totalMemBytes <= 3 * 1024 * 1024 * 1024
          : false;
    } on Object {
      return false;
    }
  }
}
