import 'dart:async';

import 'package:material_ui/material_ui.dart' show ChangeNotifier;

import '../../core/model/model_observation.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../engine/l2_rpc_client.dart';
import '../attachment/attachment_models.dart';
import '../session/chat_diff.dart';
import '../session/chat_models.dart';
import '../session/session_repository.dart';
import '../session/session_summary.dart';
import 'chat_transport.dart';
import 'timeline_marker.dart';

enum ChatConnectionState { connecting, ready, offline, failed }

/// 对话主链路控制器：真实引擎帧 → 持久化消息块，客户端不替引擎决定回合状态。
///
/// 保存采用 300ms 去抖，流式每个 delta 都会进入待保存快照；停止/结束/断连立即落库，
/// 因而切走、刷新、重开都不会丢已生成内容。
/// 引擎英文审批 summary → 中文模板；已有中文 summary 原样保留。
String localizeApprovalSummary(String raw) {
  final String text = raw.trim();
  if (text.isEmpty) return '需要确认后才能继续';
  if (RegExp(r'[\u4e00-\u9fff]').hasMatch(text)) return text;
  final String lower = text.toLowerCase();
  if (lower.contains('high risk')) return '高风险工具需要你明确同意';
  return '需要确认后才能继续';
}

class ChatController extends ChangeNotifier {
  ChatController({
    required this.engine,
    required this.repository,
    required this.session,
    ChatTransportFactory? transportFactory,
    this.stopTimeout = const Duration(seconds: 3),
    this.readyRetryDelay = const Duration(seconds: 1),
    this.readyRetryLimit = 2,
  }) : _factory = transportFactory ?? const L2ChatTransportFactory();

  final EngineBridge engine;
  final SessionRepository repository;
  final ChatSession session;
  final ChatTransportFactory _factory;

  /// 手动停止后等引擎终态帧的上限；超时立即回落中断，避免「正在停止」永久卡住。
  final Duration stopTimeout;

  /// 引擎保持 ready 但连接失败时的有界退避重试（不形成重试风暴）。
  final Duration readyRetryDelay;
  final int readyRetryLimit;

  ChatConnectionState connection = ChatConnectionState.offline;

  /// 本轮 ready 是否已触发过自动连接：连续 ready 不重复连、连接失败有界重试。
  bool _readyHandled = false;
  Timer? _readyRetryTimer;
  int _readyRetryCount = 0;
  String? error;
  bool sending = false;
  bool stopping = false;
  bool retrying = false;

  final List<ChatApproval> approvals = <ChatApproval>[];

  /// 引擎协作/权限模式：guarded（逐步确认，默认）/ build / plan / yolo。
  String _collaborationMode = 'guarded';
  String get collaborationMode => _collaborationMode;

  static const List<String> collaborationModes = <String>['guarded', 'build', 'plan', 'yolo'];

  /// 上下文用量（只读，来自 snapshot.usage / state.updated patch.usage 整键替换）。
  /// 字段缺失或 contextWindow 为 null / maxTokens<=0 时保持 null → UI 整段隐藏，不估算。
  int? contextUsed;
  int? contextWindow;
  int? cumulativeInputTokens;
  int? cumulativeOutputTokens;
  int? cumulativeCacheReadTokens;
  int? cumulativeCacheWriteTokens;

  bool get hasContextUsage => contextUsed != null && contextWindow != null && contextWindow! > 0;

  double? get contextUsageRatio {
    if (!hasContextUsage) return null;
    return (contextUsed! / contextWindow!).clamp(0.0, 1.0);
  }

  /// compact 命令状态（独立于 B2-3 本地 queuedTurn，不新增用户气泡）。
  bool compactSending = false;
  String? compactStatus;
  String? compactError;
  bool compactAutoNotice = false;
  bool compactAvailable = true;
  String? compactUnavailableReason;
  Timer? _compactNoticeTimer;

  /// 引擎 queue 投影（state.updated 整键替换）：是否含 compact 项、是否被 stop 暂停。
  /// snapshot 缺 queue 时复位（全帧权威）；patch 缺 queue 时保持（只整键替换出现的键）。
  bool _compactQueuedInQueue = false;
  bool _queuePaused = false;

  /// busy ACK 到首条 queue 投影到达之间的短闩锁：防止连点两次 compact 发双命令。
  bool _compactAwaitingQueue = false;

  /// 排队中的 compact：由引擎 queue 投影派生（发送后 busy/held 期间 queue 含 compact
  /// 项为 true；被消费/替换/清队列即 false）。marker 终态不再单独决定。
  bool get compactQueued => _compactQueuedInQueue;

  /// 队列被 stop 暂停（autoDrain=false 且 pauseReason=stopped）：排队提示切换暂停文案。
  bool get queuePaused => _queuePaused;

  void _applyQueue(Object? raw) {
    if (raw is! Map) {
      _compactQueuedInQueue = false;
      _queuePaused = false;
      return;
    }
    final Map<String, Object?> map = Map<String, Object?>.from(raw);
    final Object? items = map['items'];
    bool hasCompact = false;
    if (items is List) {
      for (final Object? item in items) {
        if (item is Map && '${item['kind']}' == 'compact') {
          hasCompact = true;
          break;
        }
      }
    }
    _compactQueuedInQueue = hasCompact;
    if (hasCompact) _compactAwaitingQueue = false;
    final Object? autoDrain = map['autoDrain'];
    final Object? pauseReason = map['pauseReason'];
    _queuePaused = autoDrain != true && pauseReason == 'stopped';
  }

  /// timelineMarker 只读内存列表（不持久化、不进 chat_models schema）。
  final List<TimelineMarker> timelineMarkers = <TimelineMarker>[];

  /// 发送 `compact`：idle 立即执行；busy/held 由引擎 FIFO 排队（App 不抢发、不双发）。
  Future<bool> compact() async {
    if (compactSending || compactQueued || _compactAwaitingQueue || compactStatus == '正在压缩上下文…') {
      return false;
    }
    final ChatTransport? transport = _transport;
    if (!connected || engine.status.state != EngineState.ready || transport == null) {
      compactError = '引擎未就绪，无法压缩上下文';
      _notify();
      return false;
    }
    if (!compactAvailable) {
      compactError = '上下文压缩失败：${compactUnavailableReason ?? '当前无法压缩上下文'}';
      _notify();
      return false;
    }
    final bool busy = turnActive;
    compactSending = true;
    compactError = null;
    compactStatus = null;
    compactAutoNotice = false;
    _notify();
    try {
      await transport.compact();
      compactSending = false;
      if (busy) _compactAwaitingQueue = true;
      // 排队与否由引擎 queue 投影派生（busy FIFO 发出后 state.updated queue 会带
      // compact 项）；idle 立即执行进入运行中状态。
      compactStatus = busy ? null : '正在压缩上下文…';
      _notify();
      return true;
    } on Object catch (failure) {
      compactSending = false;
      _compactAwaitingQueue = false;
      compactStatus = null;
      compactError = '上下文压缩失败：$failure';
      _notify();
      return false;
    }
  }

  void _clearCompactNoticeSoon() {
    _compactNoticeTimer?.cancel();
    _compactNoticeTimer = Timer(const Duration(seconds: 2), () {
      if (_disposed) return;
      compactStatus = null;
      compactAutoNotice = false;
      _notify();
    });
  }

  static String _plainCompactReason(String code) {
    final String lower = code.toLowerCase();
    if (lower.contains('empty') || lower.contains('short') || lower.contains('notenough')) {
      return '消息太少，暂时不用压缩';
    }
    if (lower.contains('busy') || lower.contains('running')) {
      return '回合进行中，结束后再试';
    }
    return '当前无法压缩上下文';
  }

  void _applyAvailability(Object? raw) {
    if (raw is! Map) return;
    final Object? compact = raw['compact'];
    if (compact is! Map) return;
    final bool allowed = compact['allowed'] == true;
    compactAvailable = allowed;
    compactUnavailableReason = allowed
        ? null
        : _plainCompactReason('${compact['reasonCode'] ?? ''}');
  }

