import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/conversation/chat_transport.dart';

void main() {
  test('CAS 信封同时携带 baseRevision(number) 与 baseLogEpoch(string)', () {
    final ConversationRevisionTracker tracker = ConversationRevisionTracker();
    tracker.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{'revision': 9, 'logEpoch': 'epoch-abc'},
    });

    expect(tracker.ready, isTrue);
    expect(tracker.revision, 9);
    expect(tracker.logEpoch, 'epoch-abc');

    final Map<String, Object?> envelope = buildRetryEnvelope(
      commandId: 'cmd_1',
      clientId: 'client_1',
      sessionId: 'sess_1',
      rowId: 12,
      entityId: 'entity-12',
      baseRevision: tracker.revision!,
      baseLogEpoch: tracker.logEpoch!,
    );
    expect(envelope['type'], 'retryTurn');
    expect(envelope['baseRevision'], 9);
    expect(envelope['baseLogEpoch'], 'epoch-abc');
    expect(
      (envelope['payload']! as Map<String, Object?>)['target'],
      <String, Object?>{'rowId': 12, 'entityId': 'entity-12'},
    );
  });

  test('旧快照给数字 logEpoch 时也转成字符串，不能丢字段', () {
    final ConversationRevisionTracker tracker = ConversationRevisionTracker();
    tracker.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{'revision': 2, 'logEpoch': 5},
    });

    expect(tracker.logEpoch, '5');
    expect(tracker.ready, isTrue);
  });

  test('proto.staleRevision：刷新 snapshot 后自动重试一次', () async {
    final ConversationRevisionTracker tracker = ConversationRevisionTracker();
    tracker.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{'revision': 3, 'logEpoch': 'epoch-a'},
    });
    final List<int> revisions = <int>[];
    int calls = 0;

    await sendRetryWithCasRefresh(
      tracker: tracker,
      resync: () async {
        tracker.observe(<String, Object?>{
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

  test('staleRevision 刷新后仍被拒：只重试一次并失败', () async {
    final ConversationRevisionTracker tracker = ConversationRevisionTracker();
    tracker.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{'revision': 1, 'logEpoch': 'epoch-a'},
    });
    int calls = 0;
    int resyncs = 0;

    await expectLater(
      sendRetryWithCasRefresh(
        tracker: tracker,
        resync: () async {
          resyncs += 1;
          tracker.observe(<String, Object?>{
            'kind': 'snapshot',
            'snapshot': <String, Object?>{'revision': 2, 'logEpoch': 'epoch-b'},
          });
        },
        send: (int revision, String epoch) async {
          calls += 1;
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleRevision'};
        },
      ),
      throwsA(isA<ChatTransportException>()),
    );
    expect(calls, 2);
    expect(resyncs, 1);
  });

  test('非 staleRevision 的拒绝不刷新、不重试', () async {
    final ConversationRevisionTracker tracker = ConversationRevisionTracker();
    tracker.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{'revision': 1, 'logEpoch': 'epoch-a'},
    });
    int calls = 0;
    int resyncs = 0;

    await expectLater(
      sendRetryWithCasRefresh(
        tracker: tracker,
        resync: () async => resyncs += 1,
        send: (int revision, String epoch) async {
          calls += 1;
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.invalidPayload'};
        },
      ),
      throwsA(isA<ChatTransportException>()),
    );
    expect(calls, 1);
    expect(resyncs, 0);
  });
}
