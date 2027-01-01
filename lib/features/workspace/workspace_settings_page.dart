import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/platform_engine_bridge.dart';

/// 工作区设置页：设置页「工作区」行唯一可写入口。
///
/// - 列出默认工作区（固定第一项）+ 沙箱内自建/已有目录；
/// - 切换需二次确认；活跃回合由 [canSwitchWorkspace] 守卫禁用；
/// - 新建名称限制 `[A-Za-z0-9._-]{1,40}`，拒绝 `.`/`..`/`default`；
/// - 高级入口可输入工作区根内绝对路径或目录名；
/// - 默认工作区可一键恢复；自建工作区可确认后「只移除列表」不删文件；
/// - 冷启动回退原因与切换失败均用语义错误条展示，保持原工作区不变。
class WorkspaceSettingsPage extends StatefulWidget {
  const WorkspaceSettingsPage({
    super.key,
    required this.client,
    this.onWorkspaceChanged,
    this.canSwitchWorkspace,
  });

  final EngineWorkspaceClient client;

  /// 切换/恢复/移除成功后回调（外层刷新四处显示并断开旧连接）。
  final Future<void> Function()? onWorkspaceChanged;

  /// 活跃回合守卫：返回 false 时禁用切换并提示先停止。
  final bool Function()? canSwitchWorkspace;

  @override
  State<WorkspaceSettingsPage> createState() => _WorkspaceSettingsPageState();
}

