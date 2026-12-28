import 'package:material_ui/material_ui.dart';

import 'zmo_style.dart';

/// 唯一色值/尺寸来源：三套风格 × 明暗共 6 组 token。
///
/// 组件一律通过 `Theme.of(context).extension<ZmoTokens>()!` 或 [ZmoTokens.of] 取值，
/// 页面里不再出现裸色值与裸圆角。密度只作用于结构间距，不缩放字号与 44dp 热区。
@immutable
class ZmoTokens extends ThemeExtension<ZmoTokens> {
  const ZmoTokens({
    required this.style,
    required this.brightness,
    required this.bg,
    required this.stage,
    required this.surface,
    required this.surfaceSubtle,
    required this.line,
    required this.lineStrong,
    required this.text,
    required this.textSecondary,
    required this.textTertiary,
    required this.accent,
    required this.accentSoft,
    required this.accentPressed,
    required this.onAccent,
    required this.success,
    required this.successSoft,
    required this.warning,
    required this.warningSoft,
    required this.danger,
    required this.dangerSoft,
    required this.diffAdd,
    required this.diffAddSoft,
    required this.diffDel,
    required this.diffDelSoft,
    required this.shadow,
    required this.scrim,
    required this.glassTint,
    required this.glassBorder,
    required this.glassHighlight,
    required this.radiusXs,
    required this.radiusSm,
    required this.radiusMd,
    required this.radiusLg,
    required this.radiusXl,
    required this.density,
    required this.recentRowHeight,
    required this.listRowHeight,
    this.radiusPill = 999,
  });

  final ZmoStyle style;
  final Brightness brightness;

  final Color bg;
  final Color stage;
  final Color surface;
  final Color surfaceSubtle;
  final Color line;
  final Color lineStrong;
  final Color text;
  final Color textSecondary;
  final Color textTertiary;
  final Color accent;
  final Color accentSoft;
  final Color accentPressed;
  final Color onAccent;
  final Color success;
  final Color successSoft;
  final Color warning;
  final Color warningSoft;
  final Color danger;
  final Color dangerSoft;
  final Color diffAdd;
  final Color diffAddSoft;
  final Color diffDel;
  final Color diffDelSoft;
  final Color shadow;
  final Color scrim;

  final Color glassTint;
  final Color glassBorder;
  final Color glassHighlight;

  final double radiusXs;
  final double radiusSm;
  final double radiusMd;
  final double radiusLg;
  final double radiusXl;
  final double radiusPill;

  /// 整体密度：纸墨 1、石墨 .95、暖砂 1.06；只乘结构间距。
  final double density;

  final double recentRowHeight;
  final double listRowHeight;

  bool get isDark => brightness == Brightness.dark;

  /// 页面左右边距 16（石墨 14、暖砂约 17）。
  double get pagePadding => 16 * density;

  double get cardPadding => 16 * density;

  double get cardGap => 12 * density;

  double get sectionGap => 14 * density;

  double get homePaddingY => 10 * density;

  double get homeGap => 12 * density;

  double get heroPadding => switch (style) {
    ZmoStyle.graphite => 10,
    _ => 12,
  };

  double get heroGap => switch (style) {
    ZmoStyle.graphite => 6,
    _ => 8,
  };

  double get composerGap => 8 * density;

  double get sheetGap => 10 * density;

  static ZmoTokens of(BuildContext context) {
    final ZmoTokens? tokens = Theme.of(context).extension<ZmoTokens>();
    assert(tokens != null, '缺少 ZmoTokens：请用 ZmoTheme 构建 MaterialApp 主题');
    return tokens!;
  }

  static ZmoTokens resolve(ZmoStyle style, Brightness brightness) =>
      brightness == Brightness.dark ? _dark[style]! : _light[style]!;

  static const Map<ZmoStyle, ZmoTokens> _light = <ZmoStyle, ZmoTokens>{
    ZmoStyle.paper: _paperLight,
    ZmoStyle.graphite: _graphiteLight,
    ZmoStyle.sand: _sandLight,
  };

