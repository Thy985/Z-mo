import 'dart:async';

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/core/model/effective_model.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';

void main() {
  test('回退态新会话：requested 仍记账号默认并标 fallback', () {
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
    );
    expect(model.fallback, isTrue);

    final TurnModel turnModel = sessionTurnModelFor(model);
    expect(turnModel.requestedProviderId, 'account:zai-start-plan');
    expect(turnModel.requestedModelId, 'GLM-5.4');
    expect(turnModel.registryFallback, isTrue);
    expect(turnModel.selectionSource, ModelSelectionSource.fallback);
  });

  test('用户显式选择 BYOK 的新会话：requested 记该 BYOK 且不标回退', () {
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
        requestedProviderId: 'byok-developer-amd-com-cn',
        requestedModelId: 'Hy4.1-flash',
        selectionSource: ModelSelectionSource.userSelected,
      ),
    );
    expect(model.fallback, isFalse);

    final TurnModel turnModel = sessionTurnModelFor(model);
    expect(turnModel.requestedProviderId, 'byok-developer-amd-com-cn');
    expect(turnModel.requestedModelId, 'Hy4.1-flash');
    expect(turnModel.registryFallback, isFalse);
    expect(turnModel.selectionSource, ModelSelectionSource.userSelected);
  });

  test('账号真正生效的新会话：不标回退', () {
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
        providerId: 'byok-x',
        modelIds: <String>['M'],
      ),
      observation: const ModelObservation(
        providerId: 'account:zai-start-plan',
        modelId: 'GLM-5.4',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
        selectionSource: ModelSelectionSource.accountDefault,
      ),
    );
    expect(model.fallback, isFalse);

    final TurnModel turnModel = sessionTurnModelFor(model);
    expect(turnModel.registryFallback, isFalse);
    expect(turnModel.selectionSource, ModelSelectionSource.accountDefault);
  });

  test('会话保存/重开：标题取首条用户消息，未读与预览保留', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create();
    session.blocks.add(
      ChatBlock(
        id: 'u1',
        kind: ChatBlockKind.user,
        text: '把登录页的错误提示改成中文',
        status: ChatBlockStatus.complete,
      ),
    );
    session.blocks.add(
      ChatBlock(
        id: 'a1',
        kind: ChatBlockKind.assistant,
        text: '已修改 src/login.ts。',
        status: ChatBlockStatus.complete,
      ),
    );
    session.updateTitleFromFirstUser();
    session.refreshPreview();
    session.unread = true;
    await repository.save(session);

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    final ChatSession? loaded = await reopened.load(session.id);
    expect(loaded, isNotNull);
    expect(loaded!.title, '把登录页的错误提示改成中文');
    expect(loaded.lastPreview, contains('已修改'));
    expect(loaded.blocks.length, 2);
    expect(loaded.unread, isFalse, reason: '打开会话即清除未读');
  });

  test('最近列表按 updatedAt 倒序且最多取 limit 条', () async {
    final LocalSessionRepository repository = LocalSessionRepository(store: MemorySessionStore());
    final ChatSession older = repository.create()
      ..title = '旧会话'
      ..updatedAt = DateTime(2026, 1, 1);
    final ChatSession newer = repository.create()
      ..title = '新会话'
      ..updatedAt = DateTime(2026, 1, 2);
    await repository.save(older);
    await repository.save(newer);

    final items = await repository.recent(limit: 1);
    expect(items.length, 1);
    expect(items.single.title, '新会话');
  });

  test('流式中的 running 在冷启动回落 interrupted，不伪造还在跑', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create();
    session.runState = SessionRunState.running;
    session.blocks.add(
      ChatBlock(
        id: 'a1',
        kind: ChatBlockKind.assistant,
        text: '半截回答',
        status: ChatBlockStatus.streaming,
      ),
    );
    await repository.save(session);

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    final ChatSession? loaded = await reopened.load(session.id);
    expect(loaded!.runState, SessionRunState.interrupted);
    expect(loaded.blocks.single.status, ChatBlockStatus.interrupted);
    expect(loaded.blocks.single.text, '半截回答');
  });

  test('冷启动空闲但仍有流式块：统一回落 interrupted，与首页同源', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create()..runState = SessionRunState.idle;
    session.blocks.add(
      ChatBlock(
        id: 'a1',
        kind: ChatBlockKind.assistant,
        text: '没收尾的回答',
        status: ChatBlockStatus.streaming,
      ),
    );
    await repository.save(session);

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    final ChatSession? loaded = await reopened.load(session.id);
    expect(loaded!.runState, SessionRunState.interrupted);
    expect(loaded.lastError, contains('上次运行中断'));
    expect(loaded.blocks.single.status, ChatBlockStatus.interrupted);
    // 首页摘要读的是同一份 runState。
    final summaries = await reopened.recent();
    expect(summaries.single.state, SessionRunState.interrupted);
  });

  test('真实回合的 turnModel 随会话持久化（仅消息元数据）', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create()
      ..turnModel = const TurnModel(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
        requestedProviderId: 'account:zai-start-plan',
        requestedModelId: 'GLM-5.4',
      );
    session.blocks.add(
      ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: '你好', status: ChatBlockStatus.complete),
    );
    await repository.save(session);

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    final ChatSession? loaded = await reopened.load(session.id);
    expect(loaded!.actualModelId, 'Hy4.1-flash');
    expect(loaded.actualProviderId, 'byok-developer-amd-com-cn');
    expect(loaded.requestedModelId, 'GLM-5.4');
    expect(loaded.modelFallbackDetected, isTrue);
  });

  test('没有用户消息的空会话冷启动被清掉，不显示成已完成', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession empty = repository.create();
    await repository.save(empty);

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    expect(await reopened.list(), isEmpty);
    expect(await reopened.recent(), isEmpty);
  });

  test('旧版本遗留的零消息会话迁移时无条件清掉', () async {
    final MemorySessionStore store = MemorySessionStore();
    final DateTime now = DateTime.now();
    await store.write(
      jsonEncode(<String, Object?>{
        'version': 1,
        'sessions': <Object?>[
          <String, Object?>{
            'id': 'legacy-empty',
            'title': '新会话',
            'createdAt': now.millisecondsSinceEpoch,
            'updatedAt': now.millisecondsSinceEpoch,
            'blocks': <Object?>[],
          },
        ],
      }),
    );

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    expect(await reopened.list(), isEmpty);
    expect(await reopened.recent(), isEmpty);
  });

  test('saveModelObservation 单写者：持久化并广播，冷启动直接可读', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    const ModelObservation record = ModelObservation(
      providerId: 'byok-developer-amd-com-cn',
      modelId: 'Hy4.1-flash',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
      registryFallback: true,
    );
    final List<ModelObservation?> events = <ModelObservation?>[];
    final StreamSubscription<ModelObservation?> sub = repository.observations.listen(events.add);
    await repository.saveModelObservation(record);
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();

    expect(events.single, record, reason: '唯一写者写入后立即广播');
    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    final ModelObservation? loaded = await reopened.lastModel();
    expect(loaded, record);
    expect(loaded!.modelId, 'Hy4.1-flash');
    expect(loaded.registryFallback, isTrue);
    expect(loaded.needsRefresh, isFalse);
  });

  test('saveModelObservation 拒绝 needsRefresh：旧观测不得成为全局事实', () async {
    final LocalSessionRepository repository = LocalSessionRepository(store: MemorySessionStore());
    await repository.saveModelObservation(
      const ModelObservation(
        providerId: 'account:zai-start-plan',
        modelId: 'GLM-5.4',
        needsRefresh: true,
      ),
    );
    expect(await repository.lastModel(), isNull);
  });

  test('v1 迁移：旧 lastModel 标记 needsRefresh，不默认 false/账号模型', () async {
    final MemorySessionStore store = MemorySessionStore();
    final DateTime now = DateTime.now();
    await store.write(
      jsonEncode(<String, Object?>{
        'version': 1,
        'lastModel': <String, Object?>{
          'providerId': 'byok-developer-amd-com-cn',
          'modelId': 'Hy4.1-flash',
        },
        'sessions': <Object?>[
          <String, Object?>{
            'id': 'legacy-turn',
            'title': '旧会话',
            'createdAt': now.millisecondsSinceEpoch,
            'updatedAt': now.millisecondsSinceEpoch,
            'actualProviderId': 'byok-developer-amd-com-cn',
            'actualModelId': 'Hy4.1-flash',
            'blocks': <Object?>[
              <String, Object?>{
                'id': 'u1',
                'kind': 'user',
                'text': '你好',
                'status': 'complete',
                'createdAt': now.millisecondsSinceEpoch,
              },
            ],
          },
        ],
      }),
    );

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    final ModelObservation? last = await reopened.lastModel();
    expect(last!.needsRefresh, isTrue, reason: 'v1 缺 registryFallback 字段，必须重新裁决');
    expect(last.registryFallback, isFalse);
    final ChatSession session = (await reopened.list()).single;
    expect(session.turnModel.modelId, 'Hy4.1-flash', reason: '只迁移成消息元数据');
    final Map<String, Object?> persisted = jsonDecode(store.raw!) as Map<String, Object?>;
    expect(persisted['version'], 5, reason: '迁移后写成当前 schema v5');
    expect(persisted.containsKey('lastModel'), isFalse);
  });

  test('v1 迁移幂等：再次打开不再改写，结果一致', () async {
    final MemorySessionStore store = MemorySessionStore();
    final DateTime now = DateTime.now();
    await store.write(
      jsonEncode(<String, Object?>{
        'version': 1,
        'sessions': <Object?>[
          <String, Object?>{
            'id': 'legacy-empty-model',
            'title': '旧会话',
            'createdAt': now.millisecondsSinceEpoch,
            'updatedAt': now.millisecondsSinceEpoch,
            'blocks': <Object?>[
              <String, Object?>{
                'id': 'u1',
                'kind': 'user',
                'text': '你好',
                'status': 'complete',
                'createdAt': now.millisecondsSinceEpoch,
              },
            ],
          },
        ],
      }),
    );

    final LocalSessionRepository first = LocalSessionRepository(store: store);
    final ChatSession loaded = (await first.list()).single;
    expect(loaded.turnModel.needsRefresh, isTrue, reason: '缺模型字段标记 unknown/needsRefresh');
    expect(loaded.turnModel.hasModel, isFalse);
    final String migrated = store.raw!;
    final int writes = store.writes;

    final LocalSessionRepository second = LocalSessionRepository(store: store);
    final ChatSession again = (await second.list()).single;
    expect(again.turnModel.needsRefresh, isTrue);
    expect(store.raw, migrated);
    expect(store.writes, writes, reason: 'v3 已迁移，不再重复写');
  });

  test('v2 旧快照可直接读：无附件/无 diff，落盘升级到 v4', () async {
    final MemorySessionStore store = MemorySessionStore();
    await store.write(
      jsonEncode(<String, Object?>{
        'version': 2,
        'sessions': <Object?>[
          <String, Object?>{
            'id': 'sess_v2',
            'title': 'v2 会话',
            'createdAt': 1750000000000,
            'updatedAt': 1750000000000,
            'turnModel': <String, Object?>{
              'providerId': 'account:zai-start-plan',
              'modelId': 'GLM-5.4',
            },
            'blocks': <Object?>[
              <String, Object?>{'id': 'u1', 'kind': 'user', 'text': '旧消息', 'status': 'complete'},
            ],
          },
        ],
      }),
    );
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = (await repository.list()).single;
    expect(session.blocks.single.text, '旧消息');
    expect(session.blocks.single.attachments, isEmpty);
    expect(session.blocks.single.diff, isNull);
    final Map<String, Object?> persisted = jsonDecode(store.raw!) as Map<String, Object?>;
    expect(persisted['version'], 5, reason: '首次加载后整份写回 v5');
    expect(persisted['sessions'], isA<List<Object?>>());
  });

  test('打开多条旧会话 + 两次冷启动：全局模型保持不变', () async {
    final MemorySessionStore store = MemorySessionStore();
    await store.write(
      jsonEncode(<String, Object?>{
        'version': 1,
        'lastModel': <String, Object?>{
          'providerId': 'account:zai-start-plan',
          'modelId': 'GLM-5.4',
        },
        'sessions': <Object?>[
          for (final String id in <String>['legacy-a', 'legacy-b'])
            <String, Object?>{
              'id': id,
              'title': id,
              'createdAt': 1750000000000,
              'updatedAt': 1750000000000,
              'actualProviderId': 'account:zai-start-plan',
              'actualModelId': 'GLM-5.4',
              'blocks': <Object?>[
                <String, Object?>{
                  'id': 'u',
                  'kind': 'user',
                  'text': '你好',
                  'status': 'complete',
                  'createdAt': 1750000000000,
                },
              ],
            },
        ],
      }),
    );

    for (int coldStart = 0; coldStart < 2; coldStart++) {
      final LocalSessionRepository repository = LocalSessionRepository(store: store);
      final ModelObservation? before = await repository.lastModel();
      expect(before!.needsRefresh, isTrue);
      for (final ChatSession session in await repository.list()) {
        await repository.load(session.id);
      }
      final ModelObservation? afterOpen = await repository.lastModel();
      expect(afterOpen, before, reason: '打开多条旧会话不得改 lastModel');
      final List<SessionSummary> recent = await repository.recent();
      expect(recent.every((SessionSummary item) => item.unread == false), isTrue);
      expect(recent.first.updatedAt.millisecondsSinceEpoch, 1750000000000);
    }
  });

  test('v2 缺 selectionSource：补写一次，二次加载幂等不再改写', () async {
    final MemorySessionStore store = MemorySessionStore(
      jsonEncode(<String, Object?>{
        'version': 2,
        'modelObservation': <String, Object?>{
          'providerId': 'byok-developer-amd-com-cn',
          'modelId': 'Hy4.1-flash',
          'requestedProviderId': 'byok-developer-amd-com-cn',
          'requestedModelId': 'Hy4.1-flash',
          'observedAt': '2026-08-22T09:00:00.000',
        },
        'sessions': <Object?>[],
      }),
    );
    final LocalSessionRepository first = LocalSessionRepository(store: store);
    final ModelObservation? migrated = await first.lastModel();
    expect(migrated!.selectionSource, ModelSelectionSource.fallback);
    final Map<String, Object?> persisted = jsonDecode(store.raw!) as Map<String, Object?>;
    final Map<String, Object?> rawObservation = Map<String, Object?>.from(
      persisted['modelObservation']! as Map,
    );
    expect(rawObservation['selectionSource'], 'fallback');
    final int writes = store.writes;

    final LocalSessionRepository second = LocalSessionRepository(store: store);
    final ModelObservation? again = await second.lastModel();
    expect(again!.selectionSource, ModelSelectionSource.fallback);
    expect(store.raw, isNotNull);
    expect(store.writes, writes, reason: '二次加载不得再改写');
  });

  test('打开/保存旧会话不得改变全局模型', () async {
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
    final ChatSession session = repository.create()
      ..turnModel = const TurnModel(providerId: 'account:zai-start-plan', modelId: 'GLM-5.4')
      ..blocks.add(ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: '你好'));
    await repository.save(session);
    expect(await repository.lastModel(), current, reason: '保存会话不得顺带写全局模型');

    final ChatSession? opened = await repository.load(session.id);
    expect(opened, isNotNull);
    expect(await repository.lastModel(), current, reason: '打开旧会话不得改变全局模型');
    expect((await repository.recent()).single.updatedAt, session.updatedAt);
  });

  test('损坏 JSON 不崩溃，按无会话处理', () async {
    final MemorySessionStore store = MemorySessionStore('{not-json');
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    expect(await repository.list(), isEmpty);
    expect(await repository.recent(), isEmpty);
  });

  test('持久化 JSON 带 schema 版本，未知字段/缺字段可兼容', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    await repository.save(repository.create());
    final Map<String, Object?> decoded = jsonDecode(store.raw!) as Map<String, Object?>;
    expect(decoded['version'], 5);
    expect(decoded['sessions'], isA<List<Object?>>());

    final Map<String, Object?> minimal = <String, Object?>{
      'id': 'sess_legacy',
      'createdAt': DateTime(2026, 1, 1).toIso8601String(),
      'updatedAt': DateTime(2026, 1, 1).toIso8601String(),
      'title': '旧快照',
      'blocks': <Object?>[
        <String, Object?>{'id': 'b1', 'kind': 'unknown', 'status': 'unknown', 'text': '兼容'},
      ],
    };
    final ChatSession? parsed = ChatSession.fromMap(minimal);
    expect(parsed, isNotNull);
    expect(parsed!.blocks.single.kind, ChatBlockKind.assistant);
    expect(parsed.blocks.single.status, ChatBlockStatus.complete);
  });
  test('预览只取助手人话并脱敏：剥离 Bash JSON 与内部路径', () async {
    final LocalSessionRepository repository = LocalSessionRepository(store: MemorySessionStore());
    final ChatSession session = repository.create();
    session.blocks.add(
      ChatBlock(
        id: 'a1',
        kind: ChatBlockKind.assistant,
        text: 'Bash {"command":"ls -la /data/user/0/com.zcode.mobile/files"} 已列出 /sdcard/foo 与 ~/secret 文件',
      ),
    );
    session.refreshPreview();
    expect(session.lastPreview, isNot(contains('Bash {')));
    expect(session.lastPreview, isNot(contains('/data')));
    expect(session.lastPreview, isNot(contains('/sdcard')));
    expect(session.lastPreview, contains('该文件'));
    final summaries = await repository.save(session).then((_) => repository.recent());
    expect(summaries.single.preview, isNot(contains('/data')));
  });

  test('没有助手正文时预览为空，只显示状态', () {
    final LocalSessionRepository repository = LocalSessionRepository(store: MemorySessionStore());
    final ChatSession session = repository.create()
      ..blocks.add(ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: '只有用户消息'));
    session.refreshPreview();
    expect(session.lastPreview, isEmpty);
    expect(session.toSummary().preview, isNull);
  });

  test('本地摘要以最后 completed 的 summary 为准，不残留已停止', () {
    final LocalSessionRepository repository = LocalSessionRepository(store: MemorySessionStore());
    final ChatSession session = repository.create()..runState = SessionRunState.interrupted;
    session.blocks.add(
      ChatBlock(
        id: 'summary-turn-1',
        kind: ChatBlockKind.summary,
        turnId: 'turn-1',
        status: ChatBlockStatus.complete,
      ),
    );
    expect(session.toSummary().state, SessionRunState.idle);
  });
  test('预览脱敏支持嵌套花括号与未闭合 JSON，冷启动旧预览同样脱敏', () async {
    final LocalSessionRepository repository = LocalSessionRepository(store: MemorySessionStore());
    final ChatSession session = repository.create();
    session.blocks.add(
      ChatBlock(
        id: 'a1',
        kind: ChatBlockKind.assistant,
        text: r'Bash {"command":"find /data/user/0/com.zcode.mobile/files -mtime -1 -name \"*.json\""} 已完成',
      ),
    );
    session.refreshPreview();
    expect(session.lastPreview, isNot(contains('Bash {')));
    expect(session.lastPreview, isNot(contains('/data')));
    expect(session.lastPreview, contains('已完成'));

    final ChatSession unclosed = repository.create();
    unclosed.blocks.add(
      ChatBlock(
        id: 'a2',
        kind: ChatBlockKind.assistant,
        text: 'Bash {"command":"find /data/user/0/x -m',
      ),
    );
    unclosed.refreshPreview();
    expect(unclosed.lastPreview, isEmpty);

    // 旧存储里带未脱敏预览：冷启动读取时必须再次 sanitize。
    final MemorySessionStore store = MemorySessionStore();
    await store.write(
      jsonEncode(<String, Object?>{
        'version': 4,
        'sessions': <Object?>[
          <String, Object?>{
            'id': 'old1',
            'title': 'ping',
            'createdAt': '2027-01-01T00:00:00.000',
            'updatedAt': '2027-01-01T00:00:00.000',
            'lastPreview': 'Bash {"command":"find /data/user/0/x -mtime -1 -name \\"*.json\\""}',
            'blocks': <Object?>[
              <String, Object?>{
                'id': 'u1',
                'kind': 'user',
                'text': 'ping',
                'status': 'complete',
                'createdAt': '2027-01-01T00:00:00.000',
              },
            ],
          },
        ],
      }),
    );
    final ChatSession? loaded = await LocalSessionRepository(store: store).load('old1');
    expect(loaded!.lastPreview, isNot(contains('Bash {')));
    expect(loaded.lastPreview, isNot(contains('/data')));
  });
}
