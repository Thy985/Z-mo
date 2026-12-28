import 'package:flutter/foundation.dart';

import '../session/chat_models.dart';
import '../session/session_repository.dart';
import 'auth_channel.dart';
import 'byok_channel.dart';

/// 模型来源：真实回合落在账号 Provider、BYOK Provider，或暂时无法判定。
enum ModelSource { account, byok, unknown }

/// 生效模型口径：首页模型行、对话模型 chip、设置页「当前使用/默认」共用。
///
/// 有真实回合元数据（引擎 assistant 行的 model / 请求的 modelSelection）时以它为准；
/// 账号已登录却跑到 BYOK 上说明账号未生效，必须显式提示，不能静默显示账号模型。
@immutable
class EffectiveModel {
  const EffectiveModel({
    this.providerId,
    this.modelId,
    this.source = ModelSource.unknown,
    this.observed = false,
    this.accountLabel,
    this.accountDefaultModelId,
    this.accountSignedIn = false,
    this.byokConfigured = false,
    this.fallback = false,
    this.note,
  });

  final String? providerId;
  final String? modelId;
  final ModelSource source;

  /// 是否来自真实回合（而不是配置推测）。
  final bool observed;
  final String? accountLabel;

  /// 账号默认模型（仅用于说明它未生效），绝不顶替实际模型展示。
  final String? accountDefaultModelId;
  final bool accountSignedIn;
  final bool byokConfigured;

