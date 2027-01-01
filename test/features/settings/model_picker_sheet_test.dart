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
    expect(
      tester.getSize(find.byKey(const Key('model-picker-tab-0'))).height,
      greaterThanOrEqualTo(44),
    );
    final Offset tab0 = tester.getTopLeft(find.byKey(const Key('model-picker-tab-0')));
    final Offset tab1 = tester.getTopLeft(find.byKey(const Key('model-picker-tab-1')));
    expect(tab0.dy, tab1.dy, reason: '两个 tab 并排');
    expect(tab1.dx, greaterThan(tab0.dx));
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
  testWidgets('活跃回合守卫：切换/恢复账号默认禁用并提示，终态通知后解锁', (WidgetTester tester) async {
    final ValueNotifier<bool> blocked = ValueNotifier<bool>(true);
    addTearDown(blocked.dispose);
    int selects = 0;
    int restarts = 0;
    int restores = 0;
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
                models: const <String>['Hy4.1-flash', 'Qwen3.8-Flash-Next'],
                accountModel: 'GLM-5.4',
                accountLabel: '星辰远征客',
                onSelectModel: (String m) async => selects += 1,
                onManage: () {},
                onRestartEngine: () async => restarts += 1,
                onRestoreAccount: () async {
                  restores += 1;
                  return true;
                },
                canSwitchModel: () => !blocked.value,
                switchGuardListenable: blocked,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-picker')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model-picker-turn-active-notice')), findsOneWidget);
    expect(find.textContaining('请先停止后再切换模型'), findsOneWidget);
    expect(
      tester
          .widget<ListTile>(find.byKey(const Key('model-picker-option-Qwen3.8-Flash-Next')))
          .enabled,
      isFalse,
    );
    await tester.tap(
      find.byKey(const Key('model-picker-option-Qwen3.8-Flash-Next')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    expect(selects, 0);
    expect(restarts, 0);

    await tester.tap(find.byKey(const Key('model-picker-tab-1')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextButton>(find.byKey(const Key('model-picker-restore-account'))).onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const Key('model-picker-restore-account')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(restores, 0);

    // 面板停留期间回合终态 → 守卫通知解除阻塞。
    blocked.value = false;
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model-picker-turn-active-notice')), findsNothing);
    await tester.tap(find.byKey(const Key('model-picker-tab-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model-picker-option-Qwen3.8-Flash-Next')));
    await tester.pumpAndSettle();
    expect(selects, 1);
    expect(restarts, 1);
  });
}
