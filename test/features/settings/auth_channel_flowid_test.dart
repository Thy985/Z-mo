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

/// 原生冷启动权益事件替身：flowId=0 的 state 快照（无登录流程）。
Map<String, Object?> _coldSnapshot(String planStatus) => <String, Object?>{
  'event': 'state',
  'state': 'idle',
  'signedIn': true,
  'accountLabel': '星辰远征客',
  'defaultModelId': 'GLM-5.4',
  'providerId': 'account:zai-start-plan',
  'accountActive': true,
  'planStatus': planStatus,
  'flowId': 0,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      null,
    );
  });

  test('冷启动权益快照 flowId=0：未登录流程时必须进入 states 流（反例）', () async {
    final AuthChannel auth = AuthChannel(channel: _channel);
    final List<AuthStatus> events = <AuthStatus>[];
    final StreamSubscription<AuthStatus> sub = auth.states.listen(events.add);

    await _emit(_coldSnapshot('no_plan'));
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();

    expect(events, hasLength(1), reason: '缓存命中路径没有登录流程，权益快照不得被 flowId 过滤丢弃');
    expect(events.single.signedIn, isTrue);
    expect(events.single.flowId, 0);
  });

  test('登录流程活跃时，异代次快照仍被过滤，不让旧流程污染新流程', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (MethodCall call) async => call.method == 'start' ? 3 : true,
    );
    final AuthChannel auth = AuthChannel(channel: _channel);
    final List<AuthStatus> events = <AuthStatus>[];
    final StreamSubscription<AuthStatus> sub = auth.states.listen(events.add);
    await auth.start(); // flow 3 活跃

    await _emit(<String, Object?>{..._coldSnapshot('no_plan'), 'flowId': 1});
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty, reason: '活跃登录流程期间，异代次事件仍被过滤');
    await sub.cancel();
  });
}