  /// 账号已登录但实际回合没用上账号模型（静默回退到 BYOK）。
  final bool fallback;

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
      ModelSource.byok => 'BYOK · $model',
      ModelSource.unknown => model,
    };
  }

  String get summary => chipLabel;

  /// 账号不可用时的提示条；可用时为空，不打扰。
  String? get fallbackNotice {
    if (!fallback) return null;
    final String model = (modelId ?? '').trim();
    final String provider = (providerId ?? '').trim();
    final String via = source == ModelSource.byok || provider.startsWith('byok')
        ? 'BYOK'
        : provider.isEmpty
        ? '其他供应商'
        : provider;
    return 'ZCode 账号当前不可用（无可用套餐/未授权），已使用 $via'
        '${model.isEmpty ? '' : ' · $model'}';
  }

  /// 设置页账号卡第二行：账号未生效要说清楚，不把账号模型当成生效模型。
  String? get accountNote {
    if (!fallback) return null;
    final String who = (accountLabel ?? '').trim();
    final String prefix = who.isEmpty ? '已登录' : '已登录：$who';
    return '$prefix · 账号当前未生效（已回退 BYOK）';
  }

  /// 模型配置卡标题：明确当前是谁在生效。
  String get configTitle => switch (source) {
    ModelSource.account => '模型配置：ZCode 账号生效',
    ModelSource.byok => '模型配置：BYOK 生效',
    ModelSource.unknown => observed ? '模型配置：已配置' : '模型配置：未配置',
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

/// 根据账号状态、BYOK 状态与真实回合元数据裁决当前生效模型。
EffectiveModel resolveEffectiveModel({
  AuthStatus? account,
  ByokStatus? byok,
  String? actualProviderId,
  String? actualModelId,
  String? requestedProviderId,
  String? requestedModelId,
  bool fallbackReported = false,
}) {
  final String? accountModel = _trim(account?.defaultModelId);
  final String? accountLabel = _trim(account?.accountLabel);
  final bool signedIn = account?.signedIn ?? false;
  final bool readFailed = (account?.accountError ?? '').trim().isNotEmpty;
  final bool byokReady = byok?.configured == true;
  final String? byokProvider = _trim(byok?.providerId);
  final String? byokModel =
      _trim(byok?.defaultModelId) ??
      (byok != null && byok.modelIds.isNotEmpty ? _trim(byok.modelIds.first) : null);
  final String? actualModel = _trim(actualModelId);
  final String? actualProvider = _trim(actualProviderId);
  final String? requestedProvider = _trim(requestedProviderId);
  final String? requestedModel = _trim(requestedModelId);
  final bool requestedByok = requestedProvider != null && requestedProvider.startsWith('byok');
  final bool requestedAccount = requestedProvider != null && requestedProvider.startsWith('account');

  if (actualModel != null) {
    final bool accountTurn =
        !requestedByok &&
        ((actualProvider != null && actualProvider.startsWith('account')) ||
            (requestedAccount && requestedModel == actualModel) ||
            (actualProvider == null && accountModel == actualModel));
    final bool byokTurn =
        !accountTurn &&
        (requestedByok ||
            (actualProvider != null && actualProvider.startsWith('byok')) ||
            (actualProvider != null && byokProvider != null && actualProvider == byokProvider) ||
            (byokReady &&
                (actualModel == byokModel || (byok?.modelIds.contains(actualModel) ?? false))));
    final ModelSource source = accountTurn
        ? ModelSource.account
        : byokTurn
        ? ModelSource.byok
        : ModelSource.unknown;
    // 请求的是账号模型却跑在别处，或账号已登录却明确落在 BYOK：都算账号未生效。
    final bool accountMismatch =
        signedIn && requestedAccount && requestedModel != null && requestedModel != actualModel;
    // 账号已登录但实际回合落在 BYOK：账号未生效。这里不依赖 BYOK 状态读取，
    // 否则读不到配置时提示条会静默消失（真机稳定态缺提示条的根因）。
    // 旧数据没有 provider 时，只要实际模型不是账号默认模型，同样判定账号未生效。
    final bool signedInByok =
        signedIn && (source == ModelSource.byok || (actualProvider == null && accountModel != null));
    final bool fallback =
        fallbackReported ||
        accountMismatch ||
        (signedInByok && !requestedByok && (source != ModelSource.account));
    return EffectiveModel(
      providerId: actualProvider ?? (source == ModelSource.byok ? byokProvider : null),
      modelId: actualModel,
      source: source,
      observed: true,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountSignedIn: signedIn,
      byokConfigured: byokReady,
      fallback: fallback,
    );
  }

  // 账号凭据存在却读不出来：明确报错，不以 BYOK 冒充当前账号模型。
  if (readFailed && !signedIn && actualModel == null) {
    return EffectiveModel(
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      byokConfigured: byokReady,
      note: '账号状态读取失败',
    );
  }

  // 没有真实回合：账号默认选择确实指向账号时才账号优先；否则按 BYOK 展示。
  if (signedIn &&
      accountModel != null &&
      (account?.accountActive ?? false) &&
      !readFailed &&
      !requestedByok) {
    return EffectiveModel(
      providerId: _trim(account?.providerId),
      modelId: accountModel,
      source: ModelSource.account,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountSignedIn: true,
      byokConfigured: byokReady,
    );
  }
  if (byokReady && byokModel != null) {
    return EffectiveModel(
      providerId: byokProvider,
      modelId: byokModel,
      source: ModelSource.byok,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountSignedIn: signedIn,
      byokConfigured: true,
    );
  }
  if (signedIn && accountModel != null) {
    return EffectiveModel(
      providerId: _trim(account?.providerId),
      modelId: accountModel,
      source: ModelSource.account,
      accountLabel: accountLabel,
      accountDefaultModelId: accountModel,
      accountSignedIn: true,
    );
  }
  return EffectiveModel(
    accountLabel: accountLabel,
    accountDefaultModelId: accountModel,
    accountSignedIn: signedIn,
    byokConfigured: byokReady,
  );
}

/// 冷启动首帧：用持久化的最近实际模型直接给出 BYOK 展示，不等重连/通道读取。
EffectiveModel seedEffectiveModel(LastModelRecord? record) {
  if (record == null || !record.hasModel) return const EffectiveModel();
  final String provider = (record.providerId ?? '').trim();
  final String requestedProvider = (record.requestedProviderId ?? '').trim();
  final ModelSource source = provider.startsWith('account')
      ? ModelSource.account
      : provider.startsWith('byok')
      ? ModelSource.byok
      : ModelSource.unknown;
  // 引擎没给 registryFallback 时，用「请求账号、实际 BYOK」同样能判定账号未生效。
  final bool fallback = record.registryFallback ||
      (source == ModelSource.byok && requestedProvider.startsWith('account'));
  return EffectiveModel(
    providerId: provider.isEmpty ? null : provider,
    modelId: record.modelId,
    source: source,
    observed: true,
    byokConfigured: source == ModelSource.byok,
    fallback: fallback,
    accountDefaultModelId: record.requestedModelId,
  );
}

String? _trim(String? value) {
  final String text = value?.trim() ?? '';
  return text.isEmpty ? null : text;
}

/// 最近一次确认已登录的账号状态：冷启动竞态下不让提示条闪没。
AuthStatus? _lastSignedInAccount;

/// 读取账号/BYOK 状态，并结合真实回合元数据裁决生效模型。
///
/// 显式传入的回合元数据优先；没有时回看最近一条带模型元数据的本地会话。
Future<EffectiveModel> loadEffectiveModel({
  ByokChannel? byokChannel,
  AuthBackend? authBackend,
  SessionRepository? repository,
  String? actualProviderId,
  String? actualModelId,
  String? requestedProviderId,
  String? requestedModelId,
  bool fallbackReported = false,
}) async {
  AuthStatus? account;
  ByokStatus? byok;
  try {
    final AuthStatus status = await (authBackend ?? AuthChannel()).status();
    // 冷启动时账号通道可能比首帧晚就绪：缓存已登录事实，避免提示条因一次空读而消失。
    if (status.signedIn || status.accountError.trim().isNotEmpty) {
      _lastSignedInAccount = status;
      account = status;
    } else {
      account = _lastSignedInAccount ?? status;
    }
  } on Object {
    account = _lastSignedInAccount;
  }
  try {
    byok = await (byokChannel ?? ByokChannel()).status();
  } on Object {
    // 读不到 BYOK 就不要伪造供应商/模型名。
  }

  String? provider = actualProviderId;
  String? model = actualModelId;
  String? requestedProvider = requestedProviderId;
  String? requestedModel = requestedModelId;
  bool reportedFallback = fallbackReported;
  if ((model ?? '').trim().isEmpty && repository != null) {
    // 全局最近实际模型优先：冷启动首帧即可显示真实 BYOK，不先闪账号模型。
    final LastModelRecord? record = await repository.lastModel();
    if (record != null) {
      provider = record.providerId;
      model = record.modelId;
      requestedProvider ??= record.requestedProviderId;
      requestedModel ??= record.requestedModelId;
      reportedFallback = reportedFallback || record.registryFallback;
    }
  }
  if ((model ?? '').trim().isEmpty && repository != null) {
    final ChatSession? latest = await _latestObservedSession(repository);
    provider = latest?.actualProviderId;
    model = latest?.actualModelId;
    requestedProvider ??= latest?.requestedProviderId;
    requestedModel ??= latest?.requestedModelId;
    reportedFallback = reportedFallback || (latest?.modelFallbackDetected ?? false);
  }
  return resolveEffectiveModel(
    account: account,
    byok: byok,
    actualProviderId: provider,
    actualModelId: model,
    requestedProviderId: requestedProvider,
    requestedModelId: requestedModel,
    fallbackReported: reportedFallback,
  );
}

Future<ChatSession?> _latestObservedSession(SessionRepository repository) async {
  try {
    final List<ChatSession> sessions = await repository.list();
    ChatSession? latest;
    for (final ChatSession session in sessions) {
      if (!session.hasObservedModel) continue;
      if (latest == null || session.updatedAt.isAfter(latest.updatedAt)) latest = session;
    }
    return latest;
  } on Object {
    return null;
  }
}
