import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/app/app.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/core/theme/zmo_tokens.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';
import 'package:zcode_mobile/features/onboarding/device_check.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_controller.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_settings.dart';
import 'package:zcode_mobile/ui/components/zmo_brand.dart';
import 'package:zcode_mobile/ui/components/zmo_status_capsule.dart';

import '../../support/fakes.dart';

class _TwoWorkspacesClient extends FakeWorkspaceClient {
  const _TwoWorkspacesClient(super.path);

  @override
  Future<WorkspaceListResult> listWorkspaces() async => const WorkspaceListResult(
    items: <WorkspaceOption>[
      WorkspaceOption(name: 'default', path: '/data/ws/default', isDefault: true),
      WorkspaceOption(name: 'proj-a', path: '/data/ws/proj-a', isDefault: false),
    ],
    current: WorkspaceOption(name: 'default', path: '/data/ws/default', isDefault: true),
  );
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

  Future<AppearanceController> pumpHome(
    WidgetTester tester, {
    required FakeEngineBridge engine,
    AppearanceSettings appearance = AppearanceSettings.defaults,
    List<SessionSummary> sessions = const <SessionSummary>[],
    List<ChatSession> storedSessions = const <ChatSession>[],
    DeviceFacts? facts,
    bool factsAvailable = true,
    String? workspacePath = '/data/user/0/com.zcode.mobile/zmo-app',
    Size size = const Size(390, 844),
    ModelObservation? lastModel,
    EngineWorkspaceClient? workspaceClientOverride,
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final AppearanceController appearanceController = AppearanceController(
      initialSettings: appearance,
      lowEndProbe: () async => false,
    );
    final FakeSessionRepository sessionRepository = FakeSessionRepository(sessions);
    sessionRepository.sessions.addAll(storedSessions);
    sessionRepository.lastModelValue = lastModel;
    await tester.pumpWidget(
      ZCodeApp(
        key: UniqueKey(),
        engineBridge: engine,
        deviceCheckChannel: FakeDeviceChannel(
          factsValue: factsAvailable ? (facts ?? deviceFacts()) : null,
        ),
        workspaceClient: workspaceClientOverride ?? FakeWorkspaceClient(workspacePath),
        sessionRepository: sessionRepository,
        initialLastModel: lastModel,
        appearanceController: appearanceController,
      ),
    );
    if (settle) await tester.pumpAndSettle();
    return appearanceController;
  }

  testWidgets('首页展示字标、引擎三态、真空态与主位', (WidgetTester tester) async {
    await pumpHome(tester, engine: FakeEngineBridge(EngineStatus.initial));

    expect(find.byType(ZmoWordmark), findsOneWidget);
    // 引擎状态只保留顶栏胶囊一处（首页 header 不再重复 LED 读数）。
    expect(find.text('异常'), findsOneWidget);
    expect(find.byKey(const Key('home-engine-readout')), findsNothing);
    expect(find.text('运行时未准备，启动后才能发送。'), findsWidgets);
    expect(find.byKey(const Key('home-empty')), findsOneWidget);
    expect(find.text('还没有会话'), findsOneWidget);
    expect(find.byKey(const Key('home-all-sessions')), findsOneWidget);
    expect(tester.widget<InkWell>(find.byKey(const Key('home-send'))).onTap, isNull);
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
    await pumpHome(tester, engine: FakeEngineBridge(EngineStatus.initial));

    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
  });

  testWidgets('登录后首页模型 chip 显示账号与账号默认模型', (WidgetTester tester) async {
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{'configured': false},
    );
    await pumpHome(tester, engine: FakeEngineBridge(EngineStatus.initial));

    expect(find.text('账号 · GLM-5.4'), findsOneWidget);
  });

