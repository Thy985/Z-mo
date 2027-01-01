import 'package:material_ui/material_ui.dart';

import '../../engine/platform_engine_bridge.dart';
import 'workspace_page.dart';

/// 兼容旧调用/旧测试：合并后统一由 [WorkspacePage] 承载工作区管理。
class WorkspaceSettingsPage extends StatelessWidget {
  const WorkspaceSettingsPage({
    super.key,
    required this.client,
    this.onWorkspaceChanged,
    this.canSwitchWorkspace,
    this.switchGuardListenable,
    this.onGoStop,
  });

  final EngineWorkspaceClient client;
  final Future<void> Function()? onWorkspaceChanged;
  final bool Function()? canSwitchWorkspace;
  final Listenable? switchGuardListenable;
  final VoidCallback? onGoStop;

  @override
  Widget build(BuildContext context) {
    return WorkspacePage(
      client: client,
      onWorkspaceChanged: onWorkspaceChanged,
      canSwitchWorkspace: canSwitchWorkspace,
      switchGuardListenable: switchGuardListenable,
      onGoStop: onGoStop,
    );
  }
}
