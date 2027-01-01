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
  });

  final EffectiveModel effective;
  final List<String> models;
  final String? accountModel;
  final String? accountLabel;
  final Future<void> Function(String model) onSelectModel;
  final VoidCallback onManage;

  @override
  State<ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends State<ModelPickerSheet> {
  int _tab = 0;
  bool _busy = false;

  bool get _hasAccount => (widget.accountModel ?? '').trim().isNotEmpty;

  Future<void> _select(String model) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onSelectModel(model);
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final List<String> models = widget.models;
    final String? accountModel = widget.accountModel;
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
                          if (_tab == 1 && accountModel != null)
                            _modelRow(
                              tokens,
                              accountModel,
                              selected:
                                  widget.effective.source == ModelSource.account &&
                                  widget.effective.modelId == accountModel,
                              subtitle: widget.accountLabel,
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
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
      child: Container(
        constraints: const BoxConstraints(minHeight: 36),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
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
    );
  }

  Widget _modelRow(ZmoTokens tokens, String model, {required bool selected, String? subtitle}) {
    return ListTile(
      key: Key('model-picker-option-$model'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      dense: true,
      title: Text(
        model,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: ZmoType.label.copyWith(color: tokens.text),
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
      onTap: _busy ? null : () => _select(model),
    );
  }
}
