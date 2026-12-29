import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/model/effective_model_store.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_controller.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_scope.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_settings.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/byok_channel.dart';
import 'package:zcode_mobile/features/settings/model_facts.dart';
import 'package:zcode_mobile/features/settings/settings_page.dart';

import '../../support/fakes.dart';

void main() {
  const MethodChannel auth = MethodChannel('zmo/auth');
  const MethodChannel byok = MethodChannel('zmo/byok');
  const MethodChannel engine = MethodChannel('zmo/engine');
  const MethodChannel device = MethodChannel('zmo/device');
  const MethodChannel workspace = MethodChannel('zmo/workspace');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'signedIn': true,
        'accountLabel': '星辰远征客',
        'defaultModelId': 'GLM-5.4',
        'providerId': 'account:zai-start-plan',
        'accountActive': true,
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{
        'configured': true,
        'hasKey': true,
        'externalImport': false,
        'providerId': 'byok-developer-amd-com-cn',
        'providerName': 'developer.amd.com.cn',
        'defaultModelId': 'Hy4.1-flash',
        'modelIds': <String>['Hy4.1-flash'],
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      engine,
      (MethodCall call) async => null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      device,
      (MethodCall call) async => null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      workspace,
      (MethodCall call) async => null,
    );
  });

  tearDown(() {
    for (final MethodChannel channel in <MethodChannel>[auth, byok, engine, device, workspace]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    }
  });

  testWidgets('设置页与首页/对话一致：显示 BYOK 真实模型并提示账号未生效', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    final FakeSessionRepository sessions = FakeSessionRepository();
    sessions.sessions.add(
      ChatSession(
        id: 'sess_real',
        createdAt: now,
        updatedAt: now,
        title: '真实回合',
        turnModel: const TurnModel(
          providerId: 'byok-developer-amd-com-cn',
          modelId: 'Hy4.1-flash',
          requestedProviderId: 'account:zai-start-plan',
          requestedModelId: 'GLM-5.4',
          registryFallback: true,
        ),
      ),
    );
    // 全局观测来自真实回合（不是页面自己注入的 fallback 假态）。
    sessions.lastModelValue = const ModelObservation(
      providerId: 'byok-developer-amd-com-cn',
      modelId: 'Hy4.1-flash',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
      registryFallback: true,
      observedAt: null,
    );
    final EffectiveModelStore store = EffectiveModelStore(
      observations: sessions,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
    );
    addTearDown(store.dispose);
    final AppearanceController appearance = AppearanceController(
      initialSettings: AppearanceSettings.defaults,
      lowEndProbe: () async => false,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ZmoAppearanceScope(
          controller: appearance,
          child: SettingsPage(
            engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
            deviceCheckChannel: FakeDeviceChannel(),
            byokChannel: ByokChannel(),
            authBackend: AuthChannel(),
            sessionRepository: sessions,
            modelStore: store,
            workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('BYOK · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('settings-model-fallback')), findsOneWidget);
    expect(find.textContaining('ZCode 账号当前不可用'), findsOneWidget);
    expect(find.textContaining('当前未生效（已回退 BYOK）'), findsOneWidget);
    expect(find.byKey(const Key('settings-model-switch')), findsOneWidget);
    expect(find.byKey(const Key('settings-relogin')), findsOneWidget);
    expect(find.textContaining('账号 · GLM-5.4'), findsNothing);

    // 从设置进入模型页：必须继承全局 effective model，不能又变回账号 GLM。
    await tester.tap(find.byKey(const Key('settings-model-switch')));
    await tester.pumpAndSettle();
    expect(find.text('模型配置：BYOK 生效'), findsOneWidget);
    expect(find.text('当前使用：BYOK · Hy4.1-flash'), findsOneWidget);
    expect(find.text('当前使用：账号 · GLM-5.4'), findsNothing);
    expect(find.byKey(const Key('model-fallback')), findsOneWidget);
  });
}
