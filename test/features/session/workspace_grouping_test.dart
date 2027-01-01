import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/session/chat_diff.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';

ChatSession _v4Session() {
  final DateTime now = DateTime(2027, 1, 1, 12);
  return ChatSession(
    id: 's_v4',
    engineSessionId: 'eng_1',
    title: '旧会话',
    createdAt: now,
    updatedAt: now,
    blocks: <ChatBlock>[
      ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: '你好', createdAt: now),
      ChatBlock(
        id: 'a1',
        kind: ChatBlockKind.assistant,
        text: '旧回答',
        createdAt: now,
        diff: const ChatDiff(
          truncated: false,
          files: <ChatDiffFile>[
            ChatDiffFile(path: 'a.dart', additions: 1, deletions: 0, lines: <String>['+a']),
          ],
        ),
      ),
    ],
    draft: '未发送草稿',
    runState: SessionRunState.idle,
    unread: true,
    lastPreview: '旧回答',
    lastError: '旧错误',
    pendingApprovals: 1,
    turnModel: const TurnModel(providerId: 'byok-p', modelId: 'm1'),
    pendingInitialSend: const TurnIntent(attemptId: 'att_1', text: '你好'),
    pinned: true,
    archivedAt: '2027-01-01T12:30:00.000',
    titleLocked: true,
    queuedTurn: const QueuedTurn(text: '排队文本', createdAt: '2027-01-01T12:00:00.000'),
  );
}

