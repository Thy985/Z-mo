import 'package:flutter/foundation.dart';

import '../../core/model/effective_model.dart';
import '../../core/model/model_observation.dart';
import '../attachment/attachment_models.dart';
import 'chat_diff.dart';
import 'session_summary.dart';

/// 对话块类型：用户、助手正文、思考、工具行、完成摘要、回合改动、错误。
enum ChatBlockKind { user, assistant, reasoning, tool, summary, diff, error }

/// 块的引擎/本地状态，持久化为字符串，未知值回落 [ChatBlockStatus.complete]。
enum ChatBlockStatus { streaming, complete, running, success, failed, interrupted, cancelled }

/// 一条可持久化的对话消息块。
///
/// [rowId]/[entityId] 来自引擎 v4 conversation row；本地乐观用户消息在引擎回帧前
/// 没有 rowId，收到同文本的 userInput 行后会补上，避免重复气泡。
class ChatBlock {
  ChatBlock({
    required this.id,
    required this.kind,
    this.text = '',
    this.status = ChatBlockStatus.complete,
    this.rowId,
    this.entityId,
    this.turnId,
    this.title,
    this.detail,
    this.durationMs,
    this.outputTokens,
    this.stepCount,
    this.collapsed = true,
    this.createdAt,
    List<ChatAttachment>? attachments,
    this.diff,
  }) : attachments = attachments ?? <ChatAttachment>[];

  final String id;
  final ChatBlockKind kind;
  String text;
  ChatBlockStatus status;
  int? rowId;
  String? entityId;
  String? turnId;
  String? title;
  String? detail;
  int? durationMs;
  int? outputTokens;
  int? stepCount;
  bool collapsed;
  DateTime? createdAt;

  /// 用户消息携带的附件元数据；文件内容只在私有副本里，不进 JSON。
  final List<ChatAttachment> attachments;

  /// 回合改动的可读 diff；只有 diff 块使用。
  ChatDiff? diff;

  bool get isStreaming => status == ChatBlockStatus.streaming;

  Map<String, Object?> toMap() => <String, Object?>{
    'id': id,
    'kind': kind.name,
    'text': text,
    'status': status.name,
    if (rowId != null) 'rowId': rowId,
    if (entityId != null) 'entityId': entityId,
    if (turnId != null) 'turnId': turnId,
    if (title != null) 'title': title,
    if (detail != null) 'detail': detail,
    if (durationMs != null) 'durationMs': durationMs,
    if (outputTokens != null) 'outputTokens': outputTokens,
    if (stepCount != null) 'stepCount': stepCount,
    'collapsed': collapsed,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    if (attachments.isNotEmpty)
      'attachments': attachments.map((ChatAttachment item) => item.toMap()).toList(),
    if (diff != null) 'diff': diff!.toMap(),
  };

  static ChatBlock? fromMap(Map<Object?, Object?> map) {
    final String id = '${map['id'] ?? ''}';
    if (id.isEmpty) return null;
    final ChatBlockKind kind = ChatBlockKind.values.firstWhere(
      (ChatBlockKind value) => value.name == '${map['kind']}',
      orElse: () => ChatBlockKind.assistant,
    );
    final ChatBlockStatus status = ChatBlockStatus.values.firstWhere(
      (ChatBlockStatus value) => value.name == '${map['status']}',
      orElse: () => ChatBlockStatus.complete,
    );
    final Object? rawCreated = map['createdAt'];
    final List<ChatAttachment> attachments = <ChatAttachment>[];
    final Object? rawAttachments = map['attachments'];
    if (rawAttachments is List) {
      for (final Object? item in rawAttachments) {
        if (item is! Map) continue;
        final ChatAttachment? attachment = ChatAttachment.fromMap(Map<Object?, Object?>.from(item));
        if (attachment != null) attachments.add(attachment);
      }
    }
    final Object? rawDiff = map['diff'];
    return ChatBlock(
      id: id,
      kind: kind,
      text: '${map['text'] ?? ''}',
      status: status,
      rowId: map['rowId'] is num ? (map['rowId']! as num).toInt() : null,
      entityId: map['entityId'] is String ? map['entityId']! as String : null,
      turnId: map['turnId'] is String ? map['turnId']! as String : null,
      title: map['title'] is String ? map['title']! as String : null,
      detail: map['detail'] is String ? map['detail']! as String : null,
      durationMs: map['durationMs'] is num ? (map['durationMs']! as num).toInt() : null,
      outputTokens: map['outputTokens'] is num ? (map['outputTokens']! as num).toInt() : null,
      stepCount: map['stepCount'] is num ? (map['stepCount']! as num).toInt() : null,
      collapsed: map['collapsed'] != false,
      createdAt: rawCreated is String ? DateTime.tryParse(rawCreated) : null,
      attachments: attachments,
      diff: rawDiff is Map ? ChatDiff.fromMap(Map<Object?, Object?>.from(rawDiff)) : null,
    );
  }
}

