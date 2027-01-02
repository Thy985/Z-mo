import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../core/config/app_config.dart';
import '../../engine/l2_rpc_client.dart';
import '../../engine/platform_engine_bridge.dart';
import '../attachment/attachment_models.dart';
import '../session/chat_diff.dart';
import '../session/chat_models.dart';

/// 对话页与引擎之间的最小传输接口；测试可注入假实现，不触碰真实 WS。
abstract interface class ChatTransport {
  String get engineSessionId;

  Future<void> sendText(String text, {List<ChatAttachment> attachments = const <ChatAttachment>[]});

  Future<void> stop();

  /// 用 transport 持有的 [TurnCursor] 继续上一回合（CAS 依据不再由页面拼）。
  Future<void> retry();

  /// 官方口径的可重试目标（最新 assistant 行 + revision/logEpoch 齐备）。
  bool get canRetryTurn;

  Future<void> resolveInteraction({required String interactionId, required String optionId});

  /// 引擎会话当前权限/协作模式（guarded / build / plan / yolo）；未知为 null。
  String? get collaborationMode;

  /// 切换权限/协作模式（引擎命令 `switchCollaborationMode`）。
  Future<void> switchCollaborationMode(String mode);

  /// 压缩上下文（引擎命令 `compact`）：idle 立即执行，busy/held 由引擎 FIFO；
  /// 不碰 TurnCursor/SnapshotGate/retryTurn/附件/会话创建。
  Future<void> compact();

  /// 按官方 v4 附件事务分片上传，返回引擎 `ref`；失败抛 [ChatTransportException]。
  Future<String> uploadAttachment(ChatAttachment attachment);

