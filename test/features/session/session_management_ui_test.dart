import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/features/session/session_filter.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';
import 'package:zcode_mobile/features/shell/zmo_session_drawer.dart';

SessionSummary _summary(
  String id, {
  String? title,
  bool pinned = false,
  bool archived = false,
  bool hasDraft = false,
  SessionRunState state = SessionRunState.idle,
  String? workspace,
  DateTime? updatedAt,
}) => SessionSummary(
  id: id,
  title: title ?? id,
  updatedAt: updatedAt ?? DateTime(2026, 1, 2),
  state: state,
  pinned: pinned,
  archivedAt: archived ? '2026-01-02T00:00:00.000' : null,
  hasDraft: hasDraft,
  workspace: workspace,
);

Future<
  ({
    List<String> calls,
    List<SessionSummary> tapped,
    Future<List<SessionSummary>> Function(String query) onSearch,
    List<SessionSummary> searchResults,
    ValueNotifier<SessionFilter> filterNotifier,
  })
>
_pumpDrawer(
  WidgetTester tester, {
  List<SessionSummary> sessions = const <SessionSummary>[],
  List<SessionSummary> archived = const <SessionSummary>[],
  List<String>? workspaceNames,
  bool failSearch = false,
  Size size = const Size(390, 844),
  double textScale = 1.0,
  ValueNotifier<SessionFilter>? filterNotifier,
}) async {
  final ValueNotifier<SessionFilter> notifier =
      filterNotifier ?? ValueNotifier<SessionFilter>(const SessionFilter());
  if (filterNotifier == null) addTearDown(notifier.dispose);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final List<String> calls = <String>[];
  final List<SessionSummary> tapped = <SessionSummary>[];
  final List<SessionSummary> searchResults = <SessionSummary>[];
  Future<List<SessionSummary>> onSearch(String query) async {
    calls.add('search:$query');
    if (failSearch) throw StateError('search failed');
    return searchResults;
  }

  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        drawer: ZmoSessionDrawer(
          sessions: sessions,
          archivedSessions: archived,
          workspaceNames: workspaceNames,
          filter: notifier.value,
          filterNotifier: notifier,
          workspaceChoices: workspaceFilterChoices(sessions, workspaceNames),
          freeSpaceLabel: '12 GB',
          onNewSession: () => calls.add('new'),
          onSettings: () => calls.add('settings'),
          onSessionTap: tapped.add,
          onRename: (String id, String title) async => calls.add('rename:$id:$title'),
          onSetPinned: (String id, bool pinned) async => calls.add('pin:$id:$pinned'),
          onArchive: (String id) async => calls.add('archive:$id'),
          onUnarchive: (String id) async => calls.add('unarchive:$id'),
          onDelete: (String id) async => calls.add('delete:$id'),
          onSearch: onSearch,
        ),
        body: const SizedBox.shrink(),
      ),
    ),
  );
  tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
  await tester.pumpAndSettle();
  return (
    calls: calls,
    tapped: tapped,
    onSearch: onSearch,
    searchResults: searchResults,
    filterNotifier: notifier,
  );
}

Future<void> _openDrawerFilter(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('drawer-filter-open')));
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('filter-sheet')), findsOneWidget);
}