  void _applyUsage(Object? raw) {
    if (raw is! Map) {
      if (raw == null) {
        contextUsed = null;
        contextWindow = null;
      }
      return;
    }
    final Map<String, Object?> map = Map<String, Object?>.from(raw);
    // 兼容顶层 contextUsed/contextWindow（非 wire 实际形态，仅容错）。
    if (map.containsKey('contextUsed') || map.containsKey('contextWindow')) {
      final Object? used = map['contextUsed'];
      final Object? max = map['contextWindow'];
      if (used is num && max is num && max > 0 && used >= 0) {
        contextUsed = used.toInt();
        contextWindow = max.toInt();
      } else if (max is! Map) {
        contextUsed = null;
        contextWindow = null;
      }
    }
    final Object? cw = map['contextWindow'];
    if (cw is Map) {
      final Object? used = cw['usedTokens'];
      final Object? max = cw['maxTokens'];
      if (used is num && max is num && max > 0 && used >= 0) {
        contextUsed = used.toInt();
        contextWindow = max.toInt();
      } else {
        contextUsed = null;
        contextWindow = null;
      }
    } else if (map.containsKey('contextWindow') && cw == null && !map.containsKey('contextUsed')) {
      contextUsed = null;
      contextWindow = null;
    }
    final Object? cumulative = map['cumulative'];
    if (cumulative is Map) {
      final Object? input = cumulative['inputTokens'];
      final Object? output = cumulative['outputTokens'];
      final Object? cacheRead = cumulative['cacheReadTokens'];
      final Object? cacheWrite = cumulative['cacheWriteTokens'];
      if (input is num) cumulativeInputTokens = input.toInt();
      if (output is num) cumulativeOutputTokens = output.toInt();
      if (cacheRead is num) cumulativeCacheReadTokens = cacheRead.toInt();
      if (cacheWrite is num) cumulativeCacheWriteTokens = cacheWrite.toInt();
    }
  }

  void _applyUsageFromState(Map<String, Object?> map) {
    if (map.containsKey('usage')) _applyUsage(map['usage']);
    if (map.containsKey('contextUsed') || map.containsKey('contextWindow')) {
      final Map<String, Object?> direct = <String, Object?>{};
      if (map.containsKey('contextUsed')) direct['contextUsed'] = map['contextUsed'];
      if (map.containsKey('contextWindow') && map['contextWindow'] is! Map) {
        direct['contextWindow'] = map['contextWindow'];
      }
      if (direct.isNotEmpty) _applyUsage(direct);
    }
  }

  void _observeTimelineMarker(Map<String, Object?> row) {
    final TimelineMarker? marker = TimelineMarker.fromRow(row);
    if (marker == null || !marker.isCompact) return;
    final int index = timelineMarkers.indexWhere((TimelineMarker m) => m.rowId == marker.rowId);
    if (index >= 0) {
      timelineMarkers[index] = marker;
    } else {
      timelineMarkers.add(marker);
    }
    switch (marker.status) {
      case 'running':
        compactError = null;
        compactStatus = '正在压缩上下文…';
      case 'success':
        compactSending = false;
        _compactAwaitingQueue = false;
        compactError = null;
        if (marker.isAuto) {
          compactStatus = null;
          compactAutoNotice = true;
          _clearCompactNoticeSoon();
        } else {
          compactAutoNotice = false;
          compactStatus = '上下文已压缩';
          _clearCompactNoticeSoon();
        }
      case 'failed':
        compactSending = false;
        _compactAwaitingQueue = false;
        compactStatus = null;
        compactError = '上下文压缩失败';
      case 'cancelled':
      case 'noop':
        compactSending = false;
        _compactAwaitingQueue = false;
        compactStatus = null;
    }
  }

  static String? _modeFrom(Object? raw) {
    if (raw is String && collaborationModes.contains(raw)) return raw;
    if (raw is Map) {
      for (final String key in const <String>['mode', 'collaborationMode', 'permissionMode']) {
        final Object? v = raw[key];
        if (v is String && collaborationModes.contains(v)) return v;
      }
      for (final String key in const <String>['permission', 'collaboration', 'session', 'result']) {
        final String? nested = _modeFrom(raw[key]);
        if (nested != null) return nested;
      }
    }
    return null;
  }

  void _applyCollaborationModeFrom(Object? raw) {
    final String? mode = _modeFrom(raw);
    if (mode != null) _collaborationMode = mode;
  }

  /// 切换权限/协作模式；只发引擎命令，不自动批准任何 pending 审批卡。
  Future<bool> changeCollaborationMode(String mode) async {
    if (!collaborationModes.contains(mode)) return false;
    final ChatTransport? transport = _transport;
    if (!connected || engine.status.state != EngineState.ready || transport == null) {
      error = '引擎未就绪，无法切换权限模式';
      _notify();
      return false;
    }
    try {
      await transport.switchCollaborationMode(mode);
      _collaborationMode = mode;
      error = null;
      _notify();
      return true;
    } on Object catch (failure) {
      error = '切换权限模式失败：$failure';
      _notify();
      return false;
    }
  }

  /// 待发送附件（未随消息落盘）；发送成功后转写到用户气泡的附件元数据。
  final List<ChatAttachment> pendingAttachments = <ChatAttachment>[];

  /// 至少有一个附件正在上传时，输入区按“回合中”处理，避免重复提交。
  bool get uploadingAttachments => pendingAttachments.any(
    (ChatAttachment item) => item.status == ChatAttachmentStatus.uploading,
  );

  StreamSubscription<EngineStatus>? _engineSub;
  ChatTransport? _transport;
  Timer? _saveTimer;
  Timer? _stopWatchdog;
  bool _disposed = false;
  String? _optimisticUserId;

  /// 重新发送时要复用的原用户块：引擎新回合的 userInput 必须归并到它。
  String? _pendingUserBlockId;
  bool _awaitingTurn = false;

  /// 待补 diff 的回合；同一轮事件循环内只取最后一个，避免快照回放时逐回合打 RPC。
  final Map<String, Map<String, Object?>> _pendingDiffRows = <String, Map<String, Object?>>{};
  bool _diffFlushScheduled = false;

  /// 只有真实内容变化（发送/活跃帧/用户操作）才推进 updatedAt，打开旧会话不重排。
  bool _touchUpdatedAt = false;

  /// 引擎会话代际（snapshot.logEpoch）：用于观测去重，revision 会随回合变化不能用。
  String? _engineEpoch;

  /// 继续成功后引擎可能复用新 rowId：把后续 assistant 内容并回原来的半截块。
  ChatBlock? _retryMergeBlock;

  /// 引擎 control.phase 的最近一次权威值；未知时按「可能活跃」处理。
  String? _enginePhase;

  /// 只有非终态相位才允许把本地状态重新推回 running，防止迟到帧复活死回合。
  bool get _phaseAllowsRunning =>
      _enginePhase == null ||
      _enginePhase == 'running' ||
      _enginePhase == 'draft' ||
      _enginePhase == 'prewarming';

  bool get connected => connection == ChatConnectionState.ready;

  /// 发送/等待首帧/执行中都视为一个活跃回合，输入区此时给停止而不是发送。
  bool get turnActive =>
      sending ||
      stopping ||
      _awaitingTurn ||
      uploadingAttachments ||
      session.runState == SessionRunState.running;

  bool get canSend =>
      connected &&
      engine.status.state == EngineState.ready &&
      !sending &&
      !stopping &&
      !_awaitingTurn &&
      !retrying &&
      !uploadingAttachments &&
      session.runState != SessionRunState.running;

  /// 运行中排队：仅文本、队列深度 1；不得绕过 canSend/turnActive 门控。
  bool get hasQueuedTurn => session.queuedTurn != null;

  bool get canQueue =>
      connected &&
      engine.status.state == EngineState.ready &&
      turnActive &&
      pendingAttachments.isEmpty;

  int get pendingApprovalCount =>
      approvals.where((ChatApproval approval) => approval.actionable).length;

  /// 继续/重试：只要回合已停下且存在用户消息就出现，不依赖临时停止标记或 retry 目标。
  bool get canRetry =>
      !turnActive &&
      (session.runState == SessionRunState.failed ||
          session.runState == SessionRunState.interrupted) &&
      _lastUserText() != null;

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

  /// 连接代际：旧连接的迟到帧/close 不能影响新一代连接。
  int _connectGeneration = 0;

