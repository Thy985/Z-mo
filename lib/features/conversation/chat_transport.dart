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

  /// 用 transport 持有的 [TurnCursor] 继续上一回合（CAS 依据不再由页面拼）。
  Future<void> retry();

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

/// 传输层错误类型：controller 只认类型，不再匹配错误字符串。
enum ChatTransportErrorKind {
  /// 快照还没同步（缺 revision/logEpoch 或 retry 目标）。
  cursorUnavailable,

  /// CAS 过期：刷新 snapshot 后重试一次仍失败。
  staleRevision,

  /// 引擎明确拒绝（非 CAS 过期）。
  rejected,

  /// 创建会话被拒绝。
  createRejected,
}

class ChatTransportException implements Exception {
  ChatTransportException(this.message, {this.kind = ChatTransportErrorKind.rejected});

  final String message;
  final ChatTransportErrorKind kind;

  bool get isStale => kind == ChatTransportErrorKind.staleRevision;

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
    final TurnCursor cursor = TurnCursor();
    final L2RpcClient client = L2RpcClient(
      host: connection.host,
      port: connection.port,
      token: connection.token,
      onLog: onLog,
      onFrame: (ConversationFrame frame) {
        cursor.observe(frame.payload);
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
          throw ChatTransportException(
            '创建会话被引擎拒绝：${_ackReason(retryAck)}',
            kind: ChatTransportErrorKind.createRejected,
          );
        }
        sessionId = fresh;
      }
      await client.subscribeConversation(workspace: workspace, sessionId: sessionId);
      return _L2ChatTransport(
        client: client,
        workspace: workspace,
        sessionId: sessionId,
        cursor: cursor,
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
    required this.cursor,
    this.onLog,
    this.resync,
  });

  final L2RpcClient client;
  final WorkspaceProject workspace;
  String sessionId;
  final void Function(String line)? onLog;

  /// transport 自己持有回合游标：rowId/entityId/revision/logEpoch 只在这里维护。
  final TurnCursor cursor;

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
  Future<void> retry() async {
    final int? rowId = cursor.rowId;
    final String? entityId = cursor.entityId;
    if (rowId == null || entityId == null) {
      throw ChatTransportException(
        '没有可继续的回合',
        kind: ChatTransportErrorKind.cursorUnavailable,
      );
    }
    await sendRetryWithCursor(
      cursor: cursor,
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

/// 回合游标：从 snapshot / deltas 维护 retry 目标与 CAS 依据（revision + logEpoch）。
///
/// 官方 schema：`baseRevision` 是 number，`baseLogEpoch` 是 **string**（log 代际），
/// 两者必须同时携带，不能把 logEpoch 当数字读、也不能省略。
class TurnCursor {
  int? rowId;
  String? entityId;
  int? revision;
  String? logEpoch;

  bool get hasTarget => rowId != null && entityId != null;

  bool get ready => hasTarget && revision != null && logEpoch != null;

  /// 统一入口：snapshot 与 deltas 都在这里解析，transport 之外不再拼 CAS 字段。
  void observe(Map<String, Object?> payload) {
    final String kind = '${payload['kind'] ?? ''}';
    if (kind == 'snapshot') {
      final Object? snapshot = payload['snapshot'];
      if (snapshot is! Map) return;
      _observeRevision(snapshot);
      final Object? rows = snapshot['rows'];
      final Object? window = rows is Map ? rows['window'] : null;
      if (window is List) {
        for (final Object? item in window) {
          if (item is Map) _observeRow(Map<String, Object?>.from(item));
        }
      }
      return;
    }
    if (kind == 'deltas') {
      final Object? deltas = payload['deltas'];
      if (deltas is! List) return;
      for (final Object? item in deltas) {
        if (item is! Map) continue;
        final Map<String, Object?> delta = Map<String, Object?>.from(item);
        final String op = '${delta['op'] ?? ''}';
        if (op == 'row.appended' || op == 'row.upserted') {
          final Object? row = delta['row'];
          if (row is Map) _observeRow(Map<String, Object?>.from(row));
        } else if (op == 'row.removed') {
          final int? from = delta['fromRowId'] is num
              ? (delta['fromRowId']! as num).toInt()
              : null;
          if (from != null && rowId != null && rowId! >= from) {
            rowId = null;
            entityId = null;
          }
        }
      }
    }
  }

  void _observeRevision(Map<Object?, Object?> snapshot) {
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

  void _observeRow(Map<String, Object?> row) {
    final int? nextRowId = row['rowId'] is num ? (row['rowId']! as num).toInt() : null;
    final Object? rawEntity = row['entityId'];
    if (nextRowId == null || rawEntity is! String || rawEntity.trim().isEmpty) return;
    final Object? actions = row['actions'];
    final bool canRetry = actions is Map && actions['canRetry'] == true;
    final String kind = '${row['kind'] ?? ''}';
    if (canRetry || kind == 'assistantText') {
      rowId = nextRowId;
      entityId = rawEntity.trim();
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
///
/// 刷新后仍过期（或无法拿到新 revision/logEpoch）抛类型化
/// [ChatTransportErrorKind.staleRevision]，由 controller 决定退回重发。
Future<void> sendRetryWithCursor({
  required TurnCursor cursor,
  required Future<Map<String, Object?>> Function(int revision, String logEpoch) send,
  Future<void> Function()? resync,
}) async {
  if (!cursor.ready) {
    throw ChatTransportException(
      '会话快照尚未同步，稍后再试',
      kind: ChatTransportErrorKind.cursorUnavailable,
    );
  }
  for (int attempt = 0; attempt < 2; attempt++) {
    final int? revision = cursor.revision;
    final String? epoch = cursor.logEpoch;
    if (revision == null || epoch == null) {
      throw ChatTransportException(
        '会话快照尚未同步，稍后再试',
        kind: ChatTransportErrorKind.cursorUnavailable,
      );
    }
    final Map<String, Object?> ack = await send(revision, epoch);
    final String status = '${ack['status'] ?? ''}'.toLowerCase();
    final bool accepted =
        status.isEmpty || status.contains('accept') || status.contains('duplicate');
    if (accepted) return;

    final String reason = ackReason(ack);
    final bool stale = _isStaleRevision(ack, reason);
    if (stale && attempt == 0 && resync != null) {
      await resync();
      // 只有拿到新的 revision/logEpoch 才允许重试一次；否则保持失败，避免死循环。
      if (cursor.ready && (cursor.revision != revision || cursor.logEpoch != epoch)) {
        continue;
      }
    }
    throw ChatTransportException(
      '重试被拒绝：$reason',
      kind: stale ? ChatTransportErrorKind.staleRevision : ChatTransportErrorKind.rejected,
    );
  }
}

/// 只在协议层解析 reasonCode；UI/controller 不再匹配字符串。
bool _isStaleRevision(Map<String, Object?> ack, String reason) {
  final String code = '${ack['reasonCode'] ?? ''}'.toLowerCase();
  if (code == 'proto.stalerevision' || code.endsWith('stalerevision')) return true;
  final Object? error = ack['error'];
  if (error is Map) {
    final String errorCode = '${error['code'] ?? ''}'.toLowerCase();
    if (errorCode == 'proto.stalerevision' || errorCode.endsWith('stalerevision')) return true;
  }
  return reason.toLowerCase().contains('stalerevision');
}

/// 从 ack 中提取 reasonCode/错误信息（供重试与错误提示复用）。
String ackReason(Map<String, Object?> ack) {
  final Object? error = ack['error'];
  if (error is Map) {
    return '${error['message'] ?? error['code'] ?? error}';
  }
  return '${ack['reasonCode'] ?? ack['reason'] ?? ack['message'] ?? ack['status']}';
}
