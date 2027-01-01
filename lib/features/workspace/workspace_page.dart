import 'package:material_ui/material_ui.dart';

import '../../core/format/byte_format.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_state_view.dart';
import 'workspace_client.dart';
import 'workspace_models.dart';

/// 对话页打开的工作区面板：目录懒加载展开，文件只读预览。
class WorkspacePage extends StatefulWidget {
  const WorkspacePage({super.key, required this.browser, this.onOpenWorkspaceSettings});

  final WorkspaceBrowser browser;

  /// 跳转工作区设置页（可选；返回后重载当前目录）。
  final Future<void> Function()? onOpenWorkspaceSettings;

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
  final Set<String> _busy = <String>{};

  @override
  void initState() {
    super.initState();
    _loadRoot();
  }

  Future<void> _loadRoot() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final String path = await widget.browser.workspacePath();
      final List<WorkspaceEntry> entries = await widget.browser.listDirectory(path);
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
    final WorkspaceBrowser browser = widget.browser;
    if (browser is WorkspaceCacheResettable) {
      await (browser as WorkspaceCacheResettable).reset();
    }
    if (!mounted) return;
    await _loadRoot();
  }

  Future<void> _toggle(WorkspaceEntry entry) async {
    if (!entry.isDirectory) return;
    if (_expanded.contains(entry.path)) {
      setState(() => _expanded.remove(entry.path));
      return;
    }
    setState(() => _expanded.add(entry.path));
    if (_children.containsKey(entry.path) || _busy.contains(entry.path)) return;
    setState(() => _busy.add(entry.path));
    try {
      final List<WorkspaceEntry> entries = await widget.browser.listDirectory(entry.path);
      if (!mounted) return;
      setState(() {
        _children[entry.path] = entries;
        _childErrors.remove(entry.path);
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _childErrors[entry.path] = '$error');
    } finally {
      if (mounted) setState(() => _busy.remove(entry.path));
    }
  }

  Future<void> _openFile(WorkspaceEntry entry) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            WorkspaceFilePreviewPage(browser: widget.browser, entry: entry),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Scaffold(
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
        child: Column(
          children: <Widget>[
            _pathHeader(tokens),
            Expanded(child: _body(tokens)),
          ],
        ),
      ),
    );
  }

  Widget _pathHeader(ZmoTokens tokens) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 8),
      child: Text(
        _rootPath.isEmpty ? '读取默认工作区…' : _rootPath,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ZmoType.monoOf(11, color: tokens.textTertiary),
      ),
    );
  }

  Widget _body(ZmoTokens tokens) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final String? error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding),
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
      );
    }
    if (_root.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.pagePadding),
          child: ZmoStateView(
            key: const Key('workspace-empty'),
            title: '工作区还没有文件',
            message: 'Agent 写入或修改文件后会出现在这里。',
            icon: Icons.folder_open_outlined,
          ),
        ),
      );
    }
    final List<_TreeRow> rows = _flatten();
    return ListView.builder(
      key: const Key('workspace-tree'),
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 24),
      itemCount: rows.length,
      itemBuilder: (BuildContext context, int index) => _row(tokens, rows[index]),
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
    final bool busy = _busy.contains(entry.path);
    final String? childError = _childErrors[entry.path];
    return Material(
      key: Key('workspace-node-${entry.path}'),
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        onTap: entry.isDirectory ? () => _toggle(entry) : () => _openFile(entry),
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
