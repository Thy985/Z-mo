import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/features/session/chat_diff.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';

void main() {
  group('schema v4 迁移', () {
    test('v3 快照读入：新字段取默认值，模型观测/消息块/草稿不被改写，二次加载不写盘', () async {
      final MemorySessionStore store = MemorySessionStore();
      final DateTime created = DateTime(2026, 1, 1, 10);
      final DateTime updated = DateTime(2026, 1, 2, 10);
      await store.write(
        jsonEncode(<String, Object?>{
          'version': 3,
          'modelObservation': <String, Object?>{
            'providerId': 'byok-developer-amd-com-cn',
            'modelId': 'Hy4.1-flash',
            'requestedProviderId': 'account:zai-start-plan',
            'requestedModelId': 'GLM-5.4',
            'registryFallback': true,
            'selectionSource': 'fallback',
            'observedAt': '2026-01-02T09:00:00.000',
          },
          'sessions': <Object?>[
            <String, Object?>{
              'id': 'sess_v3',
              'engineSessionId': 'eng_v3',
              'title': 'v3 会话',
              'createdAt': created.toIso8601String(),
              'updatedAt': updated.toIso8601String(),
              'draft': '未发送草稿',
              'runState': 'interrupted',
              'unread': true,
              'lastPreview': '最后预览',
              'turnModel': <String, Object?>{
                'providerId': 'byok-developer-amd-com-cn',
                'modelId': 'Hy4.1-flash',
                'requestedProviderId': 'account:zai-start-plan',
                'requestedModelId': 'GLM-5.4',
                'registryFallback': true,
                'selectionSource': 'fallback',
              },
              'blocks': <Object?>[
                <String, Object?>{
                  'id': 'u1',
                  'kind': 'user',
                  'text': '带附件的消息',
                  'status': 'complete',
                  'attachments': <Object?>[
                    <String, Object?>{
                      'id': 'att_12345678',
                      'name': 'a.png',
                      'mime': 'image/png',
                      'sizeBytes': 2048,
                      'localPath':
                          '/data/user/0/com.zcode.mobile/files/attachments/att_12345678/a.png',
                      'remoteRef': 'ref-1',
                      'status': 'sent',
                    },
                  ],
                },
                <String, Object?>{
                  'id': 'diff-1',
                  'kind': 'diff',
                  'text': '',
                  'status': 'complete',
                  'diff': <String, Object?>{
                    'files': <Object?>[
                      <String, Object?>{
                        'path': 'lib/main.dart',
                        'additions': 2,
                        'deletions': 1,
                        'lines': <Object?>['@@ -1,2 +1,3 @@', ' context', '-old', '+new', '+more'],
                      },
                    ],
                    'truncated': false,
                  },
                },
              ],
            },
          ],
        }),
      );

      final LocalSessionRepository first = LocalSessionRepository(store: store);
      final int writesBeforeLoad = store.writes;
      final ChatSession session = (await first.list()).single;

      expect(session.pinned, isFalse);
      expect(session.archivedAt, isNull);
      expect(session.titleLocked, isFalse);
      expect(session.queuedTurn, isNull);
      expect(session.draft, '未发送草稿');
      expect(session.unread, isTrue, reason: '打开/迁移不改 unread');
      expect(session.updatedAt, updated);
      expect(session.runState, SessionRunState.interrupted);
      expect(session.turnModel.needsRefresh, isFalse, reason: 'v3 模型观测不得被 v4 迁移改写');
      expect(session.turnModel.selectionSource, ModelSelectionSource.fallback);
      expect(session.turnModel.providerId, 'byok-developer-amd-com-cn');
      expect(session.blocks.first.attachments.single.remoteRef, 'ref-1');
      expect(session.blocks.first.attachments.single.name, 'a.png');
      expect(session.blocks.last.diff!.files.single.path, 'lib/main.dart');
      expect(session.blocks.last.diff!.files.single.lines, contains('+new'));

      final ModelObservation? observation = await first.lastModel();
      expect(observation!.needsRefresh, isFalse);
      expect(observation.selectionSource, ModelSelectionSource.fallback);
      expect(observation.registryFallback, isTrue);

      final Map<String, Object?> persisted = jsonDecode(store.raw!) as Map<String, Object?>;
      expect(persisted['version'], 4, reason: '首次加载迁移写成 v4');
      final int writes = store.writes;
      expect(writes, writesBeforeLoad + 1, reason: 'v3→v4 首次加载只写回一次');

      final LocalSessionRepository second = LocalSessionRepository(store: store);
      final ChatSession again = (await second.list()).single;
      expect(again.pinned, isFalse);
      expect(store.writes, writes, reason: '二次加载看到 version=4 不再写盘');
      final Map<String, Object?> persistedAgain = jsonDecode(store.raw!) as Map<String, Object?>;
      expect(persistedAgain['version'], 4);
    });

    test('零消息会话迁移清理时 draft/queuedTurn 一并丢弃', () async {
      final MemorySessionStore store = MemorySessionStore(
        jsonEncode(<String, Object?>{
          'version': 3,
          'sessions': <Object?>[
            <String, Object?>{
              'id': 'empty-with-draft',
              'title': '新会话',
              'createdAt': '2026-01-01T00:00:00.000',
              'updatedAt': '2026-01-01T00:00:00.000',
              'draft': '残留草稿',
              'queuedTurn': <String, Object?>{
                'text': '残留排队',
                'createdAt': '2026-01-01T00:01:00.000',
              },
              'blocks': <Object?>[],
            },
          ],
        }),
      );
      final LocalSessionRepository repository = LocalSessionRepository(store: store);
      expect(await repository.list(), isEmpty);
      expect(await repository.recent(), isEmpty);
      final Map<String, Object?> persisted = jsonDecode(store.raw!) as Map<String, Object?>;
      expect(persisted['version'], 4);
      expect(persisted['sessions'], isEmpty);
    });
  });

  group('会话管理 API', () {
    Future<({LocalSessionRepository repo, MemorySessionStore store, ChatSession a, ChatSession b})>
    seed() async {
      final MemorySessionStore store = MemorySessionStore();
      final LocalSessionRepository repo = LocalSessionRepository(store: store);
      final ChatSession a = ChatSession(
        id: 'sess_a',
        createdAt: DateTime(2026, 1, 1, 8),
        updatedAt: DateTime(2026, 1, 1, 8),
        title: '旧会话 A',
        unread: true,
        draft: 'A 草稿',
      );
      a.blocks.add(ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: 'A 消息'));
      final ChatSession b = ChatSession(
        id: 'sess_b',
        createdAt: DateTime(2026, 1, 2, 8),
        updatedAt: DateTime(2026, 1, 2, 8),
        title: '新会话 B',
      );
      b.blocks.add(ChatBlock(id: 'u2', kind: ChatBlockKind.user, text: 'B 消息'));
      await repo.save(a);
      await repo.save(b);
      return (repo: repo, store: store, a: a, b: b);
    }

    test('排序：置顶优先 + updatedAt 倒序；置顶/取消置顶不改 updatedAt', () async {
      final seeded = await seed();
      final LocalSessionRepository repo = seeded.repo;
      final DateTime before = seeded.a.updatedAt;
      await repo.setPinned(seeded.a.id, true);
      final List<SessionSummary> items = await repo.recent(limit: 10);
      expect(items.first.id, seeded.a.id, reason: '置顶优先于更新的 B');
      expect(items.first.pinned, isTrue);
      final ChatSession pinned = (await repo.list()).firstWhere(
        (ChatSession item) => item.id == seeded.a.id,
      );
      expect(pinned.updatedAt, before, reason: '置顶不推 updatedAt');

      await repo.setPinned(seeded.a.id, false);
      final List<SessionSummary> back = await repo.recent(limit: 10);
      expect(back.first.id, seeded.b.id, reason: '取消置顶后回 updatedAt 倒序');
    });

    test('重命名：空标题拒绝、超 40 字截断、锁标题、不推 updatedAt/unread、可落盘', () async {
      final seeded = await seed();
      final LocalSessionRepository repo = seeded.repo;
      final MemorySessionStore store = seeded.store;
      final DateTime before = seeded.a.updatedAt;
      final int writesBefore = store.writes;

      expect(await repo.rename(seeded.a.id, '   '), isFalse);
      expect(store.writes, writesBefore, reason: '空标题拒绝且不落盘');
      expect((await repo.list()).firstWhere((ChatSession s) => s.id == seeded.a.id).title, '旧会话 A');

      expect(await repo.rename(seeded.a.id, '一' * 45), isTrue);
      expect(store.writes, writesBefore + 1, reason: '改名落盘一次');
      final ChatSession renamed = (await repo.list()).firstWhere(
        (ChatSession item) => item.id == seeded.a.id,
      );
      expect(renamed.title.length, 40, reason: '超过 40 字截断');
      expect(renamed.titleLocked, isTrue);
      expect(renamed.updatedAt, before, reason: '改名不推 updatedAt');
      expect(renamed.unread, isTrue, reason: '改名不改 unread');
      expect(renamed.draft, 'A 草稿');

      renamed.updateTitleFromFirstUser();
      expect(renamed.title.length, 40, reason: 'titleLocked 后自动标题不覆盖');

      final LocalSessionRepository reopened = LocalSessionRepository(store: store);
      final ChatSession reloaded = (await reopened.list()).firstWhere(
        (ChatSession item) => item.id == seeded.a.id,
      );
      expect(reloaded.title.length, 40);
      expect(reloaded.titleLocked, isTrue);
    });

    test('归档：默认列表排除、可恢复、清 pinned、不改 updatedAt/unread，附件引用仍可查', () async {
      final seeded = await seed();
      final LocalSessionRepository repo = seeded.repo;
      await repo.setPinned(seeded.a.id, true);
      final DateTime before = seeded.a.updatedAt;

      await repo.archive(seeded.a.id);
      expect(
        await repo.recent(limit: 10),
        everyElement(predicate<SessionSummary>((s) => s.id != seeded.a.id)),
      );
      expect(await repo.list(), everyElement(predicate<ChatSession>((s) => s.id != seeded.a.id)));
      final List<ChatSession> all = await repo.list(includeArchived: true);
      final ChatSession archived = all.firstWhere((ChatSession item) => item.id == seeded.a.id);
      expect(archived.archivedAt, isNotNull);
      expect(archived.pinned, isFalse, reason: '归档时取消置顶');
      expect(archived.updatedAt, before, reason: '归档不推 updatedAt');
      expect(archived.unread, isTrue, reason: '归档不清 unread');

      // 归档会话不能置顶
      await repo.setPinned(seeded.a.id, true);
      final ChatSession stillArchived = (await repo.list(includeArchived: true))
          .firstWhere((ChatSession item) => item.id == seeded.a.id);
      expect(stillArchived.pinned, isFalse, reason: '归档会话不能置顶');

      await repo.unarchive(seeded.a.id);
      final List<SessionSummary> restored = await repo.recent(limit: 10);
      expect(restored.map((SessionSummary item) => item.id), contains(seeded.a.id));
    });

    test('删除：load 为 null、recent 不含，不改 lastModel', () async {
      final seeded = await seed();
      final LocalSessionRepository repo = seeded.repo;
      const ModelObservation observation = ModelObservation(
        providerId: 'byok-developer-amd-com-cn',
        modelId: 'Hy4.1-flash',
      );
      await repo.saveModelObservation(observation);
      await repo.delete(seeded.a.id);
      expect(await repo.load(seeded.a.id), isNull);
      expect(
        (await repo.recent(limit: 10)).map((SessionSummary s) => s.id),
        isNot(contains(seeded.a.id)),
      );
      expect(await repo.lastModel(), observation, reason: '删除会话不得改全局模型');
    });

    test('搜索：标题/正文/预览命中，tool/diff/推理与草稿不命中，大小写不敏感', () async {
      final MemorySessionStore store = MemorySessionStore();
      final LocalSessionRepository repo = LocalSessionRepository(store: store);
      final ChatSession session = ChatSession(
        id: 'sess_search',
        createdAt: DateTime(2026, 1, 3),
        updatedAt: DateTime(2026, 1, 3),
        title: 'Fix Login Page',
      );
      session.blocks.addAll(<ChatBlock>[
        ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: '请把登录错误提示改成中文'),
        ChatBlock(id: 'a1', kind: ChatBlockKind.assistant, text: '已更新 src/login.ts 的中文提示'),
        ChatBlock(id: 't1', kind: ChatBlockKind.tool, text: 'TOOL_SECRET_TOKEN'),
        ChatBlock(id: 'r1', kind: ChatBlockKind.reasoning, text: 'REASONING_SECRET'),
        ChatBlock(
          id: 'd1',
          kind: ChatBlockKind.diff,
          diff: ChatDiff.fromMap(<Object?, Object?>{
            'files': <Object?>[
              <String, Object?>{
                'path': 'lib/secret_diff.dart',
                'additions': 1,
                'deletions': 0,
                'lines': <Object?>['+DIFF_SECRET'],
              },
            ],
          }),
        ),
      ]);
      session.refreshPreview();
      session.draft = 'DRAFT_SECRET';
      await repo.save(session);

      expect(
        (await repo.search('login')).map((s) => s.id),
        contains(session.id),
        reason: '标题 ASCII 大小写不敏感',
      );
      expect((await repo.search('中文提示')).single.id, session.id, reason: '正文命中');
      expect((await repo.search('中文提示')).single.matchSnippet, isNotNull);
      expect((await repo.search('TOOL_SECRET_TOKEN')), isEmpty, reason: '工具文本不命中');
      expect((await repo.search('REASONING_SECRET')), isEmpty, reason: '推理文本不命中');
      expect((await repo.search('DIFF_SECRET')), isEmpty, reason: 'diff 文本不命中');
      expect((await repo.search('DRAFT_SECRET')), isEmpty, reason: '草稿不命中');
      expect((await repo.search('   ')), isEmpty);
      expect((await repo.search('')), isEmpty);
    });

    test('搜索：默认不含归档、includeArchived 命中；排序置顶优先；结果上限 50 与片段上限 80', () async {
      final MemorySessionStore store = MemorySessionStore();
      final LocalSessionRepository repo = LocalSessionRepository(store: store);
      final ChatSession archived = ChatSession(
        id: 'sess_archived',
        createdAt: DateTime(2026, 3, 1),
        updatedAt: DateTime(2026, 3, 1),
        title: '归档关键词',
      );
      archived.blocks.add(ChatBlock(id: 'u0', kind: ChatBlockKind.user, text: '关键词内容'));
      await repo.save(archived);
      await repo.archive(archived.id);

      final ChatSession oldPinned = ChatSession(
        id: 'sess_old_pinned',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        title: '关键词旧会话',
      );
      oldPinned.blocks.add(ChatBlock(id: 'u1', kind: ChatBlockKind.user, text: '关键词'));
      await repo.save(oldPinned);
      await repo.setPinned(oldPinned.id, true);

      for (int i = 0; i < 55; i++) {
        final ChatSession item = ChatSession(
          id: 'sess_item_$i',
          createdAt: DateTime(2026, 2, 1),
          updatedAt: DateTime(2026, 2, 1).add(Duration(minutes: i)),
          title: '关键词会话 $i',
        );
        item.blocks.add(
          ChatBlock(id: 'u_$i', kind: ChatBlockKind.user, text: '关键词 ${'前缀' * 30} 命中 ${'后缀' * 30}'),
        );
        await repo.save(item);
      }

      final List<SessionSummary> results = await repo.search('关键词');
      expect(results.length, 50, reason: '结果上限 50');
      expect(results.first.id, oldPinned.id, reason: '置顶优先于 updatedAt');
      expect(results.map((s) => s.id), isNot(contains(archived.id)), reason: '默认不含归档');
      expect(results.every((s) => (s.matchSnippet ?? '').length <= 80), isTrue, reason: '片段 ≤ 80');
      expect(
        (await repo.search('关键词', includeArchived: true)).map((s) => s.id),
        contains(archived.id),
      );
      final SessionSummary bodyHit = results.firstWhere((s) => s.matchSnippet != null);
      expect(bodyHit.matchSnippet!.contains('关键词'), isTrue);
    });
  });
}
