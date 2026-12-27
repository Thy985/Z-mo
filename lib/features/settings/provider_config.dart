import 'dart:convert';

/// 供应商协议类型，写进 `provider_config.json` 的 `api.type`。
enum ProviderProtocol {
  openai('openai-chat-completions', 'OpenAI Chat Completions'),
  anthropic('anthropic-messages', 'Anthropic Messages');

  const ProviderProtocol(this.wireName, this.label);

  final String wireName;
  final String label;
}

/// 表单里的一份供应商配置（保存前）。
class ProviderDraft {
  const ProviderDraft({
    required this.baseUrl,
    required this.apiKey,
    required this.modelIds,
    this.protocol = ProviderProtocol.openai,
    this.providerName = '',
  });

  final String baseUrl;
  final String apiKey;
  final List<String> modelIds;
  final ProviderProtocol protocol;
  final String providerName;
}

/// 单个字段的校验错误，键与表单字段对应。
class ProviderFormErrors {
  ProviderFormErrors({this.baseUrl, this.apiKey, this.models});

  final String? baseUrl;
  final String? apiKey;
  final String? models;

  bool get isEmpty => baseUrl == null && apiKey == null && models == null;
}

/// 输出模型的 `maxOutputTokens.max`：手机端没有单独的档位输入，给一个够用且保守的上限。
const int kMaxOutputTokens = 8192;

/// 关闭推理的统一 option map：只写 `reasoning_effort=none`，避免不同协议重复注入思考参数。
const String kReasoningMap = '{"reasoning_effort": "none"}';

/// 最大输出 token 的 option map：把模型上限映射到 OpenAI 风格的 `max_tokens`。
const String kMaxTokensMap = '{"max_tokens": maxOutputTokens}';

/// 校验表单；[hasSavedKey] 为 true 时允许 Key 留空（用 Keystore 里已保存的那份）。
ProviderFormErrors validateDraft(ProviderDraft draft, {bool hasSavedKey = false}) {
  String? baseUrl;
  final String url = draft.baseUrl.trim();
  if (url.isEmpty) {
    baseUrl = '请填写 Base URL';
  } else {
    final Uri? parsed = Uri.tryParse(url);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      baseUrl = 'URL 格式不正确，需要 http(s)://host/path';
    } else if (parsed.scheme != 'http' && parsed.scheme != 'https') {
      baseUrl = '只支持 http 或 https';
    }
  }

  String? apiKey;
  if (draft.apiKey.trim().isEmpty && !hasSavedKey) apiKey = '请填写 API Key';

  final List<String> models = _normalizedModels(draft.modelIds);
  String? modelsError;
  if (models.isEmpty) {
    modelsError = '至少填写一个模型 ID';
  } else if (models.any((String id) => RegExp(r'\s').hasMatch(id))) {
    modelsError = '模型 ID 不能包含空白字符';
  } else if (models.length > 20) {
    modelsError = '最多 20 个模型';
  }

  return ProviderFormErrors(baseUrl: baseUrl, apiKey: apiKey, models: modelsError);
}

List<String> _normalizedModels(List<String> raw) {
  final List<String> result = <String>[];
  for (final String item in raw) {
    final String id = item.trim();
    if (id.isEmpty || result.contains(id)) continue;
    result.add(id);
  }
  return result;
}

/// 由名称或域名生成稳定的 providerId（`[a-z0-9-]`，最长 48）。
String deriveProviderId({required String providerName, required String baseUrl}) {
  final String source = providerName.trim().isNotEmpty
      ? providerName.trim()
      : (Uri.tryParse(baseUrl.trim())?.host ?? 'custom');
  final String slug = source
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final String base = slug.isEmpty ? 'custom-provider' : slug;
  final String shortened = base.length > 40 ? base.substring(0, 40) : base;
  return 'byok-$shortened';
}