  static const Map<ZmoStyle, ZmoTokens> _dark = <ZmoStyle, ZmoTokens>{
    ZmoStyle.paper: _paperDark,
    ZmoStyle.graphite: _graphiteDark,
    ZmoStyle.sand: _sandDark,
  };

  @override
  ZmoTokens copyWith({
    ZmoStyle? style,
    Brightness? brightness,
    Color? bg,
    Color? stage,
    Color? surface,
    Color? surfaceSubtle,
    Color? line,
    Color? lineStrong,
    Color? text,
    Color? textSecondary,
    Color? textTertiary,
    Color? accent,
    Color? accentSoft,
    Color? accentPressed,
    Color? onAccent,
    Color? success,
    Color? successSoft,
    Color? warning,
    Color? warningSoft,
    Color? danger,
    Color? dangerSoft,
    Color? diffAdd,
    Color? diffAddSoft,
    Color? diffDel,
    Color? diffDelSoft,
    Color? shadow,
    Color? scrim,
    Color? glassTint,
    Color? glassBorder,
    Color? glassHighlight,
    double? radiusXs,
    double? radiusSm,
    double? radiusMd,
    double? radiusLg,
    double? radiusXl,
    double? radiusPill,
    double? density,
    double? recentRowHeight,
    double? listRowHeight,
  }) {
    return ZmoTokens(
      style: style ?? this.style,
      brightness: brightness ?? this.brightness,
      bg: bg ?? this.bg,
      stage: stage ?? this.stage,
      surface: surface ?? this.surface,
      surfaceSubtle: surfaceSubtle ?? this.surfaceSubtle,
      line: line ?? this.line,
      lineStrong: lineStrong ?? this.lineStrong,
      text: text ?? this.text,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      accentPressed: accentPressed ?? this.accentPressed,
      onAccent: onAccent ?? this.onAccent,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      warning: warning ?? this.warning,
      warningSoft: warningSoft ?? this.warningSoft,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      diffAdd: diffAdd ?? this.diffAdd,
      diffAddSoft: diffAddSoft ?? this.diffAddSoft,
      diffDel: diffDel ?? this.diffDel,
      diffDelSoft: diffDelSoft ?? this.diffDelSoft,
      shadow: shadow ?? this.shadow,
      scrim: scrim ?? this.scrim,
      glassTint: glassTint ?? this.glassTint,
      glassBorder: glassBorder ?? this.glassBorder,
      glassHighlight: glassHighlight ?? this.glassHighlight,
      radiusXs: radiusXs ?? this.radiusXs,
      radiusSm: radiusSm ?? this.radiusSm,
      radiusMd: radiusMd ?? this.radiusMd,
      radiusLg: radiusLg ?? this.radiusLg,
      radiusXl: radiusXl ?? this.radiusXl,
      radiusPill: radiusPill ?? this.radiusPill,
      density: density ?? this.density,
      recentRowHeight: recentRowHeight ?? this.recentRowHeight,
      listRowHeight: listRowHeight ?? this.listRowHeight,
    );
  }

