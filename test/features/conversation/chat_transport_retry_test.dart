import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/conversation/chat_transport.dart';

TurnCursor _cursorFromSnapshot({int revision = 3, String epoch = 'epoch-abc'}) {
  final TurnCursor cursor = TurnCursor();
  cursor.observe(<String, Object?>{
    'kind': 'snapshot',
    'snapshot': <String, Object?>{
      'revision': revision,
      'logEpoch': epoch,
      'rows': <String, Object?>{
        'window': <Map<String, Object?>>[
          <String, Object?>{
            'rowId': 12,
            'entityId': 'entity-12',
            'kind': 'assistantText',
            'state': 'interrupted',
            'actions': <String, Object?>{'canRetry': true},
          },
        ],
      },
    },
  });
  return cursor;
}

void main() {
  test('TurnCursor 从 snapshot 解析 rowId/entityId/revision/logEpoch', () {
    final TurnCursor cursor = _cursorFromSnapshot();

    expect(cursor.ready, isTrue);
    expect(cursor.rowId, 12);
    expect(cursor.entityId, 'entity-12');
    expect(cursor.revision, 3);
    expect(cursor.logEpoch, 'epoch-abc');

    final Map<String, Object?> envelope = buildRetryEnvelope(
      commandId: 'cmd_1',
      clientId: 'client_1',
      sessionId: 'sess_1',
      rowId: cursor.rowId!,
      entityId: cursor.entityId!,
      baseRevision: cursor.revision!,
      baseLogEpoch: cursor.logEpoch!,
    );
    expect(envelope['type'], 'retryTurn');
    expect(envelope['baseRevision'], 3);
    expect(envelope['baseLogEpoch'], 'epoch-abc');
    expect((envelope['payload']! as Map<String, Object?>)['target'], <String, Object?>{
      'rowId': 12,
      'entityId': 'entity-12',
    });
  });

  test('旧快照给数字 logEpoch 时也转成字符串，不能丢字段', () {
    final TurnCursor cursor = TurnCursor();
    cursor.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{'revision': 2, 'logEpoch': 5},
    });

    expect(cursor.logEpoch, '5');
    expect(cursor.revision, 2);
  });

  test('deltas 追加行同样推进游标；移除行清空 retry 目标', () {
    final TurnCursor cursor = _cursorFromSnapshot();
    cursor.observe(<String, Object?>{
      'kind': 'deltas',
      'deltas': <Map<String, Object?>>[
        <String, Object?>{
          'op': 'row.appended',
          'row': <String, Object?>{
            'rowId': 20,
            'entityId': 'entity-20',
            'kind': 'assistantText',
            'state': 'interrupted',
            'actions': <String, Object?>{'canRetry': true},
          },
        },
      ],
    });
    expect(cursor.rowId, 20);
    expect(cursor.entityId, 'entity-20');

    cursor.observe(<String, Object?>{
      'kind': 'deltas',
      'deltas': <Map<String, Object?>>[
        <String, Object?>{'op': 'row.removed', 'fromRowId': 18},
      ],
    });
    expect(cursor.hasTarget, isFalse);
  });

  test('snapshot 先清旧 target：不可重试/非 assistant 行不得成为目标', () {
    final TurnCursor cursor = _cursorFromSnapshot();
    expect(cursor.rowId, 12);

    // 新快照里的 assistant 行没有 canRetry：旧 target 必须失效。
    cursor.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 4,
        'logEpoch': 'epoch-b',
        'rows': <String, Object?>{
          'window': <Map<String, Object?>>[
            <String, Object?>{
              'rowId': 13,
              'entityId': 'entity-13',
              'kind': 'assistantText',
              'state': 'complete',
            },
            <String, Object?>{
              'rowId': 14,
              'entityId': 'entity-14',
              'kind': 'userInput',
              'actions': <String, Object?>{'canRetry': true},
            },
          ],
        },
      },
    });
    expect(cursor.hasTarget, isFalse);
    expect(cursor.revision, 4);
  });

  test('state.updated 的 patch.revision（现网形态）：首次 retryTurn 即用最新值', () async {
    final TurnCursor cursor = TurnCursor();
    cursor.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 0,
        'logEpoch': 'epoch-live',
        'rows': <String, Object?>{
          'window': <Map<String, Object?>>[
            <String, Object?>{
              'rowId': 60,
              'entityId': 'entity-60',
              'kind': 'assistantText',
              'state': 'complete',
              'actions': <String, Object?>{'canRetry': true},
            },
          ],
        },
      },
    });
    // 现网日志形状：{"op":"state.updated","patch":{"revision":N}}
    cursor.observe(<String, Object?>{
      'kind': 'deltas',
      'deltas': <Map<String, Object?>>[
        <String, Object?>{
          'op': 'state.updated',
          'patch': <String, Object?>{'revision': 12},
        },
      ],
    });
    expect(cursor.revision, 12);

    final List<int> revisions = <int>[];
    await sendRetryWithCursor(
      cursor: cursor,
      send: (int revision, String epoch) async {
        revisions.add(revision);
        return <String, Object?>{'status': 'accepted'};
      },
    );

    expect(revisions, <int>[12], reason: '首次 retryTurn 直接用 patch.revision，不再 stale');
  });

  test('delta 的 state.rev 单调更新 revision：首次重试不再 stale', () {
    final TurnCursor cursor = TurnCursor();
    cursor.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 0,
        'logEpoch': 'epoch-live',
        'rows': <String, Object?>{'window': <Object?>[]},
      },
    });
    expect(cursor.revision, 0);

    cursor.observe(<String, Object?>{
      'kind': 'deltas',
      'deltas': <Map<String, Object?>>[
        <String, Object?>{'op': 'state.rev', 'rev': 6},
        <String, Object?>{
          'op': 'row.upserted',
          'row': <String, Object?>{
            'rowId': 50,
            'entityId': 'entity-50',
            'kind': 'assistantText',
            'state': 'interrupted',
          },
        },
      ],
    });

    expect(cursor.revision, 6, reason: '消费 delta rev，首次重试直接用最新 revision');
    expect(cursor.rowId, 50);
    expect(cursor.ready, isTrue);
  });

  test('真实中断行没有 actions：按 state=interrupted 接受为继续目标', () {
    final TurnCursor cursor = TurnCursor();
    cursor.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 7,
        'logEpoch': 'epoch-real',
        'rows': <String, Object?>{
          'window': <Map<String, Object?>>[
            <String, Object?>{
              'rowId': 31,
              'turnId': 'turn-31',
              'entityId': 'entity-31',
              'kind': 'assistantText',
              'text': '半截回答',
              'state': 'interrupted',
            },
          ],
        },
      },
    });

    expect(cursor.hasTarget, isTrue);
    expect(cursor.rowId, 31);
    expect(cursor.entityId, 'entity-31');
  });

  test('actions 存在但 canRetry 不为 true：尊重引擎结论拒绝该行', () {
    final TurnCursor cursor = TurnCursor();
    cursor.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 8,
        'logEpoch': 'epoch-real',
        'rows': <String, Object?>{
          'window': <Map<String, Object?>>[
            <String, Object?>{
              'rowId': 32,
              'entityId': 'entity-32',
              'kind': 'assistantText',
              'state': 'interrupted',
              'actions': <String, Object?>{'canFork': true},
            },
          ],
        },
      },
    });

    expect(cursor.hasTarget, isFalse);
  });

  test('误目标防护：最后一条 assistant 不可重试时不回退到更早的中断行', () {
    final TurnCursor cursor = TurnCursor();
    cursor.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 9,
        'logEpoch': 'epoch-real',
        'rows': <String, Object?>{
          'window': <Map<String, Object?>>[
            <String, Object?>{
              'rowId': 40,
              'entityId': 'entity-40',
              'kind': 'assistantText',
              'state': 'interrupted',
            },
            <String, Object?>{
              'rowId': 41,
              'entityId': 'entity-41',
              'kind': 'assistantText',
              'state': 'complete',
            },
          ],
        },
      },
    });

    expect(cursor.hasTarget, isFalse, reason: '不能重试上一段旧回答');
  });

  test('delta 收到真实中断行（无 actions）也能建立继续目标', () {
    final TurnCursor cursor = TurnCursor();
    cursor.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 2,
        'logEpoch': 'epoch-a',
        'rows': <String, Object?>{'window': <Object?>[]},
      },
    });
    cursor.observe(<String, Object?>{
      'kind': 'deltas',
      'deltas': <Map<String, Object?>>[
        <String, Object?>{
          'op': 'row.upserted',
          'row': <String, Object?>{
            'rowId': 33,
            'entityId': 'entity-33',
            'kind': 'assistantText',
            'state': 'interrupted',
          },
        },
      ],
    });

    expect(cursor.rowId, 33);
    expect(cursor.entityId, 'entity-33');
  });

  test('快照未同步：抛类型化 cursorUnavailable', () async {
    await expectLater(
      sendRetryWithCursor(
        cursor: TurnCursor(),
        send: (int revision, String epoch) async => <String, Object?>{'status': 'accepted'},
      ),
      throwsA(
        isA<ChatTransportException>().having(
          (ChatTransportException e) => e.kind,
          'kind',
          ChatTransportErrorKind.cursorUnavailable,
        ),
      ),
    );
  });

  test('proto.staleRevision：resync 等下一帧 snapshot 后才重试（不同步注入）', () async {
    final TurnCursor cursor = _cursorFromSnapshot();
    final SnapshotGate gate = SnapshotGate();
    final List<int> revisions = <int>[];
    int calls = 0;

    final Future<void> pending = sendRetryWithCursor(
      cursor: cursor,
      resync: () async {
        // 与真实实现一致：先发 subscribe，再等下一帧 snapshot。
        await gate.next();
      },
      send: (int revision, String epoch) async {
        calls += 1;
        revisions.add(revision);
        return calls == 1
            ? <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleRevision'}
            : <String, Object?>{'status': 'accepted'};
      },
    );

    // resync 还没拿到 snapshot：不得立即用旧 revision 重试。
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    expect(revisions, <int>[3]);

    final Map<String, Object?> snapshotFrame = <String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 4,
        'logEpoch': 'epoch-b',
        'rows': <String, Object?>{
          'window': <Map<String, Object?>>[
            <String, Object?>{
              'rowId': 12,
              'entityId': 'entity-12',
              'kind': 'assistantText',
              'state': 'interrupted',
              'actions': <String, Object?>{'canRetry': true},
            },
          ],
        },
      },
    };
    // 与真实传输同一顺序：帧先喂 cursor，再唤醒 snapshot 等待器。
    cursor.observe(snapshotFrame);
    gate.onFrame(snapshotFrame);
    await pending;

    expect(calls, 2);
    expect(revisions, <int>[3, 4], reason: '刷新后必须用新 revision 重发');
  });

  test('resync 超时（snapshot 未到）：抛类型化 staleRevision，不拿旧游标重试', () async {
    final TurnCursor cursor = _cursorFromSnapshot();
    int calls = 0;

    await expectLater(
      sendRetryWithCursor(
        cursor: cursor,
        resync: () async {
          final SnapshotGate gate = SnapshotGate();
          await gate.next(timeout: const Duration(milliseconds: 10));
        },
        send: (int revision, String epoch) async {
          calls += 1;
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleRevision'};
        },
      ),
      throwsA(
        isA<ChatTransportException>().having(
          (ChatTransportException e) => e.kind,
          'kind',
          ChatTransportErrorKind.staleRevision,
        ),
      ),
    );
    expect(calls, 1);
  });

  test('staleRevision 刷新后仍被拒：只重试一次并抛类型化 staleRevision', () async {
    final TurnCursor cursor = _cursorFromSnapshot(revision: 1, epoch: 'epoch-a');
    int calls = 0;
    int resyncs = 0;

    await expectLater(
      sendRetryWithCursor(
        cursor: cursor,
        resync: () async {
          resyncs += 1;
          cursor.observe(<String, Object?>{
            'kind': 'snapshot',
            'snapshot': <String, Object?>{
              'revision': 2,
              'logEpoch': 'epoch-b',
              'rows': <String, Object?>{
                'window': <Map<String, Object?>>[
                  <String, Object?>{
                    'rowId': 12,
                    'entityId': 'entity-12',
                    'kind': 'assistantText',
                    'state': 'interrupted',
                    'actions': <String, Object?>{'canRetry': true},
                  },
                ],
              },
            },
          });
        },
        send: (int revision, String epoch) async {
          calls += 1;
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleRevision'};
        },
      ),
      throwsA(
        isA<ChatTransportException>().having(
          (ChatTransportException e) => e.kind,
          'kind',
          ChatTransportErrorKind.staleRevision,
        ),
      ),
    );
    expect(calls, 2);
    expect(resyncs, 1);
  });

  test('非 staleRevision 的拒绝不刷新、不重试，抛 rejected', () async {
    final TurnCursor cursor = _cursorFromSnapshot(revision: 1, epoch: 'epoch-a');
    int calls = 0;
    int resyncs = 0;

    await expectLater(
      sendRetryWithCursor(
        cursor: cursor,
        resync: () async => resyncs += 1,
        send: (int revision, String epoch) async {
          calls += 1;
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.invalidPayload'};
        },
      ),
      throwsA(
        isA<ChatTransportException>().having(
          (ChatTransportException e) => e.kind,
          'kind',
          ChatTransportErrorKind.rejected,
        ),
      ),
    );
    expect(calls, 1);
    expect(resyncs, 0);
  });
  test('switchCollaborationMode：游标未就绪且无 resync 时明确报错且不发信封', () async {
    final TurnCursor cursor = TurnCursor();
    int sends = 0;
    await expectLater(
      sendSwitchCollaborationModeWithCursor(
        cursor: cursor,
        send: (int revision, String? epoch) async {
          sends += 1;
          return <String, Object?>{'status': 'accepted'};
        },
      ),
      throwsA(
        isA<ChatTransportException>()
            .having((e) => e.kind, 'kind', ChatTransportErrorKind.cursorUnavailable)
            .having((e) => e.message, 'message', contains('尚未同步')),
      ),
    );
    expect(sends, 0);
  });

  test('switchCollaborationMode：游标缺 revision 时先 resync 再带新 baseRevision 发送', () async {
    final TurnCursor cursor = TurnCursor();
    final List<int> sentRevisions = <int>[];
    await sendSwitchCollaborationModeWithCursor(
      cursor: cursor,
      resync: () async {
        cursor.observe(<String, Object?>{
          'kind': 'snapshot',
          'snapshot': <String, Object?>{
            'revision': 11,
            'logEpoch': 'epoch-new',
            'rows': <String, Object?>{},
          },
        });
      },
      send: (int revision, String? epoch) async {
        sentRevisions.add(revision);
        return <String, Object?>{'status': 'accepted'};
      },
    );
    expect(sentRevisions, <int>[11]);
  });

  test('switchCollaborationMode：staleRevision 刷新 snapshot 后重试一次成功', () async {
    final TurnCursor cursor = _cursorFromSnapshot(revision: 3, epoch: 'e1');
    int resyncs = 0;
    final List<int> sentRevisions = <int>[];
    await sendSwitchCollaborationModeWithCursor(
      cursor: cursor,
      resync: () async {
        resyncs += 1;
        cursor.observe(<String, Object?>{
          'kind': 'snapshot',
          'snapshot': <String, Object?>{
            'revision': 4,
            'logEpoch': 'e2',
            'rows': <String, Object?>{},
          },
        });
      },
      send: (int revision, String? epoch) async {
        sentRevisions.add(revision);
        if (revision == 3) {
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleRevision'};
        }
        return <String, Object?>{'status': 'accepted'};
      },
    );
    expect(resyncs, 1);
    expect(sentRevisions, <int>[3, 4]);
  });

  test('switchCollaborationMode：staleLogEpoch 同样刷新后重试一次', () async {
    final TurnCursor cursor = _cursorFromSnapshot(revision: 3, epoch: 'e1');
    int resyncs = 0;
    final List<int> sentRevisions = <int>[];
    await sendSwitchCollaborationModeWithCursor(
      cursor: cursor,
      resync: () async {
        resyncs += 1;
        cursor.observe(<String, Object?>{
          'kind': 'snapshot',
          'snapshot': <String, Object?>{
            'revision': 5,
            'logEpoch': 'e2',
            'rows': <String, Object?>{},
          },
        });
      },
      send: (int revision, String? epoch) async {
        sentRevisions.add(revision);
        if (revision == 3) {
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleLogEpoch'};
        }
        return <String, Object?>{'status': 'accepted'};
      },
    );
    expect(resyncs, 1);
    expect(sentRevisions, <int>[3, 5]);
  });

  test('switchCollaborationMode：刷新后仍 stale 只重试一次并抛 staleRevision', () async {
    final TurnCursor cursor = _cursorFromSnapshot(revision: 3, epoch: 'e1');
    int resyncs = 0;
    int sends = 0;
    await expectLater(
      sendSwitchCollaborationModeWithCursor(
        cursor: cursor,
        resync: () async {
          resyncs += 1;
          cursor.observe(<String, Object?>{
            'kind': 'snapshot',
            'snapshot': <String, Object?>{
              'revision': 4,
              'logEpoch': 'e2',
              'rows': <String, Object?>{},
            },
          });
        },
        send: (int revision, String? epoch) async {
          sends += 1;
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleRevision'};
        },
      ),
      throwsA(
        isA<ChatTransportException>().having(
          (e) => e.kind,
          'kind',
          ChatTransportErrorKind.staleRevision,
        ),
      ),
    );
    expect(resyncs, 1);
    expect(sends, 2);
  });

  test('switchCollaborationMode：非 stale 拒绝不刷新不重试', () async {
    final TurnCursor cursor = _cursorFromSnapshot(revision: 3, epoch: 'e1');
    int resyncs = 0;
    int sends = 0;
    await expectLater(
      sendSwitchCollaborationModeWithCursor(
        cursor: cursor,
        resync: () async => resyncs += 1,
        send: (int revision, String? epoch) async {
          sends += 1;
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.invalidPayload'};
        },
      ),
      throwsA(
        isA<ChatTransportException>()
            .having((e) => e.kind, 'kind', ChatTransportErrorKind.rejected)
            .having((e) => e.message, 'message', contains('proto.invalidPayload')),
      ),
    );
    expect(resyncs, 0);
    expect(sends, 1);
  });
}
