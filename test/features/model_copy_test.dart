import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/app/app.dart';
import 'package:zcode_mobile/core/model/effective_model.dart';
import 'package:zcode_mobile/core/model/effective_model_store.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/conversation/chat_page.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_controller.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_scope.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_settings.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/byok_channel.dart';
import 'package:zcode_mobile/features/settings/model_facts.dart';
import 'package:zcode_mobile/features/settings/model_settings_page.dart';
import 'package:zcode_mobile/features/settings/settings_page.dart';
import 'package:zcode_mobile/ui/components/zmo_model_fallback.dart';

import '../support/chat_fakes.dart';
import '../support/fakes.dart';

/// 五处展示（首页模型行 + 首页提示、对话 chip + 对话提示、设置提示、模型页提示）
/// 必须来自同一份裁决结果，文案完全一致。
void main() {
  const MethodChannel auth = MethodChannel('zmo/auth');
  const MethodChannel byok = MethodChannel('zmo/byok');

  const ModelObservation observedByok = ModelObservation(
    providerId: 'byok-developer-amd-com-cn',
    modelId: 'Hy4.1-flash',
    requestedProviderId: 'account:zai-start-plan',
    requestedModelId: 'GLM-5.4',
    registryFallback: true,
  );
  const String expectedNotice = '账号无可用套餐，已使用自定义模型 · Hy4.1-flash';

  setUp(() {
    ZmoFallbackNoticeDismissal.instance.reset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'signedIn': true,
        'accountLabel': '星辰远征客',
        'defaultModelId': 'GLM-5.4',
        'providerId': 'account:zai-start-plan',
        'accountActive': true,
        'planStatus': 'no_plan',
        'planReason': 'coding_plan_not_entitled',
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
  });

  tearDown(() {
    ZmoFallbackNoticeDismissal.instance.reset();
    for (final MethodChannel channel in <MethodChannel>[auth, byok]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    }
  });

  Future<EffectiveModelStore> newStore() async {
    final LocalSessionRepository repository = LocalSessionRepository(store: MemorySessionStore());
    await repository.saveModelObservation(observedByok);
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
      seed: observedByok,
    );
    store.start();
    await store.refresh();
    return store;
  }

  String noticeText(WidgetTester tester, Key key) =>
      tester.widget<ZmoModelFallbackNotice>(find.byKey(key)).text;

  testWidgets('v1 迁移后冷启动不跑回合：BYOK + 三处提示各 1', (WidgetTester tester) async {
    final MemorySessionStore raw = MemorySessionStore(
      jsonEncode(<String, Object?>{
        // 真机升级前的持久化形态：v2、BYOK 实际模型、requested 也是 byok、
        // registryFallback=false，且没有 selectionSource。
        'version': 2,
        'modelObservation': <String, Object?>{
          'providerId': 'byok-developer-amd-com-cn',
          'modelId': 'Hy4.1-flash',
          'requestedProviderId': 'byok-developer-amd-com-cn',
          'requestedModelId': 'Hy4.1-flash',
          'observedAt': '2026-08-22T09:00:00.000',
        },
        'sessions': <Object?>[
          <String, Object?>{
            'id': 'legacy',
            'title': '旧会话',
            'createdAt': 1750000000000,
            'updatedAt': 1750000000000,
            'actualProviderId': 'byok-developer-amd-com-cn',
            'actualModelId': 'Hy4.1-flash',
            'blocks': <Object?>[
              <String, Object?>{
                'id': 'u',
                'kind': 'user',
                'text': '你好',
                'status': 'complete',
                'createdAt': 1750000000000,
              },
            ],
          },
        ],
      }),
    );
    final LocalSessionRepository repository = LocalSessionRepository(store: raw);
    final ModelObservation? seeded = await repository.lastModel();
    expect(seeded!.selectionSource, ModelSelectionSource.fallback, reason: '旧观测保守视为回退');

    await tester.pumpWidget(
      ZCodeApp(
        key: UniqueKey(),
        engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        deviceCheckChannel: FakeDeviceChannel(factsValue: deviceFacts()),
        workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
        sessionRepository: LocalSessionRepository(store: raw),
        initialLastModel: seeded,
        appearanceController: AppearanceController(
          initialSettings: AppearanceSettings.defaults,
          lowEndProbe: () async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.text('账号 · GLM-5.4'), findsNothing);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);

    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
      seed: seeded,
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();
    expect(store.value.chipLabel, '自定义模型 · Hy4.1-flash');
    expect(store.value.freshness, ModelFreshness.observed);

    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ChatPage(
          session: (await repository.load('legacy'))!,
          repository: repository,
          engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
          transportFactory: FakeChatTransportFactory(),
          modelStore: store,
          onOpenModel: () {},
          onRelogin: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-model-fallback')), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ZmoAppearanceScope(
          controller: AppearanceController(
            initialSettings: AppearanceSettings.defaults,
            lowEndProbe: () async => false,
          ),
          child: SettingsPage(
            engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
            byokChannel: ByokChannel(),
            authBackend: AuthChannel(),
            sessionRepository: repository,
            modelStore: store,
            workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-model-fallback')), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ModelSettingsPage(
          engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
          authBackend: AuthChannel(),
          modelStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model-fallback')), findsOneWidget);
    expect(find.text('当前使用：自定义模型 · Hy4.1-flash'), findsOneWidget);
  });

  testWidgets('首页/对话/设置/模型页的回退文案与模型行完全一致', (WidgetTester tester) async {
    // 首页：模型行 + 提示条。
    final FakeSessionRepository homeSessions = FakeSessionRepository();
    homeSessions.lastModelValue = observedByok;
    await tester.pumpWidget(
      ZCodeApp(
        key: UniqueKey(),
        engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        deviceCheckChannel: FakeDeviceChannel(factsValue: deviceFacts()),
        workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
        sessionRepository: homeSessions,
        initialLastModel: observedByok,
        appearanceController: AppearanceController(
          initialSettings: AppearanceSettings.defaults,
          lowEndProbe: () async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final String homeNotice = noticeText(tester, const Key('home-model-fallback'));
    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('home-model-fallback-close')), findsOneWidget);

    // 对话页：chip + 提示条。
    final EffectiveModelStore chatStore = await newStore();
    addTearDown(chatStore.dispose);
    final ChatSession session = ChatSession(
      id: 'sess_1',
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      title: '会话',
      turnModel: const TurnModel(providerId: 'byok-developer-amd-com-cn', modelId: 'Hy4.1-flash'),
      blocks: <ChatBlock>[ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '你好')],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ChatPage(
          session: session,
          repository: LocalSessionRepository(store: MemorySessionStore()),
          engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
          transportFactory: FakeChatTransportFactory(),
          modelStore: chatStore,
          onOpenModel: () {},
          onRelogin: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final String chatNotice = noticeText(tester, const Key('chat-model-fallback'));
    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('chat-model-fallback-close')), findsOneWidget);

    // 设置页：提示条 + 账号与模型行。
    final EffectiveModelStore settingsStore = await newStore();
    addTearDown(settingsStore.dispose);
    final FakeSessionRepository settingsSessions = FakeSessionRepository();
    settingsSessions.lastModelValue = observedByok;
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ZmoAppearanceScope(
          controller: AppearanceController(
            initialSettings: AppearanceSettings.defaults,
            lowEndProbe: () async => false,
          ),
          child: SettingsPage(
            engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
            byokChannel: ByokChannel(),
            authBackend: AuthChannel(),
            sessionRepository: settingsSessions,
            modelStore: settingsStore,
            workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final String settingsNotice = noticeText(tester, const Key('settings-model-fallback'));
    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('settings-model-fallback-close')), findsOneWidget);
    // 设置页账号卡不能残留「已登录：… · 默认 GLM-5.4」，须与模型页同源表达回退。
    expect(find.text('已登录：星辰远征客 · 默认 GLM-5.4'), findsNothing);
    expect(find.textContaining('账号当前未生效（已回退到自定义模型）'), findsWidgets);

    // 模型页：提示条 + 当前使用。
    final EffectiveModelStore modelStore = await newStore();
    addTearDown(modelStore.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ModelSettingsPage(
          engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
          authBackend: AuthChannel(),
          modelStore: modelStore,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final String modelNotice = noticeText(tester, const Key('model-fallback'));
    expect(find.text('当前使用：自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('model-fallback-close')), findsOneWidget);

    expect(<String>[
      homeNotice,
      chatNotice,
      settingsNotice,
      modelNotice,
    ], everyElement(expectedNotice));
    expect(<String>{homeNotice, chatNotice, settingsNotice, modelNotice}.length, 1);
  });

  Future<void> pumpHome(
    WidgetTester tester, {
    required Map<String, Object?> account,
    ModelObservation? lastModel,
  }) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => account,
    );
    final FakeSessionRepository sessions = FakeSessionRepository();
    sessions.lastModelValue = lastModel;
    await tester.pumpWidget(
      ZCodeApp(
        key: UniqueKey(),
        engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        deviceCheckChannel: FakeDeviceChannel(factsValue: deviceFacts()),
        workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
        sessionRepository: sessions,
        initialLastModel: lastModel,
        appearanceController: AppearanceController(
          initialSettings: AppearanceSettings.defaults,
          lowEndProbe: () async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Map<String, Object?> accountWith(String planStatus) => <String, Object?>{
    'state': 'idle',
    'signedIn': true,
    'accountLabel': '星辰远征客',
    'defaultModelId': 'GLM-5.4',
    'providerId': 'account:zai-start-plan',
    'accountActive': true,
    'planStatus': planStatus,
  };

  testWidgets('冷启动无回合：账号权益 active 时显示账号模型，不误标 BYOK', (WidgetTester tester) async {
    await pumpHome(tester, account: accountWith('active'));

    expect(find.text('账号 · GLM-5.4'), findsOneWidget);
    expect(find.text('自定义模型 · Hy4.1-flash'), findsNothing);
    expect(find.byKey(const Key('home-model-fallback')), findsNothing);
  });

  testWidgets('unknown 权益：提示账号状态待确认，不说无可用套餐', (WidgetTester tester) async {
    await pumpHome(tester, account: accountWith('unknown'), lastModel: observedByok);

    expect(noticeText(tester, const Key('home-model-fallback')), '账号状态待确认，已使用自定义模型 · Hy4.1-flash');
    expect(find.textContaining('无可用套餐'), findsNothing);
  });

  testWidgets('no_plan 权益：提示账号无可用套餐', (WidgetTester tester) async {
    await pumpHome(tester, account: accountWith('no_plan'), lastModel: observedByok);

    expect(noticeText(tester, const Key('home-model-fallback')), '账号无可用套餐，已使用自定义模型 · Hy4.1-flash');
  });

  testWidgets('用户显式选择 BYOK：无套餐也不提示回退', (WidgetTester tester) async {
    await pumpHome(
      tester,
      account: accountWith('no_plan'),
      lastModel: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'byok-developer-amd-com-cn',
        requestedModelId: 'Hy4.1-flash',
        selectionSource: ModelSelectionSource.userSelected,
      ),
    );

    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('home-model-fallback')), findsNothing);
  });

  testWidgets('unknown 态补中性说明行，no_plan / auth_failed 不显示', (WidgetTester tester) async {
    await pumpHome(tester, account: accountWith('unknown'), lastModel: observedByok);
    expect(find.text(ZmoModelFallbackNotice.unknownDetail), findsOneWidget);
    expect(find.text('未连接到账号服务，状态待确认；联网后自动重查'), findsOneWidget);

    await pumpHome(tester, account: accountWith('no_plan'), lastModel: observedByok);
    expect(find.text(ZmoModelFallbackNotice.unknownDetail), findsNothing);
    expect(find.text('账号无可用套餐，已使用自定义模型 · Hy4.1-flash'), findsOneWidget);

    await pumpHome(tester, account: accountWith('auth_failed'), lastModel: observedByok);
    expect(find.text(ZmoModelFallbackNotice.unknownDetail), findsNothing);
    expect(find.text('账号鉴权失败，已使用自定义模型 · Hy4.1-flash'), findsOneWidget);
  });

  testWidgets('提示条可关闭：当前状态不再显示，状态变化后重新显示', (WidgetTester tester) async {
    await pumpHome(tester, account: accountWith('no_plan'), lastModel: observedByok);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    final Finder close = find.byKey(const Key('home-model-fallback-close'));
    expect(close, findsOneWidget);
    expect(tester.getSize(close).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(close).height, greaterThanOrEqualTo(44));

    await tester.tap(close);
    await tester.pump();
    expect(find.byKey(const Key('home-model-fallback')), findsNothing);
    expect(find.text('账号无可用套餐，已使用自定义模型 · Hy4.1-flash'), findsNothing);

    // 状态变化：no_plan → unknown，提示条重新显示，并带 unknown 说明行。
    await pumpHome(tester, account: accountWith('unknown'), lastModel: observedByok);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    expect(find.text(ZmoModelFallbackNotice.unknownDetail), findsOneWidget);
    expect(find.byKey(const Key('home-model-fallback-close')), findsOneWidget);
  });

  testWidgets('unknown 关闭后仍为 unknown 不反复弹；变化为 no_plan 后重新显示', (WidgetTester tester) async {
    String planStatus = 'unknown';
    Future<Map<String, Object?>> authHandler(MethodCall call) async {
      return <String, Object?>{
        'state': 'idle',
        'signedIn': true,
        'accountLabel': '星辰远征客',
        'defaultModelId': 'GLM-5.4',
        'providerId': 'account:zai-start-plan',
        'accountActive': true,
        'planStatus': planStatus,
      };
    }

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      authHandler,
    );
    final FakeSessionRepository sessions = FakeSessionRepository();
    sessions.lastModelValue = observedByok;
    await tester.pumpWidget(
      ZCodeApp(
        key: UniqueKey(),
        engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        deviceCheckChannel: FakeDeviceChannel(factsValue: deviceFacts()),
        workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
        sessionRepository: sessions,
        initialLastModel: observedByok,
        appearanceController: AppearanceController(
          initialSettings: AppearanceSettings.defaults,
          lowEndProbe: () async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    await tester.tap(find.byKey(const Key('home-model-fallback-close')));
    await tester.pump();
    expect(find.byKey(const Key('home-model-fallback')), findsNothing);

    // 同一 App 会话内重查仍为 unknown：保持关闭，不反复弹。
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      'zmo/auth',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('authEvent', <String, Object?>{
          'event': 'state',
          'state': 'idle',
          'signedIn': true,
          'accountLabel': '星辰远征客',
          'defaultModelId': 'GLM-5.4',
          'providerId': 'account:zai-start-plan',
          'accountActive': true,
          'planStatus': 'unknown',
          'flowId': 0,
        }),
      ),
      (ByteData? _) {},
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-model-fallback')), findsNothing);

    // 状态变为 no_plan：重新显示。
    planStatus = 'no_plan';
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      'zmo/auth',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('authEvent', <String, Object?>{
          'event': 'state',
          'state': 'idle',
          'signedIn': true,
          'accountLabel': '星辰远征客',
          'defaultModelId': 'GLM-5.4',
          'providerId': 'account:zai-start-plan',
          'accountActive': true,
          'planStatus': 'no_plan',
          'flowId': 0,
        }),
      ),
      (ByteData? _) {},
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    expect(find.text('账号无可用套餐，已使用自定义模型 · Hy4.1-flash'), findsOneWidget);
  });

  testWidgets('前台触发 refreshPlan，权益事件回流后首页提示条更新', (WidgetTester tester) async {
    final List<String> calls = <String>[];
    String planStatus = 'no_plan';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async {
        calls.add(call.method);
        return <String, Object?>{...accountWith(planStatus), 'state': 'idle'};
      },
    );
    final FakeSessionRepository sessions = FakeSessionRepository();
    sessions.lastModelValue = observedByok;
    await tester.pumpWidget(
      ZCodeApp(
        key: UniqueKey(),
        engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        deviceCheckChannel: FakeDeviceChannel(factsValue: deviceFacts()),
        workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
        sessionRepository: sessions,
        initialLastModel: observedByok,
        appearanceController: AppearanceController(
          initialSettings: AppearanceSettings.defaults,
          lowEndProbe: () async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('账号无可用套餐，已使用自定义模型 · Hy4.1-flash'), findsOneWidget);

    // 回到前台：应触发一次权益重查（refreshPlan）。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(calls.where((String m) => m == 'refreshPlan'), isNotEmpty);

    // 原生权益重查结果经 flowId=0 的 state 事件回流（fd08749 兼容路径）。
    planStatus = 'unknown';
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      'zmo/auth',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('authEvent', <String, Object?>{
          'event': 'state',
          'state': 'idle',
          'signedIn': true,
          'accountLabel': '星辰远征客',
          'defaultModelId': 'GLM-5.4',
          'providerId': 'account:zai-start-plan',
          'accountActive': true,
          'planStatus': 'unknown',
          'flowId': 0,
        }),
      ),
      (ByteData? _) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('账号状态待确认，已使用自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.text(ZmoModelFallbackNotice.unknownDetail), findsOneWidget);
  });

  testWidgets('对话/设置/模型页关闭键行为与首页一致', (WidgetTester tester) async {
    // 对话页
    ZmoFallbackNoticeDismissal.instance.reset();
    final EffectiveModelStore chatStore = await newStore();
    addTearDown(chatStore.dispose);
    final ChatSession session = ChatSession(
      id: 'sess_close',
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      title: '会话',
      turnModel: const TurnModel(providerId: 'byok-developer-amd-com-cn', modelId: 'Hy4.1-flash'),
      blocks: <ChatBlock>[ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '你好')],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ChatPage(
          session: session,
          repository: LocalSessionRepository(store: MemorySessionStore()),
          engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
          transportFactory: FakeChatTransportFactory(),
          modelStore: chatStore,
          onOpenModel: () {},
          onRelogin: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-model-fallback')), findsOneWidget);
    expect(find.byKey(const Key('chat-model-fallback-close')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-model-fallback-close')));
    await tester.pump();
    expect(find.byKey(const Key('chat-model-fallback')), findsNothing);

    // 设置页
    ZmoFallbackNoticeDismissal.instance.reset();
    final EffectiveModelStore settingsStore = await newStore();
    addTearDown(settingsStore.dispose);
    final FakeSessionRepository settingsSessions = FakeSessionRepository();
    settingsSessions.lastModelValue = observedByok;
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ZmoAppearanceScope(
          controller: AppearanceController(
            initialSettings: AppearanceSettings.defaults,
            lowEndProbe: () async => false,
          ),
          child: SettingsPage(
            engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
            byokChannel: ByokChannel(),
            authBackend: AuthChannel(),
            sessionRepository: settingsSessions,
            modelStore: settingsStore,
            workspaceClient: FakeWorkspaceClient('/tmp/zmo-app'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-model-fallback')), findsOneWidget);
    expect(find.byKey(const Key('settings-model-fallback-close')), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings-model-fallback-close')));
    await tester.pump();
    expect(find.byKey(const Key('settings-model-fallback')), findsNothing);

    // 模型页
    ZmoFallbackNoticeDismissal.instance.reset();
    final EffectiveModelStore modelStore = await newStore();
    addTearDown(modelStore.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ModelSettingsPage(
          engineBridge: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
          authBackend: AuthChannel(),
          modelStore: modelStore,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model-fallback')), findsOneWidget);
    expect(find.byKey(const Key('model-fallback-close')), findsOneWidget);
    await tester.tap(find.byKey(const Key('model-fallback-close')));
    await tester.pump();
    expect(find.byKey(const Key('model-fallback')), findsNothing);
  });

  testWidgets('关闭后冷启动（新 App 实例）按当前 planStatus 重新显示提示条', (WidgetTester tester) async {
    await pumpHome(tester, account: accountWith('no_plan'), lastModel: observedByok);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    await tester.tap(find.byKey(const Key('home-model-fallback-close')));
    await tester.pump();
    expect(find.byKey(const Key('home-model-fallback')), findsNothing);

    // 冷启动：新 App 实例初始化时必须清空进程内关闭记忆，按当前状态重新显示。
    await pumpHome(tester, account: accountWith('no_plan'), lastModel: observedByok);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    expect(find.text('账号无可用套餐，已使用自定义模型 · Hy4.1-flash'), findsOneWidget);
  });
}
