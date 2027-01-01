import 'package:material_ui/material_ui.dart';

import '../../core/model/effective_model.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_glass.dart';

/// 底部「选择模型」面板：供应商 tab（自定义模型 / 账号）+ 模型行勾选 + 管理模型入口。
///
/// 不自己裁决生效模型：选中项来自 [EffectiveModelStore]，切换通过 [onSelectModel] 回调。
Future<void> showModelPickerSheet(
  BuildContext context, {
  required EffectiveModel effective,
  required List<String> models,
  required String? accountModel,
  required String? accountLabel,
  required Future<void> Function(String model) onSelectModel,
  required VoidCallback onManage,
  Future<void> Function()? onRestartEngine,
  Future<bool> Function()? onRestoreAccount,
  bool Function()? canSwitchModel,
  Listenable? switchGuardListenable,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: ZmoTokens.of(context).scrim,
    builder: (BuildContext context) => ModelPickerSheet(
      effective: effective,
      models: models,
      accountModel: accountModel,
      accountLabel: accountLabel,
      onSelectModel: onSelectModel,
      onManage: onManage,
      onRestartEngine: onRestartEngine,
      onRestoreAccount: onRestoreAccount,
      canSwitchModel: canSwitchModel,
      switchGuardListenable: switchGuardListenable,
    ),
  );
}

class ModelPickerSheet extends StatefulWidget {
  const ModelPickerSheet({
    super.key,
    required this.effective,
    required this.models,
    required this.accountModel,
    required this.accountLabel,
    required this.onSelectModel,
    required this.onManage,
    this.onRestartEngine,
    this.onRestoreAccount,
    this.canSwitchModel,
    this.switchGuardListenable,
  });

  final EffectiveModel effective;
  final List<String> models;
  final String? accountModel;
  final String? accountLabel;
  final Future<void> Function(String model) onSelectModel;
  final VoidCallback onManage;

  /// 切换生效需要重启引擎（对齐模型页「保存并生效」通道）；为空时跳过重启。
  final Future<void> Function()? onRestartEngine;

  /// 一键恢复账号默认（true=已恢复需重启；false=已打开模型页引导重新登录）。
  final Future<bool> Function()? onRestoreAccount;

  /// 活跃回合守卫：返回 false 时禁用切换/恢复账号默认（与工作区切换守卫同源）。
  final bool Function()? canSwitchModel;
  final Listenable? switchGuardListenable;

  @override
  State<ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends State<ModelPickerSheet> {
  int _tab = 0;
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    widget.switchGuardListenable?.addListener(_onGuardChanged);
  }

  @override
  void dispose() {
    widget.switchGuardListenable?.removeListener(_onGuardChanged);
    super.dispose();
  }

  void _onGuardChanged() {
    if (mounted) setState(() {});
  }

  bool get _switchBlocked => widget.canSwitchModel?.call() == false;

