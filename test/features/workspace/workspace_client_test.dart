import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/workspace/workspace_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel engine = MethodChannel('zmo/engine');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      engine,
      null,
    );
  });

  test('EngineWorkspaceBrowser.reset 清掉连接缓存，切换后重新读取当前工作区', () async {
    int connectionCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      engine,
      (MethodCall call) async {
        if (call.method != 'connection') return null;
        connectionCalls += 1;
        return <String, Object?>{
          'host': '127.0.0.1',
          'port': 44429,
          'token': 'tok',
          'workspacePath': connectionCalls == 1 ? '/ws/default' : '/ws/demo',
        };
      },
    );
    final EngineWorkspaceBrowser browser = EngineWorkspaceBrowser();
    expect(await browser.workspacePath(), '/ws/default');
    expect(connectionCalls, 1);

    await browser.reset();
    expect(await browser.workspacePath(), '/ws/demo');
    expect(connectionCalls, 2, reason: 'reset 后必须重新读取 connection.workspacePath');
    await browser.close();
  });
}
