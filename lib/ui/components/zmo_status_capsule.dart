import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import 'zmo_glass.dart';

/// 引擎读数：6dp 方形灯 + ≤4 个汉字，点击进引擎详情。
///
/// 产品状态由 [EngineStatusView] 聚合；颜色不单独表意，灯与文字必须同时出现。
/// 语义节点排除可见文字，只播报一次「引擎运行中，可发送」这类完整描述。
/// 例外：顶栏胶囊是玻璃四类层之一，其余地方需要读数时用纯文本。
class ZmoStatusCapsule extends StatelessWidget {
  const ZmoStatusCapsule({super.key, required this.status, this.onTap});

  final EngineStatus status;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final ZmoEnginePhase phase = status.phase;
    final Color fg = switch (phase) {
      ZmoEnginePhase.idle => tokens.textSecondary,
      ZmoEnginePhase.busy => tokens.accent,
      ZmoEnginePhase.bad => tokens.danger,
    };
    final Color fill = switch (phase) {
      ZmoEnginePhase.idle => tokens.surface,
      ZmoEnginePhase.busy => tokens.accentSoft,
      ZmoEnginePhase.bad => tokens.dangerSoft,
    };
    final Color tint = switch (phase) {
      ZmoEnginePhase.idle => tokens.glassTint,
      ZmoEnginePhase.busy => tokens.accentSoft,
      ZmoEnginePhase.bad => tokens.dangerSoft,
    };
    final Color border = switch (phase) {
      ZmoEnginePhase.idle => tokens.line,
      ZmoEnginePhase.busy => tokens.accent.withValues(alpha: 0.42),
      ZmoEnginePhase.bad => tokens.danger.withValues(alpha: 0.32),
    };
    final Widget capsule = ZmoGlassBox(
      role: ZmoGlassRole.capsule,
      borderRadius: BorderRadius.circular(tokens.radiusXs),
      tintColor: tint,
      solidColor: fill,
      borderColor: phase == ZmoEnginePhase.idle ? null : border,
      fallbackBorderColor: border,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: SizedBox(
        height: 32,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, borderRadius: BorderRadius.circular(1)),
            ),
            const SizedBox(width: 7),
            Text(
              status.phaseLabel,
              style: ZmoType.caption.copyWith(color: fg, fontWeight: FontWeight.w500),
              maxLines: 1,
            ),
          ],
        ),
      ),
    );

    return Semantics(
      button: onTap != null,
      label: status.phaseSemanticsLabel,
      hint: onTap != null ? '打开引擎详情' : null,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(tokens.radiusXs),
          onTap: onTap,
          child: SizedBox(height: 44, child: Center(widthFactor: 1, child: capsule)),
        ),
      ),
    );
  }
}
