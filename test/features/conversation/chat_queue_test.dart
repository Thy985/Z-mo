import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/attachment/attachment_models.dart';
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
    FakeEngineBridge engine,
    FakeChatTransportFactory factory,
    LocalSessionRepository repository,
    MemorySessionStore store,
  })
>
_pumpController({void Function(ChatSession session)? prepare}) async {
  final FakeEngineBridge engine = FakeEngineBridge(const EngineStatus(state: EngineState.ready));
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

List<ChatBlock> _userBlocks(ChatController controller) => controller.session.blocks
    .where((ChatBlock block) => block.kind == ChatBlockKind.user)
    .toList(growable: false);

void main() {
  test('运行中提交文本：入队不进 blocks、不调 sendText、清空草稿；completed 后自动发送', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('第一轮');
    expect(controller.turnActive, isTrue);
    final String? firstIntent = controller.session.pendingInitialSend?.attemptId;

    controller.setDraft('排队消息');
    await controller.sendText('排队消息');
    expect(result.factory.transport.sent, <String>['第一轮'], reason: '运行中不立即发送');
    expect(controller.session.queuedTurn?.text, '排队消息');
    expect(controller.session.draft, isEmpty, reason: '排队提交成功清空草稿');
    expect(_userBlocks(controller), hasLength(1), reason: '入队不新增用户气泡');
    expect(
      controller.session.pendingInitialSend?.attemptId,
      firstIntent,
      reason: '排队不写 pendingInitialSend',
    );

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedSuccess')},
    ]);
    await Future<void>.delayed(Duration.zero);
    await controller.flushSaves();

    expect(result.factory.transport.sent, <String>['第一轮', '排队消息'], reason: 'completed 后自动发送排队文本');
    expect(controller.session.queuedTurn, isNull);
    expect(_userBlocks(controller), hasLength(2), reason: '自动发送产生 1 条新用户气泡');
    expect(
      controller.session.pendingInitialSend?.attemptId,
      firstIntent,
      reason: '排队发送不写新的 pendingInitialSend',
    );
    controller.dispose();
  });

  test('interrupted 终态：排队回填草稿、不自动发送、不新增气泡', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('第一轮');
    await controller.sendText('排队消息');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await Future<void>.delayed(Duration.zero);

    expect(result.factory.transport.sent, <String>['第一轮'], reason: '中断后不得自动发排队');
    expect(controller.session.queuedTurn, isNull);
    expect(controller.session.draft, '排队消息', reason: '排队文本回填草稿');
    expect(controller.session.lastError, '上次回合中断，排队消息未发送');
    expect(_userBlocks(controller), hasLength(1));
    controller.dispose();
  });

  test('failed 终态：排队回填草稿、不自动发送', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('第一轮');
    await controller.sendText('排队消息');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('failed')},
    ]);
    await Future<void>.delayed(Duration.zero);

    expect(result.factory.transport.sent, <String>['第一轮']);
    expect(controller.session.queuedTurn, isNull);
    expect(controller.session.draft, '排队消息');
    expect(controller.session.lastError, '上次回合中断，排队消息未发送');
    expect(_userBlocks(controller), hasLength(1));
    controller.dispose();
  });

  test('用户点停止：排队回填草稿，不自动发送', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('第一轮');
    await controller.sendText('排队消息');
    await controller.stop();
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await Future<void>.delayed(Duration.zero);

    expect(result.factory.transport.stops, 1);
    expect(result.factory.transport.sent, <String>['第一轮']);
    expect(controller.session.queuedTurn, isNull);
    expect(controller.session.draft, '排队消息');
    expect(_userBlocks(controller), hasLength(1));
    controller.dispose();
  });

  test('resendTurn 期间排队保留，只重发原用户消息；completed 后排队再发', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('第一轮');
    await controller.sendText('排队消息');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await Future<void>.delayed(Duration.zero);
    // 中断后排队已回填草稿；注入排队态验证 resendTurn 不消费队列。
    controller.session.queuedTurn = QueuedTurn(
      text: '再次排队',
      createdAt: DateTime(2026, 1, 1).toIso8601String(),
    );
    expect(controller.session.queuedTurn?.text, '再次排队');

    await controller.resendTurn();
    expect(result.factory.transport.sent, <String>['第一轮', '第一轮'], reason: '重发的是中断原消息，不是排队项');
    expect(controller.session.queuedTurn?.text, '再次排队', reason: 'resendTurn 期间排队保留');
    expect(_userBlocks(controller), hasLength(1), reason: '重新发送仍只有 1 条用户气泡');

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.upserted',
        'row': turnHeaderRow('completedSuccess', turnId: 'turn-2'),
      },
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(result.factory.transport.sent, <String>['第一轮', '第一轮', '再次排队']);
    expect(controller.session.queuedTurn, isNull);
    controller.dispose();
  });

  test('retry 不消费队列：重试期间排队保留，完成后自动发送', () async {
    final result = await _pumpController(
      prepare: (ChatSession session) {
        session.blocks.addAll(<ChatBlock>[
          ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: '已完成回合'),
          ChatBlock(id: 'a1', kind: ChatBlockKind.assistant, text: '回答'),
        ]);
        session.runState = SessionRunState.idle;
        session.queuedTurn = QueuedTurn(
          text: '排队文本',
          createdAt: DateTime(2026, 1, 1).toIso8601String(),
        );
      },
    );
    final ChatController controller = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[
        userRow(0, '已完成回合'),
        assistantRow(1, '回答', state: 'complete', canRetry: true),
      ],
      phase: 'draft',
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.canRetryTurn, isTrue);

    await controller.retry();
    expect(result.factory.transport.retried, hasLength(1));
    expect(result.factory.transport.sent, isEmpty, reason: 'retry 不消费排队');
    expect(controller.session.queuedTurn?.text, '排队文本');

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedSuccess')},
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(result.factory.transport.sent, <String>['排队文本']);
    expect(controller.session.queuedTurn, isNull);
    controller.dispose();
  });

  test('排队替换与取消：深度 1，旧排队文本回填草稿；取消不写草稿', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('第一轮');
    await controller.sendText('旧排队');
    expect(controller.session.queuedTurn?.text, '旧排队');

    await controller.sendText('新排队');
    expect(controller.session.queuedTurn?.text, '新排队', reason: '队列深度 1 替换');
    expect(controller.session.draft, '旧排队', reason: '旧排队文本不丢，回填草稿');
    expect(_userBlocks(controller), hasLength(1));

    controller.setDraft('');
    await controller.cancelQueuedTurn();
    expect(controller.session.queuedTurn, isNull);
    expect(controller.session.draft, isEmpty, reason: '取消排队不写草稿');
    expect(result.factory.transport.sent, <String>['第一轮']);
    controller.dispose();
  });

  test('运行中带附件不允许排队', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('第一轮');
    controller.addAttachments(<ChatAttachment>[
      const ChatAttachment(
        id: 'att_12345678',
        name: 'a.png',
        mime: 'image/png',
        sizeBytes: 10,
        localPath: '/data/a.png',
      ),
    ]);
    await controller.sendText('排队带附件');
    expect(controller.session.queuedTurn, isNull);
    expect(controller.error, contains('排队仅支持文本'));
    expect(result.factory.transport.sent, <String>['第一轮']);
    controller.dispose();
  });

  test('冷启动 queuedTurn 转草稿且不自动发送', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = ChatSession(
      id: 'sess_queue',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      title: '排队会话',
      runState: SessionRunState.running,
    );
    session.blocks.add(ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: '第一轮'));
    session.queuedTurn = QueuedTurn(
      text: '冷启动排队',
      createdAt: DateTime(2026, 1, 1).toIso8601String(),
    );
    await repository.save(session);

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    final ChatSession loaded = (await reopened.load('sess_queue'))!;
    expect(loaded.queuedTurn, isNull, reason: '冷启动转草稿');
    expect(loaded.draft, '冷启动排队');
    expect(loaded.runState, SessionRunState.interrupted);

    final FakeChatTransportFactory factory = FakeChatTransportFactory();
    final ChatController controller = ChatController(
      engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
      repository: reopened,
      session: loaded,
      transportFactory: factory,
    );
    await controller.initialize();
    await Future<void>.delayed(Duration.zero);
    expect(factory.transport.sent, isEmpty, reason: '冷启动不得自动发排队消息');
    controller.dispose();
  });

  test('草稿：按会话隔离、不推 updatedAt、发送成功清空、发送失败保留', () async {
    final result = await _pumpController(
      prepare: (ChatSession session) {
        session.blocks.add(ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: 'A 消息'));
      },
    );
    final ChatController controller = result.controller;
    final DateTime before = controller.session.updatedAt;
    controller.setDraft('A 的草稿');
    await controller.flushSaves();
    expect(controller.session.updatedAt, before, reason: '草稿不推 updatedAt');

    final ChatSession other = ChatSession(
      id: 'sess_other',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      title: '另一个会话',
    );
    other.blocks.add(ChatBlock(id: 'u2', kind: ChatBlockKind.user, text: 'B 消息'));
    await result.repository.save(other);
    controller.setDraft('B 的草稿');
    await controller.flushSaves();
    expect(controller.session.draft, 'B 的草稿');

    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    expect((await reopened.load(controller.session.id))!.draft, 'B 的草稿');
    expect((await reopened.load(other.id))!.draft, isEmpty, reason: '会话草稿互不串');

    result.factory.transport.failSend = true;
    await controller.sendText('发送失败保留草稿');
    expect(controller.session.draft, '发送失败保留草稿', reason: '发送失败保留草稿');
    expect(controller.session.runState, SessionRunState.failed);

    result.factory.transport.failSend = false;
    await controller.sendText('发送成功');
    expect(controller.session.draft, isEmpty, reason: '发送成功清空草稿');
    controller.dispose();
  });

  test('titleLocked：手动重命名后新消息不覆盖标题', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    controller.session
      ..title = '手改标题'
      ..titleLocked = true;
    await controller.sendText('新消息不应改标题');
    await controller.flushSaves();
    expect(controller.session.title, '手改标题');
    controller.dispose();
  });

  test('排队自动发送不改全局模型观测', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    const ModelObservation observation = ModelObservation(
      providerId: 'byok-developer-amd-com-cn',
      modelId: 'Hy4.1-flash',
    );
    await result.repository.saveModelObservation(observation);
    controller.session.turnModel = const TurnModel(
      providerId: 'byok-developer-amd-com-cn',
      modelId: 'Hy4.1-flash',
      selectionSource: ModelSelectionSource.userSelected,
    );
    await controller.sendText('第一轮');
    await controller.sendText('排队消息');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedSuccess')},
    ]);
    await Future<void>.delayed(Duration.zero);
    await controller.flushSaves();
    expect(await result.repository.lastModel(), observation, reason: '排队自动发送不产生第二套模型裁决');
    controller.dispose();
  });

  test('resendTurn 重发原消息不清空该会话草稿', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('原消息');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await Future<void>.delayed(Duration.zero);
    controller.setDraft('未发送草稿');

    await controller.resendTurn();
    expect(result.factory.transport.sent, <String>['原消息', '原消息']);
    expect(controller.session.draft, '未发送草稿', reason: '重新发送原消息不得清空用户草稿');
    expect(_userBlocks(controller), hasLength(1), reason: '重新发送仍只有 1 条用户气泡');
    controller.dispose();
  });

  test('中断回填的排队草稿在 resendTurn 后仍保留', () async {
    final result = await _pumpController();
    final ChatController controller = result.controller;
    await controller.sendText('原消息');
    await controller.sendText('排队消息');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.session.draft, '排队消息');

    await controller.resendTurn();
    expect(result.factory.transport.sent, <String>['原消息', '原消息']);
    expect(controller.session.draft, '排队消息', reason: '排队回填的草稿不得被重新发送清掉');
    expect(controller.session.queuedTurn, isNull);
    controller.dispose();
  });
}
