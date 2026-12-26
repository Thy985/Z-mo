import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/app/app.dart';
import 'package:zcode_mobile/core/config/app_config.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';

/// 测试替身：只回放给定状态，不触达平台通道。
class _FakeEngineBridge implements EngineBridge {
  _FakeEngineBridge(this._status);

  final EngineStatus _status;
  final StreamController<EngineStatus> _controller = StreamController<EngineStatus>.broadcast();

  @override
  EngineStatus get status => _status;

  @override
  Stream<EngineStatus> get statusStream => _controller.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}
}

void main() {
  testWidgets('首页展示应用定位与"未安装"引擎状态', (WidgetTester tester) async {
    await tester.pumpWidget(ZCodeApp(engineBridge: _FakeEngineBridge(EngineStatus.initial)));
    await tester.pumpAndSettle();

    expect(find.text(AppConfig.appName), findsWidgets);
    expect(find.text(AppConfig.tagline), findsOneWidget);
    expect(find.text('引擎未安装'), findsOneWidget);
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

    expect(find.text('引擎已就绪'), findsOneWidget);
    expect(find.text('127.0.0.1:44429 · v4.2.0'), findsOneWidget);
    expect(find.textContaining('4.2.0-linux-arm64-6b42aa55ebeb'), findsOneWidget);
  });
}
