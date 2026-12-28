import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/core/theme/zmo_tokens.dart';
import 'package:zcode_mobile/ui/components/zmo_glass.dart';

void main() {
  Future<void> pumpGlass(
    WidgetTester tester, {
    required ZmoGlassMode mode,
    ZmoGlassRole role = ZmoGlassRole.composer,
    bool supported = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: ZmoGlassCapability(
          supported: supported,
          child: Scaffold(
            body: Center(
              child: ZmoGlassBox(
                mode: mode,
                role: role,
                child: const SizedBox(width: 120, height: 40, child: Text('glass')),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  BoxDecoration decorationOf(WidgetTester tester) {
    final DecoratedBox box = tester.widget<DecoratedBox>(
      find.descendant(of: find.byType(ZmoGlassBox), matching: find.byType(DecoratedBox)).first,
    );
    return box.decoration as BoxDecoration;
  }

  test('玻璃只有四类层，alpha 分层且弱档更实', () {
    expect(ZmoGlassRole.values.length, 4);
    expect(ZmoGlassRole.composer.alpha, 0.80);
    expect(ZmoGlassRole.capsule.alpha, 0.70);
    expect(ZmoGlassRole.drawerEdge.alpha, 0.48);
    expect(ZmoGlassRole.sheet.alpha, 0.90);
    expect(
      ZmoGlassBox.alphaFor(ZmoGlassMode.weak, ZmoGlassRole.sheet),
      greaterThan(ZmoGlassBox.alphaFor(ZmoGlassMode.standard, ZmoGlassRole.sheet)),
    );
    expect(ZmoGlassMode.standard.blurSigma, 22);
    expect(ZmoGlassMode.weak.blurSigma, 12);
    expect(ZmoGlassMode.off.usesBlur, isFalse);
  });

  testWidgets('标准/弱档建立 BackdropFilter', (WidgetTester tester) async {
    await pumpGlass(tester, mode: ZmoGlassMode.standard);
    expect(find.byType(BackdropFilter), findsOneWidget);

    await pumpGlass(tester, mode: ZmoGlassMode.weak, role: ZmoGlassRole.sheet);
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('关档退实底：composer 回 bg，不建 BackdropFilter', (WidgetTester tester) async {
    await pumpGlass(tester, mode: ZmoGlassMode.off);

    expect(find.byType(BackdropFilter), findsNothing);
    final ZmoTokens tokens = ZmoTokens.resolve(ZmoStyle.paper, Brightness.light);
    expect(decorationOf(tester).color, tokens.bg);
    expect(decorationOf(tester).border, isNotNull);
  });

  testWidgets('平台不支持模糊时退实底，sheet 回 surface', (WidgetTester tester) async {
    await pumpGlass(
      tester,
      mode: ZmoGlassMode.standard,
      role: ZmoGlassRole.sheet,
      supported: false,
    );

    expect(find.byType(BackdropFilter), findsNothing);
    final ZmoTokens tokens = ZmoTokens.resolve(ZmoStyle.paper, Brightness.light);
    expect(decorationOf(tester).color, tokens.surface);
    // 实底不保留玻璃阴影。
    expect(decorationOf(tester).boxShadow, isNull);
  });
}
