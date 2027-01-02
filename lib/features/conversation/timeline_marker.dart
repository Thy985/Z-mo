/// timelineMarker wire 行的只读内存模型（不持久化、不进 chat_models schema）。
///
/// 契约（v4 rows.ts）：`{ kind:'timelineMarker', rowId, turnId, createdAt, sourceCommandId?,
/// lane?, marker }`；compact marker = `{ type:'compact', origin:'manual'|'auto',
/// status:'running'|'success'|'failed'|'noop'|'cancelled', tokensBefore?, tokensAfter? }`。
/// 其它 marker 类型（forkNotice/modelChange/goalSet/...）C1a 容错忽略。
class TimelineMarker {
  const TimelineMarker({
    required this.rowId,
    required this.type,
    required this.status,
    this.turnId,
    this.sourceCommandId,
    this.createdAt,
    this.origin,
    this.tokensBefore,
    this.tokensAfter,
  });

  final int rowId;
  final String type;
  final String status;
  final String? turnId;
  final String? sourceCommandId;
  final DateTime? createdAt;

  /// `manual` / `auto`；缺失或未知值记 null（不猜）。
  final String? origin;
  final int? tokensBefore;
  final int? tokensAfter;

  bool get isCompact => type == 'compact';

  /// 仅 compact 且终态 success/cancelled 渲染分隔行。
  bool get renderable => isCompact && (status == 'success' || status == 'cancelled');

  bool get isAuto => origin == 'auto';

  /// 触发方式文案；origin 缺失返回 null（只显示时间、不猜）。
  String? get originLabel {
    if (origin == 'manual') return '手动';
    if (origin == 'auto') return '自动';
    return null;
  }

  static TimelineMarker? fromRow(Map<String, Object?> row) {
    if ('${row['kind'] ?? ''}' != 'timelineMarker') return null;
    final Object? rawRowId = row['rowId'];
    if (rawRowId is! num) return null;
    final Object? marker = row['marker'];
    if (marker is! Map) return null;
    final String type = '${marker['type'] ?? ''}';
    final String status = '${marker['status'] ?? ''}';
    if (type.isEmpty || status.isEmpty) return null;
    final Object? origin = marker['origin'];
    final Object? tokensBefore = marker['tokensBefore'];
    final Object? tokensAfter = marker['tokensAfter'];
    DateTime? createdAt;
    final Object? rawCreated = row['createdAt'];
    if (rawCreated is num) {
      createdAt = DateTime.fromMillisecondsSinceEpoch(rawCreated.toInt());
    } else if (rawCreated is String) {
      createdAt = DateTime.tryParse(rawCreated);
    }
    return TimelineMarker(
      rowId: rawRowId.toInt(),
      type: type,
      status: status,
      turnId: row['turnId'] is String ? row['turnId']! as String : null,
      sourceCommandId: row['sourceCommandId'] is String ? row['sourceCommandId']! as String : null,
      createdAt: createdAt,
      origin: origin == 'manual' || origin == 'auto' ? '$origin' : null,
      tokensBefore: tokensBefore is num ? tokensBefore.toInt() : null,
      tokensAfter: tokensAfter is num ? tokensAfter.toInt() : null,
    );
  }
}
