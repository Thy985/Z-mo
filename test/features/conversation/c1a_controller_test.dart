import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/conversation/chat_controller.dart';
import 'package:zcode_mobile/features/conversation/timeline_marker.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';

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
  return (controller: controller, factory: factory, repository: repository, store: store);
}

Map<String, Object?> timelineMarkerRow(
  int rowId, {
  String type = 'compact',
  String status = 'success',
  String? origin = 'manual',
  int createdAt = 1700000000000,
  int? tokensBefore,
  int? tokensAfter,
  String? sourceCommandId,
}) => <String, Object?>{
  'rowId': rowId,
  'turnId': 'turn-1',
  'kind': 'timelineMarker',
  'createdAt': createdAt,
  'createdAtSeq': 0,
  'sourceCommandId': ?sourceCommandId,
  'marker': <String, Object?>{
    'type': type,
    'status': status,
    'origin': ?origin,
    'tokensBefore': ?tokensBefore,
    'tokensAfter': ?tokensAfter,
  },
};

Map<String, Object?> snapshotWithUsage(Object? usage, {Map<String, Object?>? availability}) =>
    <String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 3,
        'logEpoch': 'epoch-1',
        'rows': <String, Object?>{'window': <Map<String, Object?>>[]},
        'control': <String, Object?>{'phase': 'idle'},
        'usage': usage,
        'availability': ?availability,
        'pendingInteractions': <Map<String, Object?>>[],
      },
    };

