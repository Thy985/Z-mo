import 'dart:convert';
import 'dart:io';

/// 账号默认模型记录（provider_config 旁边的 sidecar，不写进引擎读取的配置）。
class AccountDefaultRecord {
  const AccountDefaultRecord({required this.providerId, required this.modelId});

  final String providerId;
  final String modelId;

  Map<String, Object?> toJson() => <String, Object?>{'providerId': providerId, 'modelId': modelId};

  static AccountDefaultRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final String providerId = '${raw['providerId'] ?? ''}'.trim();
    final String modelId = '${raw['modelId'] ?? ''}'.trim();
    if (providerId.isEmpty || modelId.isEmpty) return null;
    return AccountDefaultRecord(providerId: providerId, modelId: modelId);
  }
}

/// 保存账号默认模型的可恢复性：切换自定义模型后仍能一键切回账号默认。
///
/// 文件为 `<provider_config>.zmo-account-default.json`，引擎不读取；
/// 写/读失败一律吞掉，不阻塞模型切换主链路。
class AccountDefaultStore {
  AccountDefaultStore(this.configPath);

  final String configPath;

  File get _sidecar => File('$configPath.zmo-account-default.json');

  Future<AccountDefaultRecord?> read() async {
    try {
      if (!_sidecar.existsSync()) return null;
      return AccountDefaultRecord.fromJson(jsonDecode(_sidecar.readAsStringSync()));
    } on Object {
      return null;
    }
  }

  Future<void> write(AccountDefaultRecord record) async {
    try {
      _sidecar.writeAsStringSync(jsonEncode(record.toJson()), flush: true);
    } on Object {
      // sidecar 写失败不阻塞切换；下次健康态会再次尝试记录。
    }
  }
}

/// 把 BYOK 配置写回 provider_config 时保留账号 Provider 规则，避免账号默认被抹掉。
Map<String, Object?> mergePreservedProviderRules(
  Map<String, Object?> config,
  Map<String, Object?>? existing,
) {
  if (existing == null) return config;
  final Object? existingConfig = existing['config'];
  if (existingConfig is! Map) return config;
  final Object? rules = existingConfig['providerConfigRules'];
  if (rules is! Map) return config;
  final Object? existingRules = rules['providerRules'];
  if (existingRules is! List) return config;
  final Object? generatedConfig = config['config'];
  if (generatedConfig is! Map) return config;
  final Object? generatedRulesMap = generatedConfig['providerConfigRules'];
  if (generatedRulesMap is! Map) return config;
  final Object? generatedRules = generatedRulesMap['providerRules'];
  if (generatedRules is! List) return config;
  final List<Object?> merged = List<Object?>.of(generatedRules);
  final Set<String> ids = <String>{
    for (final Object? item in merged)
      if (item is Map && item['providerId'] != null) '${item['providerId']}',
  };
  for (final Object? item in existingRules) {
    if (item is! Map) continue;
    final String id = '${item['providerId'] ?? ''}';
    final Object? ruleConfig = item['config'];
    final Object? access = ruleConfig is Map ? ruleConfig['access'] : null;
    final String accessType = access is Map ? '${access['type'] ?? ''}' : '';
    final bool isAccountRule = id.startsWith('account:') || accessType == 'zhipu-account';
    if (!isAccountRule || ids.contains(id)) continue;
    merged.add(item);
    ids.add(id);
  }
  final Map<String, Object?> mergedConfig = Map<String, Object?>.from(generatedConfig);
  final Map<String, Object?> mergedRulesMap = Map<String, Object?>.from(generatedRulesMap);
  mergedRulesMap['providerRules'] = merged;
  mergedConfig['providerConfigRules'] = mergedRulesMap;
  final Map<String, Object?> result = Map<String, Object?>.from(config);
  result['config'] = mergedConfig;
  return result;
}
