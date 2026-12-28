import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/core/theme/zmo_tokens.dart';

/// WCAG 相对亮度对比度。
double contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  final double lighter = la > lb ? la : lb;
  final double darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  test('三套风格 × 明暗：色板、圆角、密度与玻璃默认齐全', () {
    final Set<Color> backgrounds = <Color>{};
    for (final ZmoStyle style in ZmoStyle.values) {
      for (final Brightness brightness in Brightness.values) {
        final ZmoTokens tokens = ZmoTokens.resolve(style, brightness);
        expect(tokens.style, style);
        expect(tokens.brightness, brightness);
        backgrounds.add(tokens.bg);

        expect(tokens.radiusXs, lessThan(tokens.radiusSm));
        expect(tokens.radiusSm, lessThan(tokens.radiusMd));
        expect(tokens.radiusMd, lessThan(tokens.radiusLg));
        expect(tokens.radiusLg, lessThan(tokens.radiusXl));

        expect(contrast(tokens.text, tokens.surface), greaterThanOrEqualTo(7));
        expect(contrast(tokens.textSecondary, tokens.surface), greaterThanOrEqualTo(4.5));
        expect(contrast(tokens.textTertiary, tokens.surface), greaterThanOrEqualTo(4.5));
        expect(contrast(tokens.accent, tokens.surface), greaterThanOrEqualTo(4.5));
        expect(contrast(tokens.onAccent, tokens.accent), greaterThanOrEqualTo(4.5));
      }
    }
    // 六组背景互不相同，石墨与纸墨是冷调而不是同一套暖纸。
    expect(backgrounds.length, 6);
  });

  test('石墨与纸墨的底色明确分离，且没有蓝紫倾向', () {
    final ZmoTokens paper = ZmoTokens.resolve(ZmoStyle.paper, Brightness.light);
    final ZmoTokens graphite = ZmoTokens.resolve(ZmoStyle.graphite, Brightness.light);
    expect(paper.bg, isNot(graphite.bg));
    // 石墨冷调：蓝通道不低于红通道。
    expect(graphite.bg.b, greaterThanOrEqualTo(graphite.bg.r));
    // 纸墨暖调：红通道高于蓝通道。
    expect(paper.bg.r, greaterThan(paper.bg.b));
  });

  test('风格默认玻璃：纸墨标准 / 石墨弱 / 暖砂标准', () {
    expect(ZmoStyle.paper.defaultGlass, ZmoGlassMode.standard);
    expect(ZmoStyle.graphite.defaultGlass, ZmoGlassMode.weak);
    expect(ZmoStyle.sand.defaultGlass, ZmoGlassMode.standard);
  });

  test('ThemeData 注册 ZmoTokens，并映射主色与画布', () {
    final ThemeData theme = ZmoTheme.build(style: ZmoStyle.sand, brightness: Brightness.dark);
    final ZmoTokens? tokens = theme.extension<ZmoTokens>();
    expect(tokens, isNotNull);
    expect(tokens!.style, ZmoStyle.sand);
    expect(theme.scaffoldBackgroundColor, tokens.bg);
    expect(theme.colorScheme.primary, tokens.accent);
    expect(theme.cardTheme.elevation, 0);
    expect(theme.textTheme.headlineMedium?.fontSize, 32);
  });
}
