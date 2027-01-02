import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_glass.dart';

/// 引擎 CollaborationMode → 用户文案（不暴露内部词）。
class PermissionModeOption {
  const PermissionModeOption({
    required this.code,
    required this.label,
    required this.description,
    required this.icon,
  });

  final String code;
  final String label;
  final String description;
  final IconData icon;
}

const List<PermissionModeOption> permissionModeOptions = <PermissionModeOption>[
  PermissionModeOption(
    code: 'guarded',
    label: '逐步确认',
    description: '每次改文件或执行命令前先问你',
    icon: Icons.verified_user_outlined,
  ),
  PermissionModeOption(
    code: 'build',
    label: '自动编辑',
    description: '改文件自动进行，执行命令前仍会确认',
    icon: Icons.edit_outlined,
  ),
  PermissionModeOption(
    code: 'plan',
    label: '只读计划',
    description: '只分析和给方案，不改文件',
    icon: Icons.checklist_outlined,
  ),
  PermissionModeOption(
    code: 'yolo',
    label: '完全权限',
    description: '不再逐条确认，自动执行所有操作',
    icon: Icons.flash_on_outlined,
  ),
];

PermissionModeOption permissionModeOption(String mode) {
  for (final PermissionModeOption option in permissionModeOptions) {
    if (option.code == mode) return option;
  }
  return permissionModeOptions.first;
}

String permissionModeLabel(String mode) => permissionModeOption(mode).label;

/// 权限模式底部面板：四行选项 + 完成；选中即时生效（由 [onSelect] 决定是否接受）。
Future<void> showPermissionModeSheet(
  BuildContext context, {
  required String current,
  required Future<bool> Function(String mode) onSelect,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: ZmoTokens.of(context).scrim,
    builder: (BuildContext context) => _PermissionModeSheet(current: current, onSelect: onSelect),
  );
}

class _PermissionModeSheet extends StatefulWidget {
  const _PermissionModeSheet({required this.current, required this.onSelect});

  final String current;
  final Future<bool> Function(String mode) onSelect;

  @override
  State<_PermissionModeSheet> createState() => _PermissionModeSheetState();
}

class _PermissionModeSheetState extends State<_PermissionModeSheet> {
  late String _selected = widget.current;
  bool _busy = false;

  Future<void> _tap(String mode) async {
    if (_busy || mode == _selected) return;
    setState(() => _busy = true);
    try {
      final bool applied = await widget.onSelect(mode);
      if (!mounted) return;
      if (applied) setState(() => _selected = mode);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: ZmoGlassBox(
          key: const Key('permission-sheet'),
          role: ZmoGlassRole.sheet,
          borderRadius: BorderRadius.vertical(top: Radius.circular(tokens.radiusLg)),
          tintColor: tokens.surface,
          solidColor: tokens.surface,
          borderColor: tokens.glassBorder,
          fallbackBorderColor: tokens.lineStrong,
          drawShadow: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 28,
                    height: 2,
                    margin: const EdgeInsets.only(bottom: 10),
                    color: tokens.lineStrong,
                  ),
                ),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text('权限模式', style: ZmoType.title.copyWith(color: tokens.text)),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      tooltip: '关闭',
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Divider(height: 1, color: tokens.line),
                for (final PermissionModeOption option in permissionModeOptions)
                  Material(
                    color: _selected == option.code ? tokens.accentSoft : Colors.transparent,
                    child: InkWell(
                      key: Key('permission-option-${option.code}'),
                      onTap: _busy ? null : () => _tap(option.code),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 56),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          child: Row(
                            children: <Widget>[
                              Icon(option.icon, size: 20, color: tokens.textSecondary),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      option.label,
                                      style: ZmoType.label.copyWith(color: tokens.text),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      option.description,
                                      style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              if (_selected == option.code)
                                Icon(Icons.check, size: 18, color: tokens.accent),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                Divider(height: 1, color: tokens.line),
                const SizedBox(height: 8),
                FilledButton(
                  key: const Key('permission-sheet-done'),
                  onPressed: () => Navigator.of(context).pop(),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                  child: const Text('完成'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
