import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_style.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../features/settings/appearance/appearance_scope.dart';

/// 玻璃只允许出现在这四类层；用枚举把范围钉住，避免整屏 blur。
enum ZmoGlassRole {
  /// 首页主位/对话输入条：底色 80%，滚动中可降到 66%（B 阶段接滚动状态）。
  composer(0.80),

  /// 引擎状态读数：小面积 70%。
  capsule(0.70),

  /// 抽屉右缘 14dp 条：48%，抽屉本体仍是实底。
  drawerEdge(0.48),

  /// 底部弹层：90%。
  sheet(0.90);

  const ZmoGlassRole(this.alpha);

  final double alpha;
}

/// 平台/设备是否支持背景模糊。测试或低端策略可在外层关闭，组件自动退实底。
class ZmoGlassCapability extends InheritedWidget {
  const ZmoGlassCapability({super.key, required this.supported, required super.child});

  final bool supported;

  static bool of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<ZmoGlassCapability>()?.supported ?? true;
  }

  @override
  bool updateShouldNotify(ZmoGlassCapability oldWidget) => supported != oldWidget.supported;
}

/// 四类局部玻璃的唯一实现：标准 blur 22 / 弱 blur 12 / 关或平台不支持时退实底。
class ZmoGlassBox extends StatelessWidget {
  const ZmoGlassBox({
    super.key,
    required this.role,
    required this.child,
    this.mode,
    this.borderRadius,
    this.padding,
    this.tintColor,
    this.solidColor,
    this.borderColor,
    this.fallbackBorderColor,
    this.blurSigma,
    this.drawShadow = false,
  });

  final ZmoGlassRole role;
  final Widget child;

  /// 缺省读 [ZmoAppearanceScope]；测试/独立预览可直接指定。
  final ZmoGlassMode? mode;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;

  /// 玻璃底色（默认 surface 的暖中性 tint）。
  final Color? tintColor;

  /// 退实底时的颜色：composer 回 bg，其余回 surface。
  final Color? solidColor;
  final Color? borderColor;

  /// 退实底时的描边；缺省按层选择 line / lineStrong。
  final Color? fallbackBorderColor;
  final double? blurSigma;
  final bool drawShadow;

  static double alphaFor(ZmoGlassMode mode, ZmoGlassRole role) {
    if (!mode.usesBlur) return 1;
    return (role.alpha + mode.alphaBoost).clamp(0, 1);
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final ZmoGlassMode effectiveMode =
        mode ?? ZmoAppearanceScope.maybeOf(context)?.glass ?? ZmoGlassMode.standard;
    final bool supported = ZmoGlassCapability.of(context);
    final bool useGlass = supported && effectiveMode.usesBlur;
    final BorderRadius radius = borderRadius ?? BorderRadius.circular(tokens.radiusMd);
    final Color solid = solidColor ?? (role == ZmoGlassRole.composer ? tokens.bg : tokens.surface);
    final Color tint = tintColor ?? tokens.glassTint;
    final Color fill = useGlass ? tint.withValues(alpha: alphaFor(effectiveMode, role)) : solid;
    final Color line = useGlass
        ? (borderColor ?? tokens.glassBorder)
        : (fallbackBorderColor ??
              borderColor ??
              (role == ZmoGlassRole.composer ? tokens.line : tokens.lineStrong));

    final Widget decorated = DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: radius,
        border: Border.all(color: line),
        boxShadow: useGlass && drawShadow
            ? <BoxShadow>[
                BoxShadow(color: tokens.shadow, blurRadius: 22, offset: const Offset(0, 8)),
              ]
            : null,
      ),
      child: useGlass
          ? Stack(
              children: <Widget>[
                // 内侧 1px 顶高光：不提高 alpha、不加第二层 blur。
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: 1,
                  child: IgnorePointer(child: ColoredBox(color: tokens.glassHighlight)),
                ),
                Padding(padding: padding ?? EdgeInsets.zero, child: child),
              ],
            )
          : Padding(padding: padding ?? EdgeInsets.zero, child: child),
    );

    if (!useGlass) return decorated;

    final double sigma = blurSigma ?? effectiveMode.blurSigma;
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: decorated,
      ),
    );
  }
}
