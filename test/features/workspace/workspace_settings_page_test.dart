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

  WorkspaceOption? get currentOption {
    for (final WorkspaceOption option in items) {
      if (option.name == _current) return option;
    }
    return items.isEmpty ? null : items.first;
  }

  @override
  Future<WorkspaceInfo?> fetchInfo() async {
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
    if (listError != null) throw WorkspaceChangeException(listError!, code: 'read_failed');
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
    if (createError != null) throw WorkspaceChangeException(createError!, code: 'exists');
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
    if (removeError != null) throw WorkspaceChangeException(removeError!, code: 'reserved_name');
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
  Listenable? switchGuardListenable,
  VoidCallback? onGoStop,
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
          switchGuardListenable: switchGuardListenable,
          onGoStop: onGoStop,
          onWorkspaceChanged: onWorkspaceChanged,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _opacityFor(Key key) => find.ancestor(of: find.byKey(key), matching: find.byType(Opacity));

void main() {
  testWidgets('列表默认工作区固定第一项，当前项显示勾选，默认项无移除键', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    await pumpPage(tester, client);

    expect(find.text('默认工作区'), findsWidgets);
    expect(find.byKey(const Key('workspace-current-default')), findsOneWidget);
    expect(find.byKey(const Key('workspace-default-badge')), findsOneWidget);
    expect(find.byKey(const Key('workspace-remove-default')), findsNothing);
    expect(find.byKey(const Key('workspace-remove-project-a')), findsOneWidget);
    expect(find.byKey(const Key('workspace-reset-default')), findsNothing);
    expect(find.byKey(const Key('workspace-create')), findsOneWidget);
    expect(find.text('…/workspace/default'), findsWidgets);
    expect(find.textContaining('/data/user/0'), findsNothing);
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

  testWidgets('选择目录主入口：sheet 列出目录，点选走同一确认框', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    await pumpPage(tester, client);

    await tester.tap(find.byKey(const Key('workspace-select-directory')));
    await tester.pumpAndSettle();
    expect(find.text('选择目录'), findsWidgets);
    expect(find.byKey(const Key('workspace-dir-option-default')), findsOneWidget);
    expect(find.byKey(const Key('workspace-dir-option-project-a')), findsOneWidget);
    expect(find.text('…/workspace/project-a'), findsWidgets);

    await tester.tap(find.byKey(const Key('workspace-dir-option-project-a')));
    await tester.pumpAndSettle();
    expect(find.text('更改工作区？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-confirm-switch')));
    await tester.pumpAndSettle();
    expect(client.setCalls, <String>['project-a']);
  });

  testWidgets('活跃回合禁用切换并提示先停止，禁用态可辨且点击给解释反馈', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    int goStop = 0;
    await pumpPage(tester, client, canSwitchWorkspace: () => false, onGoStop: () => goStop += 1);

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
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-create'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-select-directory'))).onPressed,
      isNull,
    );
    expect(_opacityFor(const Key('workspace-create')), findsOneWidget);
    expect(tester.widget<Opacity>(_opacityFor(const Key('workspace-create'))).opacity, 0.38);

    await tester.tap(find.byKey(const Key('workspace-switch-project-a')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('更改工作区？'), findsNothing);
    expect(client.setCalls, isEmpty);
    expect(find.text('回合进行中，先到对话页点 ■ 停止再切换工作区。'), findsOneWidget);
    expect(find.text('去停止'), findsWidgets);
    final SnackBar bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.duration, const Duration(seconds: 4), reason: 'SnackBar 必须有界时长，不跨页残留');
    expect(bar.persist, isFalse, reason: '带 action 的 SnackBar 必须显式 persist=false，否则永不超时');
    await tester.tap(find.text('去停止').last);
    await tester.pumpAndSettle();
    expect(goStop, 1);
  });

  testWidgets('活跃回合时移除/恢复默认/输入路径/新建均禁用且不 detach，空闲时正常', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient(current: 'project-a');
    int changed = 0;
    await pumpPage(
      tester,
      client,
      canSwitchWorkspace: () => false,
      onWorkspaceChanged: () async => changed += 1,
    );

    expect(find.byKey(const Key('workspace-turn-active-notice')), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-advanced-toggle')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-reset-default'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-input-path'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-remove-current'))).onPressed,
      isNull,
    );
    for (final String key in <String>[
      'workspace-switch-default',
      'workspace-remove-project-a',
      'workspace-reset-default',
      'workspace-input-path',
      'workspace-create',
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
    expect(client.createCalls, isEmpty);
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

  testWidgets('停留页面时回合终态通过守卫源自动解锁', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    final ValueNotifier<bool> blocked = ValueNotifier<bool>(true);
    addTearDown(blocked.dispose);
    await pumpPage(
      tester,
      client,
      canSwitchWorkspace: () => !blocked.value,
      switchGuardListenable: blocked,
    );
    expect(find.byKey(const Key('workspace-turn-active-notice')), findsOneWidget);

    blocked.value = false;
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-turn-active-notice')), findsNothing);
    expect(
      tester.widget<OutlinedButton>(find.byKey(const Key('workspace-select-directory'))).onPressed,
      isNotNull,
    );
  });

  testWidgets('校验类错误人话文案 + 列出可选目录 + 只给重新选择', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient()
      ..setError = '路径在工作区根之外'
      ..setErrorCode = 'outside_root';
    await pumpPage(tester, client);

    await tester.tap(find.byKey(const Key('workspace-switch-project-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-confirm-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-error-bar')), findsOneWidget);
    expect(find.text('这个文件夹不在 Z-mo 能用的范围内，请从下面列表选一个'), findsOneWidget);
    expect(find.byKey(const Key('workspace-error-retry')), findsNothing);
    expect(find.byKey(const Key('workspace-error-reselect')), findsOneWidget);
    expect(find.byKey(const Key('workspace-error-option-default')), findsOneWidget);
    expect(find.byKey(const Key('workspace-error-option-project-a')), findsOneWidget);
    expect(find.byKey(const Key('workspace-current-default')), findsOneWidget);

    await tester.tap(find.byKey(const Key('workspace-error-reselect')));
    await tester.pumpAndSettle();
    expect(find.text('选择目录'), findsWidgets);
  });

  testWidgets('网络/读取类错误保留重试，不显示重新选择', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient()
      ..setError = '连接超时'
      ..setErrorCode = 'io_failed';
    await pumpPage(tester, client);

    await tester.tap(find.byKey(const Key('workspace-switch-project-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-confirm-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-error-retry')), findsOneWidget);
    expect(find.byKey(const Key('workspace-error-reselect')), findsNothing);

    client.setError = null;
    await tester.tap(find.byKey(const Key('workspace-error-retry')));
    await tester.pumpAndSettle();
    expect(client.setCalls, <String>['project-a', 'project-a']);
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

  testWidgets('输入路径收进高级：回显当前根与示例，空值拒绝，根外路径确认后报人话错误', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    await pumpPage(tester, client);

    expect(find.byKey(const Key('workspace-input-path')), findsNothing);
    await tester.tap(find.byKey(const Key('workspace-advanced-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('workspace-input-path')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-root')), findsOneWidget);
    expect(find.textContaining('当前根：'), findsOneWidget);
    expect(find.textContaining('示例：smoke_ws1'), findsOneWidget);
    expect(find.textContaining('填目录名（如 smoke_ws1）'), findsOneWidget);

    await tester.tap(find.byKey(const Key('workspace-path-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('填目录名（如 smoke_ws1）'), findsWidgets);

    await tester.enterText(find.byKey(const Key('workspace-path-input')), '/etc');
    await tester.tap(find.byKey(const Key('workspace-path-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('更改工作区？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-confirm-switch')));
    await tester.pumpAndSettle();
    expect(client.setCalls, <String>['/etc']);
    expect(find.text('这个文件夹不在 Z-mo 能用的范围内，请从下面列表选一个'), findsOneWidget);
    expect(find.byKey(const Key('workspace-current-default')), findsOneWidget);
  });

  testWidgets('360dp + 1.3 字号工作区页无溢出，管理按钮最多两行', (WidgetTester tester) async {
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
    final Set<int> rows = <String>[
      'workspace-select-directory',
      'workspace-create',
      'workspace-advanced-toggle',
      'workspace-reset-default',
      'workspace-remove-current',
    ].map((String k) => tester.getTopLeft(find.byKey(Key(k))).dy.round()).toSet();
    expect(rows.length, lessThanOrEqualTo(2), reason: '管理按钮组最多两行');
  });
  testWidgets('带 action 的 blocked SnackBar 4s 后自动消失', (WidgetTester tester) async {
    final FakeWorkspaceSettingsClient client = FakeWorkspaceSettingsClient();
    await pumpPage(tester, client, canSwitchWorkspace: () => false, onGoStop: () {});
    await tester.tap(find.byKey(const Key('workspace-switch-project-a')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('回合进行中，先到对话页点 ■ 停止再切换工作区。'), findsOneWidget);
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isFalse);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('回合进行中，先到对话页点 ■ 停止再切换工作区。'), findsNothing);
  });
}
