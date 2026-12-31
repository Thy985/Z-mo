import 'package:flutter/foundation.dart';

import 'model_observation.dart';

/// 模型来源：真实回合落在账号 Provider、BYOK Provider，或暂时无法判定。
enum ModelSource { account, byok, unknown }

/// 账号权益事实：来自官方落盘文件（`model-providers.json` / `provider_config.json`），
/// 不请求任何非官方网络端点。
///
/// - [active]：账号 Provider 已启用且没有禁用原因；
/// - [noPlan]：官方明确报告 `coding_plan_not_entitled`；
/// - [authFailed]：鉴权失败或凭据不可用；
/// - [unknown]：字段缺失，无法判定（不猜测成「无可用套餐」）。
enum AccountPlanStatus {
  active,
  noPlan,
  unknown,
  authFailed;

  /// 原生通道的稳定线格式。
  String get wire => switch (this) {
    AccountPlanStatus.active => 'active',
    AccountPlanStatus.noPlan => 'no_plan',
    AccountPlanStatus.unknown => 'unknown',
    AccountPlanStatus.authFailed => 'auth_failed',
  };

  static AccountPlanStatus parse(Object? value) {
    final String text = '${value ?? ''}'.trim().toLowerCase();
    return switch (text) {
      'active' => AccountPlanStatus.active,
      'no_plan' || 'noplan' => AccountPlanStatus.noPlan,
      'auth_failed' || 'authfailed' => AccountPlanStatus.authFailed,
      _ => AccountPlanStatus.unknown,
    };
  }
}

/// 生效模型的可信度。
///
/// - [observed]：有字段完整、未被标记待刷新的真实回合观测；
/// - [registryOnly]：没有观测，只能按当前账号/registry 配置推断；
/// - [stale]：有观测但缺字段/待刷新（典型是 v1 迁移记录），必须重新裁决。
enum ModelFreshness { observed, registryOnly, stale }

/// 账号事实：由 settings 的 `AuthStatus` 适配而来，core 不依赖 features。
@immutable
class AccountFacts {
  const AccountFacts({
    this.signedIn = false,
    this.label,
    this.readError = '',
    this.defaultModelId,
    this.providerId,
    this.accountActive = false,
    this.planStatus = AccountPlanStatus.unknown,
    this.planReason = '',
  });

  final bool signedIn;
  final String? label;

  /// 凭据存在但读取失败的原因；为空表示没有错误。
  final String readError;

  /// `provider_config.json` 的默认模型。
  final String? defaultModelId;
  final String? providerId;

  /// 默认选择是否指向账号 Provider。
  final bool accountActive;

  /// 离线读到的账号权益状态；缺字段时是 [AccountPlanStatus.unknown]。
  final AccountPlanStatus planStatus;

  /// 原生给出的判定原因（仅用于诊断，不直接展示）。
  final String planReason;

  bool get readFailed => readError.trim().isNotEmpty;
}

/// registry（BYOK）事实：由 settings 的 `ByokStatus` 适配而来。
@immutable
class RegistryFacts {
  const RegistryFacts({
    this.configured = false,
    this.providerId,
    this.modelIds = const <String>[],
    this.defaultModelId,
  });

  final bool configured;
  final String? providerId;
  final List<String> modelIds;
  final String? defaultModelId;
}

/// 账号事实读取端口（settings 层实现）。
abstract interface class AccountFactsSource {
  Future<AccountFacts> read();

  /// 账号登录/登出等状态事件；store 只借它触发同一个 refresh。
  Stream<AccountFacts> get changes;
}

/// registry 事实读取端口（settings 层实现）。
abstract interface class RegistryFactsSource {
  Future<RegistryFacts> read();
}

/// 生效模型口径：首页模型行、对话模型 chip、设置页与模型页共用的唯一裁决结果。
@immutable
class EffectiveModel {
  const EffectiveModel({
    this.providerId,
    this.modelId,
    this.source = ModelSource.unknown,
    this.freshness = ModelFreshness.registryOnly,
    this.accountLabel,
    this.accountDefaultModelId,
    this.accountProviderId,
    this.accountSignedIn = false,
    this.byokConfigured = false,
    this.fallback = false,
    this.selectionSource = ModelSelectionSource.unknown,
    this.planStatus = AccountPlanStatus.unknown,
    this.planReason = '',
    this.note,
  });

