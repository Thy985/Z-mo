import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/model_settings_page.dart';

class _FakeEngineBridge implements EngineBridge {
  EngineStatus _status = const EngineStatus(state: EngineState.ready, detail: '127.0.0.1:1');
  final StreamController<EngineStatus> _controller = StreamController<EngineStatus>.broadcast();

  @override
  EngineStatus get status => _status;

  @override
  Stream<EngineStatus> get statusStream => _controller.stream;

  @override
  Future<EngineStatus> refresh() async => _status;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {
    _status = const EngineStatus(state: EngineState.stopped);
    _controller.add(_status);
  }
}

class _FakeAuthBackend implements AuthBackend {
  _FakeAuthBackend(this.value);

  final AuthStatus value;

  @override
  Stream<String> get stdout => const Stream<String>.empty();

  @override
  Stream<AuthStatus> get states => const Stream<AuthStatus>.empty();

  @override
  Future<void> start() async {}

  @override
  Future<String> startAndWaitForUrl() async => 'https://example.com/oauth';

  @override
  Future<void> cancel() async {}

  @override
  Future<AuthStatus> status() async => value;

  @override
  Future<bool> openBrowser(String url) async => true;

  @override
  Future<String> providerConfigPath() async => '/tmp/provider_config.json';
}

void main() {
  const MethodChannel byok = MethodChannel('zmo/byok');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{
        if (call.method == 'status') ...<String, Object?>{
          'configured': true,
          'hasKey': true,
          'externalImport': false,
          'providerId': 'byok-developer-amd-com-cn',
          'providerName': 'developer.amd.com.cn',
          'apiType': 'openai-chat-completions',
          'baseUrl': 'https://developer.amd.com.cn/radeon/api/v1',
          'modelIds': <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
          'defaultModelId': 'Hy4.1-flash',
        },
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      null,
    );
  });

  Future<void> pumpPage(WidgetTester tester, AuthStatus status) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ModelSettingsPage(
          engineBridge: _FakeEngineBridge(),
          authBackend: _FakeAuthBackend(status),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('账号生效：账号卡、供应商与默认模型口径一致', (WidgetTester tester) async {
    await pumpPage(
      tester,
      const AuthStatus(
        state: AuthState.idle,
        signedIn: true,
        accountLabel: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
    );

    expect(find.text('已登录：星辰远征客 · 默认 GLM-5.4'), findsOneWidget);
    // 已登录也必须有重新登录入口（zai 无 refresh token，401 后需要重登）。
    expect(find.text('重新登录'), findsOneWidget);
    expect(find.text('登录'), findsNothing);
    expect(find.text('模型配置：ZCode 账号生效'), findsOneWidget);
    // 只展示账号身份，不暴露内部 provider id。
    expect(find.text('当前使用：ZCode 账号（星辰远征客）'), findsOneWidget);
    expect(find.textContaining('account:zai-start-plan'), findsNothing);
    expect(find.text('BYOK 模型：Hy4.1-flash、Qwen3.8-Flash-Next'), findsOneWidget);
    expect(find.text('默认：GLM-5.4'), findsOneWidget);
    // BYOK 列表不能挂「默认模型」标签（账号生效时默认以 provider_config 为准）。
    expect(find.text('默认模型'), findsNothing);
    // 供应商行不能再显示成 BYOK 的 developer.amd.com.cn。
    expect(find.text('供应商：developer.amd.com.cn'), findsNothing);
  });

  testWidgets('无凭据：显示未登录', (WidgetTester tester) async {
    await pumpPage(tester, const AuthStatus(state: AuthState.idle));

    expect(find.text('未登录（可登录 ZCode 账号，默认使用账号模型）'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
  });

  testWidgets('凭据读取失败：显示失败原因，不误判为未登录', (WidgetTester tester) async {
    await pumpPage(
      tester,
      const AuthStatus(state: AuthState.idle, accountError: '凭据解析失败：IllegalArgumentException'),
    );

    expect(find.text('账号状态读取失败：凭据解析失败：IllegalArgumentException'), findsOneWidget);
    expect(find.text('未登录（可登录 ZCode 账号，默认使用账号模型）'), findsNothing);
  });
}