  Future<void> connect() async {
    if (connection == ChatConnectionState.connecting) return;
    if (engine.status.state != EngineState.ready) {
      connection = ChatConnectionState.offline;
      error = '引擎未就绪，需先启动引擎';
      _notify();
      return;
    }
    final int generation = ++_connectGeneration;
    // 先置 connecting 再关旧连接：避免关闭期间出现可发送的空窗。
    connection = ChatConnectionState.connecting;
    error = null;
    // 重连后重复订阅会先收到权威 snapshot，先清空本地相位，避免沿用旧判断。
    _enginePhase = null;
    _notify();
    // 关旧连接避免两套订阅同时写帧；旧连接 close 失败也不能阻断新连接。
    final ChatTransport? previous = _transport;
    _transport = null;
    if (previous != null) {
      try {
        await previous.close();
      } on Object {
        // 旧连接已经坏了：忽略关闭错误，继续建立新连接。
      }
    }
    if (generation != _connectGeneration) return;
    try {
      final ChatTransport transport = await _factory.connect(
        session: session,
        onFrame: (ConversationFrame frame) {
          if (generation == _connectGeneration) _onFrame(frame);
        },
        onClosed: (Object? closeError) => _onClosed(generation, closeError),
      );
      if (generation != _connectGeneration) {
        // 新一代连接已经开始：这次迟到的 transport 直接丢弃。
        await transport.close();
        return;
      }
      _transport = transport;
      _applyCollaborationModeFrom(transport.collaborationMode);
      bool recreatedEngineSession = false;
      if (transport.engineSessionId.isNotEmpty &&
          session.engineSessionId != transport.engineSessionId) {
        // 引擎重启后旧会话可能不存在，transport 会换新 id；清掉旧 rowId 映射，
        // 避免新会话的 row 0/1 覆盖本地历史内容。
        if (session.engineSessionId.isNotEmpty) {
          recreatedEngineSession = true;
          for (final ChatBlock block in session.blocks) {
            block.rowId = null;
            block.entityId = null;
          }
          // 旧引擎会话的模型元数据只属于那个回合，不再代表任何全局事实。
          session.turnModel = const TurnModel();
        }
        session.engineSessionId = transport.engineSessionId;
        _scheduleSave();
      }
      connection = ChatConnectionState.ready;
      error = null;
      // 引擎已经回来：清掉上一轮停止/断连留下的运输层提示，按真实快照展示。
      _clearTransportNotice();
      _notify();
      // 连接本身永不发送消息：只恢复订阅与快照；唯一例外是持久化里「从未发出」的
      // 首条消息（0.9s 强杀场景），重发一次后即标记 dispatched，后续重连不再发。
      // 引擎会话被重建时一律不发：那是新一轮会话，必须等用户自己输入。
      await _resumePendingSend(replay: !recreatedEngineSession);
    } on Object catch (failure) {
      if (generation != _connectGeneration) return;
      connection = ChatConnectionState.failed;
      error = '连接引擎失败：$failure';
      _notify();
      // 引擎可能仍然是 ready（只是这次握手失败）：允许有界退避自愈。
      _scheduleReadyRetry();
    }
  }

  /// 引擎仍 ready 时对失败连接做有限次退避重试，避免停在 failed 等用户手点。
  void _scheduleReadyRetry() {
    if (_disposed || engine.status.state != EngineState.ready) return;
    if (_readyRetryCount >= readyRetryLimit || _readyRetryTimer != null) return;
    if (connection == ChatConnectionState.ready || connection == ChatConnectionState.connecting) {
      return;
    }
    _readyRetryCount += 1;
    _readyRetryTimer = Timer(readyRetryDelay * _readyRetryCount, () {
      _readyRetryTimer = null;
      if (_disposed || engine.status.state != EngineState.ready) return;
      unawaited(connect());
    });
  }

  /// 只对「从未发出」的同一 attempt 重发一次；已发出的意图绝不自动重放。
  Future<void> _resumePendingSend({required bool replay}) async {
    final TurnIntent? intent = session.pendingInitialSend;
    if (intent == null || !intent.neverSent) return;
    if (sending || _awaitingTurn) return;
    final bool answered = session.blocks.any(
      (ChatBlock block) =>
          block.kind == ChatBlockKind.assistant ||
          block.kind == ChatBlockKind.reasoning ||
          block.kind == ChatBlockKind.tool,
    );
    // 引擎已有回合内容或会话被重建：这条消息不再算「从未发出」，标记后不再重放。
    if (!replay || answered) {
      session.pendingInitialSend = intent.markDispatched();
      _scheduleSave();
      return;
    }
    final ChatTransport? transport = _transport;
    if (transport == null) return;
    sending = true;
    session.runState = SessionRunState.running;
    _touchUpdatedAt = true;
    _notify();
    try {
      await transport.sendText(intent.text);
      sending = false;
      _awaitingTurn = true;
      session.pendingInitialSend = intent.markDispatched();
      _scheduleSave();
      unawaited(_saveNow());
    } on Object catch (failure) {
      sending = false;
      _awaitingTurn = false;
      session.runState = SessionRunState.failed;
      session.lastError = '发送失败：$failure';
      error = session.lastError;
      unawaited(_saveNow());
    }
    _notify();
  }

  Future<void> reconnect() async => connect();

  /// 工作区切换守卫：活跃回合期间禁止切换（先停止/等待完成）。
  bool get canSwitchWorkspace => !turnActive;

  /// 工作区变更：活跃回合拒绝；空闲时断开当前会话连接，下次连接/发送按新工作区重连。
  Future<bool> detachForWorkspaceChange() async {
    if (turnActive) return false;
    _connectGeneration += 1;
    final ChatTransport? previous = _transport;
    _transport = null;
    connection = ChatConnectionState.offline;
    error = null;
    _notify();
    if (previous != null) {
      try {
        await previous.close();
      } on Object {
        // 旧连接已坏：断开工作区切换不因关闭错误失败。
      }
    }
    return true;
  }

  Future<void> startEngineAndConnect() async {
    error = null;
    _notify();
    try {
      await engine.start();
      // ready 事件可能已经触发自动连接：按钮路径不要重复 connect。
      if (engine.status.state == EngineState.ready &&
          !_readyHandled &&
          connection == ChatConnectionState.offline) {
        await connect();
      }
    } on Object catch (failure) {
      error = '启动引擎失败：$failure';
      _notify();
    }
  }

  void setDraft(String value) {
    if (session.draft == value) return;
    session.draft = value;
    _scheduleSave();
  }

  /// 会话管理层改名后同步界面（仓库已落盘，不重复写）。
  void refreshFromSession() => _notify();

  Future<void> sendText(String raw) {
    final String text = raw.trim();
    final List<ChatAttachment> attachments = List<ChatAttachment>.of(pendingAttachments);
    if (turnActive) return _enqueueWhileActive(text, attachments);
    return _submit(text, addOptimistic: true, attachments: attachments);
  }

  /// 运行中提交：只接受纯文本，写入深度 1 的 queuedTurn；不改 updatedAt/pendingInitialSend。
  Future<void> _enqueueWhileActive(String text, List<ChatAttachment> attachments) async {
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
    if (attachments.isNotEmpty) {
      error = '回合进行中，排队仅支持文本';
      _notify();
      return;
    }
    if (text.isEmpty) return;
    final QueuedTurn? existing = session.queuedTurn;
    if (existing != null && existing.text != text) {
      // 替换排队：旧排队文本回填草稿，不丢用户输入。
      session.draft = existing.text;
    } else {
      session.draft = '';
    }
    session.queuedTurn = QueuedTurn(text: text, createdAt: DateTime.now().toIso8601String());
    error = null;
    _notify();
    _scheduleSave();
    unawaited(_saveNow());
  }

  /// 取消排队：只清 queuedTurn，不写草稿。
  Future<void> cancelQueuedTurn() async {
    if (session.queuedTurn == null) return;
    session.queuedTurn = null;
    _notify();
    _scheduleSave();
    await _saveNow();
  }

  /// 待发送附件：选择后只登记元数据；真正上传发生在发送时，失败可重试。
  void addAttachments(List<ChatAttachment> items) {
    if (items.isEmpty) return;
    for (final ChatAttachment item in items) {
      if (item.sizeBytes > kMaxAttachmentBytes) {
        error = '${item.name} 超过 20MB';
        continue;
      }
      if (pendingAttachments.length >= kMaxAttachments) {
        error = '最多添加 $kMaxAttachments 个附件';
        break;
      }
      if (pendingAttachments.any((ChatAttachment existing) => existing.id == item.id)) continue;
      pendingAttachments.add(item);
    }
    _notify();
  }

