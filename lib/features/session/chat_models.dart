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
  );

  /// 冷启动时仍标 running 的会话说明进程已离开，标为 interrupted，不伪造还在跑。
  void normalizeAfterLoad() {
    if (runState == SessionRunState.running) {
      runState = SessionRunState.interrupted;
      lastError ??= '上次运行中断，已保留内容';
    } else if (runState == SessionRunState.pending) {
      runState = SessionRunState.interrupted;
      lastError ??= '等待确认的回合已中断，需重新发起';
    }
    for (final ChatBlock block in blocks) {
      if (block.status == ChatBlockStatus.streaming || block.status == ChatBlockStatus.running) {
        block.status = ChatBlockStatus.interrupted;
      }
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
  final String label;
  final String kind;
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
