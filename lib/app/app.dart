import 'package:material_ui/material_ui.dart';

import '../core/config/app_config.dart';
import '../core/theme/app_theme.dart';
import '../engine/engine_bridge.dart';
import '../features/home/home_page.dart';

/// 应用壳：装配主题与首页，不承载具体产品逻辑。
///
/// 后续功能以 feature 为单位挂到这里（导航、会话页等），依赖由外层注入。
class ZCodeApp extends StatelessWidget {
  const ZCodeApp({super.key, this.engineBridge = const PlaceholderEngineBridge()});

  /// 本机 Agent 引擎的桥接实现，默认占位实现（不可用）。
  final EngineBridge engineBridge;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      home: HomePage(engineBridge: engineBridge),
    );
  }
}