/// 生成官方 `provider_config.json`（schema v1）。
///
/// 重点在 `modelConfigRules.providerModelRules`：每个模型都显式关闭推理
/// （`reasoningLevel.values=['disabled']` + `map`），并声明 `maxOutputTokens` 的映射，
/// 这样内置 option map 不会同时写 `reasoning_effort` 与 `reasoning.effort`（E4 的 400 根因）。
///
/// [defaultModelId] 不在模型列表里时退回第一个模型。
Map<String, Object?> buildProviderConfig({
  required ProviderDraft draft,
  String? providerId,
  String? providerName,
  String? defaultModelId,
}) {
  final List<String> models = _normalizedModels(draft.modelIds);
  final String defaultModel = defaultModelId != null && models.contains(defaultModelId)
      ? defaultModelId
      : models.first;
  final String id =
      providerId ??
      deriveProviderId(providerName: providerName ?? draft.providerName, baseUrl: draft.baseUrl);
  final String name = (providerName ?? draft.providerName).trim().isEmpty
      ? (Uri.tryParse(draft.baseUrl.trim())?.host ?? 'Custom Provider')
      : (providerName ?? draft.providerName).trim();
  final String baseUrl = draft.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  return <String, Object?>{
    'schemaVersion': 1,
    'config': <String, Object?>{
      'providerConfigRules': <String, Object?>{
        'providerRules': <Object?>[
          <String, Object?>{
            'providerId': id,
            'providerName': name,
            'config': <String, Object?>{
              'group': 'standard-personal',
              'personalModelIds': models,
              'access': <String, Object?>{'type': 'api-key', 'apiKey': draft.apiKey},
              'api': <String, Object?>{'type': draft.protocol.wireName, 'baseUrl': baseUrl},
            },
          },
        ],
      },
      'modelConfigRules': <String, Object?>{
        'providerModelRules': <Object?>[
          for (final String model in models)
            <String, Object?>{
              'providerId': id,
              'modelId': model,
              'config': <String, Object?>{
                'optionSpecs': <String, Object?>{
                  'reasoningLevel': <String, Object?>{
                    'values': <String>['disabled'],
                    'map': kReasoningMap,
                  },
                  'maxOutputTokens': <String, Object?>{
                    'max': kMaxOutputTokens,
                    'map': kMaxTokensMap,
                  },
                },
              },
            },
        ],
        'manualProviderModelRules': <Object?>[],
      },
      'defaultModelSelection': <String, Object?>{
        'providerId': id,
        'modelId': defaultModel,
        'options': <String, Object?>{'reasoningLevel': 'disabled'},
      },
    },
  };
}

/// 序列化成可直接写盘的 JSON 文本（2 空格缩进，便于真机排查）。
String encodeProviderConfig(Map<String, Object?> config) =>
    const JsonEncoder.withIndent('  ').convert(config);

/// 打开设置页时的回填数据（来自已保存的 `provider_config.json` 摘要，不含 Key）。
class ProviderPrefill {
  const ProviderPrefill({
    required this.baseUrl,
    required this.providerName,
    required this.models,
    required this.protocol,
    this.defaultModelId,
  });

  final String baseUrl;
  final String providerName;
  final List<String> models;
  final ProviderProtocol protocol;
  final String? defaultModelId;
}

/// 把原生上报的配置摘要折成表单初值：协议按 `api.type` 反查，默认模型不在列表里时取第一个。
ProviderPrefill prefillFromSaved({
  String? baseUrl,
  String? providerName,
  List<String> modelIds = const <String>[],
  String? apiType,
  String? defaultModelId,
}) {
  final List<String> models = _normalizedModels(modelIds);
  final ProviderProtocol protocol = ProviderProtocol.values.firstWhere(
    (ProviderProtocol item) => item.wireName == apiType,
    orElse: () => ProviderProtocol.openai,
  );
  final String? chosen = defaultModelId != null && models.contains(defaultModelId)
      ? defaultModelId
      : (models.isEmpty ? null : models.first);
  return ProviderPrefill(
    baseUrl: (baseUrl ?? '').trim(),
    providerName: (providerName ?? '').trim(),
    models: models,
    protocol: protocol,
    defaultModelId: chosen,
  );
}

/// 保存结果里「外部导入清理」的提示后缀；没检测到外部文件时不提示。
String externalCleanupNote({required bool existed, required bool removed}) {
  if (!existed) return '';
  return removed ? '；已清理 /sdcard 导入的旧配置' : '；外部导入文件删除失败（不影响生效）';
}