  /// 读取某个 turn header 的改动明细；无改动返回 null。
  Future<ChatDiff?> loadTurnDiff({required int rowId, required String entityId});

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
    final SnapshotGate snapshotGate = SnapshotGate();
    final L2RpcClient client = L2RpcClient(
      host: connection.host,
      port: connection.port,
      token: connection.token,
      onLog: onLog,
      onFrame: (ConversationFrame frame) {
        cursor.observe(frame.payload);
        snapshotGate.onFrame(frame.payload);
        onFrame(frame);
      },
      onClosed: onClosed,
    );
    try {
      await client.connect();
      await client.helloConversation();
      await client.initializeConversation(appVersion: AppConfig.appVersion);
      final WorkspaceProject workspace;
      try {
        workspace = await client.prepareWorkspaceProject(connection.workspacePath);
      } on Object catch (failure) {
        throw ChatTransportException('工作区准备失败：$failure');
      }
      await client.listenConversationFrames(
        workspacePath: workspace.workspacePath,
        workspaceIdentity: workspace.workspaceIdentity,
      );

      final ({String sessionId, Map<String, Object?> ack}) created = await _createSession(
        client,
        workspace,
        session,
      );
      final String sessionId = created.sessionId;
      final Map<String, Object?> subscribeAck = await client.subscribeConversation(
        workspace: workspace,
        sessionId: sessionId,
      );
      final String? initialMode = _modeFromAck(subscribeAck) ?? _modeFromAck(created.ack);
      return _L2ChatTransport(
        client: client,
        workspace: workspace,
        sessionId: sessionId,
        cursor: cursor,
        collaborationMode: initialMode,
        onLog: onLog,
        resync: () async {
          // 先装好快照等待器再订阅，避免 snapshot 比 await 先到而漏掉。
          final Future<void> nextSnapshot = snapshotGate.next();
          final Map<String, Object?> ack = await client.subscribeConversation(
            workspace: workspace,
            sessionId: sessionId,
          );
          // ACK 只给 logEpoch（string），revision 必须等 snapshot；拿到就更新代际。
          final Object? ackEpoch = ack['logEpoch'];
          if (ackEpoch is String && ackEpoch.trim().isNotEmpty) {
            cursor.logEpoch = ackEpoch.trim();
          } else if (ackEpoch is num) {
            cursor.logEpoch = '$ackEpoch';
          }
          // 不能立即检查 cursor：等订阅后的下一帧 snapshot 带来新 revision。
          await nextSnapshot;
        },
      );
    } on Object {
      await client.close();
      rethrow;
    }
  }

  /// 创建引擎会话：旧 engineSessionId 失效（换工作区/引擎重启后 UNIQUE constraint、
  /// 旧 id 不存在等）时换新 id 重试一次；本地历史由 controller 保留。其它真实错误不吞。
  Future<({String sessionId, Map<String, Object?> ack})> _createSession(
    L2RpcClient client,
    WorkspaceProject workspace,
    ChatSession session,
  ) async {
    final String oldSessionId = session.engineSessionId.trim();
    final bool hadOldSession = oldSessionId.isNotEmpty;
    String sessionId = hadOldSession ? oldSessionId : client.newSessionId();
    Map<String, Object?> ack;
    try {
      ack = await client.sendCommand(
        workspace: workspace,
        envelope: client.createSessionEnvelope(sessionId: sessionId, workspace: workspace),
      );
    } on L2RpcException catch (failure) {
      if (!hadOldSession || !_isStaleSessionFailure(failure)) rethrow;
      final String fresh = client.newSessionId();
      ack = await _sendCreateSession(client, workspace, fresh);
      if (!_acceptedCreate(ack)) {
        throw ChatTransportException(
          '创建会话失败：${_ackReason(ack)}',
          kind: ChatTransportErrorKind.createRejected,
        );
      }
      return (sessionId: fresh, ack: ack);
    }
    if (_acceptedCreate(ack)) return (sessionId: sessionId, ack: ack);
    // 引擎拒绝旧 id 的 ack（非异常路径）：同样换新 id 再试一次，本地历史仍保留。
    final String fresh = client.newSessionId();
    final Map<String, Object?> retryAck = await _sendCreateSession(client, workspace, fresh);
    if (!_acceptedCreate(retryAck)) {
      throw ChatTransportException(
        '创建会话被引擎拒绝：${_ackReason(retryAck)}',
        kind: ChatTransportErrorKind.createRejected,
      );
    }
    return (sessionId: fresh, ack: retryAck);
  }

  Future<Map<String, Object?>> _sendCreateSession(
    L2RpcClient client,
    WorkspaceProject workspace,
    String sessionId,
  ) async {
    try {
      return await client.sendCommand(
        workspace: workspace,
        envelope: client.createSessionEnvelope(sessionId: sessionId, workspace: workspace),
      );
    } on L2RpcException catch (failure) {
      throw ChatTransportException('创建会话失败：$failure', kind: ChatTransportErrorKind.createRejected);
    }
  }

  /// 仅识别「旧引擎会话 id 已失效」类 RPC 错误，避免吞掉网络/数据库其它真实故障。
  static bool _isStaleSessionFailure(L2RpcException failure) {
    if (failure.type != 'rpc') return false;
    final String text = '${failure.message} ${failure.code ?? ''} ${failure.name ?? ''}'
        .toLowerCase();
    const List<String> markers = <String>[
      'unique constraint',
      'tasks.host_id',
      'tasks.task_id',
      'duplicate key',
      'already exists',
      'session not found',
      'session_not_found',
      'no such session',
      'unknown session',
      'session does not exist',
      'session closed',
      'session_closed',
      'invalid session',
      'session_invalid',
      'session rejected',
      'session_rejected',
    ];
    if (markers.any(text.contains)) return true;
    return text.contains('session') &&
        (text.contains('not found') ||
            text.contains('不存在') ||
            text.contains('reject') ||
            text.contains('invalid') ||
            text.contains('closed') ||
            text.contains('duplicate') ||
            text.contains('exist'));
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

  /// 从 createSession / subscribe ACK 里读取会话 mode（兼容 result/permission 嵌套）。
  static String? _modeFromAck(Map<String, Object?> ack) {
    const Set<String> valid = <String>{'guarded', 'build', 'plan', 'yolo'};
    String? pick(Object? raw) {
      if (raw is String && valid.contains(raw)) return raw;
      if (raw is Map) {
        for (final String key in const <String>['mode', 'collaborationMode', 'permissionMode']) {
          final Object? v = raw[key];
          if (v is String && valid.contains(v)) return v;
        }
        for (final String key in const <String>[
          'permission',
          'collaboration',
          'session',
          'result',
        ]) {
          final String? nested = pick(raw[key]);
          if (nested != null) return nested;
        }
      }
      return null;
    }

    return pick(ack);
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
    this.collaborationMode,
    this.onLog,
    this.resync,
  });

  final L2RpcClient client;
  final WorkspaceProject workspace;
  String sessionId;
  @override
  String? collaborationMode;
  final void Function(String line)? onLog;

  /// transport 自己持有回合游标：rowId/entityId/revision/logEpoch 只在这里维护。
  final TurnCursor cursor;

  /// 重新订阅会话以刷新 snapshot 的 revision/logEpoch（CAS 过期时使用）。
  final Future<void> Function()? resync;

  @override
  String get engineSessionId => sessionId;

  @override
  bool get canRetryTurn => cursor.ready;

  @override
  Future<void> sendText(
    String text, {
    List<ChatAttachment> attachments = const <ChatAttachment>[],
  }) async {
    final Map<String, Object?> ack = await client.sendCommand(
      workspace: workspace,
      envelope: client.sendTextEnvelope(
        sessionId: sessionId,
        text: text,
        attachments: _attachmentRefs(attachments),
      ),
    );
    final String status = '${ack['status'] ?? ''}'.toLowerCase();
    final bool accepted =
        status.isEmpty || status.contains('accept') || status.contains('duplicate');
    if (!accepted) {
      // 被拒（如会话不存在/会话已关闭）不得当成已发出，否则重连永远不会重发。
      throw ChatTransportException(
        '发送被引擎拒绝：${ackReason(ack)}',
        kind: ChatTransportErrorKind.rejected,
      );
    }
  }

  static List<Map<String, Object?>> _attachmentRefs(List<ChatAttachment> attachments) {
    return attachments
        .where((ChatAttachment item) => item.uploaded)
        .map(
          (ChatAttachment item) => <String, Object?>{
            'ref': item.remoteRef,
            'fileName': item.name,
            'mime': item.mime,
            'bytes': item.sizeBytes,
          },
        )
        .toList(growable: false);
  }

  @override
  Future<void> switchCollaborationMode(String mode) async {
    await sendSwitchCollaborationModeWithCursor(
      cursor: cursor,
      resync: resync,
      send: (int revision, String? epoch) => client.sendCommand(
        workspace: workspace,
        envelope: client.switchCollaborationModeEnvelope(
          sessionId: sessionId,
          mode: mode,
          baseRevision: revision,
          baseLogEpoch: epoch,
        ),
      ),
    );
    collaborationMode = mode;
  }

  @override
  Future<void> compact() async {
    final Map<String, Object?> ack = await client.compact(
      workspace: workspace,
      sessionId: sessionId,
    );
    final String status = '${ack['status'] ?? ''}'.toLowerCase();
    final bool accepted =
        status.isEmpty || status.contains('accept') || status.contains('duplicate');
    if (!accepted) {
      throw ChatTransportException(
        '压缩上下文被引擎拒绝：${ackReason(ack)}',
        kind: ChatTransportErrorKind.rejected,
      );
    }
  }

  @override
  Future<String> uploadAttachment(ChatAttachment attachment) async {
    final File file = File(attachment.localPath);
    final List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } on Object catch (error) {
      throw ChatTransportException('读取附件失败：$error');
    }
    if (bytes.length > kMaxAttachmentBytes) {
      throw ChatTransportException('${attachment.name} 超过 20MB');
    }
    final String uploadId = 'upload-${DateTime.now().microsecondsSinceEpoch}-${_randomSuffix()}';
    final String checksum = 'sha256:${sha256.convert(bytes)}';
    const int chunkBytes = 384 * 1024;
    final int totalChunks = (bytes.length + chunkBytes - 1) ~/ chunkBytes;
    bool began = false;
    bool committed = false;
    try {
      final Map<String, Object?> begin = await client.attachmentBegin(
        workspace: workspace,
        sessionId: sessionId,
        uploadId: uploadId,
        fileName: attachment.name,
        mime: attachment.mime,
        totalBytes: bytes.length,
        totalChunks: totalChunks,
        checksum: checksum,
      );
      began = true;
      final String state = '${begin['state'] ?? ''}';
      final int next = begin['nextChunkIndex'] is num
          ? (begin['nextChunkIndex']! as num).toInt()
          : 0;
      if (state == 'committed') {
        final String? ref = '${begin['ref'] ?? ''}'.trim().isEmpty
            ? null
            : '${begin['ref']}'.trim();
        if (ref == null) throw ChatTransportException('附件上传未返回引用');
        committed = true;
        return ref;
      }
      if (next > totalChunks) throw ChatTransportException('附件上传进度异常');
      for (int index = next; index < totalChunks; index++) {
        final int start = index * chunkBytes;
        final int end = min(start + chunkBytes, bytes.length);
        final Map<String, Object?> chunk = await client.attachmentChunk(
          workspace: workspace,
          sessionId: sessionId,
          uploadId: uploadId,
          chunkIndex: index,
          dataBase64: base64Encode(bytes.sublist(start, end)),
        );
        final int nextIndex = chunk['nextChunkIndex'] is num
            ? (chunk['nextChunkIndex']! as num).toInt()
            : -1;
        if (nextIndex != index + 1) {
          throw ChatTransportException('附件分片进度异常（$nextIndex）');
        }
      }
      final Map<String, Object?> commitResult = await client.attachmentCommit(
        workspace: workspace,
        sessionId: sessionId,
        uploadId: uploadId,
      );
      final String ref = '${commitResult['ref'] ?? ''}'.trim();
      if (ref.isEmpty) throw ChatTransportException('附件提交未返回引用');
      committed = true;
      return ref;
    } on L2RpcException catch (error) {
      throw ChatTransportException('附件上传失败：${error.message}');
    } finally {
      if (began && !committed) {
        // 失败时尽力回收未完成的 staging。
        unawaited(
          client
              .attachmentAbort(workspace: workspace, sessionId: sessionId, uploadId: uploadId)
              .catchError((Object _) {}),
        );
      }
    }
  }

  @override
  Future<ChatDiff?> loadTurnDiff({required int rowId, required String entityId}) async {
    for (int attempt = 0; attempt < 2; attempt++) {
      final int? revision = cursor.revision;
      final String? epoch = cursor.logEpoch;
      if (revision == null || epoch == null) {
        throw ChatTransportException(
          '会话快照尚未同步，无法读取改动',
          kind: ChatTransportErrorKind.cursorUnavailable,
        );
      }
      try {
        final Map<String, Object?> result = await client.conversationFileChanges(
          workspace: workspace,
          sessionId: sessionId,
          rowId: rowId,
          entityId: entityId,
          baseRevision: revision,
          baseLogEpoch: epoch,
        );
        return parseTurnFileChanges(result);
      } on L2RpcException catch (error) {
        final String text = '${error.code ?? ''} ${error.message}'.toLowerCase();
        final bool stale = text.contains('stalerevision') || text.contains('stalelogepoch');
        if (stale && attempt == 0 && resync != null) {
          await resync!();
          continue;
        }
        throw ChatTransportException(
          '读取改动失败：${error.message}',
          kind: ChatTransportErrorKind.rejected,
        );
      }
    }
    return null;
  }

  static String _randomSuffix() {
    final Random random = Random();
    return List<String>.generate(8, (int _) => random.nextInt(16).toRadixString(16)).join();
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
      throw ChatTransportException('没有可继续的回合', kind: ChatTransportErrorKind.cursorUnavailable);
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

/// 等订阅后的下一帧 snapshot：`subscribeConversation` 的 ACK 只有 logEpoch，
/// revision 必须从 snapshot 读，不能 resync 返回就立即判断游标。
class SnapshotGate {
  Completer<void>? _pending;

  Future<void> next({Duration timeout = const Duration(seconds: 8)}) {
    final Completer<void> completer = Completer<void>();
    _pending = completer;
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        if (identical(_pending, completer)) _pending = null;
        throw TimeoutException('刷新会话快照超时');
      },
    );
  }

  void onFrame(Map<String, Object?> payload) {
    if ('${payload['kind'] ?? ''}' != 'snapshot') return;
    final Completer<void>? completer = _pending;
    _pending = null;
    if (completer != null && !completer.isCompleted) completer.complete();
  }
}