Future<void> _pickFilter(WidgetTester tester, String key, {bool close = true}) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
  if (close) {
    await tester.tap(find.byKey(const Key('filter-sheet-done')));
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets('会话行管理键 44dp，长按/管理键打开操作 sheet；置顶回调与重命名对话框', (WidgetTester tester) async {
    final result = await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[_summary('s1', title: '会话一', pinned: true, hasDraft: true)],
    );
    expect(find.byKey(const Key('drawer-pin-s1')), findsOneWidget);
    expect(find.byKey(const Key('drawer-draft-s1')), findsOneWidget);

    final Finder more = find.byKey(const Key('drawer-more-s1'));
    expect(more, findsOneWidget);
    expect(tester.getSize(more).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(more).height, greaterThanOrEqualTo(44));

    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('session-action-rename')), findsOneWidget);
    expect(find.byKey(const Key('session-action-pin')), findsOneWidget);
    expect(find.byKey(const Key('session-action-archive')), findsOneWidget);
    expect(find.byKey(const Key('session-action-delete')), findsOneWidget);

    await tester.tap(find.byKey(const Key('session-action-pin')));
    await tester.pumpAndSettle();
    expect(result.calls, contains('pin:s1:false'));

    await tester.tap(find.byKey(const Key('drawer-more-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('session-action-rename')));
    await tester.pumpAndSettle();
    // 空标题时保存键禁用。
    await tester.enterText(find.byKey(const Key('session-rename-input')), '   ');
    await tester.pump();
    final FilledButton save = tester.widget<FilledButton>(
      find.byKey(const Key('session-rename-confirm')),
    );
    expect(save.onPressed, isNull);
    await tester.enterText(find.byKey(const Key('session-rename-input')), '新标题');
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-rename-confirm')));
    await tester.pumpAndSettle();
    expect(result.calls, contains('rename:s1:新标题'));
  });

  testWidgets('删除二次确认：取消不删，确认才调用删除', (WidgetTester tester) async {
    final result = await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[_summary('s1', title: '待删除')],
    );
    await tester.tap(find.byKey(const Key('drawer-more-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('session-action-delete')));
    await tester.pumpAndSettle();
    expect(find.text('删除会话'), findsOneWidget);
    expect(find.textContaining('不可恢复'), findsOneWidget);
    await tester.tap(find.byKey(const Key('session-delete-cancel')));
    await tester.pumpAndSettle();
    expect(result.calls.where((String c) => c.startsWith('delete:')), isEmpty);

    await tester.tap(find.byKey(const Key('drawer-more-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('session-action-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('session-delete-confirm')));
    await tester.pumpAndSettle();
    expect(result.calls, contains('delete:s1'));
  });

  testWidgets('运行中会话归档项禁用并给出原因', (WidgetTester tester) async {
    await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[_summary('s1', title: '执行中', state: SessionRunState.running)],
    );
    await tester.tap(find.byKey(const Key('drawer-more-s1')));
    await tester.pumpAndSettle();
    expect(find.text('回合进行中，暂不能归档'), findsOneWidget);
    final ListTile archive = tester.widget<ListTile>(
      find.byKey(const Key('session-action-archive')),
    );
    expect(archive.enabled, isFalse);
  });

  testWidgets('搜索 200ms 防抖、结果展示、无结果态与清除恢复列表', (WidgetTester tester) async {
    final result = await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[_summary('s1', title: '会话一')],
    );
    result.searchResults.add(_summary('s2', title: '命中会话'));

    await tester.enterText(find.byKey(const Key('drawer-search')), '命中');
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      result.calls.where((String c) => c.startsWith('search:')),
      isEmpty,
      reason: '200ms 防抖前不查询',
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(result.calls, contains('search:命中'));
    expect(find.byKey(const Key('drawer-search-results')), findsOneWidget);
    expect(find.text('命中会话'), findsOneWidget);

    await tester.tap(find.byKey(const Key('drawer-search-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('drawer-search-results')), findsNothing);
    expect(find.text('会话一'), findsOneWidget);
  });

  testWidgets('搜索无结果态用 ZmoStateView，错误态用危险色块且可重试', (WidgetTester tester) async {
    await _pumpDrawer(tester);
    await tester.enterText(find.byKey(const Key('drawer-search')), 'none');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的会话'), findsOneWidget);
    expect(find.byKey(const Key('drawer-search-clear-empty')), findsOneWidget);

    await _pumpDrawer(tester, failSearch: true);
    await tester.enterText(find.byKey(const Key('drawer-search')), 'xyz');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('搜索失败'), findsOneWidget);
    expect(find.byKey(const Key('drawer-search-retry')), findsOneWidget);
  });

  testWidgets('已归档分组可展开并恢复', (WidgetTester tester) async {
    final result = await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[_summary('s1', title: '正常会话')],
      archived: <SessionSummary>[_summary('a1', title: '归档会话', archived: true)],
    );
    expect(find.byKey(const Key('drawer-archived-toggle')), findsOneWidget);
    await tester.tap(find.byKey(const Key('drawer-archived-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('drawer-archived-a1')), findsOneWidget);
    await tester.tap(find.byKey(const Key('drawer-unarchive-a1')));
    await tester.pumpAndSettle();
    expect(result.calls, contains('unarchive:a1'));
  });
  testWidgets('一行筛选栏 + 面板状态筛选（44dp、≤56dp）+ 今天/昨天/更早分组', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    final SessionSummary today = SessionSummary(
      id: 'today',
      title: '今天会话',
      updatedAt: now,
      state: SessionRunState.running,
    );
    final SessionSummary yesterday = SessionSummary(
      id: 'yesterday',
      title: '昨天会话',
      updatedAt: now.subtract(const Duration(days: 1)),
      state: SessionRunState.failed,
    );
    final SessionSummary earlier = SessionSummary(
      id: 'earlier',
      title: '更早草稿',
      updatedAt: now.subtract(const Duration(days: 10)),
      hasDraft: true,
    );
    await _pumpDrawer(tester, sessions: <SessionSummary>[today, yesterday, earlier]);
    expect(find.text('全部会话'), findsOneWidget);
    expect(find.byKey(const Key('drawer-filter-badge')), findsNothing);
    expect(find.byKey(const Key('drawer-filter-reset')), findsNothing);
    expect(
      tester.getSize(find.byKey(const Key('drawer-filter-bar'))).height,
      lessThanOrEqualTo(56),
    );
    expect(find.byKey(const Key('drawer-group-today')), findsOneWidget);
    expect(find.byKey(const Key('drawer-group-yesterday')), findsOneWidget);
    expect(find.byKey(const Key('drawer-group-earlier')), findsOneWidget);

    await _openDrawerFilter(tester);
    expect(
      tester.getSize(find.byKey(const Key('filter-status-all'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(tester.getSize(find.byKey(const Key('filter-status-all'))).width, lessThan(300));
    // 面板即时生效（未关闭前筛选栏徽标与摘要已更新）。
    await _pickFilter(tester, 'filter-status-running', close: false);
    expect(find.text('进行中'), findsWidgets);
    expect(find.byKey(const Key('drawer-filter-badge')), findsWidgets);
    await tester.tap(find.byKey(const Key('filter-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('今天会话'), findsOneWidget);
    expect(find.text('昨天会话'), findsNothing);

    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-status-failed');
    expect(find.text('昨天会话'), findsOneWidget);
    expect(find.text('今天会话'), findsNothing);

    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-status-draft');
    expect(find.text('更早草稿'), findsOneWidget);
    expect(find.text('今天会话'), findsNothing);
  });

  testWidgets('按工作区分组：默认第一/按名升序/已移除/未记录最后，可折叠，归档跟随分组', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    final List<SessionSummary> sessions = <SessionSummary>[
      _summary('d1', title: '默认一', workspace: 'default', updatedAt: now),
      _summary('d2', title: '默认二', workspace: 'default', updatedAt: now),
      _summary('b1', title: 'B 会话', workspace: 'proj-b', updatedAt: now),
      _summary('a1', title: 'A 会话', workspace: 'proj-a', updatedAt: now),
      _summary('r1', title: '已移除会话', workspace: 'ghost-ws', updatedAt: now),
      _summary('u1', title: '未记录会话', updatedAt: now),
    ];
    await _pumpDrawer(
      tester,
      sessions: sessions,
      archived: <SessionSummary>[
        _summary('ar1', title: '归档A', workspace: 'proj-a', archived: true, updatedAt: now),
      ],
      workspaceNames: const <String>['proj-b', 'default', 'proj-a'],
      size: const Size(390, 1600),
    );
    expect(find.textContaining('默认工作区 ·'), findsWidgets);
    // 切换分组方式不计入徽标。
    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-group-workspace');
    expect(find.byKey(const Key('drawer-filter-badge')), findsNothing);

    final double defaultY = tester
        .getTopLeft(find.byKey(const Key('drawer-workspace-group-default')))
        .dy;
    final double aY = tester.getTopLeft(find.byKey(const Key('drawer-workspace-group-proj-a'))).dy;
    final double bY = tester.getTopLeft(find.byKey(const Key('drawer-workspace-group-proj-b'))).dy;
    final double removedY = tester
        .getTopLeft(find.byKey(const Key('drawer-workspace-group-removed')))
        .dy;
    final double unrecordedY = tester
        .getTopLeft(find.byKey(const Key('drawer-workspace-group-unrecorded')))
        .dy;
    expect(defaultY < aY && aY < bY && bY < removedY && removedY < unrecordedY, isTrue);
    expect(find.text('默认工作区'), findsWidgets);
    expect(find.text('2 个会话'), findsWidgets);
    expect(find.text('已移除的工作区'), findsWidgets);
    expect(find.text('未记录'), findsWidgets);
    expect(
      tester.getSize(find.byKey(const Key('drawer-workspace-group-default'))).height,
      greaterThanOrEqualTo(44),
    );

    await tester.tap(find.byKey(const Key('drawer-workspace-group-proj-a')));
    await tester.pumpAndSettle();
    expect(find.text('A 会话'), findsNothing);
    await tester.tap(find.byKey(const Key('drawer-workspace-group-proj-a')));
    await tester.pumpAndSettle();
    expect(find.text('A 会话'), findsOneWidget);

    await tester.tap(find.byKey(const Key('drawer-archived-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('drawer-archived-workspace-group-proj-a')), findsOneWidget);
    expect(find.byKey(const Key('drawer-archived-ar1')), findsOneWidget);
  });

  testWidgets('筛选面板工作区列表 ≥2 才显示，与状态筛选组合，徽标 0/1/2 与重置', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    final List<SessionSummary> sessions = <SessionSummary>[
      _summary('d1', title: '默认一', workspace: 'default', updatedAt: now),
      _summary('a1', title: 'A 会话', workspace: 'proj-a', updatedAt: now, hasDraft: true),
      _summary('u1', title: '未记录会话', updatedAt: now),
    ];
    final ValueNotifier<SessionFilter> notifier = ValueNotifier<SessionFilter>(
      const SessionFilter(),
    );
    addTearDown(notifier.dispose);
    await _pumpDrawer(
      tester,
      sessions: sessions,
      workspaceNames: const <String>['default', 'proj-a'],
      filterNotifier: notifier,
    );
    await _openDrawerFilter(tester);
    expect(
      tester.getSize(find.byKey(const Key('filter-workspace-all'))).height,
      greaterThanOrEqualTo(44),
    );
    await _pickFilter(tester, 'filter-workspace-proj-a');
    expect(find.text('A 会话'), findsOneWidget);
    expect(find.text('默认一'), findsNothing);
    expect(find.byKey(const Key('drawer-filter-badge')), findsWidgets);
    expect(find.text('工作区：proj-a'), findsWidgets);

    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-status-draft');
    expect(notifier.value.badge, 2);
    expect(find.text('草稿 · proj-a'), findsWidgets);
    expect(find.text('A 会话'), findsOneWidget);

    // 清除筛选键立即恢复默认。
    await tester.tap(find.byKey(const Key('drawer-filter-reset')));
    await tester.pumpAndSettle();
    expect(notifier.value, const SessionFilter());
    expect(find.text('全部会话'), findsOneWidget);
    expect(find.byKey(const Key('drawer-filter-badge')), findsNothing);

    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-workspace-unrecorded');
    expect(find.text('未记录会话'), findsOneWidget);
    expect(find.text('A 会话'), findsNothing);

    // 只有一个工作区且无未记录时，面板内工作区块隐藏。
    await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[
        _summary('d1', title: '默认一', workspace: 'default', updatedAt: now),
      ],
      workspaceNames: const <String>['default'],
    );
    await _openDrawerFilter(tester);
    expect(find.byKey(const Key('filter-workspace-all')), findsNothing);
  });

  testWidgets('搜索命中工作区名显示片段；纯工作区空态与叠加状态空态口径', (WidgetTester tester) async {
    final result = await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[
        _summary('d1', title: '默认一', workspace: 'default'),
        _summary('a1', title: 'A 会话', workspace: 'proj-a'),
      ],
      workspaceNames: const <String>['default', 'proj-a', 'proj-b'],
    );
    result.searchResults.add(
      _summary('a1', title: 'A 会话', workspace: 'proj-a').withSnippet('工作区：proj-a'),
    );
    await tester.enterText(find.byKey(const Key('drawer-search')), 'proj-a');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('工作区：proj-a'), findsOneWidget);

    await tester.tap(find.byKey(const Key('drawer-search-clear')));
    await tester.pumpAndSettle();
    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-workspace-proj-b');
    expect(find.byKey(const Key('drawer-workspace-empty')), findsOneWidget);
    expect(find.text('该工作区还没有会话'), findsOneWidget);

    // 叠加状态筛选后空态文案为「没有匹配的会话」。
    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-status-draft');
    expect(find.byKey(const Key('drawer-workspace-empty')), findsNothing);
    expect(find.text('没有匹配的会话'), findsOneWidget);
  });

  testWidgets('360dp+1.3：筛选栏与面板不溢出、完成按钮始终可见，分组行高不增', (WidgetTester tester) async {
    final DateTime now = DateTime.now();
    const String longWs = 'a-very-long-workspace-name-for-layout-check';
    await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[
        _summary('d1', title: '默认一', workspace: 'default', updatedAt: now),
        _summary('l1', title: '长工作区会话', workspace: longWs, updatedAt: now),
        _summary('u1', title: '未记录会话', updatedAt: now),
      ],
      workspaceNames: const <String>['default', longWs],
      size: const Size(360, 640),
      textScale: 1.3,
    );
    expect(
      tester.getSize(find.byKey(const Key('drawer-filter-bar'))).height,
      lessThanOrEqualTo(56),
    );
    await _openDrawerFilter(tester);
    expect(
      tester.getSize(find.byKey(const Key('filter-sheet-done'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(tester.takeException(), isNull);
    await _pickFilter(tester, 'filter-group-workspace');
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('drawer-workspace-group-$longWs')), findsOneWidget);
  });
  testWidgets('搜索与状态/工作区筛选组合生效，且搜索态保留归档折叠', (WidgetTester tester) async {
    final result = await _pumpDrawer(
      tester,
      sessions: <SessionSummary>[
        _summary('d1', title: 'wscat 默认', workspace: 'default', state: SessionRunState.idle),
        _summary('f1', title: 'wscat 失败', workspace: 'wscat_ws2', state: SessionRunState.failed),
        _summary('r1', title: 'wscat 运行', workspace: 'wscat_ws2', state: SessionRunState.running),
      ],
      archived: <SessionSummary>[
        _summary('a1', title: '归档会话', workspace: 'default', archived: true),
      ],
      workspaceNames: const <String>['default', 'wscat_ws2'],
    );
    result.searchResults
      ..add(_summary('d1', title: 'wscat 默认', workspace: 'default'))
      ..add(
        _summary('f1', title: 'wscat 失败', workspace: 'wscat_ws2', state: SessionRunState.failed),
      )
      ..add(
        _summary('r1', title: 'wscat 运行', workspace: 'wscat_ws2', state: SessionRunState.running),
      );

    await tester.enterText(find.byKey(const Key('drawer-search')), 'wscat');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('wscat 默认'), findsOneWidget);
    expect(find.byKey(const Key('drawer-archived-toggle')), findsOneWidget);

    // 失败筛选 + 搜索：只剩失败条目。
    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-status-failed');
    expect(find.text('wscat 失败'), findsOneWidget);
    expect(find.text('wscat 默认'), findsNothing);
    expect(find.text('wscat 运行'), findsNothing);
    expect(find.byKey(const Key('drawer-archived-toggle')), findsOneWidget);

    // 切到全部状态 + 工作区 wscat_ws2：只剩该工作区条目。
    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-status-all');
    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-workspace-wscat_ws2');
    expect(find.text('wscat 失败'), findsOneWidget);
    expect(find.text('wscat 运行'), findsOneWidget);
    expect(find.text('wscat 默认'), findsNothing);

    // 再叠加失败：只剩失败条目；组合为空时显示「没有匹配的会话」。
    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-status-failed');
    expect(find.text('wscat 失败'), findsOneWidget);
    expect(find.text('wscat 运行'), findsNothing);
    await _openDrawerFilter(tester);
    await _pickFilter(tester, 'filter-workspace-default');
    expect(find.byKey(const Key('drawer-search-empty')), findsOneWidget);
    expect(find.text('没有匹配的会话'), findsOneWidget);
    expect(find.byKey(const Key('drawer-archived-toggle')), findsOneWidget);
  });
}
