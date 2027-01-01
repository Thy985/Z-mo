import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/core/model/effective_model.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/engine/l2_rpc_client.dart';
import 'package:zcode_mobile/features/conversation/chat_controller.dart';
import 'package:zcode_mobile/features/conversation/chat_transport.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';

import '../../support/chat_fakes.dart';
import '../../support/fakes.dart';

Future<
  ({
    ChatController controller,
    FakeEngineBridge engine,
    FakeChatTransportFactory factory,
    LocalSessionRepository repository,
    MemorySessionStore store,
  })
>
_pumpController({
  EngineStatus status = const EngineStatus(state: EngineState.ready),
  Duration stopTimeout = const Duration(seconds: 3),
  void Function(ChatSession session)? prepare,
}) async {
  final FakeEngineBridge engine = FakeEngineBridge(status);
  final MemorySessionStore store = MemorySessionStore();
  final LocalSessionRepository repository = LocalSessionRepository(store: store);
  final ChatSession session = repository.create();
  prepare?.call(session);
  final FakeChatTransportFactory factory = FakeChatTransportFactory();
  final ChatController controller = ChatController(
    engine: engine,
    repository: repository,
    session: session,
    transportFactory: factory,
    stopTimeout: stopTimeout,
  );
  await controller.initialize();
  return (
    controller: controller,
    engine: engine,
    factory: factory,
    repository: repository,
    store: store,
  );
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
    await controller.resendTurn();
    // 中断回合不发 retryTurn，而是把原提示作为新回合发送。
    expect(result.factory.transport.retried, isEmpty);
    expect(result.factory.transport.sent, <String>['改个 bug', '改个 bug']);
    expect(controller.turnActive, isTrue, reason: '重新发送后回到执行中');
    expect(controller.session.blocks.length, blocks, reason: '重新发送不新增本地消息');
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length,
      users,
      reason: '重新发送不重复用户消息',
    );

    // 引擎新回合的 userInput 必须归并到原用户块，不能出现第二条。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': userRow(5, '改个 bug')},
      <String, Object?>{'op': 'row.appended', 'row': assistantRow(6, '新回答')},
    ]);
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length,
      1,
      reason: '引擎 userInput 不得新增气泡',
    );
    expect(
      controller.session.blocks
          .where((ChatBlock block) => block.kind == ChatBlockKind.assistant)
          .map((ChatBlock block) => block.text),
      <String>['处理中', '新回答'],
      reason: '半截保留，新回答另起一段',
    );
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
      pendingInteractions: <Map<String, Object?>>[permissionInteraction(englishLabels: true)],
    );
    final ChatApproval approval = controller.approvals.single;
    expect(approval.options.map((ChatApprovalOption option) => option.displayLabel), <String>[
      '拒绝',
      '本会话允许',
      '允许一次',
    ]);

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

  test('snapshot config/modelTransition：记录真实 BYOK provider/model 与回退并持久化', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '你好'),
        // 行上的 model 是请求侧显示名；权威值在 snapshot.config / modelTransition.to。
        assistantRow(1, '你好', state: 'complete', model: 'GLM-5.4'),
      ],
      phase: 'completedSuccess',
      config: <String, Object?>{'provider': 'byok-developer-amd-com-cn', 'model': 'Hy4.1-flash'},
      withModelTransition: true,
      modelTransition: <String, Object?>{
        'origin': 'registryFallback',
        'from': <String, Object?>{'provider': 'account:zai-start-plan', 'model': 'GLM-5.4'},
        'to': <String, Object?>{'provider': 'byok-developer-amd-com-cn', 'model': 'Hy4.1-flash'},
      },
    );

    // 历史快照只补本会话消息元数据，不能污染全局观测。
    expect(controller.session.actualProviderId, 'byok-developer-amd-com-cn');
    expect(controller.session.actualModelId, 'Hy4.1-flash');
    expect(controller.session.requestedProviderId, 'account:zai-start-plan');
    expect(controller.session.requestedModelId, 'GLM-5.4');
    expect(controller.session.registryFallback, isTrue);
    expect(await result.repository.lastModel(), isNull, reason: '打开已结束的旧会话不得写 lastModel');

    final EffectiveModel model = resolveEffectiveModel(
      account: const AccountFacts(
        signedIn: true,
        label: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
      registry: const RegistryFacts(
        configured: true,
        providerId: 'byok-developer-amd-com-cn',
        defaultModelId: 'Hy4.1-flash',
        modelIds: <String>['Hy4.1-flash'],
      ),
      observation: const ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        registryFallback: true,
      ),
    );
    expect(model.chipLabel, '自定义模型 · Hy4.1-flash');
    expect(model.fallbackNotice, contains('已使用自定义模型 · Hy4.1-flash'));

    await controller.flushSaves();
    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    final ChatSession? persisted = await reopened.load(controller.session.id);
    expect(persisted!.turnModel.providerId, 'byok-developer-amd-com-cn');
    expect(persisted.turnModel.modelId, 'Hy4.1-flash');
    expect(persisted.turnModel.registryFallback, isTrue);
    controller.dispose();
  });

  test('发送被拒不标记已发出：重连只重发一次', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.transport.failSend = true;
    await controller.sendText('你好');

    expect(controller.session.runState, SessionRunState.failed);
    expect(controller.session.pendingInitialSend!.neverSent, isTrue, reason: '被拒不算已发出');

    result.factory.transport.failSend = false;
    result.engine.emit(const EngineStatus(state: EngineState.stopped));
    await Future<void>.delayed(Duration.zero);
    result.engine.emit(const EngineStatus(state: EngineState.ready));
    await controller.reconnect();
    await Future<void>.delayed(Duration.zero);
    expect(result.factory.transport.sent, <String>['你好'], reason: '未发出的首条重连重发一次');
    expect(controller.session.pendingInitialSend!.dispatched, isTrue);

    result.factory.transport.sent.clear();
    await controller.reconnect();
    await Future<void>.delayed(Duration.zero);
    expect(result.factory.transport.sent, isEmpty, reason: '同一 attempt 后续重连不再发');
    controller.dispose();
  });

  test('引擎会话被重建：未发出的意图也不得自动发送', () async {
    final FakeEngineBridge engine = FakeEngineBridge(const EngineStatus(state: EngineState.ready));
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession created = repository.create()
      ..engineSessionId = 'sess_old'
      ..blocks.add(
        ChatBlock(
          id: 'local-user-1',
          kind: ChatBlockKind.user,
          text: '修个 bug',
          status: ChatBlockStatus.complete,
        ),
      )
      ..runState = SessionRunState.running
      ..pendingInitialSend = const TurnIntent(attemptId: 'att_1', text: '修个 bug');
    await repository.save(created);

    final ChatSession loaded = (await LocalSessionRepository(store: store).load(created.id))!;
    final FakeChatTransportFactory factory = FakeChatTransportFactory(engineSessionId: 'sess_new');
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: loaded,
      transportFactory: factory,
    );
    await controller.initialize();
    await Future<void>.delayed(Duration.zero);

    expect(controller.session.engineSessionId, 'sess_new');
    expect(factory.transport.sent, isEmpty, reason: '重建会话绝不能产生 sendText');
    expect(factory.transport.retried, isEmpty);
    expect(controller.session.pendingInitialSend!.dispatched, isTrue);
    controller.dispose();
  });

  test('活跃回合才写全局观测；同回合重复帧按稳定字段去重', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '你好'),
        assistantRow(1, '你好', state: 'streaming'),
      ],
      phase: 'running',
      config: <String, Object?>{'provider': 'byok-developer-amd-com-cn', 'model': 'Hy4.1-flash'},
    );
    final ModelObservation? first = await result.repository.lastModel();
    expect(first!.providerId, 'byok-developer-amd-com-cn');
    expect(first.modelId, 'Hy4.1-flash');
    final DateTime observedAt = first.observedAt!;

    await Future<void>.delayed(const Duration(milliseconds: 5));
    // 同一回合重复 snapshot：稳定字段一致，不得重写 observedAt。
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '你好'),
        assistantRow(1, '你好', state: 'streaming'),
      ],
      phase: 'running',
      config: <String, Object?>{'provider': 'byok-developer-amd-com-cn', 'model': 'Hy4.1-flash'},
    );
    final ModelObservation? second = await result.repository.lastModel();
    expect(second!.observedAt, observedAt, reason: '去重不比 observedAt');
    controller.dispose();
  });

  test('打开旧会话不改 lastModel、不刷 updatedAt/排序（dispose 也不刷）', () async {
    final FakeEngineBridge engine = FakeEngineBridge(const EngineStatus(state: EngineState.ready));
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    const ModelObservation current = ModelObservation(
      providerId: 'byok-developer-amd-com-cn',
      modelId: 'Hy4.1-flash',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
      registryFallback: true,
    );
    await repository.saveModelObservation(current);
    final DateTime oldUpdatedAt = DateTime(2020, 1, 2, 3, 4, 5);
    final ChatSession created = repository.create()
      ..blocks.add(ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '你好'))
      ..blocks.add(ChatBlock(id: 'a', kind: ChatBlockKind.assistant, text: '你好'))
      ..updatedAt = oldUpdatedAt;
    await repository.save(created);

    final ChatSession loaded = (await LocalSessionRepository(store: store).load(created.id))!;
    final FakeChatTransportFactory factory = FakeChatTransportFactory();
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: loaded,
      transportFactory: factory,
    );
    await controller.initialize();
    factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '你好'),
        assistantRow(1, '你好', state: 'complete'),
      ],
      phase: 'completedSuccess',
      config: <String, Object?>{'provider': 'account:zai-start-plan', 'model': 'GLM-5.4'},
    );
    await controller.flushSaves();

    expect(await repository.lastModel(), current, reason: '打开旧会话不得改全局观测');
    expect((await repository.recent()).single.updatedAt, oldUpdatedAt);

    controller.dispose();
    await Future<void>.delayed(Duration.zero);
    final SessionSummary afterDispose = (await LocalSessionRepository(
      store: store,
    ).recent()).single;
    expect(afterDispose.updatedAt, oldUpdatedAt, reason: 'dispose 保存不得刷排序时间');
  });

  test('中断回合没有 retry 目标：重新发送且用户气泡仍只有 1 条', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(3, '继续修这个 bug')],
      phase: 'completedInterrupted',
    );
    expect(controller.session.runState, SessionRunState.interrupted);
    expect(controller.canRetry, isTrue);

    await controller.resendTurn();

    expect(result.factory.transport.retried, isEmpty, reason: '中断行不再发 retryTurn');
    expect(result.factory.transport.sent, <String>['继续修这个 bug']);
    expect(controller.error, isNull);
    expect(
      controller.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length,
      1,
      reason: '重新发送不得新增用户气泡',
    );

    // 引擎新回合回同文本 userInput：必须归并到原气泡。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': userRow(30, '继续修这个 bug')},
    ]);
    expect(
      controller.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length,
      1,
      reason: '引擎 userInput 不得生成第二条用户气泡',
    );
    controller.dispose();
  });

  test('已完成回合重试：staleRevision 刷新一次后成功，不退回重发', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('改个 bug');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '改个 bug'),
        assistantRow(1, '完成回答', state: 'complete'),
      ],
      phase: 'completedSuccess',
    );
    expect(controller.canRetry, isFalse, reason: '已完成回合不再显示重新发送');
    expect(controller.canRetryTurn, isTrue);

    result.factory.transport.staleOnce = true;
    await controller.retry();

    expect(result.factory.transport.resyncs, 1, reason: 'staleRevision 先刷新 snapshot');
    expect(result.factory.transport.retryAttempts, 2, reason: '刷新后只重试一次');
    expect(result.factory.transport.retried, <String>[
      '1:entity-1@3',
      '1:entity-1@4',
    ], reason: '第二次必须用刷新后的 revision');
    expect(result.factory.transport.sent, <String>['改个 bug'], reason: '成功时不退回重发');
    expect(controller.turnActive, isTrue);
    controller.dispose();
  });

  test('已完成回合重试 stale 超时：只报类型化错误，不重发', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '改个 bug'),
        assistantRow(1, '完成回答', state: 'complete'),
      ],
      phase: 'completedSuccess',
    );
    expect(controller.canRetryTurn, isTrue);

    result.factory.transport
      ..failRetry = true
      ..retryErrorKind = ChatTransportErrorKind.staleRevision
      ..retryFailure = '刷新会话快照超时';
    await controller.retry();

    expect(result.factory.transport.sent, isEmpty, reason: 'stale 超时不得重发');
    expect(controller.error, contains('刷新会话快照超时'));
    expect(controller.canRetryTurn, isTrue, reason: '重试入口必须保留');
    expect(controller.turnActive, isFalse);
    controller.dispose();
  });

  Future<({ChatController controller, FakeChatTransportFactory factory})> completed(
    String oldText,
  ) async {
    final result = await _pumpController();
    await result.controller.sendText('继续写');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '继续写'),
        assistantRow(1, oldText, state: 'complete'),
      ],
      phase: 'completedSuccess',
    );
    expect(result.controller.canRetryTurn, isTrue);
    return (controller: result.controller, factory: result.factory);
  }

  test('停止后重新发送：真实中断行不发 retryTurn，半截保留且用户气泡 1 条', () async {
    final result = await _pumpController();
    await result.controller.sendText('继续写');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '继续写'),
        // 真机形状：interrupted 行没有 actions 字段。
        assistantRow(1, '半截', state: 'interrupted', canRetry: null),
      ],
      phase: 'running',
    );
    await result.controller.stop();
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    expect(result.controller.canRetry, isTrue);

    await result.controller.resendTurn();

    expect(result.factory.transport.retried, isEmpty, reason: '中断行不发 retryTurn');
    expect(result.factory.transport.sent, <String>['继续写', '继续写'], reason: '重新发送把原提示作为新回合发送');
    expect(
      result.controller.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length,
      1,
      reason: '重新发送不得新增用户气泡',
    );
    final ChatBlock half = result.controller.session.blocks
        .where((ChatBlock b) => b.kind == ChatBlockKind.assistant)
        .single;
    expect(half.text, '半截', reason: '半截内容必须保留');
    expect(half.status, ChatBlockStatus.failed, reason: '半截标记未完成');
    final ChatBlock summary = result.controller.session.blocks.firstWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.summary,
    );
    expect(summary.status, ChatBlockStatus.failed, reason: '中断回合摘要标未完成');

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': assistantRow(9, '新的完整回答')},
    ]);
    expect(
      result.controller.session.blocks
          .where((ChatBlock b) => b.kind == ChatBlockKind.assistant)
          .length,
      2,
      reason: '新回合回答另起一段，半截仍在',
    );
    result.controller.dispose();
  });

  test('中断只标本回合摘要：历史已完成摘要保持完成', () async {
    final result = await _pumpController();
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.upserted',
        'row': turnHeaderRow('completedSuccess', turnId: 'turn-1'),
      },
    ]);
    final ChatBlock first = result.controller.session.blocks.firstWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.summary,
    );
    expect(first.status, ChatBlockStatus.complete);

    await result.controller.sendText('再来一次');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.upserted',
        'row': turnHeaderRow('completedInterrupted', turnId: 'turn-2'),
      },
    ]);

    expect(first.status, ChatBlockStatus.complete, reason: '历史摘要不得被后续中断改写');
    final ChatBlock second = result.controller.session.blocks.lastWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.summary,
    );
    expect(second.status, ChatBlockStatus.failed, reason: '本回合摘要标未完成');
    result.controller.dispose();
  });

  test('0.9s 强杀无 assistant 行：重新发送直接发出且不增加气泡', () async {
    final result = await _pumpController(
      prepare: (ChatSession session) {
        session.blocks.add(
          ChatBlock(
            id: 'local-user-1',
            kind: ChatBlockKind.user,
            text: '修个 bug',
            status: ChatBlockStatus.complete,
          ),
        );
        session.runState = SessionRunState.interrupted;
        session.pendingInitialSend = const TurnIntent(
          attemptId: 'att_killed',
          text: '修个 bug',
          dispatched: true,
        );
      },
    );
    // 没有任何 assistant 行，也没有可重试目标。
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '修个 bug')],
      phase: 'completedInterrupted',
    );

    await result.controller.resendTurn();

    expect(result.factory.transport.retried, isEmpty);
    expect(result.factory.transport.sent, <String>['修个 bug'], reason: '直接重新发送，不停在草稿');
    expect(result.controller.error, isNull);
    expect(
      result.controller.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length,
      1,
    );
    // 引擎新回合的 userInput 归并到原块，不产生第二条气泡。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': userRow(40, '修个 bug')},
    ]);
    expect(
      result.controller.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length,
      1,
    );
    result.controller.dispose();
  });

  test('误目标防护：最后一条 assistant 不可重试时不重试旧行，改走重新发送', () async {
    final result = await _pumpController();
    await result.controller.sendText('继续写');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '继续写'),
        assistantRow(1, '旧半截', state: 'interrupted', canRetry: null),
        assistantRow(2, '已经完成的新回答', state: 'complete', canRetry: null),
      ],
      phase: 'completedInterrupted',
    );

    await result.controller.resendTurn();

    expect(result.factory.transport.retried, isEmpty, reason: '不能误重试上一段');
    expect(result.factory.transport.sent, <String>['继续写', '继续写']);
    expect(result.controller.error, isNull);
    result.controller.dispose();
  });

  test('重复点重新发送：用户气泡始终 1 条', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '再试一次'),
        assistantRow(1, '半截', state: 'interrupted', canRetry: null),
      ],
      phase: 'completedInterrupted',
    );

    await controller.resendTurn();
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': userRow(10, '再试一次')},
    ]);
    expect(
      controller.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length,
      1,
    );

    // 再次失败后再点重新发送：仍复用同一条用户气泡。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await controller.resendTurn();
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': userRow(11, '再试一次')},
    ]);
    expect(
      controller.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length,
      1,
      reason: '重复重新发送也不得新增气泡',
    );
    expect(result.factory.transport.retried, isEmpty);
    controller.dispose();
  });

  test('0.9s 后手动草稿重发：同文本复用原气泡，不出现两条', () async {
    final result = await _pumpController(
      prepare: (ChatSession session) {
        session.blocks.add(
          ChatBlock(
            id: 'local-user-killed',
            kind: ChatBlockKind.user,
            text: '修个 bug',
            status: ChatBlockStatus.complete,
          ),
        );
        session.runState = SessionRunState.interrupted;
      },
    );
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '修个 bug')],
      phase: 'completedInterrupted',
    );

    // 用户没有点「重新发送」，而是把草稿手动再发一次。
    await result.controller.sendText('修个 bug');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': userRow(1, '修个 bug')},
    ]);

    expect(
      result.controller.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length,
      1,
      reason: '草稿重发也必须复用原气泡',
    );
    result.controller.dispose();
  });

  test('继续并块：累计文本用新文本整体替换', () async {
    final setup = await completed('半截');
    await setup.controller.retry();
    setup.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': assistantRow(5, '半截 + 完整回答')},
    ]);
    final List<ChatBlock> assistants = setup.controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.assistant)
        .toList();
    expect(assistants, hasLength(1));
    expect(assistants.single.text, '半截 + 完整回答');
    expect(setup.factory.transport.sent, <String>['继续写'], reason: '继续不重发消息');
    setup.controller.dispose();
  });

  test('继续并块：新文本是已有文本的后缀时保留已有内容', () async {
    final setup = await completed('旧半截回答');
    await setup.controller.retry();
    setup.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': assistantRow(5, '回答')},
    ]);
    final List<ChatBlock> assistants = setup.controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.assistant)
        .toList();
    expect(assistants, hasLength(1));
    expect(assistants.single.text, '旧半截回答');
    setup.controller.dispose();
  });

  test('继续并块：全新回答替换旧半截，不粘连', () async {
    final setup = await completed('旧半截');
    await setup.controller.retry();
    setup.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': assistantRow(5, '全新的回答')},
    ]);
    final List<ChatBlock> assistants = setup.controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.assistant)
        .toList();
    expect(assistants, hasLength(1));
    expect(assistants.single.text, '全新的回答');
    expect(assistants.single.text, isNot(contains('旧半截')));
    setup.controller.dispose();
  });

  test('继续并块：ACK 之前先到的 assistant delta 也写入原块', () async {
    final setup = await completed('旧半截');
    final Completer<void> gate = Completer<void>();
    setup.factory.transport.retryGate = gate;
    final Future<void> pending = setup.controller.retry();
    await Future<void>.delayed(Duration.zero);

    // retry ACK 还没回来，引擎已先推一段续写内容。
    setup.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': assistantRow(5, '旧半截 + 续写')},
    ]);
    final List<ChatBlock> assistants = setup.controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.assistant)
        .toList();
    expect(assistants, hasLength(1), reason: 'ACK 前到达也不得新建第二段');
    expect(assistants.single.text, '旧半截 + 续写');

    gate.complete();
    await pending;
    setup.controller.dispose();
  });

  test('继续并块：incoming 是更短前缀时不截断已有内容', () async {
    final setup = await completed('完整的回答内容');
    await setup.controller.retry();
    setup.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': assistantRow(5, '完整的')},
    ]);
    final ChatBlock assistant = setup.controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.assistant)
        .single;
    expect(assistant.text, '完整的回答内容', reason: '更短前缀不得截断');
    setup.controller.dispose();
  });

  test('继续失败后清空并块状态，下次继续不串块', () async {
    final setup = await completed('旧半截');
    setup.factory.transport
      ..failRetry = true
      ..retryErrorKind = ChatTransportErrorKind.staleRevision
      ..retryFailure = '刷新会话快照超时';
    await setup.controller.retry();
    expect(setup.controller.error, contains('刷新会话快照超时'));

    setup.factory.transport.failRetry = false;
    await setup.controller.retry();
    setup.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': assistantRow(5, '新回合回答')},
    ]);
    final List<ChatBlock> assistants = setup.controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.assistant)
        .toList();
    expect(assistants, hasLength(1));
    expect(assistants.single.text, '新回合回答');
    setup.controller.dispose();
  });

  test('会话已显式选择 BYOK：旧 snapshot 不得把来源降级成 fallback', () async {
    final result = await _pumpController(
      prepare: (ChatSession session) {
        session
          ..engineSessionId = 'sess_engine_test'
          // 旧回合的 requested 已丢失，只剩「用户显式选了 BYOK」这一事实。
          ..turnModel = const TurnModel(selectionSource: ModelSelectionSource.userSelected);
      },
    );
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '你好'),
        assistantRow(
          1,
          '你好',
          state: 'streaming',
          model: 'Hy4.1-flash',
          providerId: 'byok-developer-amd-com-cn',
        ),
      ],
      config: <String, Object?>{'provider': 'byok-developer-amd-com-cn', 'model': 'Hy4.1-flash'},
      phase: 'running',
    );

    expect(controller.session.turnModel.selectionSource, ModelSelectionSource.userSelected);
    expect(controller.session.turnModel.registryFallback, isFalse);

    // 新回合确实请求账号默认却跑在 BYOK：这才是新的回退事实，允许降级。
    controller.session.turnModel = const TurnModel(
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
      selectionSource: ModelSelectionSource.userSelected,
    );
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(2, '再来一次'),
        assistantRow(
          3,
          '答',
          state: 'streaming',
          model: 'Hy4.1-flash',
          providerId: 'byok-developer-amd-com-cn',
        ),
      ],
      config: <String, Object?>{'provider': 'byok-developer-amd-com-cn', 'model': 'Hy4.1-flash'},
      phase: 'running',
    );
    expect(controller.session.turnModel.selectionSource, ModelSelectionSource.fallback);
    expect(controller.session.turnModel.registryFallback, isTrue);
    controller.dispose();
  });

  test('发送后 0.9s 强杀：持久化为未完成回合，冷启动重新发送且用户消息 1 条', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('修个 bug');
    // 0.9s 内被杀：只有用户消息，引擎还没吐助手内容。
    await Future<void>.delayed(const Duration(milliseconds: 900));
    await controller.flushSaves();

    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    final ChatSession? loaded = await reopened.load(controller.session.id);
    expect(loaded!.runState, SessionRunState.interrupted);
    expect(loaded.lastError, contains('上次发送未完成，可继续'));
    expect(loaded.firstUserText, '修个 bug');
    expect(loaded.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length, 1);

    // 冷启动后继续：重发原消息，不再新增用户气泡。
    final FakeChatTransportFactory factory = FakeChatTransportFactory();
    final ChatController resumed = ChatController(
      engine: result.engine,
      repository: reopened,
      session: loaded,
      transportFactory: factory,
    );
    await resumed.initialize();
    expect(resumed.canRetry, isTrue);
    // 首页摘要读同一状态源：中断而不是已完成。
    expect((await reopened.recent()).single.state, SessionRunState.interrupted);
    await resumed.resendTurn();
    expect(factory.transport.retried, isEmpty, reason: '无 assistant 行不发 retryTurn');
    expect(factory.transport.sent, <String>['修个 bug'], reason: '直接重新发送原提示');

    // 引擎新回合先回同文本 userInput：必须归并，页面仍 1 条用户消息。
    factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': userRow(0, '修个 bug')},
      <String, Object?>{'op': 'row.appended', 'row': assistantRow(1, '修好了')},
    ]);
    expect(
      resumed.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length,
      1,
    );
    expect(
      resumed.session.blocks
          .firstWhere((ChatBlock block) => block.kind == ChatBlockKind.assistant)
          .text,
      '修好了',
    );
    resumed.dispose();
    controller.dispose();
  });

  test('发送后 1.9s 强杀：保留已生成内容，回落中断而不是已完成', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('写个函数');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '写个函数'), assistantRow(1, '正在生成一半')],
    );
    await Future<void>.delayed(const Duration(milliseconds: 1900));
    await controller.flushSaves();

    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    final ChatSession? loaded = await reopened.load(controller.session.id);
    expect(loaded!.runState, SessionRunState.interrupted);
    expect(loaded.lastError, contains('上次运行中断'));
    expect(
      loaded.blocks.firstWhere((ChatBlock block) => block.kind == ChatBlockKind.assistant).text,
      '正在生成一半',
    );
    controller.dispose();
  });

  test('重连只保留中断态，不自动继续/重发', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('写个函数');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '写个函数'), assistantRow(1, '一半')],
      phase: 'running',
    );
    expect(result.factory.transport.sent, <String>['写个函数']);

    result.factory.transport.sent.clear();
    await controller.reconnect();
    await Future<void>.delayed(Duration.zero);

    expect(result.factory.transport.sent, isEmpty, reason: '重连不得自动重发用户消息（自动续跑只能来自服务端回放）');
    controller.dispose();
  });

  test('从引擎详情弹层启动：引擎 ready 后对话页自动重连', () async {
    final FakeEngineBridge engine = FakeEngineBridge(
      const EngineStatus(state: EngineState.starting),
    );
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create();
    await repository.save(session);
    final FakeChatTransportFactory factory = FakeChatTransportFactory();
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: session,
      transportFactory: factory,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.connection, ChatConnectionState.offline);
    expect(factory.connects, 0);

    // 其他入口（引擎详情弹层）把引擎拉起：不需要在对话页点按钮。
    engine.emit(const EngineStatus(state: EngineState.ready));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(factory.connects, 1, reason: '引擎 ready 即自动重连');
    expect(controller.connection, ChatConnectionState.ready);
    expect(factory.transport.sent, isEmpty, reason: '重连只恢复订阅与快照');
  });

  test('旧连接的迟到 close/帧不影响新连接', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    expect(result.factory.closedHandlers, hasLength(1));
    await controller.reconnect();
    expect(result.factory.closedHandlers, hasLength(2));
    expect(controller.connection, ChatConnectionState.ready);

    final int blocks = controller.session.blocks.length;
    // 上一代连接的迟到帧、迟到 close 都必须被丢弃。
    result.factory.frameHandlers[0](
      ConversationFrame(
        topic: 'conversation/old',
        subscriptionId: 'sub-old',
        fromSeq: 0,
        toSeq: 0,
        payload: <String, Object?>{
          'kind': 'deltas',
          'deltas': <Map<String, Object?>>[
            <String, Object?>{'op': 'row.appended', 'row': assistantRow(9, '过期内容')},
          ],
        },
      ),
    );
    result.factory.closedHandlers[0](StateError('late close'));
    await Future<void>.delayed(Duration.zero);

    expect(controller.connection, ChatConnectionState.ready, reason: '迟到 close 必须忽略');
    expect(controller.session.blocks.length, blocks, reason: '迟到帧必须忽略');

    result.factory.closedHandlers[1](StateError('current close'));
    await Future<void>.delayed(Duration.zero);
    expect(controller.connection, ChatConnectionState.offline);
    controller.dispose();
  });

  test('旧 transport 关闭抛错不阻断新连接', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.transport.failClose = true;

    await controller.reconnect();

    expect(controller.connection, ChatConnectionState.ready);
    expect(result.factory.connects, greaterThanOrEqualTo(2));
    controller.dispose();
  });

  test('连接失败但引擎仍 ready：有界退避后自动恢复', () async {
    final FakeEngineBridge engine = FakeEngineBridge(
      const EngineStatus(state: EngineState.starting),
    );
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create();
    final FakeChatTransportFactory factory = FakeChatTransportFactory()..failConnect = true;
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: session,
      transportFactory: factory,
      readyRetryDelay: const Duration(milliseconds: 10),
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    engine.emit(const EngineStatus(state: EngineState.ready));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(factory.connects, 1);
    expect(controller.connection, ChatConnectionState.failed);

    // 引擎没退出 ready，但允许一次有界退避重试，不能停在 failed 等用户手点。
    factory.failConnect = false;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(factory.connects, greaterThanOrEqualTo(2));
    expect(controller.connection, ChatConnectionState.ready);
  });

  test('按钮启动 + ready 事件只连接一次', () async {
    final FakeEngineBridge engine = FakeEngineBridge(
      const EngineStatus(state: EngineState.starting),
      readyOnStart: true,
    );
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create();
    final FakeChatTransportFactory factory = FakeChatTransportFactory();
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: session,
      transportFactory: factory,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    await controller.startEngineAndConnect();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(factory.connects, 1, reason: 'ready 已自动连接时按钮不得再连');
    expect(controller.connection, ChatConnectionState.ready);
  });

  test('连续 ready 事件只自动连接一次', () async {
    final FakeEngineBridge engine = FakeEngineBridge(
      const EngineStatus(state: EngineState.starting),
    );
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create();
    final FakeChatTransportFactory factory = FakeChatTransportFactory();
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: session,
      transportFactory: factory,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    engine.emit(const EngineStatus(state: EngineState.ready));
    engine.emit(const EngineStatus(state: EngineState.ready));
    engine.emit(const EngineStatus(state: EngineState.ready));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(factory.connects, 1, reason: '连续 ready 不得重复连接');
    expect(controller.connection, ChatConnectionState.ready);
  });

  test('连接失败后重复 ready 不形成重试风暴', () async {
    final FakeEngineBridge engine = FakeEngineBridge(
      const EngineStatus(state: EngineState.starting),
    );
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create();
    final FakeChatTransportFactory factory = FakeChatTransportFactory()..failConnect = true;
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: session,
      transportFactory: factory,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    engine.emit(const EngineStatus(state: EngineState.ready));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(factory.connects, 1);
    expect(controller.connection, ChatConnectionState.failed);

    engine.emit(const EngineStatus(state: EngineState.ready));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(factory.connects, 1, reason: '引擎未离开 ready 前不再重试');
  });

  test('引擎重启重连未点继续：发送次数为 0，只恢复订阅与快照', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('写个函数');
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '写个函数'), assistantRow(1, '一半')],
      phase: 'running',
    );
    expect(result.factory.transport.sent, <String>['写个函数']);
    result.factory.transport.sent.clear();

    result.engine.emit(const EngineStatus(state: EngineState.stopped));
    await Future<void>.delayed(Duration.zero);
    result.engine.emit(const EngineStatus(state: EngineState.ready));
    await controller.reconnect();
    await Future<void>.delayed(Duration.zero);
    expect(result.factory.connects, greaterThanOrEqualTo(1));
    expect(result.factory.transport.sent, isEmpty, reason: '已发出的意图不得在引擎重启/重连时自动续跑');
    expect(result.factory.transport.retried, isEmpty, reason: '重连不得自动 retryTurn');
    expect(controller.session.runState, SessionRunState.interrupted);
    expect(controller.canRetry, isTrue, reason: '回合中断后必须由用户点「继续」');
    controller.dispose();
  });

  test('0.9s 强杀：冷启动只重发同一 attempt 一次，重连后不再发', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final FakeEngineBridge engine = FakeEngineBridge(const EngineStatus(state: EngineState.ready));
    // 首页发送后 0.9s 内被杀：用户消息 + 「从未发出」的意图都已落盘。
    final ChatSession created = repository.create()
      ..blocks.add(
        ChatBlock(
          id: 'local-user-1',
          kind: ChatBlockKind.user,
          text: '修个 bug',
          status: ChatBlockStatus.complete,
        ),
      )
      ..runState = SessionRunState.running
      ..pendingInitialSend = const TurnIntent(attemptId: 'att_1', text: '修个 bug');
    await repository.save(created);

    // 冷启动重新解析同一份快照：running 必须回落为 interrupted。
    final ChatSession loaded = (await LocalSessionRepository(store: store).load(created.id))!;
    expect(loaded.runState, SessionRunState.interrupted);
    expect(loaded.pendingInitialSend!.neverSent, isTrue);

    final FakeChatTransportFactory factory = FakeChatTransportFactory();
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: loaded,
      transportFactory: factory,
    );
    await controller.initialize();
    expect(factory.transport.sent, <String>['修个 bug'], reason: '从未发出的同一 attempt 重发一次');
    await controller.flushSaves();

    final ChatSession persisted = (await LocalSessionRepository(store: store).load(created.id))!;
    expect(persisted.pendingInitialSend!.dispatched, isTrue, reason: '发出后必须落盘 dispatched');

    factory.transport.sent.clear();
    engine.emit(const EngineStatus(state: EngineState.stopped));
    await Future<void>.delayed(Duration.zero);
    engine.emit(const EngineStatus(state: EngineState.ready));
    await controller.reconnect();
    await Future<void>.delayed(Duration.zero);
    expect(factory.transport.sent, isEmpty, reason: '同一 attempt 只重发一次');
    expect(factory.transport.retried, isEmpty);
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length,
      1,
      reason: '0.9s 强杀只保留一条用户消息',
    );
    controller.dispose();
  });

  test('fileChanges 缺失时从工具行回退生成 diff 卡（无改动不生成空卡）', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    // 引擎只回 edit 工具行与完成帧，没有 fileChanges 摘要：回退路径应从工具结果生成 diff。
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '把入口改成新的写法'), toolRow(1, 'edit')],
      phase: 'running',
    );
    // 工具行 result 文本是统一 diff 结构（行式追加，不碰 input）。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.delta',
        'rowId': 1,
        'path': 'result',
        'append': '@@ -1,2 +1,3 @@\n context\n-old\n+new',
      },
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedSuccess')},
    ]);
    await controller.flushSaves();

    final List<ChatBlock> diffBlocks = controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.diff)
        .toList(growable: false);
    expect(diffBlocks, hasLength(1), reason: '无 fileChanges 时回退生成一张 diff 卡');
    expect(diffBlocks.single.diff!.files.single.path, 'src/main.ts');
    expect(diffBlocks.single.diff!.files.single.lines, contains('+new'));
    expect(diffBlocks.single.diff!.files.single.lines, contains('-old'));
    expect(diffBlocks.single.diff!.truncated, isFalse);
    controller.dispose();
  });

  test('工具行非 diff 结构时不生成空 diff 卡', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '解释一下登录流程'), toolRow(1, 'bash')],
      phase: 'running',
    );
    // 普通命令输出，没有 diff 结构；完成帧不带 fileChanges。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.delta', 'rowId': 1, 'path': 'result', 'append': 'OK, done'},
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedSuccess')},
    ]);
    await controller.flushSaves();

    final List<ChatBlock> diffBlocks = controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.diff)
        .toList(growable: false);
    expect(diffBlocks, isEmpty, reason: '无 diff 结构的工具结果不冒充改动卡');
    controller.dispose();
  });

  test('引擎重启并重连成功后清掉「引擎已停止」残留提示', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '写个函数'), assistantRow(1, '生成中')],
    );
    result.engine.emit(const EngineStatus(state: EngineState.stopped));
    await Future<void>.delayed(Duration.zero);
    expect(controller.session.lastError, contains('引擎已停止'));

    result.engine.emit(const EngineStatus(state: EngineState.ready));
    await controller.reconnect();
    expect(controller.connection, ChatConnectionState.ready);
    expect(controller.session.lastError, isNull, reason: '重连成功后不再显示旧的引擎停止残留');
    controller.dispose();
  });

  test('引擎上报 BYOK 实际 provider 不得误记为 userSelected 观测（保留回退提示）', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    // 引擎 userInput / config 上报的是「实际生效」BYOK（账号权益失效后的静默回退），
    // 不能把它当成用户显式选择 BYOK；否则会持久化 userSelected 观测并清掉回退提示。
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        <String, Object?>{
          ...userRow(0, '跑一下测试'),
          'modelSelection': <String, Object?>{
            'providerId': 'byok-developer-amd-com-cn',
            'modelId': 'Hy4.1-flash',
          },
        },
        assistantRow(
          1,
          '测试通过',
          state: 'streaming',
          model: 'Hy4.1-flash',
          providerId: 'byok-developer-amd-com-cn',
        ),
      ],
      config: <String, Object?>{
        'provider': 'byok-developer-amd-com-cn',
        'model': 'Hy4.1-flash',
        'modelSelection': <String, Object?>{
          'providerId': 'byok-developer-amd-com-cn',
          'modelId': 'Hy4.1-flash',
        },
      },
      phase: 'running',
    );
    await controller.flushSaves();

    final ModelObservation? observation = await result.repository.lastModel();
    expect(observation, isNotNull);
    expect(
      observation!.selectionSource,
      isNot(ModelSelectionSource.userSelected),
      reason: '引擎实际 provider 不是用户显式选择',
    );
    expect(observation.registryFallback, isTrue);
    final EffectiveModel effective = resolveEffectiveModel(
      account: const AccountFacts(
        signedIn: true,
        label: '星辰远征客',
        defaultModelId: 'GLM-5.4',
        providerId: 'account:zai-start-plan',
        accountActive: true,
      ),
      registry: const RegistryFacts(
        configured: true,
        providerId: 'byok-developer-amd-com-cn',
        defaultModelId: 'Hy4.1-flash',
        modelIds: <String>['Hy4.1-flash'],
      ),
      observation: observation,
    );
    expect(effective.fallback, isTrue);
    expect(effective.fallbackNotice, contains('账号状态待确认，已使用自定义模型'));
    controller.dispose();
  });

  test('工作区切换守卫：活跃回合拒绝，空闲断开后重连用新连接', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('第一轮');
    expect(controller.turnActive, isTrue);
    expect(controller.canSwitchWorkspace, isFalse);
    expect(await controller.detachForWorkspaceChange(), isFalse, reason: '活跃回合禁止切换');
    expect(controller.turnActive, isTrue);

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedSuccess')},
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.turnActive, isFalse);
    expect(controller.canSwitchWorkspace, isTrue);

    final int before = result.factory.connects;
    expect(await controller.detachForWorkspaceChange(), isTrue);
    expect(controller.connected, isFalse);
    expect(controller.connection, ChatConnectionState.offline);
    await controller.reconnect();
    expect(result.factory.connects, before + 1, reason: '重新连接必须走新连接（新工作区）');
    expect(controller.connected, isTrue);
    controller.dispose();
  });
}
