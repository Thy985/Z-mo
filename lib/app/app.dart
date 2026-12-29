import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/config/app_config.dart';
import '../core/model/model_observation.dart';
import '../core/theme/app_theme.dart';
import '../engine/engine_bridge.dart';
import '../engine/platform_engine_bridge.dart';
import '../features/onboarding/device_check_channel.dart';
import '../features/onboarding/onboarding_gate.dart';
import '../features/session/session_repository.dart';
import '../features/settings/appearance/appearance_controller.dart';
import '../features/settings/appearance/appearance_scope.dart';
import '../features/settings/appearance/appearance_settings.dart';
import '../features/settings/appearance/appearance_store.dart';
import '../features/settings/auth_channel.dart';
import '../features/settings/byok_channel.dart';
import '../features/shell/app_shell.dart';
import '../ui/components/zmo_glass.dart';

/// 应用根：装配外观状态、主题、首启门禁与应用壳。
///
/// 冷启动时 [AppearanceController.load] 已由 `main()` 等待完成，保证首帧就是
/// 用户上次选择的风格与明暗；测试可直接注入控制器或存储。
class ZCodeApp extends StatefulWidget {
  const ZCodeApp({
    super.key,
    this.engineBridge,
    this.deviceCheckChannel,
    this.byokChannel,
    this.authBackend,
    this.appearanceController,
    this.appearanceStore,
    this.sessionRepository,
    this.initialLastModel,
    this.workspaceClient,
    this.glassSupported = true,
  });

  final EngineBridge? engineBridge;
  final DeviceCheckChannel? deviceCheckChannel;
  final ByokChannel? byokChannel;
  final AuthBackend? authBackend;

  /// 已加载的外观控制器（冷启动/测试）；为空时用 [appearanceStore] 自建并加载。
  final AppearanceController? appearanceController;
  final AppearanceStore? appearanceStore;
  final SessionRepository? sessionRepository;

  /// 冷启动预读的最近实际模型，保证首帧就显示 BYOK 而不是账号默认模型。
  final ModelObservation? initialLastModel;

  /// 工作区路径读取；缺省走原生 `zmo/engine.workspace`。
  final EngineWorkspaceClient? workspaceClient;

  /// 平台能力：不支持背景模糊时所有玻璃层退实底。
  final bool glassSupported;

  @override
  State<ZCodeApp> createState() => _ZCodeAppState();
}

class _ZCodeAppState extends State<ZCodeApp> {
  late final bool _ownsController = widget.appearanceController == null;
  late final AppearanceController _appearance =
      widget.appearanceController ?? AppearanceController(store: widget.appearanceStore);

  @override
  void initState() {
    super.initState();
    if (_ownsController) unawaited(_appearance.load());
  }

  @override
  void dispose() {
    if (_ownsController) _appearance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _appearance,
      builder: (BuildContext context, Widget? _) {
        final AppearanceSettings settings = _appearance.settings;
        return ZmoAppearanceScope(
          controller: _appearance,
          child: MaterialApp(
            title: AppConfig.appName,
            debugShowCheckedModeBanner: false,
            theme: ZmoTheme.build(
              style: settings.style,
              brightness: Brightness.light,
              reduceMotion: settings.reduceMotion,
            ),
            darkTheme: ZmoTheme.build(
              style: settings.style,
              brightness: Brightness.dark,
              reduceMotion: settings.reduceMotion,
            ),
            themeMode: settings.themeMode,
            themeAnimationDuration: settings.reduceMotion ? Duration.zero : kThemeAnimationDuration,
            builder: (BuildContext context, Widget? child) {
              final MediaQueryData media = MediaQuery.of(context);
              final double baseScale = media.textScaler.scale(1);
              return MediaQuery(
                data: media.copyWith(
                  textScaler: TextScaler.linear(baseScale * settings.fontScale),
                  disableAnimations: settings.reduceMotion || media.disableAnimations,
                ),
                child: ZmoGlassCapability(
                  supported: widget.glassSupported,
                  child: child ?? const SizedBox.shrink(),
                ),
              );
            },
            home: OnboardingGate(
              channel: widget.deviceCheckChannel,
              child: AppShell(
                engineBridge: widget.engineBridge,
                deviceCheckChannel: widget.deviceCheckChannel,
                byokChannel: widget.byokChannel,
                authBackend: widget.authBackend,
                sessionRepository: widget.sessionRepository,
                initialLastModel: widget.initialLastModel,
                workspaceClient: widget.workspaceClient,
              ),
            ),
          ),
        );
      },
    );
  }
}