void main() {
  test('usage 解析：snapshot.usage.contextWindow.usedTokens/maxTokens 与 patch.usage 整键替换', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    expect(c.hasContextUsage, isFalse);
    expect(c.contextUsageRatio, isNull);

    result.factory.emit(
      snapshotWithUsage(<String, Object?>{
        'contextWindow': <String, Object?>{'usedTokens': 6200, 'maxTokens': 10000},
        'cumulative': <String, Object?>{'inputTokens': 1200, 'outputTokens': 300},
      }),
    );
    expect(c.contextUsed, 6200);
    expect(c.contextWindow, 10000);
    expect(c.contextUsageRatio, closeTo(0.62, 0.001));
    expect(c.cumulativeInputTokens, 1200);

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'usage': <String, Object?>{
            'contextWindow': <String, Object?>{'usedTokens': 9000, 'maxTokens': 10000},
          },
        },
      },
    ]);
    expect(c.contextUsed, 9000);
    expect(c.contextWindow, 10000);

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'usage': <String, Object?>{'contextWindow': null},
        },
      },
    ]);
    expect(c.hasContextUsage, isFalse);
    expect(c.contextUsed, isNull);
    c.dispose();
  });

  test('usage 异常值（maxTokens<=0 / 字段缺失）整段隐藏', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emit(
      snapshotWithUsage(<String, Object?>{
        'contextWindow': <String, Object?>{'usedTokens': 100, 'maxTokens': 0},
      }),
    );
    expect(c.hasContextUsage, isFalse);
    result.factory.emit(snapshotWithUsage(<String, Object?>{'contextWindow': null}));
    expect(c.hasContextUsage, isFalse);
    result.factory.emit(snapshotWithUsage(<String, Object?>{'cumulative': <String, Object?>{}}));
    expect(c.hasContextUsage, isFalse);
    c.dispose();
  });

  test('compact idle：立即发命令并显示正在压缩，不新增用户气泡、不动 queuedTurn', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitSnapshot(rows: <Map<String, Object?>>[userRow(0, '你好')], phase: 'idle');
    final int blocksBefore = c.session.blocks.length;
    final bool ok = await c.compact();
    expect(ok, isTrue);
    expect(result.factory.transport.compacts, 1);
    expect(c.compactStatus, '正在压缩上下文…');
    expect(c.compactQueued, isFalse);
    expect(c.session.blocks.length, blocksBefore);
    expect(c.session.queuedTurn, isNull);
    c.dispose();
  });

  test('compact busy：引擎 FIFO，UI 置排队态（无取消键），不碰 B2-3 queuedTurn', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '跑测试'), assistantRow(1, '处理中')],
    );
    expect(c.turnActive, isTrue);
    final bool ok = await c.compact();
    expect(ok, isTrue);
    expect(result.factory.transport.compacts, 1);
    // queue 投影含 compact 项（busy FIFO）：排队态由 queue 派生。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{'kind': 'compact', 'queueItemId': 'q1'},
            ],
            'autoDrain': true,
          },
        },
      },
    ]);
    expect(c.compactQueued, isTrue);
    expect(c.compactStatus, isNull);
    expect(c.session.queuedTurn, isNull);
    expect(c.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length, 1);
    // 排队中再次触发不双发。
    expect(await c.compact(), isFalse);
    expect(result.factory.transport.compacts, 1);
    c.dispose();
  });

  test('busy ACK 到 queue 投影到达间连点两次 compact 不双发；队列到达后仍防双发；marker 终态+queue 清空后可再次触发', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '跑测试'), assistantRow(1, '处理中')],
    );
    expect(c.turnActive, isTrue);
    // 不发 queue 帧：busy ACK 后短闩锁生效。
    expect(await c.compact(), isTrue);
    expect(await c.compact(), isFalse, reason: 'ACK 到 queue 投影空窗不得双发');
    expect(result.factory.transport.compacts, 1);
    // queue 投影到达：队列含 compact 项仍防双发。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{'kind': 'compact', 'queueItemId': 'q1'},
            ],
            'autoDrain': true,
          },
        },
      },
    ]);
    expect(c.compactQueued, isTrue);
    expect(await c.compact(), isFalse);
    expect(result.factory.transport.compacts, 1);
    // marker 终态 + queue 清空 → 闩锁清除，下一次可正常触发。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': timelineMarkerRow(9, status: 'success', origin: 'manual'),
      },
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{'items': <Object?>[]},
        },
      },
    ]);
    expect(c.compactQueued, isFalse);
    expect(await c.compact(), isTrue);
    expect(result.factory.transport.compacts, 2);
    c.dispose();
  });

  test('compact 防双发：sending 期间第二次点击不再发', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    final Completer<void> gate = Completer<void>();
    result.factory.transport.compactGate = gate;
    final Future<bool> first = c.compact();
    expect(c.compactSending, isTrue);
    final bool second = await c.compact();
    expect(second, isFalse);
    gate.complete();
    expect(await first, isTrue);
    expect(result.factory.transport.compacts, 1);
    expect(c.compactSending, isFalse);
    c.dispose();
  });

  test('compact 失败：真实错误、不新增气泡、可重试', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitSnapshot(rows: <Map<String, Object?>>[userRow(0, '你好')]);
    result.factory.transport.failCompact = true;
    final bool ok = await c.compact();
    expect(ok, isFalse);
    expect(c.compactError, contains('上下文压缩失败'));
    expect(c.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length, 1);
    result.factory.transport.failCompact = false;
    expect(await c.compact(), isTrue);
    expect(c.compactError, isNull);
    c.dispose();
  });

  test('availability.compact.allowed=false → 灰显原因且不发命令', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emit(
      snapshotWithUsage(
        null,
        availability: <String, Object?>{
          'compact': <String, Object?>{'allowed': false, 'reasonCode': 'guard.compact.notEnough'},
        },
      ),
    );
    expect(c.compactAvailable, isFalse);
    expect(c.compactUnavailableReason, '消息太少，暂时不用压缩');
    expect(await c.compact(), isFalse);
    expect(result.factory.transport.compacts, 0);
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'availability': <String, Object?>{
            'compact': <String, Object?>{'allowed': true},
          },
        },
      },
    ]);
    expect(c.compactAvailable, isTrue);
    c.dispose();
  });

  test('timelineMarker compact success：入内存列表、状态收敛，不持久化进 blocks', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitSnapshot(rows: <Map<String, Object?>>[userRow(0, '你好')]);
    await c.compact();
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': timelineMarkerRow(
          7,
          status: 'success',
          origin: 'manual',
          tokensBefore: 9000,
          tokensAfter: 1200,
        ),
      },
    ]);
    expect(c.timelineMarkers.length, 1);
    expect(c.timelineMarkers.first.rowId, 7);
    expect(c.timelineMarkers.first.renderable, isTrue);
    expect(c.timelineMarkers.first.originLabel, '手动');
    expect(c.compactStatus, '上下文已压缩');
    expect(c.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length, 1);
    expect(c.session.toMap().toString().contains('timelineMarker'), isFalse);
    await c.flushSaves();
    final ChatSession? persisted = await result.repository.load(c.session.id);
    expect(persisted, isNotNull);
    expect(persisted!.blocks.any((ChatBlock b) => b.text.contains('上下文已压缩')), isFalse);
    c.dispose();
  });

  test('timelineMarker auto success：自动压缩只展示提示，不提供开关', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': timelineMarkerRow(8, status: 'success', origin: 'auto'),
      },
    ]);
    expect(c.compactAutoNotice, isTrue);
    expect(c.compactStatus, isNull);
    expect(c.timelineMarkers.first.isAuto, isTrue);
    c.dispose();
  });

  test('timelineMarker failed：显示真实错误', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': timelineMarkerRow(9, status: 'failed', origin: 'manual'),
      },
    ]);
    expect(c.compactError, '上下文压缩失败');
    expect(c.timelineMarkers.first.renderable, isFalse);
    c.dispose();
  });

  test(
    '未知 wire 行（subagent/artifact/hookInvocation/非 compact marker）不崩、不落盘、不回落 assistant',
    () async {
      final result = await _pumpController();
      final ChatController c = result.controller;
      result.factory.emitSnapshot(
        rows: <Map<String, Object?>>[
          <String, Object?>{
            'rowId': 1,
            'turnId': 't1',
            'kind': 'subagent',
            'subagentId': 'sub-1',
            'state': 'running',
            'createdAt': 1,
            'createdAtSeq': 0,
          },
          <String, Object?>{
            'rowId': 2,
            'turnId': 't1',
            'kind': 'artifact',
            'artifactId': 'art-1',
            'title': 'report',
            'createdAt': 2,
            'createdAtSeq': 0,
          },
          <String, Object?>{
            'rowId': 3,
            'turnId': 't1',
            'kind': 'hookInvocation',
            'hookInvocationId': 'h1',
            'hookEventName': 'PreToolUse',
            'hookCount': 1,
            'state': 'completed',
            'startedAt': 3,
            'lane': 'toolBefore',
            'executions': <Object?>[],
          },
          timelineMarkerRow(4, type: 'modelChange', status: 'success', origin: null),
        ],
      );
      expect(c.session.blocks, isEmpty);
      expect(c.timelineMarkers, isEmpty);
      result.factory.emitDeltas(<Map<String, Object?>>[
        <String, Object?>{
          'op': 'row.appended',
          'row': <String, Object?>{
            'rowId': 5,
            'turnId': 't1',
            'kind': 'artifact',
            'artifactId': 'art-2',
            'createdAt': 5,
            'createdAtSeq': 0,
          },
        },
      ]);
      expect(c.session.blocks, isEmpty);
      expect(c.session.toMap().toString().contains('timelineMarker'), isFalse);
      c.dispose();
    },
  );

  test('TimelineMarker 解析：origin 缺失不猜、非 compact 忽略渲染', () {
    final TimelineMarker marker = TimelineMarker.fromRow(
      timelineMarkerRow(1, status: 'success', origin: null),
    )!;
    expect(marker.origin, isNull);
    expect(marker.originLabel, isNull);
    expect(marker.renderable, isTrue);
    final TimelineMarker other = TimelineMarker.fromRow(
      timelineMarkerRow(2, type: 'goalSet', status: 'success'),
    )!;
    expect(other.isCompact, isFalse);
    expect(other.renderable, isFalse);
  });

  test('compactQueued 由 queue 投影派生：snapshot 含 compact → true；patch 清空 → false', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    expect(c.compactQueued, isFalse);
    result.factory.emitSnapshot(rows: <Map<String, Object?>>[], phase: 'idle');
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{'kind': 'compact', 'queueItemId': 'q1'},
            ],
            'autoDrain': true,
          },
        },
      },
    ]);
    expect(c.compactQueued, isTrue);
    expect(c.queuePaused, isFalse);
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{'items': <Object?>[]},
        },
      },
    ]);
    expect(c.compactQueued, isFalse);
    c.dispose();
  });

  test('stop 后 queue 保留 compact 项且 autoDrain=false/pauseReason=stopped：仍排队态 + 暂停文案', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{'kind': 'compact', 'queueItemId': 'q1'},
            ],
            'autoDrain': false,
            'pauseReason': 'stopped',
          },
        },
      },
    ]);
    expect(c.compactQueued, isTrue);
    expect(c.queuePaused, isTrue);
    // 恢复发送/队列恢复（autoDrain=true 或 pauseReason 消失）→ 暂停态解除，排队态由项决定。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{'kind': 'compact', 'queueItemId': 'q1'},
            ],
            'autoDrain': true,
          },
        },
      },
    ]);
    expect(c.compactQueued, isTrue);
    expect(c.queuePaused, isFalse);
    c.dispose();
  });

  test('compact marker 终态且 queue 无 compact 项 → compactQueued false', () async {
    final result = await _pumpController();
    final ChatController c = result.controller;
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': timelineMarkerRow(7, status: 'success', origin: 'manual'),
      },
    ]);
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{'items': <Object?>[]},
        },
      },
    ]);
    expect(c.compactQueued, isFalse);
    expect(c.compactStatus, '上下文已压缩');
    c.dispose();
  });
}
