import 'dart:async';

import 'package:material_ui/material_ui.dart' show ChangeNotifier;

import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../engine/l2_rpc_client.dart';
import '../session/chat_models.dart';
import '../session/session_repository.dart';
import '../session/session_summary.dart';
import 'chat_transport.dart';

enum ChatConnectionState { connecting, ready, offline, failed }

/// 对话主链路控制器：真实引擎帧 → 持久化消息块，客户端不替引擎决定回合状态。
///
/// 保存采用 300ms 去抖，流式每个 delta 都会进入待保存快照；停止/结束/断连立即落库，
/// 因而切走、刷新、重开都不会丢已生成内容。
class ChatController extends ChangeNotifier {
  ChatController({
    required this.engine,
    required this.repository,
    required this.session,
    ChatTransportFactory? transportFactory,
    this.initialText,
  }) : _factory = transportFactory ?? const L2ChatTransportFactory();

  final EngineBridge engine;
  final SessionRepository repository;
  final ChatSession session;
  final ChatTransportFactory _factory;
  final String? initialText;

  ChatConnectionState connection = ChatConnectionState.offline;
  String? error;
  bool sending = false;
  bool stopping = false;
  bool retrying = false;

  final List<ChatApproval> approvals = <ChatApproval>[];

  StreamSubscription<EngineStatus>? _engineSub;
  ChatTransport? _transport;
  Timer? _saveTimer;
  bool _disposed = false;
  bool _connectWhenReady = false;
  String? _optimisticUserId;
  bool _awaitingTurn = false;
  int? _retryRowId;
  String? _retryEntityId;

  bool get connected => connection == ChatConnectionState.ready;

  /// 发送/等待首帧/执行中都视为一个活跃回合，输入区此时给停止而不是发送。
  bool get turnActive =>
      sending || stopping || _awaitingTurn || session.runState == SessionRunState.running;

  bool get canSend =>
      connected &&
      engine.status.state == EngineState.ready &&
      !sending &&
      !stopping &&
      !_awaitingTurn &&
      !retrying &&
      session.runState != SessionRunState.running;

  int get pendingApprovalCount =>
      approvals.where((ChatApproval approval) => approval.actionable).length;

  bool get canRetry =>
      _retryRowId != null &&
      _retryEntityId != null &&
      (session.runState == SessionRunState.failed ||
          session.runState == SessionRunState.interrupted);

  Future<void> initialize() async {
    session.unread = false;
    EngineStatus status = engine.status;
    if (status.state != EngineState.ready) {
      try {
        status = await engine.refresh();
      } on Object {
        // 保持离线，界面给启动出口。
      }
    }
    _engineSub = engine.statusStream.listen(_onEngineStatus);
    if (status.state == EngineState.ready) {
      await connect();
    } else {
      connection = ChatConnectionState.offline;
      error = '引擎未就绪（${status.phaseLabel}），启动后可发送';
      _notify();
    }
    _scheduleSave();
  }

  Future<void> connect() async {
    if (connection == ChatConnectionState.connecting) return;
    if (engine.status.state != EngineState.ready) {
      connection = ChatConnectionState.offline;
      error = '引擎未就绪，需先启动引擎';
      _notify();
      return;
    }
    connection = ChatConnectionState.connecting;
    error = null;
    _notify();
    try {
      final ChatTransport transport = await _factory.connect(
        session: session,
        onFrame: _onFrame,
        onClosed: _onClosed,
      );
      _transport = transport;
      if (transport.engineSessionId.isNotEmpty &&
          session.engineSessionId != transport.engineSessionId) {
        // 引擎重启后旧会话可能不存在，transport 会换新 id；清掉旧 rowId 映射，
        // 避免新会话的 row 0/1 覆盖本地历史内容。
        if (session.engineSessionId.isNotEmpty) {
          for (final ChatBlock block in session.blocks) {
            block.rowId = null;
            block.entityId = null;
          }
          _retryRowId = null;
          _retryEntityId = null;
        }
        session.engineSessionId = transport.engineSessionId;
        _scheduleSave();
      }
      connection = ChatConnectionState.ready;
      _connectWhenReady = false;
      _notify();
      final String? text = initialText?.trim();
      if (text != null && text.isNotEmpty && session.blocks.isEmpty && !sending) {
        await sendText(text);
      }
    } on Object catch (failure) {
      connection = ChatConnectionState.failed;
      error = '连接引擎失败：$failure';
      _notify();
    }
  }

