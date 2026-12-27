import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('zmo/engine');
  final List<String> calls = <String>[];
  Map<String, Object?> statusPayload = <String, Object?>{
    'state': 'stopped',
    'detail': '引擎已停止',
    'autoStartAllowed': true,
  };
  bool blockStart = false;

  setUp(() {
    calls.clear();
    statusPayload = <String, Object?>{
      'state': 'stopped',
      'detail': '引擎已停止',
      'autoStartAllowed': true,
    };
    blockStart = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (MethodCall call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'status':
            return statusPayload;
          case 'start':
            if (blockStart) {
              throw PlatformException(
                code: 'start-blocked',
                message: '应用在后台，系统拒绝启动前台服务（Android 12+），请回到应用后重试',
              );
            }
            return true;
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

  test('原生 stopped 映射为 EngineState.stopped，而不是未准备', () async {
    final PlatformEngineBridge bridge = PlatformEngineBridge(channel: channel);

    final EngineStatus status = await bridge.refresh();

    expect(status.state, EngineState.stopped);
    expect(status.detail, '引擎已停止');
    bridge.dispose();
  });

  test('旧通道值 installing / ready 映射为准备中 / 运行中', () async {
    final PlatformEngineBridge bridge = PlatformEngineBridge(channel: channel);

    statusPayload = <String, Object?>{'state': 'installing', 'detail': '校验并安装运行时'};
    expect((await bridge.refresh()).state, EngineState.installing);

    statusPayload = <String, Object?>{
      'state': 'ready',
      'detail': '127.0.0.1:44429 · v4.2.0',
      'port': 44429,
      'releaseId': '4.2.0-linux-arm64-6b42aa55ebeb',
    };
    final EngineStatus ready = await bridge.refresh();
    expect(ready.state, EngineState.ready);
    expect(ready.port, 44429);
    expect(ready.releaseId, '4.2.0-linux-arm64-6b42aa55ebeb');
    bridge.dispose();
  });

  test('新状态与原因码/回合数/中断标记完整解码', () async {
    final PlatformEngineBridge bridge = PlatformEngineBridge(channel: channel);

    statusPayload = <String, Object?>{
      'state': 'failed',
      'detail': '连续 3 次都无法分配或绑定本机端口，请稍后重试',
      'reasonCode': 'port_unavailable',
      'restartCount': 2,
      'lastExitReason': 'core exited code=1',
      'turnInterrupted': true,
      'autoStartAllowed': false,
    };
    final EngineStatus failed = await bridge.refresh();
    expect(failed.state, EngineState.failed);
    expect(failed.reasonCode, 'port_unavailable');
    expect(failed.restartCount, 2);
    expect(failed.lastExitReason, 'core exited code=1');
    expect(failed.turnInterrupted, isTrue);
    expect(failed.autoStartAllowed, isFalse);

    statusPayload = <String, Object?>{
      'state': 'prepared',
      'detail': '运行时已就绪，等待启动',
      'releaseId': '4.2.0-linux-arm64-6b42aa55ebeb',
    };
    expect((await bridge.refresh()).state, EngineState.prepared);

    statusPayload = <String, Object?>{'state': 'stopping', 'detail': '正在停止引擎…'};
    expect((await bridge.refresh()).state, EngineState.stopping);

    statusPayload = <String, Object?>{
      'state': 'running',
      'detail': '127.0.0.1:44429',
      'runningTaskCount': 1,
      'turnInterrupted': false,
    };
    final EngineStatus running = await bridge.refresh();
    expect(running.state, EngineState.ready);
    expect(running.runningTaskCount, 1);
    bridge.dispose();
  });

  test('start 直接调用原生 start，不额外刷新', () async {
    final PlatformEngineBridge bridge = PlatformEngineBridge(channel: channel);

    await bridge.start();

    expect(calls, <String>['start']);
    bridge.dispose();
  });

  test('后台启动被 FGS 拒绝：状态停在 stopped 并带原因', () async {
    final PlatformEngineBridge bridge = PlatformEngineBridge(channel: channel);
    blockStart = true;

    await bridge.start();

    expect(bridge.status.state, EngineState.stopped);
    expect(bridge.status.detail, contains('应用在后台'));
    bridge.dispose();
  });
}
