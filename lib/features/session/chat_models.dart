import 'session_summary.dart';

/// 对话块类型：用户、助手正文、思考、工具行、完成摘要、错误。
enum ChatBlockKind { user, assistant, reasoning, tool, summary, error }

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
  });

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
    );
  }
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
    this.actualProviderId,
    this.actualModelId,
    this.requestedProviderId,
    this.requestedModelId,
    this.registryFallback = false,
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

  /// 真实回合实际使用的 Provider/模型（来自引擎行元数据），用于展示生效模型。
  String? actualProviderId;
  String? actualModelId;

  /// 该回合提交时请求的 Provider/模型；与 [actualModelId] 不一致即说明发生了回退。
  String? requestedProviderId;
  String? requestedModelId;

  /// 引擎在 snapshot/modelTransition 里明确报告的 registryFallback（账号选择失效后回退）。
  bool registryFallback;

  /// 有真实回合元数据时才谈「生效模型」，否则界面不得冒充。
  bool get hasObservedModel => (actualModelId ?? '').trim().isNotEmpty;

  /// 请求的是账号模型却实际跑在别的 Provider 上：账号未生效，需要明示回退。
  bool get modelFallbackDetected {
    final String? actual = actualModelId?.trim();
    final String? requested = requestedProviderId?.trim();
    if (registryFallback) return true;
    if (actual == null || actual.isEmpty) return false;
    if (requested == null || requested.isEmpty) return false;
    if (!requested.startsWith('account')) return false;
    final String? requestedModel = requestedModelId?.trim();
    return requestedModel != null && requestedModel.isNotEmpty && requestedModel != actual;
  }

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
    actualProviderId: actualProviderId,
    actualModelId: actualModelId,
    requestedProviderId: requestedProviderId,
    requestedModelId: requestedModelId,
    registryFallback: registryFallback,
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
      lastError = hasAssistantContent
          ? (lastError ?? '上次运行中断，已保留内容')
          : unfinished;
    } else if (runState == SessionRunState.idle && hasUser && !hasAssistantContent) {
      runState = SessionRunState.interrupted;
      lastError ??= unfinished;
    } else if (runState == SessionRunState.idle && streamingText) {
      runState = SessionRunState.interrupted;
      lastError ??= '上次运行中断，已保留内容';
    }
    pendingApprovals = 0;
  }

  SessionSummary toSummary() => SessionSummary(
    id: id,
    title: title,
    updatedAt: updatedAt,
    preview: lastPreview.isEmpty ? null : lastPreview,
    state: pendingApprovals > 0 ? SessionRunState.pending : runState,
    unread: unread,
  );

  String? get firstUserText {
    for (final ChatBlock block in blocks) {
      if (block.kind == ChatBlockKind.user && block.text.trim().isNotEmpty) {
        return block.text.trim();
      }
    }
    return null;
  }

  void refreshPreview() {
    for (int i = blocks.length - 1; i >= 0; i--) {
      final ChatBlock block = blocks[i];
      final String text = switch (block.kind) {
        ChatBlockKind.user || ChatBlockKind.assistant => block.text.trim(),
        ChatBlockKind.tool => '${block.title ?? '工具'} ${block.detail ?? ''}'.trim(),
        ChatBlockKind.error => block.text.trim(),
        _ => '',
      };
      if (text.isNotEmpty) {
        lastPreview = text.length > 80 ? text.substring(0, 80) : text;
        return;
      }
    }
    lastPreview = '';
  }

  void updateTitleFromFirstUser() {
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
    if (actualProviderId != null) 'actualProviderId': actualProviderId,
    if (actualModelId != null) 'actualModelId': actualModelId,
    if (requestedProviderId != null) 'requestedProviderId': requestedProviderId,
    if (requestedModelId != null) 'requestedModelId': requestedModelId,
    if (registryFallback) 'registryFallback': true,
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
    final ChatSession session = ChatSession(
      id: id,
      engineSessionId: '${map['engineSessionId'] ?? ''}',
      title: '${map['title'] ?? '新会话'}',
      createdAt: DateTime.tryParse('${map['createdAt']}') ?? now,
      updatedAt: DateTime.tryParse('${map['updatedAt']}') ?? now,
      blocks: blocks,
      draft: '${map['draft'] ?? ''}',
      runState: runState,
      unread: map['unread'] == true,
      lastPreview: '${map['lastPreview'] ?? ''}',
      lastError: map['lastError'] is String ? map['lastError']! as String : null,
      pendingApprovals: map['pendingApprovals'] is num
          ? (map['pendingApprovals']! as num).toInt()
          : 0,
      actualProviderId: map['actualProviderId'] is String
          ? map['actualProviderId']! as String
          : null,
      actualModelId: map['actualModelId'] is String ? map['actualModelId']! as String : null,
      requestedProviderId: map['requestedProviderId'] is String
          ? map['requestedProviderId']! as String
          : null,
      requestedModelId: map['requestedModelId'] is String
          ? map['requestedModelId']! as String
          : null,
      registryFallback: map['registryFallback'] == true,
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