  Future<void> reconnect() async {
    await _transport?.close();
    _transport = null;
    await connect();
  }

  Future<void> startEngineAndConnect() async {
    error = null;
    _connectWhenReady = true;
    _notify();
    try {
      await engine.start();
      if (engine.status.state == EngineState.ready) {
        await connect();
      }
    } on Object catch (failure) {
      _connectWhenReady = false;
      error = '启动引擎失败：$failure';
      _notify();
    }
  }

  void setDraft(String value) {
    if (session.draft == value) return;
    session.draft = value;
    _scheduleSave();
  }

  Future<void> sendText(String raw) async {
    final String text = raw.trim();
    if (text.isEmpty) return;
    if (engine.status.state != EngineState.ready) {
      error = '引擎未就绪，无法发送';
      _notify();
      return;
    }
    if (!connected) {
      error = '尚未连接引擎，无法发送';
      _notify();
      return;
    }
    if (sending || _awaitingTurn || session.runState == SessionRunState.running) {
      return;
    }
    final DateTime now = DateTime.now();
    final ChatBlock optimistic = ChatBlock(
      id: 'local-user-${now.microsecondsSinceEpoch}',
      kind: ChatBlockKind.user,
      text: text,
      status: ChatBlockStatus.complete,
      createdAt: now,
    );
    session.blocks.add(optimistic);
    _optimisticUserId = optimistic.id;
    session.updateTitleFromFirstUser();
    session.draft = '';
    session.updatedAt = now;
    session.refreshPreview();
    sending = true;
    error = null;
    _notify();
    _scheduleSave();
    try {
      await _transport!.sendText(text);
      sending = false;
      _awaitingTurn = true;
      error = null;
    } on Object catch (failure) {
      sending = false;
      _awaitingTurn = false;
      optimistic.status = ChatBlockStatus.failed;
      _optimisticUserId = null;
      session.runState = SessionRunState.failed;
      session.lastError = '发送失败：$failure';
      error = session.lastError;
      _saveNow();
    }
    _notify();
  }

  Future<void> stop() async {
    if (!connected || stopping) return;
    stopping = true;
    error = null;
    _notify();
    try {
      await _transport!.stop();
    } on Object catch (failure) {
      stopping = false;
      error = '停止失败：$failure';
      _notify();
    }
  }

  Future<void> retry() async {
    if (!connected || retrying || _awaitingTurn) return;
    final int? rowId = _retryRowId;
    final String? entityId = _retryEntityId;
    if (rowId == null || entityId == null) {
      error = '没有可重试的回合';
      _notify();
      return;
    }
    retrying = true;
    error = null;
    _notify();
    try {
      await _transport!.retry(rowId: rowId, entityId: entityId);
      _awaitingTurn = true;
    } on Object catch (failure) {
      error = '重试失败：$failure';
    } finally {
      retrying = false;
      _notify();
    }
  }

  Future<void> resolveApproval(ChatApproval approval, String optionId) async {
    final ChatApproval? current = _approvalById(approval.interactionId);
    if (current == null || current.status != ChatApprovalStatus.pending) return;
    if (!connected || engine.status.state != EngineState.ready) {
      _staleApprovals('引擎已离开运行态，确认已失效');
      return;
    }
    final ChatApprovalOption? option = current.optionById(optionId);
    if (option == null) return;
    current.status = ChatApprovalStatus.submitting;
    current.selectedOptionId = optionId;
    _syncPendingCount();
    _notify();
    try {
      await _transport!.resolveInteraction(
        interactionId: current.interactionId,
        optionId: optionId,
      );
      // 等待回执期间引擎可能已经停止：一旦 stale，不允许被回执“复活”。
      if (current.status == ChatApprovalStatus.stale) {
        _syncPendingCount();
        _notify();
        return;
      }
      current.status = ChatApprovalStatus.resolved;
      current.resolvedLabel = option.label;
      current.resolvedAt = DateTime.now();
      current.error = null;
      _syncPendingCount();
      _saveNow();
    } on Object catch (failure) {
      if (current.status != ChatApprovalStatus.stale) {
        current.status = ChatApprovalStatus.stale;
        current.error = '提交失败：$failure';
      }
      _syncPendingCount();
    }
    _notify();
  }

  Future<void> flushSaves() async {
    _saveTimer?.cancel();
    await _saveNow();
  }

