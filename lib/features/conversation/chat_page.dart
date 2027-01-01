import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/format/byte_format.dart';
import '../../core/model/effective_model.dart';
import '../../core/model/effective_model_store.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../ui/components/zmo_markdown.dart';
import '../../ui/components/zmo_model_fallback.dart';
import '../../ui/components/zmo_status_capsule.dart';
import '../attachment/attachment_channel.dart';
import '../attachment/attachment_models.dart';
import '../session/chat_diff.dart';
import '../session/chat_models.dart';
import '../session/session_actions_sheet.dart';
import '../session/session_repository.dart';
import '../shell/zmo_engine_sheet.dart';
import '../../engine/platform_engine_bridge.dart';
import '../workspace/workspace_client.dart';
import '../workspace/workspace_models.dart';
import '../workspace/workspace_page.dart';
import 'chat_controller.dart';
import 'chat_transport.dart';
import 'turn_diff_page.dart';

/// 会话对话页：消息、流式、思考/工具/摘要、审批与输入主链路。
class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.session,
    required this.repository,
    required this.engine,
    this.transportFactory,
    required this.modelStore,
    this.onOpenModel,
    this.onRelogin,
    this.attachmentPicker,
    this.workspaceBrowser,
    this.onControllerReady,
    this.onControllerBackground,
    this.onOpenWorkspaceSettings,
    this.controller,
    this.workspaceClient,
  });

  final ChatSession session;
  final SessionRepository repository;
  final EngineBridge engine;
  final ChatTransportFactory? transportFactory;

  /// app 级生效模型：页面只监听它，不再自己读账号/BYOK/会话做裁决。
  final EffectiveModelStore modelStore;

  /// 「切换模型」出口；为空时提示条只说明状态。
  final VoidCallback? onOpenModel;

  /// 「重新登录」出口。
  final VoidCallback? onRelogin;

  /// 附件选择；为空时用 Android 系统选择器。
  final AttachmentPicker? attachmentPicker;

  /// 工作区只读浏览；为空时直连引擎 file 服务。
  final WorkspaceBrowser? workspaceBrowser;

  /// 控制器就绪回调（仅会话接线用，用于外层跟踪运行中会话的 stop）。
  final ValueChanged<ChatController>? onControllerReady;

  /// 离开页面时若回合仍活跃，把控制器交给外层后台保留（继续收帧/落盘/守卫切换）。
  final ValueChanged<ChatController>? onControllerBackground;

  /// 外层复用的活跃控制器（重新进入运行中会话时避免双连接）。
  final ChatController? controller;

  /// 跳转工作区设置页（由外层提供，切换后刷新当前工作区）。
  final Future<void> Function()? onOpenWorkspaceSettings;
  final EngineWorkspaceClient? workspaceClient;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  late final ChatController _controller =
      widget.controller ??
      ChatController(
        engine: widget.engine,
        repository: widget.repository,
        session: widget.session,
        transportFactory: widget.transportFactory,
      );
  late final TextEditingController _input = TextEditingController(text: _controller.session.draft);
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();
  late final AttachmentPicker _attachments =
      widget.attachmentPicker ?? const PlatformAttachmentPicker();
  late final WorkspaceBrowser _workspace = widget.workspaceBrowser ?? EngineWorkspaceBrowser();
  bool _atBottom = true;
  late final Listenable _repaint = Listenable.merge(<Listenable>[_controller, widget.modelStore]);

  EffectiveModel get _model => widget.modelStore.value;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
    _scroll.addListener(_onScroll);
    _input.addListener(_onInputChanged);
    widget.onControllerReady?.call(_controller);
    if (widget.controller == null) unawaited(_controller.initialize());
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottomSoon());
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _scroll.dispose();
    _input.dispose();
    _focus.dispose();
    if (_controller.turnActive && widget.onControllerBackground != null) {
      widget.onControllerBackground!(_controller);
    } else {
      _controller.dispose();
    }
    unawaited(_workspace.close());
    super.dispose();
  }

  void _onInputChanged() {
    _controller.setDraft(_input.text);
    if (mounted) setState(() {});
  }

  void _onControllerChanged() {
    // 控制器可能在「继续」失败时把原文放回 draft：同步回输入框，给用户可恢复路径。
    final String draft = _controller.session.draft;
    if (draft != _input.text && draft.isNotEmpty) {
      _input.value = TextEditingValue(
        text: draft,
        selection: TextSelection.collapsed(offset: draft.length),
      );
    }
    if (_atBottom) _scrollToBottomSoon();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final bool atBottom = _scroll.position.pixels >= _scroll.position.maxScrollExtent - 72;
    if (atBottom != _atBottom && mounted) setState(() => _atBottom = atBottom);
  }

  void _scrollToBottomSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _send() async {
    final String text = _input.text.trim();
    if (text.isEmpty && _controller.pendingAttachments.isEmpty) return;
    _input.clear();
    await _controller.sendText(text);
    if (_controller.error != null && text.isNotEmpty && mounted) {
      _input.text = text;
      _input.selection = TextSelection.collapsed(offset: text.length);
    }
  }

  Future<void> _pickAttachments() async {
    try {
      final List<ChatAttachment> picked = await _attachments.pick();
      if (!mounted || picked.isEmpty) return;
      _controller.addAttachments(picked);
      final String? message = _controller.error;
      if (message != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
    } on AttachmentPickException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  Future<void> _openWorkspace() async {
    final WorkspaceBrowser browser = _workspace;
    if (browser is WorkspaceCacheResettable) {
      await (browser as WorkspaceCacheResettable).reset();
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => WorkspacePage(
          browser: browser,
          client: widget.workspaceClient,
          canSwitchWorkspace: () => !_controller.turnActive,
          switchGuardListenable: _controller,
          onGoStop: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }

  Future<void> _renameTitle() async {
    final String? title = await showSessionRenameDialog(
      context,
      initialTitle: _controller.session.title,
    );
    if (title == null || !mounted) return;
    await widget.repository.rename(_controller.session.id, title);
    if (!mounted) return;
    final String trimmed = title.trim();
    final String clipped = trimmed.runes.length > 40
        ? String.fromCharCodes(trimmed.runes.take(40))
        : trimmed;
    _controller.session
      ..title = clipped
      ..titleLocked = true;
    _controller.refreshFromSession();
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return AnimatedBuilder(
      animation: _repaint,
      builder: (BuildContext context, Widget? _) {
        final bool running = _controller.turnActive;
        ZmoFallbackNoticeDismissal.instance.syncStatus(_model.planStatus);
        return Scaffold(
          backgroundColor: tokens.bg,
          appBar: AppBar(
            toolbarHeight: 56,
            titleSpacing: 0,
            backgroundColor: tokens.bg,
            title: GestureDetector(
              key: const Key('chat-title'),
              onLongPress: _renameTitle,
              child: Text(
                _controller.session.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ZmoType.title.copyWith(color: tokens.text),
              ),
            ),
            actions: <Widget>[
              if (running)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text('执行中', style: ZmoType.caption.copyWith(color: tokens.accent)),
                ),
              IconButton(
                key: const Key('chat-workspace'),
                onPressed: _openWorkspace,
                icon: const Icon(Icons.folder_outlined),
                tooltip: '工作区',
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: ZmoStatusCapsule(
                  status: widget.engine.status,
                  onTap: () => showZmoEngineSheet(
                    context,
                    engine: widget.engine,
                    initialStatus: widget.engine.status,
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Column(
              children: <Widget>[
                if (_bannerText() != null) _banner(tokens, _bannerText()!),
                if (_model.fallbackNotice != null)
                  ListenableBuilder(
                    listenable: ZmoFallbackNoticeDismissal.instance,
                    builder: (BuildContext context, Widget? _) {
                      if (!ZmoFallbackNoticeDismissal.instance.shouldShow(_model.planStatus)) {
                        return const SizedBox.shrink();
                      }
                      return _modelFallback(tokens, _model.fallbackNotice!);
                    },
                  ),
                Expanded(child: _messageList(tokens)),
                if (_controller.pendingApprovalCount > 0)
                  Padding(
                    padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 4),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.shield_outlined, size: 15, color: tokens.warning),
                        const SizedBox(width: 6),
                        Text(
                          '待确认 ${_controller.pendingApprovalCount}',
                          style: ZmoType.caption.copyWith(color: tokens.warning),
                        ),
                      ],
                    ),
                  ),
                _composer(tokens, running),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _messageList(ZmoTokens tokens) {
    final List<ChatBlock> blocks = _controller.session.blocks;
    final List<ChatApproval> approvals = _controller.approvals;
    final int total = blocks.length + approvals.length;
    return Stack(
      children: <Widget>[
        if (total == 0)
          Center(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding * 2),
              child: Text(
                '在下方输入第一条消息，开始一次真实回合。',
                textAlign: TextAlign.center,
                style: ZmoType.body.copyWith(color: tokens.textTertiary),
              ),
            ),
          )
        else
          ListView.builder(
            key: const Key('chat-list'),
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(tokens.pagePadding, 10, tokens.pagePadding, 20),
            itemCount: total,
            itemBuilder: (BuildContext context, int index) {
              if (index < blocks.length) return _blockView(tokens, blocks[index]);
              return _approvalView(tokens, approvals[index - blocks.length]);
            },
          ),
        if (!_atBottom && total > 0)
          Positioned(
            right: tokens.pagePadding,
            bottom: 12,
            child: Material(
              color: tokens.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.radiusPill),
                side: BorderSide(color: tokens.line),
              ),
              child: InkWell(
                key: const Key('chat-jump-bottom'),
                borderRadius: BorderRadius.circular(tokens.radiusPill),
                onTap: () {
                  _scroll.animateTo(
                    _scroll.position.maxScrollExtent,
                    duration: ZmoMotion.resolve(context, ZmoMotion.state),
                    curve: Curves.easeOut,
                  );
                  setState(() => _atBottom = true);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.arrow_downward, size: 15, color: tokens.textSecondary),
                      const SizedBox(width: 4),
                      Text('回到底部', style: ZmoType.label.copyWith(color: tokens.textSecondary)),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _blockView(ZmoTokens tokens, ChatBlock block) {
    return switch (block.kind) {
      ChatBlockKind.user => _userBubble(tokens, block),
      ChatBlockKind.assistant => _assistantBlock(tokens, block),
      ChatBlockKind.reasoning => _reasoningBlock(tokens, block),
      ChatBlockKind.tool => _toolBlock(tokens, block),
      ChatBlockKind.summary => _summaryBlock(tokens, block),
      ChatBlockKind.diff => _diffCard(tokens, block),
      ChatBlockKind.error => _errorBlock(tokens, block),
    };
  }

  Widget _userBubble(ZmoTokens tokens, ChatBlock block) {
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        key: Key('block-${block.id}'),
        margin: const EdgeInsets.only(top: 10, bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.82),
        decoration: BoxDecoration(
          color: tokens.accentSoft,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          border: Border.all(color: tokens.accent.withValues(alpha: 0.18)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (block.text.trim().isNotEmpty)
              SelectableText(block.text, style: ZmoType.body.copyWith(color: tokens.text)),
            if (block.attachments.isNotEmpty) ...<Widget>[
              if (block.text.trim().isNotEmpty) const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 6,
                runSpacing: 6,
                children: block.attachments
                    .map(
                      (ChatAttachment attachment) => _attachmentChip(
                        tokens,
                        attachment,
                        key: Key('message-attachment-${block.id}-${attachment.id}'),
                      ),
                    )
                    .toList(growable: false),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _assistantBlock(ZmoTokens tokens, ChatBlock block) {
    final String text = block.text.trim();
    return Container(
      key: Key('block-${block.id}'),
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                'Z-mo',
                style: ZmoType.label.copyWith(color: tokens.accent, fontWeight: FontWeight.w600),
              ),
              if (block.isStreaming) ...<Widget>[
                const SizedBox(width: 6),
                Text('生成中', style: ZmoType.micro.copyWith(color: tokens.textTertiary)),
              ],
            ],
          ),
          const SizedBox(height: 5),
          ZmoMarkdownText(
            key: Key('assistant-markdown-${block.id}'),
            text: text,
            tokens: tokens,
            emptyText: '正在生成…',
            style: ZmoType.bodyRead.copyWith(
              color: text.isEmpty ? tokens.textTertiary : tokens.text,
            ),
          ),
        ],
      ),
    );
  }

  Widget _reasoningBlock(ZmoTokens tokens, ChatBlock block) {
    return _Disclosure(
      key: Key('reasoning-${block.id}'),
      icon: Icons.psychology_outlined,
      title: block.title ?? '思考',
      subtitle: block.isStreaming
          ? '思考中…'
          : block.durationMs == null
          ? '思考过程'
          : '${(block.durationMs! / 1000).toStringAsFixed(1)}s',
      body: block.text,
      tokens: tokens,
    );
  }

  Widget _toolBlock(ZmoTokens tokens, ChatBlock block) {
    final String status = switch (block.status) {
      ChatBlockStatus.running => '执行中',
      ChatBlockStatus.success => '完成',
      ChatBlockStatus.failed => '失败',
      ChatBlockStatus.cancelled => '已取消',
      _ => '',
    };
    final String summary = _toolSummary(block);
    return _Disclosure(
      key: Key('tool-${block.id}'),
      icon: block.status == ChatBlockStatus.failed ? Icons.error_outline : Icons.build_outlined,
      title: block.title ?? '工具',
      subtitle: <String>[status, summary].where((String item) => item.isNotEmpty).join(' · '),
      body: block.detail ?? '',
      tokens: tokens,
      danger: block.status == ChatBlockStatus.failed,
    );
  }

  static String _toolSummary(ChatBlock block) {
    final String raw = (block.detail ?? '').trim();
    if (raw.isEmpty) return '';
    String command = raw;
    if (raw.startsWith('{')) {
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map && decoded['command'] is String) {
          command = decoded['command']! as String;
        }
      } on Object {
        // 非 JSON 就按原始文本摘要。
      }
    }
    final String first = command.trim().split(RegExp(r'\s+')).first;
    final String? phrase = switch (first) {
      'ls' || 'find' || 'tree' => '列出工作区文件',
      'cat' || 'head' || 'tail' || 'sed' => '读取文件',
      'pwd' => '查看当前目录',
      'grep' || 'rg' => '搜索内容',
      _ => null,
    };
    return phrase ?? (first.isEmpty ? command : first);
  }

  Widget _summaryBlock(ZmoTokens tokens, ChatBlock block) {
    if (block.stepCount == null && block.durationMs == null && block.outputTokens == null) {
      return const SizedBox.shrink();
    }
    return _TurnSummary(block: block, tokens: tokens);
  }

  Widget _diffCard(ZmoTokens tokens, ChatBlock block) {
    final ChatDiff? diff = block.diff;
    if (diff == null || diff.isEmpty) return const SizedBox.shrink();
    return Container(
      key: Key('diff-card-${block.id}'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.difference_outlined, size: 16, color: tokens.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '改动了 ${diff.files.length} 个文件',
                  style: ZmoType.label.copyWith(color: tokens.text),
                ),
              ),
              Text(
                '+${diff.additions}',
                key: Key('diff-additions-${block.id}'),
                style: ZmoType.monoOf(11.5, color: tokens.diffAdd, weight: FontWeight.w600),
              ),
              const SizedBox(width: 4),
              Text(
                '−${diff.deletions}',
                key: Key('diff-deletions-${block.id}'),
                style: ZmoType.monoOf(11.5, color: tokens.diffDel, weight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ...diff.files
              .take(5)
              .map(
                (ChatDiffFile file) => Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: <Widget>[
                      Icon(Icons.description_outlined, size: 14, color: tokens.textTertiary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          file.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ZmoType.monoOf(11, color: tokens.textSecondary),
                        ),
                      ),
                      Text(
                        '+${file.additions}',
                        style: ZmoType.monoOf(10.5, color: tokens.diffAdd),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '−${file.deletions}',
                        style: ZmoType.monoOf(10.5, color: tokens.diffDel),
                      ),
                    ],
                  ),
                ),
              ),
          if (diff.files.length > 5)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '另有 ${diff.files.length - 5} 个文件',
                style: ZmoType.caption.copyWith(color: tokens.textTertiary),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: Key('diff-open-${block.id}'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => TurnDiffPage(diff: diff),
                ),
              ),
              child: const Text('查看改动'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorBlock(ZmoTokens tokens, ChatBlock block) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.dangerSoft,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        border: Border.all(color: tokens.danger.withValues(alpha: 0.25)),
      ),
      child: Text(block.text, style: ZmoType.caption.copyWith(color: tokens.danger)),
    );
  }

  Widget _approvalView(ZmoTokens tokens, ChatApproval approval) {
    final ChatApprovalOption? deny = approval.optionForKind('deny');
    final ChatApprovalOption? allowSession = approval.optionForKind('allowAlways');
    final ChatApprovalOption? allowOnce = approval.optionForKind('allowOnce');
    return Container(
      key: Key('approval-${approval.interactionId}'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(
          color: approval.status == ChatApprovalStatus.stale
              ? tokens.line
              : tokens.accent.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.shield_outlined, size: 16, color: tokens.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  approval.toolName,
                  style: ZmoType.label.copyWith(color: tokens.text),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                switch (approval.status) {
                  ChatApprovalStatus.pending => '待确认',
                  ChatApprovalStatus.submitting => '处理中',
                  ChatApprovalStatus.stale => '已失效',
                  ChatApprovalStatus.resolved => '已处理',
                },
                style: ZmoType.micro.copyWith(
                  color: approval.status == ChatApprovalStatus.stale
                      ? tokens.textTertiary
                      : tokens.accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(approval.summary, style: ZmoType.body.copyWith(color: tokens.text)),
          if (approval.detail.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(tokens.radiusXs),
              ),
              child: Text(
                approval.detail.trim(),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: ZmoType.mono.copyWith(fontSize: 11, color: tokens.textSecondary),
              ),
            ),
          ],
          if (approval.status == ChatApprovalStatus.resolved)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: <Widget>[
                  Icon(Icons.check_circle_outline, size: 16, color: tokens.success),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '已处理：${approval.resolvedLabel ?? ''}',
                      style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                    ),
                  ),
                ],
              ),
            )
          else if (approval.status == ChatApprovalStatus.stale) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                approval.error ?? '这条确认已失效，需要重新发起回合。',
                style: ZmoType.caption.copyWith(color: tokens.textTertiary),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-deny'),
                    label: '拒绝',
                    option: deny,
                    approval: approval,
                    filled: false,
                    danger: true,
                  ),
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-allow-session'),
                    label: '本会话允许',
                    option: allowSession,
                    approval: approval,
                    filled: false,
                  ),
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-allow-once'),
                    label: '允许一次',
                    option: allowOnce,
                    approval: approval,
                    filled: true,
                  ),
                ],
              ),
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-deny'),
                    label: '拒绝',
                    option: deny,
                    approval: approval,
                    filled: false,
                    danger: true,
                  ),
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-allow-session'),
                    label: '本会话允许',
                    option: allowSession,
                    approval: approval,
                    filled: false,
                  ),
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-allow-once'),
                    label: '允许一次',
                    option: allowOnce,
                    approval: approval,
                    filled: true,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _approvalButton(
    ZmoTokens tokens, {
    required Key key,
    required String label,
    required ChatApprovalOption? option,
    required ChatApproval approval,
    required bool filled,
    bool danger = false,
  }) {
    final bool submitting = approval.status == ChatApprovalStatus.submitting;
    final bool picked = submitting && approval.selectedOptionId == option?.optionId;
    final bool enabled = approval.status == ChatApprovalStatus.pending && option != null;
    final Widget child = picked
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.6, color: tokens.accent),
              ),
              const SizedBox(width: 6),
              Text('处理中', style: ZmoType.label.copyWith(color: tokens.accent)),
            ],
          )
        : Text(label);
    final VoidCallback? onPressed = enabled
        ? () => _controller.resolveApproval(approval, option.optionId)
        : null;
    if (filled) {
      return FilledButton(key: key, onPressed: onPressed, child: child);
    }
    return OutlinedButton(
      key: key,
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: danger ? tokens.danger : tokens.text,
        side: BorderSide(color: danger ? tokens.danger.withValues(alpha: 0.4) : tokens.line),
      ),
      child: child,
    );
  }

  Widget _banner(ZmoTokens tokens, String text) {
    return Container(
      width: double.infinity,
      margin: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: tokens.warningSoft,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.info_outline, size: 16, color: tokens.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: ZmoType.caption.copyWith(color: tokens.textSecondary)),
          ),
          if (widget.engine.status.state != EngineState.ready)
            TextButton(
              key: const Key('chat-start-engine'),
              onPressed: _controller.startEngineAndConnect,
              child: const Text('启动引擎'),
            )
          else if (_controller.connection != ChatConnectionState.ready)
            TextButton(
              key: const Key('chat-reconnect'),
              onPressed: _controller.reconnect,
              child: const Text('重新连接'),
            ),
        ],
      ),
    );
  }

  String? _bannerText() {
    if (widget.engine.status.state != EngineState.ready) {
      return '引擎未就绪（${widget.engine.status.phaseLabel}），启动后可发送';
    }
    if (_controller.connection == ChatConnectionState.connecting) return '正在连接引擎…';
    if (_controller.connection == ChatConnectionState.failed ||
        _controller.connection == ChatConnectionState.offline) {
      return _controller.error ?? '连接已断开，已保留内容';
    }
    return _controller.error;
  }

  /// 账号未生效（回退 BYOK）：与首页/设置共用同一提示组件，入口与文案不分叉。
  Widget _modelFallback(ZmoTokens tokens, String text) {
    return Padding(
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 0),
      child: ZmoModelFallbackNotice(
        key: const Key('chat-model-fallback'),
        text: text,
        planStatus: _model.planStatus,
        onSwitch: widget.onOpenModel ?? () {},
        onRelogin: widget.onRelogin,
        switchKey: const Key('chat-model-switch'),
        reloginKey: const Key('chat-model-relogin'),
        closeKey: const Key('chat-model-fallback-close'),
      ),
    );
  }

  Widget _attachmentChip(
    ZmoTokens tokens,
    ChatAttachment attachment, {
    Key? key,
    bool removable = false,
  }) {
    final bool failed = attachment.status == ChatAttachmentStatus.failed;
    final bool uploading = attachment.status == ChatAttachmentStatus.uploading;
    final IconData icon = attachment.isImage
        ? Icons.image_outlined
        : attachment.isText
        ? Icons.description_outlined
        : Icons.insert_drive_file_outlined;
    return Material(
      key: key,
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        onTap: () => _openAttachment(attachment),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 220),
          padding: const EdgeInsets.fromLTRB(8, 5, 5, 5),
          decoration: BoxDecoration(
            color: failed ? tokens.dangerSoft : tokens.surface,
            borderRadius: BorderRadius.circular(tokens.radiusSm),
            border: Border.all(color: failed ? tokens.danger.withValues(alpha: 0.4) : tokens.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (uploading)
                SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 1.6, color: tokens.accent),
                )
              else
                Icon(icon, size: 14, color: failed ? tokens.danger : tokens.textSecondary),
              const SizedBox(width: 6),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      attachment.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.caption.copyWith(
                        color: failed ? tokens.danger : tokens.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      '${formatBytes(attachment.sizeBytes)} · ${attachment.mime}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.monoOf(9.5, color: tokens.textTertiary),
                    ),
                  ],
                ),
              ),
              if (failed)
                TextButton(
                  key: Key('attachment-retry-${attachment.id}'),
                  onPressed: () => _controller.retryAttachment(attachment),
                  child: const Text('重试'),
                )
              else if (removable)
                InkWell(
                  key: Key('attachment-remove-${attachment.id}'),
                  borderRadius: BorderRadius.circular(tokens.radiusPill),
                  onTap: () => _controller.removeAttachment(attachment),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(Icons.close, size: 14, color: tokens.textTertiary),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openAttachment(ChatAttachment attachment) async {
    final ZmoTokens tokens = ZmoTokens.of(context);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: tokens.surface,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (BuildContext context) {
        final bool padded = attachment.isImage;
        Widget content;
        if (padded) {
          content = FutureBuilder<bool>(
            future: File(attachment.localPath).exists(),
            builder: (BuildContext context, AsyncSnapshot<bool> snapshot) {
              if (snapshot.data != true) {
                return _attachmentPlaceholder(tokens, '本机副本已不存在');
              }
              return ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
                child: Image.file(
                  File(attachment.localPath),
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => _attachmentPlaceholder(tokens, '图片读取失败'),
                ),
              );
            },
          );
        } else if (attachment.isText) {
          content = FutureBuilder<String>(
            future: File(attachment.localPath).readAsString().then(
              (String value) => value.length > 8000 ? '${value.substring(0, 8000)}\n…' : value,
            ),
            builder: (BuildContext context, AsyncSnapshot<String> snapshot) {
              if (snapshot.hasError) return _attachmentPlaceholder(tokens, '本机副本已不存在');
              if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
              final String text = snapshot.data!;
              return Container(
                width: double.infinity,
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    text.isEmpty ? '（空文件）' : text,
                    style: ZmoType.monoOf(11.5, color: tokens.textSecondary),
                  ),
                ),
              );
            },
          );
        } else {
          content = _attachmentPlaceholder(tokens, '该类型暂不支持预览，可在发送后由 Agent 读取');
        }
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  attachment.name,
                  style: ZmoType.title.copyWith(color: tokens.text),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  '${formatBytes(attachment.sizeBytes)} · ${attachment.mime}',
                  style: ZmoType.monoOf(11, color: tokens.textTertiary),
                ),
                if ((attachment.error ?? '').isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(attachment.error!, style: ZmoType.caption.copyWith(color: tokens.danger)),
                ],
                const SizedBox(height: 12),
                content,
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _attachmentPlaceholder(ZmoTokens tokens, String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.insert_drive_file_outlined, size: 28, color: tokens.textTertiary),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: ZmoType.caption.copyWith(color: tokens.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _composer(ZmoTokens tokens, bool running) {
    // 失败/中断走「重新发送」；已完成回合只在官方 canRetry 目标存在时给「重试」。
    final bool resendable = _controller.canRetry && !running;
    final bool officialRetry = !running && _controller.canRetryTurn;
    final bool showRetry = resendable || officialRetry;
    final bool canSubmit =
        _controller.canSend &&
        (_input.text.trim().isNotEmpty || _controller.pendingAttachments.isNotEmpty);
    final bool canQueueSubmit = _controller.canQueue && _input.text.trim().isNotEmpty;
    return Container(
      decoration: BoxDecoration(
        color: tokens.bg,
        border: Border(top: BorderSide(color: tokens.line)),
      ),
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Align(alignment: Alignment.centerLeft, child: _modelChip(tokens)),
          if (_controller.hasQueuedTurn) ...<Widget>[const SizedBox(height: 6), _queueChip(tokens)],
          if (_controller.pendingAttachments.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            SizedBox(
              height: 44,
              child: ListView.separated(
                key: const Key('attachment-pending'),
                scrollDirection: Axis.horizontal,
                itemCount: _controller.pendingAttachments.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (BuildContext context, int index) {
                  final ChatAttachment attachment = _controller.pendingAttachments[index];
                  return Center(
                    child: _attachmentChip(
                      tokens,
                      attachment,
                      key: Key('attachment-chip-${attachment.id}'),
                      removable: true,
                    ),
                  );
                },
              ),
            ),
          ],
          const SizedBox(height: 6),
          if (showRetry || _controller.session.lastError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      resendable
                          ? '已停止，可继续'
                          : officialRetry
                          ? '已完成'
                          : (_controller.session.lastError ?? '已停止，可继续'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.caption.copyWith(
                        color: officialRetry ? tokens.textSecondary : tokens.danger,
                      ),
                    ),
                  ),
                  if (showRetry)
                    TextButton(
                      key: const Key('chat-retry'),
                      onPressed: _controller.retrying
                          ? null
                          : resendable
                          ? _controller.resendTurn
                          : _controller.retry,
                      child: Text(resendable ? '重新发送' : '再试一次'),
                    ),
                ],
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              IconButton(
                key: const Key('attachment-pick'),
                onPressed: _controller.uploadingAttachments ? null : _pickAttachments,
                icon: const Icon(Icons.add),
                tooltip: '添加附件',
                style: IconButton.styleFrom(
                  foregroundColor: tokens.textSecondary,
                  backgroundColor: tokens.surface,
                  side: BorderSide(color: tokens.line),
                  minimumSize: const Size(44, 44),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  key: const Key('chat-input'),
                  controller: _input,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.newline,
                  style: ZmoType.body.copyWith(color: tokens.text),
                  decoration: InputDecoration(
                    hintText: '描述要改的代码…',
                    filled: true,
                    fillColor: tokens.surface,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                      borderSide: BorderSide(color: tokens.line),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                      borderSide: BorderSide(color: tokens.line),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                      borderSide: BorderSide(color: tokens.accent),
                    ),
                  ),
                  onSubmitted: (_) {
                    if (running ? canQueueSubmit : canSubmit) unawaited(_send());
                  },
                ),
              ),
              const SizedBox(width: 8),
              if (running) ...<Widget>[
                IconButton.filled(
                  key: const Key('chat-queue-send'),
                  onPressed: canQueueSubmit ? () => unawaited(_send()) : null,
                  style: IconButton.styleFrom(
                    backgroundColor: tokens.accent,
                    disabledBackgroundColor: tokens.surfaceSubtle,
                    minimumSize: const Size(44, 44),
                  ),
                  icon: Icon(
                    Icons.queue,
                    color: canQueueSubmit ? tokens.onAccent : tokens.textTertiary,
                  ),
                  tooltip: _controller.pendingAttachments.isNotEmpty ? '回合进行中，排队仅支持文本' : '排队发送',
                ),
                const SizedBox(width: 6),
                IconButton.filled(
                  key: const Key('chat-stop'),
                  onPressed: _controller.stopping ? null : _controller.stop,
                  style: IconButton.styleFrom(
                    backgroundColor: tokens.danger,
                    minimumSize: const Size(44, 44),
                  ),
                  icon: Icon(
                    _controller.stopping ? Icons.hourglass_top : Icons.stop_rounded,
                    color: tokens.onAccent,
                  ),
                  tooltip: '停止',
                ),
              ] else
                IconButton.filled(
                  key: const Key('chat-send'),
                  onPressed: canSubmit ? () => unawaited(_send()) : null,
                  style: IconButton.styleFrom(
                    backgroundColor: tokens.accent,
                    disabledBackgroundColor: tokens.surfaceSubtle,
                  ),
                  icon: Icon(
                    _controller.sending ? Icons.hourglass_top : Icons.arrow_upward,
                    color: canSubmit ? tokens.onAccent : tokens.textTertiary,
                  ),
                  tooltip: '发送',
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _queueChip(ZmoTokens tokens) {
    final QueuedTurn? queued = _controller.session.queuedTurn;
    if (queued == null) return const SizedBox.shrink();
    return Container(
      key: const Key('chat-queued-turn'),
      constraints: const BoxConstraints(minHeight: 36),
      padding: const EdgeInsets.only(left: 10),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(tokens.radiusXs),
        border: Border.all(color: tokens.line),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              '排队中：${queued.text}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.label.copyWith(color: tokens.textSecondary),
            ),
          ),
          IconButton(
            key: const Key('chat-queue-cancel'),
            onPressed: () => unawaited(_controller.cancelQueuedTurn()),
            tooltip: '取消排队',
            style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
            icon: Icon(Icons.close, size: 18, color: tokens.textTertiary),
          ),
        ],
      ),
    );
  }

  /// 对话模型 chip：显示真实生效模型（BYOK/账号），点击进入模型设置。
  Widget _modelChip(ZmoTokens tokens) {
    final Widget chip = Container(
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.72),
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(tokens.radiusXs),
        border: Border.all(color: tokens.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.tune, size: 14, color: tokens.textSecondary),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              _model.chipLabel,
              key: const Key('chat-model-label'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: ZmoType.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.expand_more, size: 15, color: tokens.textTertiary),
        ],
      ),
    );
    final Widget hit = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Center(widthFactor: 1, child: chip),
    );
    if (widget.onOpenModel == null) {
      return Container(key: const Key('chat-model-chip'), child: hit);
    }
    return Semantics(
      button: true,
      label: '当前模型：${_model.chipLabel}',
      child: Material(
        key: const Key('chat-model-chip'),
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(tokens.radiusXs),
          onTap: widget.onOpenModel,
          child: hit,
        ),
      ),
    );
  }
}

