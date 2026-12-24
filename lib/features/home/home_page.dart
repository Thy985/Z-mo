import 'package:material_ui/material_ui.dart';

import '../../core/config/app_config.dart';
import '../../engine/engine_bridge.dart';
import '../selfcheck/selfcheck_page.dart';

/// 占位首页：只呈现项目定位与引擎接入状态，不含产品功能。
class HomePage extends StatelessWidget {
  const HomePage({super.key, this.engineBridge = const PlaceholderEngineBridge()});

  final EngineBridge engineBridge;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text(AppConfig.appName)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.terminal_outlined, size: 56, color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              Text(AppConfig.appName, style: theme.textTheme.headlineMedium),
              const SizedBox(height: 8),
              Text(
                AppConfig.tagline,
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              _EngineStatusBadge(engineBridge: engineBridge),
              const SizedBox(height: 32),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (BuildContext context) => const SelfCheckPage()),
                ),
                icon: const Icon(Icons.health_and_safety_outlined),
                label: const Text('M0 真机自检（G1/G2）'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 展示桥接层回报的引擎状态，避免首页直接依赖平台通道。
class _EngineStatusBadge extends StatelessWidget {
  const _EngineStatusBadge({required this.engineBridge});

  final EngineBridge engineBridge;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: engineBridge.isAvailable(),
      builder: (BuildContext context, AsyncSnapshot<bool> snapshot) {
        final String label = switch (snapshot.data) {
          null => '正在检测引擎…',
          true => '引擎已就绪',
          false => '引擎未接入（占位）',
        };
        return Chip(label: Text(label));
      },
    );
  }
}
