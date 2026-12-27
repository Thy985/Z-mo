import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/settings/provider_config.dart';

ProviderDraft _draft({
  String baseUrl = 'https://developer.amd.com.cn/radeon/api/v1',
  String apiKey = 'sk-test',
  List<String> models = const <String>['Hy4.1-flash'],
  ProviderProtocol protocol = ProviderProtocol.openai,
  String providerName = '',
}) => ProviderDraft(
  baseUrl: baseUrl,
  apiKey: apiKey,
  modelIds: models,
  protocol: protocol,
  providerName: providerName,
);

void main() {
  group('表单校验', () {
    test('合法输入没有错误', () {
      expect(validateDraft(_draft()).isEmpty, isTrue);
    });

    test('Base URL 必填且必须是 http(s)', () {
      expect(validateDraft(_draft(baseUrl: '')).baseUrl, isNotNull);
      expect(validateDraft(_draft(baseUrl: 'ftp://x/y')).baseUrl, contains('http'));
      expect(validateDraft(_draft(baseUrl: 'not a url')).baseUrl, isNotNull);
      expect(validateDraft(_draft(baseUrl: 'http://127.0.0.1:8080/v1')).baseUrl, isNull);
    });

    test('API Key 必填，但已保存时可留空', () {
      expect(validateDraft(_draft(apiKey: '')).apiKey, isNotNull);
      expect(validateDraft(_draft(apiKey: ''), hasSavedKey: true).apiKey, isNull);
    });

    test('模型至少一个且不含空白', () {
      expect(validateDraft(_draft(models: const <String>['  '])).models, isNotNull);
      expect(validateDraft(_draft(models: const <String>['a b'])).models, isNotNull);
      expect(validateDraft(_draft(models: const <String>['a', 'a'])).models, isNull);
    });

    test('providerId 由名称或域名生成且稳定', () {
      expect(
        deriveProviderId(providerName: '', baseUrl: 'https://developer.amd.com.cn/radeon/api/v1'),
        'byok-developer-amd-com-cn',
      );
      expect(
        deriveProviderId(providerName: '我的 供应商', baseUrl: 'https://x'),
        'byok-custom-provider',
      );
      expect(
        deriveProviderId(providerName: 'AMD Radeon', baseUrl: 'https://x'),
        deriveProviderId(providerName: 'AMD Radeon', baseUrl: 'https://y'),
      );
    });
  });

  group('provider_config.json 生成', () {
    test('结构完整：provider + 每模型 reasoning/max tokens + 默认选择', () {
      final Map<String, Object?> json = buildProviderConfig(
        draft: _draft(models: const <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next']),
      );
      expect(json['schemaVersion'], 1);
      final Map<String, Object?> config = json['config']! as Map<String, Object?>;
      final List<Object?> providers =
          ((config['providerConfigRules']! as Map<String, Object?>)['providerRules']!
              as List<Object?>);
      final Map<String, Object?> provider = providers.single! as Map<String, Object?>;
      expect(provider['providerId'], 'byok-developer-amd-com-cn');
      final Map<String, Object?> providerConfig = provider['config']! as Map<String, Object?>;
      expect(providerConfig['group'], 'standard-personal');
      expect(providerConfig['personalModelIds'], <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next']);
      expect((providerConfig['access']! as Map<String, Object?>)['apiKey'], 'sk-test');
      expect((providerConfig['access']! as Map<String, Object?>)['type'], 'api-key');
      expect((providerConfig['api']! as Map<String, Object?>)['type'], 'openai-chat-completions');
      expect(
        (providerConfig['api']! as Map<String, Object?>)['baseUrl'],
        'https://developer.amd.com.cn/radeon/api/v1',
      );

      final Map<String, Object?> modelRules = config['modelConfigRules']! as Map<String, Object?>;
      final List<Object?> rules = modelRules['providerModelRules']! as List<Object?>;
      expect(rules.length, 2);
      expect(modelRules['manualProviderModelRules'], isEmpty);
      for (final Object? item in rules) {
        final Map<String, Object?> rule = item! as Map<String, Object?>;
        final Map<String, Object?> specs =
            ((rule['config']! as Map<String, Object?>)['optionSpecs']! as Map<String, Object?>);
        final Map<String, Object?> reasoning = specs['reasoningLevel']! as Map<String, Object?>;
        expect(reasoning['values'], <String>['disabled']);
        expect(reasoning['map'], '{"reasoning_effort": "none"}');
        final Map<String, Object?> maxTokens = specs['maxOutputTokens']! as Map<String, Object?>;
        expect(maxTokens['max'], kMaxOutputTokens);
        expect(maxTokens['map'], '{"max_tokens": maxOutputTokens}');
      }

      final Map<String, Object?> selection =
          config['defaultModelSelection']! as Map<String, Object?>;
      expect(selection['providerId'], 'byok-developer-amd-com-cn');
      expect(selection['modelId'], 'Hy4.1-flash');
      expect((selection['options']! as Map<String, Object?>)['reasoningLevel'], 'disabled');
    });

    test('anthropic 协议写入 api.type，且 baseUrl 去掉尾部斜杠', () {
      final Map<String, Object?> json = buildProviderConfig(
        draft: _draft(baseUrl: 'https://api.example.com/v1/', protocol: ProviderProtocol.anthropic),
      );
      final Map<String, Object?> config = json['config']! as Map<String, Object?>;
      final Map<String, Object?> provider =
          ((config['providerConfigRules']! as Map<String, Object?>)['providerRules']!
                      as List<Object?>)
                  .single!
              as Map<String, Object?>;
      final Map<String, Object?> providerConfig = provider['config']! as Map<String, Object?>;
      expect((providerConfig['api']! as Map<String, Object?>)['type'], 'anthropic-messages');
      expect(
        (providerConfig['api']! as Map<String, Object?>)['baseUrl'],
        'https://api.example.com/v1',
      );
    });

    test('序列化后是可直接写盘的 JSON 文本', () {
      final String text = encodeProviderConfig(buildProviderConfig(draft: _draft()));
      final Map<String, Object?> decoded = jsonDecode(text) as Map<String, Object?>;
      expect(decoded['schemaVersion'], 1);
      expect(text.contains('\n  "config"'), isTrue);
    });
  });
}
