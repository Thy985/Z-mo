import 'package:flutter/foundation.dart';

import 'session_summary.dart';

/// 抽屉与首页共享的会话筛选状态（同源，避免两处分叉）。
@immutable
class SessionFilter {
  const SessionFilter({this.grouping = 'time', this.status = 'all', this.workspace});

  /// 分组方式：time（默认）/ workspace。
  final String grouping;

  /// 状态筛选：all / running / failed / draft。
  final String status;

  /// 工作区筛选：null=全部工作区，'__unrecorded__'=未记录，'__removed__'=已移除的工作区，
  /// 其它为工作区名。
  final String? workspace;

  /// 徽标计数：分组方式不计入（仅视图组织方式，不是筛选条件）。
  int get badge => (status != 'all' ? 1 : 0) + (workspace != null ? 1 : 0);

  bool get isDefault => grouping == 'time' && badge == 0;

  SessionFilter copyWith({
    String? grouping,
    String? status,
    String? workspace,
    bool clearWorkspace = false,
  }) {
    return SessionFilter(
      grouping: grouping ?? this.grouping,
      status: status ?? this.status,
      workspace: clearWorkspace ? null : (workspace ?? this.workspace),
    );
  }
}

/// 已知工作区集合下，会话的工作区是否已从列表移除。
bool isSessionWorkspaceRemoved(SessionSummary session, List<String>? knownWorkspaceNames) {
  final String? ws = session.workspace;
  if (ws == null || ws.isEmpty) return false;
  final List<String>? known = knownWorkspaceNames;
  if (known == null) return false;
  return !known.contains(ws);
}

/// 筛选面板与筛选栏同源的工作区候选项：
/// 默认工作区第一 → 自建按名升序 → 未记录 → 已移除的工作区。
List<(String, String)> workspaceFilterChoices(
  Iterable<SessionSummary> sessions,
  List<String>? knownWorkspaceNames,
) {
  final List<String> names = <String>[];
  final List<String>? known = knownWorkspaceNames;
  if (known != null) {
    if (known.contains('default')) names.add('default');
    final List<String> others = known.where((String n) => n != 'default').toList()..sort();
    names.addAll(others);
  } else {
    final Set<String> seen = <String>{
      for (final SessionSummary s in sessions)
        if (s.workspace != null && s.workspace!.isNotEmpty) s.workspace!,
    };
    if (seen.contains('default')) names.add('default');
    final List<String> others = seen.where((String n) => n != 'default').toList()..sort();
    names.addAll(others);
  }
  final bool hasUnrecorded = sessions.any((SessionSummary s) => s.workspace == null);
  final bool hasRemoved = sessions.any(
    (SessionSummary s) => isSessionWorkspaceRemoved(s, knownWorkspaceNames),
  );
  return <(String, String)>[
    for (final String name in names) (name, workspaceDisplayName(name)),
    if (hasUnrecorded) ('__unrecorded__', kWorkspaceUnrecorded),
    if (hasRemoved) ('__removed__', '已移除的工作区'),
  ];
}

/// 共享状态/工作区筛选判定（不含搜索与归档折叠）。
bool sessionMatchesFilter(
  SessionSummary session,
  SessionFilter filter, {
  required List<String>? knownWorkspaceNames,
}) {
  final bool statusMatch = switch (filter.status) {
    'running' =>
      session.state == SessionRunState.running || session.state == SessionRunState.pending,
    'failed' => session.state == SessionRunState.failed,
    'draft' => session.hasDraft,
    _ => true,
  };
  if (!statusMatch) return false;
  final String? ws = filter.workspace;
  if (ws == null) return true;
  if (ws == '__unrecorded__') return session.workspace == null;
  if (ws == '__removed__') return isSessionWorkspaceRemoved(session, knownWorkspaceNames);
  return session.workspace == ws;
}

String _statusLabel(String status) => switch (status) {
  'running' => '进行中',
  'failed' => '失败',
  'draft' => '草稿',
  _ => '全部',
};

String _workspaceLabel(String? value, List<(String, String)> choices) {
  if (value == null) return '全部工作区';
  for (final (String key, String label) in choices) {
    if (key == value) return label;
  }
  if (value == '__unrecorded__') return kWorkspaceUnrecorded;
  if (value == '__removed__') return '已移除的工作区';
  return workspaceDisplayName(value);
}

/// 一行筛选栏左侧摘要：0 项「全部会话」，1 项状态或工作区，2 项「状态 · 工作区」。
String sessionFilterSummary(SessionFilter filter, List<(String, String)> choices) {
  final String? status = filter.status == 'all' ? null : _statusLabel(filter.status);
  final String? workspace = filter.workspace == null
      ? null
      : _workspaceLabel(filter.workspace, choices);
  if (status == null && workspace == null) return '全部会话';
  if (status == null) return '工作区：$workspace';
  if (workspace == null) return status;
  return '$status · $workspace';
}
