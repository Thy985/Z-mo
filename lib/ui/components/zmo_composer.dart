import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import 'zmo_glass.dart';

/// 首页主位：默认「新会话」，输入域保持不透明 surface，只有整块容器用玻璃。
///
/// 1.3 字号 + 窄屏（<400dp）时压缩内边距、隐藏眉标与「发送：」前缀，
/// 保证主位占屏 ≤25%、发送键不换到左侧。
class ZmoHeroComposer extends StatelessWidget {
  const ZmoHeroComposer({
    super.key,
    required this.controller,
    required this.canSend,
    required this.modelSummary,
    required this.workspaceName,
    this.onSend,
    this.onStartEngine,
    this.onOpenModel,
    this.focusNode,
    this.blockedReason,
  });

  final TextEditingController controller;
  final bool canSend;
  final String modelSummary;
  final String workspaceName;
  final VoidCallback? onSend;
  final VoidCallback? onStartEngine;
  final VoidCallback? onOpenModel;
  final FocusNode? focusNode;
  final String? blockedReason;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final double textScale = MediaQuery.textScalerOf(context).scale(1);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact = constraints.maxWidth < 400 && textScale >= 1.25;
        final double gap = compact ? 4 : tokens.heroGap;
        return ZmoGlassBox(
          role: ZmoGlassRole.composer,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          tintColor: tokens.surface,
          solidColor: tokens.surface,
          borderColor: tokens.line,
          fallbackBorderColor: tokens.line,
          padding: EdgeInsets.all(compact ? 9 : tokens.heroPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (!compact) ...<Widget>[
                Row(
                  children: <Widget>[
                    Container(width: 12, height: 2, color: tokens.accent),
                    const SizedBox(width: 7),
                    Text('新会话', style: ZmoType.micro.copyWith(color: tokens.textTertiary)),
                  ],
                ),
                SizedBox(height: gap),
              ],
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Expanded(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 56),
                      child: TextField(
                        key: const Key('home-composer-input'),
                        controller: controller,
                        focusNode: focusNode,
                        minLines: 2,
                        maxLines: 4,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        style: ZmoType.body.copyWith(
                          fontSize: 16.5,
                          height: 1.5,
                          fontWeight: FontWeight.w400,
                          color: tokens.text,
                        ),
                        cursorColor: tokens.accent,
                        decoration: InputDecoration(
                          hintText: blockedReason != null
                              ? '引擎未就绪，启动后可发送'
                              : compact
                              ? '描述要改的代码…'
                              : '描述要改的代码，或粘贴报错…',
                          hintStyle: ZmoType.body.copyWith(
                            fontSize: 16.5,
                            height: 1.5,
                            color: tokens.textTertiary,
                          ),
                          filled: false,
                          isDense: true,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _SendButton(enabled: canSend, onTap: onSend),
                ],
              ),
              SizedBox(height: gap),
              _ModelChip(summary: modelSummary, onTap: onOpenModel),
              SizedBox(height: gap),
              Divider(height: 1, thickness: 1, color: tokens.line),
              const SizedBox(height: 7),
              _HeroFoot(tokens: tokens, workspaceName: workspaceName, compact: compact),
              if (blockedReason != null) ...<Widget>[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Icon(Icons.warning_amber_outlined, size: 14, color: tokens.warning),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        blockedReason!,
                        style: ZmoType.caption.copyWith(color: tokens.warning, fontSize: 11),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (onStartEngine != null)
                      TextButton(
                        onPressed: onStartEngine,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 32),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: const Text('启动引擎'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _SendButton extends StatelessWidget {
  const _SendButton({required this.enabled, this.onTap});

  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Semantics(
      button: true,
      enabled: enabled,
      label: '开始新会话',
      child: Material(
        color: enabled ? tokens.accent : tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(tokens.radiusXs),
        child: InkWell(
          key: const Key('home-send'),
          borderRadius: BorderRadius.circular(tokens.radiusXs),
          onTap: enabled ? onTap : null,
          child: SizedBox(
            width: 46,
            height: 46,
            child: Icon(
              Icons.arrow_upward,
              size: 20,
              color: enabled ? tokens.onAccent : tokens.textTertiary,
            ),
          ),
        ),
      ),
    );
  }
}

class _ModelChip extends StatelessWidget {
  const _ModelChip({required this.summary, this.onTap});

  final String summary;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final Widget chip = Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(tokens.radiusXs),
        border: Border.all(color: tokens.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.tune, size: 14, color: tokens.textSecondary),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.expand_more, size: 15, color: tokens.textTertiary),
        ],
      ),
    );
    if (onTap == null) return chip;
    return Semantics(
      button: true,
      label: '模型与凭据：$summary',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(tokens.radiusXs),
          onTap: onTap,
          child: chip,
        ),
      ),
    );
  }
}

class _HeroFoot extends StatelessWidget {
  const _HeroFoot({required this.tokens, required this.workspaceName, required this.compact});

  final ZmoTokens tokens;
  final String workspaceName;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(Icons.folder_outlined, size: 15, color: tokens.textTertiary),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            workspaceName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ZmoType.caption.copyWith(color: tokens.textTertiary),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          compact ? '立即发送' : '发送：立即发送',
          maxLines: 1,
          style: ZmoType.caption.copyWith(color: tokens.textTertiary),
        ),
      ],
    );
  }
}