  @override
  ZmoTokens lerp(ThemeExtension<ZmoTokens>? other, double t) {
    if (other is! ZmoTokens) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    double d(double a, double b) => a + (b - a) * t;
    return ZmoTokens(
      style: t < 0.5 ? style : other.style,
      brightness: t < 0.5 ? brightness : other.brightness,
      bg: c(bg, other.bg),
      stage: c(stage, other.stage),
      surface: c(surface, other.surface),
      surfaceSubtle: c(surfaceSubtle, other.surfaceSubtle),
      line: c(line, other.line),
      lineStrong: c(lineStrong, other.lineStrong),
      text: c(text, other.text),
      textSecondary: c(textSecondary, other.textSecondary),
      textTertiary: c(textTertiary, other.textTertiary),
      accent: c(accent, other.accent),
      accentSoft: c(accentSoft, other.accentSoft),
      accentPressed: c(accentPressed, other.accentPressed),
      onAccent: c(onAccent, other.onAccent),
      success: c(success, other.success),
      successSoft: c(successSoft, other.successSoft),
      warning: c(warning, other.warning),
      warningSoft: c(warningSoft, other.warningSoft),
      danger: c(danger, other.danger),
      dangerSoft: c(dangerSoft, other.dangerSoft),
      diffAdd: c(diffAdd, other.diffAdd),
      diffAddSoft: c(diffAddSoft, other.diffAddSoft),
      diffDel: c(diffDel, other.diffDel),
      diffDelSoft: c(diffDelSoft, other.diffDelSoft),
      shadow: c(shadow, other.shadow),
      scrim: c(scrim, other.scrim),
      glassTint: c(glassTint, other.glassTint),
      glassBorder: c(glassBorder, other.glassBorder),
      glassHighlight: c(glassHighlight, other.glassHighlight),
      radiusXs: d(radiusXs, other.radiusXs),
      radiusSm: d(radiusSm, other.radiusSm),
      radiusMd: d(radiusMd, other.radiusMd),
      radiusLg: d(radiusLg, other.radiusLg),
      radiusXl: d(radiusXl, other.radiusXl),
      radiusPill: d(radiusPill, other.radiusPill),
      density: d(density, other.density),
      recentRowHeight: d(recentRowHeight, other.recentRowHeight),
      listRowHeight: d(listRowHeight, other.listRowHeight),
    );
  }
}

const Color _paperLine = Color(0xFFD7D1C3);
const Color _paperLineStrong = Color(0xFFBCB5A3);

const ZmoTokens _paperLight = ZmoTokens(
  style: ZmoStyle.paper,
  brightness: Brightness.light,
  bg: Color(0xFFF1EEE7),
  stage: Color(0xFFE6E2D7),
  surface: Color(0xFFFAF8F3),
  surfaceSubtle: Color(0xFFEFEBE1),
  line: _paperLine,
  lineStrong: _paperLineStrong,
  text: Color(0xFF191813),
  textSecondary: Color(0xFF4C473D),
  textTertiary: Color(0xFF6B6558),
  accent: Color(0xFFB4531A),
  accentSoft: Color(0xFFF2E2D3),
  accentPressed: Color(0xFF8F3F12),
  onAccent: Color(0xFFFFFCF6),
  success: Color(0xFF1E6B45),
  successSoft: Color(0xFFE1EDE3),
  warning: Color(0xFF7A5410),
  warningSoft: Color(0xFFF3E9D1),
  danger: Color(0xFFA32A21),
  dangerSoft: Color(0xFFF5E2DD),
  diffAdd: Color(0xFF1F6B5E),
  diffAddSoft: Color(0x141F6B5E),
  diffDel: Color(0xFFA34A32),
  diffDelSoft: Color(0x17A34A32),
  shadow: Color(0x1F201B12),
  scrim: Color(0x70090C12),
  glassTint: Color(0xFFFAF8F3),
  glassBorder: Color(0x9EFFFFFF),
  glassHighlight: Color(0xCCFFFFFF),
  radiusXs: 8,
  radiusSm: 10,
  radiusMd: 14,
  radiusLg: 18,
  radiusXl: 22,
  density: 1,
  recentRowHeight: 56,
  listRowHeight: 56,
);

