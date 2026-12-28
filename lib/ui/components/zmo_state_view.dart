import 'dart:ui' show PathMetric;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';

/// 空态：虚线框 + 唯一动作；外形必须与正常内容不同。
///
/// 错误态不走这里（用语义色块 + 左侧 2px 实条），避免空/错同构。
class ZmoStateView extends StatelessWidget {
  const ZmoStateView({
    super.key,
    required this.title,
    this.message,
    this.icon = Icons.terminal,
    this.actions = const <Widget>[],
    this.compact = false,
  });

  final String title;
  final String? message;
  final IconData icon;
  final List<Widget> actions;

  /// 抽屉/卡内紧凑版：不画虚线框，只留图形与两行文字。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final Widget content = Padding(
      padding: compact
          ? EdgeInsets.symmetric(horizontal: 12, vertical: 18 * tokens.density)
          : EdgeInsets.symmetric(horizontal: 18, vertical: 26),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: compact ? 36 : 44,
            height: compact ? 36 : 44,
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(tokens.radiusXs),
              border: Border.all(color: tokens.line),
            ),
            child: Icon(icon, size: compact ? 18 : 22, color: tokens.textSecondary),
          ),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: ZmoType.body.copyWith(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: tokens.text,
            ),
          ),
          if (message != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              message!,
              textAlign: TextAlign.center,
              style: ZmoType.caption.copyWith(color: tokens.textSecondary),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (actions.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Wrap(alignment: WrapAlignment.center, spacing: 12, runSpacing: 4, children: actions),
          ],
        ],
      ),
    );
    if (compact) return content;
    return CustomPaint(
      painter: _DashedBorderPainter(color: tokens.lineStrong, radius: tokens.radiusMd),
      child: content,
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final Path path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1),
          Radius.circular(radius),
        ),
      );
    const double dash = 5;
    const double gap = 4;
    for (final PathMetric metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final double next = (distance + dash).clamp(0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance = next + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.radius != radius;
  }
}
