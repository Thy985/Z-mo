import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/ui/components/zmo_status_capsule.dart';

Future<void> _pumpCapsule(WidgetTester tester, EngineStatus status) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      home: Scaffold(
        body: Center(
          child: ZmoStatusCapsule(status: status, onTap: () {}),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('running 无回合：只显示可发送，语义只有一条完整描述', (WidgetTester tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    await _pumpCapsule(tester, const EngineStatus(state: EngineState.ready));

    expect(find.text('可发送'), findsOneWidget);
    expect(find.textContaining('空闲'), findsNothing);
    final SemanticsData data = tester
        .getSemantics(find.bySemanticsLabel('引擎运行中，可发送'))
        .getSemanticsData();
    expect(data.label, '引擎运行中，可发送');
    expect(data.hint, '打开引擎详情');
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    handle.dispose();
  });

  testWidgets('running 有回合：显示执行中，语义说明有回合正在执行', (WidgetTester tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    await _pumpCapsule(tester, const EngineStatus(state: EngineState.ready, runningTaskCount: 2));

    expect(find.text('执行中'), findsOneWidget);
    expect(find.bySemanticsLabel('引擎运行中，有回合正在执行'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('stopped：显示已停止，语义说明需要启动', (WidgetTester tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    await _pumpCapsule(tester, const EngineStatus(state: EngineState.stopped, port: 42355));

    expect(find.text('已停止'), findsOneWidget);
    expect(find.textContaining('空闲'), findsNothing);
    expect(find.bySemanticsLabel('引擎已停止，需启动'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('异常：显示异常，语义说明需要处理', (WidgetTester tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    await _pumpCapsule(
      tester,
      const EngineStatus(state: EngineState.failed, reasonCode: 'port_unavailable'),
    );

    expect(find.text('异常'), findsOneWidget);
    expect(find.bySemanticsLabel('引擎异常，需处理'), findsOneWidget);
    handle.dispose();
  });
}
