import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/features/selfcheck/selfcheck_channel.dart';
import 'package:zcode_mobile/features/selfcheck/selfcheck_page.dart';

/// 模拟没有原生实现的平台：`run` 返回 null。
class _AbsentChannel extends SelfCheckChannel {
  @override
  Future<bool?> run() async => null;
}

void main() {
  testWidgets('自检页初始为未运行状态', (WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(home: SelfCheckPage(channel: _AbsentChannel())));

    expect(find.text('设备兼容性检查'), findsOneWidget);
    expect(find.text('开始检查'), findsOneWidget);
    expect(find.text('尚未运行。点击下方按钮开始检查。'), findsOneWidget);
    expect(find.text('未运行'), findsNWidgets(2));
  });

  testWidgets('缺少原生通道时给出明确提示', (WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(home: SelfCheckPage(channel: _AbsentChannel())));

    await tester.tap(find.text('开始检查'));
    await tester.pumpAndSettle();

    expect(find.text('当前平台没有 Android 自检通道（测试/桌面环境）'), findsOneWidget);
    expect(find.text('开始检查'), findsOneWidget);
  });
}
