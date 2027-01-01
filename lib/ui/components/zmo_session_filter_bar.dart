import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../features/session/session_filter.dart';

/// 抽屉与首页共用的一行筛选栏（高 48dp，≤56dp）：
/// 左侧筛选摘要 + 右侧「筛选」按钮（带 0/1/2 徽标）+ 徽标>0 时「清除筛选」。
class ZmoSessionFilterBar extends StatelessWidget {
  const ZmoSessionFilterBar({
    super.key,
    required this.filter,
    required this.choices,
    required this.onOpen,
    required this.onReset,
    required this.keyPrefix,
  });

  final SessionFilter filter;
  final List<(String, String)> choices;
  final VoidCallback onOpen;
  final VoidCallback onReset;

  /// 'drawer' 或 'home'，用于生成稳定测试 key。
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final int badge = filter.badge;
    final String summary = sessionFilterSummary(filter, choices);
    return Semantics(
      container: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44, maxHeight: 56),
        child: Container(
          height: 48,
          padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding),
          decoration: BoxDecoration(
            color: tokens.bg,
            border: Border(
              top: BorderSide(color: tokens.line),
              bottom: BorderSide(color: tokens.line),
            ),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  summary,
                  key: Key('$keyPrefix-filter-summary'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ZmoType.label.copyWith(color: tokens.textSecondary),
                ),
              ),
              const SizedBox(width: 6),
              Semantics(
                button: true,
                label: '筛选会话，已选 $badge 项',
                child: InkWell(
                  key: Key('$keyPrefix-filter-open'),
                  borderRadius: BorderRadius.circular(tokens.radiusXs),
                  onTap: onOpen,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44, minWidth: 64),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(Icons.tune, size: 16, color: tokens.textSecondary),
                          const SizedBox(width: 5),
                          Text('筛选', style: ZmoType.label.copyWith(color: tokens.text)),
                          if (badge > 0) ...<Widget>[
                            const SizedBox(width: 5),
                            Container(
                              key: Key('$keyPrefix-filter-badge'),
                              constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              decoration: BoxDecoration(
                                color: tokens.accent,
                                borderRadius: BorderRadius.circular(tokens.radiusXs),
                              ),
                              child: Text(
                                '$badge',
                                style: ZmoType.micro.copyWith(color: tokens.onAccent),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (badge > 0)
                IconButton(
                  key: Key('$keyPrefix-filter-reset'),
                  onPressed: onReset,
                  tooltip: '清除筛选',
                  icon: Icon(Icons.close, size: 18, color: tokens.textTertiary),
                  style: IconButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    foregroundColor: tokens.textTertiary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
