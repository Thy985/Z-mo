import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'provider_config.dart';

/// 一次连接测试的结果：只看 HTTP 状态、耗时与错误摘要，绝不回显 API Key。
class ConnectionTestResult {
  const ConnectionTestResult({
    required this.ok,
    required this.stage,
    required this.elapsed,
    required this.message,
    this.statusCode,
  });

  final bool ok;

  /// 走到了哪一步：`GET /models` 或退化后的 `POST /chat/completions`。
  final String stage;
  final Duration elapsed;
  final String message;
  final int? statusCode;
}

/// BYOK 连接测试：优先 `GET {base}/models`，不可用时退化为一次极小 chat completion。
///
/// 用 `dart:io` 的 HttpClient 直连（手机端无代理），超时与错误都折成一行摘要；
/// 任何情况下都不把 API Key 拼进文案。
class ConnectionTester {
  ConnectionTester({
    this.timeout = const Duration(seconds: 12),
    HttpClient Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  final Duration timeout;
  final HttpClient Function() _clientFactory;

  Future<ConnectionTestResult> test({
    required String baseUrl,
    required String apiKey,
    required ProviderProtocol protocol,
    required String modelId,
  }) async {
    final String trimmedBase = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final Uri base = Uri.parse(trimmedBase);
    final HttpClient client = _clientFactory()..connectionTimeout = timeout;
    final Stopwatch watch = Stopwatch()..start();
    try {
      final Uri modelsUri = base.replace(path: '${base.path}/models');
      final Map<String, String> headers = _authHeaders(protocol, apiKey);
      _HttpReply models;
      try {
        models = await _send(client, 'GET', modelsUri, headers: headers);
      } on Object catch (error) {
        return _failure('GET /models', watch, _describe(error));
      }
      if (models.ok) {
        return ConnectionTestResult(
          ok: true,
          stage: 'GET /models',
          statusCode: models.statusCode,
          elapsed: watch.elapsed,
          message: 'HTTP ${models.statusCode}，模型列表可读',
        );
      }
      if (models.statusCode == 401 || models.statusCode == 403) {
        return ConnectionTestResult(
          ok: false,
          stage: 'GET /models',
          statusCode: models.statusCode,
          elapsed: watch.elapsed,
          message: '鉴权失败（HTTP ${models.statusCode}），请检查 API Key',
        );
      }

      // /models 不可用（很多兼容端点不实现它）：退化为一次极小 chat。
      final Uri chatUri = Uri.parse(
        protocol == ProviderProtocol.openai
            ? '$trimmedBase/chat/completions'
            : '$trimmedBase/messages',
      );
      final String stage = protocol == ProviderProtocol.openai
          ? 'POST /chat/completions'
          : 'POST /messages';
      late _HttpReply chat;
      try {
        chat = await _send(
          client,
          'POST',
          chatUri,
          headers: headers,
          body: _chatBody(protocol, modelId),
        );
      } on Object catch (error) {
        return _failure(stage, watch, _describe(error));
      }
      if (chat.ok) {
        return ConnectionTestResult(
          ok: true,
          stage: stage,
          statusCode: chat.statusCode,
          elapsed: watch.elapsed,
          message: 'HTTP ${chat.statusCode}（/models 返回 ${models.statusCode}，已用 chat 兜底）',
        );
      }
      final String hint = chat.statusCode == 401 || chat.statusCode == 403
          ? '鉴权失败，请检查 API Key'
          : '请检查 Base URL、模型 ID 与协议类型';
      return ConnectionTestResult(
        ok: false,
        stage: stage,
        statusCode: chat.statusCode,
        elapsed: watch.elapsed,
        message: 'HTTP ${chat.statusCode}：$hint${chat.summary.isEmpty ? '' : '；${chat.summary}'}',
      );
    } finally {
      watch.stop();
      client.close(force: true);
    }
  }

  ConnectionTestResult _failure(String stage, Stopwatch watch, String message) =>
      ConnectionTestResult(ok: false, stage: stage, elapsed: watch.elapsed, message: message);

  Map<String, Object?> _chatBody(ProviderProtocol protocol, String modelId) {
    if (protocol == ProviderProtocol.anthropic) {
      return <String, Object?>{
        'model': modelId,
        'max_tokens': 1,
        'messages': <Object?>[
          <String, Object?>{'role': 'user', 'content': 'ping'},
        ],
      };
    }
    return <String, Object?>{
      'model': modelId,
      'max_tokens': 1,
      'stream': false,
      'messages': <Object?>[
        <String, Object?>{'role': 'user', 'content': 'ping'},
      ],
    };
  }

  /// 鉴权头按协议区分：Anthropic 用 `x-api-key` + 版本头，OpenAI 兼容用 Bearer。
  Map<String, String> _authHeaders(ProviderProtocol protocol, String apiKey) {
    if (protocol == ProviderProtocol.anthropic) {
      return <String, String>{'x-api-key': apiKey, 'anthropic-version': '2023-06-01'};
    }
    return <String, String>{'Authorization': 'Bearer $apiKey'};
  }

  Future<_HttpReply> _send(
    HttpClient client,
    String method,
    Uri uri, {
    required Map<String, String> headers,
    Map<String, Object?>? body,
  }) async {
    final HttpClientRequest request = await client.openUrl(method, uri).timeout(timeout);
    headers.forEach(request.headers.set);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      final List<int> bytes = utf8.encode(jsonEncode(body));
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final HttpClientResponse response = await request.close().timeout(timeout);
    final String text = await response.transform(utf8.decoder).join().timeout(timeout);
    return _HttpReply(response.statusCode, text);
  }

  String _describe(Object error) {
    if (error is TimeoutException) return '连接超时（${timeout.inSeconds}s）';
    if (error is SocketException) return '无法连接：${error.message}';
    if (error is FormatException) return 'URL 格式不正确';
    return '请求失败：$error';
  }
}

class _HttpReply {
  _HttpReply(this.statusCode, this.body);

  final int statusCode;
  final String body;

  bool get ok => statusCode >= 200 && statusCode < 300;

  /// 错误响应摘要：压成一行、截断，且不包含请求头。
  String get summary {
    final String flat = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.isEmpty) return '';
    return flat.length <= 160 ? flat : '${flat.substring(0, 160)}…';
  }
}
