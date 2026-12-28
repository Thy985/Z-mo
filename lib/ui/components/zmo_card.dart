import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';

/// 区块：透明底 + 1px 线，圆角 r-md，无阴影；卡内不再套同材质卡。
class ZmoCard extends StatelessWidget {
  const ZmoCard({
    super.key,
    required this.child,
    this.padding,
    this.onTap,
    this.borderColor,
    this.semanticLabel,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final VoidCallback? onTap;
  final Color? borderColor;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final BorderRadius radius = BorderRadius.circular(tokens.radiusMd);
    final Widget body = Padding(
      padding: padding ?? EdgeInsets.all(tokens.cardPadding),
      child: child,
    );
    final Widget framed = DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.transparent,
        borderRadius: radius,
        border: Border.all(color: borderColor ?? tokens.line),
      ),
      child: onTap == null
          ? body
          : Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: radius,
                onTap: onTap,
                splashColor: tokens.surfaceSubtle,
                child: body,
              ),
            ),
    );
    if (semanticLabel == null) return framed;
    return Semantics(label: semanticLabel, container: true, child: framed);
  }
}

/// 分组小标题：10.5/600 正字距，全大写风格；不用它当正文。
class ZmoSectionLabel extends StatelessWidget {
  const ZmoSectionLabel(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(2, 0, 2, 6 * tokens.density),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              text,
              style: ZmoType.micro.copyWith(color: tokens.textTertiary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
