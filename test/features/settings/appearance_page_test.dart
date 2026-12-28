import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/core/theme/zmo_tokens.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_controller.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_page.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_scope.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_settings.dart';

import '../../support/fakes.dart';

void main() {
  Future<AppearanceController> pumpPage(
    WidgetTester tester, {
    AppearanceSettings initial = AppearanceSettings.defaults,
    MemoryAppearanceStore? store,
    Size size = const Size(430, 1400),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final MemoryAppearanceStore memory = store ?? MemoryAppearanceStore();
    final AppearanceController controller = AppearanceController(
      store: memory,
      initialSettings: initial,
      lowEndProbe: () async => false,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      AnimatedBuilder(
        animation: controller,
        builder: (BuildContext context, Widget? _) {
          final AppearanceSettings settings = controller.settings;
          return ZmoAppearanceScope(
            controller: controller,
            child: MaterialApp(
              theme: ZmoTheme.build(style: settings.style, brightness: Brightness.light),
              darkTheme: ZmoTheme.build(style: settings.style, brightness: Brightness.dark),
              themeMode: settings.themeMode,
              builder: (BuildContext context, Widget? child) {
                return MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(settings.fontScale)),
                  child: child ?? const SizedBox.shrink(),
                );
              },
              home: AppearancePage(controller: controller),
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('三张风格卡 + 明暗/玻璃/字号/减少动态齐全，默认选中纸墨', (WidgetTester tester) async {
    await pumpPage(tester);

    expect(find.byKey(const Key('style-card-paper')), findsOneWidget);
    expect(find.byKey(const Key('style-card-graphite')), findsOneWidget);
    expect(find.byKey(const Key('style-card-sand')), findsOneWidget);
    expect(find.text('跟随系统'), findsWidgets);
    expect(find.text('标准'), findsWidgets);
    expect(find.text('减少动态'), findsOneWidget);
    expect(find.byKey(const Key('glass-option-off')), findsOneWidget);
  });

  testWidgets('风格卡是 radiogroup/radio 语义，选中态随点击更新', (WidgetTester tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final AppearanceController controller = await pumpPage(tester);

    expect(
      tester.getSemantics(find.byKey(const Key('style-card-paper'))),
      isSemantics(
        label: '纸墨，暖纸 + 琥珀，默认，长时间阅读',
        hasCheckedState: true,
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
        isButton: true,
      ),
    );
    expect(
      tester.getSemantics(find.byKey(const Key('style-card-graphite'))),
      isSemantics(isChecked: false, isInMutuallyExclusiveGroup: true),
    );

    await tester.tap(find.byKey(const Key('style-card-graphite')));
    await tester.pumpAndSettle();

    expect(controller.style, ZmoStyle.graphite);
    expect(controller.glass, ZmoGlassMode.weak);
    expect(
      tester.getSemantics(find.byKey(const Key('style-card-graphite'))),
      isSemantics(isChecked: true),
    );
    expect(
      tester.getSemantics(find.byKey(const Key('style-card-paper'))),
      isSemantics(isChecked: false),
    );
    handle.dispose();
  });

  testWidgets('风格卡支持方向键 / Home / End / 空格', (WidgetTester tester) async {
    final AppearanceController controller = await pumpPage(tester);

    await tester.tap(find.byKey(const Key('style-card-paper')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(controller.style, ZmoStyle.graphite);

    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(controller.style, ZmoStyle.sand);

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(controller.style, ZmoStyle.paper);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(controller.style, ZmoStyle.sand);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(controller.style, ZmoStyle.sand);
  });

  testWidgets('明暗、玻璃、字号、减少动态即时生效并写快照', (WidgetTester tester) async {
    final MemoryAppearanceStore store = MemoryAppearanceStore();
    final AppearanceController controller = await pumpPage(tester, store: store);

    await tester.tap(find.byKey(const Key('theme-option-dark')));
    await tester.pumpAndSettle();
    expect(controller.themeMode, ThemeMode.dark);
    final BuildContext pageContext = tester.element(find.text('外观'));
    expect(ZmoTokens.of(pageContext).brightness, Brightness.dark);

    await tester.tap(find.byKey(const Key('glass-option-off')));
    await tester.pumpAndSettle();
    expect(controller.glass, ZmoGlassMode.off);
    expect(controller.settings.glassExplicit, isTrue);

    await tester.tap(find.byKey(const Key('font-option-1.3')));
    await tester.pumpAndSettle();
    expect(controller.fontScale, 1.3);

    await tester.tap(find.byKey(const Key('reduce-motion')));
    await tester.pumpAndSettle();
    expect(controller.reduceMotion, isTrue);

    await controller.flush();
    expect(store.values['appearance.themeMode'], 'dark');
    expect(store.values['appearance.glass'], 'off');
    expect(store.values['appearance.glassExplicit'], true);
    expect(store.values['appearance.fontScale'], 1.3);
    expect(store.values['appearance.reduceMotion'], true);
  });

  testWidgets('360/390/430/1280、明暗、1.3 字号外观页不溢出', (WidgetTester tester) async {
    for (final double width in <double>[360, 390, 430, 1280]) {
      for (final ThemeMode mode in <ThemeMode>[ThemeMode.light, ThemeMode.dark]) {
        await pumpPage(
          tester,
          initial: AppearanceSettings(fontScale: 1.3, themeMode: mode),
          size: Size(width, 1600),
        );
        expect(tester.takeException(), isNull, reason: '$width/$mode');
      }
    }
  });

  testWidgets('手动改过玻璃后切风格保持玻璃选择', (WidgetTester tester) async {
    final AppearanceController controller = await pumpPage(tester);

    await tester.tap(find.byKey(const Key('glass-option-off')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('style-card-graphite')));
    await tester.pumpAndSettle();

    expect(controller.style, ZmoStyle.graphite);
    expect(controller.glass, ZmoGlassMode.off);
  });
}
