import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/config/app_config.dart';
import '../../core/model/effective_model.dart';
import '../../core/model/effective_model_store.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../engine/platform_engine_bridge.dart';
import '../../ui/components/zmo_card.dart';
import '../../ui/components/zmo_list_row.dart';
import '../../ui/components/zmo_model_fallback.dart';
import '../onboarding/device_check_channel.dart';
import '../onboarding/device_check_page.dart';
import '../selfcheck/selfcheck_page.dart';
import '../session/session_repository.dart';
import '../shell/zmo_engine_sheet.dart';
import 'appearance/appearance_controller.dart';
import 'appearance/appearance_page.dart';
import 'appearance/appearance_scope.dart';
import 'auth_channel.dart';
import 'byok_channel.dart';
import 'model_settings_page.dart';
import '../workspace/workspace_client.dart';
import '../workspace/workspace_page.dart';

/// 设置：外观入口 + 账号、模型、设备与自检；会话统一走 B1 对话页。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.engineBridge,
    this.deviceCheckChannel,
    this.byokChannel,
    this.authBackend,
    this.sessionRepository,
    required this.modelStore,
    this.workspaceClient,
    this.onWorkspaceChanged,
    this.canSwitchWorkspace,
    this.switchGuardListenable,
    this.onGoStop,
    this.workspaceSessionCounts,
  });

  final EngineBridge? engineBridge;
  final DeviceCheckChannel? deviceCheckChannel;
  final ByokChannel? byokChannel;
  final AuthBackend? authBackend;
  final SessionRepository? sessionRepository;

  /// app 级生效模型：设置页只监听它，不再自己读账号/BYOK 做裁决。
  final EffectiveModelStore modelStore;
  final EngineWorkspaceClient? workspaceClient;

  /// 工作区切换成功后的外层刷新回调（四处显示统一从 workspace 通道重读）。
  final Future<void> Function()? onWorkspaceChanged;

  /// 活跃回合守卫：返回 false 时工作区设置页禁用切换。
  final bool Function()? canSwitchWorkspace;
  final Listenable? switchGuardListenable;
  final VoidCallback? onGoStop;
  final Map<String, int>? workspaceSessionCounts;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final EngineBridge _engine = widget.engineBridge ?? defaultEngineBridge;
  late final EngineWorkspaceClient _workspaceClient =
      widget.workspaceClient ?? const EngineWorkspaceClient();
  late EngineStatus _status = _engine.status;
  StreamSubscription<EngineStatus>? _subscription;
  EffectiveModel get _effective => widget.modelStore.value;
  String? _workspacePath;
  WorkspaceInfo? _workspaceInfo;
  @override
  void initState() {
    super.initState();
    _subscription = _engine.statusStream.listen((EngineStatus status) {
      if (mounted) setState(() => _status = status);
    });
    widget.modelStore.addListener(_onModelChanged);
    unawaited(widget.modelStore.refresh());
    unawaited(_loadWorkspace());
  }

  @override
  void dispose() {
    widget.modelStore.removeListener(_onModelChanged);
    _subscription?.cancel();
    super.dispose();
  }

  void _onModelChanged() {
    ZmoFallbackNoticeDismissal.instance.syncStatus(_effective.planStatus);
    if (mounted) setState(() {});
  }

  Future<void> _loadWorkspace() async {
    final WorkspaceInfo? info = await _workspaceClient.fetchInfo();
    final String? path = info?.path ?? await _workspaceClient.fetchPath();
    if (mounted) {
      setState(() {
        _workspaceInfo = info;
        _workspacePath = path;
      });
    }
  }

  String get _workspaceLabel {
    final WorkspaceInfo? info = _workspaceInfo;
    if (info != null) return info.isDefault ? '默认工作区' : info.name;
    final String? path = _workspacePath;
    if (path == null || path.isEmpty) return '未知';
    final List<String> parts = path
        .split(RegExp(r'[\\/]'))
        .where((String p) => p.isNotEmpty)
        .toList();
    final String tail = parts.isEmpty ? path : parts.last;
    return tail == 'default' ? '默认工作区' : tail;
  }

  Future<void> _openWorkspaceSettings() async {
    final bool testClient = _workspaceClient.runtimeType != EngineWorkspaceClient;
    final EngineWorkspaceBrowser? browser = testClient ? null : EngineWorkspaceBrowser();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => WorkspacePage(
          browser: browser,
          client: _workspaceClient,
          canSwitchWorkspace: widget.canSwitchWorkspace,
          switchGuardListenable: widget.switchGuardListenable,
          onGoStop: widget.onGoStop,
          sessionCounts: widget.workspaceSessionCounts,
          onWorkspaceChanged: () async {
            await _loadWorkspace();
            await widget.onWorkspaceChanged?.call();
          },
        ),
      ),
    );
    await browser?.close();
    unawaited(_loadWorkspace());
  }

  Future<void> _openModels() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ModelSettingsPage(
          engineBridge: widget.engineBridge,
          byokChannel: widget.byokChannel,
          authBackend: widget.authBackend,
          sessionRepository: widget.sessionRepository ?? LocalSessionRepository(),
          modelStore: widget.modelStore,
        ),
      ),
    );
    unawaited(widget.modelStore.refresh());
  }

  void _openAppearance(AppearanceController controller) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => AppearancePage(controller: controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final AppearanceController appearance = ZmoAppearanceScope.of(context);
    final ZmoEnginePhase phase = _status.phase;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => Navigator.of(context).pop(),
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back),
        ),
        title: const Text('设置'),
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
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: SizedBox(height: 1, child: ColoredBox(color: tokens.line)),
        ),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.pagePadding,
          tokens.pagePadding,
          tokens.pagePadding,
          32,
        ),
        children: <Widget>[
          ZmoCard(
            padding: EdgeInsets.all(14 * tokens.density),
            child: Row(
              children: <Widget>[
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    shape: BoxShape.circle,
                    border: Border.all(color: tokens.line),
                  ),
                  child: Icon(Icons.person_outline, color: tokens.textSecondary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text('当前账号', style: ZmoType.title.copyWith(color: tokens.text)),
                      const SizedBox(height: 2),
                      Text(
                        _effective.accountCardMessage,
                        style: ZmoType.caption.copyWith(color: tokens.textTertiary),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _openModels,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: const Text('管理'),
                ),
              ],
            ),
          ),
          if (_effective.fallbackNotice != null)
            ListenableBuilder(
              listenable: ZmoFallbackNoticeDismissal.instance,
              builder: (BuildContext context, Widget? _) {
                if (!ZmoFallbackNoticeDismissal.instance.shouldShow(_effective.planStatus)) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ZmoModelFallbackNotice(
                    key: const Key('settings-model-fallback'),
                    text: _effective.fallbackNotice!,
                    planStatus: _effective.planStatus,
                    onSwitch: _openModels,
                    onRelogin: _openModels,
                    switchKey: const Key('settings-model-switch'),
                    reloginKey: const Key('settings-relogin'),
                    closeKey: const Key('settings-model-fallback-close'),
                  ),
                );
              },
            ),
          const SizedBox(height: 20),
          const ZmoSectionLabel('偏好'),
          ZmoListGroup(
            children: <Widget>[
              ZmoListRow(
                title: '账号与模型',
                subtitle: _effective.summary,
                icon: Icons.tune,
                chevron: true,
                onTap: _openModels,
              ),
              ZmoListRow(
                key: const Key('settings-appearance'),
                title: '外观',
                subtitle:
                    '${appearance.style.label} · ${_themeLabel(appearance.themeMode)} · '
                    '字号 ${appearance.fontScale}×',
                icon: Icons.dark_mode_outlined,
                chevron: true,
                onTap: () => _openAppearance(appearance),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const ZmoSectionLabel('本机'),
          ZmoListGroup(
            children: <Widget>[
              ZmoListRow(
                key: const Key('settings-workspace'),
                title: '工作区',
                subtitle: _workspacePath == null
                    ? '未读取到工作区路径'
                    : WorkspacePage.shortPath(_workspacePath!),
                subtitleMono: true,
                value: _workspaceLabel,
                icon: Icons.folder_outlined,
                onTap: _openWorkspaceSettings,
                trailing: OutlinedButton.icon(
                  key: const Key('settings-workspace-change'),
                  onPressed: _openWorkspaceSettings,
                  icon: const Icon(Icons.folder_outlined, size: 18),
                  label: const Text('更改'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                ),
              ),
              ZmoListRow(
                title: '引擎与运行时',
                subtitle:
                    '${_status.stageLabel}${_status.detail.isEmpty || isTechnicalEngineDetail(_status.detail) ? '' : ' · ${_status.detail}'}',
                value: _status.phaseLabel,
                icon: Icons.dns_outlined,
                chevron: true,
                danger: phase == ZmoEnginePhase.bad,
                onTap: () => showZmoEngineSheet(context, engine: _engine, initialStatus: _status),
              ),
              ZmoListRow(
                title: '设备检查',
                icon: Icons.fact_check_outlined,
                chevron: true,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (BuildContext context) =>
                        DeviceCheckPage(reviewOnly: true, channel: widget.deviceCheckChannel),
                  ),
                ),
              ),
              ZmoListRow(
                title: '设备兼容性检查',
                icon: Icons.health_and_safety_outlined,
                chevron: true,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (BuildContext context) => const SelfCheckPage()),
                ),
              ),
            ],
          ),
          if (_workspaceInfo?.fallbackReason != null) ...<Widget>[
            const SizedBox(height: 8),
            Container(
              key: const Key('settings-workspace-fallback'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.warningSoft,
                borderRadius: BorderRadius.circular(tokens.radiusSm),
              ),
              child: Row(
                children: <Widget>[
                  Icon(Icons.info_outline, size: 16, color: tokens.warning),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _workspaceInfo!.fallbackReason!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                    ),
                  ),
                  TextButton(
                    key: const Key('settings-workspace-fallback-open'),
                    onPressed: _openWorkspaceSettings,
                    style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                    child: const Text('查看'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          Text(
            '${AppConfig.appName} ${AppConfig.appVersion} · 数据保存在本机',
            style: ZmoType.caption.copyWith(color: tokens.textTertiary),
          ),
        ],
      ),
    );
  }
}

String _themeLabel(ThemeMode mode) => switch (mode) {
  ThemeMode.system => '跟随系统',
  ThemeMode.light => '浅色',
  ThemeMode.dark => '深色',
};