  void _onEngineStatus(EngineStatus status) {
    if (status.state != EngineState.ready) {
      if (session.runState == SessionRunState.running || _awaitingTurn) {
        session.runState = SessionRunState.interrupted;
        session.lastError = '引擎已停止，回合中断，已保留内容';
      }
      _awaitingTurn = false;
      stopping = false;
      sending = false;
      _staleApprovals('引擎已停止，确认已失效');
      if (connection == ChatConnectionState.ready || connection == ChatConnectionState.connecting) {
        connection = ChatConnectionState.offline;
      }
      error ??= '引擎已停止，需重新启动';
      _notify();
      _saveNow();
      return;
    }
    if (_connectWhenReady &&
        connection != ChatConnectionState.ready &&
        connection != ChatConnectionState.connecting) {
      unawaited(connect());
    }
  }

  void _onClosed(Object? closeError) {
    if (_disposed) return;
    _transport = null;
    connection = ChatConnectionState.offline;
    if (session.runState == SessionRunState.running || _awaitingTurn) {
      session.runState = SessionRunState.interrupted;
      session.lastError = '引擎连接已断开，回合中断，已保留内容';
    }
    sending = false;
    stopping = false;
    retrying = false;
    _awaitingTurn = false;
    _staleApprovals('引擎连接已断开，确认已失效');
    error = '引擎连接已断开，已保留已生成内容';
    _notify();
    _saveNow();
  }

  void _onFrame(ConversationFrame frame) {
    if (_disposed) return;
    final String kind = '${frame.payload['kind'] ?? ''}';
    if (kind == 'snapshot') {
      final Object? rawSnapshot = frame.payload['snapshot'];
      if (rawSnapshot is Map) {
        final Map<String, Object?> snapshot = Map<String, Object?>.from(rawSnapshot);
        final Object? rows = snapshot['rows'];
        final Object? window = rows is Map ? rows['window'] : null;
        if (window is List) {
          for (final Object? item in window) {
            if (item is Map) _upsertRow(Map<String, Object?>.from(item));
          }
        }
        final Object? control = snapshot['control'];
        if (control is Map) _applyControl(Map<String, Object?>.from(control));
        _syncApprovals(snapshot['pendingInteractions']);
      }
    } else if (kind == 'deltas') {
      final Object? rawDeltas = frame.payload['deltas'];
      if (rawDeltas is List) {
        for (final Object? item in rawDeltas) {
          if (item is Map) _applyDelta(Map<String, Object?>.from(item));
        }
      }
    }
    _notify();
    _scheduleSave();
  }

  void _applyDelta(Map<String, Object?> delta) {
    final String op = '${delta['op'] ?? ''}';
    switch (op) {
      case 'row.appended':
      case 'row.upserted':
        final Object? row = delta['row'];
        if (row is Map) _upsertRow(Map<String, Object?>.from(row));
      case 'row.delta':
        final int? rowId = delta['rowId'] is num ? (delta['rowId']! as num).toInt() : null;
        if (rowId == null) return;
        final ChatBlock? block = _blockByRowId(rowId);
        if (block == null) return;
        final String append = '${delta['append'] ?? ''}';
        final String path = '${delta['path'] ?? 'text'}';
        if (block.kind == ChatBlockKind.tool && path.contains('input')) {
          block.detail = '${block.detail ?? ''}$append';
        } else {
          block.text = '${block.text}$append';
        }
        if (block.kind == ChatBlockKind.assistant || block.kind == ChatBlockKind.reasoning) {
          block.status = ChatBlockStatus.streaming;
        }
        _awaitingTurn = false;
        if (session.runState != SessionRunState.running) {
          session.runState = SessionRunState.running;
        }
      case 'row.removed':
        final int? from = delta['fromRowId'] is num ? (delta['fromRowId']! as num).toInt() : null;
        if (from != null) {
          session.blocks.removeWhere(
            (ChatBlock block) =>
                block.rowId != null && block.rowId! >= from && block.kind != ChatBlockKind.summary,
          );
          _retryRowId = null;
          _retryEntityId = null;
        }
      case 'state.updated':
        final Object? patch = delta['patch'];
        if (patch is Map) {
          final Map<String, Object?> map = Map<String, Object?>.from(patch);
          final Object? control = map['control'];
          if (control is Map) _applyControl(Map<String, Object?>.from(control));
          if (map.containsKey('pendingInteractions')) {
            _syncApprovals(map['pendingInteractions']);
          }
          final Object? lastError = map['lastError'];
          if (lastError is Map) {
            final Object? message = lastError['message'];
            if (message is String && message.trim().isNotEmpty) {
              session.lastError = message;
              error = message;
            }
          }
        }
    }
  }

