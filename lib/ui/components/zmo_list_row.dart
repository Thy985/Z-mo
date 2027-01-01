import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';

/// 设置/列表行：leading 19 图标、标题、可选副标题、右值与 chevron。
///
/// 行高来自 token（纸墨 56 / 石墨 50 / 暖砂 59），触控高度不低于 44。
class ZmoListRow extends StatelessWidget {
  const ZmoListRow({
    super.key,
    required this.title,
    this.icon,
    this.subtitle,
    this.subtitleMono = false,
    this.value,
    this.valueMono = false,
    this.onTap,
    this.trailing,
    this.chevron = false,
    this.danger = false,
    this.padding,
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final bool subtitleMono;
  final String? value;
  final bool valueMono;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool chevron;
  final bool danger;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final Color titleColor = danger ? tokens.danger : tokens.text;
    final Color iconColor = danger ? tokens.danger : tokens.textSecondary;
    final Widget content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: tokens.listRowHeight),
      child: Padding(
        padding: padding ?? EdgeInsets.symmetric(horizontal: 14 * tokens.density, vertical: 8),
        child: Row(
          children: <Widget>[
            if (icon != null) ...<Widget>[
              SizedBox(width: 28, child: Icon(icon, size: 19, color: iconColor)),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    style: ZmoType.body.copyWith(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      color: titleColor,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: subtitleMono
                          ? ZmoType.monoOf(12, color: tokens.textTertiary)
                          : ZmoType.caption.copyWith(color: tokens.textTertiary),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            if (value != null)
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    value!,
                    textAlign: TextAlign.right,
                    style: (valueMono ? ZmoType.monoOf(12) : ZmoType.caption).copyWith(
                      color: tokens.textTertiary,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            if (trailing != null) ...<Widget>[const SizedBox(width: 4), trailing!],
            if (chevron) ...<Widget>[
              const SizedBox(width: 2),
              Icon(Icons.chevron_right, size: 18, color: tokens.textTertiary),
            ],
          ],
        ),
      ),
    );

    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: tokens.surfaceSubtle,
        highlightColor: tokens.surfaceSubtle,
        child: content,
      ),
    );
  }
}

/// 分组卡：1px 外框 + 行间 1px 线（从文字左缘缩进），无阴影。
class ZmoListGroup extends StatelessWidget {
  const ZmoListGroup({super.key, required this.children, this.padding});

  final List<Widget> children;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final List<Widget> rows = <Widget>[];
    for (int i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(Divider(height: 1, thickness: 1, color: tokens.line, indent: 14 * tokens.density));
      }
      rows.add(children[i]);
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.line),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        child: Padding(
          padding: padding ?? EdgeInsets.zero,
          child: Column(mainAxisSize: MainAxisSize.min, children: rows),
        ),
      ),
    );
  }
}