void main() {
  test('v4→v5 迁移只补默认值、幂等且不改写既有字段', () async {
    final ChatSession old = _v4Session();
    final Map<String, Object?> v4Map = old.toMap()..remove('workspace');
    final MemorySessionStore store = MemorySessionStore(
      jsonEncode(<String, Object?>{
        'version': 4,
        'sessions': <Object?>[v4Map],
        'modelObservation': <String, Object?>{
          'providerId': 'byok-p',
          'modelId': 'm1',
          'requestedProviderId': 'account:zai-start-plan',
          'requestedModelId': 'GLM-5.4',
          'registryFallback': true,
          'selectionSource': 'userSelected',
          'observedAt': '2027-01-01T12:00:00.000',
        },
      }),
    );

    final LocalSessionRepository repo = LocalSessionRepository(store: store);
    final ChatSession? loaded = await repo.load('s_v4');
    expect(loaded, isNotNull);
    expect(loaded!.workspace, isNull, reason: '旧会话缺字段归未记录，不自动改写 default');
    expect(loaded.turnModel.providerId, 'byok-p');
    expect(loaded.turnModel.needsRefresh, isFalse);
    expect(loaded.blocks.length, 2);
    expect(loaded.blocks.last.diff?.files.single.path, 'a.dart');
    expect(loaded.draft, contains('未发送草稿'));
    expect(loaded.queuedTurn, isNull, reason: '既有冷启动回填行为：排队文本回填草稿后清空');
    expect(loaded.pinned, isTrue);
    expect(loaded.archivedAt, '2027-01-01T12:30:00.000');
    expect(loaded.titleLocked, isTrue);
    expect(loaded.pendingInitialSend?.attemptId, 'att_1');
    expect(loaded.lastError, '旧错误');
    expect(loaded.unread, isFalse, reason: 'load 清未读是既有行为');

    expect(store.writes, 1);
    final Map<String, Object?> written = (jsonDecode(store.raw!) as Map).cast<String, Object?>();
    expect(written['version'], 5);
    final Map<String, Object?> obs = (written['modelObservation'] as Map).cast<String, Object?>();
    expect(obs['selectionSource'], 'userSelected');
    expect(obs['needsRefresh'], isNot(true));

    // 幂等：二次加载 version=5 不再写盘。
    final LocalSessionRepository again = LocalSessionRepository(store: store);
    final ChatSession? reloaded = await again.load('s_v4');
    expect(reloaded!.workspace, isNull);
    expect(store.writes, 1);
  });

  test('v1 迁移仍标 needsRefresh，v5 加载不写盘', () async {
    final Map<String, Object?> v1Map = _v4Session().toMap()
      ..remove('turnModel')
      ..remove('workspace')
      ..['actualProviderId'] = 'byok-p'
      ..['actualModelId'] = 'm1';
    final MemorySessionStore store = MemorySessionStore(
      jsonEncode(<String, Object?>{
        'version': 1,
        'sessions': <Object?>[v1Map],
      }),
    );
    final ChatSession? loaded = await LocalSessionRepository(store: store).load('s_v4');
    expect(loaded!.turnModel.needsRefresh, isTrue);
    expect(loaded.workspace, isNull);

    final MemorySessionStore v5Store = MemorySessionStore(
      jsonEncode(<String, Object?>{
        'version': 5,
        'sessions': <Object?>[_v4Session().toMap()..['workspace'] = 'proj-a'],
      }),
    );
    final ChatSession? v5 = await LocalSessionRepository(store: v5Store).load('s_v4');
    expect(v5!.workspace, 'proj-a');
    expect(v5Store.writes, 0);
  });

  test('create(workspace) 持久化工作区名，不存绝对路径；未知值原样保留', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repo = LocalSessionRepository(store: store);
    final ChatSession s = repo.create(workspace: 'proj-a');
    s.blocks.add(
      ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: 'hello', createdAt: DateTime(2027)),
    );
    await repo.save(s);
    expect(store.raw, isNot(contains('/data')));
    expect(store.raw, contains('"workspace":"proj-a"'));
    final ChatSession? loaded = await LocalSessionRepository(store: store).load(s.id);
    expect(loaded!.workspace, 'proj-a');
    expect(loaded.toSummary().workspace, 'proj-a');

    // 非法/已移除工作区名原样保留，不校验存在性。
    final ChatSession? parsed = ChatSession.fromMap(
      (s.toMap()..['workspace'] = 'ghost-ws').cast<String, Object?>(),
    );
    expect(parsed!.workspace, 'ghost-ws');
    expect(workspaceDisplayName('default'), '默认工作区');
    expect(workspaceDisplayName(null), '未记录');
  });

  test('搜索命中工作区名：片段为「工作区：xxx」，保持置顶优先+时间倒序', () async {
    final LocalSessionRepository repo = LocalSessionRepository(store: MemorySessionStore());
    final DateTime now = DateTime(2027, 1, 2);
    ChatSession make(String id, String title, String? ws, DateTime updated, {bool pinned = false}) {
      return ChatSession(
        id: id,
        title: title,
        workspace: ws,
        createdAt: updated,
        updatedAt: updated,
        pinned: pinned,
        blocks: <ChatBlock>[
          ChatBlock(id: 'u-$id', kind: ChatBlockKind.user, text: title, createdAt: updated),
        ],
      );
    }

    final ChatSession older = make('a', '普通标题A', 'proj-a', now, pinned: false);
    final ChatSession newer = make('b', '普通标题B', 'proj-a', now.add(const Duration(hours: 1)));
    final ChatSession pinned = make(
      'c',
      '置顶会话',
      'proj-a',
      now.subtract(const Duration(days: 1)),
      pinned: true,
    );
    final ChatSession other = make('d', '别的会话', 'proj-b', now.subtract(const Duration(hours: 1)));
    final ChatSession unrecorded = make('e', '旧会话', null, now);
    for (final ChatSession s in <ChatSession>[older, newer, pinned, other, unrecorded]) {
      await repo.save(s);
    }

    final List<SessionSummary> hits = await repo.search('proj-a');
    expect(hits.map((SessionSummary s) => s.id), <String>['c', 'b', 'a']);
    expect(hits.every((SessionSummary s) => s.matchSnippet == '工作区：proj-a'), isTrue);

    final List<SessionSummary> defaultHits = await repo.search('proj');
    expect(defaultHits.map((SessionSummary s) => s.id), <String>['c', 'b', 'a', 'd']);
    expect(defaultHits.any((SessionSummary s) => s.id == 'e'), isFalse);
  });
}
