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
  });

  final String id;
  final String title;
  final DateTime updatedAt;

  /// 最后一句/状态句；为空时只显示时间与模型。
  final String? preview;

  final SessionRunState state;

  /// 未读点：B1 打开会话即清除；后续后台回合可复用。
  final bool unread;
}

enum SessionRunState {
  idle('已完成'),
  running('执行中'),
  pending('待确认'),
  interrupted('上次运行中断'),
  failed('上次执行失败');

  const SessionRunState(this.label);

  final String label;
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
