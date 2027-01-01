import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/model/effective_model.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/features/settings/model_picker_sheet.dart';

void main() {
  testWidgets('模型选择面板：tab + 勾选 + 切换回调 + 管理模型入口', (WidgetTester tester) async {
    String? selected;
    int managed = 0;
    const EffectiveModel effective = EffectiveModel(
      providerId: 'byok-p',
      modelId: 'Hy4.1-flash',
      source: ModelSource.byok,
      accountDefaultModelId: 'GLM-5.4',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              key: const Key('open-picker'),
              onPressed: () => showModelPickerSheet(
                context,
                effective: effective,
                models: const <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
                accountModel: 'GLM-5.4',
                accountLabel: '星辰远征客',
                onSelectModel: (String m) async => selected = m,
                onManage: () => managed += 1,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-picker')));
    await tester.pumpAndSettle();
    expect(find.text('选择模型'), findsOneWidget);
    expect(find.byKey(const Key('model-picker-tab-0')), findsOneWidget);
    expect(find.byKey(const Key('model-picker-tab-1')), findsOneWidget);
    expect(find.byKey(const Key('model-picker-option-Hy4.1-flash')), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);

    await tester.tap(find.byKey(const Key('model-picker-tab-1')));
    await tester.pumpAndSettle();
    expect(find.text('GLM-5.4'), findsOneWidget);
    expect(find.text('星辰远征客'), findsOneWidget);

    await tester.tap(find.byKey(const Key('model-picker-tab-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-picker-option-Qwen3.8-Flash-Next')));
    await tester.pumpAndSettle();
    expect(selected, 'Qwen3.8-Flash-Next');

    await tester.tap(find.byKey(const Key('open-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-picker-manage')));
    await tester.pumpAndSettle();
    expect(managed, 1);
  });
  testWidgets('账号 tab 恢复账号默认：调用回调并重启引擎', (WidgetTester tester) async {
    int restarts = 0;
    bool restored = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              key: const Key('open-picker'),
              onPressed: () => showModelPickerSheet(
                context,
                effective: const EffectiveModel(
                  providerId: 'byok-p',
                  modelId: 'Hy4.1-flash',
                  source: ModelSource.byok,
                  accountDefaultModelId: 'GLM-5.4',
                ),
                models: const <String>['Hy4.1-flash'],
                accountModel: 'GLM-5.4',
                accountLabel: '星辰远征客',
                onSelectModel: (String m) async {},
                onManage: () {},
                onRestartEngine: () async => restarts += 1,
                onRestoreAccount: () async => restored = true,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-picker-tab-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-picker-restore-account')));
    await tester.pumpAndSettle();
    expect(restored, isTrue);
    expect(restarts, 1);
  });
}
