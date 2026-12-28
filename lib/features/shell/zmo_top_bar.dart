import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../engine/engine_bridge.dart';
import '../../ui/components/zmo_status_capsule.dart';
import '../../ui/components/zmo_brand.dart';

/// 应用顶栏：56 高、实底 bg、1px 底线、左下沿 56×2 琥珀刻度。
///
/// 首页与设置共用：左菜单、字标、引擎读数、设置入口各 44 触控盒。
class ZmoTopBar extends StatelessWidget implements PreferredSizeWidget {
  const ZmoTopBar({
    super.key,
    required this.status,
    required this.onMenu,
    required this.onSettings,
    required this.onEngineTap,
  });

  final EngineStatus status;
  final VoidCallback onMenu;
  final VoidCallback onSettings;
  final VoidCallback onEngineTap;

  @override
  Size get preferredSize => const Size.fromHeight(57);

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return AppBar(
      automaticallyImplyLeading: false,
      titleSpacing: 0,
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
      title: Row(
        children: <Widget>[
          IconButton(
            key: const Key('topbar-menu'),
            onPressed: onMenu,
            tooltip: '会话列表',
            icon: const Icon(Icons.menu),
          ),
          const ZmoWordmark(),
          const Spacer(),
          ZmoStatusCapsule(status: status, onTap: onEngineTap),
          IconButton(
            key: const Key('topbar-settings'),
            onPressed: onSettings,
            tooltip: '设置',
            icon: const Icon(Icons.settings_outlined),
          ),
          const SizedBox(width: 2),
        ],
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: SizedBox(height: 1, child: ColoredBox(color: tokens.line)),
      ),
    );
  }
}
