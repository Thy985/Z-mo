import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';

void main() {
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

  test('真实回合的 provider/model 与回退标记随会话持久化', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession session = repository.create()
      ..actualProviderId = 'byok-developer-amd-com-cn'
      ..actualModelId = 'Hy4.1-flash'
      ..requestedProviderId = 'account:zai-start-plan'
      ..requestedModelId = 'GLM-5.4';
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

  test('全局最近实际模型持久化，冷启动直接可读', () async {
    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    const LastModelRecord record = LastModelRecord(
      providerId: 'byok-developer-amd-com-cn',
      modelId: 'Hy4.1-flash',
      requestedProviderId: 'account:zai-start-plan',
      requestedModelId: 'GLM-5.4',
      registryFallback: true,
    );
    await repository.saveLastModel(record);

    final LocalSessionRepository reopened = LocalSessionRepository(store: store);
    final LastModelRecord? loaded = await reopened.lastModel();
    expect(loaded, record);
    expect(loaded!.modelId, 'Hy4.1-flash');
    expect(loaded.registryFallback, isTrue);
  });

  test('旧数据迁移：BYOK 实际模型回填 registryFallback（会话与全局）', () async {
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
    final LastModelRecord? last = await reopened.lastModel();
    expect(last!.registryFallback, isTrue, reason: '账号已登录且实际为 BYOK 视为回退');
    final ChatSession session = (await reopened.list()).single;
    expect(session.registryFallback, isTrue);
    expect(session.modelFallbackDetected, isTrue);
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
    expect(decoded['version'], 1);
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
}
