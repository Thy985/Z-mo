import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/format/byte_format.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/platform_engine_bridge.dart';
import '../../ui/components/zmo_state_view.dart';
import 'workspace_client.dart';
import 'workspace_models.dart';

/// 合并后的「工作区」页：当前工作区卡 + 管理操作（选择目录/高级输入路径/恢复默认/移除）
/// + 文件只读浏览（目录展开、只读预览）。
///
/// [client] 为空时只显示文件浏览（兼容旧调用）；[browser] 为空时只显示管理区。
class WorkspacePage extends StatefulWidget {
  const WorkspacePage({
    super.key,
    this.browser,
    this.client,
    this.onWorkspaceChanged,
    this.canSwitchWorkspace,
    this.switchGuardListenable,
    this.onGoStop,
    this.onOpenWorkspaceSettings,
    this.sessionCounts,
  });

  final WorkspaceBrowser? browser;
  final EngineWorkspaceClient? client;
  final Future<void> Function()? onWorkspaceChanged;
  final bool Function()? canSwitchWorkspace;
  final Listenable? switchGuardListenable;
  final VoidCallback? onGoStop;

  /// 旧入口：跳转独立工作区设置页（合并后仅兼容旧测试/调用）。
  final Future<void> Function()? onOpenWorkspaceSettings;

  /// 各工作区名下的会话计数（可选；用于工作区列表与移除提示）。
  final Map<String, int>? sessionCounts;

