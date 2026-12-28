import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../ui/components/zmo_composer.dart';
import '../../ui/components/zmo_state_view.dart';
import '../session/session_summary.dart';

/// 首页：工作台读数 → 新会话主位 → 最近任务（≤3）→ 全部会话入口 → 安全说明。
///
/// 会话、工作区、空间全部来自真实来源；取不到就显示「未知」，不用假数据填充。
class HomePage extends StatelessWidget {
  const HomePage({
    super.key,
    required this.status,
    required this.modelSummary,
    this.modelFallbackNotice,
    required this.workspacePath,
    required this.availableBytes,
    required this.sessions,
    required this.totalSessions,
    required this.draft,
    required this.canSend,
    required this.onSend,
    required this.onStartEngine,
    required this.onOpenEngine,
    required this.onOpenModel,
    this.onRelogin,
    required this.onOpenDrawer,
    required this.onSessionTap,
    required this.onExample,
  });

  final EngineStatus status;
  final String modelSummary;

  /// 账号不可用、已回退 BYOK 时的提示条；为空表示无需提示。
  final String? modelFallbackNotice;
  final String? workspacePath;
  final int? availableBytes;
  final List<SessionSummary> sessions;

  /// 全部未归档会话数：首页只展示最近 3 条，但入口要报真实总数。
  final int totalSessions;
  final TextEditingController draft;
  final bool canSend;
  final VoidCallback onSend;
  final VoidCallback onStartEngine;
  final VoidCallback onOpenEngine;
  final VoidCallback onOpenModel;
  final VoidCallback? onRelogin;
  final VoidCallback onOpenDrawer;
  final ValueChanged<SessionSummary> onSessionTap;
  final ValueChanged<String> onExample;

  String get _workspaceName {
    final String? path = workspacePath;
    if (path == null || path.isEmpty) return '工作区未知';
    final List<String> parts = path
        .split(RegExp(r'[\\/]'))
        .where((String part) => part.isNotEmpty)
        .toList(growable: false);
    return parts.isEmpty ? path : parts.last;
  }

  String get _blockedReason {
    if (status.state == EngineState.installing) return '正在准备运行时，完成后可发送。';
    if (status.state == EngineState.starting) return '引擎启动中，稍候可发送。';
    if (status.state == EngineState.stopping) return '引擎正在停止，稍后可重新启动。';
    if (status.state == EngineState.notInstalled) return '运行时未准备，启动后才能发送。';
    if (status.state == EngineState.stopped) return '引擎已停止，启动后可以发送。';
    if (status.state == EngineState.prepared) return '引擎尚未启动，启动后可以发送。';
    if (status.state == EngineState.failed) return '引擎异常，发送已暂停。';
    return '引擎未就绪，启动后可发送。';
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, tokens.homePaddingY, tokens.pagePadding, 28),
      children: <Widget>[
        _WorkbenchHeader(
          workspaceName: _workspaceName,
          workspacePath: workspacePath,
          status: status,
          availableBytes: availableBytes,
          onOpenEngine: onOpenEngine,
        ),
        SizedBox(height: tokens.homeGap),
        if (_banner(context) != null) ...<Widget>[
          _banner(context)!,
          SizedBox(height: tokens.homeGap),
        ],
        ZmoHeroComposer(
          key: const Key('home-hero'),
          controller: draft,
          canSend: canSend,
          modelSummary: modelSummary,
          workspaceName: _workspaceName,
          onSend: onSend,
          onStartEngine: status.canStartEngine ? onStartEngine : null,
          onOpenModel: onOpenModel,
          blockedReason: status.canSend ? null : _blockedReason,
        ),
        if (modelFallbackNotice != null) ...<Widget>[
          const SizedBox(height: 8),
          _ModelFallbackNotice(
            text: modelFallbackNotice!,
            onOpenModel: onOpenModel,
            onRelogin: onRelogin,
          ),
        ],
        SizedBox(height: tokens.homeGap),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '最近任务',
                style: ZmoType.label.copyWith(color: tokens.text, fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              key: const Key('home-all-sessions'),
              onPressed: onOpenDrawer,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text('全部 $totalSessions 个'),
                  const SizedBox(width: 2),
                  const Icon(Icons.chevron_right, size: 16),
                ],
              ),
            ),
          ],
        ),
        if (sessions.isEmpty)
          ZmoStateView(
            key: const Key('home-empty'),
            title: '还没有会话',
            message: '描述一件要改的事，或从示例开始。',
            actions: <Widget>[
              for (final String example in const <String>['修复登录 401', '加一个深色主题', '读一遍这个仓库'])
                TextButton(
                  key: Key('home-example-$example'),
                  onPressed: () => onExample(example),
                  child: Text(example),
                ),
            ],
          )
        else
          for (final SessionSummary session in sessions.take(3)) ...<Widget>[
            _RecentRow(session: session, onTap: () => onSessionTap(session)),
          ],
        SizedBox(height: tokens.homeGap),
        Row(
          children: <Widget>[
            Icon(Icons.shield_outlined, size: 14, color: tokens.textTertiary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                workspacePath == null
                    ? '选择工作区后，Agent 只在这个目录里读写'
                    : '在 $_workspaceName 内读写 · 发送前可查看上下文',
                style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget? _banner(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    if (status.state == EngineState.failed) {
      return _Banner(
        icon: Icons.error_outline,
        color: tokens.danger,
        text: '引擎异常，发送已暂停。',
        actionLabel: '查看详情',
        onAction: onOpenEngine,
      );
    }
    if (status.state == EngineState.notInstalled) {
      return _Banner(
        icon: Icons.error_outline,
        color: tokens.danger,
        text: '运行时未准备，启动后才能发送。',
        actionLabel: '启动',
        onAction: onStartEngine,
      );
    }
    if (availableBytes != null && availableBytes! < 1024 * 1024 * 1024) {
      return _Banner(
        icon: Icons.warning_amber_outlined,
        color: tokens.warning,
        text: '剩余空间 ${formatSpaceBytes(availableBytes)}，建议清理缓存。',
      );
    }
    if (status.state == EngineState.starting || status.state == EngineState.installing) {
      return _Banner(
        icon: Icons.play_circle_outline,
        color: tokens.accent,
        text: status.detail.isEmpty ? '引擎启动中…' : status.detail,
      );
    }
    if (status.state == EngineState.stopped || status.state == EngineState.prepared) {
      return _Banner(
        icon: Icons.stop_circle_outlined,
        color: tokens.textTertiary,
        text: '引擎已停止，发送前需要启动。',
        actionLabel: '启动引擎',
        onAction: onStartEngine,
      );
    }
    return null;
  }
}

/// 1024 进制，保留一位小数；取不到返回「空间未知」。
String formatSpaceBytes(int? bytes) {
  if (bytes == null || bytes <= 0) return '空间未知';
  const int gb = 1024 * 1024 * 1024;
  const int mb = 1024 * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)} GB';
  return '${(bytes / mb).round()} MB';
}