  testWidgets('账号已登录但实际跑 BYOK：稳定态首页持续显示回退提示', (WidgetTester tester) async {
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
    // 模拟 BYOK 配置读取失败：仍必须凭实际回合判定回退，不能静默。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => throw PlatformException(code: 'byok_failed'),
    );
    final DateTime now = DateTime.now();
    await pumpHome(
      tester,
      engine: FakeEngineBridge(EngineStatus.initial),
      lastModel: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
      storedSessions: <ChatSession>[
        ChatSession(
          id: 'sess_byok_turn',
          createdAt: now,
          updatedAt: now,
          title: '真实回合',
          blocks: <ChatBlock>[
            ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '你好', createdAt: now),
            ChatBlock(id: 'a', kind: ChatBlockKind.assistant, text: '你好', createdAt: now),
          ],
          turnModel: const TurnModel(
            providerId: 'byok-developer-amd-com-cn',
            modelId: 'Hy4.1-flash',
            registryFallback: true,
          ),
        ),
      ],
    );

    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    expect(find.textContaining('账号状态待确认'), findsOneWidget);
    expect(find.byKey(const Key('home-model-switch')), findsOneWidget);
    expect(find.byKey(const Key('home-model-relogin')), findsOneWidget);
  });

  testWidgets('首页最近任务：中断会话显示已中断而不是已完成', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(EngineStatus.initial),
      sessions: <SessionSummary>[
        SessionSummary(
          id: 'sess_interrupted',
          title: '修个 bug',
          updatedAt: DateTime.now().subtract(const Duration(minutes: 1)),
          state: SessionRunState.interrupted,
        ),
      ],
    );

    expect(find.textContaining('已停止，可继续'), findsOneWidget);
    expect(find.textContaining('已完成'), findsNothing);
  });

  testWidgets('冷启动直接显示最近实际 BYOK 模型，不等重连', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(EngineStatus.initial),
      lastModel: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );

    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.text('账号 · GLM-5.4'), findsNothing);
  });

  testWidgets('真实回合跑在 BYOK：首页模型行显示 BYOK 并提示账号不可用', (WidgetTester tester) async {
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
    final DateTime now = DateTime.now();
    final ChatSession session = ChatSession(
      id: 'sess_real',
      createdAt: now,
      updatedAt: now,
      title: '真实回合',
      blocks: <ChatBlock>[
        ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '你好', createdAt: now),
        ChatBlock(id: 'a', kind: ChatBlockKind.assistant, text: '你好', createdAt: now),
      ],
      turnModel: const TurnModel(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
      ),
    );
    await pumpHome(
      tester,
      engine: FakeEngineBridge(EngineStatus.initial),
      lastModel: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
      storedSessions: <ChatSession>[session],
    );

    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    expect(find.textContaining('账号状态待确认'), findsOneWidget);
    expect(find.byKey(const Key('home-model-switch')), findsOneWidget);
    expect(find.byKey(const Key('home-model-relogin')), findsOneWidget);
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
    await pumpHome(tester, engine: FakeEngineBridge(EngineStatus.initial));

    expect(find.text('账号状态读取失败'), findsOneWidget);
    expect(find.textContaining('developer.amd.com.cn'), findsNothing);
  });

  testWidgets('引擎停止后保留启动入口并禁用发送', (WidgetTester tester) async {
    final FakeEngineBridge engine = FakeEngineBridge(
      const EngineStatus(state: EngineState.stopped, detail: '引擎未运行', autoStartAllowed: false),
    );
    await pumpHome(tester, engine: engine);

    expect(find.text('已停止'), findsOneWidget);
    expect(find.byKey(const Key('home-engine-readout')), findsNothing);
    expect(find.text('引擎已停止，发送前需要启动。'), findsOneWidget);
    expect(find.text('启动引擎'), findsWidgets);
    expect(engine.starts, 0);
    expect(tester.widget<InkWell>(find.byKey(const Key('home-send'))).onTap, isNull);
  });

  testWidgets('引擎就绪时展示真实工作区与空间，输入后可发送', (WidgetTester tester) async {
    final FakeEngineBridge engine = FakeEngineBridge(
      const EngineStatus(
        state: EngineState.ready,
        detail: '127.0.0.1:44429 · v4.2.0',
        port: 44429,
        releaseId: '4.2.0-linux-arm64-6b42aa55ebeb',
      ),
    );
    await pumpHome(
      tester,
      engine: engine,
      facts: deviceFacts(availableBytes: 4 * 1024 * 1024 * 1024),
    );

    expect(find.text('zmo-app'), findsOneWidget);
    expect(find.text('设备剩余 4.0 GB'), findsOneWidget);
    expect(find.text('描述要改的代码，或粘贴报错…'), findsOneWidget);
    expect(find.text('运行中'), findsOneWidget);
    expect(find.text('发送：立即发送'), findsNothing);
    expect(find.text('立即发送'), findsNothing);
    expect(tester.widget<InkWell>(find.byKey(const Key('home-send'))).onTap, isNull);

    await tester.enterText(find.byKey(const Key('home-composer-input')), '修复登录 401');
    await tester.pump();
    expect(tester.widget<InkWell>(find.byKey(const Key('home-send'))).onTap, isNotNull);
  });

  testWidgets('工作区尾段 default 语义化为默认工作区，且首页只保留一处工作区名', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      workspacePath: '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/default',
    );

    expect(find.text('默认工作区'), findsOneWidget, reason: 'header 语义化工作区名');
    expect(find.textContaining('default'), findsNothing, reason: '不向用户暴露内部目录名');
    expect(find.text('在 默认工作区 内读写 · 发送前可查看上下文'), findsOneWidget);
    expect(find.text('发送：立即发送'), findsNothing);
    expect(find.text('立即发送'), findsNothing);
  });

  testWidgets('首页抬头工作区入口可跳转工作区设置页', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      workspacePath: '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/default',
    );

    expect(find.byKey(const Key('home-workspace-entry')), findsOneWidget);
    await tester.tap(find.byKey(const Key('home-workspace-entry')));
    await tester.pumpAndSettle();
    expect(find.text('当前工作区：默认工作区'), findsOneWidget);
    expect(find.byKey(const Key('workspace-create')), findsOneWidget);
  });

  testWidgets('读不到工作区与空间时显示未知，不伪造数据', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      factsAvailable: false,
      workspacePath: null,
    );

    expect(find.text('工作区未知'), findsWidgets);
    expect(find.text('空间未知'), findsOneWidget);
    expect(find.textContaining('GB'), findsNothing);
  });

  testWidgets('异常状态从胶囊打开引擎详情，展示原因码与中断说明', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(
        const EngineStatus(
          state: EngineState.failed,
          detail: '连续 3 次都无法分配或绑定本机端口，请稍后重试',
          reasonCode: 'port_unavailable',
          restartCount: 2,
          lastExitReason: 'core exited code=1',
          turnInterrupted: true,
        ),
      ),
    );

    expect(find.text('引擎异常，发送已暂停。'), findsWidgets);
    await tester.tap(find.byType(ZmoStatusCapsule));
    await tester.pumpAndSettle();

    expect(find.text('引擎详情'), findsOneWidget);
    await tester.tap(find.byKey(const Key('engine-tech-details')));
    await tester.pumpAndSettle();
    expect(find.text('port_unavailable'), findsOneWidget);
    expect(find.text('2 次'), findsOneWidget);
    expect(find.textContaining('刚才的回合被中断了'), findsOneWidget);
    expect(find.text('重新启动'), findsOneWidget);
  });

  testWidgets('最近任务最多 3 条，全部入口显示真实总数', (WidgetTester tester) async {
    final List<SessionSummary> sessions = <SessionSummary>[
      for (int i = 1; i <= 5; i++)
        SessionSummary(
          id: 's$i',
          title: '会话 $i',
          updatedAt: DateTime.now().subtract(Duration(minutes: i)),
          state: SessionRunState.idle,
          unread: i == 1,
        ),
    ];
    await pumpHome(tester, engine: FakeEngineBridge(EngineStatus.initial), sessions: sessions);

    expect(find.text('会话 1'), findsOneWidget);
    expect(find.byKey(const Key('unread-s1')), findsOneWidget);
    expect(find.text('会话 3'), findsOneWidget);
    expect(find.text('会话 4'), findsNothing);
    expect(find.text('全部 5 个'), findsOneWidget);
  });

  testWidgets('抽屉无会话时是真空态，并有新会话入口', (WidgetTester tester) async {
    await pumpHome(tester, engine: FakeEngineBridge(EngineStatus.initial));

    await tester.tap(find.byKey(const Key('topbar-menu')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('drawer-empty')), findsOneWidget);
    expect(find.text('发送第一条消息后，会话会出现在这里。'), findsOneWidget);
    expect(find.byKey(const Key('drawer-new-session')), findsOneWidget);
  });

  testWidgets('360 宽 1.3 字号抽屉不溢出', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(EngineStatus.initial),
      appearance: const AppearanceSettings(fontScale: 1.3),
      size: const Size(360, 780),
    );
    await tester.tap(find.byKey(const Key('topbar-menu')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('drawer-empty')), findsOneWidget);
    expect(find.byKey(const Key('drawer-settings')), findsOneWidget);
  });

  testWidgets('玻璃关档时首页不建 BackdropFilter，标准档保留局部玻璃', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(EngineStatus.initial),
      appearance: const AppearanceSettings(glass: ZmoGlassMode.off),
    );
    expect(find.byType(BackdropFilter), findsNothing);

    await pumpHome(
      tester,
      engine: FakeEngineBridge(EngineStatus.initial),
      appearance: const AppearanceSettings(glass: ZmoGlassMode.standard),
    );
    // 主位 + 顶栏胶囊两处小面积玻璃。
    expect(find.byType(BackdropFilter), findsNWidgets(2));
  });

  testWidgets('1.3 字号 + 360 宽主位不超过 25% 且不溢出', (WidgetTester tester) async {
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      appearance: const AppearanceSettings(fontScale: 1.3),
      size: const Size(360, 780),
    );

    expect(tester.takeException(), isNull);
    final double heroHeight = tester.getSize(find.byKey(const Key('home-hero'))).height;
    expect(heroHeight, lessThanOrEqualTo(780 * 0.25));
  });

  testWidgets('360 宽 1.3 字号：回退提示与两个入口仍可见且不与主位重叠', (WidgetTester tester) async {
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{
        'configured': true,
        'hasKey': true,
        'providerId': 'byok-developer-amd-com-cn',
        'defaultModelId': 'Hy4.1-flash',
        'modelIds': <String>['Hy4.1-flash'],
      },
    );
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      appearance: const AppearanceSettings(fontScale: 1.3),
      size: const Size(360, 780),
      lastModel: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        selectionSource: ModelSelectionSource.fallback,
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    expect(find.byKey(const Key('home-model-switch')), findsOneWidget);
    expect(find.byKey(const Key('home-model-relogin')), findsOneWidget);
    expect(find.text('切换模型'), findsOneWidget);
    expect(find.text('重新登录'), findsOneWidget);

    final Rect notice = tester.getRect(find.byKey(const Key('home-model-fallback')));
    final Rect hero = tester.getRect(find.byKey(const Key('home-hero')));
    expect(notice.top, greaterThanOrEqualTo(0));
    expect(notice.bottom, lessThanOrEqualTo(780));
    expect(notice.bottom, lessThanOrEqualTo(hero.top), reason: '提示不得与主位重叠');
    expect(notice.width, lessThanOrEqualTo(360), reason: '提示不得横向截断');
    expect(hero.bottom, lessThanOrEqualTo(780), reason: '主位不得被提示挤出视口');
    final RenderParagraph noticeText = tester.renderObject<RenderParagraph>(
      find
          .descendant(of: find.byKey(const Key('home-model-fallback')), matching: find.byType(Text))
          .first,
    );
    expect(noticeText.didExceedMaxLines, isFalse, reason: '提示文案不得被省略号截断');
  });

  for (final double scale in <double>[1.0, 1.3]) {
    testWidgets('360x640 宽 ${scale}x：账号提示条（说明行/关闭键/两入口）首屏可见无溢出', (WidgetTester tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        auth,
        (MethodCall call) async => <String, Object?>{
          'state': 'idle',
          'signedIn': true,
          'accountLabel': '星辰远征客',
          'defaultModelId': 'GLM-5.4',
          'providerId': 'account:zai-start-plan',
          'accountActive': true,
          'planStatus': 'unknown',
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        byok,
        (MethodCall call) async => <String, Object?>{
          'configured': true,
          'hasKey': true,
          'providerId': 'byok-developer-amd-com-cn',
          'defaultModelId': 'Hy4.1-flash',
          'modelIds': <String>['Hy4.1-flash'],
        },
      );
      await pumpHome(
        tester,
        engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        appearance: AppearanceSettings(fontScale: scale),
        size: const Size(360, 640),
        lastModel: const ModelObservation(
          providerId: 'byok-developer-amd-com-cn',
          modelId: 'Hy4.1-flash',
          requestedProviderId: 'account:zai-start-plan',
          requestedModelId: 'GLM-5.4',
          registryFallback: true,
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
      expect(find.text('未连接到账号服务，状态待确认；联网后自动重查'), findsOneWidget);
      final Finder close = find.byKey(const Key('home-model-fallback-close'));
      expect(close, findsOneWidget);
      expect(tester.getSize(close).width, greaterThanOrEqualTo(44));
      expect(tester.getSize(close).height, greaterThanOrEqualTo(44));
      expect(find.text('切换模型'), findsOneWidget);
      expect(find.text('重新登录'), findsOneWidget);
      expect(find.byKey(const Key('home-model-switch')), findsOneWidget);
      expect(find.byKey(const Key('home-model-relogin')), findsOneWidget);
      final Rect notice = tester.getRect(find.byKey(const Key('home-model-fallback')));
      final Rect hero = tester.getRect(find.byKey(const Key('home-hero')));
      expect(notice.top, greaterThanOrEqualTo(0));
      expect(notice.bottom, lessThanOrEqualTo(640));
      expect(notice.bottom, lessThanOrEqualTo(hero.top));
      expect(notice.width, lessThanOrEqualTo(360));
      // 360dp 下关闭键尺寸与提示条高度不挤出首屏。
      expect(hero.bottom, lessThanOrEqualTo(640));
    });
  }

  testWidgets('360x640 宽 1.3x：no_plan 提示条可见且无 unknown 说明行', (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      auth,
      (MethodCall call) async => <String, Object?>{
        'state': 'idle',
        'signedIn': true,
        'accountLabel': '星辰远征客',
        'defaultModelId': 'GLM-5.4',
        'providerId': 'account:zai-start-plan',
        'accountActive': true,
        'planStatus': 'no_plan',
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{
        'configured': true,
        'hasKey': true,
        'providerId': 'byok-developer-amd-com-cn',
        'defaultModelId': 'Hy4.1-flash',
        'modelIds': <String>['Hy4.1-flash'],
      },
    );
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      appearance: const AppearanceSettings(fontScale: 1.3),
      size: const Size(360, 640),
      lastModel: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('home-model-fallback')), findsOneWidget);
    expect(find.text('账号无可用套餐，已使用自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.text('未连接到账号服务，状态待确认；联网后自动重查'), findsNothing);
    expect(find.byKey(const Key('home-model-fallback-close')), findsOneWidget);
    expect(find.text('切换模型'), findsOneWidget);
    expect(find.text('重新登录'), findsOneWidget);
    final Rect notice = tester.getRect(find.byKey(const Key('home-model-fallback')));
    final Rect hero = tester.getRect(find.byKey(const Key('home-hero')));
    expect(notice.bottom, lessThanOrEqualTo(hero.top));
    expect(hero.bottom, lessThanOrEqualTo(640));
  });

  testWidgets('360/390/430/1280 明暗与 1.3 字号均无溢出', (WidgetTester tester) async {
    for (final double width in <double>[360, 390, 430, 1280]) {
      for (final ThemeMode mode in <ThemeMode>[ThemeMode.light, ThemeMode.dark]) {
        await pumpHome(
          tester,
          engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
          appearance: AppearanceSettings(fontScale: 1.3, themeMode: mode),
          size: Size(width, 844),
        );
        expect(tester.takeException(), isNull, reason: '$width/$mode');
      }
    }
  });

  testWidgets('回到前台且运行时就绪时自动启动', (WidgetTester tester) async {
    final FakeEngineBridge bridge = FakeEngineBridge(
      const EngineStatus(
        state: EngineState.prepared,
        detail: '运行时已就绪，等待启动',
        autoStartAllowed: true,
      ),
    );
    await pumpHome(tester, engine: bridge);
    expect(bridge.refreshes, 1);
    expect(bridge.starts, 1);

    for (final AppLifecycleState state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    await tester.pump();

    expect(bridge.refreshes, 2);
    expect(bridge.starts, 2);
  });

  testWidgets('用户手动停止后回到前台不自动启动', (WidgetTester tester) async {
    final FakeEngineBridge bridge = FakeEngineBridge(
      const EngineStatus(state: EngineState.stopped, detail: '引擎已停止', autoStartAllowed: false),
    );
    await pumpHome(tester, engine: bridge);
    expect(bridge.refreshes, 1);
    expect(bridge.starts, 0);

    for (final AppLifecycleState state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    await tester.pump();

    expect(bridge.refreshes, 2);
    expect(bridge.starts, 0);
  });

  testWidgets('主题 token 已注册到首页上下文', (WidgetTester tester) async {
    await pumpHome(tester, engine: FakeEngineBridge(EngineStatus.initial));
    final BuildContext context = tester.element(find.byType(ZmoWordmark));
    final ZmoTokens tokens = ZmoTokens.of(context);
    expect(tokens.style.name, 'paper');
  });
  testWidgets('首页一行筛选栏 + 面板状态筛选（44dp、≤56dp），模型 chip 热区 ≥44dp', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      sessions: <SessionSummary>[
        SessionSummary(id: 'r', title: '跑着的', updatedAt: now, state: SessionRunState.running),
        SessionSummary(id: 'f', title: '失败的', updatedAt: now, state: SessionRunState.failed),
        SessionSummary(id: 'd', title: '草稿的', updatedAt: now, hasDraft: true),
      ],
    );
    expect(find.byKey(const Key('home-filter-bar')), findsOneWidget);
    expect(tester.getSize(find.byKey(const Key('home-filter-bar'))).height, lessThanOrEqualTo(56));
    expect(find.byKey(const Key('home-filter-badge')), findsNothing);
    await tester.tap(find.byKey(const Key('home-filter-open')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('filter-sheet')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('filter-status-all'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(tester.getSize(find.byKey(const Key('filter-status-all'))).width, lessThan(390));
    await tester.tap(find.byKey(const Key('filter-status-failed')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('失败的'), findsOneWidget);
    expect(find.text('跑着的'), findsNothing);
    expect(find.byKey(const Key('home-filter-badge')), findsWidgets);

    await tester.tap(find.byKey(const Key('home-filter-open')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-status-draft')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('草稿的'), findsOneWidget);
    await tester.tap(find.byKey(const Key('home-filter-open')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-status-running')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('跑着的'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('home-model-chip'))).height,
      greaterThanOrEqualTo(44),
    );
  });
  testWidgets('首页面板工作区筛选（≥2 工作区才显示）：与状态同源，最近任务仍 ≤3', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      sessions: <SessionSummary>[
        SessionSummary(id: 'd1', title: '默认会话', updatedAt: now, workspace: 'default'),
        SessionSummary(id: 'u1', title: '未记录会话', updatedAt: now),
      ],
    );
    await tester.tap(find.byKey(const Key('home-filter-open')));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const Key('filter-workspace-all'))).height,
      greaterThanOrEqualTo(44),
    );
    await tester.tap(find.byKey(const Key('filter-workspace-unrecorded')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('未记录会话'), findsOneWidget);
    expect(find.text('默认会话'), findsNothing);
    expect(find.text('工作区：未记录'), findsWidgets);
  });
  testWidgets('首页与抽屉筛选同源：含「已移除的工作区」并同步重置', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    await pumpHome(
      tester,
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      sessions: <SessionSummary>[
        SessionSummary(id: 'd1', title: '默认会话', updatedAt: now, workspace: 'default'),
        SessionSummary(id: 'p1', title: '已知会话', updatedAt: now, workspace: 'proj-a'),
        SessionSummary(id: 'r1', title: '已移除会话', updatedAt: now, workspace: 'ghost-ws'),
        SessionSummary(id: 'u1', title: '未记录会话', updatedAt: now),
      ],
      workspaceClientOverride: const _TwoWorkspacesClient('/data/ws/default'),
    );
    await tester.tap(find.byKey(const Key('home-filter-open')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('filter-workspace-removed')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('filter-workspace-removed'))).height,
      greaterThanOrEqualTo(44),
    );
    await tester.tap(find.byKey(const Key('filter-workspace-removed')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('已移除会话'), findsOneWidget);
    expect(find.text('默认会话'), findsNothing);
    expect(find.text('已知会话'), findsNothing);
    expect(find.text('未记录会话'), findsNothing);

    // 抽屉打开后回显同一筛选状态与结果。
    await tester.tap(find.byKey(const Key('topbar-menu')));
    await tester.pumpAndSettle();
    expect(find.text('工作区：已移除的工作区'), findsWidgets);
    expect(find.text('已移除会话'), findsWidgets);
    expect(find.text('默认会话'), findsNothing);
    expect(find.byKey(const Key('drawer-filter-badge')), findsWidgets);

    // 抽屉清除筛选后首页同步恢复全部（同源 ValueNotifier）。
    await tester.tap(find.byKey(const Key('drawer-filter-reset')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('drawer-filter-badge')), findsNothing);
    expect(find.text('全部会话'), findsWidgets);
    expect(find.byKey(const Key('home-filter-badge')), findsNothing);
  });
}