  void _upsertRow(Map<String, Object?> row) {
    final String kind = '${row['kind'] ?? ''}';
    final int? rowId = row['rowId'] is num ? (row['rowId']! as num).toInt() : null;
    final String? entityId = row['entityId'] is String ? row['entityId']! as String : null;
    final String? turnId = row['turnId'] is String ? row['turnId']! as String : null;
    if (rowId == null) return;
    switch (kind) {
      case 'userInput':
        final String text = '${row['text'] ?? ''}';
        ChatBlock? block;
        if (_optimisticUserId != null) {
          block = _blockById(_optimisticUserId!);
          _optimisticUserId = null;
        }
        block ??= _blockByRowId(rowId);
        if (block == null) {
          block = ChatBlock(
            id: 'row-$rowId',
            kind: ChatBlockKind.user,
            rowId: rowId,
            entityId: entityId,
            turnId: turnId,
            text: text,
            createdAt: _rowTime(row),
          );
          session.blocks.add(block);
        } else {
          block
            ..rowId = rowId
            ..entityId = entityId
            ..turnId = turnId
            ..text = text;
        }
        _observeRetryTarget(row);
        session.updateTitleFromFirstUser();
      case 'assistantText':
        final String state = '${row['state'] ?? 'complete'}';
        final ChatBlock block = _upsertEngineBlock(
          rowId: rowId,
          kind: ChatBlockKind.assistant,
          text: '${row['text'] ?? ''}',
          status: _assistantStatus(state),
          entityId: entityId,
          turnId: turnId,
        );
        block.detail = row['model'] is String ? row['model']! as String : block.detail;
        if (state == 'streaming') {
          _awaitingTurn = false;
          if (session.runState != SessionRunState.running) {
            session.runState = SessionRunState.running;
          }
        }
        _observeRetryTarget(row);
      case 'reasoning':
        final String state = '${row['state'] ?? 'complete'}';
        final ChatBlock block = _upsertEngineBlock(
          rowId: rowId,
          kind: ChatBlockKind.reasoning,
          text: '${row['text'] ?? ''}',
          status: _reasoningStatus(state),
          entityId: entityId,
          turnId: turnId,
          title: '思考',
        );
        block.durationMs = row['durationMs'] is num
            ? (row['durationMs']! as num).toInt()
            : block.durationMs;
        _awaitingTurn = false;
      case 'toolCall':
        final String toolName = '${row['toolName'] ?? '工具'}';
        final String status = '${row['status'] ?? 'running'}';
        final ChatBlock block = _upsertEngineBlock(
          rowId: rowId,
          kind: ChatBlockKind.tool,
          text: '',
          status: _toolStatus(status),
          entityId: entityId,
          turnId: turnId,
          title: toolName,
        );
        block.detail = '${row['inputText'] ?? ''}';
        final Object? toolError = row['error'];
        if (toolError is Map && toolError['message'] is String) {
          block.detail = '${toolError['message']}';
        }
        if (status == 'pendingApproval') {
          session.pendingApprovals = pendingApprovalCount;
        }
        _awaitingTurn = false;
        _observeRetryTarget(row);
      case 'turnHeader':
        final String state = '${row['state'] ?? ''}';
        final String? finishedTurnId = turnId;
        switch (state) {
          case 'running':
            _awaitingTurn = false;
            if (session.runState != SessionRunState.running) {
              session.runState = SessionRunState.running;
            }
          case 'completedSuccess':
            session.runState = SessionRunState.idle;
            _awaitingTurn = false;
            _addSummary(finishedTurnId, row);
            _staleApprovals('回合已结束，确认已失效');
          case 'completedInterrupted':
            session.runState = SessionRunState.interrupted;
            session.lastError = '回合已中断，已保留内容';
            _awaitingTurn = false;
            _addSummary(finishedTurnId, row);
            _staleApprovals('回合已停止，确认已失效');
          case 'failed':
            session.runState = SessionRunState.failed;
            session.lastError = '本回合执行失败，可重试';
            _awaitingTurn = false;
            _addSummary(finishedTurnId, row);
            _staleApprovals('回合已失败，确认已失效');
        }
    }
  }

