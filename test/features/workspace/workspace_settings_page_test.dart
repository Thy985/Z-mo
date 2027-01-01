import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';
import 'package:zcode_mobile/features/workspace/workspace_settings_page.dart';

const String _root = '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace';

class FakeWorkspaceSettingsClient extends EngineWorkspaceClient {
  FakeWorkspaceSettingsClient({
    List<WorkspaceOption>? items,
    String current = 'default',
    this.fallbackReason,
  }) : super(channel: const MethodChannel('zmo/test-unused')) {
    final List<WorkspaceOption> seed =
        items ??
        const <WorkspaceOption>[
          WorkspaceOption(name: 'default', path: '$_root/default', isDefault: true),
          WorkspaceOption(name: 'project-a', path: '$_root/project-a', isDefault: false),
        ];
    this.items = List<WorkspaceOption>.of(seed);
    _current = current;
  }

  late List<WorkspaceOption> items;
  late String _current;
  String? fallbackReason;
  String? setError;
  String? setErrorCode;
  String? createError;
  String? removeError;
  String? listError;
  final List<String> setCalls = <String>[];
  final List<String> createCalls = <String>[];
  final List<String> removeCalls = <String>[];
  int resetCalls = 0;
  int listCalls = 0;
  int fetchCalls = 0;

  WorkspaceOption? get currentOption {
    for (final WorkspaceOption option in items) {
      if (option.name == _current) return option;
    }
    return items.isEmpty ? null : items.first;
  }

  @override
  Future<WorkspaceInfo?> fetchInfo() async {
    fetchCalls += 1;
    final WorkspaceOption? option = currentOption;
    if (option == null) return null;
    return WorkspaceInfo(
      path: option.path,
      name: option.name,
      isDefault: option.isDefault,
      fallbackReason: fallbackReason,
    );
  }

  @override
  Future<WorkspaceListResult> listWorkspaces() async {
    listCalls += 1;
    if (listError != null) {
      throw WorkspaceChangeException(listError!, code: 'read_failed');
    }
    return WorkspaceListResult(
      items: List<WorkspaceOption>.of(items),
      current: currentOption,
      fallbackReason: fallbackReason,
    );
  }

  @override
  Future<WorkspaceOption> setPath(String value) async {
    setCalls.add(value);
    if (setError != null) {
      throw WorkspaceChangeException(setError!, code: setErrorCode ?? 'invalid_path');
    }
    final String trimmed = value.trim();
    for (final WorkspaceOption option in items) {
      if (option.name == trimmed || option.path == trimmed) {
        _current = option.name;
        return option;
      }
    }
    throw const WorkspaceChangeException('路径不在工作区根内', code: 'outside_root');
  }

  @override
  Future<WorkspaceOption> createWorkspace(String name) async {
    createCalls.add(name);
    if (createError != null) {
      throw WorkspaceChangeException(createError!, code: 'exists');
    }
    final WorkspaceOption option = WorkspaceOption(
      name: name,
      path: '$_root/$name',
      isDefault: false,
    );
    items = <WorkspaceOption>[...items, option];
    return option;
  }

  @override
  Future<WorkspaceOption> removeWorkspace(String name) async {
    removeCalls.add(name);
    if (removeError != null) {
      throw WorkspaceChangeException(removeError!, code: 'reserved_name');
    }
    items = items.where((WorkspaceOption o) => o.name != name).toList();
    if (_current == name) _current = 'default';
    return currentOption!;
  }

  @override
  Future<WorkspaceOption> resetWorkspace() async {
    resetCalls += 1;
    _current = 'default';
    return currentOption!;
  }
}

