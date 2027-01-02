import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_glass.dart';
import 'slash_commands.dart';

/// `/` 命令建议面板：showModalBottomSheet + ZmoGlassRole.sheet，maxHeight 0.5 屏。
Future<void> showSlashCommandSheet(
  BuildContext context, {
  required List<SlashCommandSpec> suggestions,
  required bool hasAttachments,
  required bool compactAvailable,
  String? compactUnavailableReason,
  required void Function(SlashCommandSpec spec) onSelect,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: ZmoTokens.of(context).scrim,
    builder: (BuildContext context) => _SlashCommandSheet(
      suggestions: suggestions,
      hasAttachments: hasAttachments,
      compactAvailable: compactAvailable,
      compactUnavailableReason: compactUnavailableReason,
      onSelect: onSelect,
    ),
  );
}

class _SlashCommandSheet extends StatelessWidget {
  const _SlashCommandSheet({
    required this.suggestions,
    required this.hasAttachments,
    required this.compactAvailable,
    required this.compactUnavailableReason,
    required this.onSelect,
  });

  final List<SlashCommandSpec> suggestions;
  final bool hasAttachments;
  final bool compactAvailable;
  final String? compactUnavailableReason;
  final void Function(SlashCommandSpec spec) onSelect;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.5),
          child: ZmoGlassBox(
            key: const Key('slash-panel'),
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
                        child: Text('命令', style: ZmoType.title.copyWith(color: tokens.text)),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        tooltip: '关闭',
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  if (hasAttachments)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: <Widget>[
                          Icon(Icons.info_outline, size: 15, color: tokens.warning),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '命令不支持附件，先移除附件或改用普通消息',
                              style: ZmoType.caption.copyWith(color: tokens.warning),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Divider(height: 1, color: tokens.line),
                  Flexible(
                    child: ListView(
                      key: const Key('slash-list'),
                      shrinkWrap: true,
                      children: <Widget>[
                        for (final SlashCommandSpec spec in suggestions)
                          _slashRow(context, tokens, spec),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _slashRow(BuildContext context, ZmoTokens tokens, SlashCommandSpec spec) {
    final bool compactDisabled = spec.action == SlashCommandAction.compact && !compactAvailable;
    final bool disabled = hasAttachments || compactDisabled;
    final String subtitle = compactDisabled
        ? (compactUnavailableReason ?? '当前无法压缩上下文')
        : spec.description;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('slash-command-${spec.name}'),
        onTap: disabled
            ? null
            : () {
                Navigator.of(context).pop();
                onSelect(spec);
              },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text.rich(
                        TextSpan(
                          children: <InlineSpan>[
                            TextSpan(
                              text: '/',
                              style: ZmoType.label.copyWith(color: tokens.accent),
                            ),
                            TextSpan(
                              text: spec.name,
                              style: ZmoType.label.copyWith(
                                color: disabled ? tokens.textTertiary : tokens.text,
                              ),
                            ),
                            if (spec.argsHint != null)
                              TextSpan(
                                text: ' ${spec.argsHint}',
                                style: ZmoType.monoOf(11, color: tokens.textTertiary),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right,
                  size: 14,
                  color: disabled ? tokens.textTertiary : tokens.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `/help` 本地面板：列出已实现命令 + zcode-cli 其余命令灰显「未实现」。
Future<void> showSlashHelpSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: ZmoTokens.of(context).scrim,
    builder: (BuildContext context) => const _SlashHelpSheet(),
  );
}

class _SlashHelpSheet extends StatelessWidget {
  const _SlashHelpSheet();

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
          child: ZmoGlassBox(
            key: const Key('slash-help-panel'),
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
                        child: Text('可用命令', style: ZmoType.title.copyWith(color: tokens.text)),
                      ),
                      IconButton(
                        key: const Key('slash-help-panel-close'),
                        onPressed: () => Navigator.of(context).pop(),
                        tooltip: '关闭',
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  Divider(height: 1, color: tokens.line),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: <Widget>[
                        for (final SlashCommandSpec spec in kSlashCommands)
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Text.rich(
                                          TextSpan(
                                            children: <InlineSpan>[
                                              TextSpan(
                                                text: '/',
                                                style: ZmoType.label.copyWith(color: tokens.accent),
                                              ),
                                              TextSpan(
                                                text: spec.name,
                                                style: ZmoType.label.copyWith(color: tokens.text),
                                              ),
                                              if (spec.argsHint != null)
                                                TextSpan(
                                                  text: ' ${spec.argsHint}',
                                                  style: ZmoType.monoOf(
                                                    11,
                                                    color: tokens.textTertiary,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          spec.description,
                                          style: ZmoType.caption.copyWith(
                                            color: tokens.textTertiary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        Divider(height: 1, color: tokens.line),
                        Padding(
                          padding: const EdgeInsets.only(top: 10, bottom: 4),
                          child: Text(
                            '以下命令暂未实现',
                            style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                          ),
                        ),
                        for (final String name in kSlashUnimplemented)
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 36),
                            child: Row(
                              children: <Widget>[
                                Text(
                                  '/$name',
                                  style: ZmoType.label.copyWith(
                                    color: tokens.textTertiary,
                                    fontSize: 12.5,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  '未实现',
                                  style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `/` 命令建议浮层（非模态）：挂在 composer 上方，不抢焦点、不收键盘。
///
/// 由 [SlashSuggestionController] 管理显隐；面板本身无 barrier、不请求焦点，
/// 输入框焦点与键盘保持，字符继续进入 controller 并实时过滤。
class SlashSuggestionController {
  final OverlayPortalController portal = OverlayPortalController();
  bool _visible = false;
  bool _dismissed = false;
  VoidCallback? onStateChanged;

  bool get isVisible => _visible;
  bool get dismissed => _dismissed;

  void show() {
    _dismissed = false;
    if (_visible) return;
    _visible = true;
    onStateChanged?.call();
    if (!portal.isShowing) portal.show();
  }

  void hide({bool dismissed = false}) {
    if (dismissed) _dismissed = true;
    if (!_visible) return;
    _visible = false;
    onStateChanged?.call();
    if (portal.isShowing) portal.hide();
  }
}

class ZmoSlashSuggestionPanel extends StatelessWidget {
  const ZmoSlashSuggestionPanel({
    super.key,
    required this.suggestions,
    required this.hasAttachments,
    required this.compactAvailable,
    required this.compactUnavailableReason,
    required this.onSelect,
    required this.onDismiss,
  });

  final List<SlashCommandSpec> suggestions;
  final bool hasAttachments;
  final bool compactAvailable;
  final String? compactUnavailableReason;
  final void Function(SlashCommandSpec spec) onSelect;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          bottom: MediaQuery.viewInsetsOf(context).bottom + 8,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.5),
          child: ZmoGlassBox(
            key: const Key('slash-panel'),
            role: ZmoGlassRole.sheet,
            borderRadius: BorderRadius.all(Radius.circular(tokens.radiusLg)),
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
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text('命令', style: ZmoType.title.copyWith(color: tokens.text)),
                      ),
                      IconButton(
                        key: const Key('slash-panel-close'),
                        onPressed: () {
                          onDismiss();
                        },
                        tooltip: '关闭',
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  if (hasAttachments)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: <Widget>[
                          Icon(Icons.info_outline, size: 15, color: tokens.warning),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '命令不支持附件，先移除附件或改用普通消息',
                              style: ZmoType.caption.copyWith(color: tokens.warning),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Divider(height: 1, color: tokens.line),
                  Flexible(
                    child: ListView(
                      key: const Key('slash-list'),
                      shrinkWrap: true,
                      children: <Widget>[
                        for (final SlashCommandSpec spec in suggestions)
                          _slashRow(context, tokens, spec),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _slashRow(BuildContext context, ZmoTokens tokens, SlashCommandSpec spec) {
    final bool compactDisabled = spec.action == SlashCommandAction.compact && !compactAvailable;
    final bool disabled = hasAttachments || compactDisabled;
    final String subtitle = compactDisabled
        ? (compactUnavailableReason ?? '当前无法压缩上下文')
        : spec.description;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('slash-command-${spec.name}'),
        onTap: disabled
            ? null
            : () {
                onSelect(spec);
              },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text.rich(
                        TextSpan(
                          children: <InlineSpan>[
                            TextSpan(
                              text: '/',
                              style: ZmoType.label.copyWith(color: tokens.accent),
                            ),
                            TextSpan(
                              text: spec.name,
                              style: ZmoType.label.copyWith(
                                color: disabled ? tokens.textTertiary : tokens.text,
                              ),
                            ),
                            if (spec.argsHint != null)
                              TextSpan(
                                text: ' ${spec.argsHint}',
                                style: ZmoType.monoOf(11, color: tokens.textTertiary),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right,
                  size: 14,
                  color: disabled ? tokens.textTertiary : tokens.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
