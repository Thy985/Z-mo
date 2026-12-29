import 'package:flutter/foundation.dart';

/// 当前生效模型的「选择来源」：区分用户主动选择与账号失效后的静默回退。
enum ModelSelectionSource {
  /// 账号默认选择（provider_config 指向账号）。
  accountDefault,

  /// 用户在模型页显式选择 BYOK。
  userSelected,

  /// 账号不可用，引擎/客户端静默回退到 BYOK。
  fallback,

  /// 旧数据缺字段：保守按 fallback 处理，不能当作用户主动选择。
  unknown,
}

/// 一次真实回合的模型观测：全局「当前生效模型」唯一的持久化事实来源。
///
/// 只由 `SessionRepository.saveModelObservation` 写入；打开旧会话、读旧记录都不会改它。
/// v1 遗留或缺字段的记录标记 [needsRefresh]，由当前账号与 registry 重新裁决，
/// 不允许默认 `fallback = false`，也不允许默认成账号模型。
@immutable
class ModelObservation {
  const ModelObservation({
    this.providerId,
    this.modelId,
    this.requestedProviderId,
    this.requestedModelId,
    this.registryFallback = false,
    this.selectionSource = ModelSelectionSource.unknown,
    this.observedAt,
    this.needsRefresh = false,
  });

  /// 缺字段的旧观测：只说明「曾经观测过」，模型字段不可信。
  static const ModelObservation unknown = ModelObservation(needsRefresh: true);

  final String? providerId;
  final String? modelId;
  final String? requestedProviderId;
  final String? requestedModelId;

  /// 引擎明确报告的 registryFallback（账号选择失效后静默回退）。
  final bool registryFallback;

  /// 选择来源；显式 userSelected 才能清除回退提示。
  final ModelSelectionSource selectionSource;

  /// 观测时间；v1 迁移记录没有时间戳。
  final DateTime? observedAt;

  /// 需要重新裁决（旧 schema / 缺模型字段）。
  final bool needsRefresh;

  bool get hasModel => (modelId ?? '').trim().isNotEmpty;

  /// 只有字段完整且未标记待刷新的观测才能直接驱动全局模型。
  bool get trusted => !needsRefresh && hasModel;

  Map<String, Object?> toMap() => <String, Object?>{
    if (providerId != null) 'providerId': providerId,
    if (modelId != null) 'modelId': modelId,
    if (requestedProviderId != null) 'requestedProviderId': requestedProviderId,
    if (requestedModelId != null) 'requestedModelId': requestedModelId,
    if (registryFallback) 'registryFallback': true,
    'selectionSource': selectionSource.name,
    if (observedAt != null) 'observedAt': observedAt!.toIso8601String(),
    if (needsRefresh) 'needsRefresh': true,
  };

  static ModelObservation? fromMap(Map<Object?, Object?> map) {
    final ModelObservation record = ModelObservation(
      providerId: _text(map['providerId']),
      modelId: _text(map['modelId']),
      requestedProviderId: _text(map['requestedProviderId']),
      requestedModelId: _text(map['requestedModelId']),
      registryFallback: map['registryFallback'] == true,
      selectionSource: _selectionSource(map['selectionSource']),
      observedAt: map['observedAt'] is String
          ? DateTime.tryParse(map['observedAt']! as String)
          : null,
      // 旧 schema 没有 needsRefresh 字段：缺模型字段即视为待刷新，绝不默认可信。
      needsRefresh: map['needsRefresh'] == true || !_complete(map),
    );
    return record.hasModel || record.needsRefresh ? record : null;
  }

  static ModelSelectionSource _selectionSource(Object? value) {
    final String name = '${value ?? ''}'.trim();
    for (final ModelSelectionSource source in ModelSelectionSource.values) {
      if (source.name == name) return source;
    }
    return ModelSelectionSource.unknown;
  }

  static bool _complete(Map<Object?, Object?> map) {
    final bool hasModel = _text(map['modelId']) != null;
    final bool hasProvider = _text(map['providerId']) != null;
    return hasModel && hasProvider;
  }

  static String? _text(Object? value) {
    final String text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  @override
  bool operator ==(Object other) =>
      other is ModelObservation &&
      other.providerId == providerId &&
      other.modelId == modelId &&
      other.requestedProviderId == requestedProviderId &&
      other.requestedModelId == requestedModelId &&
      other.registryFallback == registryFallback &&
      other.selectionSource == selectionSource &&
      other.observedAt == observedAt &&
      other.needsRefresh == needsRefresh;

  @override
  int get hashCode => Object.hash(
    providerId,
    modelId,
    requestedProviderId,
    requestedModelId,
    registryFallback,
    selectionSource,
    observedAt,
    needsRefresh,
  );
}