  /// 列表只显示短路径，完整路径放 tooltip/详情，避免 360dp 截成无信息串。
  static String shortPath(String path) {
    final List<String> parts = path
        .split(RegExp(r'[\\/]'))
        .where((String p) => p.isNotEmpty)
        .toList(growable: false);
    if (parts.length >= 2) return '…/workspace/${parts.last}';
    return parts.isEmpty ? path : parts.last;
  }

  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage> {
  bool _loading = true;
  String? _error;
  String _rootPath = '';
  List<WorkspaceEntry> _root = const <WorkspaceEntry>[];
  final Map<String, List<WorkspaceEntry>> _children = <String, List<WorkspaceEntry>>{};
  final Map<String, String> _childErrors = <String, String>{};
  final Set<String> _expanded = <String>{};
  final Set<String> _busyNodes = <String>{};

  // 工作区管理状态
  bool _managementLoading = true;
  bool _busy = false;
  List<WorkspaceOption> _items = const <WorkspaceOption>[];
  WorkspaceInfo? _current;
  String? _fallbackReason;
  String? _errorText;
  bool _errorIsValidation = false;
  String? _retryPath;
  bool _advancedOpen = false;

  @override
  void initState() {
    super.initState();
    widget.switchGuardListenable?.addListener(_onGuardChanged);
    if (widget.client != null) unawaited(_reloadManagement());
    if (widget.browser != null) _loadRoot();
  }

  @override
  void dispose() {
    widget.switchGuardListenable?.removeListener(_onGuardChanged);
    super.dispose();
  }

  void _onGuardChanged() {
    if (mounted) setState(() {});
  }

  bool get _switchBlocked => widget.canSwitchWorkspace?.call() == false;

  Future<void> _reloadManagement() async {
    final EngineWorkspaceClient? client = widget.client;
    if (client == null) return;
    if (!mounted) return;
    setState(() {
      _managementLoading = true;
      _errorText = null;
      _errorIsValidation = false;
    });
    try {
      final WorkspaceInfo? info = await client.fetchInfo();
      final WorkspaceListResult listed = await client.listWorkspaces();
      if (!mounted) return;
      final WorkspaceOption? current = listed.current;
      setState(() {
        _items = listed.items;
        _current =
            info ??
            (current == null
                ? null
                : WorkspaceInfo(
                    path: current.path,
                    name: current.name,
                    isDefault: current.isDefault,
                  ));
        _fallbackReason = info?.fallbackReason ?? listed.fallbackReason;
        _managementLoading = false;
      });
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _managementLoading = false;
        _errorText = '读取工作区失败：${error.message}';
        _errorIsValidation = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _managementLoading = false;
        _errorText = '读取工作区失败：$error';
        _errorIsValidation = false;
      });
    }
  }

  Future<void> _loadRoot() async {
    final WorkspaceBrowser? browser = widget.browser;
    if (browser == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final String path = await browser.workspacePath();
      final List<WorkspaceEntry> entries = await browser.listDirectory(path);
      if (!mounted) return;
      setState(() {
        _rootPath = path;
        _root = entries;
        _children.clear();
        _childErrors.clear();
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _openWorkspaceSettings() async {
    await widget.onOpenWorkspaceSettings!.call();
    if (!mounted) return;
    await _resetBrowserAndReload();
  }

  Future<void> _resetBrowserAndReload() async {
    final WorkspaceBrowser? browser = widget.browser;
    if (browser is WorkspaceCacheResettable) {
      await (browser as WorkspaceCacheResettable).reset();
    }
    if (!mounted) return;
    if (browser != null) await _loadRoot();
  }

  String _displayName(WorkspaceOption option) => option.isDefault ? '默认工作区' : option.name;

  void _showBlockedSnack() {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        // 有界时长：不跨页残留，也不长时间覆盖对话页输入区。
        // material_ui 默认 persist = action != null：带「去停止」action 时必须显式关掉，
        // 否则 scaffold 不启超时定时器，duration 4s 会被忽略。
        persist: false,
        duration: const Duration(seconds: 4),
        content: const Text('回合进行中，先到对话页点 ■ 停止再切换工作区。'),
        action: widget.onGoStop == null
            ? null
            : SnackBarAction(label: '去停止', onPressed: widget.onGoStop!),
      ),
    );
  }

  Future<bool> _confirmSwitchLabel(String label) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('更改工作区？'),
        content: Text(
          '将切换到「$label」。已有会话的历史记录会保留，但不会迁移工作区文件；之后的新回合将在新工作区中进行。',
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          TextButton(
            key: const Key('workspace-confirm-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('workspace-confirm-switch'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('更改'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _confirmSwitch(WorkspaceOption option) async {
    if (_busy || _switchBlocked || option.name == _current?.name) return;
    if (!await _confirmSwitchLabel(_displayName(option)) || !mounted) return;
    await _applySetPath(option.name);
  }

  Future<void> _applySetPath(String value) async {
    final EngineWorkspaceClient? client = widget.client;
    if (client == null || _busy || _switchBlocked) return;
    setState(() {
      _busy = true;
      _errorText = null;
      _errorIsValidation = false;
      _retryPath = value;
    });
    try {
      await client.setPath(value);
      await widget.onWorkspaceChanged?.call();
      if (!mounted) return;
      await _reloadManagement();
      if (!mounted) return;
      await _resetBrowserAndReload();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _retryPath = null;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('工作区已切换，新会话将从此目录开始。')));
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        final bool validation = const <String>{
          'invalid_path',
          'invalid_name',
          'outside_root',
          'not_found',
          'not_directory',
          'not_writable',
          'reserved_name',
          'exists',
        }.contains(error.code);
        if (validation) {
          _errorText = '这个文件夹不在 Z-mo 能用的范围内，请从下面列表选一个';
          _errorIsValidation = true;
          _retryPath = null;
        } else {
          _errorText = '工作区切换失败，已保留原工作区：${error.message}';
          _errorIsValidation = false;
        }
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = '工作区切换失败，已保留原工作区：$error';
        _errorIsValidation = false;
      });
    }
  }

  Future<void> _confirmReset() async {
    final EngineWorkspaceClient? client = widget.client;
    if (client == null || _busy || _switchBlocked || _current?.isDefault != false) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('恢复默认工作区？'),
        content: const Text('将回到默认工作区。已有会话的历史记录会保留，但不会迁移工作区文件。'),
        actions: <Widget>[
          TextButton(
            key: const Key('workspace-reset-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('workspace-reset-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _errorText = null;
      _errorIsValidation = false;
      _retryPath = null;
    });
    try {
      await client.resetWorkspace();
      await widget.onWorkspaceChanged?.call();
      if (!mounted) return;
      await _reloadManagement();
      if (!mounted) return;
      await _resetBrowserAndReload();
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已恢复默认工作区。')));
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = '无法使用该工作区：${error.message}';
      });
    }
  }

  Future<void> _confirmRemove(WorkspaceOption option) async {
    final EngineWorkspaceClient? client = widget.client;
    if (client == null || _busy || _switchBlocked || option.isDefault) return;
    final int count = widget.sessionCounts?[option.name] ?? 0;
    final String contentText = count > 0
        ? '仅从列表移除「${option.name}」，不会删除目录内的文件。该工作区下有 $count 个会话，移除后历史会话仍保留在列表中。'
        : '仅从列表移除「${option.name}」，不会删除目录内的文件。';
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('从列表移除工作区？'),
        content: Text(contentText, maxLines: 4, overflow: TextOverflow.ellipsis),
        actions: <Widget>[
          TextButton(
            key: const Key('workspace-remove-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('workspace-remove-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _errorText = null;
      _errorIsValidation = false;
      _retryPath = null;
    });
    try {
      await client.removeWorkspace(option.name);
      await widget.onWorkspaceChanged?.call();
      if (!mounted) return;
      await _reloadManagement();
      if (!mounted) return;
      await _resetBrowserAndReload();
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已从列表移除「${option.name}」。')));
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = '移除工作区失败：${error.message}';
      });
    }
  }

  Future<void> _openCreateDialog() async {
    final EngineWorkspaceClient? client = widget.client;
    if (client == null || _busy || _switchBlocked) return;
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => _CreateWorkspaceDialog(),
    );
    if (name == null || !mounted) return;
    setState(() {
      _busy = true;
      _errorText = null;
      _errorIsValidation = false;
      _retryPath = null;
    });
    try {
      await client.createWorkspace(name);
      if (!mounted) return;
      await _reloadManagement();
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已创建「$name」，点击列表项切换后生效。')));
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = '新建工作区失败：${error.message}';
      });
    }
  }

  Future<void> _openDirectorySheet() async {
    if (_busy || _switchBlocked) return;
    final String? selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        final ZmoTokens tokens = ZmoTokens.of(sheetContext);
        return SafeArea(
          top: false,
          child: Container(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.8),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.vertical(top: Radius.circular(tokens.radiusLg)),
            ),
            child: Material(
              color: tokens.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(tokens.radiusLg)),
                side: BorderSide(color: tokens.line),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text('选择目录', style: ZmoType.title.copyWith(color: tokens.text)),
                        ),
                        IconButton(
                          key: const Key('workspace-directory-close'),
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          tooltip: '关闭',
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      children: <Widget>[
                        for (final WorkspaceOption option in _items)
                          ListTile(
                            key: Key('workspace-dir-option-${option.name}'),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                            title: Text(
                              _displayName(option),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              WorkspacePage.shortPath(option.path),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ZmoType.monoOf(11, color: tokens.textTertiary),
                            ),
                            trailing: option.name == _current?.name
                                ? Icon(Icons.check_circle_outline, size: 18, color: tokens.accent)
                                : null,
                            onTap: () => Navigator.of(sheetContext).pop(option.name),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: OutlinedButton.icon(
                      key: const Key('workspace-sheet-create'),
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        unawaited(_openCreateDialog());
                      },
                      icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                      label: const Text('新建工作区'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (selected == null || !mounted) return;
    final WorkspaceOption option = _items.firstWhere(
      (WorkspaceOption o) => o.name == selected,
      orElse: () =>
          WorkspaceOption(name: selected, path: selected, isDefault: selected == 'default'),
    );
    await _confirmSwitch(option);
  }

  String get _workspaceRoot {
    final String path = _current?.path ?? '';
    if (path.isEmpty) return '';
    final List<String> parts = path
        .split(RegExp(r'[\\/]'))
        .where((String p) => p.isNotEmpty)
        .toList();
    if (parts.length <= 1) return path;
    return '${path.startsWith('/') ? '/' : ''}${parts.sublist(0, parts.length - 1).join('/')}';
  }

  Future<void> _openPathDialog() async {
    if (_busy || _switchBlocked) return;
    final String root = _workspaceRoot;
    final String? path = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => _PathInputDialog(rootPath: root),
    );
    if (path == null || !mounted) return;
    if (!_guardSwitch()) return;
    if (!await _confirmSwitchLabel(path) || !mounted) return;
    await _applySetPath(path);
  }

  bool _guardSwitch() => !_switchBlocked;

  Future<void> _retryLast() async {
    final String? path = _retryPath;
    if (path != null) {
      await _applySetPath(path);
    } else {
      await _reloadManagement();
    }
  }

  Future<void> _reselect() async {
    setState(() {
      _errorText = null;
      _errorIsValidation = false;
      _retryPath = null;
    });
    await _openDirectorySheet();
  }

  Future<void> _toggle(WorkspaceEntry entry) async {
    if (!entry.isDirectory) return;
    if (_expanded.contains(entry.path)) {
      setState(() => _expanded.remove(entry.path));
      return;
    }
    setState(() => _expanded.add(entry.path));
    if (_children.containsKey(entry.path) || _busyNodes.contains(entry.path)) return;
    setState(() => _busyNodes.add(entry.path));
    try {
      final List<WorkspaceEntry> entries = await widget.browser!.listDirectory(entry.path);
      if (!mounted) return;
      setState(() {
        _children[entry.path] = entries;
        _childErrors.remove(entry.path);
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _childErrors[entry.path] = '$error');
    } finally {
      if (mounted) setState(() => _busyNodes.remove(entry.path));
    }
  }

  Future<void> _openFile(WorkspaceEntry entry) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            WorkspaceFilePreviewPage(browser: widget.browser!, entry: entry),
      ),
    );
  }

  ButtonStyle _disabledStyle(ZmoTokens tokens, {bool danger = false}) => OutlinedButton.styleFrom(
    minimumSize: const Size(0, 44),
    padding: const EdgeInsets.symmetric(horizontal: 6),
    foregroundColor: danger ? tokens.danger : tokens.textTertiary,
    disabledForegroundColor: tokens.textTertiary,
    side: BorderSide(color: tokens.line),
  );

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final bool hasManagement = widget.client != null;
    final bool hasBrowser = widget.browser != null;
    return PopScope(
      // 离开工作区页时清掉页内 SnackBar，避免跨页残留并盖住输入区。
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      },
      child: Scaffold(
        backgroundColor: tokens.bg,
        appBar: AppBar(
          toolbarHeight: 56,
          backgroundColor: tokens.bg,
          title: Text('工作区', style: ZmoType.title.copyWith(color: tokens.text)),
          actions: <Widget>[
            if (widget.onOpenWorkspaceSettings != null)
              IconButton(
                key: const Key('workspace-change'),
                onPressed: _loading ? null : _openWorkspaceSettings,
                icon: const Icon(Icons.edit_outlined),
                tooltip: '更改工作区',
              ),
            if (hasBrowser)
              IconButton(
                key: const Key('workspace-refresh'),
                onPressed: _loading ? null : _loadRoot,
                icon: const Icon(Icons.refresh),
                tooltip: '刷新工作区',
              ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: CustomScrollView(
            slivers: <Widget>[
              if (hasManagement) SliverToBoxAdapter(child: _managementSection(tokens)),
              if (hasBrowser) SliverToBoxAdapter(child: _fileHeader(tokens)),
              if (hasBrowser) ..._fileSlivers(tokens),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fileHeader(ZmoTokens tokens) {
    return Padding(
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 12, tokens.pagePadding, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '文件（只读）',
            style: ZmoType.label.copyWith(color: tokens.text, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Text(
            _rootPath.isEmpty ? '读取默认工作区…' : WorkspacePage.shortPath(_rootPath),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ZmoType.monoOf(11, color: tokens.textTertiary),
          ),
        ],
      ),
    );
  }

  List<Widget> _fileSlivers(ZmoTokens tokens) {
    if (_loading) {
      return const <Widget>[
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
        ),
      ];
    }
    final String? error = _error;
    if (error != null) {
      return <Widget>[
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding, vertical: 12),
            child: ZmoStateView(
              key: const Key('workspace-error'),
              title: '工作区加载失败',
              message: error,
              icon: Icons.folder_off_outlined,
              actions: <Widget>[
                TextButton(
                  key: const Key('workspace-retry'),
                  onPressed: _loadRoot,
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    if (_root.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding, vertical: 12),
            child: const ZmoStateView(
              key: Key('workspace-empty'),
              title: '工作区还没有文件',
              message: 'Agent 写入或修改文件后会出现在这里。',
              icon: Icons.folder_open_outlined,
            ),
          ),
        ),
      ];
    }
    final List<_TreeRow> rows = _flatten();
    return <Widget>[
      SliverList(
        key: const Key('workspace-tree'),
        delegate: SliverChildBuilderDelegate(
          (BuildContext context, int index) => Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding),
            child: _row(tokens, rows[index]),
          ),
          childCount: rows.length,
        ),
      ),
    ];
  }

  Widget _managementSection(ZmoTokens tokens) {
    final bool blocked = _switchBlocked;
    final bool disabled = blocked || _busy;
    final WorkspaceInfo? current = _current;
    final WorkspaceOption? currentOption = current == null
        ? null
        : _items.cast<WorkspaceOption?>().firstWhere(
            (WorkspaceOption? o) => o!.name == current.name,
            orElse: () => null,
          );
    return Padding(
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_errorText != null) ...<Widget>[
            _ErrorBar(
              message: _errorText!,
              onRetry: _errorIsValidation || _busy ? null : _retryLast,
              onReselect: _errorIsValidation && !_busy ? _reselect : null,
            ),
            const SizedBox(height: 8),
          ],
          if (_errorIsValidation && _items.isNotEmpty) ...<Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final WorkspaceOption option in _items)
                  OutlinedButton(
                    key: Key('workspace-error-option-${option.name}'),
                    onPressed: _busy ? null : () => _confirmSwitch(option),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                    child: Text(_displayName(option)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          if (_fallbackReason != null) ...<Widget>[
            _FallbackNotice(message: _fallbackReason!),
            const SizedBox(height: 8),
          ],
          if (blocked) ...<Widget>[
            _TurnActiveNotice(onGoStop: widget.onGoStop),
            const SizedBox(height: 8),
          ],
          _currentCard(tokens),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final List<Widget> buttons = <Widget>[
                _blockedWrap(
                  blocked: blocked,
                  child: OutlinedButton.icon(
                    key: const Key('workspace-select-directory'),
                    onPressed: disabled ? null : _openDirectorySheet,
                    icon: const Icon(Icons.folder_open_outlined, size: 16),
                    label: const Text('选择目录', maxLines: 1, overflow: TextOverflow.ellipsis),
                    style: _disabledStyle(tokens),
                  ),
                ),
                _blockedWrap(
                  blocked: blocked,
                  child: OutlinedButton.icon(
                    key: const Key('workspace-create'),
                    onPressed: disabled ? null : _openCreateDialog,
                    icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                    label: const Text('新建', maxLines: 1, overflow: TextOverflow.ellipsis),
                    style: _disabledStyle(tokens),
                  ),
                ),
                OutlinedButton.icon(
                  key: const Key('workspace-advanced-toggle'),
                  onPressed: _busy ? null : () => setState(() => _advancedOpen = !_advancedOpen),
                  icon: const Icon(Icons.tune, size: 16),
                  label: const Text('高级', maxLines: 1, overflow: TextOverflow.ellipsis),
                  style: _disabledStyle(tokens),
                ),
                if (current?.isDefault == false)
                  _blockedWrap(
                    blocked: blocked,
                    child: OutlinedButton.icon(
                      key: const Key('workspace-reset-default'),
                      onPressed: disabled ? null : _confirmReset,
                      icon: const Icon(Icons.restore, size: 16),
                      label: const Text('恢复默认', maxLines: 1, overflow: TextOverflow.ellipsis),
                      style: _disabledStyle(tokens),
                    ),
                  ),
                if (current?.isDefault == false && currentOption != null)
                  _blockedWrap(
                    blocked: blocked,
                    child: OutlinedButton.icon(
                      key: const Key('workspace-remove-current'),
                      onPressed: disabled ? null : () => _confirmRemove(currentOption),
                      icon: const Icon(Icons.delete_outline, size: 16),
                      label: const Text('移除', maxLines: 1, overflow: TextOverflow.ellipsis),
                      style: _disabledStyle(tokens, danger: true),
                    ),
                  ),
              ];
              final int columns = buttons.length >= 5 ? 3 : 2;
              final double width = (constraints.maxWidth - 8 * (columns - 1)) / columns;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final Widget button in buttons) SizedBox(width: width, child: button),
                ],
              );
            },
          ),
          if (_advancedOpen) ...<Widget>[
            const SizedBox(height: 8),
            _blockedWrap(
              blocked: blocked,
              child: OutlinedButton.icon(
                key: const Key('workspace-input-path'),
                onPressed: disabled ? null : _openPathDialog,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('输入路径'),
                style: _disabledStyle(tokens),
              ),
            ),
          ],
          const SizedBox(height: 10),
          if (_managementLoading)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            for (final WorkspaceOption option in _items) ...<Widget>[
              _workspaceRow(tokens, option, disabled, blocked),
              const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }

  Widget _blockedWrap({required bool blocked, required Widget child}) {
    if (!blocked) return child;
    return Stack(
      children: <Widget>[
        Opacity(opacity: 0.38, child: child),
        Positioned.fill(
          child: Semantics(
            button: true,
            label: '回合进行中，工作区操作暂不可用',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showBlockedSnack,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _currentCard(ZmoTokens tokens) {
    final WorkspaceInfo? current = _current;
    final String name = current == null ? '未知' : (current.isDefault ? '默认工作区' : current.name);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        border: Border.all(color: tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '当前工作区：$name',
                  style: ZmoType.body.copyWith(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.text,
                  ),
                ),
              ),
              if (current?.isDefault == true)
                Container(
                  key: const Key('workspace-default-badge'),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: tokens.accentSoft,
                    borderRadius: BorderRadius.circular(tokens.radiusXs),
                  ),
                  child: Text(
                    '默认',
                    style: ZmoType.micro.copyWith(
                      color: tokens.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Tooltip(
            message: current?.path ?? '未读取到工作区路径',
            child: Text(
              current == null ? '未读取到工作区路径' : WorkspacePage.shortPath(current.path),
              key: const Key('workspace-current-path'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.monoOf(12, color: tokens.textTertiary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _workspaceRow(ZmoTokens tokens, WorkspaceOption option, bool disabled, bool blocked) {
    final bool isCurrent = option.name == _current?.name;
    return Material(
      color: tokens.surface,
      borderRadius: BorderRadius.circular(tokens.radiusSm),
      child: InkWell(
        key: Key('workspace-item-${option.name}'),
        onTap: disabled || isCurrent ? null : () => _confirmSwitch(option),
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: tokens.listRowHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: <Widget>[
                Icon(Icons.folder_outlined, size: 18, color: tokens.textSecondary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _displayName(option),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ZmoType.body.copyWith(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w500,
                          color: tokens.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${WorkspacePage.shortPath(option.path)}'
                        '${widget.sessionCounts?[option.name] != null ? ' · ${widget.sessionCounts![option.name]} 个会话' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ZmoType.monoOf(11, color: tokens.textTertiary),
                      ),
                    ],
                  ),
                ),
                if (isCurrent)
                  Padding(
                    key: Key('workspace-current-${option.name}'),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(Icons.check_circle_outline, size: 18, color: tokens.accent),
                  )
                else
                  _blockedWrap(
                    blocked: blocked,
                    child: TextButton(
                      key: Key('workspace-switch-${option.name}'),
                      onPressed: disabled ? null : () => _confirmSwitch(option),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        foregroundColor: tokens.textTertiary,
                        disabledForegroundColor: tokens.textTertiary,
                      ),
                      child: const Text('切换'),
                    ),
                  ),
                if (!option.isDefault)
                  _blockedWrap(
                    blocked: blocked,
                    child: IconButton(
                      key: Key('workspace-remove-${option.name}'),
                      onPressed: disabled ? null : () => _confirmRemove(option),
                      tooltip: '从列表移除',
                      style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
                      icon: Icon(Icons.delete_outline, size: 18, color: tokens.danger),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<_TreeRow> _flatten() {
    final List<_TreeRow> rows = <_TreeRow>[];
    void walk(List<WorkspaceEntry> entries, int depth) {
      for (final WorkspaceEntry entry in entries) {
        rows.add(_TreeRow(entry, depth));
        if (entry.isDirectory && _expanded.contains(entry.path)) {
          final List<WorkspaceEntry>? children = _children[entry.path];
          if (children != null) walk(children, depth + 1);
        }
      }
    }

    walk(_root, 0);
    return rows;
  }

  Widget _row(ZmoTokens tokens, _TreeRow row) {
    final WorkspaceEntry entry = row.entry;
    final bool expanded = _expanded.contains(entry.path);
    final bool busy = _busyNodes.contains(entry.path);
    final String? childError = _childErrors[entry.path];
    return Material(
      key: Key('workspace-node-${entry.path}'),
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        onTap: entry.isDirectory ? () => _toggle(entry) : () => _openFile(entry),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: EdgeInsets.fromLTRB(4.0 + row.depth * 16, 10, 6, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    if (entry.isDirectory)
                      Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        size: 18,
                        color: tokens.textTertiary,
                      )
                    else
                      const SizedBox(width: 18),
                    const SizedBox(width: 4),
                    Icon(
                      entry.isDirectory ? Icons.folder_outlined : Icons.description_outlined,
                      size: 18,
                      color: entry.isDirectory ? tokens.accent : tokens.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ZmoType.body.copyWith(
                          fontSize: 14,
                          color: tokens.text,
                          fontWeight: entry.isDirectory ? FontWeight.w500 : FontWeight.w400,
                        ),
                      ),
                    ),
                    if (busy)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 1.6, color: tokens.accent),
                      )
                    else if (!entry.isDirectory)
                      Icon(Icons.chevron_right, size: 18, color: tokens.textTertiary),
                  ],
                ),
                if (childError != null) ...<Widget>[
                  const SizedBox(height: 4),
                  Padding(
                    padding: EdgeInsets.only(left: 44.0 + row.depth * 16),
                    child: Text(
                      childError,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.caption.copyWith(color: tokens.danger),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TurnActiveNotice extends StatelessWidget {
  const _TurnActiveNotice({this.onGoStop});

  final VoidCallback? onGoStop;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Semantics(
      liveRegion: true,
      label: '当前有回合进行中，请先停止后再切换工作区',
      child: Container(
        key: const Key('workspace-turn-active-notice'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: tokens.warningSoft,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
        ),
        child: Row(
          children: <Widget>[
            Icon(Icons.info_outline, size: 16, color: tokens.warning),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '当前有回合进行中，请先停止后再切换工作区',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ZmoType.caption.copyWith(color: tokens.textSecondary),
              ),
            ),
            if (onGoStop != null)
              TextButton(
                key: const Key('workspace-go-stop'),
                onPressed: onGoStop,
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: const Text('去停止'),
              ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBar extends StatelessWidget {
  const _ErrorBar({required this.message, this.onRetry, this.onReselect});

  final String message;
  final VoidCallback? onRetry;
  final VoidCallback? onReselect;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Semantics(
      liveRegion: true,
      label: '工作区切换失败：$message',
      child: Container(
        key: const Key('workspace-error-bar'),
        padding: const EdgeInsets.only(left: 10, right: 4, top: 4, bottom: 4),
        decoration: BoxDecoration(
          color: tokens.danger.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          border: Border.all(color: tokens.danger.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ZmoType.caption.copyWith(color: tokens.danger),
              ),
            ),
            if (onRetry != null)
              TextButton(
                key: const Key('workspace-error-retry'),
                onPressed: onRetry,
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: const Text('重试'),
              ),
            if (onReselect != null)
              TextButton(
                key: const Key('workspace-error-reselect'),
                onPressed: onReselect,
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: const Text('重新选择'),
              ),
          ],
        ),
      ),
    );
  }
}

class _FallbackNotice extends StatelessWidget {
  const _FallbackNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Container(
      key: const Key('workspace-fallback-notice'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.warningSoft,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.info_outline, size: 16, color: tokens.warning),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

class _CreateWorkspaceDialog extends StatefulWidget {
  @override
  State<_CreateWorkspaceDialog> createState() => _CreateWorkspaceDialogState();
}

class _CreateWorkspaceDialogState extends State<_CreateWorkspaceDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  static final RegExp _name = RegExp(r'^[A-Za-z0-9._-]{1,40}$');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String name = _controller.text.trim();
    if (name == 'default' || name == '.' || name == '..') {
      setState(() => _error = 'default / . / .. 为保留名称');
      return;
    }
    if (!_name.hasMatch(name)) {
      setState(() => _error = '名称仅支持字母、数字、点、下划线、连字符，长度 1-40');
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建工作区'),
      content: TextField(
        key: const Key('workspace-create-input'),
        controller: _controller,
        autofocus: true,
        maxLength: 40,
        decoration: InputDecoration(hintText: '输入工作区名称', errorText: _error),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: <Widget>[
        TextButton(
          key: const Key('workspace-create-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('workspace-create-confirm'),
          onPressed: _submit,
          style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
          child: const Text('新建'),
        ),
      ],
    );
  }
}

class _PathInputDialog extends StatefulWidget {
  const _PathInputDialog({this.rootPath = ''});

  final String rootPath;

  @override
  State<_PathInputDialog> createState() => _PathInputDialogState();
}

class _PathInputDialogState extends State<_PathInputDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String value = _controller.text.trim();
    if (value.isEmpty) {
      setState(() => _error = '填目录名（如 smoke_ws1）或根内绝对路径');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return AlertDialog(
      title: const Text('输入工作区路径'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '当前根：${widget.rootPath.isEmpty ? '未读取到' : widget.rootPath}',
            key: const Key('workspace-root'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ZmoType.monoOf(12, color: tokens.textTertiary),
          ),
          const SizedBox(height: 4),
          Text('示例：smoke_ws1', style: ZmoType.caption.copyWith(color: tokens.textTertiary)),
          const SizedBox(height: 8),
          TextField(
            key: const Key('workspace-path-input'),
            controller: _controller,
            autofocus: true,
            decoration: InputDecoration(hintText: '填目录名（如 smoke_ws1）或根内绝对路径', errorText: _error),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          key: const Key('workspace-path-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('workspace-path-confirm'),
          onPressed: _submit,
          style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
          child: const Text('切换'),
        ),
      ],
    );
  }
}

class _TreeRow {
  const _TreeRow(this.entry, this.depth);

  final WorkspaceEntry entry;
  final int depth;
}

/// 只读文件预览：文本分块加载；二进制/超大文件给明确占位，不做代码编辑器。
class WorkspaceFilePreviewPage extends StatefulWidget {
  const WorkspaceFilePreviewPage({super.key, required this.browser, required this.entry});

  final WorkspaceBrowser browser;
  final WorkspaceEntry entry;

  @override
  State<WorkspaceFilePreviewPage> createState() => _WorkspaceFilePreviewPageState();
}

class _WorkspaceFilePreviewPageState extends State<WorkspaceFilePreviewPage> {
  WorkspaceFilePreview? _preview;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int _shownBytes = 0;

  @override
  void initState() {
    super.initState();
    _load(0);
  }

  Future<void> _load(int offset) async {
    setState(() {
      if (offset == 0) {
        _loading = true;
        _error = null;
      } else {
        _loadingMore = true;
      }
    });
    try {
      final WorkspaceFilePreview next = await widget.browser.readFile(
        widget.entry.path,
        offset: offset,
        length: defaultReadBytes,
      );
      if (!mounted) return;
      setState(() {
        final WorkspaceFilePreview? previous = _preview;
        _preview = offset == 0 || previous == null
            ? next
            : WorkspaceFilePreview(
                path: next.path,
                content: previous.content + next.content,
                offset: previous.offset,
                bytesRead: previous.bytesRead + next.bytesRead,
                totalBytes: next.totalBytes,
                truncated: next.truncated,
                isBinary: previous.isBinary || next.isBinary,
              );
        _shownBytes = _preview?.bytesRead ?? 0;
        _loading = false;
        _loadingMore = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = '$error';
      });
    }
  }

  bool get _canLoadMore {
    final WorkspaceFilePreview? preview = _preview;
    if (preview == null || preview.isBinary || !preview.truncated) return false;
    return (preview.offset + preview.bytesRead) < maxPreviewBytes;
  }

  bool get _capped {
    final WorkspaceFilePreview? preview = _preview;
    if (preview == null || !preview.truncated) return false;
    return (preview.offset + preview.bytesRead) >= maxPreviewBytes;
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Scaffold(
      backgroundColor: tokens.bg,
      appBar: AppBar(
        toolbarHeight: 56,
        backgroundColor: tokens.bg,
        title: Text(
          widget.entry.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ZmoType.title.copyWith(color: tokens.text),
        ),
      ),
      body: SafeArea(top: false, child: _body(tokens)),
    );
  }

  Widget _body(ZmoTokens tokens) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final String? error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding),
          child: ZmoStateView(
            key: const Key('workspace-file-error'),
            title: '文件读取失败',
            message: error,
            icon: Icons.file_present_outlined,
            actions: <Widget>[
              TextButton(
                key: const Key('workspace-file-retry'),
                onPressed: () => _load(0),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    final WorkspaceFilePreview preview = _preview!;
    if (preview.isBinary) {
      return Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding),
          child: ZmoStateView(
            key: const Key('workspace-binary'),
            title: '无法预览二进制文件',
            message: '${formatBytes(preview.totalBytes)} · 只读预览仅支持文本文件',
            icon: Icons.data_object_outlined,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _meta(tokens, preview),
        if (_canLoadMore || _capped) _notice(tokens),
        Expanded(
          child: SingleChildScrollView(
            key: const Key('workspace-file-scroll'),
            padding: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 24),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: MediaQuery.sizeOf(context).width - tokens.pagePadding * 2,
                ),
                child: SelectableText(
                  preview.content.isEmpty ? '（空文件）' : preview.content,
                  key: const Key('workspace-file-content'),
                  style: ZmoType.monoOf(
                    12,
                    color: preview.content.isEmpty ? tokens.textTertiary : tokens.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _meta(ZmoTokens tokens, WorkspaceFilePreview preview) {
    final String readLabel = _shownBytes >= preview.totalBytes
        ? formatBytes(preview.totalBytes)
        : '${formatBytes(_shownBytes)} / ${formatBytes(preview.totalBytes)}';
    return Container(
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 6),
      child: Row(
        children: <Widget>[
          Icon(Icons.lock_outline, size: 13, color: tokens.textTertiary),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              '只读预览 · $readLabel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.caption.copyWith(color: tokens.textTertiary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _notice(ZmoTokens tokens) {
    return Container(
      margin: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: tokens.warningSoft,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.info_outline, size: 15, color: tokens.warning),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _capped ? '文件较大，仅显示前 ${formatBytes(maxPreviewBytes)}' : '文件较大，已显示部分内容',
              style: ZmoType.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
          if (_canLoadMore)
            TextButton(
              key: const Key('workspace-file-more'),
              onPressed: _loadingMore
                  ? null
                  : () {
                      final WorkspaceFilePreview preview = _preview!;
                      _load(preview.offset + preview.bytesRead);
                    },
              child: _loadingMore
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.6),
                    )
                  : const Text('加载更多'),
            ),
        ],
      ),
    );
  }
}
