import 'package:material_ui/material_ui.dart';

import '../../core/config/app_config.dart';

/// 首启引导：只说明分发方式与数据边界，一个主按钮进入设备检查。
class OnboardingPage extends StatelessWidget {
  const OnboardingPage({super.key, required this.onContinue});

  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Icon(Icons.terminal_outlined, size: 56, color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              Text(AppConfig.appName, style: theme.textTheme.headlineMedium),
              const SizedBox(height: 8),
              Text(AppConfig.tagline, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 32),
              _Point(
                icon: Icons.download_outlined,
                title: '侧载安装',
                body:
                    '当前为内测分发：APK 直接安装，不经过应用商店，也不会自动更新；'
                    '需要新版本时重新安装 APK。',
              ),
              const SizedBox(height: 20),
              _Point(
                icon: Icons.folder_outlined,
                title: '数据只存在本机',
                body: '会话、工作区、模型凭据都放在应用私有目录，不会上传到第三方服务器。',
              ),
              const SizedBox(height: 20),
              _Point(
                icon: Icons.delete_outline,
                title: '卸载会删除本机数据',
                body: '卸载应用会连同本机会话与工作区一起删除；下次安装会重新解压运行时。',
              ),
              const SizedBox(height: 40),
              FilledButton(onPressed: onContinue, child: const Text('继续')),
            ],
          ),
        ),
      ),
    );
  }
}

class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.title, required this.body});

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(icon, size: 20, color: theme.colorScheme.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(title, style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(body, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }
}
