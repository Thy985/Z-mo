import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'zmo_style.dart';
import 'zmo_tokens.dart';
import 'zmo_type.dart';

/// 主题组装：只把 [ZmoTokens] 映射到 Material 角色，不在这里写业务色。
///
/// 页面用 `Theme.of(context).extension<ZmoTokens>()!` 取 token；Material 组件
/// （FilledButton / OutlinedButton / Card …）由这里统一成纸墨语言。
abstract final class ZmoTheme {
  static const PageTransitionsTheme _instantTransitions = PageTransitionsTheme(
    builders: <TargetPlatform, PageTransitionsBuilder>{
      TargetPlatform.android: _InstantPageTransitionsBuilder(),
      TargetPlatform.fuchsia: _InstantPageTransitionsBuilder(),
      TargetPlatform.iOS: _InstantPageTransitionsBuilder(),
      TargetPlatform.linux: _InstantPageTransitionsBuilder(),
      TargetPlatform.macOS: _InstantPageTransitionsBuilder(),
      TargetPlatform.windows: _InstantPageTransitionsBuilder(),
    },
  );

  /// [reduceMotion] 打开时不建页面过渡，只保留终态。
  static ThemeData build({
    required ZmoStyle style,
    required Brightness brightness,
    bool reduceMotion = false,
  }) {
    final ZmoTokens t = ZmoTokens.resolve(style, brightness);
    final ColorScheme scheme = ColorScheme.fromSeed(seedColor: t.accent, brightness: brightness)
        .copyWith(
          primary: t.accent,
          onPrimary: t.onAccent,
          primaryContainer: t.accentSoft,
          onPrimaryContainer: t.accent,
          secondary: t.accent,
          onSecondary: t.onAccent,
          secondaryContainer: t.accentSoft,
          onSecondaryContainer: t.accent,
          error: t.danger,
          onError: t.onAccent,
          errorContainer: t.dangerSoft,
          onErrorContainer: t.danger,
          surface: t.surface,
          onSurface: t.text,
          surfaceContainerLowest: t.bg,
          surfaceContainerLow: t.surfaceSubtle,
          surfaceContainer: t.surface,
          surfaceContainerHigh: t.surfaceSubtle,
          surfaceContainerHighest: t.surfaceSubtle,
          onSurfaceVariant: t.textSecondary,
          outline: t.line,
          outlineVariant: t.line,
          shadow: t.shadow,
          scrim: t.scrim,
        );

    // 保留平台默认字体族（Android Roboto），避免 ButtonStyle 直接使用
    // 无 family 的 TextStyle 时丢失中文回退链。
    final String? platformFamily = Typography.material2021(platform: defaultTargetPlatform)
        .black
        .bodyMedium
        ?.fontFamily;
    final TextTheme text = TextTheme(
      headlineMedium: ZmoType.display.copyWith(color: t.text),
      headlineSmall: ZmoType.h1.copyWith(color: t.text),
      titleLarge: ZmoType.h2.copyWith(color: t.text),
      titleMedium: ZmoType.title.copyWith(color: t.text),
      titleSmall: ZmoType.title.copyWith(color: t.text, fontSize: 14.5),
      bodyLarge: ZmoType.body.copyWith(color: t.text),
      bodyMedium: ZmoType.body.copyWith(color: t.text, fontSize: 14),
      bodySmall: ZmoType.caption.copyWith(color: t.textTertiary),
      labelLarge: ZmoType.label.copyWith(color: t.textSecondary, fontSize: 14.5),
      labelMedium: ZmoType.label.copyWith(color: t.textSecondary),
      labelSmall: ZmoType.micro.copyWith(color: t.textTertiary),
    ).apply(fontFamily: platformFamily);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      extensions: <ThemeExtension<dynamic>>[t],
      scaffoldBackgroundColor: t.bg,
      canvasColor: t.bg,
      dividerColor: t.line,
      shadowColor: t.shadow,
      textTheme: text,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      splashFactory: InkSparkle.splashFactory,
      pageTransitionsTheme: reduceMotion ? _instantTransitions : null,
      appBarTheme: AppBarTheme(
        backgroundColor: t.bg,
        foregroundColor: t.text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        toolbarHeight: 56,
        titleSpacing: 0,
        titleTextStyle: text.titleMedium,
        iconTheme: IconThemeData(color: t.textSecondary, size: 22),
      ),
      iconTheme: IconThemeData(color: t.textSecondary, size: 20),
      dividerTheme: DividerThemeData(color: t.line, thickness: 1, space: 1),
      cardTheme: CardThemeData(
        color: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(t.radiusMd),
          side: BorderSide(color: t.line),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll<Size>(Size(0, 48)),
          padding: const WidgetStatePropertyAll<EdgeInsets>(EdgeInsets.symmetric(horizontal: 16)),
          backgroundColor: WidgetStateProperty.resolveWith<Color>((Set<WidgetState> states) {
            if (states.contains(WidgetState.disabled)) return t.surfaceSubtle;
            if (states.contains(WidgetState.pressed)) return t.accentPressed;
            return t.accent;
          }),
          foregroundColor: WidgetStateProperty.resolveWith<Color>((Set<WidgetState> states) {
            return states.contains(WidgetState.disabled) ? t.textTertiary : t.onAccent;
          }),
          textStyle: WidgetStatePropertyAll<TextStyle>(
            text.labelLarge!.copyWith(fontSize: 14.5, fontWeight: FontWeight.w600),
          ),
          shape: WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.radiusSm)),
          ),
          elevation: const WidgetStatePropertyAll<double>(0),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll<Size>(Size(0, 48)),
          padding: const WidgetStatePropertyAll<EdgeInsets>(EdgeInsets.symmetric(horizontal: 16)),
          foregroundColor: WidgetStatePropertyAll<Color>(t.text),
          side: WidgetStatePropertyAll<BorderSide>(BorderSide(color: t.lineStrong)),
          textStyle: WidgetStatePropertyAll<TextStyle>(text.labelLarge!.copyWith(fontSize: 14.5)),
          shape: WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.radiusSm)),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll<Size>(Size(0, 44)),
          padding: const WidgetStatePropertyAll<EdgeInsets>(EdgeInsets.symmetric(horizontal: 10)),
          foregroundColor: WidgetStatePropertyAll<Color>(t.textSecondary),
          textStyle: WidgetStatePropertyAll<TextStyle>(text.labelLarge!.copyWith(fontSize: 13)),
          shape: WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.radiusSm)),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll<Size>(Size(44, 44)),
          foregroundColor: WidgetStatePropertyAll<Color>(t.textSecondary),
          overlayColor: WidgetStatePropertyAll<Color>(t.surfaceSubtle),
          iconSize: const WidgetStatePropertyAll<double>(20),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.surface,
        hintStyle: text.bodyLarge!.copyWith(color: t.textTertiary, fontSize: 15),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(t.radiusMd),
          borderSide: BorderSide(color: t.lineStrong),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(t.radiusMd),
          borderSide: BorderSide(color: t.lineStrong),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(t.radiusMd),
          borderSide: BorderSide(color: t.accent),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith<Color>((Set<WidgetState> states) {
          return states.contains(WidgetState.selected) ? t.accent : t.textTertiary;
        }),
        trackColor: WidgetStateProperty.resolveWith<Color>((Set<WidgetState> states) {
          return states.contains(WidgetState.selected) ? t.accentSoft : t.surfaceSubtle;
        }),
        trackOutlineColor: WidgetStatePropertyAll<Color>(t.lineStrong),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith<Color>((Set<WidgetState> states) {
          return states.contains(WidgetState.selected) ? t.accent : t.lineStrong;
        }),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        showDragHandle: false,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: t.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(t.radiusLg),
          side: BorderSide(color: t.lineStrong),
        ),
        titleTextStyle: text.titleLarge,
        contentTextStyle: text.bodyLarge!.copyWith(color: t.textSecondary),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: t.text,
        contentTextStyle: text.labelMedium!.copyWith(color: t.bg),
        actionTextColor: t.accent,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.radiusXs)),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: t.accent),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: t.text, borderRadius: BorderRadius.circular(t.radiusXs)),
        textStyle: text.bodySmall!.copyWith(color: t.bg),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: t.accent,
        selectionColor: t.accentSoft,
        selectionHandleColor: t.accent,
      ),
    );
  }
}

/// 减少动态时的路由过渡：直接返回目标页，不做位移/缩放。
class _InstantPageTransitionsBuilder extends PageTransitionsBuilder {
  const _InstantPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return child;
  }
}
