import 'package:material_ui/material_ui.dart';

import '../core/config/app_config.dart';
import '../core/theme/app_theme.dart';
import '../engine/engine_bridge.dart';
import '../features/home/home_page.dart';
import '../features/onboarding/device_check_channel.dart';
import '../features/onboarding/onboarding_gate.dart';

/// 应用壳：装配主题、首启门禁与首页，不承载具体产品逻辑。
///
/// 后续功能以 feature 为单位挂到这里（导航、会话页等），依赖由外层注入。
class ZCodeApp extends StatelessWidget {
  const ZCodeApp({super.key, this.engineBridge, this.deviceCheckChannel});

  /// 本机 Agent 引擎的桥接实现；缺省由 [HomePage] 回落到平台实现。
  final EngineBridge? engineBridge;

  /// 设备检查/首启标记通道；缺省使用平台实现。
  final DeviceCheckChannel? deviceCheckChannel;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      home: OnboardingGate(
        channel: deviceCheckChannel,
        child: HomePage(engineBridge: engineBridge, deviceCheckChannel: deviceCheckChannel),
      ),
    );
  }
}
