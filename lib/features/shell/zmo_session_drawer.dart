import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_brand.dart';
import '../../ui/components/zmo_glass.dart';
import '../../ui/components/zmo_state_view.dart';
import '../session/session_actions_sheet.dart';
import '../session/session_summary.dart';

/// 会话抽屉：任意主页面同一入口；本体实底，仅右缘 14dp 用玻璃。
///
/// B2-3：顶部搜索（200ms 防抖）、会话项 44dp 管理键与长按操作、已归档分组。
class ZmoSessionDrawer extends StatefulWidget {
  const ZmoSessionDrawer({
    super.key,
    required this.sessions,
    this.archivedSessions = const <SessionSummary>[],
    this.workspaceNames,
    required this.onNewSession,
    required this.onSettings,
    required this.onSessionTap,
    required this.freeSpaceLabel,
    this.onRename,
    this.onSetPinned,
    this.onArchive,
    this.onUnarchive,
    this.onDelete,
    this.onSearch,
  });

  final List<SessionSummary> sessions;
  final List<SessionSummary> archivedSessions;

  /// 当前已知工作区名；null 表示列表未读到（不判已移除）。
  final List<String>? workspaceNames;
  final VoidCallback onNewSession;
  final VoidCallback onSettings;
  final ValueChanged<SessionSummary> onSessionTap;
  final String freeSpaceLabel;
  final Future<void> Function(String id, String title)? onRename;
  final Future<void> Function(String id, bool pinned)? onSetPinned;
  final Future<void> Function(String id)? onArchive;
  final Future<void> Function(String id)? onUnarchive;
  final Future<void> Function(String id)? onDelete;
  final Future<List<SessionSummary>> Function(String query)? onSearch;

  @override
  State<ZmoSessionDrawer> createState() => _ZmoSessionDrawerState();
}

class _ZmoSessionDrawerState extends State<ZmoSessionDrawer> {
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode(debugLabel: 'drawer-search');
  Timer? _debounce;
  String _query = '';
  List<SessionSummary>? _results;
  bool _searching = false;
  String? _searchError;
  bool _showArchived = false;
  bool _searchFocused = false;
  String _filter = 'all';
  String _grouping = 'time';
  String? _workspaceFilter;
  final Set<String> _collapsedWorkspaceGroups = <String>{};

  bool _isKnownWorkspace(String name) {
    final List<String>? known = widget.workspaceNames;
    if (known == null) return true;
    return known.contains(name);
  }

  bool _isRemovedWorkspace(SessionSummary s) =>
      s.workspace != null && !_isKnownWorkspace(s.workspace!);

  bool _matchesFilter(SessionSummary s) {
    final bool statusMatch = switch (_filter) {
      'running' => s.state == SessionRunState.running || s.state == SessionRunState.pending,
      'failed' => s.state == SessionRunState.failed,
      'draft' => s.hasDraft,
      _ => true,
    };
    if (!statusMatch) return false;
    final String? wsFilter = _workspaceFilter;
    if (wsFilter == null) return true;
    if (wsFilter == '__unrecorded__') return s.workspace == null;
    if (wsFilter == '__removed__') return _isRemovedWorkspace(s);
    return s.workspace == wsFilter;
  }

  List<(String, String)> _workspaceChoices() {
    final List<String> names = <String>[];
    final List<String>? known = widget.workspaceNames;
    if (known != null) {
      if (known.contains('default')) names.add('default');
      final List<String> others = known.where((String n) => n != 'default').toList()..sort();
      names.addAll(others);
    } else {
      final Set<String> seen = <String>{
        for (final SessionSummary s in widget.sessions)
          if (s.workspace != null) s.workspace!,
      };
      if (seen.contains('default')) names.add('default');
      final List<String> others = seen.where((String n) => n != 'default').toList()..sort();
      names.addAll(others);
    }
    final bool hasUnrecorded = widget.sessions.any((SessionSummary s) => s.workspace == null);
    final bool hasRemoved = widget.sessions.any(_isRemovedWorkspace);
    return <(String, String)>[
      for (final String name in names) (name, workspaceDisplayName(name)),
      if (hasUnrecorded) ('__unrecorded__', kWorkspaceUnrecorded),
      if (hasRemoved) ('__removed__', '已移除的工作区'),
    ];
  }