  void removeAttachment(ChatAttachment attachment) {
    final int index = pendingAttachments.indexWhere(
      (ChatAttachment item) => item.id == attachment.id,
    );
    if (index < 0) return;
    pendingAttachments.removeAt(index);
    _notify();
  }

  /// 重新上传单个失败附件；成功后 chip 回到可发送态。
  Future<void> retryAttachment(ChatAttachment attachment) async {
    if (!connected || sending) return;
    final int index = pendingAttachments.indexWhere(
      (ChatAttachment item) => item.id == attachment.id,
    );
    if (index < 0) return;
    _setPending(
      index,
      attachment.copyWith(status: ChatAttachmentStatus.uploading, clearError: true),
    );
    error = null;
    _notify();
    try {
      final String ref = await _transport!.uploadAttachment(attachment);
      if (_disposed) return;
      final int latest = pendingAttachments.indexWhere(
        (ChatAttachment item) => item.id == attachment.id,
      );
      if (latest >= 0) {
        _setPending(
          latest,
          attachment.copyWith(remoteRef: ref, status: ChatAttachmentStatus.sent, clearError: true),
        );
      }
    } on Object catch (failure) {
      if (_disposed) return;
      final int latest = pendingAttachments.indexWhere(
        (ChatAttachment item) => item.id == attachment.id,
      );
      if (latest >= 0) {
        _setPending(
          latest,
          attachment.copyWith(status: ChatAttachmentStatus.failed, error: '重试失败：$failure'),
        );
      }
      error = '附件上传失败：${attachment.name}';
    }
    _notify();
  }

  void _setPending(int index, ChatAttachment attachment) {
    if (index >= 0 && index < pendingAttachments.length) {
      pendingAttachments[index] = attachment;
    }
  }

  /// 上传未完成的附件并返回带 ref 的列表；任一失败返回 null（整条不发送）。
  Future<List<ChatAttachment>?> _uploadAttachments(List<ChatAttachment> items) async {
    final List<ChatAttachment> result = List<ChatAttachment>.of(items);
    for (int index = 0; index < result.length; index++) {
      final ChatAttachment item = result[index];
      if (item.uploaded) {
        result[index] = item.copyWith(status: ChatAttachmentStatus.sent);
        continue;
      }
      result[index] = item.copyWith(status: ChatAttachmentStatus.uploading, clearError: true);
      final int pendingIndex = pendingAttachments.indexWhere(
        (ChatAttachment pending) => pending.id == item.id,
      );
      if (pendingIndex >= 0) _setPending(pendingIndex, result[index]);
      _notify();
      try {
        final String ref = await _transport!.uploadAttachment(item);
        result[index] = item.copyWith(
          remoteRef: ref,
          status: ChatAttachmentStatus.sent,
          clearError: true,
        );
        if (pendingIndex >= 0) _setPending(pendingIndex, result[index]);
        _notify();
      } on Object catch (failure) {
        result[index] = item.copyWith(status: ChatAttachmentStatus.failed, error: '上传失败：$failure');
        if (pendingIndex >= 0) _setPending(pendingIndex, result[index]);
        session.runState = SessionRunState.failed;
        session.lastError = '附件上传失败：${item.name}';
        error = session.lastError;
        _notify();
        return null;
      }
    }
    return result;
  }

  Future<void> _submit(
    String text, {
    required bool addOptimistic,
    String? reuseUserBlockId,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
  }) async {
    if (text.isEmpty && attachments.isEmpty) return;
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
    if (sending ||
        _awaitingTurn ||
        uploadingAttachments ||
        session.runState == SessionRunState.running) {
      return;
    }
    // 附件先走官方 v4 事务：任一失败整条不发送，草稿与已选附件保留可重试。
    List<ChatAttachment> uploaded = attachments;
    if (attachments.isNotEmpty) {
      sending = true;
      error = null;
      _notify();
      final List<ChatAttachment>? resolved = await _uploadAttachments(attachments);
      sending = false;
      if (resolved == null) {
        if (addOptimistic && session.draft.trim().isEmpty && text.isNotEmpty) {
          session.draft = text;
        }
        _notify();
        return;
      }
      uploaded = resolved;
    }
    final DateTime now = DateTime.now();
    _retryMergeBlock = null;
    ChatBlock? optimistic;
    if (addOptimistic) {
      // 失败/中断后再次发送同一文本 = 重新发送：复用原气泡，绝不再加一条。
      final ChatBlock? reusable = reuseUserBlockId != null
          ? _blockById(reuseUserBlockId)
          : _reusableResendBlock(text);
      if (reusable != null) {
        // 手动重发同文本且本次没选新附件：沿用原气泡上的附件引用，不能清空。
        if (uploaded.isEmpty && reusable.attachments.isNotEmpty) {
          uploaded = List<ChatAttachment>.of(reusable.attachments);
        }
        reusable
          ..text = text
          ..status = ChatBlockStatus.complete;
        reusable.attachments
          ..clear()
          ..addAll(uploaded);
        optimistic = reusable;
        _optimisticUserId = reusable.id;
      } else {
        optimistic = ChatBlock(
          id: 'local-user-${now.microsecondsSinceEpoch}',
          kind: ChatBlockKind.user,
          text: text,
          status: ChatBlockStatus.complete,
          createdAt: now,
          attachments: uploaded,
        );
        session.blocks.add(optimistic);
        _optimisticUserId = optimistic.id;
      }
      pendingAttachments.clear();
    } else {
      // 重新发送：沿用已有用户气泡，引擎回同文本 userInput 时不再追加第二条。
      _optimisticUserId = null;
      _pendingUserBlockId = reuseUserBlockId;
    }
    session.updateTitleFromFirstUser();
    if (session.title == '新会话' && text.isEmpty && uploaded.isNotEmpty) {
      session.title = uploaded.first.name;
    }
    // 普通发送成功清空草稿；resendTurn 重发原消息，保留用户未发送草稿。
    if (addOptimistic) session.draft = '';
    session.updatedAt = now;
    session.refreshPreview();
    // 发送即建立可恢复回合：冷启动（含 1s 内强杀）能识别为未完成而不是已完成。
    session.runState = SessionRunState.running;
    sending = true;
    error = null;
    // 新回合开始，上一次的失败/中断提示不再挂在输入区。
    session.lastError = null;
    // 只有首条消息才写发送意图：0.9s 强杀后只允许同一 attempt 重发一次；
    // 后续消息不参与自动重发，避免把「最近一次发送」当首条。
    final bool firstUserMessage =
        addOptimistic &&
        session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length == 1;
    final TurnIntent? intent = firstUserMessage
        ? TurnIntent(attemptId: 'att_${now.microsecondsSinceEpoch}', text: text)
        : null;
    if (intent != null) session.pendingInitialSend = intent;
    _notify();
    _scheduleSave();
    unawaited(_saveNow());
    try {
      await _transport!.sendText(text, attachments: uploaded);
      sending = false;
      _awaitingTurn = true;
      error = null;
      // 只有真正被引擎接受才标记已发出；被拒时保持 neverSent，重连才可能重发。
      if (intent != null) session.pendingInitialSend = intent.markDispatched();
      _touchUpdatedAt = true;
      _notify();
      _scheduleSave();
    } on Object catch (failure) {
      sending = false;
      _awaitingTurn = false;
      if (optimistic != null) {
        optimistic.status = ChatBlockStatus.failed;
        _optimisticUserId = null;
      }
      _pendingUserBlockId = null;
      session.runState = SessionRunState.failed;
      session.lastError = '发送失败：$failure';
      error = session.lastError;
      if (addOptimistic && session.draft.trim().isEmpty && text.isNotEmpty) {
        session.draft = text;
      }
      _saveNow();
    }
    _notify();
  }

  Future<void> stop() async {
    if (!connected || stopping) return;
    _touchUpdatedAt = true;
    stopping = true;
    error = null;
    _notify();
    try {
      await _transport!.stop();
      // 停止指令已被引擎受理，但终态帧可能丢失/延迟：给一个上限，
      // 到点仍无确认就按中断收口，绝不把「正在停止」永久挂在界面上。
      _stopWatchdog?.cancel();
      _stopWatchdog = Timer(stopTimeout, () {
        if (_disposed || !stopping) return;
        // 引擎没有回终态帧：本地收口，并把相位钉在中断，避免迟到 delta 复活。
        _enginePhase = 'completedInterrupted';
        _settleTurn(SessionRunState.interrupted, message: '已停止，已保留内容', staleReason: '回合已停止，确认已失效');
        _notify();
        _saveNow();
      });
    } on Object catch (failure) {
      stopping = false;
      error = '停止失败：$failure';
      _notify();
    }
  }

