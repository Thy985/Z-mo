import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/engine/l2_rpc_client.dart';
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('zmo/engine');
  final List<String> calls = <String>[];
  final List<Object?> turnActiveArgs = <Object?>[];
  Map<String, Object?> statusPayload = <String, Object?>{
    'state': 'stopped',
    'detail': '引擎已停止',
    'autoStartAllowed': true,
  };
  bool blockStart = false;

  setUp(() {
    calls.clear();
    turnActiveArgs.clear();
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
          case 'turnActive':
            turnActiveArgs.add(call.arguments);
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

  test('EngineWorkspaceClient 读写工作区通道：info/list/set/create/remove/reset', () async {
    final List<Map<String, Object?>> requests = <Map<String, Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (MethodCall call) async {
        final Map<String, Object?> args = call.arguments is Map
            ? Map<String, Object?>.from(call.arguments as Map)
            : <String, Object?>{};
        requests.add(<String, Object?>{'method': call.method, ...args});
        switch (call.method) {
          case 'workspace':
            return <String, Object?>{
              'path': '/data/ws/demo',
              'name': 'demo',
              'isDefault': false,
              'fallbackReason': null,
            };
          case 'workspace.list':
            return <String, Object?>{
              'items': <Map<String, Object?>>[
                <String, Object?>{'path': '/data/ws/default', 'name': 'default', 'isDefault': true},
                <String, Object?>{'path': '/data/ws/demo', 'name': 'demo', 'isDefault': false},
              ],
              'current': <String, Object?>{
                'path': '/data/ws/demo',
                'name': 'demo',
                'isDefault': false,
              },
              'fallbackReason': '原工作区不可用，已回退默认工作区',
            };
          case 'workspace.set':
            if (args['path'] == '../bad') {
              throw PlatformException(code: 'invalid_path', message: '路径不能包含 ..');
            }
            return <String, Object?>{'path': '/data/ws/demo', 'name': 'demo', 'isDefault': false};
          case 'workspace.create':
            return <String, Object?>{
              'path': '/data/ws/${args['name']}',
              'name': args['name'],
              'isDefault': false,
            };
          case 'workspace.remove':
            return <String, Object?>{
              'current': <String, Object?>{
                'path': '/data/ws/default',
                'name': 'default',
                'isDefault': true,
              },
            };
          case 'workspace.reset':
            return <String, Object?>{
              'path': '/data/ws/default',
              'name': 'default',
              'isDefault': true,
            };
        }
        return null;
      },
    );

    final EngineWorkspaceClient client = EngineWorkspaceClient(channel: channel);
    final WorkspaceInfo? info = await client.fetchInfo();
    expect(info!.path, '/data/ws/demo');
    expect(info.name, 'demo');
    expect(info.isDefault, isFalse);
    expect(info.fallbackReason, isNull);

    final WorkspaceListResult listed = await client.listWorkspaces();
    expect(listed.items.map((WorkspaceOption o) => o.name), <String>['default', 'demo']);
    expect(listed.current?.name, 'demo');
    expect(listed.fallbackReason, contains('回退默认'));

    final WorkspaceOption switched = await client.setPath('demo');
    expect(switched.name, 'demo');
    expect(requests.last['method'], 'workspace.set');
    expect(requests.last['path'], 'demo');

    final WorkspaceOption created = await client.createWorkspace('new-ws');
    expect(created.name, 'new-ws');
    expect(requests.last['method'], 'workspace.create');
    expect(requests.last['name'], 'new-ws');

    await client.removeWorkspace('demo');
    expect(requests.last['method'], 'workspace.remove');
    expect(requests.last['name'], 'demo');

    final WorkspaceOption reset = await client.resetWorkspace();
    expect(reset.isDefault, isTrue);

    try {
      await client.setPath('../bad');
      fail('应抛出 WorkspaceChangeException');
    } on WorkspaceChangeException catch (error) {
      expect(error.code, 'invalid_path');
      expect(error.message, contains('..'));
    }
  });

  test('workspaceProjectName 用工作区目录名而非固定 Mobile', () {
    expect(
      workspaceProjectName(
        '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/default',
      ),
      'default',
    );
    expect(
      workspaceProjectName(
        '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/demo-1/',
      ),
      'demo-1',
    );
    expect(workspaceProjectName(''), 'Mobile');
  });
  test('reportTurnActive 通过 turnActive 方法上报活跃回合', () async {
    final PlatformEngineBridge bridge = PlatformEngineBridge(channel: channel);
    await bridge.reportTurnActive(true);
    await bridge.reportTurnActive(false);
    expect(calls.where((String m) => m == 'turnActive').length, 2);
    expect(turnActiveArgs, <Object?>[
      <String, Object?>{'active': true},
      <String, Object?>{'active': false},
    ]);
    bridge.dispose();
  });
}