  void _showBlockedSnack() {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      const SnackBar(duration: Duration(seconds: 4), content: Text('当前有回合进行中，请先停止后再切换模型')),
    );
  }

  bool get _hasAccount =>
      (widget.accountModel ?? '').trim().isNotEmpty ||
      (widget.accountLabel ?? '').trim().isNotEmpty;

  Future<void> _select(String model) async {
    if (_busy || _switchBlocked) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await widget.onSelectModel(model);
      if (!mounted) return;
      final Future<void> Function()? restart = widget.onRestartEngine;
      if (restart != null) {
        setState(() => _notice = '正在重启引擎，让新模型生效…');
        await restart.call();
        if (!mounted) return;
      }
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) setState(() => _notice = '重启引擎失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreAccount() async {
    if (_busy || _switchBlocked || widget.onRestoreAccount == null) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final bool restored = await widget.onRestoreAccount!.call();
      if (!mounted) return;
      if (restored) {
        final Future<void> Function()? restart = widget.onRestartEngine;
        if (restart != null) {
          setState(() => _notice = '正在重启引擎，恢复账号默认…');
          await restart.call();
          if (!mounted) return;
        }
      }
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) setState(() => _notice = '恢复账号默认失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final List<String> models = widget.models;
    final String? accountModel = widget.accountModel;
    final bool blocked = _switchBlocked;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: ZmoGlassBox(
          role: ZmoGlassRole.sheet,
          borderRadius: BorderRadius.vertical(top: Radius.circular(tokens.radiusLg)),
          tintColor: tokens.surface,
          solidColor: tokens.surface,
          borderColor: tokens.glassBorder,
          fallbackBorderColor: tokens.lineStrong,
          drawShadow: true,
          child: Material(
            color: Colors.transparent,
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
                        child: Text('选择模型', style: ZmoType.h2.copyWith(color: tokens.text)),
                      ),
                      IconButton(
                        key: const Key('model-picker-close'),
                        onPressed: () => Navigator.of(context).pop(),
                        tooltip: '关闭',
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    children: <Widget>[
                      _tabChip(tokens, 0, '自定义模型'),
                      if (_hasAccount) _tabChip(tokens, 1, '账号'),
                    ],
                  ),
                  if (blocked) ...<Widget>[
                    const SizedBox(height: 8),
                    Semantics(
                      liveRegion: true,
                      label: '当前有回合进行中，请先停止后再切换模型',
                      child: Container(
                        key: const Key('model-picker-turn-active-notice'),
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
                                '当前有回合进行中，请先停止后再切换模型',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        children: <Widget>[
                          if (_tab == 0)
                            if (models.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 16),
                                child: Text(
                                  '还没有自定义模型，点「管理模型」添加。',
                                  style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                                ),
                              )
                            else
                              for (final String model in models)
                                _modelRow(
                                  tokens,
                                  model,
                                  selected:
                                      widget.effective.modelId == model &&
                                      widget.effective.source != ModelSource.account,
                                ),
                          if (_tab == 1) ...<Widget>[
                            if (accountModel != null)
                              _modelRow(
                                tokens,
                                accountModel,
                                selected:
                                    widget.effective.source == ModelSource.account &&
                                    widget.effective.modelId == accountModel,
                                subtitle: widget.accountLabel,
                              )
                            else
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                child: Text(
                                  '账号默认模型已被覆盖，需要恢复',
                                  style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                                ),
                              ),
                            if (widget.onRestoreAccount != null)
                              _blockedWrap(
                                blocked: blocked,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton(
                                    key: const Key('model-picker-restore-account'),
                                    onPressed: _busy || blocked ? null : _restoreAccount,
                                    style: TextButton.styleFrom(
                                      minimumSize: const Size(44, 44),
                                      disabledForegroundColor: tokens.textTertiary,
                                    ),
                                    child: Text(accountModel != null ? '恢复账号默认' : '重新登录账号恢复'),
                                  ),
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (_notice != null) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      _notice!,
                      key: const Key('model-picker-notice'),
                      style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                    ),
                  ],
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: const Key('model-picker-manage'),
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onManage();
                      },
                      style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                      child: const Text('管理模型 ›'),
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

  Widget _tabChip(ZmoTokens tokens, int index, String label) {
    final bool selected = _tab == index;
    return InkWell(
      key: Key('model-picker-tab-$index'),
      borderRadius: BorderRadius.circular(tokens.radiusXs),
      onTap: () => setState(() => _tab = index),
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

  Widget _modelRow(ZmoTokens tokens, String model, {required bool selected, String? subtitle}) {
    final bool blocked = _switchBlocked;
    final bool disabled = _busy || blocked;
    final Widget tile = ListTile(
      key: Key('model-picker-option-$model'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      dense: true,
      enabled: !disabled,
      title: Text(
        model,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: ZmoType.label.copyWith(color: disabled ? tokens.textTertiary : tokens.text),
      ),
      subtitle: subtitle == null || subtitle.isEmpty
          ? null
          : Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.caption.copyWith(color: tokens.textTertiary),
            ),
      trailing: selected ? Icon(Icons.check, size: 20, color: tokens.accent) : null,
      onTap: disabled ? null : () => _select(model),
    );
    if (!blocked) return tile;
    return _blockedWrap(blocked: blocked, child: tile);
  }

  Widget _blockedWrap({required bool blocked, required Widget child}) {
    if (!blocked) return child;
    return Stack(
      children: <Widget>[
        Opacity(opacity: 0.38, child: child),
        Positioned.fill(
          child: Semantics(
            button: true,
            label: '回合进行中，模型切换暂不可用',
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
}
