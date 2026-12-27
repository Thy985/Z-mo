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

  group('默认模型选择', () {
    Map<String, Object?> selectionOf(Map<String, Object?> json) =>
        (json['config']! as Map<String, Object?>)['defaultModelSelection']! as Map<String, Object?>;

    test('显式默认模型优先于第一个', () {
      final Map<String, Object?> json = buildProviderConfig(
        draft: _draft(models: const <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next']),
        defaultModelId: 'Qwen3.8-Flash-Next',
      );
      expect(selectionOf(json)['modelId'], 'Qwen3.8-Flash-Next');
      expect((selectionOf(json)['options']! as Map<String, Object?>)['reasoningLevel'], 'disabled');
    });

    test('默认模型不在列表里时退回第一个', () {
      final Map<String, Object?> json = buildProviderConfig(
        draft: _draft(models: const <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next']),
        defaultModelId: 'not-in-list',
      );
      expect(selectionOf(json)['modelId'], 'Hy4.1-flash');
    });

    test('未指定时用第一个模型', () {
      final Map<String, Object?> json = buildProviderConfig(
        draft: _draft(models: const <String>['a', 'b']),
      );
      expect(selectionOf(json)['modelId'], 'a');
    });
  });

  group('已保存配置回填', () {
    test('协议按 api.type 反查，模型去重去空白，默认模型保留', () {
      final ProviderPrefill prefill = prefillFromSaved(
        baseUrl: 'https://api.example.com/v1',
        providerName: 'Example',
        modelIds: const <String>[' m1 ', 'm2', 'm1'],
        apiType: 'anthropic-messages',
        defaultModelId: 'm2',
      );
      expect(prefill.baseUrl, 'https://api.example.com/v1');
      expect(prefill.providerName, 'Example');
      expect(prefill.models, <String>['m1', 'm2']);
      expect(prefill.protocol, ProviderProtocol.anthropic);
      expect(prefill.defaultModelId, 'm2');
    });

    test('未知协议退回默认，默认模型缺失时取第一个', () {
      final ProviderPrefill prefill = prefillFromSaved(
        modelIds: const <String>['m1', 'm2'],
        apiType: 'unknown-protocol',
        defaultModelId: 'gone',
      );
      expect(prefill.protocol, ProviderProtocol.openai);
      expect(prefill.defaultModelId, 'm1');
    });

    test('空配置回填为空表单', () {
      final ProviderPrefill prefill = prefillFromSaved();
      expect(prefill.baseUrl, '');
      expect(prefill.providerName, '');
      expect(prefill.models, isEmpty);
      expect(prefill.defaultModelId, isNull);
    });
  });

  group('外部导入清理提示', () {
    test('没有外部文件时不提示', () {
      expect(externalCleanupNote(existed: false, removed: false), '');
    });

    test('删除成功提示已清理', () {
      expect(externalCleanupNote(existed: true, removed: true), contains('已清理'));
    });

    test('删除失败如实提示且说明不阻断', () {
      final String note = externalCleanupNote(existed: true, removed: false);
      expect(note, contains('删除失败'));
      expect(note, contains('不影响生效'));
    });
  });
}
