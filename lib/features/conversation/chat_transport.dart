import 'dart:async';

import '../../core/config/app_config.dart';
import '../../engine/l2_rpc_client.dart';
import '../../engine/platform_engine_bridge.dart';
import '../session/chat_models.dart';

/// 对话页与引擎之间的最小传输接口；测试可注入假实现，不触碰真实 WS。
abstract interface class ChatTransport {
  String get engineSessionId;

  Future<void> sendText(String text);

  Future<void> stop();

  Future<void> retry({required int rowId, required String entityId});

  Future<void> resolveInteraction({required String interactionId, required String optionId});

  Future<void> close();
}

abstract interface class ChatTransportFactory {
  Future<ChatTransport> connect({
    required ChatSession session,
    required void Function(ConversationFrame frame) onFrame,
    required void Function(Object? error) onClosed,
  });
}

class ChatTransportException implements Exception {
  ChatTransportException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 真实 L2 WS 传输：沿用 E4 的 hello → initialize → prepareSession → createSession →
/// subscribe 链路；B1 不再保留第二套发送通道，E4 仅作为诊断页。
class L2ChatTransportFactory implements ChatTransportFactory {
  const L2ChatTransportFactory({this.connectionClient, this.onLog});

  final EngineConnectionClient? connectionClient;
  final void Function(String line)? onLog;

  @override
  Future<ChatTransport> connect({
    required ChatSession session,
    required void Function(ConversationFrame frame) onFrame,
    required void Function(Object? error) onClosed,
  }) async {
    final EngineConnection connection = await (connectionClient ?? const EngineConnectionClient())
        .fetch();
    final ConversationRevisionTracker tracker = ConversationRevisionTracker();
    final L2RpcClient client = L2RpcClient(
      host: connection.host,
      port: connection.port,
      token: connection.token,
      onLog: onLog,
      onFrame: (ConversationFrame frame) {
        tracker.observe(frame.payload);
        onFrame(frame);
      },
      onClosed: onClosed,
    );
    try {
      await client.connect();
      await client.helloConversation();
      await client.initializeConversation(appVersion: AppConfig.appVersion);
      final WorkspaceProject workspace = await client.prepareWorkspaceProject(
        connection.workspacePath,
      );
      await client.listenConversationFrames(
        workspacePath: workspace.workspacePath,
        workspaceIdentity: workspace.workspaceIdentity,
      );

      String sessionId = session.engineSessionId.trim().isEmpty
          ? client.newSessionId()
          : session.engineSessionId;
      Map<String, Object?> ack = await client.sendCommand(
        workspace: workspace,
        envelope: client.createSessionEnvelope(sessionId: sessionId, workspace: workspace),
      );
      if (!_acceptedCreate(ack)) {
        // 引擎重启后旧 id 可能不存在；先换新 id 再试一次，本地历史仍保留。
        final String fresh = client.newSessionId();
        final Map<String, Object?> retryAck = await client.sendCommand(
          workspace: workspace,
          envelope: client.createSessionEnvelope(sessionId: fresh, workspace: workspace),
        );
        if (!_acceptedCreate(retryAck)) {
          throw ChatTransportException('创建会话被引擎拒绝：${_ackReason(retryAck)}');
        }
        sessionId = fresh;
      }
      await client.subscribeConversation(workspace: workspace, sessionId: sessionId);
      return _L2ChatTransport(
        client: client,
        workspace: workspace,
        sessionId: sessionId,
        tracker: tracker,
        onLog: onLog,
        resync: () => client.subscribeConversation(
          workspace: workspace,
          sessionId: sessionId,
        ),
      );
    } on Object {
      await client.close();
      rethrow;
    }
  }

  static bool _acceptedCreate(Map<String, Object?> ack) {
    final Object? result = ack['result'];
    final String resultStatus = result is Map ? '${result['status'] ?? ''}' : '';
    final String status = '${ack['status'] ?? resultStatus}'.toLowerCase();
    if (status.contains('accept') || status.contains('duplicate') || status.contains('noop')) {
      return true;
    }
    final String reason = _ackReason(ack).toLowerCase();
    return reason.contains('exist') || reason.contains('duplicate');
  }

  static String _ackReason(Map<String, Object?> ack) {
    final Object? error = ack['error'];
    if (error is Map) {
      return '${error['message'] ?? error['code'] ?? error}';
    }
    return '${ack['reasonCode'] ?? ack['reason'] ?? ack['message'] ?? ack}';
  }
}

class _L2ChatTransport implements ChatTransport {
  _L2ChatTransport({
    required this.client,
    required this.workspace,
    required this.sessionId,
    required this.tracker,
    this.onLog,
    this.resync,
  });

  final L2RpcClient client;
  final WorkspaceProject workspace;
  String sessionId;
  final void Function(String line)? onLog;
  final ConversationRevisionTracker tracker;

  /// 重新订阅会话以刷新 snapshot 的 revision/logEpoch（CAS 过期时使用）。
  final Future<void> Function()? resync;

  @override
  String get engineSessionId => sessionId;

  @override
  Future<void> sendText(String text) async {
    await client.sendCommand(
      workspace: workspace,
      envelope: client.sendTextEnvelope(sessionId: sessionId, text: text),
    );
  }

  @override
  Future<void> stop() async {
    await client.sendCommand(
      workspace: workspace,
      envelope: client.stopEnvelope(sessionId: sessionId),
    );
  }

