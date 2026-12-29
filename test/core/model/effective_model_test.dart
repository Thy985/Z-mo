import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/core/model/effective_model.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';

const AccountFacts _signedIn = AccountFacts(
  signedIn: true,
  label: '星辰远征客',
  defaultModelId: 'GLM-5.4',
  providerId: 'account:zai-start-plan',
  accountActive: true,
);

const RegistryFacts _byok = RegistryFacts(
  configured: true,
  providerId: 'byok-developer-amd-com-cn',
  modelIds: <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
  defaultModelId: 'Hy4.1-flash',
);

const ModelObservation _byokTurn = ModelObservation(
  providerId: 'byok-developer-amd-com-cn',
  modelId: 'Hy4.1-flash',
  requestedProviderId: 'account:zai-start-plan',
  requestedModelId: 'GLM-5.4',
  registryFallback: true,
);

void main() {
  test('真实回合跑在 BYOK：模型显示 BYOK，并按待确认口径提示', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: _signedIn,
      registry: _byok,
      observation: _byokTurn,
    );

    expect(model.freshness, ModelFreshness.observed);
    expect(model.source, ModelSource.byok);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.fallback, isTrue);
    expect(model.fallbackNotice, '账号状态待确认，已使用 BYOK · Hy4.1-flash');
    expect(model.accountNote, '已登录：星辰远征客 · 账号当前未生效（已回退 BYOK）');
    expect(model.configTitle, '模型配置：BYOK 生效');
    expect(model.currentLine, '当前使用：BYOK · Hy4.1-flash');
    expect(model.defaultLine, '默认：Hy4.1-flash（账号默认 GLM-5.4 未生效）');
  });

  test('账号权益分层：no_plan / auth_failed / active / unknown 文案各不相同', () {
    EffectiveModel withPlan(AccountPlanStatus status) => resolveEffectiveModel(
      account: AccountFacts(
        signedIn: true,
        label: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
        planStatus: status,
      ),
      registry: _byok,
      observation: _byokTurn,
    );

    expect(
      withPlan(AccountPlanStatus.noPlan).fallbackNotice,
      '账号无可用套餐，已使用 BYOK · Hy4.1-flash',
    );
    expect(
      withPlan(AccountPlanStatus.authFailed).fallbackNotice,
      '账号鉴权失败，已使用 BYOK · Hy4.1-flash',
    );
    expect(
      withPlan(AccountPlanStatus.unknown).fallbackNotice,
      '账号状态待确认，已使用 BYOK · Hy4.1-flash',
    );
    // active 但这一轮实际仍落在 BYOK：只说明账号模型未生效，不说「无套餐」。
    expect(
      withPlan(AccountPlanStatus.active).fallbackNotice,
      '账号模型未生效，已使用 BYOK · Hy4.1-flash',
    );
  });

  test('账号权益 active 且默认指向账号：冷启动无回合也显示账号模型，不误标 BYOK', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: const AccountFacts(
        signedIn: true,
        label: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
        planStatus: AccountPlanStatus.active,
      ),
      registry: _byok,
    );

    expect(model.freshness, ModelFreshness.registryOnly);
    expect(model.source, ModelSource.account);
    expect(model.chipLabel, '账号 · GLM-5.4');
    expect(model.fallback, isFalse);
    expect(model.fallbackNotice, isNull);
    expect(model.planStatus, AccountPlanStatus.active);
  });

  test('账号权益未知且字段缺失：保持 unknown，不猜成无可用套餐', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: const AccountFacts(
        signedIn: true,
        label: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
      registry: _byok,
    );

    expect(model.fallback, isTrue);
    expect(model.planStatus, AccountPlanStatus.unknown);
    expect(model.fallbackNotice, '账号状态待确认，已使用 BYOK · Hy4.1-flash');
  });

  test('引擎明确 registryFallback：读不到 BYOK 配置时也提示回退', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: _signedIn,
      observation: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );

    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.fallback, isTrue);
    expect(model.fallbackNotice, '账号状态待确认，已使用 BYOK · Hy4.1-flash');
  });

  test('账号模型真的生效：账号优先，不给回退提示', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: _signedIn,
      registry: _byok,
      observation: const ModelObservation(
        providerId: 'account:zai-start-plan',
        modelId: 'GLM-5.4',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
      ),
    );

    expect(model.source, ModelSource.account);
    expect(model.chipLabel, '账号 · GLM-5.4');
    expect(model.fallbackNotice, isNull);
    expect(model.configTitle, '模型配置：ZCode 账号生效');
    expect(model.defaultLine, '默认：GLM-5.4');
  });

  test('用户主动选择 BYOK：不当成账号不可用', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: _signedIn,
      registry: _byok,
      observation: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'byok-developer-amd-com-cn',
        requestedModelId: 'Hy4.1-flash',
        selectionSource: ModelSelectionSource.userSelected,
      ),
    );

    expect(model.source, ModelSource.byok);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.fallback, isFalse);
    expect(model.fallbackNotice, isNull);
  });

  test('实际是 BYOK 但来源不是显式选择：仍按回退提示（旧数据保守判定）', () {
    for (final ModelSelectionSource source in <ModelSelectionSource>[
      ModelSelectionSource.unknown,
      ModelSelectionSource.fallback,
      ModelSelectionSource.accountDefault,
    ]) {
      final EffectiveModel model = resolveEffectiveModel(
        account: _signedIn,
        registry: _byok,
        observation: ModelObservation(
          providerId: 'byok-developer-amd-com-cn',
          modelId: 'Hy4.1-flash',
          requestedProviderId: 'account:zai-start-plan',
          requestedModelId: 'GLM-5.4',
          selectionSource: source,
        ),
      );
      expect(model.fallback, isTrue, reason: '$source 不得当作主动选择 BYOK');
      expect(model.fallbackNotice, contains('已使用 BYOK'));
    }
  });

  test('Registry 重建混入账号默认 GLM-5.4：BYOK 行仍显示 BYOK 真实 modelId', () {
    const RegistryFacts polluted = RegistryFacts(
      configured: true,
      providerId: 'account:zai-start-plan',
      defaultModelId: 'GLM-5.4',
      modelIds: <String>['Hy4.1-flash'],
    );

    final EffectiveModel registryOnly = resolveEffectiveModel(
      account: _signedIn,
      registry: polluted,
    );
    expect(registryOnly.chipLabel, 'BYOK · Hy4.1-flash');
    expect(registryOnly.modelId, 'Hy4.1-flash');
    expect(registryOnly.fallback, isTrue);

    // 观测里也混进了 GLM-5.4：模型行仍必须落在 BYOK 的真实模型上。
    final EffectiveModel observed = resolveEffectiveModel(
      account: _signedIn,
      registry: polluted,
      observation: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'GLM-5.4',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        selectionSource: ModelSelectionSource.fallback,
      ),
    );
    expect(observed.chipLabel, 'BYOK · Hy4.1-flash');
    expect(observed.modelId, isNot('GLM-5.4'));
  });

  test('没有观测但 BYOK 已配置：保守显示 BYOK 并提示回退，不显示账号模型', () {
    final EffectiveModel model = resolveEffectiveModel(account: _signedIn, registry: _byok);

    expect(model.freshness, ModelFreshness.registryOnly);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.chipLabel, isNot('账号 · GLM-5.4'));
    expect(model.fallback, isTrue);
    expect(model.fallbackNotice, contains('已使用 BYOK · Hy4.1-flash'));
  });

  test('没有观测且没有 BYOK：只能按账号默认展示，不伪造回退', () {
    final EffectiveModel model = resolveEffectiveModel(account: _signedIn);

    expect(model.freshness, ModelFreshness.registryOnly);
    expect(model.chipLabel, '账号 · GLM-5.4');
    expect(model.fallbackNotice, isNull);
  });

  test('没有观测但账号默认已切到 BYOK：已登录但未生效，必须表达回退', () {
    const AccountFacts switched = AccountFacts(
      signedIn: true,
      label: '星辰远征客',
      defaultModelId: 'Hy4.1-flash',
      providerId: 'byok-developer-amd-com-cn',
      accountActive: false,
    );
    final EffectiveModel model = resolveEffectiveModel(account: switched, registry: _byok);

    expect(model.freshness, ModelFreshness.registryOnly);
    expect(model.source, ModelSource.byok);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.fallback, isTrue);
    expect(model.fallbackNotice, contains('已使用 BYOK · Hy4.1-flash'));
  });

  test('账号凭据读取失败：明确报错，不用 BYOK 冒充账号模型', () {
    const AccountFacts broken = AccountFacts(
      readError: '凭据解析失败：IllegalArgumentException',
    );
    final EffectiveModel model = resolveEffectiveModel(account: broken, registry: _byok);

    expect(model.chipLabel, '账号状态读取失败');
    expect(model.fallbackNotice, isNull);
  });

  test('只有 BYOK 配置、没有账号：显示 BYOK', () {
    final EffectiveModel model = resolveEffectiveModel(registry: _byok);

    expect(model.source, ModelSource.byok);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.fallback, isFalse);
  });

  test('缺字段的 v1 观测（needsRefresh）：标记 stale，由账号/registry 重新裁决', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: const AccountFacts(
        signedIn: true,
        label: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: false,
      ),
      registry: _byok,
      observation: ModelObservation.unknown,
    );

    expect(model.freshness, ModelFreshness.stale);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.chipLabel, isNot('账号 · GLM-5.4'), reason: '不许默认账号模型');
    expect(model.fallback, isTrue, reason: '不许默认 fallback=false');
  });

  test('都没有配置：不伪造模型名', () {
    final EffectiveModel model = resolveEffectiveModel();

    expect(model.chipLabel, '未配置模型');
    expect(model.fallbackNotice, isNull);
  });
}