class _TurnSummary extends StatefulWidget {
  const _TurnSummary({required this.block, required this.tokens});

  final ChatBlock block;
  final ZmoTokens tokens;

  @override
  State<_TurnSummary> createState() => _TurnSummaryState();
}

class _TurnSummaryState extends State<_TurnSummary> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = widget.tokens;
    final ChatBlock block = widget.block;
    final String duration = block.durationMs != null
        ? '${(block.durationMs! / 1000).toStringAsFixed(1)}s'
        : '本回合详情';
    final List<String> details = <String>[
      if (block.stepCount != null) '${block.stepCount} 步',
      if (block.durationMs != null) duration,
      if (block.outputTokens != null) '${block.outputTokens} tokens',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            key: Key('summary-${block.turnId ?? block.id}'),
            borderRadius: BorderRadius.circular(tokens.radiusXs),
            onTap: () => setState(() => _open = !_open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: <Widget>[
                  Expanded(child: Divider(height: 1, color: tokens.line)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '用时 $duration',
                          style: ZmoType.micro.copyWith(color: tokens.textTertiary),
                        ),
                        Icon(
                          _open ? Icons.expand_less : Icons.expand_more,
                          size: 15,
                          color: tokens.textTertiary,
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: Divider(height: 1, color: tokens.line)),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: Text(
                details.join(' · '),
                style: ZmoType.micro.copyWith(color: tokens.textTertiary),
              ),
            ),
        ],
      ),
    );
  }
}

