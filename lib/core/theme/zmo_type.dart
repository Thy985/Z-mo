import 'package:material_ui/material_ui.dart';

import 'zmo_tokens.dart';

/// 字阶：数字、端口、路径、token 一律等宽表格数字，避免流式输出时宽度跳动。
///
/// Flutter 的 [FontWeight] 只提供百位档位，设计稿的 550/650/750 分别落到
/// w500/w600/w700；字号与字距按设计值保留。
abstract final class ZmoType {
  static const TextStyle display = TextStyle(
    fontSize: 32,
    height: 1.14,
    fontWeight: FontWeight.w700,
    letterSpacing: -1.12,
  );

  static const TextStyle h1 = TextStyle(
    fontSize: 24,
    height: 1.24,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.6,
  );

  static const TextStyle h2 = TextStyle(
    fontSize: 20,
    height: 1.3,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.4,
  );

  static const TextStyle title = TextStyle(
    fontSize: 16,
    height: 1.4,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.16,
  );

  static const TextStyle body = TextStyle(
    fontSize: 14.5,
    height: 1.62,
    fontWeight: FontWeight.w400,
  );

  static const TextStyle bodyRead = TextStyle(
    fontSize: 15,
    height: 1.7,
    fontWeight: FontWeight.w400,
  );

  static const TextStyle label = TextStyle(fontSize: 13, height: 1.45, fontWeight: FontWeight.w500);

  static const TextStyle caption = TextStyle(
    fontSize: 11.5,
    height: 1.5,
    fontWeight: FontWeight.w400,
  );

  static const TextStyle micro = TextStyle(
    fontSize: 10.5,
    height: 1.4,
    fontWeight: FontWeight.w600,
    letterSpacing: 1.26,
  );

  static const TextStyle mono = TextStyle(
    fontFamily: 'monospace',
    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
  );

  static TextStyle monoOf(double size, {Color? color, FontWeight? weight}) {
    return mono.copyWith(fontSize: size, color: color, fontWeight: weight);
  }

  /// 18–20 的等宽读数（顶栏、抬头）。
  static TextStyle readout(ZmoTokens tokens) => monoOf(11.5, color: tokens.text);
}

/// 动效常量：减少动态时不建过渡，只保留终态。
abstract final class ZmoMotion {
  static const Duration state = Duration(milliseconds: 120);
  static const Duration quick = Duration(milliseconds: 160);
  static const Duration overlay = Duration(milliseconds: 260);
  static const Duration collapse = Duration(milliseconds: 220);
  static const Duration route = Duration(milliseconds: 300);

  /// 系统或设置打开「减少动态」时统一归零。
  static Duration resolve(BuildContext context, Duration duration) {
    return MediaQuery.maybeDisableAnimationsOf(context) ?? false ? Duration.zero : duration;
  }
}
