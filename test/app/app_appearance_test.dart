import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/app/app.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/core/theme/zmo_tokens.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_controller.dart';
import 'package:zcode_mobile/ui/components/zmo_brand.dart';

import '../support/fakes.dart';

void main() {
  testWidgets('冷启动即应用持久化的风格/明暗/字号/减少动态', (WidgetTester tester) async {
    final MemoryAppearanceStore store = MemoryAppearanceStore(<String, Object?>{
      'appearance.style': 'graphite',
      'appearance.themeMode': 'dark',
      'appearance.glass': 'weak',
      'appearance.glassExplicit': false,
      'appearance.fontScale': 1.3,
      'appearance.reduceMotion': true,
    });
    final AppearanceController controller = AppearanceController(
      store: store,
      lowEndProbe: () async => false,
    );
    await controller.load();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ZCodeApp(
        appearanceController: controller,
        engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        deviceCheckChannel: FakeDeviceChannel(factsValue: deviceFacts()),
        workspaceClient: const FakeWorkspaceClient('/data/zmo-app'),
        sessionRepository: FakeSessionRepository(),
      ),
    );
    await tester.pumpAndSettle();

    final BuildContext context = tester.element(find.byType(ZmoWordmark));
    final ZmoTokens tokens = ZmoTokens.of(context);
    expect(tokens.style, ZmoStyle.graphite);
    expect(tokens.brightness, Brightness.dark);
    expect(MediaQuery.textScalerOf(context).scale(10), closeTo(13, 0.001));
    expect(MediaQuery.disableAnimationsOf(context), isTrue);
  });

  testWidgets('旧用户空快照按纸墨浅色启动，不崩', (WidgetTester tester) async {
    final AppearanceController controller = AppearanceController(
      store: MemoryAppearanceStore(),
      lowEndProbe: () async => false,
    );
    await controller.load();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ZCodeApp(
        appearanceController: controller,
        engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        deviceCheckChannel: FakeDeviceChannel(factsValue: deviceFacts()),
        workspaceClient: const FakeWorkspaceClient('/data/zmo-app'),
        sessionRepository: FakeSessionRepository(),
      ),
    );
    await tester.pumpAndSettle();

    final BuildContext context = tester.element(find.byType(ZmoWordmark));
    final ZmoTokens tokens = ZmoTokens.of(context);
    expect(tokens.style, ZmoStyle.paper);
    expect(tokens.brightness, Brightness.light);
  });
}
