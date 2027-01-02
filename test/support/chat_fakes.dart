import 'dart:async';

import 'package:zcode_mobile/engine/l2_rpc_client.dart';
import 'package:zcode_mobile/features/attachment/attachment_models.dart';
import 'package:zcode_mobile/features/conversation/chat_transport.dart';
import 'package:zcode_mobile/features/session/chat_diff.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';

/// 测试用对话传输：记录发送/停止/重试/审批回执，并由测试主动注入引擎帧。
class FakeChatTransportFactory implements ChatTransportFactory {
  FakeChatTransportFactory({this.engineSessionId = 'sess_engine_test'});

  final String engineSessionId;
  final FakeChatTransport transport = FakeChatTransport();
  late void Function(ConversationFrame frame) _onFrame;

  /// 每次 connect 的回调都留档：用于验证迟到的 close/帧不会污染新连接。
  final List<void Function(ConversationFrame frame)> frameHandlers =
      <void Function(ConversationFrame frame)>[];
  final List<void Function(Object? error)> closedHandlers = <void Function(Object? error)>[];
  int connects = 0;
  bool failConnect = false;

  @override
  Future<ChatTransport> connect({
    required ChatSession session,
    required void Function(ConversationFrame frame) onFrame,
    required void Function(Object? error) onClosed,
  }) async {
    connects += 1;
    if (failConnect) throw StateError('connect failed');
    _onFrame = onFrame;
    frameHandlers.add(onFrame);
    closedHandlers.add(onClosed);
    transport.engineSessionId = engineSessionId;
    return transport;
  }

  void emit(Map<String, Object?> payload) {
    // 与真实传输同一解析链：帧先喂给 TurnCursor，再交给 controller。
    transport.cursor.observe(payload);
    _onFrame(
      ConversationFrame(
        topic: 'conversation/$engineSessionId',
        subscriptionId: 'sub-test',
        fromSeq: 0,
        toSeq: 0,
        payload: payload,
      ),
    );
  }

  void emitSnapshot({
    List<Map<String, Object?>> rows = const <Map<String, Object?>>[],
    List<Map<String, Object?>> pendingInteractions = const <Map<String, Object?>>[],
    String phase = 'running',
    Map<String, Object?>? config,
    Object? modelTransition,
    bool withModelTransition = false,
    Object? usage,
    bool withUsage = false,
  }) {
    emit(<String, Object?>{
      'kind': 'snapshot',
      'snapshot': <String, Object?>{
        'revision': 3,
        'logEpoch': 'epoch-1',
        'rows': <String, Object?>{'window': rows},
        'control': <String, Object?>{'phase': phase},
        'config': ?config,
        if (withModelTransition) 'modelTransition': modelTransition,
        if (withUsage) 'usage': usage,
        'pendingInteractions': pendingInteractions,
      },
    });
  }

  void emitDeltas(List<Map<String, Object?>> deltas) {
    emit(<String, Object?>{'kind': 'deltas', 'deltas': deltas});
  }

  void closeConnection([Object? error]) => closedHandlers.last(error);
}

class FakeChatTransport implements ChatTransport {
  @override
  String engineSessionId = 'sess_engine_test';

  @override
  String? collaborationMode = 'guarded';
  final List<String> switchedModes = <String>[];
  bool failModeSwitch = false;

  @override
  Future<void> switchCollaborationMode(String mode) async {
    switchedModes.add(mode);
    if (failModeSwitch) throw ChatTransportException('mode denied');
    collaborationMode = mode;
  }

  int compacts = 0;
  bool failCompact = false;
  Completer<void>? compactGate;

  @override
  Future<void> compact() async {
    compacts += 1;
    if (compactGate != null) await compactGate!.future;
    if (failCompact) throw ChatTransportException('compact denied');
  }

  /// 与真实传输同源的游标：snapshot/deltas 解析后供 retry 使用。
  final TurnCursor cursor = TurnCursor();

  @override
  bool get canRetryTurn => cursor.ready;
  final List<String> sent = <String>[];
  final List<List<ChatAttachment>> sentAttachments = <List<ChatAttachment>>[];
  final List<String> resolved = <String>[];
  final List<String> uploaded = <String>[];

  /// 每次 retry 实际发出的 `rowId:entityId@revision`。
  final List<String> retried = <String>[];
  int stops = 0;
  int retryAttempts = 0;
  int resyncs = 0;
  bool failSend = false;
  bool failRetry = false;
  bool failClose = false;
  bool failUpload = false;
  bool staleOnce = false;
  ChatDiff? diffResult;
  Completer<void>? retryGate;
  ChatTransportErrorKind retryErrorKind = ChatTransportErrorKind.staleRevision;
  String retryFailure = '重试被拒绝：proto.staleRevision';
  Completer<void>? resolveGate;

  @override
  Future<void> sendText(
    String text, {
    List<ChatAttachment> attachments = const <ChatAttachment>[],
  }) async {
    if (failSend) throw ChatTransportException('send failed');
    sent.add(text);
    sentAttachments.add(List<ChatAttachment>.of(attachments));
  }

  @override
  Future<String> uploadAttachment(ChatAttachment attachment) async {
    if (failUpload) throw ChatTransportException('upload failed');
    uploaded.add(attachment.id);
    return 'ref-${attachment.id}';
  }

