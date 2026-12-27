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
}