  ChatBlock _upsertEngineBlock({
    required int rowId,
    required ChatBlockKind kind,
    required String text,
    required ChatBlockStatus status,
    String? entityId,
    String? turnId,
    String? title,
  }) {
    ChatBlock? block = _blockByRowId(rowId);
    if (block == null) {
      block = ChatBlock(id: 'row-$rowId', kind: kind, rowId: rowId, createdAt: DateTime.now());
      session.blocks.add(block);
    }
    block
      ..entityId = entityId ?? block.entityId
      ..turnId = turnId ?? block.turnId
      ..status = status
      ..title = title ?? block.title;
    if (text.isNotEmpty || block.text.isEmpty) block.text = text;
    return block;
  }

  void _observeRetryTarget(Map<String, Object?> row) {
    final Object? actions = row['actions'];
    final bool canRetry = actions is Map && actions['canRetry'] == true;
    final Object? entityId = row['entityId'];
    final Object? rowId = row['rowId'];
    if (canRetry && entityId is String && rowId is num) {
      _retryEntityId = entityId;
      _retryRowId = rowId.toInt();
    } else if (_retryRowId == null &&
        '${row['kind']}' == 'assistantText' &&
        entityId is String &&
        rowId is num) {
      // 老版本行可能没有 actions；仍允许对最后一条助手消息发起重试。
      _retryEntityId = entityId;
      _retryRowId = rowId.toInt();
    }
  }

