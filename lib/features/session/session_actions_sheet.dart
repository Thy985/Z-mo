import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_glass.dart';
import 'session_summary.dart';

/// 重命名对话框：trim 后为空时提交键禁用；上限 40 字由输入框与仓库共同约束。
Future<String?> showSessionRenameDialog(BuildContext context, {required String initialTitle}) {
  return showDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) => _RenameDialog(initialTitle: initialTitle),
  );
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _controller = TextEditingController(text: widget.initialTitle);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool valid = _controller.text.trim().isNotEmpty;
    return AlertDialog(
      title: const Text('重命名会话'),
      content: TextField(
        key: const Key('session-rename-input'),
        controller: _controller,
        autofocus: true,
        maxLength: 40,
        decoration: const InputDecoration(hintText: '输入新的会话标题'),
        onChanged: (_) => setState(() {}),
      ),
      actions: <Widget>[
        TextButton(
          key: const Key('session-rename-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('session-rename-confirm'),
          onPressed: valid ? () => Navigator.of(context).pop(_controller.text.trim()) : null,
          style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 危险删除二次确认：取消不删，确认才删。
Future<bool> showDeleteSessionDialog(BuildContext context) async {
  final ZmoTokens tokens = ZmoTokens.of(context);
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text('删除会话', style: TextStyle(color: tokens.danger)),
      content: const Text('将删除该会话的全部消息与附件引用，不可恢复。'),
      actions: <Widget>[
        TextButton(
          key: const Key('session-delete-cancel'),
          onPressed: () => Navigator.of(dialogContext).pop(false),
          style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('session-delete-confirm'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: tokens.danger,
            foregroundColor: tokens.onAccent,
            minimumSize: const Size(44, 44),
          ),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// 会话操作底部 sheet：重命名 / 置顶 / 归档（已归档为恢复）/ 删除。
Future<void> showSessionActionsSheet(
  BuildContext context, {
  required SessionSummary session,
  required Future<void> Function(String id, String title) onRename,
  required Future<void> Function(String id, bool pinned) onSetPinned,
  required Future<void> Function(String id) onArchive,
  required Future<void> Function(String id) onUnarchive,
  required Future<void> Function(String id) onDelete,
}) async {
  final ZmoTokens tokens = ZmoTokens.of(context);
  final bool running = session.state == SessionRunState.running;
  final String? action = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.88),
        child: ZmoGlassBox(
          role: ZmoGlassRole.sheet,
          borderRadius: BorderRadius.vertical(top: Radius.circular(tokens.radiusLg)),
          tintColor: tokens.surface,
          solidColor: tokens.surface,
          borderColor: tokens.glassBorder,
          fallbackBorderColor: tokens.lineStrong,
          drawShadow: true,
          child: Material(
            type: MaterialType.transparency,
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: <Widget>[
                ListTile(
                  key: const Key('session-action-rename'),
                  minVerticalPadding: 12,
                  leading: Icon(Icons.edit_outlined, size: 20, color: tokens.text),
                  title: Text('重命名', style: ZmoType.body.copyWith(color: tokens.text)),
                  onTap: () => Navigator.of(sheetContext).pop('rename'),
                ),
                ListTile(
                  key: const Key('session-action-pin'),
                  minVerticalPadding: 12,
                  leading: Icon(
                    session.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                    size: 20,
                    color: tokens.text,
                  ),
                  title: Text(
                    session.pinned ? '取消置顶' : '置顶',
                    style: ZmoType.body.copyWith(color: tokens.text),
                  ),
                  onTap: () => Navigator.of(sheetContext).pop('pin'),
                ),
                if (session.archived)
                  ListTile(
                    key: const Key('session-action-unarchive'),
                    minVerticalPadding: 12,
                    leading: Icon(Icons.unarchive_outlined, size: 20, color: tokens.text),
                    title: Text('恢复', style: ZmoType.body.copyWith(color: tokens.text)),
                    onTap: () => Navigator.of(sheetContext).pop('unarchive'),
                  )
                else
                  ListTile(
                    key: const Key('session-action-archive'),
                    minVerticalPadding: 12,
                    enabled: !running,
                    leading: Icon(
                      Icons.archive_outlined,
                      size: 20,
                      color: running ? tokens.textTertiary : tokens.textSecondary,
                    ),
                    title: Text(
                      '归档',
                      style: ZmoType.body.copyWith(
                        color: running ? tokens.textTertiary : tokens.textSecondary,
                      ),
                    ),
                    subtitle: running
                        ? Text(
                            '回合进行中，暂不能归档',
                            style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                          )
                        : null,
                    onTap: running ? null : () => Navigator.of(sheetContext).pop('archive'),
                  ),
                Divider(height: 1, color: tokens.line),
                ListTile(
                  key: const Key('session-action-delete'),
                  minVerticalPadding: 12,
                  leading: Icon(Icons.delete_outline, size: 20, color: tokens.danger),
                  title: Text('删除', style: ZmoType.body.copyWith(color: tokens.danger)),
                  onTap: () => Navigator.of(sheetContext).pop('delete'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case 'rename':
      final String? title = await showSessionRenameDialog(context, initialTitle: session.title);
      if (title != null) await onRename(session.id, title);
    case 'pin':
      await onSetPinned(session.id, !session.pinned);
    case 'archive':
      await onArchive(session.id);
    case 'unarchive':
      await onUnarchive(session.id);
    case 'delete':
      if (await showDeleteSessionDialog(context)) {
        await onDelete(session.id);
      }
  }
}