/// 单个回合的模型元数据：只作消息元数据，不参与全局模型裁决与顶部提示。
@immutable
class TurnModel {
  const TurnModel({
    this.providerId,
    this.modelId,
    this.requestedProviderId,
    this.requestedModelId,
    this.registryFallback = false,
    this.selectionSource = ModelSelectionSource.unknown,
    this.needsRefresh = false,
  });

  /// 旧记录缺模型字段：标记 unknown/needsRefresh，不默认 false、不默认账号模型。
  static const TurnModel unknown = TurnModel(needsRefresh: true);

  final String? providerId;
  final String? modelId;

  /// 该回合提交时请求的 Provider/模型；与 [modelId] 不一致即说明发生了回退。
  final String? requestedProviderId;
  final String? requestedModelId;

  /// 引擎在 snapshot/modelTransition 里明确报告的 registryFallback。
  final bool registryFallback;

  /// 选择来源：只有 userSelected（模型页显式选 BYOK）才清除回退提示。
  final ModelSelectionSource selectionSource;

  /// 缺字段/旧 schema，需要按当前账号与 registry 重新裁决。
  final bool needsRefresh;

  bool get hasModel => (modelId ?? '').trim().isNotEmpty;

  bool get fallbackDetected {
    if (registryFallback) return true;
    final String? actual = modelId?.trim();
    final String? requested = requestedProviderId?.trim();
    final String? requestedModel = requestedModelId?.trim();
    if (actual == null || actual.isEmpty) return false;
    if (requested == null || requested.isEmpty) return false;
    if (!requested.startsWith('account')) return false;
    return requestedModel != null && requestedModel.isNotEmpty && requestedModel != actual;
  }

  TurnModel copyWith({
    String? providerId,
    String? modelId,
    String? requestedProviderId,
    String? requestedModelId,
    bool? registryFallback,
    ModelSelectionSource? selectionSource,
    bool? needsRefresh,
  }) => TurnModel(
    providerId: providerId ?? this.providerId,
    modelId: modelId ?? this.modelId,
    requestedProviderId: requestedProviderId ?? this.requestedProviderId,
    requestedModelId: requestedModelId ?? this.requestedModelId,
    registryFallback: registryFallback ?? this.registryFallback,
    selectionSource: selectionSource ?? this.selectionSource,
    needsRefresh: needsRefresh ?? this.needsRefresh,
  );

  /// 转成全局观测；只有真实回合才能写，仓库是唯一写者。
  ModelObservation toObservation({DateTime? observedAt}) => ModelObservation(
    providerId: providerId,
    modelId: modelId,
    requestedProviderId: requestedProviderId,
    requestedModelId: requestedModelId,
    registryFallback: registryFallback,
    selectionSource: selectionSource,
    observedAt: observedAt ?? DateTime.now(),
    needsRefresh: needsRefresh || !hasModel,
  );

