import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import 'zmo_glass.dart';

/// 首页与对话页共用的胶囊输入壳：大圆角（radiusXl）+ composer 玻璃 + 浮动阴影。
///
/// 不新增玻璃角色，沿用 [ZmoGlassRole.composer]（alpha 0.80 / blur 22·12·0）。
class ZmoComposerShell extends StatelessWidget {
  const ZmoComposerShell({super.key, required this.child, this.padding = const EdgeInsets.all(6)});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return ZmoGlassBox(
      role: ZmoGlassRole.composer,
      borderRadius: BorderRadius.circular(tokens.radiusXl),
      tintColor: tokens.surface,
      solidColor: tokens.surface,
      borderColor: tokens.glassBorder,
      fallbackBorderColor: tokens.line,
      drawShadow: true,
      padding: padding,
      child: child,
    );
  }
}
