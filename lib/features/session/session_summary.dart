import 'package:flutter/foundation.dart';

/// 会话摘要：首页最近任务与抽屉共用的最小数据。
///
/// A 阶段还没有会话落库实现，默认仓库返回空列表（真空态），不用假会话填充；
/// B 阶段接入真实存储时只替换 [SessionRepository] 的实现。
@immutable
class SessionSummary {
  const SessionSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
    this.preview,
    this.state = SessionRunState.idle,
  });

  final String id;
  final String title;
  final DateTime updatedAt;

  /// 最后一句/状态句；为空时只显示时间与模型。
  final String? preview;

  final SessionRunState state;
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

/// 会话列表来源；无实现时用 [EmptySessionRepository]，界面显示真空态。
abstract interface class SessionRepository {
  Future<List<SessionSummary>> recent({int limit = 3});
}

class EmptySessionRepository implements SessionRepository {
  const EmptySessionRepository();

  @override
  Future<List<SessionSummary>> recent({int limit = 3}) async => const <SessionSummary>[];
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
