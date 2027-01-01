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
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';

import '../../support/fakes.dart';

class _FallbackWorkspaceClient extends FakeWorkspaceClient {
  _FallbackWorkspaceClient(this.reason) : super('/data/ws/default');

  final String reason;

  @override
  Future<WorkspaceInfo?> fetchInfo() async => WorkspaceInfo(
    path: '/data/ws/default',
    name: 'default',
    isDefault: true,
    fallbackReason: reason,
  );
}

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

    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('settings-model-fallback')), findsOneWidget);
    expect(find.textContaining('账号状态待确认'), findsOneWidget);
    expect(find.textContaining('当前未生效（已回退到自定义模型）'), findsOneWidget);
    expect(find.byKey(const Key('settings-model-switch')), findsOneWidget);
    expect(find.byKey(const Key('settings-relogin')), findsOneWidget);
    expect(find.textContaining('账号 · GLM-5.4'), findsNothing);

    // 从设置进入模型页：必须继承全局 effective model，不能又变回账号 GLM。
    await tester.tap(find.byKey(const Key('settings-model-switch')));
    await tester.pumpAndSettle();
    expect(find.text('当前使用：自定义模型 · Hy4.1-flash'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model-why-account')));
    await tester.pumpAndSettle();
    expect(find.text('模型配置：自定义模型生效'), findsOneWidget);
    expect(find.text('当前使用：账号 · GLM-5.4'), findsNothing);
    expect(find.byKey(const Key('model-fallback')), findsOneWidget);
  });

  testWidgets('设置页工作区行是唯一可写入口：显示路径与默认工作区，更改进入工作区设置页', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final FakeSessionRepository sessions = FakeSessionRepository();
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
            workspaceClient: _FallbackWorkspaceClient('原工作区不可写，已回退默认工作区'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-workspace-change')), findsOneWidget);
    expect(find.text('…/workspace/default'), findsWidgets);
    expect(find.text('默认工作区'), findsOneWidget);
    expect(find.byKey(const Key('settings-workspace-fallback')), findsOneWidget);
    expect(find.textContaining('已回退默认工作区'), findsOneWidget);

    await tester.tap(find.byKey(const Key('settings-workspace-change')));
    await tester.pumpAndSettle();
    expect(find.text('当前工作区：默认工作区'), findsOneWidget);
    expect(find.byKey(const Key('workspace-create')), findsOneWidget);
  });
  testWidgets('引擎与运行时行不平铺 host:port · vX 技术细节', (WidgetTester tester) async {
    final FakeSessionRepository sessions = FakeSessionRepository();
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
            engineBridge: FakeEngineBridge(
              const EngineStatus(
                state: EngineState.ready,
                detail: '127.0.0.1:34883 · v4.2.0',
                port: 34883,
                releaseId: '4.2.0-linux-arm64-b2338d42ea6d',
              ),
            ),
            deviceCheckChannel: FakeDeviceChannel(),
            byokChannel: ByokChannel(),
            authBackend: AuthChannel(),
            sessionRepository: sessions,
            modelStore: store,
            workspaceClient: FakeWorkspaceClient('/data/ws/default'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('127.0.0.1'), findsNothing);
    expect(find.textContaining('v4.2.0'), findsNothing);
    expect(find.text('引擎与运行时'), findsOneWidget);
  });
}
