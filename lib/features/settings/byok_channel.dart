import 'package:flutter/services.dart';

/// 应用内模型配置的原生通道（`zmo/byok`）。
///
/// API Key 只在原生侧经 Android Keystore AES-GCM 加密后落 SharedPreferences；
/// `provider_config.json` 是引擎读取的正式文件，必须明文写到 serverRoot 下（见 README）。
class ByokChannel {
  ByokChannel({MethodChannel? channel}) : _channel = channel ?? const MethodChannel('zmo/byok');

  final MethodChannel _channel;

  Future<ByokStatus> status() async {
    final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>('status');
    return ByokStatus.fromMap(raw ?? const <Object?, Object?>{});
  }

  /// 保存（加密）API Key；空串按「不修改」处理。
  Future<void> saveKey(String apiKey) =>
      _channel.invokeMethod<void>('saveKey', <String, Object?>{'apiKey': apiKey});

  /// 读取已保存的 Key（仅用于保存时复用，不写日志、不回显）。
  Future<String?> loadKey() => _channel.invokeMethod<String>('loadKey');

  Future<void> clearKey() => _channel.invokeMethod<void>('clearKey');

  /// 写入 `<serverRoot>/.zcode/v2/provider_config.json`，并清理 `/sdcard` 兜底导入。
  Future<ByokWriteResult> writeConfig(String json) async {
    final Map<Object?, Object?>? map = await _channel.invokeMapMethod<Object?, Object?>(
      'writeConfig',
      <String, Object?>{'json': json},
    );
    return ByokWriteResult.fromMap(map ?? const <Object?, Object?>{});
  }
}

/// 写配置的结果：落盘位置 + 外部导入清理情况。
class ByokWriteResult {
  const ByokWriteResult({
    required this.path,
    required this.externalExisted,
    required this.externalRemoved,
    required this.externalNote,
  });

  final String path;
  final bool externalExisted;
  final bool externalRemoved;
  final String externalNote;

  factory ByokWriteResult.fromMap(Map<Object?, Object?> map) => ByokWriteResult(
    path: map['path']?.toString() ?? '',
    externalExisted: map['externalExisted'] == true,
    externalRemoved: map['externalRemoved'] == true,
    externalNote: map['externalNote']?.toString() ?? '',
  );
}

/// 原生侧报告的当前配置状态（不含 Key 明文）。
class ByokStatus {
  const ByokStatus({
    required this.configured,
    required this.hasKey,
    required this.externalImport,
    this.providerId,
    this.providerName,
    this.baseUrl,
    this.apiType,
    this.modelIds = const <String>[],
    this.defaultModelId,
    this.path = '',
  });

  final bool configured;
  final bool hasKey;

  /// `/sdcard/.../zmo-provider/provider_config.json` 是否存在（adb 兜底通道）。
  final bool externalImport;
  final String? providerId;
  final String? providerName;

  /// 已保存配置里的 `api.baseUrl`（用于表单回填）。
  final String? baseUrl;

  /// 已保存配置里的 `api.type`（`openai-chat-completions` / `anthropic-messages`）。
  final String? apiType;
  final List<String> modelIds;
  final String? defaultModelId;
  final String path;

  static const ByokStatus empty = ByokStatus(
    configured: false,
    hasKey: false,
    externalImport: false,
  );

  factory ByokStatus.fromMap(Map<Object?, Object?> map) {
    final Object? models = map['modelIds'];
    return ByokStatus(
      configured: map['configured'] == true,
      hasKey: map['hasKey'] == true,
      externalImport: map['externalImport'] == true,
      providerId: map['providerId']?.toString(),
      providerName: map['providerName']?.toString(),
      baseUrl: map['baseUrl']?.toString(),
      apiType: map['apiType']?.toString(),
      modelIds: models is List
          ? models.map((Object? id) => '$id').toList(growable: false)
          : const <String>[],
      defaultModelId: map['defaultModelId']?.toString(),
      path: map['path']?.toString() ?? '',
    );
  }
}
