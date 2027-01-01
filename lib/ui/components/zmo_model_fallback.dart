import 'package:material_ui/material_ui.dart';

import '../../core/model/effective_model.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';

/// 进程内提示条关闭记忆（不落盘）：只记住被关闭时的 planStatus；
/// 状态变化后自动重新显示，冷启动重新按状态显示。
class ZmoFallbackNoticeDismissal extends ChangeNotifier {
  ZmoFallbackNoticeDismissal._();

  static final ZmoFallbackNoticeDismissal instance = ZmoFallbackNoticeDismissal._();

  AccountPlanStatus? _dismissedStatus;

  AccountPlanStatus? get dismissedStatus => _dismissedStatus;

  /// 状态变化（含 active 等不显示提示条的状态）时清除旧关闭记忆。
  void syncStatus(AccountPlanStatus status) {
    if (_dismissedStatus != null && _dismissedStatus != status) {
      _dismissedStatus = null;
    }
  }

  /// 当前状态是否应显示：状态与关闭时不同则清除旧关闭记忆并重新显示。
  bool shouldShow(AccountPlanStatus status) {
    syncStatus(status);
    return _dismissedStatus != status;
  }

  void dismiss(AccountPlanStatus status) {
    if (_dismissedStatus == status) return;
    _dismissedStatus = status;
    notifyListeners();
  }

  /// 冷启动 / Activity 重建时调用：清空进程内关闭记忆。
  void reset() {
    if (_dismissedStatus == null) return;
    _dismissedStatus = null;
    notifyListeners();
  }
}

/// 账号未生效（已回退 BYOK）提示：首页、对话页、设置页、模型页共用同一套文案与入口。
class ZmoModelFallbackNotice extends StatelessWidget {
  const ZmoModelFallbackNotice({
    super.key,
    required this.text,
    required this.planStatus,
    required this.onSwitch,
    this.onRelogin,
    this.switchKey,
    this.reloginKey,
    this.closeKey,
  });

  final String text;
  final AccountPlanStatus planStatus;
  final VoidCallback onSwitch;
  final VoidCallback? onRelogin;

  /// 各页保留自己的测试/无障碍 key，布局与文案仍共用。
  final Key? switchKey;
  final Key? reloginKey;
  final Key? closeKey;

  /// unknown 态中性说明：仅账号状态待确认时显示。
  static const String unknownDetail = '未连接到账号服务，状态待确认；联网后自动重查';

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return ListenableBuilder(
      listenable: ZmoFallbackNoticeDismissal.instance,
      builder: (BuildContext context, Widget? _) {
        if (!ZmoFallbackNoticeDismissal.instance.shouldShow(planStatus)) {
          return const SizedBox.shrink();
        }
        return _buildNotice(context, tokens);
      },
    );
  }

  Widget _buildNotice(BuildContext context, ZmoTokens tokens) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 2, 4, 2),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        border: Border.all(color: tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.info_outline, size: 14, color: tokens.textTertiary),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.caption.copyWith(color: tokens.textSecondary, height: 1.25),
                    ),
                    if (planStatus == AccountPlanStatus.unknown) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        unknownDetail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          SizedBox(
            height: 44,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton(
                  key: switchKey,
                  onPressed: onSwitch,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('切换模型'),
                ),
                if (onRelogin != null)
                  TextButton(
                    key: reloginKey,
                    onPressed: onRelogin,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('重新登录'),
                  ),
                Semantics(
                  button: true,
                  label: '关闭提示',
                  child: IconButton(
                    key: closeKey,
                    onPressed: () => ZmoFallbackNoticeDismissal.instance.dismiss(planStatus),
                    tooltip: '关闭提示',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                    icon: Icon(Icons.close, size: 18, color: tokens.textTertiary),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
