import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/settings/connection_tester.dart';
import 'package:zcode_mobile/features/settings/provider_config.dart';

/// 本地假端点：只用来验证「GET /models 优先、失败退化 chat、错误摘要不含 Key」。
Future<HttpServer> _serve(Future<void> Function(HttpRequest request) handler) async {
  final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((HttpRequest request) async {
    request.response.headers.contentType = ContentType.json;
    await handler(request);
  });
  return server;
}

void main() {
  test('GET /models 200 时直接通过', () async {
    final HttpServer server = await _serve((HttpRequest request) async {
      request.response.statusCode = 200;
      request.response.write('{"data":[{"id":"Hy4.1-flash"}]}');
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final ConnectionTestResult result = await ConnectionTester().test(
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      apiKey: 'sk-secret-123',
      protocol: ProviderProtocol.openai,
      modelId: 'Hy4.1-flash',
    );

    expect(result.ok, isTrue);
    expect(result.stage, 'GET /models');
    expect(result.statusCode, 200);
    expect(result.message, isNot(contains('sk-secret-123')));
  });

  test('/models 401 时给出鉴权提示且不回显 Key', () async {
    final HttpServer server = await _serve((HttpRequest request) async {
      request.response.statusCode = 401;
      request.response.write('{"error":"invalid api key"}');
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final ConnectionTestResult result = await ConnectionTester().test(
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      apiKey: 'sk-secret-123',
      protocol: ProviderProtocol.openai,
      modelId: 'Hy4.1-flash',
    );

    expect(result.ok, isFalse);
    expect(result.message, contains('401'));
    expect(result.message, contains('API Key'));
    expect(result.message, isNot(contains('sk-secret-123')));
  });

  test('/models 404 时退化为一次极小 chat', () async {
    final HttpServer server = await _serve((HttpRequest request) async {
      if (request.uri.path.endsWith('/models')) {
        request.response.statusCode = 404;
        request.response.write('not found');
        await request.response.close();
        return;
      }
      request.response.statusCode = 200;
      request.response.write('{"choices":[{"message":{"content":"pong"}}]}');
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final ConnectionTestResult result = await ConnectionTester().test(
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      apiKey: 'sk-secret-123',
      protocol: ProviderProtocol.openai,
      modelId: 'Hy4.1-flash',
    );

    expect(result.ok, isTrue);
    expect(result.stage, 'POST /chat/completions');
    expect(result.message, contains('兜底'));
  });

  test('anthropic 协议退化到 /messages', () async {
    final HttpServer server = await _serve((HttpRequest request) async {
      if (request.uri.path.endsWith('/models')) {
        request.response.statusCode = 405;
        await request.response.close();
        return;
      }
      request.response.statusCode = 200;
      request.response.write('{"content":[]}');
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final ConnectionTestResult result = await ConnectionTester().test(
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      apiKey: 'sk-secret-123',
      protocol: ProviderProtocol.anthropic,
      modelId: 'claude-x',
    );

    expect(result.ok, isTrue);
    expect(result.stage, 'POST /messages');
  });

  test('端口不可达时给出连接失败摘要', () async {
    final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final int port = server.port;
    await server.close(force: true);

    final ConnectionTestResult result = await ConnectionTester(timeout: const Duration(seconds: 2))
        .test(
          baseUrl: 'http://127.0.0.1:$port/v1',
          apiKey: 'sk-secret-123',
          protocol: ProviderProtocol.openai,
          modelId: 'm',
        );

    expect(result.ok, isFalse);
    expect(result.message, isNot(contains('sk-secret-123')));
    expect(result.stage, 'GET /models');
  });
}
