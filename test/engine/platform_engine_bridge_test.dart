import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('zmo/engine');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (MethodCall call) async {
        switch (call.method) {
          case 'status':
            return <String, Object?>{'state': 'stopped', 'detail': '引擎已停止'};
          case 'start':
            throw PlatformException(
              code: 'start-blocked',
              message: '应用在后台，系统拒绝启动前台服务（Android 12+），请回到应用后重试',
            );
          case 'stop':
            return true;
        }
        return null;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  });

  test('原生 stopped 映射为 EngineState.stopped，而不是未安装', () async {
    final PlatformEngineBridge bridge = PlatformEngineBridge(channel: channel);

    final EngineStatus status = await bridge.refresh();

    expect(status.state, EngineState.stopped);
    expect(status.detail, '引擎已停止');
    bridge.dispose();
  });

  test('后台启动被 FGS 拒绝：状态停在 stopped 并带原因', () async {
    final PlatformEngineBridge bridge = PlatformEngineBridge(channel: channel);

    await bridge.start();

    expect(bridge.status.state, EngineState.stopped);
    expect(bridge.status.detail, contains('应用在后台'));
    bridge.dispose();
  });
}
