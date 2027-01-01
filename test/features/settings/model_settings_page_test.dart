import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/model/effective_model_store.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/model_facts.dart';
import 'package:zcode_mobile/features/settings/model_settings_page.dart';

import '../../support/fakes.dart';

class _FakeEngineBridge implements EngineBridge {
  _FakeEngineBridge([
    this._initial = const EngineStatus(state: EngineState.ready, detail: '127.0.0.1:1'),
  ]);

  final EngineStatus _initial;
  late EngineStatus _status = _initial;
  final StreamController<EngineStatus> _controller = StreamController<EngineStatus>.broadcast();

  @override
  EngineStatus get status => _status;

  @override
  Stream<EngineStatus> get statusStream => _controller.stream;

  @override
  Future<EngineStatus> refresh() async => _status;

  @override
  Future<void> start() async {
    _status = _initial;
    _controller.add(_status);
  }

  @override
  Future<void> stop() async {
    _status = const EngineStatus(state: EngineState.stopped);
    _controller.add(_status);
  }
}

class _FakeAuthBackend implements AuthBackend {
  _FakeAuthBackend(this.value);

  final AuthStatus value;

  @override
  Stream<String> get stdout => const Stream<String>.empty();

  @override
  Stream<AuthStatus> get states => const Stream<AuthStatus>.empty();

  @override
  Future<void> start() async {}

  @override
  Future<String> startAndWaitForUrl() async => 'https://example.com/oauth';

  @override
  Future<void> cancel() async {}

  @override
  Future<AuthStatus> status() async => value;

  @override
  Future<bool> openBrowser(String url) async => true;

  @override
  Future<String> providerConfigPath() async => '/tmp/provider_config.json';
}

/// 可变观测源：用于验证回退出现→清除后账号卡能恢复。
class _MutableObservations implements ModelObservationSource {
  ModelObservation? value;

  @override
  Future<ModelObservation?> lastModel() async => value;

  @override
  Stream<ModelObservation?> get observations => const Stream<ModelObservation?>.empty();
}

