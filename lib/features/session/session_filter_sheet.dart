import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_glass.dart';
import 'session_filter.dart';

/// 抽屉与首页共用的筛选面板（即时生效；完成/遮罩/返回/拖拽关闭均不撤销选择）。
Future<void> showSessionFilterSheet(
  BuildContext context, {
  required SessionFilter initial,
  required List<(String, String)> workspaceChoices,
  required ValueChanged<SessionFilter> onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: ZmoTokens.of(context).scrim,
    builder: (BuildContext context) => SessionFilterSheet(
      initial: initial,
      workspaceChoices: workspaceChoices,
      onChanged: onChanged,
    ),
  );
}

class SessionFilterSheet extends StatefulWidget {
  const SessionFilterSheet({
    super.key,
    required this.initial,
    required this.workspaceChoices,
    required this.onChanged,
  });

  final SessionFilter initial;
  final List<(String, String)> workspaceChoices;
  final ValueChanged<SessionFilter> onChanged;

  @override
  State<SessionFilterSheet> createState() => _SessionFilterSheetState();
}

class _SessionFilterSheetState extends State<SessionFilterSheet> {
  late SessionFilter _filter = widget.initial;

  void _update(SessionFilter next) {
    setState(() => _filter = next);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final List<(String?, String)> workspaceOptions = <(String?, String)>[
      (null, '全部工作区'),
      ...widget.workspaceChoices,
    ];
    final bool showWorkspaceSection = widget.workspaceChoices.length >= 2;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: Semantics(
          container: true,
          child: ZmoGlassBox(
            key: const Key('filter-sheet'),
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
                        child: Text('筛选会话', style: ZmoType.title.copyWith(color: tokens.text)),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        tooltip: '关闭',
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  Divider(height: 1, color: tokens.line),
                  const SizedBox(height: 8),
                  Text('分组方式', style: ZmoType.micro.copyWith(color: tokens.textTertiary)),
                  const SizedBox(height: 4),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _segment(
                          tokens,
                          'filter-group-time',
                          '按时间',
                          selected: _filter.grouping == 'time',
                          onTap: () => _update(_filter.copyWith(grouping: 'time')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _segment(
                          tokens,
                          'filter-group-workspace',
                          '按工作区',
                          selected: _filter.grouping == 'workspace',
                          onTap: () => _update(_filter.copyWith(grouping: 'workspace')),
                        ),
                      ),
                    ],
                  ),
                  Divider(height: 1, color: tokens.line),
                  const SizedBox(height: 8),
                  Text('状态', style: ZmoType.micro.copyWith(color: tokens.textTertiary)),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: <Widget>[
                      for (final (String id, String label) in const <(String, String)>[
                        ('all', '全部'),
                        ('running', '进行中'),
                        ('failed', '失败'),
                        ('draft', '草稿'),
                      ])
                        _chip(
                          tokens,
                          'filter-status-$id',
                          label,
                          selected: _filter.status == id,
                          onTap: () => _update(_filter.copyWith(status: id)),
                        ),
                    ],
                  ),
                  if (showWorkspaceSection) ...<Widget>[
                    Divider(height: 1, color: tokens.line),
                    const SizedBox(height: 8),
                    Text('工作区', style: ZmoType.micro.copyWith(color: tokens.textTertiary)),
                    const SizedBox(height: 4),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: workspaceOptions.length,
                        separatorBuilder: (_, _) => Divider(height: 1, color: tokens.line),
                        itemBuilder: (BuildContext context, int index) {
                          final (String? value, String label) = workspaceOptions[index];
                          final String key = value == null
                              ? 'filter-workspace-all'
                              : value == '__unrecorded__'
                              ? 'filter-workspace-unrecorded'
                              : value == '__removed__'
                              ? 'filter-workspace-removed'
                              : 'filter-workspace-$value';
                          final bool selected = _filter.workspace == value;
                          return Material(
                            color: selected ? tokens.accentSoft : Colors.transparent,
                            child: InkWell(
                              key: Key(key),
                              onTap: () => _update(
                                value == null
                                    ? _filter.copyWith(clearWorkspace: true)
                                    : _filter.copyWith(workspace: value),
                              ),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 44),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  child: Row(
                                    children: <Widget>[
                                      Expanded(
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ZmoType.label.copyWith(
                                            color: selected ? tokens.text : tokens.textSecondary,
                                            fontWeight: selected
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                          ),
                                        ),
                                      ),
                                      if (selected)
                                        Icon(Icons.check, size: 18, color: tokens.accent),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                  Divider(height: 1, color: tokens.line),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      TextButton(
                        key: const Key('filter-sheet-reset'),
                        onPressed: () => _update(const SessionFilter()),
                        style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                        child: const Text('重置'),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton(
                          key: const Key('filter-sheet-done'),
                          onPressed: () => Navigator.of(context).pop(),
                          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                          child: const Text('完成'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _segment(
    ZmoTokens tokens,
    String key,
    String label, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        key: Key(key),
        borderRadius: BorderRadius.circular(tokens.radiusXs),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10),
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
    );
  }

  Widget _chip(
    ZmoTokens tokens,
    String key,
    String label, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: Key(key),
      borderRadius: BorderRadius.circular(tokens.radiusXs),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10),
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
    );
  }
}