  @override
  Future<void> retry({required int rowId, required String entityId}) async {
    await sendRetryWithCasRefresh(
      tracker: tracker,
      resync: resync,
      send: (int revision, String epoch) => client.sendCommand(
        workspace: workspace,
        envelope: buildRetryEnvelope(
          commandId: 'cmd_${DateTime.now().microsecondsSinceEpoch}',
          clientId: client.clientId,
          sessionId: sessionId,
          rowId: rowId,
          entityId: entityId,
          baseRevision: revision,
          baseLogEpoch: epoch,
        ),
      ),
    );
  }

  @override
  Future<void> resolveInteraction({required String interactionId, required String optionId}) async {
    final Map<String, Object?> envelope = <String, Object?>{
      'commandId': 'cmd_${DateTime.now().microsecondsSinceEpoch}',
      'clientId': client.clientId,
      'sessionId': sessionId,
      'type': 'resolveInteraction',
      'payload': <String, Object?>{
        'interactionId': interactionId,
        'answer': <String, Object?>{'optionId': optionId},
      },
      'issuedAt': DateTime.now().millisecondsSinceEpoch,
    };
    final Map<String, Object?> ack = await client.sendCommand(
      workspace: workspace,
      envelope: envelope,
    );
    final String status = '${ack['status'] ?? ''}'.toLowerCase();
    if (status.isNotEmpty && !status.contains('accept') && !status.contains('duplicate')) {
      throw ChatTransportException('确认被拒绝：${ack['reasonCode'] ?? ack['reason'] ?? status}');
    }
  }

  @override
  Future<void> close() => client.close();
}

/// 从 snapshot 帧维护 revision/logEpoch，供 retryTurn 的 CAS 信封使用。
///
/// 官方 schema：`baseRevision` 是 number，`baseLogEpoch` 是 **string**（log 代际），
/// 两者必须同时携带，不能把 logEpoch 当数字读、也不能省略。
class ConversationRevisionTracker {
  int? revision;
  String? logEpoch;

  bool get ready => revision != null && logEpoch != null;

  void observe(Map<String, Object?> payload) {
    final String kind = '${payload['kind'] ?? ''}';
    if (kind != 'snapshot') return;
    final Object? snapshot = payload['snapshot'];
    if (snapshot is! Map) return;
    final Object? nextRevision = snapshot['revision'];
    if (nextRevision is num) revision = nextRevision.toInt();
    final Object? nextLogEpoch = snapshot['logEpoch'];
    if (nextLogEpoch is String && nextLogEpoch.trim().isNotEmpty) {
      logEpoch = nextLogEpoch.trim();
    } else if (nextLogEpoch is num) {
      // 旧快照可能给数字；官方现网是字符串，统一转成字符串发送。
      logEpoch = '$nextLogEpoch';
    }
  }
}

/// `retryTurn` 的 CAS 信封（抽出便于单测，避免再次漏 baseLogEpoch）。
Map<String, Object?> buildRetryEnvelope({
  required String commandId,
  required String clientId,
  required String sessionId,
  required int rowId,
  required String entityId,
  required int baseRevision,
  required String baseLogEpoch,
}) => <String, Object?>{
  'commandId': commandId,
  'clientId': clientId,
  'sessionId': sessionId,
  'type': 'retryTurn',
  'payload': <String, Object?>{
    'target': <String, Object?>{'rowId': rowId, 'entityId': entityId},
  },
  'baseRevision': baseRevision,
  'baseLogEpoch': baseLogEpoch,
  'issuedAt': DateTime.now().millisecondsSinceEpoch,
};

/// 发送 CAS 重试；遇到 `proto.staleRevision` 时先刷新 snapshot 再自动重试一次。
Future<void> sendRetryWithCasRefresh({
  required ConversationRevisionTracker tracker,
  required Future<Map<String, Object?>> Function(int revision, String logEpoch) send,
  Future<void> Function()? resync,
}) async {
  for (int attempt = 0; attempt < 2; attempt++) {
    final int? revision = tracker.revision;
    final String? epoch = tracker.logEpoch;
    // 官方 schema：retryTurn 属 ROW_TARGETING_COMMANDS，CAS 信封必须同时带
    // baseRevision（number）与 baseLogEpoch（string），缺一即 proto.invalidPayload。
    if (revision == null || epoch == null) {
      throw ChatTransportException('会话快照尚未同步，稍后再试');
    }
    final Map<String, Object?> ack = await send(revision, epoch);
    final String status = '${ack['status'] ?? ''}'.toLowerCase();
    final bool accepted =
        status.isEmpty || status.contains('accept') || status.contains('duplicate');
    if (accepted) return;

    final String reason = ackReason(ack);
    final bool stale = reason.toLowerCase().contains('stalerevision');
    if (stale && attempt == 0 && resync != null) {
      await resync();
      // 只有拿到新的 revision/logEpoch 才允许重试一次；否则保持失败，避免死循环。
      if (tracker.ready && (tracker.revision != revision || tracker.logEpoch != epoch)) {
        continue;
      }
    }
    throw ChatTransportException('重试被拒绝：$reason');
  }
}

/// 从 ack 中提取 reasonCode/错误信息（供重试与错误提示复用）。
String ackReason(Map<String, Object?> ack) {
  final Object? error = ack['error'];
  if (error is Map) {
    return '${error['message'] ?? error['code'] ?? error}';
  }
  return '${ack['reasonCode'] ?? ack['reason'] ?? ack['message'] ?? ack['status']}';
}
