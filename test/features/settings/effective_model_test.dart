import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/byok_channel.dart';
import 'package:zcode_mobile/features/settings/effective_model.dart';

const AuthStatus _signedIn = AuthStatus(
  state: AuthState.idle,
  signedIn: true,
  accountLabel: '星辰远征客',
  defaultModelId: 'GLM-5.4',
  providerId: 'account:zai-start-plan',
  accountActive: true,
);

const ByokStatus _byok = ByokStatus(
  configured: true,
  hasKey: true,
  externalImport: false,
  providerId: 'byok-developer-amd-com-cn',
  providerName: 'developer.amd.com.cn',
  modelIds: <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
  defaultModelId: 'Hy4.1-flash',
);

void main() {
  test('真实回合跑在 BYOK：模型显示 BYOK，并给出账号不可用提示', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: _signedIn,
      byok: _byok,
      actualModelId: 'Hy4.1-flash',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
    );

    expect(model.observed, isTrue);
    expect(model.source, ModelSource.byok);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.fallback, isTrue);
    expect(
      model.fallbackNotice,
      'ZCode 账号当前不可用（无可用套餐/未授权），已使用 BYOK · Hy4.1-flash',
    );
    expect(model.accountNote, '已登录：星辰远征客 · 账号当前未生效（已回退 BYOK）');
    expect(model.configTitle, '模型配置：BYOK 生效');
    expect(model.currentLine, '当前使用：BYOK · Hy4.1-flash');
    expect(model.defaultLine, '默认：Hy4.1-flash（账号默认 GLM-5.4 未生效）');
  });

  test('引擎明确 registryFallback：读不到 BYOK 配置时也提示回退', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: _signedIn,
      actualProviderId: 'byok-developer-amd-com-cn',
      actualModelId: 'Hy4.1-flash',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
      fallbackReported: true,
    );

    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.fallback, isTrue);
    expect(
      model.fallbackNotice,
      'ZCode 账号当前不可用（无可用套餐/未授权），已使用 BYOK · Hy4.1-flash',
    );
  });

  test('账号模型真的生效：账号优先，不给回退提示', () {
    final EffectiveModel model = resolveEffectiveModel(
      account: _signedIn,
      byok: _byok,
      actualModelId: 'GLM-5.4',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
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
      byok: _byok,
      actualModelId: 'Hy4.1-flash',
      requestedProviderId: 'byok-developer-amd-com-cn',
      requestedModelId: 'Hy4.1-flash',
    );

    expect(model.source, ModelSource.byok);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
    expect(model.fallback, isFalse);
    expect(model.fallbackNotice, isNull);
  });

  test('没有真实回合：账号默认指向账号时显示账号', () {
    final EffectiveModel model = resolveEffectiveModel(account: _signedIn, byok: _byok);

    expect(model.observed, isFalse);
    expect(model.chipLabel, '账号 · GLM-5.4');
    expect(model.fallbackNotice, isNull);
  });

  test('没有真实回合且账号默认已切到 BYOK：显示 BYOK', () {
    const AuthStatus switched = AuthStatus(
      state: AuthState.idle,
      signedIn: true,
      accountLabel: '星辰远征客',
      defaultModelId: 'Hy4.1-flash',
      providerId: 'byok-developer-amd-com-cn',
      accountActive: false,
    );
    final EffectiveModel model = resolveEffectiveModel(account: switched, byok: _byok);

    expect(model.source, ModelSource.byok);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
  });

  test('账号凭据读取失败：明确报错，不用 BYOK 冒充账号模型', () {
    const AuthStatus broken = AuthStatus(
      state: AuthState.idle,
      accountError: '凭据解析失败：IllegalArgumentException',
    );
    final EffectiveModel model = resolveEffectiveModel(account: broken, byok: _byok);

    expect(model.chipLabel, '账号状态读取失败');
    expect(model.fallbackNotice, isNull);
  });

  test('只有 BYOK 配置、没有账号：显示 BYOK', () {
    final EffectiveModel model = resolveEffectiveModel(byok: _byok);

    expect(model.source, ModelSource.byok);
    expect(model.chipLabel, 'BYOK · Hy4.1-flash');
  });

  test('都没有配置：不伪造模型名', () {
    final EffectiveModel model = resolveEffectiveModel();

    expect(model.chipLabel, '未配置模型');
    expect(model.fallbackNotice, isNull);
  });
}
