import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/core/model/effective_model.dart';
import 'package:zcode_mobile/core/model/effective_model_store.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/settings/model_facts.dart';

import '../../support/fakes.dart';

/// 账号事实端口替身：用事件流验证「订阅账号状态 → 只触发 refresh」。
class _AccountSource implements AccountFactsSource {
  AccountFacts facts = const AccountFacts();
  final StreamController<AccountFacts> _events = StreamController<AccountFacts>.broadcast();
  int reads = 0;

  @override
  Stream<AccountFacts> get changes => _events.stream;

  @override
  Future<AccountFacts> read() async {
    reads += 1;
    return facts;
  }

  void emit(AccountFacts next) {
    facts = next;
    _events.add(next);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel auth = MethodChannel('zmo/auth');
  const MethodChannel byok = MethodChannel('zmo/byok');

  Map<String, Object?> signedIn() => <String, Object?>{
    'state': 'idle',
    'signedIn': true,
    'accountLabel': '星辰远征客',
    'defaultModelId': 'GLM-5.4',
    'providerId': 'account:zai-start-plan',
    'accountActive': true,
  };

  Map<String, Object?> byokConfigured() => <String, Object?>{
    'configured': true,
    'hasKey': true,
    'externalImport': false,
    'providerId': 'byok-developer-amd-com-cn',
    'providerName': 'developer.amd.com.cn',
    'defaultModelId': 'Hy4.1-flash',
    'modelIds': <String>['Hy4.1-flash'],
  };

  void mockChannels({
    Map<String, Object?>? account,
    Object? byokValue,
    bool byokThrows = false,
  }) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => account ?? <String, Object?>{'state': 'idle'},
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async {
        if (byokThrows) throw PlatformException(code: 'byok_failed');
        return byokValue ?? <String, Object?>{'configured': false};
      },
    );
  }

  tearDown(() {
    for (final MethodChannel channel in <MethodChannel>[auth, byok]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    }
  });

  test('真实观测变化自动驱动同一 store：已登录 + BYOK 实际生效 = 回退', () async {
    mockChannels(account: signedIn(), byokValue: byokConfigured());
    final LocalSessionRepository repository = LocalSessionRepository(
      store: MemorySessionStore(),
    );
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();
    // 冷启动没有任何可信观测：已登录 + BYOK 已配置 → 保守显示 BYOK + 回退提示。
    expect(store.value.freshness, ModelFreshness.registryOnly);
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(store.value.fallback, isTrue);

    // 真实回合观测经仓库单写者落盘，store 只靠订阅刷新，不需要页面自己裁决。
    await repository.saveModelObservation(
      const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );
    await store.refresh();
    expect(store.value.freshness, ModelFreshness.observed);
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(store.value.fallback, isTrue);
    expect(store.value.fallbackNotice, contains('已使用 BYOK · Hy4.1-flash'));
  });

  test('engine 就绪触发 refresh：账号通道后到也能补上回退态', () async {
    mockChannels(account: <String, Object?>{'state': 'idle'}, byokThrows: true);
    final LocalSessionRepository repository = LocalSessionRepository(
      store: MemorySessionStore(),
    );
    await repository.saveModelObservation(
      const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );
    final FakeEngineBridge engine = FakeEngineBridge(
      const EngineStatus(state: EngineState.starting),
    );
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
      engine: engine,
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();
    expect(store.value.fallback, isFalse, reason: '账号未登录时没有「账号失效」可言');

    mockChannels(account: signedIn(), byokThrows: true);
    engine.emit(const EngineStatus(state: EngineState.ready));
    await Future<void>.delayed(Duration.zero);
    await store.refresh();
    expect(store.value.fallback, isTrue);
    expect(store.value.accountLabel, '星辰远征客');
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
  });

  test('未登录配 BYOK：新会话来源只能是 unknown，登录后必须提示回退', () async {
    mockChannels(account: <String, Object?>{'state': 'idle'}, byokValue: byokConfigured());
    final LocalSessionRepository repository = LocalSessionRepository(
      store: MemorySessionStore(),
    );
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();

    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(store.value.selectionSource, ModelSelectionSource.unknown);
    final TurnModel turnModel = sessionTurnModelFor(store.value);
    expect(turnModel.selectionSource, ModelSelectionSource.unknown);
    expect(
      turnModel.selectionSource,
      isNot(ModelSelectionSource.userSelected),
      reason: '未登录的 BYOK 不能推断成用户显式选择',
    );

    // 之后登录账号但未生效：真实回合仍是 BYOK（来源 unknown）。
    await repository.saveModelObservation(
      ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: turnModel.requestedProviderId,
        requestedModelId: turnModel.requestedModelId,
        selectionSource: ModelSelectionSource.unknown,
      ),
    );
    mockChannels(account: signedIn(), byokValue: byokConfigured());
    await store.refresh();

    expect(store.value.fallback, isTrue);
    expect(store.value.fallbackNotice, contains('已使用 BYOK · Hy4.1-flash'));
    expect(store.value.accountNote, contains('账号当前未生效'));
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
  });

  test('v1 旧记录：store 标 stale 并重新裁决，不默认账号模型', () async {
    mockChannels(
      account: <String, Object?>{
        'state': 'idle',
        'signedIn': true,
        'accountLabel': '星辰远征客',
        'defaultModelId': 'Hy4.1-flash',
        'providerId': 'byok-developer-amd-com-cn',
        'accountActive': false,
      },
      byokValue: byokConfigured(),
    );
    final MemorySessionStore raw = MemorySessionStore(
      jsonEncode(<String, Object?>{
        'version': 1,
        'lastModel': <String, Object?>{
          'providerId': 'byok-developer-amd-com-cn',
          'modelId': 'Hy4.1-flash',
        },
        'sessions': <Object?>[],
      }),
    );
    final LocalSessionRepository repository = LocalSessionRepository(store: raw);
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();

    expect(store.value.freshness, ModelFreshness.stale);
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(store.value.chipLabel, isNot('账号 · Hy4.1-flash'));
    expect(store.value.fallback, isTrue, reason: 'v1 缺字段不得默认 fallback=false');
  });

  test('账号状态事件只触发 refresh：登录后无需页面重读也补上回退提示', () async {
    final _AccountSource account = _AccountSource();
    final LocalSessionRepository repository = LocalSessionRepository(
      store: MemorySessionStore(),
    );
    await repository.saveModelObservation(
      const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: account,
      registry: ByokRegistryFactsSource(),
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();
    expect(store.value.fallback, isFalse, reason: '未登录时不提示账号失效');

    // 登录成功事件到达：store 自行 refresh 成「已登录但账号未生效」。
    account.emit(
      const AccountFacts(
        signedIn: true,
        label: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await store.refresh();
    expect(store.value.fallback, isTrue);
    expect(store.value.accountSignedIn, isTrue);
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(account.reads, greaterThanOrEqualTo(2));
  });

  test('v2 旧观测缺 selectionSource 且实际 BYOK：迁移后仍提示回退', () async {
    mockChannels(account: signedIn(), byokValue: byokConfigured());
    final MemorySessionStore raw = MemorySessionStore(
      jsonEncode(<String, Object?>{
        'version': 2,
        // 真机 96fc230 的持久化形态：requested 也成了 byok、registryFallback=false。
        'modelObservation': <String, Object?>{
          'providerId': 'byok-developer-amd-com-cn',
          'modelId': 'Hy4.1-flash',
          'requestedProviderId': 'byok-developer-amd-com-cn',
          'requestedModelId': 'Hy4.1-flash',
          'observedAt': '2026-08-22T09:00:00.000',
        },
        'sessions': <Object?>[],
      }),
    );
    final LocalSessionRepository repository = LocalSessionRepository(store: raw);
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
      seed: await repository.lastModel(),
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();

    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(store.value.fallback, isTrue, reason: '缺 selectionSource 不得当作用户主动选择');
    expect((await repository.lastModel())!.selectionSource, ModelSelectionSource.fallback);
  });

  test('显式 userSelected 清除回退；切回账号默认（清除观测）后回退恢复', () async {
    mockChannels(account: signedIn(), byokValue: byokConfigured());
    final MemorySessionStore raw = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: raw);
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
    );
    addTearDown(store.dispose);
    store.start();

    await repository.saveModelObservation(
      const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
        selectionSource: ModelSelectionSource.fallback,
      ),
    );
    await store.refresh();
    expect(store.value.fallback, isTrue);

    // 模型页显式选 BYOK：来源 userSelected，回退提示消失。
    await repository.saveModelObservation(
      const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'byok-developer-amd-com-cn',
        requestedModelId: 'Hy4.1-flash',
        selectionSource: ModelSelectionSource.userSelected,
      ),
    );
    await store.refresh();
    expect(store.value.fallback, isFalse);
    expect(store.value.fallbackNotice, isNull);

    // 切回账号默认：清掉「用户选了 BYOK」的事实，按账号/registry 重新裁决 → 回退恢复。
    await repository.saveModelObservation(null);
    await store.refresh();
    expect(store.value.freshness, ModelFreshness.registryOnly);
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(store.value.fallback, isTrue);
    expect(store.value.fallbackNotice, isNotNull);
  });

  test('seed 只服务首帧，refresh 覆盖为账号裁决结果', () async {
    mockChannels(account: signedIn(), byokValue: byokConfigured());
    final LocalSessionRepository repository = LocalSessionRepository(
      store: MemorySessionStore(),
    );
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
      seed: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        registryFallback: true,
      ),
    );
    addTearDown(store.dispose);
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(store.value.fallback, isTrue);

    await store.refresh();
    // 持久化观测为空：按保守规则重新裁决（BYOK 已配置 → BYOK + 回退）。
    expect(store.value.freshness, ModelFreshness.registryOnly);
    expect(store.value.chipLabel, 'BYOK · Hy4.1-flash');
    expect(store.value.fallback, isTrue);
  });

  test('planStatus 由原生事实进入 store，并按状态切换提示文案', () async {
    Map<String, Object?> accountWithPlan(String planStatus) => <String, Object?>{
      ...signedIn(),
      'planStatus': planStatus,
    };
    final LocalSessionRepository repository = LocalSessionRepository(
      store: MemorySessionStore(),
    );
    await repository.saveModelObservation(
      const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );

    mockChannels(account: accountWithPlan('no_plan'), byokValue: byokConfigured());
    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();

    expect(store.value.planStatus, AccountPlanStatus.noPlan);
    expect(store.value.fallbackNotice, '账号无可用套餐，已使用 BYOK · Hy4.1-flash');

    mockChannels(account: accountWithPlan('unknown'), byokValue: byokConfigured());
    await store.refresh();
    expect(store.value.planStatus, AccountPlanStatus.unknown);
    expect(store.value.fallbackNotice, '账号状态待确认，已使用 BYOK · Hy4.1-flash');

    mockChannels(account: accountWithPlan('auth_failed'), byokValue: byokConfigured());
    await store.refresh();
    expect(store.value.planStatus, AccountPlanStatus.authFailed);
    expect(store.value.fallbackNotice, '账号鉴权失败，已使用 BYOK · Hy4.1-flash');
  });

  test('v1 迁移 + 账号 active：按账号重新裁决，不继续误标 BYOK', () async {
    mockChannels(
      account: <String, Object?>{...signedIn(), 'planStatus': 'active'},
      byokValue: byokConfigured(),
    );
    final MemorySessionStore raw = MemorySessionStore(
      jsonEncode(<String, Object?>{
        'version': 1,
        'lastModel': <String, Object?>{
          'providerId': 'byok-developer-amd-com-cn',
          'modelId': 'Hy4.1-flash',
        },
        'sessions': <Object?>[],
      }),
    );
    final LocalSessionRepository repository = LocalSessionRepository(store: raw);
    final ModelObservation? seeded = await repository.lastModel();
    expect(seeded!.needsRefresh, isTrue);

    final EffectiveModelStore store = EffectiveModelStore(
      observations: repository,
      account: AuthAccountFactsSource(),
      registry: ByokRegistryFactsSource(),
      seed: seeded,
    );
    addTearDown(store.dispose);
    store.start();
    await store.refresh();

    expect(store.value.freshness, ModelFreshness.stale);
    expect(store.value.planStatus, AccountPlanStatus.active);
    expect(store.value.source, ModelSource.account);
    expect(store.value.chipLabel, '账号 · GLM-5.4');
    expect(store.value.fallback, isFalse);
    expect(store.value.fallbackNotice, isNull);
  });
}