const ZmoTokens _paperDark = ZmoTokens(
  style: ZmoStyle.paper,
  brightness: Brightness.dark,
  bg: Color(0xFF131110),
  stage: Color(0xFF0B0A08),
  surface: Color(0xFF1C1A16),
  surfaceSubtle: Color(0xFF242119),
  line: Color(0xFF332F27),
  lineStrong: Color(0xFF4B463A),
  text: Color(0xFFEEEAE0),
  textSecondary: Color(0xFFC0B9AA),
  textTertiary: Color(0xFF948D7C),
  accent: Color(0xFFE5A063),
  accentSoft: Color(0xFF2F2418),
  accentPressed: Color(0xFFF2BC86),
  onAccent: Color(0xFF1A120A),
  success: Color(0xFF83C79C),
  successSoft: Color(0xFF16281D),
  warning: Color(0xFFDDB06A),
  warningSoft: Color(0xFF2B2316),
  danger: Color(0xFFEF9084),
  dangerSoft: Color(0xFF2E1A17),
  diffAdd: Color(0xFF79C3B1),
  diffAddSoft: Color(0x1A79C3B1),
  diffDel: Color(0xFFE59A80),
  diffDelSoft: Color(0x1AE59A80),
  shadow: Color(0x6B000000),
  scrim: Color(0x99090C12),
  glassTint: Color(0xFF1C1A16),
  glassBorder: Color(0x29FFF8EB),
  glassHighlight: Color(0x38FFF8EB),
  radiusXs: 8,
  radiusSm: 10,
  radiusMd: 14,
  radiusLg: 18,
  radiusXl: 22,
  density: 1,
  recentRowHeight: 56,
  listRowHeight: 56,
);

const ZmoTokens _graphiteLight = ZmoTokens(
  style: ZmoStyle.graphite,
  brightness: Brightness.light,
  bg: Color(0xFFD6DFDD),
  stage: Color(0xFFC9D4D1),
  surface: Color(0xFFEDF3F1),
  surfaceSubtle: Color(0xFFE0E8E5),
  line: Color(0xFFBCC9C5),
  lineStrong: Color(0xFF9FADA8),
  text: Color(0xFF14191A),
  textSecondary: Color(0xFF454E4E),
  textTertiary: Color(0xFF525E5D),
  accent: Color(0xFF3A6457),
  accentSoft: Color(0xFFD3E3DD),
  accentPressed: Color(0xFF2F5549),
  onAccent: Color(0xFFF7FBF8),
  success: Color(0xFF2F6B52),
  successSoft: Color(0xFFDCE9E3),
  warning: Color(0xFF66541C),
  warningSoft: Color(0xFFE8E6D6),
  danger: Color(0xFF8E2F26),
  dangerSoft: Color(0xFFEDDEDA),
  diffAdd: Color(0xFF1F6B5E),
  diffAddSoft: Color(0x141F6B5E),
  diffDel: Color(0xFFA34A32),
  diffDelSoft: Color(0x17A34A32),
  shadow: Color(0x2E0A201D),
  scrim: Color(0x70090C12),
  glassTint: Color(0xFFEDF3F1),
  glassBorder: Color(0x9EFFFFFF),
  glassHighlight: Color(0xCCFFFFFF),
  radiusXs: 6,
  radiusSm: 10,
  radiusMd: 14,
  radiusLg: 16,
  radiusXl: 20,
  density: 0.95,
  recentRowHeight: 52,
  listRowHeight: 50,
);

const ZmoTokens _graphiteDark = ZmoTokens(
  style: ZmoStyle.graphite,
  brightness: Brightness.dark,
  bg: Color(0xFF0F1819),
  stage: Color(0xFF081011),
  surface: Color(0xFF141F20),
  surfaceSubtle: Color(0xFF1B2829),
  line: Color(0xFF263839),
  lineStrong: Color(0xFF38504F),
  text: Color(0xFFE6EEEC),
  textSecondary: Color(0xFFB2C1BF),
  textTertiary: Color(0xFF849594),
  accent: Color(0xFF7FBFA8),
  accentSoft: Color(0xFF132A28),
  accentPressed: Color(0xFFA3D6C3),
  onAccent: Color(0xFF06110F),
  success: Color(0xFF93C9A4),
  successSoft: Color(0xFF16241C),
  warning: Color(0xFFD2B472),
  warningSoft: Color(0xFF272317),
  danger: Color(0xFFE39A8E),
  dangerSoft: Color(0xFF291B18),
  diffAdd: Color(0xFF79C3B1),
  diffAddSoft: Color(0x1A79C3B1),
  diffDel: Color(0xFFE59A80),
  diffDelSoft: Color(0x1AE59A80),
  shadow: Color(0x94000E0E),
  scrim: Color(0x99090C12),
  glassTint: Color(0xFF0F1819),
  glassBorder: Color(0x29FFF8EB),
  glassHighlight: Color(0x38FFF8EB),
  radiusXs: 6,
  radiusSm: 10,
  radiusMd: 14,
  radiusLg: 16,
  radiusXl: 20,
  density: 0.95,
  recentRowHeight: 52,
  listRowHeight: 50,
);