/// 回合游标：从 snapshot / deltas 维护 retry 目标与 CAS 依据（revision + logEpoch）。
///
/// 官方 schema：`baseRevision` 是 number，`baseLogEpoch` 是 **string**（log 代际），
/// 两者必须同时携带，不能把 logEpoch 当数字读、也不能省略。
///
/// 目标选取（对齐官方 v4 `retryTurn`）：
/// - 官方 `retryTurn` 的 target 是当前投影里**最后一条** assistantText 行（rowId + entityId），
///   由 `row.actions.canRetry` 决定是否可点。
/// - 现网中断行常不带 `actions`（`state=interrupted`），此时按行状态判定；
///   若存在 actions 但没有 `canRetry:true`，则尊重引擎结论，不自行放行。
/// - 快照先锁定最后一条 assistantText 行再判资格，绝不回退到更早的行。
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
      // 快照是权威窗口：先清掉旧 retry 目标，避免指向已不在窗口里的行。
      rowId = null;
      entityId = null;
      _observeRevision(snapshot);
      final Object? rows = snapshot['rows'];
      final Object? window = rows is Map ? rows['window'] : null;
      if (window is List) {
        // 只取窗口里最后一条 assistantText：即使它不可重试也不回退到更早的行。
        Map<String, Object?>? last;
        for (final Object? item in window) {
          if (item is! Map) continue;
          final Map<String, Object?> row = Map<String, Object?>.from(item);
          if ('${row['kind'] ?? ''}' != 'assistantText') continue;
          last = row;
        }
        if (last != null && _retryable(last)) _setTarget(last);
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
        // 引擎在 delta 上单调推进 revision：state.updated 的 patch.revision 是现网形态，
        // 其余帧可能直接给 rev/stateRevision/revision；都先消费，首次 retry 不吃 stale。
        final Object? patch = delta['patch'];
        final Object? rev =
            delta['rev'] ??
            delta['stateRevision'] ??
            delta['revision'] ??
            (patch is Map ? patch['revision'] ?? patch['stateRevision'] ?? patch['rev'] : null);
        if (rev is num && (revision == null || rev.toInt() > revision!)) {
          revision = rev.toInt();
        }
        if (op == 'row.appended' || op == 'row.upserted') {
          final Object? row = delta['row'];
          if (row is Map) _observeRow(Map<String, Object?>.from(row));
        } else if (op == 'row.removed') {
          final int? from = delta['fromRowId'] is num ? (delta['fromRowId']! as num).toInt() : null;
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

  bool _retryable(Map<String, Object?> row) {
    final Object? actions = row['actions'];
    if (actions is Map) {
      // 引擎给了 actions 就尊重它：没有 canRetry:true 一律不可重试。
      return actions['canRetry'] == true;
    }
    if (actions != null) return false;
    final String state = '${row['state'] ?? ''}';
    // 现网中断/失败行没有 actions 字段：按行状态判定可继续。
    return state == 'interrupted' || state == 'failed';
  }

  void _setTarget(Map<String, Object?> row) {
    final int? nextRowId = row['rowId'] is num ? (row['rowId']! as num).toInt() : null;
    final Object? rawEntity = row['entityId'];
    if (nextRowId == null || rawEntity is! String || rawEntity.trim().isEmpty) return;
    rowId = nextRowId;
    entityId = rawEntity.trim();
  }

  void _observeRow(Map<String, Object?> row) {
    if ('${row['kind'] ?? ''}' != 'assistantText') return;
    final int? nextRowId = row['rowId'] is num ? (row['rowId']! as num).toInt() : null;
    if (nextRowId == null) return;
    if (!_retryable(row)) {
      // 更新的 assistant 行不可重试：旧目标失效，避免误重试上一段。
      if (rowId != null && nextRowId >= rowId!) {
        rowId = null;
        entityId = null;
      }
      return;
    }
    // 只接受最后一条（同行 upsert 允许替换，更早的行不覆盖新目标）。
    if (rowId == null || nextRowId >= rowId!) _setTarget(row);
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
    throw ChatTransportException('会话快照尚未同步，稍后再试', kind: ChatTransportErrorKind.cursorUnavailable);
  }
  for (int attempt = 0; attempt < 2; attempt++) {
    final int? revision = cursor.revision;
    final String? epoch = cursor.logEpoch;
    if (revision == null || epoch == null) {
      throw ChatTransportException('会话快照尚未同步，稍后再试', kind: ChatTransportErrorKind.cursorUnavailable);
    }
    final Map<String, Object?> ack = await send(revision, epoch);
    final String status = '${ack['status'] ?? ''}'.toLowerCase();
    final bool accepted =
        status.isEmpty || status.contains('accept') || status.contains('duplicate');
    if (accepted) return;

    final String reason = ackReason(ack);
    final bool stale = _isStaleRevision(ack, reason);
    if (stale && attempt == 0 && resync != null) {
      try {
        // resync 自己等下一帧 snapshot 带来新 revision，返回时游标已是最新。
        await resync();
      } on Object catch (failure) {
        throw ChatTransportException(
          '刷新会话快照失败：$failure',
          kind: ChatTransportErrorKind.staleRevision,
        );
      }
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

/// 发送 `switchCollaborationMode`（v4 要求 baseRevision 的 CAS 命令）。
///
/// - 游标未就绪（缺 revision）时先 resync；resync 不可用或仍缺则明确报
///   `cursorUnavailable`，绝不发送缺少 baseRevision 的非法信封。
/// - 返回 `proto.staleRevision` / `proto.staleLogEpoch` 时刷新 snapshot 后重试一次；
///   刷新后仍 stale 抛类型化 `staleRevision`，不静默保留旧模式。
/// - 其它拒绝抛 `rejected`。
Future<void> sendSwitchCollaborationModeWithCursor({
  required TurnCursor cursor,
  required Future<Map<String, Object?>> Function(int revision, String? logEpoch) send,
  Future<void> Function()? resync,
}) async {
  if (cursor.revision == null && resync != null) {
    try {
      await resync();
    } on Object catch (failure) {
      throw ChatTransportException('刷新会话快照失败：$failure', kind: ChatTransportErrorKind.staleRevision);
    }
  }
  for (int attempt = 0; attempt < 2; attempt++) {
    final int? revision = cursor.revision;
    if (revision == null) {
      throw ChatTransportException('会话尚未同步，稍后再试', kind: ChatTransportErrorKind.cursorUnavailable);
    }
    final String? epoch = cursor.logEpoch;
    final Map<String, Object?> ack = await send(revision, epoch);
    final String status = '${ack['status'] ?? ''}'.toLowerCase();
    final bool accepted =
        status.isEmpty || status.contains('accept') || status.contains('duplicate');
    if (accepted) return;

    final String reason = ackReason(ack);
    final bool stale = _isStaleRevision(ack, reason) || _isStaleLogEpoch(ack, reason);
    if (stale && attempt == 0 && resync != null) {
      try {
        await resync();
      } on Object catch (failure) {
        throw ChatTransportException(
          '刷新会话快照失败：$failure',
          kind: ChatTransportErrorKind.staleRevision,
        );
      }
      if (cursor.revision != null && (cursor.revision != revision || cursor.logEpoch != epoch)) {
        continue;
      }
    }
    throw ChatTransportException(
      '切换权限模式被引擎拒绝：$reason',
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

bool _isStaleLogEpoch(Map<String, Object?> ack, String reason) {
  final String code = '${ack['reasonCode'] ?? ''}'.toLowerCase();
  if (code == 'proto.stalelogepoch' || code.endsWith('stalelogepoch')) return true;
  final Object? error = ack['error'];
  if (error is Map) {
    final String errorCode = '${error['code'] ?? ''}'.toLowerCase();
    if (errorCode == 'proto.stalelogepoch' || errorCode.endsWith('stalelogepoch')) return true;
  }
  return reason.toLowerCase().contains('stalelogepoch');
}

/// 从 ack 中提取 reasonCode/错误信息（供重试与错误提示复用）。
String ackReason(Map<String, Object?> ack) {
  final Object? error = ack['error'];
  if (error is Map) {
    return '${error['message'] ?? error['code'] ?? error}';
  }
  return '${ack['reasonCode'] ?? ack['reason'] ?? ack['message'] ?? ack['status']}';
}