  Widget _groupingToggle(ZmoTokens tokens) {
    Widget segment(String id, String label) {
      final bool selected = _grouping == id;
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          child: InkWell(
            key: Key('drawer-group-mode-$id'),
            borderRadius: BorderRadius.circular(tokens.radiusXs),
            onTap: () => setState(() => _grouping = id),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: selected ? tokens.accentSoft : tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(tokens.radiusXs),
                  ),
                  child: Text(
                    label,
                    style: ZmoType.caption.copyWith(
                      color: selected ? tokens.text : tokens.textSecondary,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: <Widget>[
          segment('time', '按时间'),
          const SizedBox(width: 6),
          segment('workspace', '按工作区'),
        ],
      ),
    );
  }

  Widget _workspaceFilterChips(ZmoTokens tokens) {
    final List<(String?, String)> choices = <(String?, String)>[
      (null, '全部工作区'),
      ..._workspaceChoices(),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: <Widget>[
          for (final (String? value, String label) in choices)
            InkWell(
              key: Key(
                value == null
                    ? 'drawer-workspace-filter-all'
                    : value == '__unrecorded__'
                    ? 'drawer-workspace-filter-unrecorded'
                    : value == '__removed__'
                    ? 'drawer-workspace-filter-removed'
                    : 'drawer-workspace-filter-$value',
              ),
              borderRadius: BorderRadius.circular(tokens.radiusXs),
              onTap: () => setState(() => _workspaceFilter = value),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: _workspaceFilter == value ? tokens.accentSoft : tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(tokens.radiusXs),
                    ),
                    child: Text(
                      label,
                      style: ZmoType.caption.copyWith(
                        color: _workspaceFilter == value ? tokens.text : tokens.textSecondary,
                        fontWeight: _workspaceFilter == value ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _workspaceGroupKey(SessionSummary s) {
    final String? ws = s.workspace;
    if (ws == null) return '__unrecorded__';
    if (!_isKnownWorkspace(ws)) return '__removed__';
    return ws;
  }

  List<String> _workspaceGroupOrder(Iterable<SessionSummary> sessions) {
    final Set<String> keys = <String>{
      for (final SessionSummary s in sessions) _workspaceGroupKey(s),
    };
    final List<String> order = <String>[];
    if (keys.contains('default')) order.add('default');
    final List<String> others =
        keys
            .where((String k) => k != 'default' && k != '__removed__' && k != '__unrecorded__')
            .toList()
          ..sort();
    order.addAll(others);
    if (keys.contains('__removed__')) order.add('__removed__');
    if (keys.contains('__unrecorded__')) order.add('__unrecorded__');
    return order;
  }

  String _workspaceGroupLabel(String key) {
    if (key == '__removed__') return '已移除的工作区';
    if (key == '__unrecorded__') return kWorkspaceUnrecorded;
    return workspaceDisplayName(key);
  }

  String _groupLabel(DateTime time) {
    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day);
    final DateTime day = DateTime(time.year, time.month, time.day);
    final int diff = today.difference(day).inDays;
    if (diff <= 0) return '今天';
    if (diff == 1) return '昨天';
    return '更早';
  }

  Widget _filterChips(ZmoTokens tokens) {
    final List<(String, String)> options = <(String, String)>[
      ('all', '全部'),
      ('running', '进行中'),
      ('failed', '失败'),
      ('draft', '草稿'),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: <Widget>[
          for (final (String id, String label) in options)
            InkWell(
              key: Key('drawer-filter-$id'),
              borderRadius: BorderRadius.circular(tokens.radiusXs),
              onTap: () => setState(() => _filter = id),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: _filter == id ? tokens.accentSoft : tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(tokens.radiusXs),
                    ),
                    child: Text(
                      label,
                      style: ZmoType.caption.copyWith(
                        color: _filter == id ? tokens.text : tokens.textSecondary,
                        fontWeight: _filter == id ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchFocus.removeListener(_onFocusChanged);
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (_searchFocus.hasFocus != _searchFocused && mounted) {
      setState(() => _searchFocused = _searchFocus.hasFocus);
    }
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    setState(() {
      _query = value;
      _searchError = null;
      if (value.trim().isEmpty) {
        _results = null;
        _searching = false;
      } else {
        _searching = true;
      }
    });
    if (value.trim().isEmpty) return;
    _debounce = Timer(const Duration(milliseconds: 200), () => _runSearch());
  }

  Future<void> _runSearch() async {
    final String query = _query.trim();
    if (query.isEmpty) return;
    final Future<List<SessionSummary>> Function(String query)? search = widget.onSearch;
    if (search == null) {
      if (mounted) setState(() => _searching = false);
      return;
    }
    try {
      final List<SessionSummary> results = await search(query);
      if (!mounted || query != _query.trim()) return;
      setState(() {
        _results = results;
        _searching = false;
        _searchError = null;
      });
    } on Object {
      if (!mounted || query != _query.trim()) return;
      setState(() {
        _searching = false;
        _searchError = '搜索失败';
      });
    }
  }

  void _clearSearch() {
    _debounce?.cancel();
    _search.clear();
    _searchFocus.unfocus();
    setState(() {
      _query = '';
      _results = null;
      _searching = false;
      _searchError = null;
      _searchFocused = false;
    });
  }

  Future<void> _openActions(SessionSummary session) async {
    await showSessionActionsSheet(
      context,
      session: session,
      onRename: widget.onRename ?? (String _, String _) async {},
      onSetPinned: widget.onSetPinned ?? (String _, bool _) async {},
      onArchive: widget.onArchive ?? (String _) async {},
      onUnarchive: widget.onUnarchive ?? (String _) async {},
      onDelete: widget.onDelete ?? (String _) async {},
    );
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final double width = math.min(MediaQuery.sizeOf(context).width * 0.86, 340);
    return Drawer(
      width: width,
      backgroundColor: tokens.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(),
      child: Row(
        children: <Widget>[
          Expanded(
            child: SafeArea(
              right: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const ZmoWordmark(),
                        const Spacer(),
                        IconButton(
                          onPressed: () => Scaffold.of(context).closeDrawer(),
                          tooltip: '关闭会话列表',
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    OutlinedButton.icon(
                      key: const Key('drawer-new-session'),
                      onPressed: () {
                        Scaffold.of(context).closeDrawer();
                        widget.onNewSession();
                      },
                      icon: const Icon(Icons.add_comment_outlined, size: 18),
                      label: const Text('新会话'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        side: BorderSide(color: tokens.lineStrong),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _searchField(tokens),
                    const SizedBox(height: 6),
                    Expanded(child: _body(tokens)),
                    Divider(height: 1, color: tokens.line),
                    const SizedBox(height: 4),
                    Row(
                      children: <Widget>[
                        TextButton.icon(
                          key: const Key('drawer-settings'),
                          onPressed: () {
                            Scaffold.of(context).closeDrawer();
                            widget.onSettings();
                          },
                          icon: const Icon(Icons.settings_outlined, size: 17),
                          label: const Text('设置'),
                        ),
                        const Spacer(),
                        Text(
                          widget.freeSpaceLabel,
                          style: ZmoType.monoOf(11.5, color: tokens.textTertiary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            width: 14,
            height: double.infinity,
            child: ZmoGlassBox(
              role: ZmoGlassRole.drawerEdge,
              borderRadius: BorderRadius.zero,
              tintColor: tokens.surface,
              solidColor: tokens.surface,
              borderColor: tokens.glassBorder,
              fallbackBorderColor: tokens.lineStrong,
              child: const SizedBox.expand(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchField(ZmoTokens tokens) {
    return SizedBox(
      height: 44,
      child: TextField(
        key: const Key('drawer-search'),
        controller: _search,
        focusNode: _searchFocus,
        minLines: 1,
        maxLines: 1,
        textInputAction: TextInputAction.search,
        onChanged: _onQueryChanged,
        style: ZmoType.body.copyWith(color: tokens.text),
        decoration: InputDecoration(
          hintText: '搜索会话',
          hintStyle: ZmoType.body.copyWith(color: tokens.textTertiary),
          filled: true,
          fillColor: tokens.surface,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          prefixIcon: Icon(Icons.search, size: 18, color: tokens.textTertiary),
          prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 44),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  key: const Key('drawer-search-clear'),
                  onPressed: _clearSearch,
                  tooltip: '清除搜索',
                  icon: Icon(Icons.close, size: 18, color: tokens.textTertiary),
                  style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
                ),
          suffixIconConstraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(tokens.radiusSm),
            borderSide: BorderSide(color: tokens.line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(tokens.radiusSm),
            borderSide: BorderSide(color: tokens.accent),
          ),
        ),
      ),
    );
  }

  Widget _body(ZmoTokens tokens) {
    if (_searchError != null) {
      return _searchErrorView(tokens);
    }
    if (_query.trim().isNotEmpty) {
      final List<SessionSummary> results = _results ?? const <SessionSummary>[];
      if (_searching && results.isEmpty) {
        return Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: tokens.accent),
          ),
        );
      }
      if (results.isEmpty) {
        return Center(
          child: ZmoStateView(
            compact: true,
            icon: Icons.search_off,
            title: '未找到“${_query.trim()}”',
            message: '换个关键词试试。',
            actions: <Widget>[
              TextButton(
                key: const Key('drawer-search-clear-empty'),
                onPressed: _clearSearch,
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: const Text('清除搜索'),
              ),
            ],
          ),
        );
      }
      return ListView.separated(
        key: const Key('drawer-search-results'),
        itemCount: results.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: tokens.line),
        itemBuilder: (BuildContext context, int index) {
          final SessionSummary session = results[index];
          return _DrawerSessionRow(
            session: session,
            highlightQuery: _query.trim(),
            snippet: session.matchSnippet,
            onTap: () {
              Scaffold.of(context).closeDrawer();
              widget.onSessionTap(session);
            },
            onMore: () => _openActions(session),
          );
        },
      );
    }
    if (_searchFocused && _query.trim().isEmpty) {
      return const Center(
        child: ZmoStateView(
          compact: true,
          icon: Icons.search,
          title: '搜索会话',
          message: '按标题、消息内容或文件名搜索。',
        ),
      );
    }
    if (widget.sessions.isEmpty && widget.archivedSessions.isEmpty) {
      return const Center(
        child: _DrawerEmpty(
          key: Key('drawer-empty'),
          title: '还没有会话',
          message: '发送第一条消息后，会话会出现在这里。',
        ),
      );
    }
    final List<SessionSummary> filtered = widget.sessions
        .where(_matchesFilter)
        .toList(growable: false);
    final List<(String, String)> wsChoices = _workspaceChoices();
    return ListView(
      children: <Widget>[
        _groupingToggle(tokens),
        _filterChips(tokens),
        if (wsChoices.length >= 2) _workspaceFilterChips(tokens),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: _workspaceFilter != null
                ? const ZmoStateView(
                    key: Key('drawer-workspace-empty'),
                    compact: true,
                    icon: Icons.folder_off_outlined,
                    title: '该工作区还没有会话',
                    message: '在这个工作区新建会话后会出现在这里。',
                  )
                : Text(
                    '没有匹配的会话',
                    textAlign: TextAlign.center,
                    style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                  ),
          )
        else if (_grouping == 'workspace')
          ..._buildWorkspaceGroups(tokens, filtered, archived: false)
        else
          ..._buildTimeGroups(tokens, filtered, archived: false),
        if (widget.archivedSessions.isNotEmpty) ...<Widget>[
          TextButton.icon(
            key: const Key('drawer-archived-toggle'),
            onPressed: () => setState(() => _showArchived = !_showArchived),
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(44),
              foregroundColor: tokens.textSecondary,
            ),
            icon: Icon(_showArchived ? Icons.expand_less : Icons.expand_more, size: 18),
            label: Text('已归档（${widget.archivedSessions.length}）'),
          ),
          if (_showArchived)
            if (_grouping == 'workspace')
              ..._buildWorkspaceGroups(tokens, widget.archivedSessions, archived: true)
            else
              ..._buildTimeGroups(tokens, widget.archivedSessions, archived: true),
        ],
      ],
    );
  }

  List<Widget> _buildTimeGroups(
    ZmoTokens tokens,
    List<SessionSummary> sessions, {
    required bool archived,
  }) {
    final List<String> groupOrder = <String>['今天', '昨天', '更早'];
    final Map<String, List<SessionSummary>> groups = <String, List<SessionSummary>>{
      for (final String g in groupOrder) g: <SessionSummary>[],
    };
    for (final SessionSummary session in sessions) {
      groups[_groupLabel(session.updatedAt)]!.add(session);
    }
    final List<Widget> children = <Widget>[];
    for (final String group in groupOrder) {
      if (groups[group]!.isEmpty) continue;
      final String keyName = group == '今天'
          ? 'today'
          : group == '昨天'
          ? 'yesterday'
          : 'earlier';
      children.add(
        Padding(
          key: Key(archived ? 'drawer-archived-group-$keyName' : 'drawer-group-$keyName'),
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
          child: Text(group, style: ZmoType.micro.copyWith(color: tokens.textTertiary)),
        ),
      );
      for (final SessionSummary session in groups[group]!) {
        children.add(_sessionRow(tokens, session, archived: archived));
        children.add(Divider(height: 1, color: tokens.line));
      }
    }
    return children;
  }

  List<Widget> _buildWorkspaceGroups(
    ZmoTokens tokens,
    List<SessionSummary> sessions, {
    required bool archived,
  }) {
    final List<String> order = _workspaceGroupOrder(sessions);
    final Map<String, List<SessionSummary>> groups = <String, List<SessionSummary>>{
      for (final String key in order) key: <SessionSummary>[],
    };
    for (final SessionSummary session in sessions) {
      groups[_workspaceGroupKey(session)]!.add(session);
    }
    final List<Widget> children = <Widget>[];
    for (final String key in order) {
      final List<SessionSummary> items = groups[key]!;
      if (items.isEmpty) continue;
      final bool collapsed = _collapsedWorkspaceGroups.contains('$archived:$key');
      final String keySafe = key == '__removed__'
          ? 'removed'
          : key == '__unrecorded__'
          ? 'unrecorded'
          : key.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      children.add(
        Material(
          color: tokens.bg,
          child: InkWell(
            key: Key(
              archived
                  ? 'drawer-archived-workspace-group-$keySafe'
                  : 'drawer-workspace-group-$keySafe',
            ),
            onTap: () => setState(() {
              final String id = '$archived:$key';
              if (!_collapsedWorkspaceGroups.remove(id)) _collapsedWorkspaceGroups.add(id);
            }),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: tokens.line),
                    bottom: BorderSide(color: tokens.line),
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        _workspaceGroupLabel(key),
                        key: Key(
                          archived
                              ? 'drawer-archived-workspace-group-label-$keySafe'
                              : 'drawer-workspace-group-label-$keySafe',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ZmoType.label.copyWith(
                          color: tokens.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${items.length} 个会话',
                      key: Key(
                        archived
                            ? 'drawer-archived-workspace-group-count-$keySafe'
                            : 'drawer-workspace-group-count-$keySafe',
                      ),
                      style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      collapsed ? Icons.expand_more : Icons.expand_less,
                      size: 16,
                      color: tokens.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      if (!collapsed) {
        for (final SessionSummary session in items) {
          children.add(_sessionRow(tokens, session, archived: archived));
          children.add(Divider(height: 1, color: tokens.line));
        }
      }
    }
    return children;
  }

  Widget _sessionRow(ZmoTokens tokens, SessionSummary session, {required bool archived}) {
    return _DrawerSessionRow(
      key: archived ? Key('drawer-archived-${session.id}') : null,
      session: session,
      onTap: () {
        Scaffold.of(context).closeDrawer();
        widget.onSessionTap(session);
      },
      onMore: () => _openActions(session),
      trailing: archived
          ? TextButton(
              key: Key('drawer-unarchive-${session.id}'),
              onPressed: widget.onUnarchive == null ? null : () => widget.onUnarchive!(session.id),
              style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
              child: const Text('恢复'),
            )
          : null,
    );
  }

  Widget _searchErrorView(ZmoTokens tokens) {
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.dangerSoft,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          border: Border(left: BorderSide(color: tokens.danger, width: 2)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: Text(_searchError ?? '搜索失败', style: ZmoType.body.copyWith(color: tokens.text)),
            ),
            const SizedBox(width: 8),
            TextButton(
              key: const Key('drawer-search-retry'),
              onPressed: _runSearch,
              style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DrawerEmpty extends StatelessWidget {
  const _DrawerEmpty({super.key, required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(tokens.radiusXs),
            border: Border.all(color: tokens.line),
          ),
          child: Icon(Icons.terminal, size: 20, color: tokens.textSecondary),
        ),
        const SizedBox(height: 10),
        Text(
          title,
          style: ZmoType.body.copyWith(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
            color: tokens.text,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          message,
          textAlign: TextAlign.center,
          style: ZmoType.caption.copyWith(color: tokens.textTertiary),
        ),
      ],
    );
  }
}

class _DrawerSessionRow extends StatelessWidget {
  const _DrawerSessionRow({
    super.key,
    required this.session,
    required this.onTap,
    this.onMore,
    this.trailing,
    this.highlightQuery,
    this.snippet,
  });

  final SessionSummary session;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final Widget? trailing;
  final String? highlightQuery;
  final String? snippet;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final Color dot = switch (session.state) {
      SessionRunState.running => tokens.accent,
      SessionRunState.pending => tokens.warning,
      SessionRunState.interrupted => tokens.warning,
      SessionRunState.failed => tokens.danger,
      SessionRunState.idle => tokens.textTertiary,
    };
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onMore,
        splashColor: tokens.surfaceSubtle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Row(
              children: <Widget>[
                if (session.pinned) ...<Widget>[
                  Container(
                    key: Key('drawer-pin-${session.id}'),
                    width: 3,
                    height: 28,
                    decoration: BoxDecoration(
                      color: tokens.accent,
                      borderRadius: BorderRadius.circular(1.5),
                    ),
                  ),
                  const SizedBox(width: 5),
                ],
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(color: dot, borderRadius: BorderRadius.circular(1)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          if (session.unread) ...<Widget>[
                            Container(
                              key: Key('drawer-unread-${session.id}'),
                              width: 5,
                              height: 5,
                              decoration: BoxDecoration(
                                color: tokens.accent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                            child: highlightQuery == null || highlightQuery!.isEmpty
                                ? Text(
                                    session.title,
                                    style: ZmoType.label.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: tokens.text,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  )
                                : _highlighted(
                                    session.title,
                                    highlightQuery!,
                                    tokens,
                                    base: ZmoType.label.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: tokens.text,
                                    ),
                                  ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: highlightQuery == null || highlightQuery!.isEmpty
                                ? Text(
                                    '${workspaceDisplayName(session.workspace)} · '
                                    '${sessionRelativeTime(session.updatedAt)} · '
                                    '${session.state.label}',
                                    style: ZmoType.caption.copyWith(
                                      color: tokens.textTertiary,
                                      fontSize: 11.5,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  )
                                : _highlighted(
                                    '${workspaceDisplayName(session.workspace)} · '
                                    '${sessionRelativeTime(session.updatedAt)} · '
                                    '${session.state.label}',
                                    highlightQuery!,
                                    tokens,
                                    base: ZmoType.caption.copyWith(
                                      color: tokens.textTertiary,
                                      fontSize: 11.5,
                                    ),
                                  ),
                          ),
                          if (session.hasDraft) ...<Widget>[
                            const SizedBox(width: 6),
                            Container(
                              key: Key('drawer-draft-${session.id}'),
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: tokens.accentSoft,
                                borderRadius: BorderRadius.circular(tokens.radiusXs),
                              ),
                              child: Text(
                                '草稿',
                                style: ZmoType.micro.copyWith(color: tokens.textSecondary),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (snippet != null && snippet!.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 2),
                        highlightQuery == null || highlightQuery!.isEmpty
                            ? Text(
                                snippet!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                              )
                            : _highlighted(
                                snippet!,
                                highlightQuery!,
                                tokens,
                                base: ZmoType.caption.copyWith(color: tokens.textSecondary),
                                maxLines: 2,
                              ),
                      ],
                    ],
                  ),
                ),
                if (trailing case final Widget child) child,
                if (onMore != null)
                  IconButton(
                    key: Key('drawer-more-${session.id}'),
                    onPressed: onMore,
                    tooltip: '会话操作',
                    style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
                    icon: Icon(Icons.more_horiz, size: 20, color: tokens.textTertiary),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _highlighted(
    String text,
    String query,
    ZmoTokens tokens, {
    required TextStyle base,
    int maxLines = 1,
  }) {
    final String lower = text.toLowerCase();
    final String needle = query.toLowerCase();
    final List<InlineSpan> spans = <InlineSpan>[];
    int start = 0;
    while (true) {
      final int index = lower.indexOf(needle, start);
      if (index < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (index > start) spans.add(TextSpan(text: text.substring(start, index)));
      spans.add(
        TextSpan(
          text: text.substring(index, index + needle.length),
          style: base.copyWith(color: tokens.accent, fontWeight: FontWeight.w600),
        ),
      );
      start = index + needle.length;
      if (start >= text.length) break;
    }
    return Text.rich(
      TextSpan(style: base, children: spans),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}