const ZmoTokens _sandLight = ZmoTokens(
  style: ZmoStyle.sand,
  brightness: Brightness.light,
  bg: Color(0xFFF3EADB),
  stage: Color(0xFFE8DCC8),
  surface: Color(0xFFFBF5EA),
  surfaceSubtle: Color(0xFFF0E5D4),
  line: Color(0xFFDCCCB4),
  lineStrong: Color(0xFFC2AE93),
  text: Color(0xFF1F1A14),
  textSecondary: Color(0xFF554A3B),
  textTertiary: Color(0xFF6F6250),
  accent: Color(0xFFA34A32),
  accentSoft: Color(0xFFF3DCCF),
  accentPressed: Color(0xFF853A26),
  onAccent: Color(0xFFFFF8F2),
  success: Color(0xFF4F6B3F),
  successSoft: Color(0xFFE4EBD9),
  warning: Color(0xFF755526),
  warningSoft: Color(0xFFF2E5CE),
  danger: Color(0xFF8E2A20),
  dangerSoft: Color(0xFFF2DDD6),
  diffAdd: Color(0xFF1F6B5E),
  diffAddSoft: Color(0x141F6B5E),
  diffDel: Color(0xFFA34A32),
  diffDelSoft: Color(0x17A34A32),
  shadow: Color(0x24503214),
  scrim: Color(0x70090C12),
  glassTint: Color(0xFFFBF5EA),
  glassBorder: Color(0x9EFFFFFF),
  glassHighlight: Color(0xCCFFFFFF),
  radiusXs: 10,
  radiusSm: 14,
  radiusMd: 18,
  radiusLg: 22,
  radiusXl: 26,
  density: 1.06,
  recentRowHeight: 59,
  listRowHeight: 59,
);

const ZmoTokens _sandDark = ZmoTokens(
  style: ZmoStyle.sand,
  brightness: Brightness.dark,
  bg: Color(0xFF171310),
  stage: Color(0xFF0D0A08),
  surface: Color(0xFF211B16),
  surfaceSubtle: Color(0xFF2A231C),
  line: Color(0xFF3A3027),
  lineStrong: Color(0xFF524435),
  text: Color(0xFFF1E8DA),
  textSecondary: Color(0xFFCBBEAA),
  textTertiary: Color(0xFF9C8E79),
  accent: Color(0xFFE08A6B),
  accentSoft: Color(0xFF32221B),
  accentPressed: Color(0xFFEFA98E),
  onAccent: Color(0xFF1C100B),
  success: Color(0xFFA3C08A),
  successSoft: Color(0xFF1E2618),
  warning: Color(0xFFDDB06A),
  warningSoft: Color(0xFF2E2517),
  danger: Color(0xFFE28A78),
  dangerSoft: Color(0xFF2E1A15),
  diffAdd: Color(0xFF79C3B1),
  diffAddSoft: Color(0x1A79C3B1),
  diffDel: Color(0xFFE59A80),
  diffDelSoft: Color(0x1AE59A80),
  shadow: Color(0x80000000),
  scrim: Color(0x99090C08),
  glassTint: Color(0xFF211B16),
  glassBorder: Color(0x29FFF8EB),
  glassHighlight: Color(0x38FFF8EB),
  radiusXs: 10,
  radiusSm: 14,
  radiusMd: 18,
  radiusLg: 22,
  radiusXl: 26,
  density: 1.06,
  recentRowHeight: 59,
  listRowHeight: 59,
);
