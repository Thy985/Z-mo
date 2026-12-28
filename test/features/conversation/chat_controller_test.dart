import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/conversation/chat_controller.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';

import '../../support/chat_fakes.dart';
import '../../support/fakes.dart';

Future<
  ({
    ChatController controller,
    FakeChatTransportFactory factory,
    LocalSessionRepository repository,
    MemorySessionStore store,
  })
>
_pumpController({
  EngineStatus status = const EngineStatus(state: EngineState.ready),
  Duration stopTimeout = const Duration(seconds: 3),
}) async {
  final FakeEngineBridge engine = FakeEngineBridge(status);
  final MemorySessionStore store = MemorySessionStore();
  final LocalSessionRepository repository = LocalSessionRepository(store: store);
  final ChatSession session = repository.create();
  final FakeChatTransportFactory factory = FakeChatTransportFactory();
  final ChatController controller = ChatController(
    engine: engine,
    repository: repository,
    session: session,
    transportFactory: factory,
    stopTimeout: stopTimeout,
  );
  await controller.initialize();
  return (controller: controller, factory: factory, repository: repository, store: store);
}

void main() {
  test('流式回答逐段落库，重开不丢不截断', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '解释一下登录流程'), assistantRow(1, '登录')],
    );
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.delta', 'rowId': 1, 'path': 'text', 'append': '流程分为三步：'},
    ]);
    await controller.flushSaves();

    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    final ChatSession? persisted = await reopened.load(controller.session.id);
    expect(persisted, isNotNull);
    expect(persisted!.title, '解释一下登录流程');
    final ChatBlock assistant = persisted.blocks.firstWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.assistant,
    );
    expect(assistant.text, '登录流程分为三步：');
    expect(assistant.status, ChatBlockStatus.interrupted, reason: '重开后不伪装成仍在流式');
    expect(
      controller.session.blocks
          .firstWhere((ChatBlock block) => block.kind == ChatBlockKind.assistant)
          .status,
      ChatBlockStatus.streaming,
    );
    controller.dispose();
  });

  test('回合结束后写入步骤摘要，并保持完整回答', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '跑一下测试'),
        toolRow(1, 'bash'),
        assistantRow(2, '测试通过。', state: 'complete'),
      ],
      phase: 'running',
    );
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedSuccess')},
    ]);
    await controller.flushSaves();

    expect(controller.session.runState, SessionRunState.idle);
    final ChatBlock summary = controller.session.blocks.firstWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.summary,
    );
    expect(summary.stepCount, 1);
    expect(summary.outputTokens, 48);

    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    final ChatSession? persisted = await reopened.load(controller.session.id);
    expect(persisted!.runState, SessionRunState.idle);
    expect(
      persisted.blocks.firstWhere((ChatBlock b) => b.kind == ChatBlockKind.assistant).text,
      '测试通过。',
    );
    controller.dispose();
  });

  test('发送走真实传输并清空草稿；停止后复位，继续不重复用户消息', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    controller.setDraft('改个 bug');
    await controller.sendText('改个 bug');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '改个 bug'), assistantRow(1, '处理中')],
    );
    expect(result.factory.transport.sent, <String>['改个 bug']);
    expect(controller.session.draft, isEmpty);
    expect(controller.turnActive, isTrue);

    await controller.stop();
    expect(result.factory.transport.stops, 1);
    expect(controller.stopping, isTrue);

    // 引擎确认中断：停止标记必须复位，界面回到「已中断」并出现继续入口。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    expect(controller.stopping, isFalse);
    expect(controller.sending, isFalse);
    expect(controller.turnActive, isFalse);
    expect(controller.session.runState, SessionRunState.interrupted);
    expect(controller.canRetry, isTrue);

    final int blocks = controller.session.blocks.length;
    final int users = controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.user)
        .length;
    await controller.retry();
    expect(result.factory.transport.retried, <String>['1:entity-1']);
    expect(controller.turnActive, isTrue, reason: '继续后回到执行中');
    expect(controller.session.blocks.length, blocks, reason: '继续不新增本地消息');
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length,
      users,
      reason: '继续不重复用户消息',
    );

    // 新回答追加为新块，旧内容不被覆盖。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': assistantRow(5, '新回答')},
    ]);
    final List<String> assistantTexts = controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.assistant)
        .map((ChatBlock block) => block.text)
        .toList();
    expect(assistantTexts, containsAll(<String>['处理中', '新回答']));
    controller.dispose();
  });

  test('手动停止后引擎没有终态帧：超时回落中断，不永久卡在正在停止', () async {
    final result = await _pumpController(stopTimeout: const Duration(milliseconds: 20));
    final ChatController controller = result.controller;
    await controller.sendText('跑一下测试');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '跑一下测试'), assistantRow(1, '执行中')],
    );
    await controller.stop();
    expect(controller.stopping, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(controller.stopping, isFalse);
    expect(controller.turnActive, isFalse);
    expect(controller.session.runState, SessionRunState.interrupted);
    expect(controller.session.lastError, contains('已停止'));
    controller.dispose();
  });

  test('回合完成同样复位停止/执行标记，页面回到空闲', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('写个函数');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '写个函数'), assistantRow(1, '完成')],
      phase: 'running',
    );
    await controller.stop();
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedSuccess')},
    ]);
    expect(controller.stopping, isFalse);
    expect(controller.turnActive, isFalse);
    expect(controller.session.runState, SessionRunState.idle);
    expect(controller.canRetry, isFalse, reason: '已完成回合不给重试入口');
    controller.dispose();
  });

  test('重连 snapshot 没有活跃回合：不凭本地 turnActive 假装执行中', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('继续写');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '继续写'), assistantRow(1, '半截')],
      phase: 'running',
    );
    expect(controller.session.runState, SessionRunState.running);

    // 引擎重启后重连：snapshot 里没有任何活跃行，control 回到 draft。
    result.factory.emitSnapshot(rows: const <Map<String, Object?>>[], phase: 'draft');
    expect(controller.session.runState, SessionRunState.interrupted);
    expect(controller.turnActive, isFalse);
    controller.dispose();
  });

  test('记录真实回合 provider/model 与请求的账号模型', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(
          0,
          '你好',
          requestedProviderId: 'account:zai-start-plan',
          requestedModelId: 'GLM-5.4',
        ),
        assistantRow(1, '你好', state: 'complete', model: 'Hy4.1-flash'),
      ],
      phase: 'completedSuccess',
    );
    expect(controller.session.actualModelId, 'Hy4.1-flash');
    expect(controller.session.requestedProviderId, 'account:zai-start-plan');
    expect(controller.session.requestedModelId, 'GLM-5.4');
    expect(controller.session.modelFallbackDetected, isTrue);
    controller.dispose();
  });

  test('审批只有所点键进入处理中；回执与选择一致', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '跑测试'),
        toolRow(1, 'bash', status: 'pendingApproval'),
      ],
      pendingInteractions: <Map<String, Object?>>[permissionInteraction()],
    );
    expect(controller.approvals.length, 1);
    expect(controller.pendingApprovalCount, 1);

    final ChatApproval approval = controller.approvals.single;
    await controller.resolveApproval(approval, 'always-1');
    expect(result.factory.transport.resolved, <String>['int-1:always-1']);
    expect(approval.status, ChatApprovalStatus.resolved);
    expect(approval.resolvedLabel, '本会话允许');
    expect(controller.pendingApprovalCount, 0);
    controller.dispose();
  });

  test('审批点击后只有被选项进入处理中，回执完成前不可再次点击', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[permissionInteraction()],
    );
    final ChatApproval approval = controller.approvals.single;
    final Completer<void> gate = Completer<void>();
    result.factory.transport.resolveGate = gate;

    final Future<void> pending = controller.resolveApproval(approval, 'always-1');
    await Future<void>.delayed(Duration.zero);
    expect(approval.status, ChatApprovalStatus.submitting);
    expect(approval.selectedOptionId, 'always-1');
    expect(controller.pendingApprovalCount, 1);

    await controller.resolveApproval(approval, 'once-1');
    expect(result.factory.transport.resolved, <String>['int-1:always-1']);

    gate.complete();
    await pending;
    expect(approval.status, ChatApprovalStatus.resolved);
    controller.dispose();
  });

  test('引擎英文审批选项：回执映射中文，提交仍用原始 optionId', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[
        permissionInteraction(englishLabels: true),
      ],
    );
    final ChatApproval approval = controller.approvals.single;
    expect(
      approval.options.map((ChatApprovalOption option) => option.displayLabel),
      <String>['拒绝', '本会话允许', '允许一次'],
    );

    await controller.resolveApproval(approval, 'once-1');
    expect(result.factory.transport.resolved, <String>['int-1:once-1']);
    expect(approval.resolvedLabel, '允许一次');
    controller.dispose();
  });

  test('引擎离开 ready 时审批立即 stale、计数归零且不可复活', () async {
    final FakeEngineBridge engine = FakeEngineBridge(const EngineStatus(state: EngineState.ready));
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final FakeChatTransportFactory factory = FakeChatTransportFactory();
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: repository.create(),
      transportFactory: factory,
    );
    await controller.initialize();
    factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '跑测试'),
        toolRow(1, 'bash', status: 'pendingApproval'),
      ],
      pendingInteractions: <Map<String, Object?>>[permissionInteraction()],
    );
    final ChatApproval approval = controller.approvals.single;

    engine.emit(const EngineStatus(state: EngineState.stopped));
    await Future<void>.delayed(Duration.zero);
    expect(approval.status, ChatApprovalStatus.stale);
    expect(controller.pendingApprovalCount, 0);

    await controller.resolveApproval(approval, 'once-1');
    expect(factory.transport.resolved, isEmpty, reason: 'stale 后不可复活、不可回执');
    controller.dispose();
  });

  test('连接断开：running 回合标 interrupted，内容落库且不自动重放', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '写个函数'), assistantRow(1, '已生成一半')],
    );
    result.factory.closeConnection(StateError('ws closed'));
    await controller.flushSaves();

    expect(controller.connection, ChatConnectionState.offline);
    expect(controller.session.runState, SessionRunState.interrupted);
    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    final ChatSession? persisted = await reopened.load(controller.session.id);
    expect(persisted!.runState, SessionRunState.interrupted);
    expect(
      persisted.blocks.firstWhere((ChatBlock b) => b.kind == ChatBlockKind.assistant).text,
      '已生成一半',
    );
    expect(result.factory.transport.sent, isEmpty, reason: '断连后不自动重放');
    controller.dispose();
  });
}