  Map<String, Object?> toMap() => <String, Object?>{
    if (providerId != null) 'providerId': providerId,
    if (modelId != null) 'modelId': modelId,
    if (requestedProviderId != null) 'requestedProviderId': requestedProviderId,
    if (requestedModelId != null) 'requestedModelId': requestedModelId,
    if (registryFallback) 'registryFallback': true,
    if (selectionSource != ModelSelectionSource.unknown) 'selectionSource': selectionSource.name,
    if (needsRefresh) 'needsRefresh': true,
  };

  static TurnModel? fromMap(Map<Object?, Object?> map) {
    final TurnModel model = TurnModel(
      providerId: _text(map['providerId']),
      modelId: _text(map['modelId']),
      requestedProviderId: _text(map['requestedProviderId']),
      requestedModelId: _text(map['requestedModelId']),
      registryFallback: map['registryFallback'] == true,
      selectionSource: ModelSelectionSource.values.firstWhere(
        (ModelSelectionSource source) => source.name == '${map['selectionSource'] ?? ''}',
        orElse: () => ModelSelectionSource.unknown,
      ),
      needsRefresh: map['needsRefresh'] == true,
    );
    return model.toMap().isEmpty ? null : model;
  }

  static String? _text(Object? value) {
    final String text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  @override
  bool operator ==(Object other) =>
      other is TurnModel &&
      other.providerId == providerId &&
      other.modelId == modelId &&
      other.requestedProviderId == requestedProviderId &&
      other.requestedModelId == requestedModelId &&
      other.registryFallback == registryFallback &&
      other.selectionSource == selectionSource &&
      other.needsRefresh == needsRefresh;

  @override
  int get hashCode => Object.hash(
    providerId,
    modelId,
    requestedProviderId,
    requestedModelId,
    registryFallback,
    selectionSource,
    needsRefresh,
  );
}

/// 首条消息的发送意图：只有「从未发出」的同一 [attemptId] 才允许自动重发一次。
@immutable
class TurnIntent {
  const TurnIntent({required this.attemptId, required this.text, this.dispatched = false});

  final String attemptId;
  final String text;

  /// 是否已真正发往引擎；已发出后重连/重启都不得再自动发送。
  final bool dispatched;

  bool get neverSent => !dispatched;

  TurnIntent markDispatched() => TurnIntent(attemptId: attemptId, text: text, dispatched: true);

  Map<String, Object?> toMap() => <String, Object?>{
    'attemptId': attemptId,
    'text': text,
    if (dispatched) 'dispatched': true,
  };

  static TurnIntent? fromMap(Map<Object?, Object?> map) {
    final String attemptId = '${map['attemptId'] ?? ''}'.trim();
    final String text = '${map['text'] ?? ''}';
    if (attemptId.isEmpty || text.trim().isEmpty) return null;
    return TurnIntent(attemptId: attemptId, text: text, dispatched: map['dispatched'] == true);
  }

  @override
  bool operator ==(Object other) =>
      other is TurnIntent &&
      other.attemptId == attemptId &&
      other.text == text &&
      other.dispatched == dispatched;

