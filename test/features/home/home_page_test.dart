import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/app/app.dart';
import 'package:zcode_mobile/core/config/app_config.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';

/// 测试替身：只回放给定状态，不触达平台通道。
class _FakeEngineBridge implements EngineBridge {
  _FakeEngineBridge(this._status);

  final EngineStatus _status;
  final StreamController<EngineStatus> _controller = StreamController<EngineStatus>.broadcast();
  int starts = 0;
  int refreshes = 0;

  @override
  EngineStatus get status => _status;

  @override
  Stream<EngineStatus> get statusStream => _controller.stream;

  @override
  Future<EngineStatus> refresh() async {
    refreshes += 1;
    return _status;
  }

  @override
  Future<void> start() async {
    starts += 1;
  }

  @override
  Future<void> stop() async {}
}

void main() {
  const MethodChannel byok = MethodChannel('zmo/byok');
  const MethodChannel auth = MethodChannel('zmo/auth');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => <String, Object?>{'state': 'idle'},
    );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      null,
    );
  });

  testWidgets('首页展示应用定位与"未安装"引擎状态', (WidgetTester tester) async {
    await tester.pumpWidget(ZCodeApp(engineBridge: _FakeEngineBridge(EngineStatus.initial)));
    await tester.pumpAndSettle();

    expect(find.text(AppConfig.appName), findsWidgets);
    expect(find.text(AppConfig.tagline), findsOneWidget);
    expect(find.text('引擎未准备'), findsOneWidget);
    expect(find.text('模型：未配置模型'), findsOneWidget);
  });

  testWidgets('首页展示已保存的 provider 与默认模型', (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async {
        expect(call.method, 'status');
        return <String, Object?>{
          'configured': true,
          'hasKey': true,
          'externalImport': false,
          'providerId': 'byok-developer-amd-com-cn',
          'providerName': 'developer.amd.com.cn',
          'baseUrl': 'https://developer.amd.com.cn/radeon/api/v1',
          'apiType': 'openai-chat-completions',
          'modelIds': <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
          'defaultModelId': 'Hy4.1-flash',
        };
      },
    );
    await tester.pumpWidget(ZCodeApp(engineBridge: _FakeEngineBridge(EngineStatus.initial)));
    await tester.pumpAndSettle();

    expect(find.text('模型：developer.amd.com.cn / Hy4.1-flash'), findsOneWidget);
  });

  testWidgets('登录后首页模型行显示账号', (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'accountLabel': 'dev@example.com',
      },
    );
    await tester.pumpWidget(ZCodeApp(engineBridge: _FakeEngineBridge(EngineStatus.initial)));
    await tester.pumpAndSettle();

    expect(find.text('模型：账号：dev@example.com'), findsOneWidget);
  });

  testWidgets('登录后首页模型行显示账号与账号默认模型', (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'signedIn': true,
        'accountLabel': '星辰远征客',
        'defaultModelId': 'GLM-5.4',
        'providerId': 'account:zai-start-plan',
        'accountActive': true,
      },
    );
    // BYOK 默认与账号默认冲突：首页必须显示账号口径。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{
        'configured': true,
        'hasKey': true,
        'externalImport': false,
        'providerId': 'byok-developer-amd-com-cn',
        'providerName': 'developer.amd.com.cn',
        'defaultModelId': 'Hy4.1-flash',
        'modelIds': <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
      },
    );
    await tester.pumpWidget(ZCodeApp(engineBridge: _FakeEngineBridge(EngineStatus.initial)));
    await tester.pumpAndSettle();

    expect(find.text('模型：账号：星辰远征客 / GLM-5.4'), findsOneWidget);
    expect(find.textContaining('developer.amd.com.cn'), findsNothing);
  });

  testWidgets('账号凭据读取失败时不退回 BYOK 误导', (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'signedIn': false,
        'accountError': '凭据解析失败：IllegalArgumentException',
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{
        'configured': true,
        'hasKey': true,
        'externalImport': false,
        'providerId': 'byok-developer-amd-com-cn',
        'providerName': 'developer.amd.com.cn',
        'defaultModelId': 'Hy4.1-flash',
        'modelIds': <String>['Hy4.1-flash'],
      },
    );
    await tester.pumpWidget(ZCodeApp(engineBridge: _FakeEngineBridge(EngineStatus.initial)));
    await tester.pumpAndSettle();

    expect(find.text('模型：账号状态读取失败'), findsOneWidget);
    expect(find.textContaining('developer.amd.com.cn'), findsNothing);
  });

  testWidgets('引擎停止后展示"引擎已停止"并保留启动入口', (WidgetTester tester) async {
    await tester.pumpWidget(
      ZCodeApp(
        engineBridge: _FakeEngineBridge(
          const EngineStatus(state: EngineState.stopped, detail: '引擎未运行'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('引擎已停止'), findsOneWidget);
    expect(find.text('启动引擎'), findsOneWidget);
  });

  testWidgets('引擎就绪时展示状态与端口说明', (WidgetTester tester) async {
    await tester.pumpWidget(
      ZCodeApp(
        engineBridge: _FakeEngineBridge(
          const EngineStatus(
            state: EngineState.ready,
            detail: '127.0.0.1:44429 · v4.2.0',
            port: 44429,
            releaseId: '4.2.0-linux-arm64-6b42aa55ebeb',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('引擎运行中'), findsOneWidget);
    expect(find.text('127.0.0.1:44429 · v4.2.0'), findsOneWidget);
    expect(find.textContaining('4.2.0-linux-arm64-6b42aa55ebeb'), findsOneWidget);
  });

  testWidgets('运行时已准备但引擎未启动时展示启动入口', (WidgetTester tester) async {
    await tester.pumpWidget(
      ZCodeApp(
        engineBridge: _FakeEngineBridge(
          const EngineStatus(
            state: EngineState.prepared,
            detail: '运行时已就绪，等待启动',
            releaseId: '4.2.0-linux-arm64-6b42aa55ebeb',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('运行时已就绪'), findsOneWidget);
    expect(find.text('启动引擎'), findsOneWidget);
    expect(find.text('停止引擎'), findsNothing);
  });

  testWidgets('停止中展示进度并禁用停止按钮', (WidgetTester tester) async {
    await tester.pumpWidget(
      ZCodeApp(
        engineBridge: _FakeEngineBridge(
          const EngineStatus(state: EngineState.stopping, detail: '正在停止引擎…'),
        ),
      ),
    );
    // 停止中显示无限进度指示器，不能用 pumpAndSettle；先跨过首启门禁的 2s 超时。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('引擎停止中…'), findsOneWidget);
    expect(find.text('正在停止…'), findsOneWidget);
  });

  testWidgets('异常状态展示原因码与已中断回合，不提供自动重放', (WidgetTester tester) async {
    await tester.pumpWidget(
      ZCodeApp(
        engineBridge: _FakeEngineBridge(
          const EngineStatus(
            state: EngineState.failed,
            detail: '连续 3 次都无法分配或绑定本机端口，请稍后重试',
            reasonCode: 'port_unavailable',
            restartCount: 2,
            lastExitReason: 'core exited code=1',
            turnInterrupted: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('引擎异常'), findsOneWidget);
    expect(find.text('原因码：port_unavailable'), findsOneWidget);
    expect(find.textContaining('上次回合已中断'), findsOneWidget);
    expect(find.textContaining('客户端不会自动重放'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('回到前台且运行时就绪时自动启动', (WidgetTester tester) async {
    final _FakeEngineBridge bridge = _FakeEngineBridge(
      const EngineStatus(
        state: EngineState.prepared,
        detail: '运行时已就绪，等待启动',
        autoStartAllowed: true,
      ),
    );
    await tester.pumpWidget(ZCodeApp(engineBridge: bridge));
    await tester.pumpAndSettle();
    expect(bridge.refreshes, 1);
    expect(bridge.starts, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();

    expect(bridge.refreshes, 2);
    expect(bridge.starts, 2);
  });

  testWidgets('用户手动停止后回到前台不自动启动', (WidgetTester tester) async {
    final _FakeEngineBridge bridge = _FakeEngineBridge(
      const EngineStatus(state: EngineState.stopped, detail: '引擎已停止', autoStartAllowed: false),
    );
    await tester.pumpWidget(ZCodeApp(engineBridge: bridge));
    await tester.pumpAndSettle();
    expect(bridge.refreshes, 1);
    expect(bridge.starts, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();

    expect(bridge.refreshes, 2);
    expect(bridge.starts, 0);
  });
}
