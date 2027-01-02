import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format/byte_format.dart';
import '../../core/model/effective_model.dart';
import '../../core/model/effective_model_store.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../ui/components/zmo_composer_shell.dart';
import '../../ui/components/zmo_markdown.dart';
import '../../ui/components/zmo_model_fallback.dart';
import '../../ui/components/zmo_status_capsule.dart';
import '../attachment/attachment_channel.dart';
import '../attachment/attachment_models.dart';
import '../attachment/attachment_sheet.dart';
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
import 'permission_mode.dart';
import 'slash_commands.dart';
import 'slash_panels.dart';
import 'timeline_marker.dart';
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
    this.onNewSession,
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

  /// `/new` 命令出口：复用外层「新会话」流程（首页/抽屉同源）。
  final VoidCallback? onNewSession;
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
  bool _hasNewContent = false;
  int _lastContentSignature = 0;
  bool _connectSlow = false;
  Timer? _connectTimer;
  String? _slashDismissedFor;
  String _draftBeforeSlash = '';
  final Set<int> _expandedMarkers = <int>{};
  final GlobalKey _pinnedApprovalKey = GlobalKey();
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
    _connectTimer?.cancel();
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
    // 清空输入即重置「点面板外关闭」的记忆，重新输入 / 可再次弹出。
    if (_input.text.isEmpty) _slashDismissedFor = null;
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
    // 首次连接 5s 内不显示「重新连接」，超时才允许手动重连。
    if (_controller.connection == ChatConnectionState.connecting) {
      if (_connectTimer == null && !_connectSlow) {
        _connectTimer = Timer(const Duration(seconds: 5), () {
          if (!mounted) return;
          _connectTimer = null;
          setState(() => _connectSlow = true);
        });
      }
    } else {
      _connectTimer?.cancel();
      _connectTimer = null;
      if (_connectSlow) _connectSlow = false;
    }
    // 上滑阅读时新帧/新回合到达：只标记「新内容」，不改用户滚动位置。
    final int signature = _contentSignature();
    if (!_atBottom && signature != _lastContentSignature) {
      _hasNewContent = true;
    }
    _lastContentSignature = signature;
    if (_atBottom) _scrollToBottomSoon();
    if (mounted) setState(() {});
  }

  int _contentSignature() {
    final List<ChatBlock> blocks = _controller.session.blocks;
    final int lastText = blocks.isEmpty
        ? 0
        : blocks.last.text.length + (blocks.last.detail?.length ?? 0);
    return blocks.length * 100000 + lastText + _controller.approvals.length * 7;
  }

  void _scrollToApproval() {
    final BuildContext? target = _pinnedApprovalKey.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
      return;
    }
    if (_scroll.hasClients) {
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: ZmoMotion.resolve(context, ZmoMotion.state),
        curve: Curves.easeOut,
      );
    }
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
    final SlashParseResult parsed = parseSlashInput(
      text,
      hasAttachments: _controller.pendingAttachments.isNotEmpty,
    );
    if (parsed.isCommand) {
      final String draftBefore = _controller.session.draft.trim();
      _draftBeforeSlash = draftBefore;
      _input.clear();
      _slashDismissedFor = null;
      // 命令前的未完成草稿（非命令文本本身）保留为草稿，不被命令清空。
      if (draftBefore.isNotEmpty && parseSlashInput(draftBefore).command == null) {
        _controller.setDraft(draftBefore);
      }
      await _executeSlashSpec(parsed.command!, parsed.args);
      return;
    }
    if (parsed.blockedByAttachments) {
      _showLightHint(const Key('slash-attach-hint'), '命令不支持附件');
    } else if (parsed.unknownCommand) {
      _showLightHint(const Key('slash-unknown-hint'), '未知命令，已作为普通消息发送');
    }
    _input.clear();
    await _controller.sendText(text);
    if (_controller.error != null && text.isNotEmpty && mounted) {
      _input.text = text;
      _input.selection = TextSelection.collapsed(offset: text.length);
    }
  }

  void _showLightHint(Key key, String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        key: key,
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        content: Text(message),
      ),
    );
  }

  Future<void> _executeSlashSpec(SlashCommandSpec spec, String args) async {
    if (!mounted) return;
    switch (spec.action) {
      case SlashCommandAction.help:
        await showSlashHelpSheet(context);
      case SlashCommandAction.newSession:
        await _slashNewSession();
      case SlashCommandAction.mode:
        await _slashMode(args);
      case SlashCommandAction.model:
        widget.onOpenModel?.call();
      case SlashCommandAction.compact:
        await _controller.compact();
    }
  }

  Future<void> _slashNewSession() async {
    final bool hasDraft =
        _draftBeforeSlash.isNotEmpty &&
        parseSlashInput(_draftBeforeSlash).command == null &&
        _controller.session.draft.trim().isNotEmpty;
    final bool hasAttachments = _controller.pendingAttachments.isNotEmpty;
    if (hasDraft || hasAttachments) {
      final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: const Text('新建会话？'),
          content: const Text('当前会话未完成的输入会保留为草稿，继续新建？'),
          actions: <Widget>[
            TextButton(
              key: const Key('slash-new-cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const Key('slash-new-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
              child: const Text('继续新建'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    if (widget.onNewSession != null) {
      Navigator.of(context).maybePop();
      widget.onNewSession!();
    } else {
      _input.clear();
      _controller.setDraft('');
    }
  }

  Future<void> _slashMode(String args) async {
    final ZmoTokens tokens = ZmoTokens.of(context);
    if (_controller.turnActive) {
      _showLightHint(const Key('slash-mode-guard'), '回合进行中，结束后再生效');
      return;
    }
    final String mode = args.trim().toLowerCase();
    if (mode.isEmpty) {
      await _openPermissionSheet(tokens);
      return;
    }
    if (!ChatController.collaborationModes.contains(mode)) {
      _showLightHint(const Key('slash-mode-usage'), '用法：/mode guarded|build|plan|yolo');
      return;
    }
    if (mode == _controller.collaborationMode) return;
    if (mode == 'yolo') {
      final bool? confirmed = await _confirmYolo(tokens);
      if (confirmed != true || !mounted) return;
    }
    final bool applied = await _controller.changeCollaborationMode(mode);
    if (!applied && mounted) {
      _showLightHint(const Key('slash-mode-error'), _controller.error ?? '切换权限模式失败');
    }
  }

  Future<bool?> _confirmYolo(ZmoTokens tokens) {
    return showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('开启完全权限？'),
        content: const Text('开启后 Z-mo 会自动执行命令和修改文件，不再逐条询问。你可以随时改回「逐步确认」。'),
        actions: <Widget>[
          TextButton(
            key: const Key('permission-yolo-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('permission-yolo-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 44),
              backgroundColor: tokens.danger,
              foregroundColor: tokens.onAccent,
            ),
            child: const Text('开启'),
          ),
        ],
      ),
    );
  }

  Future<void> _openAttachmentSheet() async {
    bool pasteAvailable = false;
    String? pasted;
    try {
      final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain)
          .timeout(const Duration(milliseconds: 200), onTimeout: () => null);
      pasted = data?.text;
      pasteAvailable = (pasted ?? '').trim().isNotEmpty;
    } on Object {
      pasteAvailable = false;
    }
    if (!mounted) return;
    await showAttachmentSheet(
      context,
      pasteAvailable: pasteAvailable,
      onFile: () => unawaited(_pickAttachments()),
      onPaste: () => unawaited(_pasteAttachment(pasted ?? '')),
    );
  }

  Future<void> _pasteAttachment(String text) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final String id = 'paste-${DateTime.now().microsecondsSinceEpoch}';
    try {
      final File file = File('${Directory.systemTemp.path}/$id.txt');
      await file.writeAsString(text);
      final ChatAttachment attachment = ChatAttachment(
        id: id,
        name: '粘贴文本.txt',
        mime: 'text/plain',
        sizeBytes: utf8.encode(text).length,
        localPath: file.path,
      );
      _controller.addAttachments(<ChatAttachment>[attachment]);
      if (_controller.turnActive && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(duration: Duration(seconds: 4), content: Text('附件已添加，本回合结束或停止后才能发送')),
        );
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('粘贴失败：$error')));
      }
    }
  }

  Future<void> _openPermissionSheet(ZmoTokens tokens) async {
    await showPermissionModeSheet(
      context,
      current: _controller.collaborationMode,
      onSelect: (String mode) async {
        if (mode == _controller.collaborationMode) return true;
        if (mode == 'yolo') {
          final bool? confirmed = await _confirmYolo(tokens);
          if (confirmed != true || !mounted) return false;
        }
        final bool applied = await _controller.changeCollaborationMode(mode);
        if (!applied && mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(_controller.error ?? '切换权限模式失败')));
        }
        return applied;
      },
    );
  }

  Widget _permissionChip(ZmoTokens tokens) {
    final String mode = _controller.collaborationMode;
    final PermissionModeOption option = permissionModeOption(mode);
    final bool yolo = mode == 'yolo';
    final Color fg = yolo ? tokens.danger : tokens.textSecondary;
    final Widget chip = Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: yolo ? tokens.dangerSoft : tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(tokens.radiusXs),
        border: Border.all(color: yolo ? tokens.danger.withValues(alpha: 0.35) : tokens.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            option.label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: ZmoType.caption.copyWith(color: fg, fontWeight: FontWeight.w500),
          ),
          const SizedBox(width: 2),
          Icon(Icons.expand_more, size: 14, color: yolo ? tokens.danger : tokens.textTertiary),
        ],
      ),
    );
    return Semantics(
      button: true,
      label: '权限模式：${option.label}，点击更改',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const Key('composer-permission-chip'),
          borderRadius: BorderRadius.circular(tokens.radiusXs),
          onTap: () => unawaited(_openPermissionSheet(tokens)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            child: Center(widthFactor: 1, child: chip),
          ),
        ),
      ),
    );
  }

  Future<void> _pickAttachments() async {
    try {
      final List<ChatAttachment> picked = await _attachments.pick();
      if (!mounted || picked.isEmpty) return;
      _controller.addAttachments(picked);
      if (_controller.turnActive) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(duration: Duration(seconds: 4), content: Text('附件已添加，本回合结束或停止后才能发送')),
        );
      }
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
        final SlashParseResult slash = parseSlashInput(
          _input.text,
          hasAttachments: _controller.pendingAttachments.isNotEmpty,
        );
        final bool slashPanelVisible = slash.showSuggestions && _slashDismissedFor != _input.text;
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
                Expanded(
                  child: LayoutBuilder(
                    builder: (BuildContext context, BoxConstraints area) {
                      // 消息区高度 = AppBar 底到 composer 顶；面板高度上限 =
                      // min(0.5×屏高, 区域高 − 8)，面板顶不盖 AppBar、底不压 composer。
                      final double areaHeight = area.maxHeight.isFinite
                          ? area.maxHeight
                          : MediaQuery.sizeOf(context).height;
                      final double panelMaxHeight = (MediaQuery.sizeOf(context).height * 0.5).clamp(
                        0.0,
                        (areaHeight - 8).clamp(0.0, double.infinity),
                      );
                      return Stack(
                        children: <Widget>[
                          _messageStackContent(tokens),
                          if (slashPanelVisible)
                            Positioned(
                              left: tokens.pagePadding,
                              right: tokens.pagePadding,
                              top: 8,
                              bottom: 8,
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(maxHeight: panelMaxHeight),
                                  child: ZmoSlashSuggestionPanel(
                                    suggestions: slash.suggestions,
                                    hasAttachments: slash.hasAttachments,
                                    compactAvailable: _controller.compactAvailable,
                                    compactUnavailableReason: _controller.compactUnavailableReason,
                                    onSelect: (SlashCommandSpec spec) {
                                      _input.clear();
                                      _slashDismissedFor = null;
                                      unawaited(_executeSlashSpec(spec, ''));
                                    },
                                    onDismiss: () {
                                      _slashDismissedFor = _input.text;
                                      if (mounted) setState(() {});
                                    },
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
                if (_controller.pendingApprovalCount > 0) ...<Widget>[
                  _pendingApprovalBar(tokens, _controller.pendingApprovalCount),
                  for (final ChatApproval approval in _controller.approvals.where(
                    (ChatApproval a) => a.actionable,
                  ))
                    Padding(
                      key:
                          identical(
                            approval,
                            _controller.approvals.firstWhere(
                              (ChatApproval a) => a.actionable,
                              orElse: () => approval,
                            ),
                          )
                          ? _pinnedApprovalKey
                          : null,
                      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 4),
                      child: _approvalView(tokens, approval, pinned: true),
                    ),
                ],
                _composer(tokens, running),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 消息流主体（Stack 内容）：列表/空态/连接骨架 + 回到底部按钮。
  Widget _messageStackContent(ZmoTokens tokens) {
    return Stack(
      key: const Key('chat-list-area'),
      children: <Widget>[
        _messageList(tokens),
        if (!_atBottom && _controller.session.blocks.isNotEmpty)
          Positioned(
            right: tokens.pagePadding,
            bottom: 12,
            child: Semantics(
              button: true,
              label: '回到底部',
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
                    setState(() {
                      _atBottom = true;
                      _hasNewContent = false;
                    });
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 96, minHeight: 44),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Icon(Icons.arrow_downward, size: 15, color: tokens.textSecondary),
                          const SizedBox(width: 4),
                          Text('回到底部', style: ZmoType.label.copyWith(color: tokens.textSecondary)),
                          if (_hasNewContent) ...<Widget>[
                            const SizedBox(width: 6),
                            Container(
                              key: const Key('chat-jump-bottom-new'),
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: tokens.accent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Text('新内容', style: ZmoType.caption.copyWith(color: tokens.accent)),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _messageList(ZmoTokens tokens) {
    final List<ChatBlock> blocks = _controller.session.blocks;
    // 待确认审批卡固定在 composer 上方；消息流只保留已处理/失效记录。
    final List<ChatApproval> approvals = _controller.approvals
        .where((ChatApproval a) => !a.actionable)
        .toList(growable: false);
    final List<Object> items = <Object>[...blocks];
    final List<TimelineMarker> markers =
        _controller.timelineMarkers
            .where((TimelineMarker marker) => marker.renderable)
            .toList(growable: false)
          ..sort((TimelineMarker a, TimelineMarker b) => a.rowId.compareTo(b.rowId));
    for (final TimelineMarker marker in markers) {
      int insertAt = items.length;
      for (int i = 0; i < items.length; i++) {
        final Object item = items[i];
        if (item is ChatBlock && item.rowId != null && item.rowId! > marker.rowId) {
          insertAt = i;
          break;
        }
      }
      items.insert(insertAt, marker);
    }
    items.addAll(approvals);
    final int total = items.length;
    final bool connecting = _controller.connection == ChatConnectionState.connecting;
    if (total == 0 && connecting) {
      return _connectingSkeleton(tokens);
    }
    if (total == 0) {
      return _emptyState(tokens);
    }
    return ListView.builder(
      key: const Key('chat-list'),
      controller: _scroll,
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 10, tokens.pagePadding, 20),
      itemCount: total,
      itemBuilder: (BuildContext context, int index) {
        final Object item = items[index];
        if (item is ChatBlock) return _blockView(tokens, item);
        if (item is TimelineMarker) return _timelineMarkerView(tokens, item);
        return _approvalView(tokens, item as ChatApproval);
      },
    );
  }

  Widget _connectingSkeleton(ZmoTokens tokens) {
    return Padding(
      key: const Key('chat-connecting-skeleton'),
      padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final double widthFactor in const <double>[1.0, 0.8, 0.6])
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: FractionallySizedBox(
                widthFactor: widthFactor,
                alignment: Alignment.centerLeft,
                child: Container(
                  height: 44,
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _emptyState(ZmoTokens tokens) {
    final List<(String, String)> examples = <(String, String)>[
      ('看看工作区', '看看工作区里有什么文件'),
      ('写个小脚本', '写个小脚本统计文本词频'),
      ('解释这段报错', '解释这段报错'),
      ('新建项目', '新建一个 Node.js 项目'),
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double cardWidth = (constraints.maxWidth - tokens.pagePadding * 2 - 8) / 2;
        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              const SizedBox(height: 12),
              Text(
                '有什么可以帮你？',
                style: ZmoType.title.copyWith(color: tokens.text, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                '在下方输入你的问题，或点一个示例开始',
                textAlign: TextAlign.center,
                style: ZmoType.caption.copyWith(color: tokens.textTertiary),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (int i = 0; i < examples.length; i++)
                    SizedBox(
                      width: cardWidth,
                      child: Material(
                        color: tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(tokens.radiusSm),
                        child: InkWell(
                          key: Key('chat-example-$i'),
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                          onTap: () {
                            final String text = examples[i].$2;
                            _input.value = TextEditingValue(
                              text: text,
                              selection: TextSelection.collapsed(offset: text.length),
                            );
                            _controller.setDraft(text);
                            _focus.requestFocus();
                            setState(() {});
                          },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(tokens.radiusSm),
                                border: Border.all(color: tokens.line),
                              ),
                              alignment: Alignment.centerLeft,
                              child: Text(
                                examples[i].$1,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: ZmoType.label.copyWith(color: tokens.text),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _pendingApprovalBar(ZmoTokens tokens, int count) {
    return Padding(
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 2),
      child: Semantics(
        button: true,
        label: '待确认 $count，点击定位审批',
        child: InkWell(
          key: const Key('chat-pending-approvals'),
          borderRadius: BorderRadius.circular(tokens.radiusXs),
          onTap: _scrollToApproval,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: <Widget>[
                Icon(Icons.shield_outlined, size: 15, color: tokens.warning),
                const SizedBox(width: 6),
                Text('待确认 $count', style: ZmoType.caption.copyWith(color: tokens.warning)),
                const SizedBox(width: 6),
                Text('查看', style: ZmoType.caption.copyWith(color: tokens.textTertiary)),
                Icon(Icons.expand_more, size: 16, color: tokens.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _timelineMarkerView(ZmoTokens tokens, TimelineMarker marker) {
    final bool expanded = _expandedMarkers.contains(marker.rowId);
    final List<String> detail = <String>[];
    if (marker.createdAt != null) {
      detail.add('时间 ${_relativeMarkerTime(marker.createdAt!)}');
    }
    if (marker.originLabel != null) {
      detail.add('触发方式：${marker.originLabel}');
    }
    if (marker.tokensBefore != null && marker.tokensAfter != null) {
      // 引擎 pre/post 估算口径不同（短对话压缩后可能更大），只中性标注「压缩前/后」，
      // 不做节省/比较断言。
      detail.add('压缩前 ${marker.tokensBefore} → 压缩后 ${marker.tokensAfter}');
    }
    return Padding(
      key: Key('timeline-marker-${marker.rowId}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(tokens.radiusXs),
              onTap: () => setState(() {
                if (expanded) {
                  _expandedMarkers.remove(marker.rowId);
                } else {
                  _expandedMarkers.add(marker.rowId);
                }
              }),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Divider(
                        height: 1,
                        thickness: 1,
                        color: tokens.line,
                        indent: tokens.pagePadding * 0.5,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        '上下文已压缩（此前内容已摘要）',
                        style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                      ),
                    ),
                    Expanded(
                      child: Divider(
                        height: 1,
                        thickness: 1,
                        color: tokens.line,
                        endIndent: tokens.pagePadding * 0.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: ZmoMotion.resolve(context, ZmoMotion.collapse),
            child: expanded && detail.isNotEmpty
                ? Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      detail.join(' · '),
                      key: Key('timeline-marker-detail-${marker.rowId}'),
                      style: ZmoType.monoOf(11, color: tokens.textTertiary),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  String _relativeMarkerTime(DateTime time) {
    final Duration diff = DateTime.now().difference(time);
    if (diff.inSeconds.abs() < 60) return '刚刚';
    if (diff.inMinutes.abs() < 60) return '${diff.inMinutes.abs()} 分钟前';
    if (diff.inHours.abs() < 24) return '${diff.inHours.abs()} 小时前';
    return '${time.month}-${time.day} ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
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

  Widget _approvalView(ZmoTokens tokens, ChatApproval approval, {bool pinned = false}) {
    final ChatApprovalOption? deny = approval.optionForKind('deny');
    final ChatApprovalOption? allowSession = approval.optionForKind('allowAlways');
    final ChatApprovalOption? allowOnce = approval.optionForKind('allowOnce');
    return Container(
      key: Key('approval-${approval.interactionId}'),
      margin: EdgeInsets.only(top: pinned ? 4 : 12),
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
            Material(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(tokens.radiusXs),
              child: InkWell(
                key: Key('approval-${approval.interactionId}-detail'),
                borderRadius: BorderRadius.circular(tokens.radiusXs),
                onTap: () => _showApprovalDetail(tokens, approval),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        approval.detail.trim(),
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: ZmoType.mono.copyWith(fontSize: 11, color: tokens.textSecondary),
                      ),
                      const SizedBox(height: 4),
                      Text('查看完整命令', style: ZmoType.micro.copyWith(color: tokens.accent)),
                    ],
                  ),
                ),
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
                    danger: true,
                  ),
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-allow-session'),
                    label: '本会话允许',
                    option: allowSession,
                    approval: approval,
                    secondary: true,
                  ),
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-allow-once'),
                    label: '允许一次',
                    option: allowOnce,
                    approval: approval,
                    accent: true,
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
                    danger: true,
                  ),
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-allow-session'),
                    label: '本会话允许',
                    option: allowSession,
                    approval: approval,
                    secondary: true,
                  ),
                  _approvalButton(
                    tokens,
                    key: Key('approval-${approval.interactionId}-allow-once'),
                    label: '允许一次',
                    option: allowOnce,
                    approval: approval,
                    accent: true,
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
    bool danger = false,
    bool accent = false,
    bool secondary = false,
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
    if (secondary) {
      return TextButton(
        key: key,
        onPressed: onPressed,
        style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
        child: child,
      );
    }
    return OutlinedButton(
      key: key,
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        foregroundColor: danger ? tokens.danger : (accent ? tokens.accent : tokens.text),
        side: BorderSide(
          color: danger
              ? tokens.danger.withValues(alpha: 0.4)
              : accent
              ? tokens.accent.withValues(alpha: 0.5)
              : tokens.line,
        ),
      ),
      child: child,
    );
  }

  Future<void> _showApprovalDetail(ZmoTokens tokens, ChatApproval approval) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: tokens.surface,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.88),
            child: Padding(
              key: const Key('approval-detail-sheet'),
              padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '${approval.toolName} · 完整命令',
                    style: ZmoType.title.copyWith(color: tokens.text),
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: tokens.surfaceSubtle,
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                        ),
                        child: SelectableText(
                          approval.detail.trim(),
                          style: ZmoType.monoOf(12, color: tokens.textSecondary),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _banner(ZmoTokens tokens, String text) {
    final bool engineReady = widget.engine.status.state == EngineState.ready;
    final bool connecting = _controller.connection == ChatConnectionState.connecting;
    final bool showReconnect =
        engineReady &&
        (connecting ? _connectSlow : _controller.connection != ChatConnectionState.ready);
    return Container(
      width: double.infinity,
      margin: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.warningSoft,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: <Widget>[
            Icon(Icons.info_outline, size: 16, color: tokens.warning),
            const SizedBox(width: 8),
            Expanded(
              child: Text(text, style: ZmoType.caption.copyWith(color: tokens.textSecondary)),
            ),
            if (!engineReady)
              TextButton(
                key: const Key('chat-start-engine'),
                onPressed: _controller.startEngineAndConnect,
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                child: const Text('启动引擎'),
              )
            else if (showReconnect)
              TextButton(
                key: const Key('chat-reconnect'),
                onPressed: _controller.reconnect,
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                child: const Text('重新连接'),
              ),
          ],
        ),
      ),
    );
  }

  String? _bannerText() {
    if (widget.engine.status.state != EngineState.ready) {
      if (widget.engine.status.state == EngineState.starting ||
          widget.engine.status.state == EngineState.installing) {
        return '引擎正在启动，稍等…';
      }
      return '引擎未就绪（${widget.engine.status.phaseLabel}），启动后可发送';
    }
    if (_controller.connection == ChatConnectionState.connecting) return '正在连接…';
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
          constraints: const BoxConstraints(maxWidth: 240),
          padding: const EdgeInsets.fromLTRB(8, 0, 0, 0),
          decoration: BoxDecoration(
            color: failed ? tokens.dangerSoft : tokens.surface,
            borderRadius: BorderRadius.circular(tokens.radiusSm),
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(tokens.radiusSm),
            border: Border.all(color: failed ? tokens.danger.withValues(alpha: 0.4) : tokens.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (uploading)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.6, color: tokens.accent),
                )
              else if (failed)
                Icon(Icons.error_outline, size: 16, color: tokens.danger)
              else
                Icon(icon, size: 14, color: tokens.textSecondary),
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
                      style: ZmoType.label.copyWith(
                        fontSize: 13,
                        height: 1.25,
                        color: failed ? tokens.danger : tokens.text,
                      ),
                    ),
                    Text(
                      failed ? '上传失败，点重试' : formatBytes(attachment.sizeBytes),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.caption.copyWith(
                        fontSize: 11.5,
                        height: 1.25,
                        color: failed ? tokens.danger : tokens.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              if (failed)
                TextButton(
                  key: Key('attachment-retry-${attachment.id}'),
                  onPressed: () => _controller.retryAttachment(attachment),
                  style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                  child: const Text('重试'),
                )
              else if (removable)
                InkWell(
                  key: Key('attachment-remove-${attachment.id}'),
                  borderRadius: BorderRadius.circular(tokens.radiusPill),
                  onTap: () => _controller.removeAttachment(attachment),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(child: Icon(Icons.close, size: 14, color: tokens.textTertiary)),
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
    final bool keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final double bottomInset = MediaQuery.paddingOf(context).bottom;
    final double scale = MediaQuery.textScalerOf(context).scale(1);
    final double attachmentRowHeight = (42 * scale).clamp(44.0, 48.0);
    final Widget? usageBar = _contextUsageBar(tokens, keyboardOpen: keyboardOpen);
    return Padding(
      key: const Key('chat-composer'),
      padding: EdgeInsets.fromLTRB(
        tokens.pagePadding,
        0,
        tokens.pagePadding,
        keyboardOpen ? 4 : bottomInset + 8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ?usageBar,
          ZmoComposerShell(
            padding: const EdgeInsets.all(6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (!keyboardOpen)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Align(alignment: Alignment.centerLeft, child: _modelChip(tokens)),
                  ),
                if (running && !_controller.hasQueuedTurn && !keyboardOpen)
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '回合进行中：可继续输入，发送后会排队，本回合结束自动发送（仅文本）',
                        key: const Key('chat-queue-hint'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                      ),
                    ),
                  ),
                if (_controller.hasQueuedTurn) ...<Widget>[
                  const SizedBox(height: 6),
                  _queueChip(tokens),
                ],
                if (_controller.pendingAttachments.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  SizedBox(
                    height: attachmentRowHeight,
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
                  if (running)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '附件已添加，回合结束/停止后才能发送',
                        key: const Key('chat-attachment-running-hint'),
                        style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                      ),
                    ),
                ],
                ..._compactRows(tokens),
                if (!keyboardOpen) const SizedBox(height: 6),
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
                      onPressed: _controller.uploadingAttachments
                          ? null
                          : () => unawaited(_openAttachmentSheet()),
                      icon: const Icon(Icons.add),
                      tooltip: '添加附件',
                      style: IconButton.styleFrom(
                        foregroundColor: tokens.textSecondary,
                        minimumSize: const Size(44, 44),
                      ),
                    ),
                    const SizedBox(width: 4),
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
                          hintText: '说点什么，或粘贴报错…',
                          hintMaxLines: 1,
                          filled: true,
                          fillColor: tokens.surface,
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: keyboardOpen ? 8 : 11,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(tokens.radiusLg),
                            borderSide: BorderSide(color: tokens.line),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(tokens.radiusLg),
                            borderSide: BorderSide(color: tokens.line),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(tokens.radiusLg),
                            borderSide: BorderSide(color: tokens.accent),
                          ),
                        ),
                        onSubmitted: (_) {
                          if (running ? canQueueSubmit : canSubmit) unawaited(_send());
                        },
                      ),
                    ),
                    const SizedBox(width: 4),
                    _permissionChip(tokens),
                    const SizedBox(width: 4),
                    if (running) ...<Widget>[
                      Tooltip(
                        message: _controller.pendingAttachments.isNotEmpty
                            ? '回合进行中，排队仅支持文本'
                            : '排队发送',
                        child: Material(
                          color: canQueueSubmit ? tokens.accent : tokens.surfaceSubtle,
                          borderRadius: BorderRadius.circular(tokens.radiusXs),
                          child: InkWell(
                            key: const Key('chat-queue-send'),
                            borderRadius: BorderRadius.circular(tokens.radiusXs),
                            onTap: canQueueSubmit ? () => unawaited(_send()) : null,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.queue,
                                      size: 18,
                                      color: canQueueSubmit ? tokens.onAccent : tokens.textTertiary,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      '排队',
                                      style: ZmoType.label.copyWith(
                                        color: canQueueSubmit
                                            ? tokens.onAccent
                                            : tokens.textTertiary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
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
                          minimumSize: const Size(44, 44),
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
          ),
        ],
      ),
    );
  }

  Widget? _contextUsageBar(ZmoTokens tokens, {required bool keyboardOpen}) {
    if (keyboardOpen || !_controller.hasContextUsage) return null;
    final double ratio = _controller.contextUsageRatio ?? 0;
    if (ratio < 0.5) return null;
    final bool high = ratio >= 0.85;
    final int pct = (ratio * 100).round();
    final int used = _controller.contextUsed ?? 0;
    final int window = _controller.contextWindow ?? 0;
    final Color fill = high ? tokens.danger : tokens.accent;
    final Widget bar = Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        label: '上下文用量 $pct%，已用 $used，窗口 $window',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const Key('context-usage'),
            borderRadius: BorderRadius.circular(tokens.radiusXs),
            onTap: () => _showUsageDialog(tokens),
            onLongPress: () => _showUsageDialog(tokens),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Container(
                      height: 4,
                      decoration: BoxDecoration(
                        color: tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(tokens.radiusXs),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: ratio,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: fill,
                            borderRadius: BorderRadius.circular(tokens.radiusXs),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$pct%',
                    style: ZmoType.monoOf(
                      11,
                      color: high ? tokens.danger : tokens.textTertiary,
                      weight: high ? FontWeight.w600 : null,
                    ),
                  ),
                  if (high) ...<Widget>[
                    const SizedBox(width: 2),
                    Tooltip(
                      message: _controller.compactAvailable
                          ? '压缩上下文'
                          : (_controller.compactUnavailableReason ?? '当前无法压缩上下文'),
                      child: TextButton(
                        key: const Key('context-usage-compact'),
                        onPressed:
                            _controller.compactSending ||
                                _controller.compactQueued ||
                                _controller.compactStatus == '正在压缩上下文…' ||
                                !_controller.compactAvailable
                            ? null
                            : () => unawaited(_controller.compact()),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          foregroundColor: tokens.danger,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const Icon(Icons.compress, size: 14),
                            const SizedBox(width: 2),
                            Text('压缩', style: ZmoType.label.copyWith(fontSize: 13)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return AnimatedSwitcher(duration: ZmoMotion.resolve(context, ZmoMotion.collapse), child: bar);
  }

  Future<void> _showUsageDialog(ZmoTokens tokens) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('上下文用量'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '已用 ${_controller.contextUsed} / 窗口 ${_controller.contextWindow}',
              style: ZmoType.monoOf(12, color: tokens.text),
            ),
            if (_controller.cumulativeInputTokens != null ||
                _controller.cumulativeOutputTokens != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '本会话累计：输入 ${_controller.cumulativeInputTokens ?? 0} · 输出 ${_controller.cumulativeOutputTokens ?? 0}'
                '${_controller.cumulativeCacheReadTokens != null ? ' · 缓存读 ${_controller.cumulativeCacheReadTokens}' : ''}'
                '${_controller.cumulativeCacheWriteTokens != null ? ' · 缓存写 ${_controller.cumulativeCacheWriteTokens}' : ''}',
                style: ZmoType.caption.copyWith(color: tokens.textTertiary),
              ),
            ],
          ],
        ),
        actions: <Widget>[
          TextButton(
            key: const Key('context-usage-close'),
            onPressed: () => Navigator.of(dialogContext).pop(),
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  List<Widget> _compactRows(ZmoTokens tokens) {
    final Widget? row;
    if (_controller.compactError != null) {
      row = Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Container(
          key: const Key('compact-error'),
          padding: const EdgeInsets.only(left: 8),
          decoration: BoxDecoration(
            color: tokens.dangerSoft,
            borderRadius: BorderRadius.circular(tokens.radiusXs),
            border: Border(left: BorderSide(color: tokens.danger, width: 2)),
          ),
          child: Row(
            children: <Widget>[
              Icon(Icons.error_outline, size: 16, color: tokens.danger),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _controller.compactError!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ZmoType.caption.copyWith(color: tokens.danger),
                ),
              ),
              TextButton(
                key: const Key('compact-retry'),
                onPressed: _controller.compactSending
                    ? null
                    : () => unawaited(_controller.compact()),
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    } else if (_controller.compactQueued) {
      row = Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          _controller.queuePaused ? '已暂停：恢复发送后自动压缩' : '排队中·不可取消：回合结束后自动压缩',
          key: const Key('compact-queued'),
          style: ZmoType.caption.copyWith(color: tokens.textTertiary),
        ),
      );
    } else if (_controller.compactStatus != null) {
      row = Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          _controller.compactStatus!,
          key: const Key('compact-status'),
          style: ZmoType.caption.copyWith(color: tokens.textSecondary),
        ),
      );
    } else {
      row = null;
    }
    return <Widget>[
      ?row,
      if (_controller.compactAutoNotice)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            '已自动压缩上下文',
            key: const Key('compact-auto'),
            style: ZmoType.caption.copyWith(color: tokens.textTertiary),
          ),
        ),
    ];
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

  static String _formatDuration(int ms) {
    final double seconds = ms / 1000;
    if (seconds >= 60) {
      final int minutes = seconds ~/ 60;
      final int rest = (seconds % 60).round();
      return '$minutes 分 $rest 秒';
    }
    return '${seconds.toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = widget.tokens;
    final ChatBlock block = widget.block;
    final bool hasDuration = block.durationMs != null;
    final String title = hasDuration ? '用时 ${_formatDuration(block.durationMs!)}' : '本回合详情';
    final List<String> details = <String>[
      if (hasDuration) '用时 ${_formatDuration(block.durationMs!)}',
      if ((block.stepCount ?? 0) > 0) '${block.stepCount} 次工具调用',
      if (block.outputTokens != null) '约 ${block.outputTokens} 字',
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
                        Text(title, style: ZmoType.micro.copyWith(color: tokens.textTertiary)),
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
                details.isEmpty ? '本回合详情' : details.join(' · '),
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
