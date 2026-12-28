import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_controller.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_settings.dart';

import '../../support/fakes.dart';

void main() {
  group('AppearanceSettings', () {
    test('默认纸墨、跟随系统、标准玻璃、1.0 字号', () {
      const AppearanceSettings settings = AppearanceSettings.defaults;
      expect(settings.style, ZmoStyle.paper);
      expect(settings.themeMode, ThemeMode.system);
      expect(settings.glass, ZmoGlassMode.standard);
      expect(settings.glassExplicit, isFalse);
      expect(settings.fontScale, 1);
      expect(settings.reduceMotion, isFalse);
    });

    test('序列化往返保留全部字段', () {
      const AppearanceSettings settings = AppearanceSettings(
        style: ZmoStyle.graphite,
        themeMode: ThemeMode.dark,
        glass: ZmoGlassMode.weak,
        glassExplicit: true,
        fontScale: 1.3,
        reduceMotion: true,
      );
      final AppearanceSettings restored = AppearanceSettings.fromMap(settings.toMap());
      expect(restored, settings);
    });

    test('旧快照缺字段：逐项回落默认，不整包丢弃', () {
      final AppearanceSettings restored = AppearanceSettings.fromMap(<Object?, Object?>{
        'appearance.themeMode': 'dark',
      });
      expect(restored.style, ZmoStyle.paper);
      expect(restored.themeMode, ThemeMode.dark);
      expect(restored.glass, ZmoGlassMode.standard);
      expect(restored.glassExplicit, isFalse);
      expect(restored.fontScale, 1);
    });

    test('未知值与越界字号：吸附到合法档，不抛异常', () {
      final AppearanceSettings restored = AppearanceSettings.fromMap(<Object?, Object?>{
        'appearance.style': 'neon',
        'appearance.themeMode': 'sepia',
        'appearance.glass': 'max',
        'appearance.fontScale': 1.2,
        'appearance.reduceMotion': 'yes',
      });
      expect(restored.style, ZmoStyle.paper);
      expect(restored.themeMode, ThemeMode.system);
      expect(restored.glass, ZmoGlassMode.standard);
      expect(restored.fontScale, 1.15);
      expect(restored.reduceMotion, isFalse);
    });

    test('兼容旧键名与 glassSet', () {
      final AppearanceSettings restored = AppearanceSettings.fromMap(<Object?, Object?>{
        'style': 'sand',
        'theme': 'light',
        'glass': 'off',
        'glassSet': true,
        'font': 1.3,
      });
      expect(restored.style, ZmoStyle.sand);
      expect(restored.themeMode, ThemeMode.light);
      expect(restored.glass, ZmoGlassMode.off);
      expect(restored.glassExplicit, isTrue);
      expect(restored.fontScale, 1.3);
    });

    test('字号归一化只保留 1.0 / 1.15 / 1.3', () {
      expect(AppearanceSettings.normalizeFontScale(0.9), 1);
      expect(AppearanceSettings.normalizeFontScale(1.2), 1.15);
      expect(AppearanceSettings.normalizeFontScale(1.26), 1.3);
      expect(AppearanceSettings.normalizeFontScale('big'), 1);
      expect(AppearanceSettings.normalizeFontScale(double.nan), 1);
    });
  });

  group('AppearanceController', () {
    test('从存储加载并应用低端机默认弱档', () async {
      final MemoryAppearanceStore store = MemoryAppearanceStore(<String, Object?>{
        'appearance.style': 'paper',
      });
      final AppearanceController controller = AppearanceController(
        store: store,
        lowEndProbe: () async => true,
      );
      expect(controller.loaded, isFalse);
      await controller.load();
      expect(controller.loaded, isTrue);
      expect(controller.style, ZmoStyle.paper);
      expect(controller.glass, ZmoGlassMode.weak);
      controller.dispose();
    });

    test('显式玻璃优先于低端机默认', () async {
      final MemoryAppearanceStore store = MemoryAppearanceStore(<String, Object?>{
        'appearance.glass': 'off',
        'appearance.glassExplicit': true,
      });
      final AppearanceController controller = AppearanceController(
        store: store,
        lowEndProbe: () async => true,
      );
      await controller.load();
      expect(controller.glass, ZmoGlassMode.off);
      controller.chooseStyle(ZmoStyle.sand);
      expect(controller.style, ZmoStyle.sand);
      expect(controller.glass, ZmoGlassMode.off);
      controller.dispose();
    });

    test('切风格套用默认玻璃；手动改玻璃后不再被风格覆盖', () async {
      final MemoryAppearanceStore store = MemoryAppearanceStore();
      final AppearanceController controller = AppearanceController(
        store: store,
        lowEndProbe: () async => false,
      );
      await controller.load();

      controller.chooseStyle(ZmoStyle.graphite);
      expect(controller.glass, ZmoGlassMode.weak);

      controller.chooseGlass(ZmoGlassMode.standard);
      controller.chooseStyle(ZmoStyle.sand);
      expect(controller.style, ZmoStyle.sand);
      expect(controller.glass, ZmoGlassMode.standard);
      controller.dispose();
    });

    test('每次修改立即写快照，写入按顺序合并为最新值', () async {
      final MemoryAppearanceStore store = MemoryAppearanceStore();
      final AppearanceController controller = AppearanceController(
        store: store,
        lowEndProbe: () async => false,
      );
      await controller.load();
      controller.chooseThemeMode(ThemeMode.dark);
      controller.chooseFontScale(1.3);
      controller.setReduceMotion(true);
      await controller.flush();

      expect(store.writes.length, 3);
      expect(store.values['appearance.themeMode'], 'dark');
      expect(store.values['appearance.fontScale'], 1.3);
      expect(store.values['appearance.reduceMotion'], true);
      controller.dispose();
    });

    test('空存储按纸墨默认启动（旧用户迁移不崩）', () async {
      final AppearanceController controller = AppearanceController(
        store: MemoryAppearanceStore(),
        lowEndProbe: () async => false,
      );
      await controller.load();
      expect(controller.settings, AppearanceSettings.defaults);
      controller.dispose();
    });
  });
}
