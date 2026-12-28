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
    expect(
      (envelope['payload']! as Map<String, Object?>)['target'],
      <String, Object?>{'rowId': 12, 'entityId': 'entity-12'},
    );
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

  test('proto.staleRevision：刷新 snapshot 后自动重试一次', () async {
    final TurnCursor cursor = _cursorFromSnapshot();
    final List<int> revisions = <int>[];
    int calls = 0;

    await sendRetryWithCursor(
      cursor: cursor,
      resync: () async {
        cursor.observe(<String, Object?>{
          'kind': 'snapshot',
          'snapshot': <String, Object?>{'revision': 4, 'logEpoch': 'epoch-b'},
        });
      },
      send: (int revision, String epoch) async {
        calls += 1;
        revisions.add(revision);
        return calls == 1
            ? <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleRevision'}
            : <String, Object?>{'status': 'accepted'};
      },
    );

    expect(calls, 2);
    expect(revisions, <int>[3, 4], reason: '刷新后必须用新 revision 重发');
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
            'snapshot': <String, Object?>{'revision': 2, 'logEpoch': 'epoch-b'},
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
}
