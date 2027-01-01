import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/features/selfcheck/selfcheck_channel.dart';
import 'package:zcode_mobile/features/selfcheck/selfcheck_page.dart';

/// 模拟没有原生实现的平台：`run` 返回 null。
class _AbsentChannel extends SelfCheckChannel {
  @override
  Future<bool?> run() async => null;
}

class _LogChannel extends SelfCheckChannel {
  @override
  void listen({
    required void Function(SelfCheckLog log) onLog,
    required void Function(String id, GateState state) onPhase,
    required void Function(bool passed) onDone,
  }) {
    _onLog = onLog;
    _onDone = onDone;
  }

  void Function(SelfCheckLog log)? _onLog;
  void Function(bool passed)? _onDone;

  @override
  Future<bool?> run() async {
    // 与 Kotlin SelfCheck.kt 实际输出一致：每侧 5 个等号，结束行带结果。
    _onLog!(const SelfCheckLog('info', '===== M0 自检开始 ====='));
    _onLog!(const SelfCheckLog('ok', '[G1][基线] nativeLibraryDir exec 退出码=1'));
    _onLog!(const SelfCheckLog('ok', '[G2][node] v22.16.0'));
    _onLog!(const SelfCheckLog('ok', '===== M0 自检结束: 通过 ====='));
    _onDone!(true);
    return true;
  }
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
  testWidgets('自检日志按 Kotlin 真实 5 等号格式人话化，不出现 M0/G1/G2', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: SelfCheckPage(channel: _LogChannel()),
      ),
    );
    await tester.tap(find.text('开始检查'));
    await tester.pumpAndSettle();
    expect(find.textContaining('M0'), findsNothing);
    expect(find.textContaining('[G1]'), findsNothing);
    expect(find.textContaining('[G2]'), findsNothing);
    expect(find.textContaining('G1'), findsNothing);
    expect(find.textContaining('G2'), findsNothing);
    expect(find.textContaining('开始兼容性检查'), findsOneWidget);
    expect(find.textContaining('兼容性检查结束：通过'), findsOneWidget);
    expect(find.textContaining('[文件权限]'), findsOneWidget);
    expect(find.textContaining('[运行环境]'), findsOneWidget);
  });
}