  @override
  int get hashCode => Object.hash(attemptId, text, dispatched);
}

/// 从当前生效模型构造新会话的回合元数据。
///
/// 回退态下 requested 仍记账号默认并显式标记 fallback，避免后续被判成
/// 「用户主动选择 BYOK」；账号真正生效时只记账号默认请求。
TurnModel sessionTurnModelFor(EffectiveModel model) {
  if (model.fallback && model.accountSignedIn) {
    return TurnModel(
      requestedProviderId: model.accountProviderId,
      requestedModelId: model.accountDefaultModelId,
      registryFallback: true,
      selectionSource: ModelSelectionSource.fallback,
    );
  }
  if (model.source == ModelSource.byok &&
      model.selectionSource == ModelSelectionSource.userSelected) {
    // 只有用户显式保存过 BYOK 才写 userSelected；未登录/无观测的 BYOK 不能这么推断。
    return TurnModel(
      requestedProviderId: model.providerId,
      requestedModelId: model.modelId,
      selectionSource: ModelSelectionSource.userSelected,
    );
  }
  if (model.source == ModelSource.byok) {
    // 未登录或没有可信观测：记录实际 BYOK，但来源只能是 unknown。
    return TurnModel(
      requestedProviderId: model.providerId,
      requestedModelId: model.modelId,
      selectionSource: ModelSelectionSource.unknown,
    );
  }
  if (model.source == ModelSource.account && model.accountDefaultModelId != null) {
    return TurnModel(
      requestedProviderId: model.accountProviderId,
      requestedModelId: model.accountDefaultModelId,
      selectionSource: ModelSelectionSource.accountDefault,
    );
  }
  return const TurnModel();
}

/// 运行中排队的单条文本消息（队列深度 1，替换式；仅文本）。
@immutable
class QueuedTurn {
  const QueuedTurn({required this.text, required this.createdAt});

  final String text;

  /// ISO8601 字符串，随会话 JSON 持久化。
  final String createdAt;

  Map<String, Object?> toMap() => <String, Object?>{'text': text, 'createdAt': createdAt};

