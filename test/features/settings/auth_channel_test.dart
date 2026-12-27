import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';

const MethodChannel _channel = MethodChannel('zmo/auth');
const StandardMethodCodec _codec = StandardMethodCodec();

Future<void> _emit(Map<String, Object?> payload) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
    'zmo/auth',
    _codec.encodeMethodCall(MethodCall('authEvent', payload)),
    (ByteData? _) {},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      null,
    );
  });

  test('start 返回前进程就失败：立刻抛 AuthStartException，不等到 60s', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => true,
    );
    final AuthChannel auth = AuthChannel(
      channel: _channel,
      urlTimeout: const Duration(seconds: 60),
    );

    final Future<String> waiting = auth.startAndWaitForUrl();
    // CLI 起不来：只有失败事件，没有 URL。
    unawaited(
      _emit(<String, Object?>{'event': 'state', 'state': 'failed', 'message': '登录失败（exit=1）'}),
    );

    await expectLater(waiting, throwsA(isA<AuthStartException>()));
  });

  test('没有 URL 也没有终态：按 urlTimeout 抛超时', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => true,
    );
    final AuthChannel auth = AuthChannel(
      channel: _channel,
      urlTimeout: const Duration(milliseconds: 120),
    );

    await expectLater(auth.startAndWaitForUrl(), throwsA(isA<TimeoutException>()));
  });

  test('多行输出里出现授权链接后立刻返回', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => true,
    );
    final AuthChannel auth = AuthChannel(channel: _channel, urlTimeout: const Duration(seconds: 5));

    final Future<String> waiting = auth.startAndWaitForUrl();
    await _emit(<String, Object?>{'event': 'line', 'line': '[info] starting login'});
    await _emit(<String, Object?>{
      'event': 'line',
      'line': 'open https://zcode.z.ai/oauth/authorize?flow=abc',
    });

    expect(await waiting, 'https://zcode.z.ai/oauth/authorize?flow=abc');
  });

  test('原文含 32 位 state：返回完整 URL，展示流仍是脱敏副本', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => true,
    );
    final AuthChannel auth = AuthChannel(channel: _channel, urlTimeout: const Duration(seconds: 5));
    final List<String> shown = <String>[];
    final StreamSubscription<String> watch = auth.stdout.listen(shown.add);

    const String state = '0123456789abcdef0123456789abcdef';
    final Future<String> waiting = auth.startAndWaitForUrl();
    await _emit(<String, Object?>{
      'event': 'line',
      'line':
          'https://chat.z.ai/api/oauth/authorize?client_id=zcode-cli'
          '&state=$state&response_type=code',
    });

    final String url = await waiting;
    await watch.cancel();
    // URL 提取走原文：response_type 与完整 state 都在。
    expect(url, contains('response_type=code'));
    expect(url, contains('state=$state'));
    // 展示副本只给日志/UI：state 值被替换，但参数名保留。
    expect(shown, hasLength(1));
    expect(shown.single, isNot(contains(state)));
    expect(shown.single, contains('&state=<token>&response_type=code'));
  });

  test('status 解析账号身份、默认模型与账号 Provider', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'signedIn': true,
        'accountLabel': '星辰远征客',
        'defaultModelId': 'GLM-5.4',
        'providerId': 'account:zai-start-plan',
        'accountActive': true,
        'credentialsExists': true,
      },
    );

    final AuthStatus status = await AuthChannel(channel: _channel).status();

    expect(status.signedIn, isTrue);
    expect(status.accountLabel, '星辰远征客');
    expect(status.defaultModelId, 'GLM-5.4');
    expect(status.providerId, 'account:zai-start-plan');
    expect(status.accountActive, isTrue);
    expect(status.accountError, isEmpty);
  });

  test('flowId：旧流程 failed 晚到不影响新流程的 URL', () async {
    int nextFlow = 1;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => call.method == 'start' ? nextFlow++ : true,
    );
    final AuthChannel auth = AuthChannel(channel: _channel, urlTimeout: const Duration(seconds: 2));

    await auth.start(); // flow 1
    await auth.cancel();

    final Future<String> waiting = auth.startAndWaitForUrl(); // flow 2
    // 旧流程的取消终态/失败晚到，不能当成新流程的终态。
    await _emit(<String, Object?>{
      'event': 'state',
      'state': 'failed',
      'message': '已取消登录',
      'flowId': 1,
    });
    await _emit(<String, Object?>{
      'event': 'line',
      'line': 'https://zcode.z.ai/oauth/authorize?flow=new',
      'flowId': 2,
    });

    expect(await waiting, contains('flow=new'));
  });

  test('canceled 状态抛 AuthCanceledException，与失败区分', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => call.method == 'start' ? 5 : true,
    );
    final AuthChannel auth = AuthChannel(channel: _channel, urlTimeout: const Duration(seconds: 2));

    final Future<String> waiting = auth.startAndWaitForUrl();
    await _emit(<String, Object?>{
      'event': 'state',
      'state': 'canceled',
      'message': '已取消登录',
      'flowId': 5,
    });

    await expectLater(waiting, throwsA(isA<AuthCanceledException>()));
  });

  test('status 解析流程代次', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => <String, Object?>{'state': 'running', 'flowId': 7},
    );

    final AuthStatus status = await AuthChannel(channel: _channel).status();

    expect(status.state, AuthState.running);
    expect(status.flowId, 7);
  });

  test('status 区分凭据缺失与读取失败', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'signedIn': false,
        'accountError': '凭据解析失败：IllegalArgumentException',
      },
    );

    final AuthStatus status = await AuthChannel(channel: _channel).status();

    expect(status.signedIn, isFalse);
    expect(status.accountError, '凭据解析失败：IllegalArgumentException');
  });

  test('旧原生只回 accountLabel：按已登录推断', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'accountLabel': 'dev@example.com',
      },
    );

    final AuthStatus status = await AuthChannel(channel: _channel).status();

    expect(status.signedIn, isTrue);
    expect(status.accountLabel, 'dev@example.com');
  });
}