Future<void> pumpPage(
  WidgetTester tester,
  FakeWorkspaceSettingsClient client, {
  bool Function()? canSwitchWorkspace,
  Future<void> Function()? onWorkspaceChanged,
  Size size = const Size(390, 844),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(size: size, textScaler: TextScaler.linear(textScale)),
        child: WorkspaceSettingsPage(
          client: client,
          canSwitchWorkspace: canSwitchWorkspace,
          onWorkspaceChanged: onWorkspaceChanged,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('列表默认工作区固定第一项，当前项显示勾选，默认项无移除键', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    await pumpPage(tester, client);

    expect(find.text('默认工作区'), findsWidgets);
    expect(find.byKey(const Key('workspace-current-default')), findsOneWidget);
    expect(find.byKey(const Key('workspace-remove-default')), findsNothing);
    expect(find.byKey(const Key('workspace-remove-project-a')), findsOneWidget);
    expect(find.byKey(const Key('workspace-reset-default')), findsNothing);
    expect(find.text('$_root/default'), findsWidgets);
  });

  testWidgets('切换需二次确认，取消不改工作区，确认后调用 setPath 并刷新', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    int changed = 0;
    await pumpPage(tester, client, onWorkspaceChanged: () async => changed += 1);

    await tester.tap(find.byKey(const Key('workspace-switch-project-a')));
    await tester.pumpAndSettle();
    expect(find.text('更改工作区？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-confirm-cancel')));
    await tester.pumpAndSettle();
    expect(client.setCalls, isEmpty);
    expect(changed, 0);

    await tester.tap(find.byKey(const Key('workspace-switch-project-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-confirm-switch')));
    await tester.pumpAndSettle();
    expect(client.setCalls, <String>['project-a']);
    expect(changed, 1);
    expect(find.byKey(const Key('workspace-current-project-a')), findsOneWidget);
    expect(find.byKey(const Key('workspace-reset-default')), findsOneWidget);
    expect(find.text('工作区已切换，新会话将从此目录开始。'), findsOneWidget);
  });

  testWidgets('活跃回合禁用切换并提示先停止，不弹确认框', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    await pumpPage(tester, client, canSwitchWorkspace: () => false);

    expect(find.byKey(const Key('workspace-turn-active-notice')), findsOneWidget);
    expect(find.textContaining('请先停止'), findsOneWidget);
    expect(
      tester.widget<TextButton>(find.byKey(const Key('workspace-switch-project-a'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<IconButton>(find.byKey(const Key('workspace-remove-project-a'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-input-path'))).onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const Key('workspace-switch-project-a')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('更改工作区？'), findsNothing);
    expect(client.setCalls, isEmpty);
    expect(find.byKey(const Key('workspace-error-bar')), findsNothing);
  });

  testWidgets('活跃回合时移除/恢复默认/输入路径均禁用且不 detach，空闲时正常', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient(current: 'project-a');
    int changed = 0;
    await pumpPage(
      tester,
      client,
      canSwitchWorkspace: () => false,
      onWorkspaceChanged: () async => changed += 1,
    );

    expect(find.byKey(const Key('workspace-turn-active-notice')), findsOneWidget);
    expect(
      tester.widget<TextButton>(find.byKey(const Key('workspace-switch-default'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<IconButton>(find.byKey(const Key('workspace-remove-project-a'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-reset-default'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-input-path'))).onPressed,
      isNull,
    );
    for (final String key in <String>[
      'workspace-switch-default',
      'workspace-remove-project-a',
      'workspace-reset-default',
      'workspace-input-path',
    ]) {
      await tester.tap(find.byKey(Key(key)), warnIfMissed: false);
      await tester.pumpAndSettle();
    }
    expect(find.text('更改工作区？'), findsNothing);
    expect(find.text('恢复默认工作区？'), findsNothing);
    expect(find.text('从列表移除工作区？'), findsNothing);
    expect(find.byKey(const Key('workspace-path-input')), findsNothing);
    expect(client.setCalls, isEmpty);
    expect(client.removeCalls, isEmpty);
    expect(client.resetCalls, 0);
    expect(changed, 0);

    // 空闲后重新打开页面：全部恢复可用。
    final FakeWorkspaceSettingsClient idle = FakeWorkspaceSettingsClient(current: 'project-a');
    await pumpPage(
      tester,
      idle,
      canSwitchWorkspace: () => true,
      onWorkspaceChanged: () async => changed += 1,
    );
    expect(find.byKey(const Key('workspace-turn-active-notice')), findsNothing);
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-reset-default'))).onPressed,
      isNotNull,
    );
    await tester.tap(find.byKey(const Key('workspace-reset-default')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-reset-confirm')));
    await tester.pumpAndSettle();
    expect(idle.resetCalls, 1);
    expect(changed, 1);
  });

  testWidgets('切换失败显示语义错误条并保留原工作区，可重试/重新选择', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient()
      ..setError = '路径在工作区根之外';
    await pumpPage(tester, client);

    await tester.tap(find.byKey(const Key('workspace-switch-project-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-confirm-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-error-bar')), findsOneWidget);
    expect(find.textContaining('路径在工作区根之外'), findsOneWidget);
    expect(find.byKey(const Key('workspace-current-default')), findsOneWidget);

    client.setError = null;
    await tester.tap(find.byKey(const Key('workspace-error-retry')));
    await tester.pumpAndSettle();
    expect(client.setCalls, <String>['project-a', 'project-a']);
    expect(find.byKey(const Key('workspace-error-bar')), findsNothing);
    expect(find.byKey(const Key('workspace-current-project-a')), findsOneWidget);

    client.setError = '再次失败';
    await tester.tap(find.byKey(const Key('workspace-switch-default')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-confirm-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-error-bar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-error-reselect')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-error-bar')), findsNothing);
  });

  testWidgets('冷启动回退原因以提示条显示', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient(
      fallbackReason: '原工作区目录已不存在，已回退默认工作区',
    );
    await pumpPage(tester, client);
    expect(find.byKey(const Key('workspace-fallback-notice')), findsOneWidget);
    expect(find.textContaining('已回退默认工作区'), findsOneWidget);
  });

  testWidgets('新建工作区校验保留名与字符集，合法名称创建后进入列表', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    await pumpPage(tester, client);

    await tester.tap(find.byKey(const Key('workspace-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('workspace-create-input')), 'default');
    await tester.tap(find.byKey(const Key('workspace-create-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('保留名称'), findsOneWidget);
    expect(client.createCalls, isEmpty);

    await tester.enterText(find.byKey(const Key('workspace-create-input')), 'bad name!');
    await tester.tap(find.byKey(const Key('workspace-create-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('名称仅支持'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('workspace-create-input')), 'project-b');
    await tester.tap(find.byKey(const Key('workspace-create-confirm')));
    await tester.pumpAndSettle();
    expect(client.createCalls, <String>['project-b']);
    expect(find.byKey(const Key('workspace-switch-project-b')), findsOneWidget);
  });

  testWidgets('移除需确认且只移除列表不删文件，移除当前项回退默认', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient(current: 'project-a');
    await pumpPage(tester, client);

    await tester.tap(find.byKey(const Key('workspace-remove-project-a')));
    await tester.pumpAndSettle();
    expect(find.text('从列表移除工作区？'), findsOneWidget);
    expect(find.textContaining('不会删除目录内的文件'), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-remove-cancel')));
    await tester.pumpAndSettle();
    expect(client.removeCalls, isEmpty);

    await tester.tap(find.byKey(const Key('workspace-remove-project-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-remove-confirm')));
    await tester.pumpAndSettle();
    expect(client.removeCalls, <String>['project-a']);
    expect(find.byKey(const Key('workspace-item-project-a')), findsNothing);
    expect(find.byKey(const Key('workspace-current-default')), findsOneWidget);
  });

  testWidgets('恢复默认需确认并调用 reset', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient(current: 'project-a');
    await pumpPage(tester, client);

    await tester.tap(find.byKey(const Key('workspace-reset-default')));
    await tester.pumpAndSettle();
    expect(find.text('恢复默认工作区？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-reset-confirm')));
    await tester.pumpAndSettle();
    expect(client.resetCalls, 1);
    expect(find.byKey(const Key('workspace-current-default')), findsOneWidget);
  });

  testWidgets('输入路径：空值拒绝，根外路径显示错误并保留原工作区', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    await pumpPage(tester, client);

    await tester.tap(find.byKey(const Key('workspace-input-path')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-path-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入工作区根内的绝对路径'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('workspace-path-input')), '/etc');
    await tester.tap(find.byKey(const Key('workspace-path-confirm')));
    await tester.pumpAndSettle();
    expect(client.setCalls, <String>['/etc']);
    expect(find.byKey(const Key('workspace-error-bar')), findsOneWidget);
    expect(find.byKey(const Key('workspace-current-default')), findsOneWidget);
  });

  testWidgets('360dp + 1.3 字号工作区设置页无溢出', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient(
      items: const <WorkspaceOption>[
        WorkspaceOption(name: 'default', path: '$_root/default', isDefault: true),
        WorkspaceOption(
          name: 'a-very-long-workspace-name-for-layout-check',
          path: '$_root/a-very-long-workspace-name-for-layout-check',
          isDefault: false,
        ),
      ],
      current: 'a-very-long-workspace-name-for-layout-check',
      fallbackReason: '原工作区目录不可写，已回退默认工作区并保留原有文件',
    );
    await pumpPage(tester, client, size: const Size(360, 640), textScale: 1.3);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('workspace-current-path')), findsOneWidget);
  });
}