  /// 失败/中断（含 0.9s 无 assistant 行）的「重新发送」：把原用户提示作为新回合发出。
  ///
  /// 不再对 interrupted 行发 retryTurn（引擎会回 guard.actionUnavailable）；
  /// 半截 assistant 内容保留并标未完成，新回合回答另起一段。
  Future<void> resendTurn() async {
    if (turnActive || sending || retrying) return;
    final ChatBlock? block = _lastUserBlock();
    final String text = (block != null && block.text.trim().isNotEmpty)
        ? block.text
        : (session.pendingInitialSend?.text ?? '');
    final List<ChatAttachment> attachments = block?.attachments ?? const <ChatAttachment>[];
    if (text.trim().isEmpty && attachments.isEmpty) {
      error = '没有可重新发送的用户消息';
      _notify();
      return;
    }
    for (final ChatBlock item in session.blocks) {
      if (item.kind != ChatBlockKind.assistant) continue;
      if (item.status == ChatBlockStatus.streaming ||
          item.status == ChatBlockStatus.running ||
          item.status == ChatBlockStatus.interrupted) {
        item.status = ChatBlockStatus.failed;
      }
    }
    error = null;
    session.lastError = null;
    await _submit(
      text,
      addOptimistic: false,
      reuseUserBlockId: block?.id,
      attachments: attachments,
    );
  }

  Future<void> retry() async {
    if (retrying || sending || turnActive) return;
    if (!connected) {
      error = '尚未连接引擎，无法重试';
      _notify();
      return;
    }
    if (session.runState != SessionRunState.idle) {
      // 失败/中断回合引擎会拒绝 retryTurn（guard.actionUnavailable），改走重新发送。
      await resendTurn();
      return;
    }
    if (!(_transport?.canRetryTurn ?? false)) {
      error = '当前回合不可重试';
      _notify();
      return;
    }
    retrying = true;
    error = null;
    session.lastError = null;
    // ACK 之前就可能先到 assistant delta：续写目标必须在 retry 发起前确定。
    final ChatBlock? merge = _lastAssistantBlock();
    _retryMergeBlock = merge != null && merge.kind == ChatBlockKind.assistant ? merge : null;
    _notify();
    try {
      // transport 自己持有 TurnCursor；staleRevision 在传输层刷新 snapshot 后重试一次。
      // 继续只允许走 retryTurn：任何失败都不降级成 sendText 重发整条消息。
      await _transport!.retry();
      _awaitingTurn = true;
      _touchUpdatedAt = true;
    } on ChatTransportException catch (failure) {
      _retryMergeBlock = null;
      if (failure.kind == ChatTransportErrorKind.cursorUnavailable) {
        error = '该回合没有可重试的回复，请使用重新发送。';
      } else {
        error = failure.message;
      }
      session.lastError = null;
    } on Object catch (failure) {
      _retryMergeBlock = null;
      error = '继续失败：$failure';
    } finally {
      retrying = false;
      _notify();
    }
  }

  String? _lastUserText() {
    final ChatBlock? block = _lastUserBlock();
    if (block == null) return null;
    final String text = block.text.trim();
    return text.isEmpty ? null : text;
  }

  ChatBlock? _lastUserBlock() {
    for (int i = session.blocks.length - 1; i >= 0; i--) {
      final ChatBlock block = session.blocks[i];
      if (block.kind == ChatBlockKind.user) return block;
    }
    return null;
  }

  /// 文字归一化：空白折叠后比较，避免同一条提示因排版差异生成第二条气泡。
  static String _normalizeText(String text) => text.trim().replaceAll(RegExp(r'\s+'), ' ');

  /// 失败/中断后再次发送同一文本：复用最后一条未完成回合的用户气泡。
  ChatBlock? _reusableResendBlock(String text) {
    if (session.runState != SessionRunState.failed &&
        session.runState != SessionRunState.interrupted) {
      return null;
    }
    final ChatBlock? tail = _lastUserBlock();
    if (tail == null) return null;
    return _normalizeText(tail.text) == _normalizeText(text) ? tail : null;
  }

  /// 是否有官方口径的可重试目标（completed 行 + canRetry）。
  bool get canRetryTurn => _transport?.canRetryTurn ?? false;

  /// 引擎回来/重新进入 running 时清掉运输层残留提示；真实错误仍保留。
  void _clearTransportNotice() {
    final String text = session.lastError ?? '';
    if (text.contains('引擎已停止') || text.contains('连接已断开') || text.contains('引擎当前没有活跃回合')) {
      session.lastError = null;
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
      // 回执展示统一中文；提交仍用引擎原始 optionId。
      current.resolvedLabel = option.displayLabel;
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
      _readyHandled = false;
      _readyRetryTimer?.cancel();
      _readyRetryTimer = null;
      _readyRetryCount = 0;
      final bool wasActive = session.runState == SessionRunState.running || turnActive;
      _enginePhase = null;
      _settleTurn(
        wasActive ? SessionRunState.interrupted : session.runState,
        message: wasActive ? '引擎已停止，回合中断，已保留内容' : null,
        staleReason: '引擎已停止，确认已失效',
      );
      if (connection == ChatConnectionState.ready || connection == ChatConnectionState.connecting) {
        connection = ChatConnectionState.offline;
      }
      error ??= '引擎已停止，需重新启动';
      _notify();
      _saveNow();
      return;
    }
    // 引擎就绪即自动重连：无论从对话页按钮还是引擎详情弹层启动，订阅时机一致。
    // 连续 ready 只处理一次；连接失败后要等引擎离开 ready 再试，避免重试风暴。
    if (connection == ChatConnectionState.ready || connection == ChatConnectionState.connecting) {
      _readyHandled = true;
      return;
    }
    if (!_readyHandled) {
      _readyHandled = true;
      unawaited(connect());
      return;
    }
    // 引擎仍 ready 但上次连接失败：有界退避重试，避免停在 failed 等用户手点。
    _scheduleReadyRetry();
  }

  void _onClosed(int generation, Object? closeError) {
    // 旧连接的迟到 close 不得清掉新连接/新状态。
    if (_disposed || generation != _connectGeneration) return;
    _transport = null;
    connection = ChatConnectionState.offline;
    final bool wasActive = session.runState == SessionRunState.running || turnActive;
    _enginePhase = null;
    _settleTurn(
      wasActive ? SessionRunState.interrupted : session.runState,
      message: wasActive ? '引擎连接已断开，回合中断，已保留内容' : null,
      staleReason: '引擎连接已断开，确认已失效',
    );
    error = '引擎连接已断开，已保留已生成内容';
    _notify();
    _saveNow();
  }

