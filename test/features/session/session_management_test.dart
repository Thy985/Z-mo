import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/core/model/effective_model.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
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
                      'localPath': '/data/user/0/com.zcode.mobile/files/attachments/att_12345678/a.png',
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
}
