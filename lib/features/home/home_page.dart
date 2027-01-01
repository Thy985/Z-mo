import 'package:material_ui/material_ui.dart';

import '../../core/model/effective_model.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../ui/components/zmo_composer.dart';
import '../../ui/components/zmo_model_fallback.dart';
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
    this.modelPlanStatus = AccountPlanStatus.unknown,
    required this.workspacePath,
    required this.availableBytes,
    required this.sessions,
    this.workspaceNames,
    required this.totalSessions,
    required this.draft,
    required this.canSend,
    required this.onSend,
    required this.onStartEngine,
    required this.onOpenEngine,
    required this.onOpenModel,
    this.onRelogin,
    this.onOpenWorkspaceSettings,
    required this.onOpenDrawer,
    required this.onSessionTap,
    required this.onExample,
  });

  final EngineStatus status;
  final String modelSummary;

  /// 账号不可用、已回退 BYOK 时的提示条；为空表示无需提示。
  final String? modelFallbackNotice;

  /// 当前账号权益状态：决定 unknown 说明行与提示条关闭记忆。
  final AccountPlanStatus modelPlanStatus;
  final String? workspacePath;
  final int? availableBytes;
  final List<SessionSummary> sessions;

  /// 当前已知工作区名（null 表示列表未读到，不判已移除）。
  final List<String>? workspaceNames;

  /// 全部未归档会话数：首页只展示最近 3 条，但入口要报真实总数。
  final int totalSessions;
  final TextEditingController draft;
  final bool canSend;
  final VoidCallback onSend;
  final VoidCallback onStartEngine;
  final VoidCallback onOpenEngine;
  final VoidCallback onOpenModel;
  final VoidCallback? onRelogin;

  /// 首页抬头工作区入口：跳转到工作区设置页（只读回显 + 跳转，不直接更改）。
  final VoidCallback? onOpenWorkspaceSettings;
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
    final String tail = parts.isEmpty ? path : parts.last;
    // 引擎内部默认目录名 `default` 对用户无意义：语义化为「默认工作区」。
    return tail == 'default' ? '默认工作区' : tail;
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
    ZmoFallbackNoticeDismissal.instance.syncStatus(modelPlanStatus);
    return ListView(
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, tokens.homePaddingY, tokens.pagePadding, 28),
      children: <Widget>[
        _WorkbenchHeader(
          workspaceName: _workspaceName,
          workspacePath: workspacePath,
          availableBytes: availableBytes,
          onOpenWorkspaceSettings: onOpenWorkspaceSettings,
        ),
        SizedBox(height: tokens.homeGap),
        if (_banner(context) != null) ...<Widget>[
          _banner(context)!,
          SizedBox(height: tokens.homeGap),
        ],
        // 回退提示放在主位之前：360dp + 大字号下 ListView 懒构建时也不会被挤到屏幕外。
        if (modelFallbackNotice != null)
          ListenableBuilder(
            listenable: ZmoFallbackNoticeDismissal.instance,
            builder: (BuildContext context, Widget? _) {
              if (!ZmoFallbackNoticeDismissal.instance.shouldShow(modelPlanStatus)) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: EdgeInsets.only(bottom: tokens.homeGap),
                child: ZmoModelFallbackNotice(
                  key: const Key('home-model-fallback'),
                  text: modelFallbackNotice!,
                  planStatus: modelPlanStatus,
                  onSwitch: onOpenModel,
                  onRelogin: onRelogin,
                  switchKey: const Key('home-model-switch'),
                  reloginKey: const Key('home-model-relogin'),
                  closeKey: const Key('home-model-fallback-close'),
                ),
              );
            },
          ),
        ZmoHeroComposer(
          key: const Key('home-hero'),
          controller: draft,
          canSend: canSend,
          modelSummary: modelSummary,
          onSend: onSend,
          onStartEngine: status.canStartEngine ? onStartEngine : null,
          onOpenModel: onOpenModel,
          blockedReason: status.canSend ? null : _blockedReason,
        ),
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
        if (sessions.isNotEmpty)
          _HomeSessionFilter(
            sessions: sessions,
            workspaceNames: workspaceNames,
            onSessionTap: onSessionTap,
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
          ),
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
    required this.availableBytes,
    this.onOpenWorkspaceSettings,
  });

  final String workspaceName;
  final String? workspacePath;
  final int? availableBytes;
  final VoidCallback? onOpenWorkspaceSettings;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final String space = availableBytes == null
            ? '空间未知'
            : '设备剩余 ${formatSpaceBytes(availableBytes)}';
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: <Widget>[
              Flexible(
                child: Tooltip(
                  message: workspacePath ?? '尚未读取到工作区路径',
                  child: Semantics(
                    button: onOpenWorkspaceSettings != null,
                    label: '工作区 $workspaceName，点击更改',
                    child: Material(
                      color: tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(tokens.radiusXs),
                      child: InkWell(
                        key: const Key('home-workspace-entry'),
                        onTap: onOpenWorkspaceSettings,
                        borderRadius: BorderRadius.circular(tokens.radiusXs),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 190, minHeight: 44),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(tokens.radiusXs),
                              border: Border.all(color: tokens.line),
                            ),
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
                                    softWrap: false,
                                    style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                                  ),
                                ),
                                const SizedBox(width: 2),
                                Icon(Icons.chevron_right, size: 14, color: tokens.textTertiary),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  space,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  softWrap: false,
                  style: ZmoType.monoOf(11.5, color: tokens.textTertiary),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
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

class _HomeSessionFilter extends StatefulWidget {
  const _HomeSessionFilter({
    required this.sessions,
    this.workspaceNames,
    required this.onSessionTap,
  });

  final List<SessionSummary> sessions;
  final List<String>? workspaceNames;
  final ValueChanged<SessionSummary> onSessionTap;

  @override
  State<_HomeSessionFilter> createState() => _HomeSessionFilterState();
}

class _HomeSessionFilterState extends State<_HomeSessionFilter> {
  String _filter = 'all';
  String? _workspaceFilter;

  bool _isKnownWorkspace(String name) {
    final List<String>? known = widget.workspaceNames;
    if (known == null) return true;
    return known.contains(name);
  }

  bool _isRemovedWorkspace(SessionSummary s) =>
      s.workspace != null && !_isKnownWorkspace(s.workspace!);

  bool _matches(SessionSummary s) {
    final bool statusMatch = switch (_filter) {
      'running' => s.state == SessionRunState.running || s.state == SessionRunState.pending,
      'failed' => s.state == SessionRunState.failed,
      'draft' => s.hasDraft,
      _ => true,
    };
    if (!statusMatch) return false;
    final String? wsFilter = _workspaceFilter;
    if (wsFilter == null) return true;
    if (wsFilter == '__unrecorded__') return s.workspace == null;
    if (wsFilter == '__removed__') return _isRemovedWorkspace(s);
    return s.workspace == wsFilter;
  }

  List<(String, String)> _workspaceChoices() {
    final List<String> names = <String>[];
    final List<String>? known = widget.workspaceNames;
    if (known != null) {
      if (known.contains('default')) names.add('default');
      final List<String> others = known.where((String n) => n != 'default').toList()..sort();
      names.addAll(others);
    } else {
      final Set<String> seen = <String>{
        for (final SessionSummary s in widget.sessions)
          if (s.workspace != null) s.workspace!,
      };
      final List<String> others = seen.where((String n) => n != 'default').toList()..sort();
      if (seen.contains('default')) names.add('default');
      names.addAll(others);
    }
    final bool hasUnrecorded = widget.sessions.any((SessionSummary s) => s.workspace == null);
    final bool hasRemoved = widget.sessions.any(_isRemovedWorkspace);
    final List<(String, String)> choices = <(String, String)>[
      for (final String name in names) (name, workspaceDisplayName(name)),
      if (hasUnrecorded) ('__unrecorded__', kWorkspaceUnrecorded),
      if (hasRemoved) ('__removed__', '已移除的工作区'),
    ];
    return choices;
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final List<SessionSummary> filtered = widget.sessions
        .where(_matches)
        .take(3)
        .toList(growable: false);
    final List<(String, String)> options = <(String, String)>[
      ('all', '全部'),
      ('running', '进行中'),
      ('failed', '失败'),
      ('draft', '草稿'),
    ];
    final List<(String, String)> wsChoices = _workspaceChoices();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final (String id, String label) in options)
              InkWell(
                key: Key('home-filter-$id'),
                borderRadius: BorderRadius.circular(tokens.radiusXs),
                onTap: () => setState(() => _filter = id),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: _filter == id ? tokens.accentSoft : tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(tokens.radiusXs),
                      ),
                      child: Text(
                        label,
                        style: ZmoType.caption.copyWith(
                          color: _filter == id ? tokens.text : tokens.textSecondary,
                          fontWeight: _filter == id ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (wsChoices.length >= 2) ...<Widget>[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final (String? value, String label) in <(String?, String)>[
                (null, '全部工作区'),
                ...wsChoices,
              ])
                InkWell(
                  key: Key(
                    value == null
                        ? 'home-workspace-filter-all'
                        : value == '__unrecorded__'
                        ? 'home-workspace-filter-unrecorded'
                        : value == '__removed__'
                        ? 'home-workspace-filter-removed'
                        : 'home-workspace-filter-$value',
                  ),
                  borderRadius: BorderRadius.circular(tokens.radiusXs),
                  onTap: () => setState(() => _workspaceFilter = value),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: _workspaceFilter == value
                              ? tokens.accentSoft
                              : tokens.surfaceSubtle,
                          borderRadius: BorderRadius.circular(tokens.radiusXs),
                        ),
                        child: Text(
                          label,
                          style: ZmoType.caption.copyWith(
                            color: _workspaceFilter == value ? tokens.text : tokens.textSecondary,
                            fontWeight: _workspaceFilter == value
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
        const SizedBox(height: 4),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text('没有匹配的会话', style: ZmoType.caption.copyWith(color: tokens.textTertiary)),
          )
        else
          for (final SessionSummary session in filtered) ...<Widget>[
            _RecentRow(session: session, onTap: () => widget.onSessionTap(session)),
          ],
      ],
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
              if (session.pinned) ...<Widget>[
                Container(
                  key: Key('home-pin-${session.id}'),
                  width: 3,
                  height: 28,
                  decoration: BoxDecoration(
                    color: tokens.accent,
                    borderRadius: BorderRadius.circular(1.5),
                  ),
                ),
                const SizedBox(width: 5),
              ],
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
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            '${workspaceDisplayName(session.workspace)} · '
                            '${sessionRelativeTime(session.updatedAt)} · ${session.state.label}'
                            '${session.preview == null ? '' : ' · ${session.preview}'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                          ),
                        ),
                        if (session.hasDraft) ...<Widget>[
                          const SizedBox(width: 6),
                          Container(
                            key: Key('home-draft-${session.id}'),
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: tokens.accentSoft,
                              borderRadius: BorderRadius.circular(tokens.radiusXs),
                            ),
                            child: Text(
                              '草稿',
                              style: ZmoType.micro.copyWith(color: tokens.textSecondary),
                            ),
                          ),
                        ],
                      ],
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
