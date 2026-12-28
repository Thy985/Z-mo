import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/zmo_style.dart';
import '../../../core/theme/zmo_tokens.dart';
import '../../../core/theme/zmo_type.dart';
import '../../../ui/components/zmo_card.dart';
import '../../../ui/components/zmo_list_row.dart';
import 'appearance_controller.dart';
import 'appearance_scope.dart';
import 'appearance_settings.dart';

/// 设置 › 外观：风格卡 → 明暗 → 玻璃 → 字号 → 减少动态 → 当前状态脚注。
///
/// 所有修改立即生效并写快照；风格卡是 radiogroup，支持方向键 / Home / End /
/// Enter / Space 与焦点环。
class AppearancePage extends StatefulWidget {
  const AppearancePage({super.key, this.controller});

  /// 测试注入点；缺省从 [ZmoAppearanceScope] 取。
  final AppearanceController? controller;

  @override
  State<AppearancePage> createState() => _AppearancePageState();
}

class _AppearancePageState extends State<AppearancePage> {
  AppearanceController? _controller;
  late final List<FocusNode> _styleNodes = List<FocusNode>.generate(
    ZmoStyle.values.length,
    (int index) => FocusNode(debugLabel: 'style-${ZmoStyle.values[index].name}'),
  );

  AppearanceController get _appearance => _controller!;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller ??= ZmoAppearanceScope.of(context);
  }

  @override
  void dispose() {
    for (final FocusNode node in _styleNodes) {
      node.dispose();
    }
    super.dispose();
  }

  void _selectStyle(int index) {
    final ZmoStyle style = ZmoStyle.values[index];
    _appearance.chooseStyle(style);
    _styleNodes[index].requestFocus();
  }

  void _moveStyle(int index, int delta) {
    final int next = (index + delta) % ZmoStyle.values.length;
    _selectStyle(next < 0 ? next + ZmoStyle.values.length : next);
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? _) {
        final ZmoTokens tokens = ZmoTokens.of(context);
        return Scaffold(
          appBar: AppBar(
            leading: IconButton(
              key: const Key('appearance-back'),
              onPressed: () => Navigator.of(context).pop(),
              tooltip: '返回',
              icon: const Icon(Icons.arrow_back),
            ),
            title: const Text('外观'),
            flexibleSpace: Stack(
              children: <Widget>[
                Positioned(
                  left: 0,
                  bottom: 0,
                  width: 56,
                  height: 2,
                  child: ColoredBox(color: tokens.accent),
                ),
              ],
            ),
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1),
              child: SizedBox(height: 1, child: ColoredBox(color: tokens.line)),
            ),
          ),
          body: ListView(
            padding: EdgeInsets.fromLTRB(
              tokens.pagePadding,
              tokens.pagePadding,
              tokens.pagePadding,
              36,
            ),
            children: <Widget>[
              const ZmoSectionLabel('风格'),
              ZmoCard(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (int i = 0; i < ZmoStyle.values.length; i++) ...<Widget>[
                            if (i > 0) const SizedBox(width: 8),
                            Expanded(
                              child: _StyleCard(
                                key: Key('style-card-${ZmoStyle.values[i].name}'),
                                style: ZmoStyle.values[i],
                                selected: controller.style == ZmoStyle.values[i],
                                focusNode: _styleNodes[i],
                                onSelect: () => _selectStyle(i),
                                onMove: (int delta) => _moveStyle(i, delta),
                                onSelectIndex: _selectStyle,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Text(
                        '切换风格会同步默认玻璃档；手动改过玻璃后保持你的选择。',
                        style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const ZmoSectionLabel('明暗'),
              ZmoListGroup(
                children: <Widget>[
                  _OptionRow(
                    key: const Key('theme-option-system'),
                    icon: Icons.desktop_windows_outlined,
                    title: '跟随系统',
                    note: '浅色 / 深色随系统切换',
                    selected: controller.themeMode == ThemeMode.system,
                    onTap: () => controller.chooseThemeMode(ThemeMode.system),
                  ),
                  _OptionRow(
                    key: const Key('theme-option-light'),
                    icon: Icons.light_mode_outlined,
                    title: '浅色',
                    note: '暖中性纸底，适合白天',
                    selected: controller.themeMode == ThemeMode.light,
                    onTap: () => controller.chooseThemeMode(ThemeMode.light),
                  ),
                  _OptionRow(
                    key: const Key('theme-option-dark'),
                    icon: Icons.dark_mode_outlined,
                    title: '深色',
                    note: '暖黑底，夜间与 OLED',
                    selected: controller.themeMode == ThemeMode.dark,
                    onTap: () => controller.chooseThemeMode(ThemeMode.dark),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              const ZmoSectionLabel('玻璃'),
              ZmoListGroup(
                children: <Widget>[
                  for (final ZmoGlassMode mode in ZmoGlassMode.values)
                    _OptionRow(
                      key: Key('glass-option-${mode.name}'),
                      icon: mode == ZmoGlassMode.off
                          ? Icons.desktop_windows_outlined
                          : Icons.shield_outlined,
                      title: mode.label,
                      note: mode.note,
                      selected: controller.glass == mode,
                      onTap: () => controller.chooseGlass(mode),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              const ZmoSectionLabel('字号'),
              ZmoCard(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        for (double scale in AppearanceSettings.fontScales) ...<Widget>[
                          if (scale != AppearanceSettings.fontScales.first)
                            const SizedBox(width: 6),
                          Expanded(
                            child: _FontOption(
                              key: Key('font-option-$scale'),
                              scale: scale,
                              selected: controller.fontScale == scale,
                              onTap: () => controller.chooseFontScale(scale),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '预览：Agent 会先读工作区，再给改动。',
                        style: ZmoType.body.copyWith(color: tokens.textSecondary),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              ZmoListGroup(
                children: <Widget>[
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 14 * tokens.density, vertical: 8),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.monitor_outlined, size: 19, color: tokens.textSecondary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '减少动态',
                                style: ZmoType.body.copyWith(fontSize: 14.5, color: tokens.text),
                              ),
                              Text(
                                '所有过渡时长为 0，布局不跳变',
                                style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: const Key('reduce-motion'),
                          value: controller.reduceMotion,
                          onChanged: controller.setReduceMotion,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Text(
                '当前：${controller.style.label} · ${_themeLabel(controller.themeMode)} · '
                '玻璃 ${controller.glass.label} · 字号 ${controller.fontScale}×。切换立即生效并保存。',
                style: ZmoType.caption.copyWith(color: tokens.textTertiary),
              ),
            ],
          ),
        );
      },
    );
  }
}

String _themeLabel(ThemeMode mode) => switch (mode) {
  ThemeMode.system => '跟随系统',
  ThemeMode.light => '浅色',
  ThemeMode.dark => '深色',
};

class _MoveStyleIntent extends Intent {
  const _MoveStyleIntent(this.delta);

  final int delta;
}

class _SelectStyleIntent extends Intent {
  const _SelectStyleIntent(this.index);

  final int index;
}

class _StyleCard extends StatefulWidget {
  const _StyleCard({
    super.key,
    required this.style,
    required this.selected,
    required this.focusNode,
    required this.onSelect,
    required this.onMove,
    required this.onSelectIndex,
  });

  final ZmoStyle style;
  final bool selected;
  final FocusNode focusNode;
  final VoidCallback onSelect;
  final ValueChanged<int> onMove;
  final ValueChanged<int> onSelectIndex;

  @override
  State<_StyleCard> createState() => _StyleCardState();
}

class _StyleCardState extends State<_StyleCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final bool active = widget.selected || _focused;
    return FocusableActionDetector(
      focusNode: widget.focusNode,
      onShowFocusHighlight: (bool value) => setState(() => _focused = value),
      shortcuts: <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.arrowRight): const _MoveStyleIntent(1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): const _MoveStyleIntent(1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): const _MoveStyleIntent(-1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): const _MoveStyleIntent(-1),
        const SingleActivator(LogicalKeyboardKey.home): const _SelectStyleIntent(0),
        const SingleActivator(LogicalKeyboardKey.end): const _SelectStyleIntent(2),
        const SingleActivator(LogicalKeyboardKey.enter): const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.space): const ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        _MoveStyleIntent: CallbackAction<_MoveStyleIntent>(
          onInvoke: (_MoveStyleIntent intent) {
            widget.onMove(intent.delta);
            return null;
          },
        ),
        _SelectStyleIntent: CallbackAction<_SelectStyleIntent>(
          onInvoke: (_SelectStyleIntent intent) {
            widget.onSelectIndex(intent.index);
            return null;
          },
        ),
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onSelect();
            return null;
          },
        ),
      },
      child: Semantics(
        label: '${widget.style.label}，${widget.style.tagline}，${widget.style.note}',
        button: true,
        checked: widget.selected,
        inMutuallyExclusiveGroup: true,
        onTap: widget.onSelect,
        excludeSemantics: true,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onSelect,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            splashColor: tokens.surfaceSubtle,
            child: AnimatedContainer(
              duration: ZmoMotion.resolve(context, ZmoMotion.state),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: widget.selected
                    ? tokens.accentSoft.withValues(alpha: 0.45)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                border: Border.all(
                  color: active ? tokens.accent : tokens.line,
                  width: _focused ? 2 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _StylePreview(style: widget.style, selected: widget.selected),
                  const SizedBox(height: 6),
                  Text(
                    widget.style.label,
                    style: ZmoType.label.copyWith(fontWeight: FontWeight.w600, color: tokens.text),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.style.tagline,
                    style: ZmoType.caption.copyWith(color: tokens.textSecondary, fontSize: 11),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    widget.style.note,
                    style: ZmoType.caption.copyWith(color: tokens.textTertiary, fontSize: 11),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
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

class _StylePreview extends StatelessWidget {
  const _StylePreview({required this.style, required this.selected});

  final ZmoStyle style;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.resolve(style, Theme.of(context).brightness);
    return Container(
      height: 56,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: tokens.bg,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        border: Border.all(color: tokens.line),
      ),
      child: Stack(
        children: <Widget>[
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              FractionallySizedBox(
                widthFactor: 0.58,
                child: Container(
                  height: 7,
                  decoration: BoxDecoration(
                    color: tokens.text.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(tokens.radiusXs),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: tokens.surface,
                    borderRadius: BorderRadius.circular(tokens.radiusXs),
                    border: Border.all(color: tokens.line),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              FractionallySizedBox(
                widthFactor: 0.34,
                child: Container(
                  height: 9,
                  decoration: BoxDecoration(
                    color: tokens.accent,
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                  ),
                ),
              ),
            ],
          ),
          if (selected)
            Positioned(
              right: 0,
              top: 0,
              child: Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(color: tokens.accent, shape: BoxShape.circle),
                child: Icon(Icons.check, size: 11, color: tokens.onAccent),
              ),
            ),
        ],
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    super.key,
    required this.icon,
    required this.title,
    required this.note,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String note;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Semantics(
      label: '$title，$note',
      button: true,
      checked: selected,
      inMutuallyExclusiveGroup: true,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: selected ? tokens.accentSoft : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          splashColor: tokens.surfaceSubtle,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 14 * tokens.density, vertical: 10),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(tokens.radiusXs),
                      border: Border.all(color: tokens.line),
                    ),
                    child: Icon(icon, size: 17, color: tokens.textSecondary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          title,
                          style: ZmoType.body.copyWith(fontSize: 14.5, color: tokens.text),
                        ),
                        Text(
                          note,
                          style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _RadioDot(selected: selected),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RadioDot extends StatelessWidget {
  const _RadioDot({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? tokens.accent : Colors.transparent,
        border: Border.all(color: selected ? tokens.accent : tokens.lineStrong),
      ),
      child: selected ? Icon(Icons.check, size: 12, color: tokens.onAccent) : null,
    );
  }
}

class _FontOption extends StatelessWidget {
  const _FontOption({super.key, required this.scale, required this.selected, required this.onTap});

  final double scale;
  final bool selected;
  final VoidCallback onTap;

  static String _name(double scale) => switch (scale) {
    1 => '标准',
    1.15 => '大',
    _ => '特大',
  };

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Semantics(
      label: '字号 ${_name(scale)} $scale×',
      button: true,
      checked: selected,
      inMutuallyExclusiveGroup: true,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: selected ? tokens.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              border: Border.all(color: selected ? tokens.accent : tokens.line),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  _name(scale),
                  style: ZmoType.label.copyWith(
                    color: selected ? tokens.accent : tokens.text,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '$scale×',
                  style: ZmoType.caption.copyWith(color: tokens.textTertiary, fontSize: 10.5),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
