import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';
import 'package:zcode_mobile/features/shell/zmo_session_drawer.dart';

SessionSummary _summary(
  String id, {
  String? title,
  bool pinned = false,
  bool archived = false,
  bool hasDraft = false,
  SessionRunState state = SessionRunState.idle,
}) => SessionSummary(
  id: id,
  title: title ?? id,
  updatedAt: DateTime(2026, 1, 2),
  state: state,
  pinned: pinned,
  archivedAt: archived ? '2026-01-02T00:00:00.000' : null,
  hasDraft: hasDraft,
);

Future<
  ({
    List<String> calls,
    List<SessionSummary> tapped,
    Future<List<SessionSummary>> Function(String query) onSearch,
    List<SessionSummary> searchResults,
  })
>
_pumpDrawer(
  WidgetTester tester, {
  List<SessionSummary> sessions = const <SessionSummary>[],
  List<SessionSummary> archived = const <SessionSummary>[],
  bool failSearch = false,
}) async {
  tester.view.physicalSize = const Size(390, 844);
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
      home: Scaffold(
        drawer: ZmoSessionDrawer(
          sessions: sessions,
          archivedSessions: archived,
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
  return (calls: calls, tapped: tapped, onSearch: onSearch, searchResults: searchResults);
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
    expect(find.textContaining('未找到'), findsOneWidget);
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
  testWidgets('筛选 chip 命中/不命中 + 今天/昨天/更早分组', (WidgetTester tester) async {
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
    expect(find.byKey(const Key('drawer-filter-all')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('drawer-filter-all'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(tester.getSize(find.byKey(const Key('drawer-filter-all'))).width, lessThan(300));
    expect(find.byKey(const Key('drawer-group-today')), findsOneWidget);
    expect(find.byKey(const Key('drawer-group-yesterday')), findsOneWidget);
    expect(find.byKey(const Key('drawer-group-earlier')), findsOneWidget);

    await tester.tap(find.byKey(const Key('drawer-filter-running')));
    await tester.pumpAndSettle();
    expect(find.text('今天会话'), findsOneWidget);
    expect(find.text('昨天会话'), findsNothing);

    await tester.tap(find.byKey(const Key('drawer-filter-failed')));
    await tester.pumpAndSettle();
    expect(find.text('昨天会话'), findsOneWidget);
    expect(find.text('今天会话'), findsNothing);

    await tester.tap(find.byKey(const Key('drawer-filter-draft')));
    await tester.pumpAndSettle();
    expect(find.text('更早草稿'), findsOneWidget);
    expect(find.text('今天会话'), findsNothing);
  });
}
