import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/app/app.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_controller.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_settings.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/byok_channel.dart';

import '../../support/fakes.dart';

class _RestartEngine implements EngineBridge {
  EngineStatus _status = const EngineStatus(state: EngineState.ready, detail: '127.0.0.1:1');
  final StreamController<EngineStatus> _controller = StreamController<EngineStatus>.broadcast();
  int stops = 0;
  int starts = 0;

  @override
  EngineStatus get status => _status;

  @override
  Stream<EngineStatus> get statusStream => _controller.stream;

  @override
  Future<EngineStatus> refresh() async => _status;

  @override
  Future<EngineStatus> start() async {
    starts += 1;
    _status = const EngineStatus(state: EngineState.ready, detail: '127.0.0.1:2');
    _controller.add(_status);
    return _status;
  }

  @override
  Future<EngineStatus> stop() async {
    stops += 1;
    _status = const EngineStatus(state: EngineState.stopped, detail: '引擎已停止');
    _controller.add(_status);
    return _status;
  }
}

String _initialConfig() => jsonEncode(<String, Object?>{
  'schemaVersion': 1,
  'config': <String, Object?>{
    'providerConfigRules': <String, Object?>{
      'providerRules': <Object?>[
        <String, Object?>{
          'providerId': 'account:zai-start-plan',
          'providerName': 'Z-mo 账号',
          'config': <String, Object?>{
            'access': <String, Object?>{'type': 'zhipu-account'},
            'personalModelIds': <String>['GLM-5.4'],
          },
        },
      ],
    },
    'defaultModelSelection': <String, Object?>{
      'providerId': 'account:zai-start-plan',
      'modelId': 'GLM-5.4',
    },
  },
});

