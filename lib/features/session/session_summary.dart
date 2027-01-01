import 'package:flutter/foundation.dart';

/// 会话摘要：首页最近任务与抽屉共用的最小数据。
///
/// 由 [ChatSession.toSummary] 生成；B1 起来自本地持久化会话，绝不放假数据。
@immutable
class SessionSummary {
  const SessionSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
    this.preview,
    this.state = SessionRunState.idle,
    this.unread = false,
    this.pinned = false,
    this.archivedAt,
    this.hasDraft = false,
    this.matchSnippet,
    this.workspace,
  });

  final String id;
  final String title;
  final DateTime updatedAt;

  /// 最后一句/状态句；为空时只显示时间与模型。
  final String? preview;

  final SessionRunState state;

  /// 未读点：B1 打开会话即清除；后续后台回合可复用。
  final bool unread;

  /// 置顶优先于 updatedAt 排序；置顶不改 updatedAt。
  final bool pinned;

  /// 归档时间（ISO8601）；非空即已归档。
  final String? archivedAt;

  bool get archived => archivedAt != null;

  /// 有非空草稿时列表显示「草稿」徽标。
  final bool hasDraft;

  /// 搜索命中片段（≤ 80 字符）；仅搜索结果使用。
  final String? matchSnippet;

  /// 创建会话时所在工作区名（schema v5，可选）；null = 未记录。
  final String? workspace;

  SessionSummary withSnippet(String? snippet) => SessionSummary(
    id: id,
    title: title,
    updatedAt: updatedAt,
    preview: preview,
    state: state,
    unread: unread,
    pinned: pinned,
    archivedAt: archivedAt,
    hasDraft: hasDraft,
    matchSnippet: snippet,
    workspace: workspace,
  );
}

/// 未记录工作区的旧会话分组/筛选显示名。
const String kWorkspaceUnrecorded = '未记录';

/// 工作区展示名：default → 默认工作区，null → 未记录，其余原样。
String workspaceDisplayName(String? workspace) {
  if (workspace == null || workspace.trim().isEmpty) return kWorkspaceUnrecorded;
  return workspace == 'default' ? '默认工作区' : workspace;
}

enum SessionRunState {
  idle('已完成'),
  running('执行中'),
  pending('待确认'),
  interrupted('已停止，可继续'),
  failed('已停止，可继续');

  const SessionRunState(this.label);

  final String label;
}

/// 平衡剥离 `{...}` JSON 片段（支持嵌套花括号与字符串内的花括号）；
/// 未闭合时剥到字符串末尾，保证冷启动旧预览也不露内部命令。
String stripBalancedBraces(String input) {
  final StringBuffer out = StringBuffer();
  int depth = 0;
  bool inString = false;
  bool escaped = false;
  for (final int code in input.runes) {
    final String ch = String.fromCharCode(code);
    if (depth > 0) {
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == '\\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
        continue;
      }
      if (ch == '{') {
        depth += 1;
        continue;
      }
      if (ch == '}') {
        depth -= 1;
        continue;
      }
      continue;
    }
    if (ch == '{') {
      depth = 1;
      continue;
    }
    out.write(ch);
  }
  return out.toString();
}

/// 预览脱敏：只保留助手人话，剥离工具 JSON、反引号与内部绝对路径。
String? sanitizeSessionPreview(String raw) {
  String text = raw.trim();
  if (text.isEmpty) return null;
  // 去掉工具行 JSON：`Bash {…}`（含嵌套花括号）与残余的 `{…}` / 未闭合 `{`。
  text = text.replaceAll(RegExp(r'\bBash\s*\{'), 'Bash{');
  text = stripBalancedBraces(text);
  text = text.replaceAll('Bash{', ' ');
  text = text.replaceAll(RegExp(r'\bBash\b'), ' ');
  text = text.replaceAll('`', '');
  // 绝对路径替换为「该文件」，避免泄露内部目录
  text = text.replaceAll(RegExp(r'(?:/data|/sdcard|~/)[^\s，。；、]*'), '该文件');
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) return null;
  return text.length > 80 ? text.substring(0, 80) : text;
}

/// 相对时间：只用于最近任务次行；超过 7 天显示日期。
String sessionRelativeTime(DateTime time, {DateTime? now}) {
  final DateTime reference = now ?? DateTime.now();
  final Duration diff = reference.difference(time);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays == 1) return '昨天';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  final String month = time.month.toString().padLeft(2, '0');
  final String day = time.day.toString().padLeft(2, '0');
  return '${time.year}-$month-$day';
}