class _WorkbenchHeader extends StatelessWidget {
  const _WorkbenchHeader({
    required this.workspaceName,
    required this.workspacePath,
    required this.status,
    required this.availableBytes,
    required this.onOpenEngine,
  });

  final String workspaceName;
  final String? workspacePath;
  final EngineStatus status;
  final int? availableBytes;
  final VoidCallback onOpenEngine;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final Color led = switch (status.phase) {
      ZmoEnginePhase.idle => tokens.textTertiary,
      ZmoEnginePhase.busy => tokens.accent,
      ZmoEnginePhase.bad => tokens.danger,
    };
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact = constraints.maxWidth < 356;
        final String space = availableBytes == null
            ? '空间未知'
            : compact
            ? formatSpaceBytes(availableBytes)
            : '${formatSpaceBytes(availableBytes)} 可用';
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 38),
          child: Row(
            children: <Widget>[
              Tooltip(
                message: workspacePath ?? '尚未读取到工作区路径',
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 150),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.folder_outlined, size: 14, color: tokens.textTertiary),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          workspaceName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(width: 8),
              Container(width: 1, height: 12, color: tokens.line),
              const SizedBox(width: 8),
              InkWell(
                key: const Key('home-engine-readout'),
                onTap: onOpenEngine,
                borderRadius: BorderRadius.circular(tokens.radiusXs),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: led,
                          borderRadius: BorderRadius.circular(1),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        status.phaseLabel,
                        maxLines: 1,
                        style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                      ),
                    ],
                  ),
                ),
              ),
              const Spacer(),
              Text(space, maxLines: 1, style: ZmoType.monoOf(11.5, color: tokens.textTertiary)),
            ],
          ),
        );
      },
    );
  }
}

/// 账号未生效（回退 BYOK）提示：说明真实生效模型，并给出切换/重新登录入口。
class _ModelFallbackNotice extends StatelessWidget {
  const _ModelFallbackNotice({
    required this.text,
    required this.onOpenModel,
    this.onRelogin,
  });

  final String text;
  final VoidCallback onOpenModel;
  final VoidCallback? onRelogin;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Container(
      key: const Key('home-model-fallback'),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        color: tokens.warningSoft,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.info_outline, size: 15, color: tokens.warning),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
          TextButton(
            key: const Key('home-model-switch'),
            onPressed: onOpenModel,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('切换模型'),
          ),
          if (onRelogin != null)
            TextButton(
              key: const Key('home-model-relogin'),
              onPressed: onRelogin,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('重新登录'),
            ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {  const _Banner({
    required this.icon,
    required this.color,
    required this.text,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final Color color;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 7),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.line)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
          if (actionLabel != null && onAction != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(actionLabel!),
            ),
        ],
      ),
    );
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow({required this.session, required this.onTap});

  final SessionSummary session;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final Color dot = switch (session.state) {
      SessionRunState.running => tokens.accent,
      SessionRunState.pending => tokens.warning,
      SessionRunState.interrupted => tokens.warning,
      SessionRunState.failed => tokens.danger,
      SessionRunState.idle => tokens.textTertiary,
    };
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: tokens.surfaceSubtle,
        child: Container(
          constraints: BoxConstraints(minHeight: tokens.recentRowHeight),
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 9),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: tokens.line)),
          ),
          child: Row(
            children: <Widget>[
              if (session.state != SessionRunState.idle) ...<Widget>[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(color: dot, borderRadius: BorderRadius.circular(1)),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        if (session.unread) ...<Widget>[
                          Container(
                            key: Key('unread-${session.id}'),
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(color: tokens.accent, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            session.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ZmoType.body.copyWith(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.text,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${sessionRelativeTime(session.updatedAt)} · ${session.state.label}'
                      '${session.preview == null ? '' : ' · ${session.preview}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 16, color: tokens.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}