void main() {
  const MethodChannel auth = MethodChannel('zmo/auth');
  const MethodChannel byok = MethodChannel('zmo/byok');
  late Directory temp;
  late File configFile;
  late List<String> written;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('zmo-model-picker');
    configFile = File('${temp.path}/provider_config.json')..writeAsStringSync(_initialConfig());
    written = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => switch (call.method) {
        'status' => <String, Object?>{
          'state': 'idle',
          'signedIn': true,
          'accountLabel': '星辰远征客',
          'defaultModelId': 'GLM-5.4',
          'providerId': 'account:zai-start-plan',
          'accountActive': true,
          'planStatus': 'no_plan',
        },
        'paths' => <String, Object?>{'providerConfig': configFile.path},
        _ => <String, Object?>{},
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => switch (call.method) {
        'status' => <String, Object?>{
          'configured': true,
          'hasKey': true,
          'externalImport': false,
          'providerId': 'byok-developer-amd-com-cn',
          'providerName': 'developer.amd.com.cn',
          'baseUrl': 'https://developer.amd.com.cn/radeon/api/v1',
          'apiType': 'openai-chat-completions',
          'modelIds': <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
          'defaultModelId': 'Hy4.1-flash',
        },
        'loadKey' => 'sk-test',
        'writeConfig' => () {
          final String json = '${(call.arguments as Map)['json']}';
          written.add(json);
          configFile.writeAsStringSync(json);
          return <String, Object?>{
            'path': configFile.path,
            'externalExisted': false,
            'externalRemoved': false,
            'externalNote': '',
          };
        }(),
        _ => <String, Object?>{},
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      null,
    );
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<({_RestartEngine engine, FakeSessionRepository repo})> pumpApp(WidgetTester tester) async {
    final _RestartEngine engine = _RestartEngine();
    final FakeSessionRepository repo = FakeSessionRepository();
    repo.lastModelValue = const ModelObservation(
      providerId: 'byok-developer-amd-com-cn',
      modelId: 'Hy4.1-flash',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
      registryFallback: true,
    );
    await tester.pumpWidget(
      ZCodeApp(
        key: UniqueKey(),
        engineBridge: engine,
        deviceCheckChannel: FakeDeviceChannel(),
        workspaceClient: const FakeWorkspaceClient('/data/ws/default'),
        sessionRepository: repo,
        initialLastModel: repo.lastModelValue,
        appearanceController: AppearanceController(
          initialSettings: AppearanceSettings.defaults,
          lowEndProbe: () async => false,
        ),
        authBackend: AuthChannel(),
        byokChannel: ByokChannel(),
      ),
    );
    await tester.pumpAndSettle();
    return (engine: engine, repo: repo);
  }

  testWidgets('模型面板切 Qwen：写配置+重启引擎生效+保留账号默认，切回账号默认恢复', (WidgetTester tester) async {
    final result = await pumpApp(tester);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);

    await tester.tap(find.byKey(const Key('home-model-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-picker-option-Qwen3.8-Flash-Next')));
    await tester.pumpAndSettle();

    expect(result.engine.stops, 1, reason: '切换后必须重启引擎让新模型生效');
    expect(result.engine.starts, 1);
    expect(written, hasLength(1));
    final Map<String, Object?> saved = (jsonDecode(written.single) as Map).cast<String, Object?>();
    final Map<String, Object?> inner = (saved['config'] as Map).cast<String, Object?>();
    expect((inner['defaultModelSelection'] as Map)['modelId'], 'Qwen3.8-Flash-Next');
    // 账号 Provider 规则与账号默认 sidecar 保留，供 UI 恢复。
    final List<Object?> rules = ((inner['providerConfigRules'] as Map)['providerRules'] as List)
        .cast<Object?>();
    expect(
      rules.any((Object? r) => r is Map && '${r['providerId']}' == 'account:zai-start-plan'),
      isTrue,
    );
    final File sidecar = File('${configFile.path}.zmo-account-default.json');
    expect(sidecar.existsSync(), isTrue);
    expect(sidecar.readAsStringSync(), contains('GLM-5.4'));
    expect(find.text('自定义模型 · Qwen3.8-Flash-Next'), findsOneWidget);
    expect(find.byKey(const Key('home-model-fallback')), findsNothing);

    // 账号 tab 仍指向账号默认 GLM-5.4，点选后恢复 defaultModelSelection 与回退提示。
    await tester.tap(find.byKey(const Key('home-model-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-picker-tab-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model-picker-option-GLM-5.4')), findsOneWidget);
    await tester.tap(find.byKey(const Key('model-picker-option-GLM-5.4')));
    await tester.pumpAndSettle();

    final Map<String, Object?> restored = (jsonDecode(configFile.readAsStringSync()) as Map)
        .cast<String, Object?>();
    final Map<String, Object?> restoredInner = (restored['config'] as Map).cast<String, Object?>();
    expect(restoredInner['defaultModelSelection'], <String, Object?>{
      'providerId': 'account:zai-start-plan',
      'modelId': 'GLM-5.4',
    });
    expect(result.repo.lastModelValue, isNull, reason: 'userSelected 观测必须清除');
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
  });

  testWidgets('脏状态（账号默认被覆盖且无 sidecar）：账号 tab 提供重新登录恢复入口', (WidgetTester tester) async {
    final Map<String, Object?> dirty = (jsonDecode(_initialConfig()) as Map)
        .cast<String, Object?>();
    final Map<String, Object?> inner = (dirty['config'] as Map).cast<String, Object?>();
    inner['defaultModelSelection'] = <String, Object?>{
      'providerId': 'byok-developer-amd-com-cn',
      'modelId': 'Hy4.1-flash',
    };
    configFile.writeAsStringSync(jsonEncode(dirty));
    // 真实脏状态下 AuthStatus 也读 provider_config：默认模型变成 byok/Hy4.1-flash。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => switch (call.method) {
        'status' => <String, Object?>{
          'state': 'idle',
          'signedIn': true,
          'accountLabel': '星辰远征客',
          'defaultModelId': 'Hy4.1-flash',
          'providerId': 'byok-developer-amd-com-cn',
          'accountActive': false,
          'planStatus': 'no_plan',
        },
        'paths' => <String, Object?>{'providerConfig': configFile.path},
        _ => <String, Object?>{},
      },
    );
    await pumpApp(tester);

    await tester.tap(find.byKey(const Key('home-model-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-picker-tab-1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('账号默认模型已被覆盖'), findsOneWidget);
    expect(find.byKey(const Key('model-picker-restore-account')), findsOneWidget);
    expect(find.text('重新登录账号恢复'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model-picker-restore-account')));
    await tester.pumpAndSettle();
    expect(find.text('模型设置'), findsOneWidget);
  });
}
