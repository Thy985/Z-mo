import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../ui/components/zmo_status_capsule.dart';
import '../session/chat_models.dart';
import '../session/session_repository.dart';
import '../session/session_summary.dart';
import '../settings/auth_channel.dart';
import '../settings/byok_channel.dart';
import '../settings/effective_model.dart';
import '../shell/zmo_engine_sheet.dart';
import 'chat_controller.dart';
import 'chat_transport.dart';

/// 会话对话页：消息、流式、思考/工具/摘要、审批与输入主链路。
class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.session,
    required this.repository,
    required this.engine,
    this.initialText,
    this.transportFactory,
    this.byokChannel,
    this.authBackend,
    this.onOpenModel,
    this.onRelogin,
  });

  final ChatSession session;
  final SessionRepository repository;
  final EngineBridge engine;
  final String? initialText;
  final ChatTransportFactory? transportFactory;
  final ByokChannel? byokChannel;
  final AuthBackend? authBackend;

  /// 「切换模型」出口；为空时提示条只说明状态。
  final VoidCallback? onOpenModel;

  /// 「重新登录」出口。
  final VoidCallback? onRelogin;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  late final ChatController _controller = ChatController(
    engine: widget.engine,
    repository: widget.repository,
    session: widget.session,
    initialText: widget.initialText,
    transportFactory: widget.transportFactory,
  );
  late final TextEditingController _input = TextEditingController(text: widget.session.draft);
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();
  bool _atBottom = true;
  EffectiveModel _model = const EffectiveModel();
  String? _modelKey;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
    _scroll.addListener(_onScroll);
    _input.addListener(_onInputChanged);
    unawaited(_controller.initialize());
    unawaited(_loadModel());
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottomSoon());
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _scroll.dispose();
    _input.dispose();
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    _controller.setDraft(_input.text);
    if (mounted) setState(() {});
  }

  void _onControllerChanged() {
    // 真实回合元数据一变（含首帧模型）就重新裁决生效模型。
    final String key =
        '${_controller.session.actualProviderId}/${_controller.session.actualModelId}/'
        '${_controller.session.requestedProviderId}/${_controller.session.requestedModelId}/'
        '${_controller.session.registryFallback}';
    if (key != _modelKey) {
      _modelKey = key;
      unawaited(_loadModel());
    }
    if (_atBottom) _scrollToBottomSoon();
  }

  Future<void> _loadModel() async {
    final ChatSession session = _controller.session;
    final EffectiveModel model = await loadEffectiveModel(
      byokChannel: widget.byokChannel,
      authBackend: widget.authBackend,
      actualProviderId: session.actualProviderId,
      actualModelId: session.actualModelId,
      requestedProviderId: session.requestedProviderId,
      requestedModelId: session.requestedModelId,
      fallbackReported: session.modelFallbackDetected,
    );
    if (!mounted) return;
    setState(() => _model = model);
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
    if (text.isEmpty) return;
    _input.clear();
    await _controller.sendText(text);
    if (_controller.error != null && mounted) {
      _input.text = text;
      _input.selection = TextSelection.collapsed(offset: text.length);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? _) {
        final bool running = _controller.turnActive;
        return Scaffold(
          backgroundColor: tokens.bg,
          appBar: AppBar(
            toolbarHeight: 56,
            titleSpacing: 0,
            backgroundColor: tokens.bg,
            title: Text(
              _controller.session.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.title.copyWith(color: tokens.text),
            ),
            actions: <Widget>[
              if (running)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text('执行中', style: ZmoType.caption.copyWith(color: tokens.accent)),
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
                if (_model.fallbackNotice != null) _modelFallback(tokens, _model.fallbackNotice!),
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
        child: SelectableText(block.text, style: ZmoType.body.copyWith(color: tokens.text)),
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
          SelectableText(
            text.isEmpty ? '正在生成…' : text,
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
    return _Disclosure(
      key: Key('tool-${block.id}'),
      icon: block.status == ChatBlockStatus.failed ? Icons.error_outline : Icons.build_outlined,
      title: block.title ?? '工具',
      subtitle: <String>[
        status,
        block.detail ?? '',
      ].where((String item) => item.isNotEmpty).join(' · '),
      body: block.detail ?? '',
      tokens: tokens,
      danger: block.status == ChatBlockStatus.failed,
    );
  }

  Widget _summaryBlock(ZmoTokens tokens, ChatBlock block) {
    final List<String> parts = <String>[
      if (block.stepCount != null) '${block.stepCount} 步',
      if (block.durationMs != null) '${(block.durationMs! / 1000).toStringAsFixed(1)}s',
      if (block.outputTokens != null) '${block.outputTokens} tokens',
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: <Widget>[
          Expanded(child: Divider(height: 1, color: tokens.line)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              parts.join(' · '),
              style: ZmoType.micro.copyWith(color: tokens.textTertiary),
            ),
          ),
          Expanded(child: Divider(height: 1, color: tokens.line)),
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

  /// 账号未生效（回退 BYOK）：以真实回合模型为准并给出切换/重新登录入口。
  Widget _modelFallback(ZmoTokens tokens, String text) {
    return Container(
      key: const Key('chat-model-fallback'),
      width: double.infinity,
      margin: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.warningSoft,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.info_outline, size: 16, color: tokens.warning),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 4,
            children: <Widget>[
              if (widget.onOpenModel != null)
                TextButton(
                  key: const Key('chat-model-switch'),
                  onPressed: widget.onOpenModel,
                  child: const Text('切换模型'),
                ),
              if (widget.onRelogin != null)
                TextButton(
                  key: const Key('chat-model-relogin'),
                  onPressed: widget.onRelogin,
                  child: const Text('重新登录'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _composer(ZmoTokens tokens, bool running) {
    final bool canRetry = _controller.canRetry && !running;
    return Container(
      decoration: BoxDecoration(
        color: tokens.bg,
        border: Border(top: BorderSide(color: tokens.line)),
      ),
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Align(
            alignment: Alignment.centerLeft,
            child: _modelChip(tokens),
          ),
          const SizedBox(height: 6),
          if (canRetry || _controller.session.lastError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _controller.session.lastError ?? '本回合未完成',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.caption.copyWith(color: tokens.danger),
                    ),
                  ),
                  if (canRetry)
                    TextButton(
                      key: const Key('chat-retry'),
                      onPressed: _controller.retrying ? null : _controller.retry,
                      child: Text(
                        _controller.session.runState == SessionRunState.interrupted ? '继续' : '重试',
                      ),
                    ),
                ],
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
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
                    if (!running) unawaited(_send());
                  },
                ),
              ),
              const SizedBox(width: 8),
              if (running)
                IconButton.filled(
                  key: const Key('chat-stop'),
                  onPressed: _controller.stopping ? null : _controller.stop,
                  style: IconButton.styleFrom(backgroundColor: tokens.danger),
                  icon: Icon(
                    _controller.stopping ? Icons.hourglass_top : Icons.stop_rounded,
                    color: tokens.onAccent,
                  ),
                  tooltip: '停止',
                )
              else
                IconButton.filled(
                  key: const Key('chat-send'),
                  onPressed: _controller.canSend && _input.text.trim().isNotEmpty
                      ? () => unawaited(_send())
                      : null,
                  style: IconButton.styleFrom(
                    backgroundColor: tokens.accent,
                    disabledBackgroundColor: tokens.surfaceSubtle,
                  ),
                  icon: Icon(
                    _controller.sending ? Icons.hourglass_top : Icons.arrow_upward,
                    color: _controller.canSend && _input.text.trim().isNotEmpty
                        ? tokens.onAccent
                        : tokens.textTertiary,
                  ),
                  tooltip: '发送',
                ),
            ],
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
              style: ZmoType.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.expand_more, size: 15, color: tokens.textTertiary),
        ],
      ),
    );
    if (widget.onOpenModel == null) {
      return Container(key: const Key('chat-model-chip'), child: chip);
    }
    return Semantics(
      button: true,
      label: '模型与凭据：${_model.chipLabel}',
      child: Material(
        key: const Key('chat-model-chip'),
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(tokens.radiusXs),
          onTap: widget.onOpenModel,
          child: chip,
        ),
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
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 9),
              child: SizedBox(
                width: double.infinity,
                child: Text(
                  widget.body.isEmpty ? '（无内容）' : widget.body,
                  style: ZmoType.mono.copyWith(fontSize: 11, color: tokens.textSecondary),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