  static QueuedTurn? fromMap(Map<Object?, Object?> map) {
    final String text = '${map['text'] ?? ''}';
    if (text.trim().isEmpty) return null;
    final String createdAt = '${map['createdAt'] ?? ''}'.trim();
    return QueuedTurn(
      text: text,
      createdAt: createdAt.isEmpty ? DateTime.now().toIso8601String() : createdAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is QueuedTurn && other.text == text && other.createdAt == createdAt;

  @override
  int get hashCode => Object.hash(text, createdAt);
}

/// 一条本地会话：标题、消息块、草稿、回合状态、未读与最后预览。
class ChatSession {
  ChatSession({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    this.engineSessionId = '',
    this.title = '新会话',
    List<ChatBlock>? blocks,
    this.draft = '',
    this.runState = SessionRunState.idle,
    this.unread = false,
    this.lastPreview = '',
    this.lastError,
    this.pendingApprovals = 0,
    this.turnModel = const TurnModel(),
    this.pendingInitialSend,
    this.pinned = false,
    this.archivedAt,
    this.titleLocked = false,
    this.queuedTurn,
    this.workspace,
  }) : blocks = blocks ?? <ChatBlock>[];

  final String id;

  /// 引擎侧会话 id；首次连接后由 transport 写入并持久化。
  String engineSessionId;
  String title;
  DateTime createdAt;
  DateTime updatedAt;
  List<ChatBlock> blocks;
  String draft;
  SessionRunState runState;
  bool unread;
  String lastPreview;
  String? lastError;

  /// 待审批数（由 ChatController 写入，供列表状态使用；审批本身不持久化）。
  int pendingApprovals;

  /// 单回合模型元数据：只用于消息元数据，不再用于顶部提示与首页模型行。
  TurnModel turnModel;

  /// 首条消息的发送意图（持久化）；只有从未发出的同一 attempt 才自动重发一次。
  TurnIntent? pendingInitialSend;

  /// 会话管理字段（schema v4，可选，缺省即默认值）。
  bool pinned;
  String? archivedAt;
  bool titleLocked;
  QueuedTurn? queuedTurn;

  /// 创建会话时所在工作区名（schema v5，可选）；旧会话/读取失败为 null（未记录）。
  /// 只存工作区名（如 default / 自建名），不存绝对路径；创建后不再改写。
  String? workspace;

  bool get archived => archivedAt != null;

  /// 真实回合实际使用的 Provider/模型（来自 [turnModel]，只读视图）。
  String? get actualProviderId => turnModel.providerId;
  String? get actualModelId => turnModel.modelId;
  String? get requestedProviderId => turnModel.requestedProviderId;
  String? get requestedModelId => turnModel.requestedModelId;
  bool get registryFallback => turnModel.registryFallback;

  /// 有真实回合元数据时才谈「本回合模型」，否则界面不得冒充。
  bool get hasObservedModel => turnModel.hasModel;

  /// 请求的是账号模型却实际跑在别的 Provider 上：本回合发生了回退。
  bool get modelFallbackDetected => turnModel.fallbackDetected;

  ChatSession copy({bool deep = true}) => ChatSession(
    id: id,
    engineSessionId: engineSessionId,
    title: title,
    createdAt: createdAt,
    updatedAt: updatedAt,
    blocks: deep
        ? blocks.map((ChatBlock block) => ChatBlock.fromMap(block.toMap())!).toList()
        : blocks,
    draft: draft,
    runState: runState,
    unread: unread,
    lastPreview: lastPreview,
    lastError: lastError,
    pendingApprovals: pendingApprovals,
    turnModel: turnModel,
    pendingInitialSend: pendingInitialSend,
    pinned: pinned,
    archivedAt: archivedAt,
    titleLocked: titleLocked,
    queuedTurn: queuedTurn,
    workspace: workspace,
  );

  /// 冷启动时进程已离开：running/pending 以及仍标流式/运行中的块统一回落
  /// interrupted，首页与对话页读到同一份状态，不伪造还在跑。
  void normalizeAfterLoad() {
    bool streamingText = false;
    for (final ChatBlock block in blocks) {
      if (block.status == ChatBlockStatus.streaming) {
        block.status = ChatBlockStatus.interrupted;
        streamingText = true;
      } else if (block.status == ChatBlockStatus.running) {
        // 已完成/失败的回合里残留的运行中工具行不再代表还在跑。
        block.status = runState == SessionRunState.failed
            ? ChatBlockStatus.failed
            : ChatBlockStatus.cancelled;
      }
    }
    final bool hasUser = firstUserText != null;
    final bool hasAssistantContent = blocks.any(
      (ChatBlock block) =>
          (block.kind == ChatBlockKind.assistant || block.kind == ChatBlockKind.reasoning) &&
          block.text.trim().isNotEmpty,
    );
    // 极早期强杀：只有用户消息、没有任何助手内容 = 发送未完成，可继续。
    final String unfinished = '上次发送未完成，可继续';
    if (runState == SessionRunState.running || runState == SessionRunState.pending) {
      runState = SessionRunState.interrupted;
      lastError = hasAssistantContent ? (lastError ?? '上次运行中断，已保留内容') : unfinished;
    } else if (runState == SessionRunState.idle && hasUser && !hasAssistantContent) {
      runState = SessionRunState.interrupted;
      lastError ??= unfinished;
    } else if (runState == SessionRunState.idle && streamingText) {
      runState = SessionRunState.interrupted;
      lastError ??= '上次运行中断，已保留内容';
    }
    // 冷启动恢复的排队消息绝不自动发送：保守回填草稿，交给用户确认。
    final QueuedTurn? queued = queuedTurn;
    if (queued != null) {
      final String pending = queued.text;
      if (pending.trim().isNotEmpty) {
        draft = draft.trim().isEmpty ? pending : '$pending\n$draft';
      }
      queuedTurn = null;
    }
    pendingApprovals = 0;
  }

  SessionSummary toSummary() {
    SessionRunState summaryState = pendingApprovals > 0 ? SessionRunState.pending : runState;
    if (summaryState == SessionRunState.interrupted || summaryState == SessionRunState.failed) {
      for (int i = blocks.length - 1; i >= 0; i--) {
        final ChatBlock block = blocks[i];
        if (block.kind == ChatBlockKind.summary) {
          if (block.status == ChatBlockStatus.complete) summaryState = SessionRunState.idle;
          break;
        }
      }
    }
    return SessionSummary(
      id: id,
      title: title,
      updatedAt: updatedAt,
      preview: sanitizeSessionPreview(lastPreview),
      state: summaryState,
      unread: unread,
      pinned: pinned,
      archivedAt: archivedAt,
      hasDraft: draft.trim().isNotEmpty,
      workspace: workspace,
    );
  }

  String? get firstUserText {
    for (final ChatBlock block in blocks) {
      if (block.kind == ChatBlockKind.user && block.text.trim().isNotEmpty) {
        return block.text.trim();
      }
    }
    return null;
  }

  /// 本会话所有附件元数据（冷启动清理时作为“被引用”集合）。
  Iterable<ChatAttachment> get attachments sync* {
    for (final ChatBlock block in blocks) {
      yield* block.attachments;
    }
  }

  void refreshPreview() {
    // 预览只取助手第一句人话（脱敏）；没有正文就只显示状态，不露命令/草稿。
    for (int i = blocks.length - 1; i >= 0; i--) {
      final ChatBlock block = blocks[i];
      if (block.kind != ChatBlockKind.assistant) continue;
      final String? text = sanitizeSessionPreview(block.text);
      if (text != null && text.isNotEmpty) {
        lastPreview = text;
        return;
      }
    }
    lastPreview = '';
  }

  void updateTitleFromFirstUser() {
    if (titleLocked) return;
    final String? text = firstUserText;
    if (text == null || text.isEmpty) return;
    title = text.length > 24 ? text.substring(0, 24) : text;
  }

  Map<String, Object?> toMap() => <String, Object?>{
    'id': id,
    'engineSessionId': engineSessionId,
    'title': title,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'blocks': blocks.map((ChatBlock block) => block.toMap()).toList(),
    'draft': draft,
    'runState': runState.name,
    'unread': unread,
    'lastPreview': lastPreview,
    if (lastError != null) 'lastError': lastError,
    'pendingApprovals': pendingApprovals,
    if (turnModel.toMap().isNotEmpty) 'turnModel': turnModel.toMap(),
    if (pendingInitialSend != null) 'pendingInitialSend': pendingInitialSend!.toMap(),
    if (pinned) 'pinned': true,
    if (archivedAt != null) 'archivedAt': archivedAt,
    if (titleLocked) 'titleLocked': true,
    if (queuedTurn != null) 'queuedTurn': queuedTurn!.toMap(),
    if (workspace != null) 'workspace': workspace,
  };

  static ChatSession? fromMap(Map<Object?, Object?> map) {
    final String id = '${map['id'] ?? ''}';
    if (id.isEmpty) return null;
    final DateTime now = DateTime.now();
    final List<ChatBlock> blocks = <ChatBlock>[];
    final Object? rawBlocks = map['blocks'];
    if (rawBlocks is List) {
      for (final Object? item in rawBlocks) {
        if (item is! Map) continue;
        final ChatBlock? block = ChatBlock.fromMap(Map<Object?, Object?>.from(item));
        if (block != null) blocks.add(block);
      }
    }
    final SessionRunState runState = SessionRunState.values.firstWhere(
      (SessionRunState value) => value.name == '${map['runState']}',
      orElse: () => SessionRunState.idle,
    );
    final Object? rawTurnModel = map['turnModel'];
    final TurnModel turnModel = rawTurnModel is Map
        ? TurnModel.fromMap(Map<Object?, Object?>.from(rawTurnModel)) ?? const TurnModel()
        // v1 旧记录把模型字段平铺在会话上，只迁移成消息元数据，不写全局观测。
        : TurnModel.fromMap(<String, Object?>{
                'providerId': map['actualProviderId'] ?? map['providerId'],
                'modelId': map['actualModelId'] ?? map['modelId'],
                'requestedProviderId': map['requestedProviderId'],
                'requestedModelId': map['requestedModelId'],
                'registryFallback': map['registryFallback'],
              }) ??
              const TurnModel();
    final Object? rawIntent = map['pendingInitialSend'];
    final ChatSession session = ChatSession(
      id: id,
      engineSessionId: '${map['engineSessionId'] ?? ''}',
      title: '${map['title'] ?? '新会话'}',
      createdAt: _snapshotDate(map['createdAt']) ?? now,
      updatedAt: _snapshotDate(map['updatedAt']) ?? now,
      blocks: blocks,
      draft: '${map['draft'] ?? ''}',
      runState: runState,
      unread: map['unread'] == true,
      lastPreview: sanitizeSessionPreview('${map['lastPreview'] ?? ''}') ?? '',
      lastError: map['lastError'] is String ? map['lastError']! as String : null,
      pendingApprovals: map['pendingApprovals'] is num
          ? (map['pendingApprovals']! as num).toInt()
          : 0,
      turnModel: turnModel,
      pendingInitialSend: rawIntent is Map
          ? TurnIntent.fromMap(Map<Object?, Object?>.from(rawIntent))
          : null,
      pinned: map['pinned'] == true,
      archivedAt: _optionalText(map['archivedAt']),
      titleLocked: map['titleLocked'] == true,
      queuedTurn: map['queuedTurn'] is Map
          ? QueuedTurn.fromMap(Map<Object?, Object?>.from(map['queuedTurn']! as Map))
          : null,
      workspace: _optionalText(map['workspace']),
    );
    session.normalizeAfterLoad();
    return session;
  }
}

/// 审批卡：只保留当前进程内的状态，不持久化；引擎离开 ready 后置 stale。
enum ChatApprovalStatus { pending, submitting, stale, resolved }

class ChatApprovalOption {
  const ChatApprovalOption({required this.optionId, required this.label, required this.kind});

  final String optionId;

  /// 引擎原始文案（可能为 `Allow once` 等英文），仅作兜底展示。
  final String label;
  final String kind;

  /// 界面统一中文文案：按 `kind` 映射，未知 kind 才回落到引擎文案。
  ///
  /// 提交仍用原始 [optionId]，映射只影响展示，不改变审批语义。
  String get displayLabel => switch (kind) {
    'allowOnce' => '允许一次',
    'allowAlways' || 'allowSession' => '本会话允许',
    'deny' => '拒绝',
    _ => label,
  };
}

class ChatApproval {
  ChatApproval({
    required this.interactionId,
    required this.toolName,
    required this.summary,
    required this.options,
    this.detail = '',
    this.status = ChatApprovalStatus.pending,
    this.selectedOptionId,
    this.resolvedLabel,
    this.error,
    this.resolvedAt,
  });

  final String interactionId;
  final String toolName;
  final String summary;
  final String detail;
  final List<ChatApprovalOption> options;
  ChatApprovalStatus status;
  String? selectedOptionId;
  String? resolvedLabel;
  String? error;
  DateTime? resolvedAt;

  bool get actionable =>
      status == ChatApprovalStatus.pending || status == ChatApprovalStatus.submitting;

  ChatApprovalOption? optionForKind(String kind) {
    for (final ChatApprovalOption option in options) {
      if (option.kind == kind) return option;
    }
    return null;
  }

  ChatApprovalOption? optionById(String? id) {
    if (id == null) return null;
    for (final ChatApprovalOption option in options) {
      if (option.optionId == id) return option;
    }
    return null;
  }
}

/// 旧快照用毫秒时间戳，新快照用 ISO 字符串：都必须还原，否则列表排序会被重置。
DateTime? _snapshotDate(Object? value) {
  if (value is num) return DateTime.fromMillisecondsSinceEpoch(value.toInt());
  if (value is String && value.trim().isNotEmpty) return DateTime.tryParse(value);
  return null;
}

String? _optionalText(Object? value) {
  if (value is! String) return null;
  final String text = value.trim();
  return text.isEmpty ? null : text;
}
