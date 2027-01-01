import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/shell/zmo_engine_sheet.dart';

import '../../support/fakes.dart';

Future<void> _pumpSheet(WidgetTester tester, EngineStatus status) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      home: Scaffold(
        body: ZmoEngineSheet(engine: FakeEngineBridge(status), initialStatus: status),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('stopped 有历史端口：标为上次端口，不冒充当前监听', (WidgetTester tester) async {
    await _pumpSheet(
      tester,
      const EngineStatus(
        state: EngineState.stopped,
        detail: '引擎已停止',
        port: 42355,
        releaseId: '4.2.0-linux-arm64-ddbada1ae795',
      ),
    );

    await tester.tap(find.byKey(const Key('engine-tech-details')));
    await tester.pumpAndSettle();
    expect(find.text('上次端口'), findsOneWidget);
    expect(find.text('42355'), findsOneWidget);
    expect(find.text('端口'), findsNothing);
  });

  testWidgets('stopped 无历史端口：显示上次端口 —', (WidgetTester tester) async {
    await _pumpSheet(tester, const EngineStatus(state: EngineState.stopped, detail: '引擎已停止'));

    await tester.tap(find.byKey(const Key('engine-tech-details')));
    await tester.pumpAndSettle();
    expect(find.text('上次端口'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    expect(find.text('端口'), findsNothing);
  });

  testWidgets('running：只有 ready 显示当前端口', (WidgetTester tester) async {
    await _pumpSheet(
      tester,
      const EngineStatus(
        state: EngineState.ready,
        detail: '127.0.0.1:44429',
        port: 44429,
        releaseId: '4.2.0-linux-arm64-ddbada1ae795',
      ),
    );

    await tester.tap(find.byKey(const Key('engine-tech-details')));
    await tester.pumpAndSettle();
    expect(find.text('端口'), findsOneWidget);
    expect(find.text('44429'), findsOneWidget);
    expect(find.text('上次端口'), findsNothing);
  });
  testWidgets('顶部 detail 的 host:port · 版本收进技术详情，不折叠外平铺', (WidgetTester tester) async {
    await _pumpSheet(
      tester,
      const EngineStatus(
        state: EngineState.ready,
        detail: '127.0.0.1:34883 · v4.2.0',
        port: 34883,
        releaseId: '4.2.0-linux-arm64-b2338d42ea6d',
      ),
    );
    expect(find.textContaining('127.0.0.1:34883'), findsNothing);
    await tester.tap(find.byKey(const Key('engine-tech-details')));
    await tester.pumpAndSettle();
    expect(find.text('34883'), findsOneWidget);
    expect(find.text('4.2.0-linux-arm64-b2338d42ea6d'), findsOneWidget);
  });
}