void main() {
  const MethodChannel byok = MethodChannel('zmo/byok');

  Future<void> pumpSavePage(
    WidgetTester tester,
    FakeSessionRepository sessions,
    AuthStatus status,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final EffectiveModelStore store = EffectiveModelStore(
      observations: sessions,
      account: AuthAccountFactsSource(backend: _FakeAuthBackend(status)),
      registry: ByokRegistryFactsSource(),
    );
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ModelSettingsPage(
          engineBridge: _FakeEngineBridge(),
          authBackend: _FakeAuthBackend(status),
          sessionRepository: sessions,
          modelStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> fillAndSave(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField).at(0), 'https://api.example.com/v1');
    await tester.enterText(find.byType(TextField).at(1), 'sk-test-key');
    await tester.enterText(find.byType(TextField).at(2), 'Example Provider');
    await tester.enterText(find.byType(TextField).at(3), 'Hy4.1-flash');
    await tester.tap(find.text('添加'));
    await tester.pump();
    final Finder save = find.text('保存并生效');
    await tester.ensureVisible(save);
    await tester.tap(save);
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{
        if (call.method == 'status') ...<String, Object?>{
          'configured': true,
          'hasKey': true,
          'externalImport': false,
          'providerId': 'byok-developer-amd-com-cn',
          'providerName': 'developer.amd.com.cn',
          'apiType': 'openai-chat-completions',
          'baseUrl': 'https://developer.amd.com.cn/radeon/api/v1',
          'modelIds': <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
          'defaultModelId': 'Hy4.1-flash',
        },
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      null,
    );
  });

  Future<void> pumpPage(
    WidgetTester tester,
    AuthStatus status, {
    ModelObservation? observation,
    EngineBridge? engineBridge,
  }) async {
    final FakeSessionRepository sessions = FakeSessionRepository();
    sessions.lastModelValue = observation;
    final EffectiveModelStore store = EffectiveModelStore(
      observations: sessions,
      account: AuthAccountFactsSource(backend: _FakeAuthBackend(status)),
      registry: ByokRegistryFactsSource(),
      seed: observation,
    );
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ModelSettingsPage(
          engineBridge: engineBridge ?? _FakeEngineBridge(),
          authBackend: _FakeAuthBackend(status),
          modelStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('账号生效：账号卡、供应商与默认模型口径一致', (WidgetTester tester) async {
    await pumpPage(
      tester,
      const AuthStatus(
        state: AuthState.idle,
        signedIn: true,
        accountLabel: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
      // 账号真正生效只能来自可信回合观测（account provider），不是 provider_config。
      observation: const ModelObservation(
        providerId: 'account:zai-start-plan',
        modelId: 'GLM-5.4',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
      ),
    );

    expect(find.text('已登录：星辰远征客 · 默认 GLM-5.4'), findsOneWidget);
    // 已登录也必须有重新登录入口（zai 无 refresh token，401 后需要重登）。
    expect(find.text('重新登录'), findsOneWidget);
    expect(find.text('登录'), findsNothing);
    // 只展示账号身份，不暴露内部 provider id。
    expect(find.text('当前使用：账号 · GLM-5.4'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model-why-account')));
    await tester.pumpAndSettle();
    expect(find.text('模型配置：Z-mo 账号生效'), findsOneWidget);
    expect(find.textContaining('account:zai-start-plan'), findsNothing);
    expect(find.text('自定义模型：Hy4.1-flash、Qwen3.8-Flash-Next'), findsOneWidget);
    expect(find.text('默认：GLM-5.4'), findsOneWidget);
    // BYOK 列表不能挂「默认模型」标签（账号生效时默认以 provider_config 为准）。
    expect(find.text('默认模型'), findsNothing);
    // 供应商行不能再显示成 BYOK 的 developer.amd.com.cn。
    expect(find.text('供应商：developer.amd.com.cn'), findsNothing);
  });

  testWidgets('账号未生效：模型配置卡与默认标记都指向 BYOK 实际模型', (WidgetTester tester) async {
    await pumpPage(
      tester,
      const AuthStatus(
        state: AuthState.idle,
        signedIn: true,
        accountLabel: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
      observation: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );

    expect(find.text('当前使用：自定义模型 · Hy4.1-flash'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model-why-account')));
    await tester.pumpAndSettle();
    expect(find.text('模型配置：自定义模型生效'), findsOneWidget);
    expect(find.text('默认：Hy4.1-flash（账号默认 GLM-5.4 未生效）'), findsOneWidget);
    expect(find.byKey(const Key('model-fallback')), findsOneWidget);
    expect(find.textContaining('账号状态待确认'), findsOneWidget);
    expect(find.byKey(const Key('model-switch')), findsOneWidget);
    expect(find.byKey(const Key('model-relogin')), findsOneWidget);
    expect(find.text('已登录：星辰远征客 · 账号当前未生效（已回退到自定义模型）'), findsOneWidget);
    // BYOK 列表的默认标记跟实际模型走，不再挂账号的 GLM。
    await tester.drag(find.byType(ListView), const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(find.text('默认模型'), findsOneWidget);
    expect(find.text('当前使用：账号 · GLM-5.4'), findsNothing);
  });

  testWidgets('回退清除后账号卡恢复账号文案（true→false）', (WidgetTester tester) async {
    final _MutableObservations observations = _MutableObservations()
      ..value = const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      );
    const AuthStatus status = AuthStatus(
      state: AuthState.idle,
      signedIn: true,
      accountLabel: '星辰远征客',
      defaultModelId: 'GLM-5.4',
      providerId: 'account:zai-start-plan',
      accountActive: true,
    );
    final EffectiveModelStore store = EffectiveModelStore(
      observations: observations,
      account: AuthAccountFactsSource(backend: _FakeAuthBackend(status)),
      registry: ByokRegistryFactsSource(),
      seed: observations.value,
    );
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ModelSettingsPage(
          engineBridge: _FakeEngineBridge(),
          authBackend: _FakeAuthBackend(status),
          modelStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已登录：星辰远征客 · 账号当前未生效（已回退到自定义模型）'), findsOneWidget);
    expect(find.byKey(const Key('model-fallback')), findsOneWidget);

    // 回退事实消失（例如新一轮回合落回账号）：账号卡必须恢复，不能卡在回退文案。
    observations.value = const ModelObservation(
      providerId: 'account:zai-start-plan',
      modelId: 'GLM-5.4',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
    );
    await store.refresh();
    await tester.pumpAndSettle();

    expect(find.text('已登录：星辰远征客 · 默认 GLM-5.4'), findsOneWidget);
    expect(find.text('已登录：星辰远征客 · 账号当前未生效（已回退到自定义模型）'), findsNothing);
    expect(find.byKey(const Key('model-fallback')), findsNothing);
    await tester.tap(find.byKey(const Key('model-why-account')));
    await tester.pumpAndSettle();
    expect(find.text('模型配置：Z-mo 账号生效'), findsOneWidget);
  });

  testWidgets('首次配置 BYOK：按保存后的 provider/model 记录 userSelected', (WidgetTester tester) async {
    bool saved = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async {
        switch (call.method) {
          case 'status':
            return saved
                ? <String, Object?>{
                    'configured': true,
                    'hasKey': true,
                    'externalImport': false,
                    'providerId': 'byok-example-provider',
                    'defaultModelId': 'Hy4.1-flash',
                    'modelIds': <String>['Hy4.1-flash'],
                  }
                : <String, Object?>{'configured': false};
          case 'loadKey':
            return null;
          case 'writeConfig':
            saved = true;
            return <String, Object?>{'path': '/tmp/provider_config.json'};
          default:
            return null;
        }
      },
    );
    final FakeSessionRepository sessions = FakeSessionRepository();
    await pumpSavePage(
      tester,
      sessions,
      const AuthStatus(state: AuthState.idle, signedIn: true, accountLabel: '星辰远征客'),
    );

    await fillAndSave(tester);

    expect(saved, isTrue);
    final ModelObservation? recorded = sessions.lastModelValue;
    expect(recorded, isNotNull, reason: '保存后必须记录选择来源');
    expect(recorded!.selectionSource, ModelSelectionSource.userSelected);
    expect(recorded.providerId, 'byok-example-provider');
    expect(recorded.modelId, 'Hy4.1-flash');
  });

  testWidgets('状态读取失败：仍按本次保存值记录，不用旧账号 providerId', (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async {
        switch (call.method) {
          case 'status':
            throw PlatformException(code: 'status_failed');
          case 'loadKey':
            return null;
          case 'writeConfig':
            return <String, Object?>{'path': '/tmp/provider_config.json'};
          default:
            return null;
        }
      },
    );
    final FakeSessionRepository sessions = FakeSessionRepository();
    await pumpSavePage(
      tester,
      sessions,
      const AuthStatus(
        state: AuthState.idle,
        signedIn: true,
        accountLabel: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
    );

    await fillAndSave(tester);

    final ModelObservation? recorded = sessions.lastModelValue;
    expect(recorded, isNotNull, reason: '保存值可用时必须记录');
    expect(recorded!.selectionSource, ModelSelectionSource.userSelected);
    expect(recorded.providerId, 'byok-example-provider');
    expect(recorded.modelId, 'Hy4.1-flash');
    expect(recorded.providerId, isNot('account:zai-start-plan'));
  });

  testWidgets('账号切 BYOK：不使用保存前的旧账号 providerId', (WidgetTester tester) async {
    bool saved = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async {
        switch (call.method) {
          case 'status':
            return saved
                ? <String, Object?>{
                    'configured': true,
                    'hasKey': true,
                    'externalImport': false,
                    'providerId': 'byok-example-provider',
                    'defaultModelId': 'Hy4.1-flash',
                    'modelIds': <String>['Hy4.1-flash'],
                  }
                : <String, Object?>{
                    'configured': false,
                    'providerId': 'account:zai-start-plan',
                    'defaultModelId': 'GLM-5.4',
                  };
          case 'loadKey':
            return null;
          case 'writeConfig':
            saved = true;
            return <String, Object?>{'path': '/tmp/provider_config.json'};
          default:
            return null;
        }
      },
    );
    final FakeSessionRepository sessions = FakeSessionRepository();
    await pumpSavePage(
      tester,
      sessions,
      const AuthStatus(
        state: AuthState.idle,
        signedIn: true,
        accountLabel: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
    );

    await fillAndSave(tester);

    final ModelObservation? recorded = sessions.lastModelValue;
    expect(recorded, isNotNull);
    expect(recorded!.selectionSource, ModelSelectionSource.userSelected);
    expect(recorded.providerId, 'byok-example-provider');
    expect(recorded.requestedProviderId, 'byok-example-provider');
    expect(recorded.providerId, isNot('account:zai-start-plan'));
  });

  testWidgets('无凭据：显示未登录', (WidgetTester tester) async {
    await pumpPage(tester, const AuthStatus(state: AuthState.idle));

    expect(find.text('未登录（可登录 Z-mo 账号，默认使用账号模型）'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
  });

  testWidgets('凭据读取失败：显示失败原因，不误判为未登录', (WidgetTester tester) async {
    await pumpPage(
      tester,
      const AuthStatus(state: AuthState.idle, accountError: '凭据解析失败：IllegalArgumentException'),
    );

    expect(find.text('账号状态读取失败：凭据解析失败：IllegalArgumentException'), findsOneWidget);
    expect(find.text('未登录（可登录 Z-mo 账号，默认使用账号模型）'), findsNothing);
  });
  testWidgets('模型页不出现开发待办句与圆点提示，账号说明收进可展开详情', (WidgetTester tester) async {
    await pumpPage(
      tester,
      const AuthStatus(
        state: AuthState.idle,
        signedIn: true,
        accountLabel: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
      observation: const ModelObservation(
        providerId: 'account:zai-start-plan',
        modelId: 'GLM-5.4',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
      ),
    );
    expect(find.textContaining('退出登录的完整清理在后续批次'), findsNothing);
    expect(find.textContaining('点左侧圆点切换默认模型'), findsNothing);
    expect(find.byKey(const Key('model-why-account')), findsOneWidget);
    expect(find.text('模型配置：Z-mo 账号生效'), findsNothing);
    await tester.tap(find.byKey(const Key('model-why-account')));
    await tester.pumpAndSettle();
    expect(find.text('模型配置：Z-mo 账号生效'), findsOneWidget);
  });
  testWidgets('模型页引擎状态不平铺 host:port · vX 技术细节', (WidgetTester tester) async {
    await pumpPage(
      tester,
      const AuthStatus(state: AuthState.idle),
      engineBridge: _FakeEngineBridge(
        const EngineStatus(
          state: EngineState.ready,
          detail: '127.0.0.1:34883 · v4.2.0',
          port: 34883,
        ),
      ),
    );
    expect(find.textContaining('127.0.0.1'), findsNothing);
    expect(find.textContaining('v4.2.0'), findsNothing);
    expect(find.textContaining('引擎运行中'), findsWidgets);
  });
}
