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

  test('非 snapshot 帧不覆盖已有 revision/logEpoch', () {
    final ConversationRevisionTracker tracker = ConversationRevisionTracker();
    tracker.observe(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{'revision': 4, 'logEpoch': 'epoch-x'},
    });
    tracker.observe(<String, Object?>{'kind': 'deltas', 'deltas': <Object?>[]});

    expect(tracker.revision, 4);
    expect(tracker.logEpoch, 'epoch-x');
  });
}