  void _addSummary(String? turnId, Map<String, Object?> row) {
    if (turnId == null) return;
    final String id = 'summary-$turnId';
    if (session.blocks.any((ChatBlock block) => block.id == id)) return;
    final int steps = session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.tool && block.turnId == turnId)
        .length;
    final int? activeMs = row['activeMs'] is num ? (row['activeMs']! as num).toInt() : null;
    final int? tokens = row['outputTokens'] is num ? (row['outputTokens']! as num).toInt() : null;
    session.blocks.add(
      ChatBlock(
        id: id,
        kind: ChatBlockKind.summary,
        status: ChatBlockStatus.complete,
        turnId: turnId,
        stepCount: steps,
        durationMs: activeMs,
        outputTokens: tokens,
        text: '',
      ),
    );
  }

  void _applyControl(Map<String, Object?> control) {
    final String phase = '${control['phase'] ?? ''}';
    switch (phase) {
      case 'draft':
      case 'prewarming':
      case 'running':
        if (session.runState != SessionRunState.running) {
          session.runState = SessionRunState.running;
        }
        _awaitingTurn = false;
      case 'completedSuccess':
        session.runState = SessionRunState.idle;
        _awaitingTurn = false;
        _staleApprovals('回合已结束，确认已失效');
      case 'completedInterrupted':
        session.runState = SessionRunState.interrupted;
        session.lastError ??= '回合已中断，已保留内容';
        _awaitingTurn = false;
        _staleApprovals('回合已停止，确认已失效');
      case 'error':
        session.runState = SessionRunState.failed;
        _awaitingTurn = false;
        _staleApprovals('回合已失败，确认已失效');
    }
    final Object? lastError = control['lastError'];
    if (lastError is Map && lastError['message'] is String) {
      session.lastError = lastError['message']! as String;
      error = session.lastError;
    }
  }

  void _syncApprovals(Object? raw) {
    final List<Object?> incoming = raw is List ? raw : const <Object?>[];
    final Set<String> seen = <String>{};
    for (final Object? item in incoming) {
      if (item is! Map) continue;
      final Map<String, Object?> interaction = Map<String, Object?>.from(item);
      if ('${interaction['kind']}' != 'permission') continue;
      final String id = '${interaction['interactionId'] ?? ''}';
      if (id.isEmpty) continue;
      final Object? payload = interaction['payload'];
      if (payload is! Map) continue;
      seen.add(id);
      final ChatApproval? existing = _approvalById(id);
      if (existing != null) {
        if (existing.status == ChatApprovalStatus.resolved ||
            existing.status == ChatApprovalStatus.stale) {
          continue;
        }
        continue;
      }
      final List<ChatApprovalOption> options = <ChatApprovalOption>[];
      final Object? rawOptions = payload['options'];
      if (rawOptions is List) {
        for (final Object? option in rawOptions) {
          if (option is! Map) continue;
          final String optionId = '${option['optionId'] ?? ''}';
          if (optionId.isEmpty) continue;
          options.add(
            ChatApprovalOption(
              optionId: optionId,
              label: '${option['label'] ?? optionId}',
              kind: '${option['kind'] ?? 'custom'}',
            ),
          );
        }
      }
      final bool turnEnded =
          session.runState == SessionRunState.interrupted ||
          session.runState == SessionRunState.failed;
      approvals.add(
        ChatApproval(
          interactionId: id,
          toolName: '${payload['toolName'] ?? '工具'}',
          summary: '${payload['summary'] ?? '需要确认后才能继续'}',
          detail: _detailText(payload['detail']),
          options: options,
          status: turnEnded ? ChatApprovalStatus.stale : ChatApprovalStatus.pending,
          error: turnEnded ? '回合已结束，确认已失效' : null,
        ),
      );
    }
    for (final ChatApproval approval in approvals) {
      if (approval.actionable && !seen.contains(approval.interactionId)) {
        approval.status = ChatApprovalStatus.stale;
        approval.error ??= '引擎已收口，确认已失效';
      }
    }
    _syncPendingCount();
  }

  void _staleApprovals(String reason) {
    bool changed = false;
    for (final ChatApproval approval in approvals) {
      if (approval.actionable) {
        approval.status = ChatApprovalStatus.stale;
        approval.error ??= reason;
        changed = true;
      }
    }
    if (changed || session.pendingApprovals != 0) {
      _syncPendingCount();
      _notify();
      _saveNow();
    }
  }

  void _syncPendingCount() {
    session.pendingApprovals = pendingApprovalCount;
    _scheduleSave();
  }

  ChatBlock? _blockByRowId(int rowId) {
    for (final ChatBlock block in session.blocks) {
      if (block.rowId == rowId) return block;
    }
    return null;
  }

  ChatBlock? _blockById(String id) {
    for (final ChatBlock block in session.blocks) {
      if (block.id == id) return block;
    }
    return null;
  }

  ChatApproval? _approvalById(String id) {
    for (final ChatApproval approval in approvals) {
      if (approval.interactionId == id) return approval;
    }
    return null;
  }

  static DateTime _rowTime(Map<String, Object?> row) {
    final Object? createdAt = row['createdAt'];
    if (createdAt is num) {
      return DateTime.fromMillisecondsSinceEpoch(createdAt.toInt());
    }
    return DateTime.now();
  }

  static String _detailText(Object? detail) {
    if (detail == null) return '';
    if (detail is String) return detail;
    if (detail is Map) {
      final Object? command = detail['command'] ?? detail['path'] ?? detail['description'];
      if (command != null) return '$command';
      return detail.entries
          .take(3)
          .map((MapEntry<Object?, Object?> e) => '${e.key}: ${e.value}')
          .join('\n');
    }
    return '$detail';
  }

  static ChatBlockStatus _assistantStatus(String state) => switch (state) {
    'streaming' => ChatBlockStatus.streaming,
    'interrupted' => ChatBlockStatus.interrupted,
    'failed' => ChatBlockStatus.failed,
    _ => ChatBlockStatus.complete,
  };

  static ChatBlockStatus _reasoningStatus(String state) => switch (state) {
    'streaming' => ChatBlockStatus.streaming,
    'interrupted' => ChatBlockStatus.interrupted,
    _ => ChatBlockStatus.complete,
  };

  static ChatBlockStatus _toolStatus(String status) => switch (status) {
    'inputStreaming' || 'pendingApproval' || 'running' => ChatBlockStatus.running,
    'success' => ChatBlockStatus.success,
    'error' => ChatBlockStatus.failed,
    'cancelled' => ChatBlockStatus.cancelled,
    _ => ChatBlockStatus.complete,
  };

  void _scheduleSave() {
    if (_disposed) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 300), () {
      unawaited(_saveNow());
    });
  }

  Future<void> _saveNow() async {
    if (_disposed) return;
    session.updatedAt = DateTime.now();
    session.refreshPreview();
    if (session.title.trim().isEmpty || session.title == '新会话') {
      session.updateTitleFromFirstUser();
    }
    await repository.save(session);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    session.updatedAt = DateTime.now();
    session.refreshPreview();
    unawaited(repository.save(session));
    _disposed = true;
    unawaited(_engineSub?.cancel());
    unawaited(_transport?.close());
    super.dispose();
  }
}