  @override
  Future<ChatDiff?> loadTurnDiff({required int rowId, required String entityId}) async =>
      diffResult;

  @override
  Future<void> stop() async {
    stops += 1;
  }

  @override
  Future<void> retry() async {
    final Completer<void>? gate = retryGate;
    if (gate != null) await gate.future;
    if (failRetry) throw ChatTransportException(retryFailure, kind: retryErrorKind);
    await sendRetryWithCursor(
      cursor: cursor,
      resync: () async {
        resyncs += 1;
        // 真实时序：subscribe 返回后 snapshot 帧才异步到达，不能同步注入。
        await Future<void>.delayed(Duration.zero);
        final int revision = (cursor.revision ?? 0) + 1;
        cursor.observe(<String, Object?>{
          'kind': 'snapshot',
          'snapshot': <String, Object?>{
            'revision': revision,
            'logEpoch': 'epoch-$revision',
            'rows': <String, Object?>{
              'window': <Map<String, Object?>>[
                <String, Object?>{
                  'rowId': cursor.rowId,
                  'entityId': cursor.entityId,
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
        retryAttempts += 1;
        retried.add('${cursor.rowId}:${cursor.entityId}@$revision');
        if (staleOnce && retryAttempts == 1) {
          return <String, Object?>{'status': 'rejected', 'reasonCode': 'proto.staleRevision'};
        }
        return <String, Object?>{'status': 'accepted'};
      },
    );
  }

  @override
  Future<void> resolveInteraction({required String interactionId, required String optionId}) async {
    resolved.add('$interactionId:$optionId');
    final Completer<void>? gate = resolveGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> close() async {
    if (failClose) throw StateError('close failed');
  }
}

Map<String, Object?> userRow(
  int rowId,
  String text, {
  String turnId = 'turn-1',
  String? entityId,
  String? requestedProviderId,
  String? requestedModelId,
}) {
  return <String, Object?>{
    'rowId': rowId,
    'turnId': turnId,
    'entityId': entityId ?? 'entity-$rowId',
    'kind': 'userInput',
    'text': text,
    if (requestedProviderId != null)
      'modelSelection': <String, Object?>{
        'providerId': requestedProviderId,
        'modelId': ?requestedModelId,
      },
    'createdAt': DateTime.now().millisecondsSinceEpoch,
  };
}

Map<String, Object?> assistantRow(
  int rowId,
  String text, {
  String state = 'streaming',
  String turnId = 'turn-1',
  bool? canRetry = true,
  String? model,
  String? providerId,
}) {
  return <String, Object?>{
    'rowId': rowId,
    'turnId': turnId,
    'entityId': 'entity-$rowId',
    'kind': 'assistantText',
    'text': text,
    'state': state,
    'model': ?model,
    'providerId': ?providerId,
    if (canRetry == true) 'actions': <String, Object?>{'canRetry': true},
    'createdAt': DateTime.now().millisecondsSinceEpoch,
  };
}

Map<String, Object?> turnHeaderRow(
  String state, {
  String turnId = 'turn-1',
  int activeMs = 3200,
  int outputTokens = 48,
}) {
  return <String, Object?>{
    'rowId': 99,
    'turnId': turnId,
    'entityId': 'turn-$turnId',
    'kind': 'turnHeader',
    'state': state,
    'activeMs': activeMs,
    'outputTokens': outputTokens,
    'createdAt': DateTime.now().millisecondsSinceEpoch,
  };
}

Map<String, Object?> toolRow(
  int rowId,
  String toolName, {
  String status = 'running',
  String turnId = 'turn-1',
}) {
  return <String, Object?>{
    'rowId': rowId,
    'turnId': turnId,
    'entityId': 'entity-$rowId',
    'kind': 'toolCall',
    'toolCallId': 'tool-$rowId',
    'toolName': toolName,
    'status': status,
    'inputText': 'src/main.ts',
    'createdAt': DateTime.now().millisecondsSinceEpoch,
  };
}

Map<String, Object?> permissionInteraction({
  String id = 'int-1',
  String toolName = 'bash',
  String summary = '需要运行测试命令',
  bool englishLabels = false,
}) {
  return <String, Object?>{
    'interactionId': id,
    'kind': 'permission',
    'anchorRowId': 2,
    'createdAt': DateTime.now().millisecondsSinceEpoch,
    'payload': <String, Object?>{
      'kind': 'permission',
      'toolCallId': 'tool-2',
      'toolName': toolName,
      'summary': summary,
      'detail': <String, Object?>{'command': 'flutter test'},
      'options': <Map<String, Object?>>[
        <String, Object?>{
          'optionId': 'deny-1',
          'label': englishLabels ? 'Deny' : '拒绝',
          'kind': 'deny',
        },
        <String, Object?>{
          'optionId': 'always-1',
          'label': englishLabels ? 'Allow for session' : '本会话允许',
          'kind': 'allowAlways',
        },
        <String, Object?>{
          'optionId': 'once-1',
          'label': englishLabels ? 'Allow once' : '允许一次',
          'kind': 'allowOnce',
        },
      ],
    },
  };
}