  final String? providerId;
  final String? modelId;
  final ModelSource source;
  final ModelFreshness freshness;
  final String? accountLabel;

  /// 账号默认模型（仅用于说明它未生效），绝不顶替实际模型展示。
  final String? accountDefaultModelId;

  /// 账号默认 Provider（构造「回退态新会话」的 requested 用）。
  final String? accountProviderId;
  final bool accountSignedIn;
  final bool byokConfigured;

  /// 账号权益事实：决定回退提示该说「无套餐」「待确认」还是「鉴权失败」。
  final AccountPlanStatus planStatus;

  /// 原生判定原因（诊断用）。
  final String planReason;

  /// 账号已登录但实际没用上账号模型（静默回退）。
  final bool fallback;

  /// 当前模型的来源事实：只有用户显式保存才允许 [ModelSelectionSource.userSelected]。
  final ModelSelectionSource selectionSource;

  /// 无法给出模型时的明确状态（如账号凭据读取失败），优先于模型名展示。
  final String? note;

  /// 模型 chip / 设置页模型行文案。
  String get chipLabel {
    final String? status = note?.trim();
    if (status != null && status.isNotEmpty) return status;
    final String model = (modelId ?? '').trim();
    if (model.isEmpty) return '未配置模型';
    return switch (source) {
      ModelSource.account => '账号 · $model',
      ModelSource.byok => '自定义模型 · $model',
      ModelSource.unknown => model,
    };
  }

  String get summary => chipLabel;

  /// 账号未生效时的提示条；可用时为空，不打扰。
  ///
  /// 原因按离线权益事实分层：只有官方明确 `coding_plan_not_entitled` 才说无套餐；
  /// 字段缺失只说「待确认」，鉴权问题单独说「鉴权失败」。
  String? get fallbackNotice {
    if (!fallback) return null;
    final String model = (modelId ?? '').trim();
    final String provider = (providerId ?? '').trim();
    final String via = source == ModelSource.byok || provider.startsWith('byok')
        ? '自定义模型'
        : provider.isEmpty
        ? '其他供应商'
        : provider;
    final String reason = switch (planStatus) {
      AccountPlanStatus.active => '账号模型未生效',
      AccountPlanStatus.noPlan => '账号无可用套餐',
      AccountPlanStatus.authFailed => '账号鉴权失败',
      AccountPlanStatus.unknown => '账号状态待确认',
    };
    final String used = via == '自定义模型' ? via : ' $via';
    return '$reason，已使用$used${model.isEmpty ? '' : ' · $model'}';
  }

  /// 设置页账号卡第二行：账号未生效要说清楚，不把账号模型当成生效模型。
  String? get accountNote {
    if (!fallback) return null;
    final String who = (accountLabel ?? '').trim();
    final String prefix = who.isEmpty ? '已登录' : '已登录：$who';
    return '$prefix · 账号当前未生效（已回退到自定义模型）';
  }

  /// 账号卡正文：未登录/已登录都要如实说明，且优先解释账号未生效。
  String get accountCardMessage {
    final String? note = accountNote;
    if (note != null) return note;
    if (accountSignedIn) {
      final String who = (accountLabel ?? '').trim();
      final String base = who.isEmpty ? '已登录（未读到账号身份）' : '已登录：$who';
      final String model = (accountDefaultModelId ?? '').trim();
      return model.isEmpty ? base : '$base · 默认 $model';
    }
    final String failure = (this.note ?? '').trim();
    if (failure.isNotEmpty) return failure;
    return '未登录（可登录 ZCode 账号，默认使用账号模型）';
  }

  /// 模型配置卡标题：明确当前是谁在生效。
  String get configTitle => switch (source) {
    ModelSource.account => '模型配置：ZCode 账号生效',
    ModelSource.byok => '模型配置：自定义模型生效',
    ModelSource.unknown => freshness == ModelFreshness.observed ? '模型配置：已配置' : '模型配置：未配置',
  };