  /// 回合收口：发送/停止/等待/重试标记一起复位，runState 以引擎终态或回落裁决为准。
  void _settleTurn(SessionRunState state, {String? message, String? staleReason, String? turnId}) {
    _stopWatchdog?.cancel();
    _stopWatchdog = null;
    sending = false;
    stopping = false;
    retrying = false;
    _awaitingTurn = false;
    session.runState = state;
    if (state == SessionRunState.interrupted || state == SessionRunState.failed) {
      // 中断/失败保留的半截内容要能看出未完成，而不是只有步数与耗时。
      // 只动本回合的摘要：历史回合的摘要保持原状态，不能一起被标成未完成。
      for (final ChatBlock block in session.blocks) {
        if (block.kind == ChatBlockKind.summary) {
          if (turnId != null && block.turnId == turnId) {
            block.status = ChatBlockStatus.failed;
          }
        } else if (block.kind == ChatBlockKind.assistant &&
            (block.status == ChatBlockStatus.streaming ||
                block.status == ChatBlockStatus.running)) {
          block.status = ChatBlockStatus.failed;
        }
      }
    }
    final String? text = message?.trim();
    if (text != null && text.isNotEmpty) session.lastError = text;
    if (staleReason != null) _staleApprovals(staleReason);

    final QueuedTurn? queued = session.queuedTurn;
    if (queued != null) {
      if (state == SessionRunState.idle && connected && engine.status.state == EngineState.ready) {
        // completed 终态才自动发送：清队列后走正常 sendText 路径（1 条用户气泡）。
        session.queuedTurn = null;
        session.draft = '';
        unawaited(_submit(queued.text, addOptimistic: true));
      } else if (state == SessionRunState.idle ||
          state == SessionRunState.interrupted ||
          state == SessionRunState.failed) {
        // interrupted/failed/stop 或引擎不可用：回填草稿，不自动发送。
        session.queuedTurn = null;
        session.draft = session.draft.trim().isEmpty
            ? queued.text
            : '${queued.text}\n${session.draft}';
        if (state != SessionRunState.idle) {
          session.lastError = '上次回合中断，排队消息未发送';
        }
        _scheduleSave();
        unawaited(_saveNow());
      }
    }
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
        final Object? logEpoch = snapshot['logEpoch'];
        if (logEpoch is String && logEpoch.trim().isNotEmpty) {
          _engineEpoch = logEpoch.trim();
        }
        timelineMarkers.clear();
        _applyUsageFromState(snapshot);
        _applyQueue(snapshot['queue']);
        if (snapshot.containsKey('availability')) _applyAvailability(snapshot['availability']);
        bool activeRow = false;
        if (window is List) {
          for (final Object? item in window) {
            if (item is! Map) continue;
            final Map<String, Object?> row = Map<String, Object?>.from(item);
            // 快照是回放：只有仍在流式中的行才算「活跃回合」，历史行不得产生观测。
            final bool rowActive = _rowIsActive(row);
            _upsertRow(row, fromTurn: rowActive);
            if (rowActive) activeRow = true;
          }
        }
        _applyCollaborationModeFrom(snapshot);
        final Object? control = snapshot['control'];
        if (control is Map) {
          _applyCollaborationModeFrom(control);
          _applyControl(Map<String, Object?>.from(control));
        }
        final Object? config = snapshot['config'];
        if (config is Map) {
          _applyCollaborationModeFrom(config);
          _applyConfig(
            Map<String, Object?>.from(config),
            fromTurn: activeRow || _enginePhase == 'running',
          );
        }
        if (snapshot.containsKey('modelTransition')) {
          // 元数据可回放；只有活跃回合同步全局观测（见 _applyModelTransition）。
          _applyModelTransition(
            snapshot['modelTransition'],
            fromTurn: activeRow || _enginePhase == 'running',
          );
        }
        // 打开旧会话（无活跃回合）不推进排序时间。
        if (activeRow) _touchUpdatedAt = true;
        _syncApprovals(snapshot['pendingInteractions']);
        _reconcileSnapshot(activeRow);
      }
    } else if (kind == 'deltas') {
      final Object? rawDeltas = frame.payload['deltas'];
      if (rawDeltas is List) {
        for (final Object? item in rawDeltas) {
          if (item is Map) {
            // 实时帧必然属于当前活跃回合。
            _touchUpdatedAt = true;
            _applyDelta(Map<String, Object?>.from(item));
          }
        }
      }
    }
    _notify();
    _scheduleSave();
  }

  static bool _rowIsActive(Map<String, Object?> row) {
    final String kind = '${row['kind'] ?? ''}';
    final String state = '${row['state'] ?? row['status'] ?? ''}';
    return switch (kind) {
      'assistantText' || 'reasoning' => state == 'streaming',
      'toolCall' => state == 'running' || state == 'inputStreaming' || state == 'pendingApproval',
      'turnHeader' => state == 'running',
      _ => false,
    };
  }

  /// 重连/重开时以引擎 snapshot 为准：没有活跃行且 control 不在 running，
  /// 本地却仍以为在执行，就回落 interrupted，绝不凭本地 turnActive 假装运行。
  void _reconcileSnapshot(bool activeRow) {
    if (sending) return;
    final bool engineActive = activeRow || _enginePhase == 'running';
    if (engineActive) {
      _awaitingTurn = false;
      return;
    }
    if (stopping || _awaitingTurn || session.runState == SessionRunState.running) {
      _settleTurn(
        SessionRunState.interrupted,
        message: '引擎当前没有活跃回合，已按中断处理，已保留内容',
        staleReason: '引擎已收口，确认已失效',
      );
    }
  }

  void _applyDelta(Map<String, Object?> delta) {
    final String op = '${delta['op'] ?? ''}';
    switch (op) {
      case 'row.appended':
      case 'row.upserted':
        final Object? row = delta['row'];
        if (row is Map) _upsertRow(Map<String, Object?>.from(row), fromTurn: true);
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
        if (!stopping && _phaseAllowsRunning) {
          if (session.runState != SessionRunState.running) {
            session.runState = SessionRunState.running;
          }
        }
      case 'row.removed':
        final int? from = delta['fromRowId'] is num ? (delta['fromRowId']! as num).toInt() : null;
        if (from != null) {
          session.blocks.removeWhere(
            (ChatBlock block) =>
                block.rowId != null && block.rowId! >= from && block.kind != ChatBlockKind.summary,
          );
          timelineMarkers.removeWhere((TimelineMarker marker) => marker.rowId >= from);
        }
      case 'state.updated':
        final Object? patch = delta['patch'];
        if (patch is Map) {
          final Map<String, Object?> map = Map<String, Object?>.from(patch);
          _applyCollaborationModeFrom(map);
          final Object? control = map['control'];
          if (control is Map) {
            _applyCollaborationModeFrom(control);
            _applyControl(Map<String, Object?>.from(control));
          }
          final Object? config = map['config'];
          if (config is Map) {
            _applyCollaborationModeFrom(config);
            final bool fromTurn =
                _enginePhase == 'running' || session.runState == SessionRunState.running;
            _applyConfig(Map<String, Object?>.from(config), fromTurn: fromTurn);
          }
          if (map.containsKey('modelTransition')) {
            // 实时 patch 属于当前活跃回合。
            _applyModelTransition(map['modelTransition'], fromTurn: true);
          }
          _applyUsageFromState(map);
          if (map.containsKey('queue')) _applyQueue(map['queue']);
          if (map.containsKey('availability')) _applyAvailability(map['availability']);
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

  void _upsertRow(Map<String, Object?> row, {required bool fromTurn}) {
    final String kind = '${row['kind'] ?? ''}';
    final int? rowId = row['rowId'] is num ? (row['rowId']! as num).toInt() : null;
    final String? entityId = row['entityId'] is String ? row['entityId']! as String : null;
    final String? turnId = row['turnId'] is String ? row['turnId']! as String : null;
    if (rowId == null) return;
    switch (kind) {
      case 'userInput':
        final String text = '${row['text'] ?? ''}';
        ChatBlock? block;
        // 重新发送优先按原块 id 归并：引擎新回合的 userInput 不能新增气泡。
        if (_pendingUserBlockId != null) {
          block = _blockById(_pendingUserBlockId!);
          _pendingUserBlockId = null;
          _optimisticUserId = null;
        }
        if (block == null && _optimisticUserId != null) {
          block = _blockById(_optimisticUserId!);
          _optimisticUserId = null;
        }
        block ??= _blockByRowId(rowId);
        if (block == null) {
          // 兜底：同文本的未完成用户消息（重新发送/草稿重发）复用，不显示两条。
          final ChatBlock? tail = _lastUserBlock();
          if (tail != null && _normalizeText(tail.text) == _normalizeText(text)) {
            block = tail;
          }
        }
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
        _observeRequestedModel(row);
        session.updateTitleFromFirstUser();
      case 'assistantText':
        final String state = '${row['state'] ?? 'complete'}';
        // 同一行已存在时无需合并，清掉标记避免影响后续回合。
        if (_retryMergeBlock != null && _blockByRowId(rowId) != null) {
          _retryMergeBlock = null;
        }
        final ChatBlock block =
            _mergeRetryAssistantRow(row, rowId: rowId) ??
            _upsertEngineBlock(
              rowId: rowId,
              kind: ChatBlockKind.assistant,
              text: '${row['text'] ?? ''}',
              status: _assistantStatus(state),
              entityId: entityId,
              turnId: turnId,
            );
        block.detail = row['model'] is String ? row['model']! as String : block.detail;
        _observeActualModel(row, sync: fromTurn);
        if (state == 'streaming') {
          _awaitingTurn = false;
          if (!stopping && _phaseAllowsRunning) {
            if (session.runState != SessionRunState.running) {
              session.runState = SessionRunState.running;
            }
          }
        }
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
      case 'timelineMarker':
        _observeTimelineMarker(row);
      case 'turnHeader':
        final String state = '${row['state'] ?? ''}';
        final String? finishedTurnId = turnId;
        switch (state) {
          case 'running':
            _awaitingTurn = false;
            _clearTransportNotice();
            if (!stopping && session.runState != SessionRunState.running) {
              session.runState = SessionRunState.running;
            }
          case 'completedSuccess':
            _settleTurn(SessionRunState.idle, staleReason: '回合已结束，确认已失效');
            _addSummary(finishedTurnId, row);
          case 'completedInterrupted':
            _settleTurn(
              SessionRunState.interrupted,
              message: '回合已中断，已保留内容',
              staleReason: '回合已停止，确认已失效',
              turnId: finishedTurnId,
            );
            _addSummary(finishedTurnId, row);
          case 'failed':
            _settleTurn(
              SessionRunState.failed,
              message: '本回合执行失败，可重试',
              staleReason: '回合已失败，确认已失效',
              turnId: finishedTurnId,
            );
            _addSummary(finishedTurnId, row);
        }
    }
  }

  /// 全局「最近实际模型」随真实回合更新，供首页/设置/模型页冷启动首帧读取。
  ///
  /// 仓库是唯一写者：只有真实回合观测才写，打开旧会话/重连快照都不写。
  String? _observationKey;

  void _syncModelObservation() {
    final TurnModel model = session.turnModel;
    // 缺字段/旧 schema 只能当消息元数据，绝不能升级成全局事实。
    if (!model.hasModel || model.needsRefresh) return;
    final bool accountEffective = (model.providerId ?? '').startsWith('account');
    // 去重只看稳定字段；observedAt 每次都新，不能参与比较。
    final String key = <Object?>[
      model.providerId,
      model.modelId,
      model.requestedProviderId,
      model.requestedModelId,
      model.registryFallback,
      model.selectionSource.name,
      accountEffective,
      _engineEpoch,
    ].join('|');
    if (key == _observationKey) return;
    _observationKey = key;
    unawaited(repository.saveModelObservation(model.toObservation()));
  }

  /// 引擎把真实回合生效的 provider/model 放在 snapshot.config。
  /// 只有回合真的在跑（[fromTurn]）才算一次观测，避免打开旧会话改全局模型。
  void _applyConfig(Map<String, Object?> config, {required bool fromTurn}) {
    final Object? provider = config['provider'];
    final Object? model = config['model'];
    if (provider is String && provider.trim().isNotEmpty) {
      session.turnModel = session.turnModel.copyWith(providerId: provider.trim());
    }
    if (model is String && model.trim().isNotEmpty) {
      session.turnModel = session.turnModel.copyWith(modelId: model.trim());
    }
    // config.modelSelection 描述的是引擎实际生效的模型，不是回合的「请求来源」，
    // 不喂给 _observeRequestedModel，避免把账号回退误判成用户显式选择 BYOK。
    final String actualProvider =
        (provider is String ? provider : session.turnModel.providerId) ?? '';
    final String requestedProvider = (session.turnModel.requestedProviderId ?? '').trim();
    if (actualProvider.startsWith('byok')) {
      final bool explicitByok = requestedProvider.startsWith('byok');
      final bool requestedAccount = requestedProvider.startsWith('account');
      // 旧回合/缺字段的 config 不能把已有的显式选择降级成回退；
      // 只有「本回合确实请求了账号默认」才是新的回退事实。
      final bool lockedUserSelection =
          session.turnModel.selectionSource == ModelSelectionSource.userSelected &&
          !requestedAccount;
      if (!lockedUserSelection) {
        session.turnModel = session.turnModel.copyWith(
          registryFallback: !explicitByok,
          selectionSource: explicitByok
              ? ModelSelectionSource.userSelected
              : ModelSelectionSource.fallback,
        );
      }
    } else if (actualProvider.startsWith('account')) {
      session.turnModel = session.turnModel.copyWith(
        registryFallback: false,
        selectionSource: ModelSelectionSource.accountDefault,
      );
    }
    if (fromTurn) _syncModelObservation();
  }

  /// registryFallback 是引擎明确报告的静默回退：from=请求的账号模型，to=实际生效模型。
  void _applyModelTransition(Object? raw, {required bool fromTurn}) {
    if (raw is! Map) {
      session.turnModel = session.turnModel.copyWith(registryFallback: false);
      return;
    }
    final Map<String, Object?> transition = Map<String, Object?>.from(raw);
    final Object? to = transition['to'];
    if (to is Map) {
      final Object? provider = to['provider'];
      final Object? model = to['model'];
      if (provider is String && provider.trim().isNotEmpty) {
        session.turnModel = session.turnModel.copyWith(providerId: provider.trim());
      }
      if (model is String && model.trim().isNotEmpty) {
        session.turnModel = session.turnModel.copyWith(modelId: model.trim());
      }
    }
    final Object? from = transition['from'];
    if (from is Map) {
      final Object? provider = from['provider'];
      final Object? model = from['model'];
      if (provider is String && provider.trim().isNotEmpty) {
        session.turnModel = session.turnModel.copyWith(requestedProviderId: provider.trim());
      }
      if (model is String && model.trim().isNotEmpty) {
        session.turnModel = session.turnModel.copyWith(requestedModelId: model.trim());
      }
    }
    final String origin = '${transition['origin'] ?? ''}'.toLowerCase();
    final bool registryFallback = origin.contains('registryfallback');
    final String toProvider = to is Map ? '${to['provider'] ?? ''}' : '';
    final String fromProvider = from is Map ? '${from['provider'] ?? ''}' : '';
    final bool accountToByok = fromProvider.startsWith('account') && toProvider.startsWith('byok');
    final bool userSelection = origin.contains('userselection') || origin.contains('user');
    // 旧回合（from 仍是 BYOK）的 transition 不得覆盖用户当前显式选择。
    final bool lockedUserSelection =
        session.turnModel.selectionSource == ModelSelectionSource.userSelected &&
        fromProvider.startsWith('byok') &&
        !accountToByok;
    if (!lockedUserSelection) {
      session.turnModel = session.turnModel.copyWith(
        registryFallback: registryFallback || accountToByok,
        selectionSource: registryFallback || accountToByok
            ? ModelSelectionSource.fallback
            : userSelection
            ? ModelSelectionSource.userSelected
            : session.turnModel.selectionSource,
      );
    }
    if (fromTurn) _syncModelObservation();
  }

  /// userInput 行携带该回合提交时请求的 provider/model，用于识别静默回退。
  ///
  /// 账号权益失效后引擎上报的 `modelSelection` 会是「实际生效」的 BYOK，
  /// 不能据此推断用户显式选择了 BYOK（否则会落盘 userSelected 观测并清掉回退提示）。
  void _observeRequestedModel(Map<String, Object?> row) {
    final Object? selection = row['modelSelection'];
    if (selection is! Map) return;
    final Object? provider = selection['providerId'];
    final Object? model = selection['modelId'];
    final String providerText = provider is String ? provider.trim() : '';
    final bool trusted =
        providerText.startsWith('account') ||
        (providerText.startsWith('byok') &&
            session.turnModel.selectionSource == ModelSelectionSource.userSelected);
    if (!trusted) return;
    if (session.turnModel.requestedProviderId == null && providerText.isNotEmpty) {
      session.turnModel = session.turnModel.copyWith(requestedProviderId: providerText);
    }
    if (session.turnModel.requestedModelId == null && model is String && model.trim().isNotEmpty) {
      session.turnModel = session.turnModel.copyWith(requestedModelId: model.trim());
    }
  }

  /// assistantText 行是旧协议的模型兜底；config/modelTransition 到达后不再覆盖权威值。
  void _observeActualModel(Map<String, Object?> row, {required bool sync}) {
    final Object? model = row['model'];
    if (session.turnModel.modelId == null && model is String && model.trim().isNotEmpty) {
      session.turnModel = session.turnModel.copyWith(modelId: model.trim());
    }
    final Object? provider = row['providerId'];
    if (session.turnModel.providerId == null && provider is String && provider.trim().isNotEmpty) {
      session.turnModel = session.turnModel.copyWith(providerId: provider.trim());
    }
    // 历史行只补本会话消息元数据；只有活跃回合同步到全局观测。
    if (sync) _syncModelObservation();
  }

  /// 继续成功后的首帧若换了新 rowId：沿用原来那段 assistant 块，不新增第二段。
  ChatBlock? _mergeRetryAssistantRow(Map<String, Object?> row, {required int rowId}) {
    final ChatBlock? merge = _retryMergeBlock;
    if (merge == null || _blockByRowId(rowId) != null) return null;
    if (merge.kind != ChatBlockKind.assistant) return null;
    // 协议假设：assistant 行文本是「累计快照」或「已有内容的后缀」，不是需要拼接的碎片。
    // 因此已有内容包含新文本（重复/更短前缀）时保留更长的旧文本，绝不截断；
    // 新文本是旧文本的扩展则整体替换；两者无关则视为全新回答，替换旧半截。
    final String incoming = '${row['text'] ?? ''}';
    final String existing = merge.text;
    final bool contained =
        incoming.isEmpty ||
        incoming == existing ||
        existing.startsWith(incoming) ||
        existing.endsWith(incoming);
    if (!contained) merge.text = incoming;
    merge
      ..rowId = rowId
      ..entityId = row['entityId'] is String ? row['entityId']! as String : merge.entityId
      ..turnId = row['turnId'] is String ? row['turnId']! as String : merge.turnId
      ..status = _assistantStatus('${row['state'] ?? 'complete'}');
    final Object? model = row['model'];
    if (model is String && model.trim().isNotEmpty) merge.detail = model;
    _retryMergeBlock = null;
    _observeActualModel(row, sync: true);
    if ('${row['state'] ?? ''}' == 'streaming') {
      _awaitingTurn = false;
      if (!stopping && _phaseAllowsRunning) session.runState = SessionRunState.running;
    }
    return merge;
  }

  ChatBlock? _lastAssistantBlock() {
    for (int index = session.blocks.length - 1; index >= 0; index--) {
      if (session.blocks[index].kind == ChatBlockKind.assistant) return session.blocks[index];
    }
    return null;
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
        status:
            session.runState == SessionRunState.interrupted ||
                session.runState == SessionRunState.failed
            ? ChatBlockStatus.failed
            : ChatBlockStatus.complete,
        turnId: turnId,
        stepCount: steps,
        durationMs: activeMs,
        outputTokens: tokens,
        text: '',
      ),
    );
    // 回合结束帧带 fileChanges 摘要：同一轮事件循环只给最后一个回合补 diff。
    _queueTurnDiff(turnId, row);
  }

  void _queueTurnDiff(String turnId, Map<String, Object?> row) {
    _pendingDiffRows[turnId] = row;
    if (_diffFlushScheduled) return;
    _diffFlushScheduled = true;
    scheduleMicrotask(() {
      _diffFlushScheduled = false;
      if (_disposed || _pendingDiffRows.isEmpty) return;
      final MapEntry<String, Map<String, Object?>> last = _pendingDiffRows.entries.last;
      _pendingDiffRows.clear();
      unawaited(_loadTurnDiff(last.key, last.value));
    });
  }

  /// 优先官方 `conversationFileChangesV4`（RPC 授权读）；RPC 不可用或 `fileChanges` 缺失时，
  /// 从本回合工具行 edit / write / patch 结果文本回退生成统一 diff，无改动不生成空卡。
  /// 失败只丢这张改动卡，不影响消息流与回合终态（改动是增强信息，不是主链路）。
  Future<void> _loadTurnDiff(String turnId, Map<String, Object?> row) async {
    if (_disposed) return;
    final String id = 'diff-$turnId';
    if (session.blocks.any((ChatBlock block) => block.id == id)) return;

    final Object? fileChanges = row['fileChanges'];
    final bool hasFileChanges =
        fileChanges is Map && !(fileChanges['files'] is num && (fileChanges['files']! as num) <= 0);
    final int? rowId = row['rowId'] is num ? (row['rowId']! as num).toInt() : null;
    final String? entityId = row['entityId'] is String ? (row['entityId']! as String).trim() : null;
    final ChatTransport? transport = _transport;

    ChatDiff? diff;
    if (hasFileChanges &&
        rowId != null &&
        entityId != null &&
        entityId.isNotEmpty &&
        transport != null) {
      try {
        diff = await transport.loadTurnDiff(rowId: rowId, entityId: entityId);
      } on Object {
        // 引擎不支持/快照已换代：保留回合内容，走工具行回退。
      }
    }

    if ((diff == null || diff.isEmpty) && !_disposed) {
      final List<Map<String, String>> toolResults = _toolResultsForTurn(turnId);
      if (toolResults.isNotEmpty) {
        diff = diffFromToolResults(toolResults);
      }
    }

    if (_disposed || diff == null || diff.isEmpty) return;
    if (session.blocks.any((ChatBlock block) => block.id == id)) return;
    session.blocks.add(
      ChatBlock(
        id: id,
        kind: ChatBlockKind.diff,
        turnId: turnId,
        createdAt: DateTime.now(),
        diff: diff,
      ),
    );
    _notify();
    unawaited(_saveNow());
  }

  /// 收集本回合文件改动工具行（edit / write / patch / replace / apply）的路径与结果文本，
  /// 供 diff 回退使用；非文件改动工具不收集。
  List<Map<String, String>> _toolResultsForTurn(String turnId) {
    const List<String> fileKeywords = <String>['edit', 'write', 'patch', 'replace', 'apply'];
    final List<Map<String, String>> results = <Map<String, String>>[];
    for (final ChatBlock block in session.blocks) {
      if (block.kind != ChatBlockKind.tool || block.turnId != turnId) continue;
      final String title = (block.title ?? '').trim().toLowerCase();
      if (!fileKeywords.any((String keyword) => title.contains(keyword))) continue;
      final String path = (block.detail ?? '').trim();
      final String text = block.text.trim();
      if (path.isEmpty && text.isEmpty) continue;
      results.add(<String, String>{
        'path': path.isNotEmpty ? path : title,
        'text': text.isNotEmpty ? text : path,
      });
    }
    return results;
  }

  void _applyControl(Map<String, Object?> control) {
    final String phase = '${control['phase'] ?? ''}';
    if (phase.isNotEmpty) _enginePhase = phase;
    switch (phase) {
      case 'draft':
      case 'prewarming':
      case 'idle':
        // draft/prewarming 只表示会话可接收输入，不是活跃回合；本地还在 running
        // 说明引擎侧回合已经收口，按中断回落，不继续显示「执行中」。
        if (stopping || session.runState == SessionRunState.running) {
          _settleTurn(
            SessionRunState.interrupted,
            message: '引擎当前没有活跃回合，已按中断处理，已保留内容',
            staleReason: '引擎已收口，确认已失效',
          );
        }
      case 'running':
        _clearTransportNotice();
        if (!stopping && session.runState != SessionRunState.running) {
          session.runState = SessionRunState.running;
        }
        _awaitingTurn = false;
      case 'completedSuccess':
        _settleTurn(SessionRunState.idle, staleReason: '回合已结束，确认已失效');
      case 'completedInterrupted':
        _settleTurn(
          SessionRunState.interrupted,
          message: (session.lastError ?? '').trim().isEmpty ? '回合已中断，已保留内容' : null,
          staleReason: '回合已停止，确认已失效',
        );
      case 'error':
        _settleTurn(SessionRunState.failed, staleReason: '回合已失败，确认已失效');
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
      // 回合已收口（完成/中断/失败/空闲）后到达的审批不能回到待处理。
      final bool turnEnded = session.runState != SessionRunState.running;
      approvals.add(
        ChatApproval(
          interactionId: id,
          toolName: '${payload['toolName'] ?? '工具'}',
          summary: localizeApprovalSummary('${payload['summary'] ?? ''}'),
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
    // 打开旧会话只落盘未读等无内容变化，不推进 updatedAt（避免列表重排）。
    if (_touchUpdatedAt) {
      session.updatedAt = DateTime.now();
      _touchUpdatedAt = false;
    }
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
    _stopWatchdog?.cancel();
    _readyRetryTimer?.cancel();
    _compactNoticeTimer?.cancel();
    session.refreshPreview();
    unawaited(repository.save(session));
    _disposed = true;
    unawaited(_engineSub?.cancel());
    final ChatTransport? transport = _transport;
    if (transport != null) {
      // 关闭失败不能变成未处理异常（旧连接可能已坏）。
      unawaited(transport.close().catchError((Object _) {}));
    }
    super.dispose();
  }
}
