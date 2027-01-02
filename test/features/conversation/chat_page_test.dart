import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/model/effective_model_store.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/engine/l2_rpc_client.dart';
import 'package:zcode_mobile/features/attachment/attachment_channel.dart';
import 'package:zcode_mobile/features/attachment/attachment_models.dart';
import 'package:zcode_mobile/features/conversation/chat_controller.dart';
import 'package:zcode_mobile/features/conversation/chat_page.dart';
import 'package:zcode_mobile/features/conversation/chat_transport.dart';
import 'package:zcode_mobile/features/session/chat_diff.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/byok_channel.dart';
import 'package:zcode_mobile/features/settings/model_facts.dart';
import 'package:zcode_mobile/features/workspace/workspace_models.dart';
import 'package:zcode_mobile/ui/components/zmo_composer_shell.dart';

import '../../support/chat_fakes.dart';
import '../../support/fakes.dart';

Future<({FakeChatTransportFactory factory, LocalSessionRepository repository, ChatSession session})>
_pumpChat(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  List<ChatBlock> blocks = const <ChatBlock>[],
  void Function(ChatSession session)? prepare,
  ByokChannel? byokChannel,
  AuthBackend? authBackend,
  ModelObservation? observation,
  VoidCallback? onOpenModel,
  VoidCallback? onRelogin,
  AttachmentPicker? attachmentPicker,
  WorkspaceBrowser? workspaceBrowser,
  ValueChanged<ChatController>? onControllerBackground,
  ChatTransportFactory? transportFactory,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final MemorySessionStore store = MemorySessionStore();
  final LocalSessionRepository repository = LocalSessionRepository(store: store);
  final ChatSession session = repository.create();
  session.blocks.addAll(blocks);
  prepare?.call(session);
  final FakeChatTransportFactory factory = FakeChatTransportFactory();
  final EffectiveModelStore modelStore = EffectiveModelStore(
    observations: repository,
    account: AuthAccountFactsSource(backend: authBackend),
    registry: ByokRegistryFactsSource(channel: byokChannel),
    seed: observation,
  );
  if (observation != null) await repository.saveModelObservation(observation);
  addTearDown(modelStore.dispose);
  modelStore.start();
  await modelStore.refresh();
  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ChatPage(
        key: UniqueKey(),
        session: session,
        repository: repository,
        engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        transportFactory: transportFactory ?? factory,
        modelStore: modelStore,
        onOpenModel: onOpenModel,
        onRelogin: onRelogin,
        attachmentPicker: attachmentPicker,
        workspaceBrowser: workspaceBrowser,
        onControllerBackground: onControllerBackground,
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
  return (factory: factory, repository: repository, session: session);
}

void main() {
  const MethodChannel defaultAuth = MethodChannel('zmo/auth');
  const MethodChannel defaultByok = MethodChannel('zmo/byok');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      defaultAuth,
      (MethodCall call) async => <String, Object?>{'state': 'idle'},
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      defaultByok,
      (MethodCall call) async => <String, Object?>{'configured': false},
    );
  });

  tearDown(() {
    for (final MethodChannel channel in <MethodChannel>[defaultAuth, defaultByok]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    }
  });

  testWidgets('审批卡三键：只点本会话允许，回执与所点一致', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[permissionInteraction()],
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('approval-int-1-deny')), findsOneWidget);
    expect(find.byKey(const Key('approval-int-1-allow-session')), findsOneWidget);
    expect(find.byKey(const Key('approval-int-1-allow-once')), findsOneWidget);

    await tester.tap(find.byKey(const Key('approval-int-1-allow-session')));
    await tester.pumpAndSettle();

    expect(result.factory.transport.resolved, <String>['int-1:always-1']);
    expect(find.textContaining('已处理：本会话允许'), findsOneWidget);
    expect(find.textContaining('待确认'), findsNothing);
  });

  testWidgets('引擎离开 ready 后审批 stale，三键不可点、计数归零', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[permissionInteraction()],
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('待确认 1'), findsOneWidget);

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await tester.pumpAndSettle();

    expect(find.text('已失效'), findsOneWidget);
    expect(find.textContaining('待确认'), findsNothing);
    final OutlinedButton deny = tester.widget<OutlinedButton>(
      find.byKey(const Key('approval-int-1-deny')),
    );
    expect(deny.onPressed, isNull);
    final OutlinedButton once = tester.widget<OutlinedButton>(
      find.byKey(const Key('approval-int-1-allow-once')),
    );
    expect(once.onPressed, isNull);
  });

  testWidgets('上滑后出现回到底部，点击回到底部并隐藏', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      blocks: <ChatBlock>[
        for (int i = 0; i < 24; i++)
          ChatBlock(id: 'a$i', kind: ChatBlockKind.assistant, text: '第 $i 条较长的消息内容，用来把对话撑出滚动区域。'),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-jump-bottom')), findsNothing);

    await tester.drag(find.byKey(const Key('chat-list')), const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-jump-bottom')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat-jump-bottom')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-jump-bottom')), findsNothing);
  });

  testWidgets('中断保留的半截回合摘要默认折叠为用时行', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      blocks: <ChatBlock>[
        ChatBlock(
          id: 'u1',
          kind: ChatBlockKind.user,
          text: '跑一下',
          status: ChatBlockStatus.complete,
        ),
        ChatBlock(
          id: 'a1',
          kind: ChatBlockKind.assistant,
          text: '半截回答',
          status: ChatBlockStatus.failed,
          turnId: 'turn-1',
        ),
        ChatBlock(
          id: 'summary-turn-1',
          kind: ChatBlockKind.summary,
          status: ChatBlockStatus.failed,
          turnId: 'turn-1',
          stepCount: 0,
          durationMs: 4700,
          text: '',
        ),
      ],
    );

    expect(find.text('用时 4.7s'), findsOneWidget);
    expect(find.textContaining('未完成'), findsNothing);
    await tester.tap(find.byKey(const Key('summary-turn-1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('0 步'), findsNothing);
    expect(find.textContaining('用时 4.7s'), findsWidgets);
    expect(find.textContaining('半截回答'), findsOneWidget);
  });

  testWidgets('正常完成的回合摘要默认折叠为用时行', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      blocks: <ChatBlock>[
        ChatBlock(
          id: 'u2',
          kind: ChatBlockKind.user,
          text: '跑一下',
          status: ChatBlockStatus.complete,
        ),
        ChatBlock(
          id: 'summary-turn-2',
          kind: ChatBlockKind.summary,
          status: ChatBlockStatus.complete,
          turnId: 'turn-2',
          stepCount: 2,
          durationMs: 1200,
          text: '',
        ),
      ],
    );
    expect(find.text('用时 1.2s'), findsOneWidget);
    expect(find.textContaining('未完成'), findsNothing);
    await tester.tap(find.byKey(const Key('summary-turn-2')));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 次工具调用'), findsOneWidget);
  });

  testWidgets('360 宽 1.3 字号：消息与输入区不溢出', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      size: const Size(360, 780),
      textScale: 1.3,
      blocks: <ChatBlock>[
        ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '把登录页的错误提示改成中文，并补充一个测试'),
        ChatBlock(
          id: 'a',
          kind: ChatBlockKind.assistant,
          text: '已更新 src/login.ts，并新增 src/login.test.ts。现在错误提示会跟随当前语言。',
        ),
      ],
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('chat-input')), findsOneWidget);
    expect(find.byKey(const Key('chat-send')), findsOneWidget);
  });

  testWidgets('手动停止确认后回到空闲：停止键消失、出现重新发送入口', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '跑测试'), assistantRow(1, '正在处理')],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-stop')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat-stop')));
    await tester.pump();
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-stop')), findsNothing);
    expect(find.byKey(const Key('chat-send')), findsOneWidget);
    expect(find.byKey(const Key('chat-retry')), findsOneWidget);
    expect(find.text('重新发送'), findsOneWidget);
  });

  testWidgets('引擎英文审批选项：按钮与回执都用中文，提交仍是原始 optionId', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[permissionInteraction(englishLabels: true)],
    );
    await tester.pumpAndSettle();
    expect(find.text('Allow once'), findsNothing);
    expect(find.text('允许一次'), findsOneWidget);

    await tester.tap(find.byKey(const Key('approval-int-1-allow-once')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.resolved, <String>['int-1:once-1']);
    expect(find.textContaining('已处理：允许一次'), findsOneWidget);
  });

  testWidgets('稳定态与中断会话：回退提示与两个入口持续显示', (WidgetTester tester) async {
    const MethodChannel byok = MethodChannel('zmo/byok');
    const MethodChannel auth = MethodChannel('zmo/auth');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      byok,
      (MethodCall call) async => <String, Object?>{'configured': false},
    );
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
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        byok,
        null,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        auth,
        null,
      );
    });

    await _pumpChat(
      tester,
      byokChannel: ByokChannel(),
      authBackend: AuthChannel(),
      onOpenModel: () {},
      onRelogin: () {},
      observation: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
      ),
      prepare: (ChatSession session) {
        session
          ..turnModel = const TurnModel(
            providerId: 'byok-developer-amd-com-cn',
            modelId: 'Hy4.1-flash',
          )
          ..runState = SessionRunState.interrupted;
        session.blocks.add(
          ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '继续修', createdAt: DateTime.now()),
        );
      },
    );

    // 连接完成/中断稳定态仍必须保留提示条与两个入口。
    expect(find.byKey(const Key('chat-model-fallback')), findsOneWidget);
    expect(find.textContaining('账号状态待确认'), findsOneWidget);
    expect(find.byKey(const Key('chat-model-switch')), findsOneWidget);
    expect(find.byKey(const Key('chat-model-relogin')), findsOneWidget);
    expect(find.byKey(const Key('chat-retry')), findsOneWidget);
  });

  testWidgets('发送即落盘的首条用户消息只显示一次，连接后发出', (WidgetTester tester) async {
    final result = await _pumpChat(
      tester,
      prepare: (ChatSession session) {
        session.blocks.add(
          ChatBlock(
            id: 'local-user-1',
            kind: ChatBlockKind.user,
            text: '修个 bug',
            status: ChatBlockStatus.complete,
            createdAt: DateTime.now(),
          ),
        );
        session.runState = SessionRunState.running;
        session.pendingInitialSend = const TurnIntent(attemptId: 'att_1', text: '修个 bug');
      },
    );

    expect(result.factory.transport.sent, <String>['修个 bug']);
    expect(
      result.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length,
      1,
    );
  });

  testWidgets('新会话首帧就显示全局 BYOK，不闪账号默认模型', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      observation: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
      ),
      settle: false,
    );

    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.text('账号 · GLM-5.4'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
  });

  testWidgets('旧中断会话直接显示重新发送，不依赖停止状态', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      blocks: <ChatBlock>[
        ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '继续修这个 bug'),
        ChatBlock(
          id: 'a',
          kind: ChatBlockKind.assistant,
          text: '已改一半',
          status: ChatBlockStatus.interrupted,
        ),
      ],
      prepare: (ChatSession session) => session.runState = SessionRunState.interrupted,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-stop')), findsNothing);
    expect(find.byKey(const Key('chat-send')), findsOneWidget);
    expect(find.byKey(const Key('chat-retry')), findsOneWidget);
    expect(find.text('重新发送'), findsOneWidget);
  });

  testWidgets('对话模型 chip 显示真实回退模型，并给账号不可用提示', (WidgetTester tester) async {
    const MethodChannel byok = MethodChannel('zmo/byok');
    const MethodChannel auth = MethodChannel('zmo/auth');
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
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        byok,
        null,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        auth,
        null,
      );
    });

    await _pumpChat(
      tester,
      byokChannel: ByokChannel(),
      authBackend: AuthChannel(),
      observation: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
      ),
      prepare: (ChatSession session) {
        session.turnModel = const TurnModel(
          providerId: 'byok-developer-amd-com-cn',
          modelId: 'Hy4.1-flash',
          requestedProviderId: 'account:zai-start-plan',
          requestedModelId: 'GLM-5.4',
        );
      },
    );

    expect(find.byKey(const Key('chat-model-chip')), findsOneWidget);
    expect(find.text('自定义模型 · Hy4.1-flash'), findsOneWidget);
    expect(find.byKey(const Key('chat-model-fallback')), findsOneWidget);
    expect(find.textContaining('账号状态待确认'), findsOneWidget);
  });

  testWidgets('选择附件显示 chip，可移除；重新打开后仍显示元数据', (WidgetTester tester) async {
    final _FakeAttachmentPicker picker = _FakeAttachmentPicker(<ChatAttachment>[
      const ChatAttachment(
        id: 'a1',
        name: 'screenshot.png',
        mime: 'image/png',
        sizeBytes: 3072,
        localPath: '/data/files/attachments/a1/screenshot.png',
      ),
    ]);
    await _pumpChat(tester, attachmentPicker: picker);
    await tester.tap(find.byKey(const Key('attachment-pick')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment-sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('attachment-sheet-file')));
    await tester.pumpAndSettle();
    expect(picker.pickCalls, 1);
    expect(find.byKey(const Key('attachment-chip-a1')), findsOneWidget);
    expect(find.text('screenshot.png'), findsOneWidget);
    expect(find.textContaining('3.0 KB'), findsOneWidget);

    await tester.tap(find.byKey(const Key('attachment-remove-a1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment-chip-a1')), findsNothing);

    final ChatBlock stored = ChatBlock(
      id: 'u1',
      kind: ChatBlockKind.user,
      text: '看下这张图',
      attachments: <ChatAttachment>[
        const ChatAttachment(
          id: 'a2',
          name: 'diagram.png',
          mime: 'image/png',
          sizeBytes: 2048,
          localPath: '/data/files/attachments/a2/diagram.png',
          remoteRef: 'ref-a2',
        ),
      ],
    );
    await _pumpChat(tester, blocks: <ChatBlock>[stored]);
    expect(find.byKey(const Key('message-attachment-u1-a2')), findsOneWidget);
    expect(find.text('diagram.png'), findsOneWidget);
  });

  testWidgets('对话页打开工作区面板，读取目录', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      workspaceBrowser: _ChatWorkspaceBrowser(
        tree: <String, List<WorkspaceEntry>>{
          '/workspace/project': <WorkspaceEntry>[
            const WorkspaceEntry(
              name: 'README.md',
              path: '/workspace/project/README.md',
              isDirectory: false,
            ),
          ],
        },
      ),
    );
    await tester.tap(find.byKey(const Key('chat-workspace')));
    await tester.pumpAndSettle();
    expect(find.text('工作区'), findsOneWidget);
    expect(find.text('README.md'), findsOneWidget);
  });

  testWidgets('回合 diff 卡展示统计，可进入只读改动页', (WidgetTester tester) async {
    final ChatBlock diffBlock = ChatBlock(
      id: 'diff-turn-1',
      kind: ChatBlockKind.diff,
      turnId: 'turn-1',
      diff: const ChatDiff(
        files: <ChatDiffFile>[
          ChatDiffFile(
            path: 'lib/main.dart',
            additions: 2,
            deletions: 1,
            lines: <String>['@@ -1,1 +1,2 @@', '-old', '+new', '+more'],
          ),
        ],
        truncated: false,
      ),
    );
    await _pumpChat(tester, blocks: <ChatBlock>[diffBlock]);
    expect(find.text('改动了 1 个文件'), findsOneWidget);
    expect(find.byKey(const Key('diff-additions-diff-turn-1')), findsOneWidget);
    expect(find.byKey(const Key('diff-deletions-diff-turn-1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('diff-open-diff-turn-1')));
    await tester.pumpAndSettle();
    expect(find.text('改动'), findsOneWidget);
    expect(find.text('lib/main.dart'), findsNothing, reason: '文件头按行渲染，不是独立标题');
    expect(find.text('── lib/main.dart'), findsOneWidget);
    expect(find.text('+new'), findsOneWidget);
  });

  testWidgets('离开页面时活跃回合控制器交给外层后台保留，仍能收到完成帧', (WidgetTester tester) async {
    ChatController? handed;
    final result = await _pumpChat(
      tester,
      onControllerBackground: (ChatController controller) => handed = controller,
    );
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, 'quicksort'), assistantRow(1, '...')],
      phase: 'running',
    );
    await tester.pump();
    expect(find.byKey(const Key('chat-stop')), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    expect(handed, isNotNull);
    expect(handed!.turnActive, isTrue, reason: '活跃回合不能随页面销毁而关闭连接');

    result.factory.emitSnapshot(phase: 'completedSuccess');
    await tester.pump();
    expect(handed!.session.runState, SessionRunState.idle);
    handed!.dispose();
  });

  testWidgets('Markdown 不露反引号，代码块独立容器；工具行折叠摘要；模型 chip 热区 ≥44dp', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      onOpenModel: () {},
      blocks: <ChatBlock>[
        ChatBlock(
          id: 'a1',
          kind: ChatBlockKind.assistant,
          text: '先看 **重点** 和 `ws_smoke_ping_1`：\n\n```dart\nfinal x = 1;\n```\n\n- 第一项',
        ),
        ChatBlock(
          id: 't1',
          kind: ChatBlockKind.tool,
          title: 'Bash',
          detail: '{"command":"ls -la /data/user/0/x"}',
          status: ChatBlockStatus.success,
        ),
      ],
    );
    expect(find.textContaining('`'), findsNothing);
    expect(find.byKey(const Key('markdown-code-block-0')), findsOneWidget);
    expect(find.textContaining('final x = 1;'), findsOneWidget);
    expect(find.textContaining('{"command"'), findsNothing);
    expect(find.textContaining('列出工作区文件'), findsOneWidget);
    await tester.tap(find.byKey(const Key('tool-t1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('{"command"'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('chat-model-chip'))).height,
      greaterThanOrEqualTo(44),
    );
  });

  testWidgets('已完成可重试状态文案为「已完成」+「再试一次」', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '跑测试'),
        assistantRow(1, '完成', state: 'complete'),
        turnHeaderRow('completedSuccess'),
      ],
      phase: 'completedSuccess',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-retry')), findsOneWidget);
    expect(find.text('再试一次'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.textContaining('本回合已完成，可重试'), findsNothing);
  });
  testWidgets('未闭合 ```java 围栏按普通文本降级，不露出反引号标记', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      blocks: <ChatBlock>[
        ChatBlock(
          id: 'a1',
          kind: ChatBlockKind.assistant,
          text: '继续修复\n\n```java\nSystem.out.println("hi");',
        ),
      ],
    );
    expect(find.textContaining('```'), findsNothing);
    expect(find.textContaining('System.out.println'), findsOneWidget);
  });

  testWidgets('空态：问候 + 4 张示例卡可点回填，无「真实回合」术语', (WidgetTester tester) async {
    await _pumpChat(tester);
    expect(find.text('有什么可以帮你？'), findsOneWidget);
    expect(find.textContaining('真实回合'), findsNothing);
    for (int i = 0; i < 4; i++) {
      expect(find.byKey(Key('chat-example-$i')), findsOneWidget);
    }
    await tester.tap(find.byKey(const Key('chat-example-1')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byKey(const Key('chat-input'))).controller!.text,
      '写个小脚本统计文本词频',
    );
    expect(
      tester.widget<TextField>(find.byKey(const Key('chat-input'))).decoration?.hintText,
      '说点什么，或粘贴报错…',
    );
  });

  testWidgets('审批：待确认按钮可点、固定卡片、详情弹窗、中文 summary、按钮层级与 44dp', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[
        permissionInteraction(summary: 'High risk tools require explicit approval'),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.text('高风险工具需要你明确同意'), findsOneWidget);
    expect(find.text('High risk tools require explicit approval'), findsNothing);
    expect(find.byKey(const Key('chat-pending-approvals')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('chat-pending-approvals'))).height,
      greaterThanOrEqualTo(44),
    );
    // 审批卡固定在 composer 上方（消息流里不再重复待确认卡）。
    expect(find.byKey(const Key('approval-int-1')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('approval-int-1-deny'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byKey(const Key('approval-int-1-allow-once'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(find.byType(FilledButton), findsNothing);
    final OutlinedButton once = tester.widget<OutlinedButton>(
      find.byKey(const Key('approval-int-1-allow-once')),
    );
    expect(once.onPressed, isNotNull);
    expect(
      tester.widget<TextButton>(find.byKey(const Key('approval-int-1-allow-session'))).onPressed,
      isNotNull,
    );
    // 详情弹窗显示完整命令。
    await tester.tap(find.byKey(const Key('approval-int-1-detail')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('approval-detail-sheet')), findsOneWidget);
    expect(find.textContaining('flutter test'), findsWidgets);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    // 点待确认入口不崩溃。
    await tester.tap(find.byKey(const Key('chat-pending-approvals')));
    await tester.pumpAndSettle();
  });

  testWidgets('上滑时新内容到达：回到底部按钮 ≥44dp 并显示「新内容」标记', (WidgetTester tester) async {
    final result = await _pumpChat(
      tester,
      blocks: <ChatBlock>[
        for (int i = 0; i < 24; i++)
          ChatBlock(id: 'a$i', kind: ChatBlockKind.assistant, text: '第 $i 条较长的消息内容，用来把对话撑出滚动区域。'),
      ],
    );
    await tester.drag(find.byKey(const Key('chat-list')), const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-jump-bottom')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('chat-jump-bottom'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byKey(const Key('chat-jump-bottom'))).width,
      greaterThanOrEqualTo(96),
    );
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': assistantRow(99, '新回复内容')},
    ]);
    await tester.pump();
    expect(find.byKey(const Key('chat-jump-bottom-new')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-jump-bottom')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-jump-bottom')), findsNothing);
  });

  testWidgets('首次连接 5s 内只显示正在连接与骨架，不出现重新连接按钮', (WidgetTester tester) async {
    await _pumpChat(tester, transportFactory: _PendingTransportFactory(), settle: false);
    await tester.pump();
    expect(find.text('正在连接…'), findsOneWidget);
    expect(find.byKey(const Key('chat-reconnect')), findsNothing);
    expect(find.byKey(const Key('chat-connecting-skeleton')), findsOneWidget);
  });

  testWidgets('指标边界：缺时长标题为本回合详情，0 步不显示步数', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      blocks: <ChatBlock>[
        ChatBlock(
          id: 'summary-turn-1',
          kind: ChatBlockKind.summary,
          turnId: 'turn-1',
          status: ChatBlockStatus.complete,
          stepCount: 0,
          outputTokens: 1830,
        ),
      ],
    );
    expect(find.text('本回合详情'), findsOneWidget);
    expect(find.textContaining('用时 本回合详情'), findsNothing);
    await tester.tap(find.byKey(const Key('summary-turn-1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('0 步'), findsNothing);
    expect(find.textContaining('约 1830 字'), findsOneWidget);
  });

  testWidgets('360x640@1.3 键盘弹起：收起模型 chip，composer ≤110dp，消息区 ≥1/3 屏', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      size: const Size(360, 640),
      textScale: 1.3,
      blocks: <ChatBlock>[
        for (int i = 0; i < 12; i++)
          ChatBlock(id: 'a$i', kind: ChatBlockKind.assistant, text: '第 $i 条消息内容，用来撑开消息区域。'),
      ],
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 290);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-model-chip')), findsNothing);
    expect(tester.getSize(find.byKey(const Key('chat-composer'))).height, lessThanOrEqualTo(110));
    expect(
      tester.getSize(find.byKey(const Key('chat-list'))).height,
      greaterThanOrEqualTo(640 / 3),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('运行中排队说明与带文字排队键；加附件后给出 SnackBar 与状态提示', (WidgetTester tester) async {
    final _FakeAttachmentPicker picker = _FakeAttachmentPicker(<ChatAttachment>[
      const ChatAttachment(
        id: 'a1',
        name: 'a.txt',
        mime: 'text/plain',
        sizeBytes: 10,
        localPath: '/tmp/a.txt',
      ),
    ]);
    final result = await _pumpChat(tester, attachmentPicker: picker);
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '跑测试'), assistantRow(1, '正在处理')],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-queue-hint')), findsOneWidget);
    expect(find.textContaining('本回合结束自动发送（仅文本）'), findsOneWidget);
    expect(find.text('排队'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('chat-queue-send'))).height,
      greaterThanOrEqualTo(44),
    );
    await tester.enterText(find.byKey(const Key('chat-input')), '排队文本');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-queue-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-queued-turn')), findsOneWidget);
    expect(find.byKey(const Key('chat-queue-hint')), findsNothing);

    // 运行中加附件：仍可点 +，经附件 sheet 选择文件后提示「本回合结束或停止后才能发送」。
    await tester.tap(find.byKey(const Key('attachment-pick')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment-sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('attachment-sheet-file')));
    await tester.pumpAndSettle();
    expect(find.text('附件已添加，本回合结束或停止后才能发送'), findsOneWidget);
    expect(find.byKey(const Key('chat-attachment-running-hint')), findsOneWidget);
    final Tooltip tip = tester.widget<Tooltip>(
      find.ancestor(of: find.byKey(const Key('chat-queue-send')), matching: find.byType(Tooltip)),
    );
    expect(tip.message, '回合进行中，排队仅支持文本');
  });

  testWidgets('胶囊输入壳：对话页使用 ZmoComposerShell，权限 chip 44dp 位于发送键左侧', (WidgetTester tester) async {
    await _pumpChat(tester);
    expect(find.byType(ZmoComposerShell), findsOneWidget);
    expect(find.byKey(const Key('composer-permission-chip')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('composer-permission-chip'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byKey(const Key('composer-permission-chip'))).width,
      greaterThanOrEqualTo(44),
    );
    expect(find.text('逐步确认'), findsOneWidget);
  });

  testWidgets('权限模式面板：四行映射/无确认切换/完全权限确认/失败回滚/不自动批准审批', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[permissionInteraction()],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('approval-int-1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('composer-permission-chip')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('permission-sheet')), findsOneWidget);
    for (final String code in <String>['guarded', 'build', 'plan', 'yolo']) {
      expect(find.byKey(Key('permission-option-$code')), findsOneWidget);
    }
    expect(find.text('逐步确认'), findsWidgets);
    expect(find.text('自动编辑'), findsOneWidget);
    expect(find.text('只读计划'), findsOneWidget);
    expect(find.text('完全权限'), findsOneWidget);

    // build：无确认，即时切换。
    await tester.tap(find.byKey(const Key('permission-option-build')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.switchedModes, <String>['build']);
    expect(find.byKey(const Key('permission-yolo-confirm')), findsNothing);
    await tester.tap(find.byKey(const Key('permission-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('自动编辑'), findsOneWidget);

    // yolo：弹确认框，取消不切换。
    await tester.tap(find.byKey(const Key('composer-permission-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('permission-option-yolo')));
    await tester.pumpAndSettle();
    expect(find.text('开启完全权限？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('permission-yolo-cancel')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.switchedModes, <String>['build']);

    // 确认后切换为 yolo，且不自动批准 pending 审批卡。
    await tester.tap(find.byKey(const Key('permission-option-yolo')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('permission-yolo-confirm')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.switchedModes, <String>['build', 'yolo']);
    expect(result.factory.transport.resolved, isEmpty);
    expect(find.byKey(const Key('approval-int-1')), findsOneWidget);
    await tester.tap(find.byKey(const Key('permission-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('完全权限'), findsOneWidget);

    // 失败回滚：transport 拒绝时 chip 保持原模式并提示。
    result.factory.transport.failModeSwitch = true;
    await tester.tap(find.byKey(const Key('composer-permission-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('permission-option-plan')));
    await tester.pumpAndSettle();
    expect(find.textContaining('切换权限模式失败'), findsWidgets);
    await tester.tap(find.byKey(const Key('permission-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('完全权限'), findsOneWidget);
  });

  testWidgets('首帧 snapshot 的 mode 回显到权限 chip', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      config: <String, Object?>{
        'permission': <String, Object?>{'mode': 'plan'},
      },
    );
    await tester.pumpAndSettle();
    expect(find.text('只读计划'), findsOneWidget);
  });

  testWidgets('附件 sheet 四行：相册/拍照置灰 tooltip，文件可用，剪贴板空时粘贴禁用；chip 去 MIME 且 44dp', (
    WidgetTester tester,
  ) async {
    final _FakeAttachmentPicker picker = _FakeAttachmentPicker(<ChatAttachment>[
      const ChatAttachment(
        id: 'a1',
        name: 'attach_test.txt',
        mime: 'text/plain',
        sizeBytes: 78,
        localPath: '/data/files/attachments/a1/attach_test.txt',
      ),
    ]);
    await _pumpChat(tester, attachmentPicker: picker);
    await tester.tap(find.byKey(const Key('attachment-pick')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment-sheet')), findsOneWidget);
    for (final String key in <String>[
      'attachment-sheet-gallery',
      'attachment-sheet-camera',
      'attachment-sheet-file',
      'attachment-sheet-paste',
    ]) {
      expect(find.byKey(Key(key)), findsOneWidget);
    }
    expect(tester.widget<InkWell>(find.byKey(const Key('attachment-sheet-gallery'))).onTap, isNull);
    expect(tester.widget<InkWell>(find.byKey(const Key('attachment-sheet-camera'))).onTap, isNull);
    expect(tester.widget<InkWell>(find.byKey(const Key('attachment-sheet-paste'))).onTap, isNull);
    expect(tester.widget<InkWell>(find.byKey(const Key('attachment-sheet-file'))).onTap, isNotNull);

    await tester.tap(find.byKey(const Key('attachment-sheet-file')));
    await tester.pumpAndSettle();
    expect(picker.pickCalls, 1);
    expect(find.byKey(const Key('attachment-chip-a1')), findsOneWidget);
    expect(find.text('attach_test.txt'), findsOneWidget);
    expect(find.textContaining('78 B'), findsOneWidget);
    expect(find.textContaining('text/plain'), findsNothing);
    expect(
      tester.getSize(find.byKey(const Key('attachment-remove-a1'))).width,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byKey(const Key('attachment-remove-a1'))).height,
      greaterThanOrEqualTo(44),
    );
  });
}

class _PendingTransportFactory implements ChatTransportFactory {
  @override
  Future<ChatTransport> connect({
    required ChatSession session,
    required void Function(ConversationFrame frame) onFrame,
    required void Function(Object? error) onClosed,
  }) {
    return Completer<ChatTransport>().future;
  }
}

class _FakeAttachmentPicker implements AttachmentPicker {
  _FakeAttachmentPicker(this.items);

  final List<ChatAttachment> items;
  int pickCalls = 0;
  final List<String> deleted = <String>[];
  Set<String>? pruned;

  @override
  Future<List<ChatAttachment>> pick() async {
    pickCalls += 1;
    return items;
  }

  @override
  Future<void> delete(ChatAttachment attachment) async => deleted.add(attachment.id);

  @override
  Future<void> prune(Set<String> referencedIds) async => pruned = referencedIds;
}

class _ChatWorkspaceBrowser implements WorkspaceBrowser {
  _ChatWorkspaceBrowser({required this.tree});

  final Map<String, List<WorkspaceEntry>> tree;

  @override
  Future<String> workspacePath() async => '/workspace/project';

  @override
  Future<List<WorkspaceEntry>> listDirectory(String path) async =>
      tree[path] ?? const <WorkspaceEntry>[];

  @override
  Future<WorkspaceFilePreview> readFile(
    String path, {
    int offset = 0,
    int length = defaultReadBytes,
  }) async => WorkspaceFilePreview(
    path: path,
    content: '',
    offset: 0,
    bytesRead: 0,
    totalBytes: 0,
    truncated: false,
    isBinary: false,
  );

  @override
  Future<void> close() async {}
}