  /// 模型配置卡「默认」行：回退时说明账号默认未生效，默认标记跟实际模型走。
  String get defaultLine {
    final String model = (modelId ?? '').trim();
    final String accountDefault = (accountDefaultModelId ?? '').trim();
    if (fallback && accountDefault.isNotEmpty && accountDefault != model) {
      return '默认：$model（账号默认 $accountDefault 未生效）';
    }
    return '默认：$model';
  }

  /// 「当前使用」行。
  String get currentLine => '当前使用：$chipLabel';
}

/// 由观测 + 账号 + registry 裁决生效模型（纯函数，唯一裁决入口）。
///
/// `fallback` 只看两件事：账号是否真正生效、引擎是否报告 registryFallback。
/// 未观测态同样能表达「已登录但未生效」（账号默认不指向账号且 BYOK 实际在用）。
EffectiveModel resolveEffectiveModel({
  AccountFacts? account,
  RegistryFacts? registry,
  ModelObservation? observation,
}) {
  final bool signedIn = account?.signedIn ?? false;
  final bool readFailed = account?.readFailed ?? false;
  final AccountPlanStatus planStatus = account?.planStatus ?? AccountPlanStatus.unknown;
  final String planReason = (account?.planReason ?? '').trim();
  final String? accountLabel = _trim(account?.label);
  final String? accountModel = _trim(account?.defaultModelId);
  final bool accountActive = account?.accountActive ?? false;
  final bool byokReady = registry?.configured == true;
  // registry 重建可能把账号默认模型/Provider 混进来：BYOK 行只能展示 BYOK 自己的模型。
  final List<String> byokModels = <String>[
    for (final String id in registry?.modelIds ?? const <String>[])
      if (id.trim().isNotEmpty) id.trim(),
  ];
  final String? byokDefault = _trim(registry?.defaultModelId);
  final String? byokProvider =
      registry?.providerId != null && registry!.providerId!.trim().startsWith('byok')
      ? _trim(registry.providerId)
      : null;
  final String? byokModel =
      byokDefault != null && (byokModels.isEmpty || byokModels.contains(byokDefault))
      ? byokDefault
      : (byokModels.isNotEmpty ? byokModels.first : null);

  final ModelObservation? trusted = observation != null && observation.trusted ? observation : null;
  final ModelFreshness freshness = trusted != null
      ? ModelFreshness.observed
      : observation == null
      ? ModelFreshness.registryOnly
      : ModelFreshness.stale;

  if (trusted != null) {
    final String? actualProvider = _trim(trusted.providerId);
    final String? actualModel = _trim(trusted.modelId);
    final String? requestedProvider = _trim(trusted.requestedProviderId);
    final String? requestedModel = _trim(trusted.requestedModelId);
    final bool requestedByok = requestedProvider != null && requestedProvider.startsWith('byok');
    final bool requestedAccount =
        requestedProvider != null && requestedProvider.startsWith('account');
    final bool actualIsByok = actualProvider != null && actualProvider.startsWith('byok');
    final bool accountTurn =
        !requestedByok &&
        !actualIsByok &&
        ((actualProvider != null && actualProvider.startsWith('account')) ||
            (requestedAccount && requestedModel == actualModel));
    final bool byokTurn =
        !accountTurn &&
        (requestedByok ||
            (actualProvider != null && actualProvider.startsWith('byok')) ||
            (actualProvider != null && byokProvider != null && actualProvider == byokProvider) ||
            (byokReady &&
                (actualModel == byokModel || (registry?.modelIds.contains(actualModel) ?? false))));
    final ModelSource source = accountTurn
        ? ModelSource.account
        : byokTurn
        ? ModelSource.byok
        : ModelSource.unknown;
    final bool explicitByok = trusted.selectionSource == ModelSelectionSource.userSelected;
    final bool actualModelIsByok =
        actualModel != null && (byokModels.isEmpty || byokModels.contains(actualModel));
    final String? displayModel = source == ModelSource.byok && !actualModelIsByok
        ? byokModel
        : actualModel;
    return EffectiveModel(
      providerId: actualProvider ?? (source == ModelSource.byok ? byokProvider : null),
      modelId: displayModel,
      source: source,
      freshness: freshness,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountProviderId: _trim(account?.providerId),
      accountSignedIn: signedIn,
      byokConfigured: byokReady,
      selectionSource: trusted.selectionSource,
      planStatus: planStatus,
      planReason: planReason,
      // 账号真正生效 = 观测落点就是账号；BYOK 只有「用户显式选择」才不算回退。
      fallback:
          signedIn && (source == ModelSource.account ? trusted.registryFallback : !explicitByok),
    );
  }

  // 账号凭据存在却读不出来：明确报错，不以 BYOK 冒充当前账号模型。
  if (readFailed && !signedIn) {
    return EffectiveModel(
      freshness: freshness,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountProviderId: _trim(account?.providerId),
      byokConfigured: byokReady,
      planStatus: planStatus,
      planReason: planReason,
      note: '账号状态读取失败',
    );
  }

  // 未观测/待刷新观测：账号权益为 active 且默认选择仍在账号 Provider 时，
  // 直接展示账号模型，不再保守误标成「已回退 BYOK」。
  if (signedIn &&
      !readFailed &&
      planStatus == AccountPlanStatus.active &&
      accountActive &&
      accountModel != null) {
    return EffectiveModel(
      providerId: _trim(account?.providerId),
      modelId: accountModel,
      source: ModelSource.account,
      freshness: freshness,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountProviderId: _trim(account?.providerId),
      accountSignedIn: true,
      byokConfigured: byokReady,
      fallback: false,
      selectionSource: ModelSelectionSource.accountDefault,
      planStatus: planStatus,
      planReason: planReason,
    );
  }

  // 未观测/待刷新观测：`accountActive` 只是 provider_config 的默认选择，
  // 不代表账号真的生效（AuthLogin.kt / AccountProfile.kt 只读默认指向）。
  // 已登录且 BYOK 已配置时，唯一可展示的「实际可用」模型是 BYOK，且必须提示回退。
  if (byokReady && byokModel != null) {
    return EffectiveModel(
      providerId: byokProvider,
      modelId: byokModel,
      source: ModelSource.byok,
      freshness: freshness,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountProviderId: _trim(account?.providerId),
      accountSignedIn: signedIn,
      byokConfigured: true,
      fallback: signedIn && !readFailed,
      planStatus: planStatus,
      planReason: planReason,
    );
  }
  // 没有 BYOK 兜底、也没有可信观测：只能按账号默认选择展示，不暗示账号已生效。
  if (signedIn && accountModel != null && !readFailed) {
    return EffectiveModel(
      providerId: _trim(account?.providerId),
      modelId: accountModel,
      source: ModelSource.account,
      freshness: freshness,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountProviderId: _trim(account?.providerId),
      accountSignedIn: true,
      byokConfigured: byokReady,
      fallback: false,
      selectionSource: ModelSelectionSource.accountDefault,
      planStatus: planStatus,
      planReason: planReason,
    );
  }
  // 已登录、账号默认又不指向账号、也读不到 BYOK：不拿账号模型冒充实际模型。
  return EffectiveModel(
    freshness: freshness,
    accountLabel: accountLabel,
    accountDefaultModelId: accountModel,
    accountProviderId: _trim(account?.providerId),
    accountSignedIn: signedIn,
    byokConfigured: byokReady,
    planStatus: planStatus,
    planReason: planReason,
  );
}

/// 冷启动首帧：用持久化的最近观测直接给出模型，不等账号/registry 通道就绪。
///
/// 只用于第一帧展示，随即被 [EffectiveModelStore.refresh] 的裁决覆盖。
EffectiveModel seedEffectiveModel(ModelObservation? observation) {
  if (observation == null) return const EffectiveModel();
  if (!observation.trusted) {
    return const EffectiveModel(freshness: ModelFreshness.stale);
  }
  final String provider = (observation.providerId ?? '').trim();
  final ModelSource source = provider.startsWith('account')
      ? ModelSource.account
      : provider.startsWith('byok')
      ? ModelSource.byok
      : ModelSource.unknown;
  return EffectiveModel(
    providerId: provider.isEmpty ? null : provider,
    modelId: observation.modelId,
    source: source,
    freshness: ModelFreshness.observed,
    byokConfigured: source == ModelSource.byok,
    fallback: observation.registryFallback,
    selectionSource: observation.selectionSource,
    accountDefaultModelId: observation.requestedModelId,
  );
}

String? _trim(String? value) {
  final String text = value?.trim() ?? '';
  return text.isEmpty ? null : text;
}
