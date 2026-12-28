import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';

/// 账号未生效（已回退 BYOK）提示：首页、对话页、设置页、模型页共用同一套文案与入口。
class ZmoModelFallbackNotice extends StatelessWidget {
  const ZmoModelFallbackNotice({
    super.key,
    required this.text,
    required this.onSwitch,
    this.onRelogin,
    this.switchKey,
    this.reloginKey,
  });

  final String text;
  final VoidCallback onSwitch;
  final VoidCallback? onRelogin;

  /// 各页保留自己的测试/无障碍 key，布局与文案仍共用。
  final Key? switchKey;
  final Key? reloginKey;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 4),
      decoration: BoxDecoration(
        color: tokens.warningSoft,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.info_outline, size: 15, color: tokens.warning),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                ),
              ),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              TextButton(
                key: switchKey,
                onPressed: onSwitch,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('切换模型'),
              ),
              if (onRelogin != null)
                TextButton(
                  key: reloginKey,
                  onPressed: onRelogin,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('重新登录'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