class _Disclosure extends StatefulWidget {
  const _Disclosure({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.body,
    required this.tokens,
    this.danger = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String body;
  final ZmoTokens tokens;
  final bool danger;

  @override
  State<_Disclosure> createState() => _DisclosureState();
}

class _DisclosureState extends State<_Disclosure> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = widget.tokens;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        border: Border.all(color: tokens.line),
      ),
      child: Column(
        children: <Widget>[
          InkWell(
            borderRadius: BorderRadius.circular(tokens.radiusSm),
            onTap: () => setState(() => _open = !_open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(
                  children: <Widget>[
                    Icon(
                      widget.icon,
                      size: 15,
                      color: widget.danger ? tokens.danger : tokens.textTertiary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      widget.title,
                      style: ZmoType.label.copyWith(
                        color: widget.danger ? tokens.danger : tokens.textSecondary,
                      ),
                    ),
                    if (widget.subtitle.isNotEmpty) ...<Widget>[
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          widget.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ZmoType.micro.copyWith(color: tokens.textTertiary),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    Icon(
                      _open ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: tokens.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 9),
              child: SizedBox(
                width: double.infinity,
                child: Text(
                  widget.body.isEmpty ? '（无内容）' : widget.body,
                  maxLines: 30,
                  overflow: TextOverflow.ellipsis,
                  style: ZmoType.mono.copyWith(fontSize: 12, color: tokens.textSecondary),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