class _WorkspaceSettingsPageState extends State<WorkspaceSettingsPage> {
  bool _loading = true;
  bool _busy = false;
  List<WorkspaceOption> _items = const <WorkspaceOption>[];
  WorkspaceInfo? _current;
  String? _fallbackReason;
  String? _error;
  String? _retryPath;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final WorkspaceInfo? info = await widget.client.fetchInfo();
      final WorkspaceListResult listed = await widget.client.listWorkspaces();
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
        _loading = false;
      });
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取工作区失败：${error.message}';
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取工作区失败：$error';
      });
    }
  }

  String _displayName(WorkspaceOption option) => option.isDefault ? '默认工作区' : option.name;

  bool get _switchBlocked => widget.canSwitchWorkspace?.call() == false;

  bool _guardSwitch() => !_switchBlocked;

  Future<void> _confirmSwitch(WorkspaceOption option) async {
    if (_busy || _switchBlocked || option.name == _current?.name) return;
    if (!_guardSwitch() || !mounted) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('更改工作区？'),
        content: Text(
          '将切换到「${_displayName(option)}」。已有会话的历史记录会保留，但不会迁移工作区文件；之后的新回合将在新工作区中进行。',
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
    if (confirmed != true || !mounted) return;
    await _applySetPath(option.name);
  }

  Future<void> _applySetPath(String value) async {
    if (_busy || _switchBlocked) return;
    setState(() {
      _busy = true;
      _error = null;
      _retryPath = value;
    });
    try {
      await widget.client.setPath(value);
      await widget.onWorkspaceChanged?.call();
      if (!mounted) return;
      await _reload();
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
        _error = '无法使用该工作区：${error.message}';
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '工作区切换失败，已保留原工作区：$error';
      });
    }
  }

  Future<void> _confirmReset() async {
    if (_busy || _switchBlocked || _current?.isDefault != false) return;
    if (!_guardSwitch() || !mounted) return;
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
      _error = null;
      _retryPath = null;
    });
    try {
      await widget.client.resetWorkspace();
      await widget.onWorkspaceChanged?.call();
      if (!mounted) return;
      await _reload();
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已恢复默认工作区。')));
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '无法使用该工作区：${error.message}';
      });
    }
  }

  Future<void> _confirmRemove(WorkspaceOption option) async {
    if (_busy || _switchBlocked || option.isDefault) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('从列表移除工作区？'),
        content: Text(
          '仅从列表移除「${option.name}」，不会删除目录内的文件。',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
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
      _error = null;
      _retryPath = null;
    });
    try {
      await widget.client.removeWorkspace(option.name);
      await widget.onWorkspaceChanged?.call();
      if (!mounted) return;
      await _reload();
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已从列表移除「${option.name}」。')));
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '移除工作区失败：${error.message}';
      });
    }
  }

  Future<void> _openCreateDialog() async {
    if (_busy) return;
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => _CreateWorkspaceDialog(),
    );
    if (name == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _retryPath = null;
    });
    try {
      await widget.client.createWorkspace(name);
      if (!mounted) return;
      await _reload();
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已创建「$name」，点击列表项切换后生效。')));
    } on WorkspaceChangeException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '新建工作区失败：${error.message}';
      });
    }
  }

  Future<void> _openPathDialog() async {
    if (_busy || _switchBlocked) return;
    final String? path = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => const _PathInputDialog(),
    );
    if (path == null || !mounted) return;
    if (!_guardSwitch()) return;
    await _applySetPath(path);
  }

  Future<void> _retryLast() async {
    final String? path = _retryPath;
    if (path != null) {
      await _applySetPath(path);
    } else {
      await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final bool blocked = _switchBlocked;
    return Scaffold(
      backgroundColor: tokens.bg,
      appBar: AppBar(
        toolbarHeight: 56,
        backgroundColor: tokens.bg,
        title: Text('工作区', style: ZmoType.title.copyWith(color: tokens.text)),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: EdgeInsets.fromLTRB(tokens.pagePadding, 8, tokens.pagePadding, 24),
          children: <Widget>[
            if (_error != null) ...<Widget>[
              _ErrorBar(
                message: _error!,
                onRetry: _busy ? null : _retryLast,
                onReselect: _busy
                    ? null
                    : () => setState(() {
                        _error = null;
                        _retryPath = null;
                      }),
              ),
              const SizedBox(height: 8),
            ],
            if (_fallbackReason != null) ...<Widget>[
              _FallbackNotice(message: _fallbackReason!),
              const SizedBox(height: 8),
            ],
            if (blocked) ...<Widget>[const _TurnActiveNotice(), const SizedBox(height: 8)],
            _currentCard(tokens),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  key: const Key('workspace-create'),
                  onPressed: _busy ? null : _openCreateDialog,
                  icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                  label: const Text('新建工作区'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                ),
                OutlinedButton.icon(
                  key: const Key('workspace-input-path'),
                  onPressed: _busy || blocked ? null : _openPathDialog,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('输入路径'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                ),
                if (_current?.isDefault == false)
                  OutlinedButton.icon(
                    key: const Key('workspace-reset-default'),
                    onPressed: _busy || blocked ? null : _confirmReset,
                    icon: const Icon(Icons.restore, size: 18),
                    label: const Text('恢复默认'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else
              for (final WorkspaceOption option in _items) ...<Widget>[
                _workspaceRow(tokens, option, blocked),
                const SizedBox(height: 8),
              ],
          ],
        ),
      ),
    );
  }

  Widget _currentCard(ZmoTokens tokens) {
    final WorkspaceInfo? current = _current;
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
          Text(
            '当前工作区：${current == null ? '未知' : (current.isDefault ? '默认工作区' : current.name)}',
            style: ZmoType.body.copyWith(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: tokens.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            current?.path ?? '未读取到工作区路径',
            key: const Key('workspace-current-path'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ZmoType.monoOf(12, color: tokens.textTertiary),
          ),
        ],
      ),
    );
  }

  Widget _workspaceRow(ZmoTokens tokens, WorkspaceOption option, bool blocked) {
    final bool isCurrent = option.name == _current?.name;
    return Material(
      color: tokens.surface,
      borderRadius: BorderRadius.circular(tokens.radiusSm),
      child: InkWell(
        key: Key('workspace-item-${option.name}'),
        onTap: _busy || blocked || isCurrent ? null : () => _confirmSwitch(option),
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
                        option.path,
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
                  TextButton(
                    key: Key('workspace-switch-${option.name}'),
                    onPressed: _busy || blocked ? null : () => _confirmSwitch(option),
                    style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                    child: const Text('切换'),
                  ),
                if (!option.isDefault)
                  IconButton(
                    key: Key('workspace-remove-${option.name}'),
                    onPressed: _busy || blocked ? null : () => _confirmRemove(option),
                    tooltip: '从列表移除',
                    style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
                    icon: Icon(Icons.delete_outline, size: 18, color: tokens.danger),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TurnActiveNotice extends StatelessWidget {
  const _TurnActiveNotice();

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
          color: tokens.dangerSoft,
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
            TextButton(
              key: const Key('workspace-error-retry'),
              onPressed: onRetry,
              style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
              child: const Text('重试'),
            ),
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
  const _PathInputDialog();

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
      setState(() => _error = '请输入工作区根内的绝对路径或目录名');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('输入工作区路径'),
      content: TextField(
        key: const Key('workspace-path-input'),
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(hintText: '工作区根内绝对路径或目录名', errorText: _error),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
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
