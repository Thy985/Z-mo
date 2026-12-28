import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/config/app_config.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../engine/platform_engine_bridge.dart';
import '../../ui/components/zmo_card.dart';
import '../../ui/components/zmo_list_row.dart';
import '../conversation/conversation_probe_page.dart';
import '../onboarding/device_check_channel.dart';
import '../onboarding/device_check_page.dart';
import '../selfcheck/selfcheck_page.dart';
import '../shell/zmo_engine_sheet.dart';
import 'account_display.dart';
import 'appearance/appearance_controller.dart';
import 'appearance/appearance_page.dart';
import 'appearance/appearance_scope.dart';
import 'auth_channel.dart';
import 'byok_channel.dart';
import 'model_settings_page.dart';

/// 设置：外观入口 + 既有账号、模型、设备、自检与 E4 入口，不扩展新功能。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.engineBridge,
    this.deviceCheckChannel,
    this.byokChannel,
    this.authBackend,
    this.workspaceClient,
  });

  final EngineBridge? engineBridge;
  final DeviceCheckChannel? deviceCheckChannel;
  final ByokChannel? byokChannel;
  final AuthBackend? authBackend;
  final EngineWorkspaceClient? workspaceClient;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final EngineBridge _engine = widget.engineBridge ?? defaultEngineBridge;
  late final EngineWorkspaceClient _workspaceClient =
      widget.workspaceClient ?? const EngineWorkspaceClient();
  late EngineStatus _status = _engine.status;
  StreamSubscription<EngineStatus>? _subscription;
  String _modelSummary = '读取中…';
  String _accountMessage = '读取中…';
  String? _workspacePath;

  @override
  void initState() {
    super.initState();
    _subscription = _engine.statusStream.listen((EngineStatus status) {
      if (mounted) setState(() => _status = status);
    });
    unawaited(_loadAccount());
    unawaited(_loadWorkspace());
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _loadAccount() async {
    String summary = '未配置模型';
    String account = '未登录（可登录 ZCode 账号，默认使用账号模型）';
    try {
      final AuthStatus status = await (widget.authBackend ?? AuthChannel()).status();
      final AccountDisplay display = AccountDisplay.from(status);
      account = display.cardMessage;
      if (display.signedIn || display.readFailed) {
        summary = display.homeSummary ?? '账号状态读取失败';
      } else {
        final ByokStatus saved = await (widget.byokChannel ?? ByokChannel()).status();
        if (saved.configured) {
          final String provider = saved.providerName ?? saved.providerId ?? '自定义供应商';
          final String model =
              saved.defaultModelId ?? (saved.modelIds.isNotEmpty ? saved.modelIds.first : '—');
          summary = '$provider / $model';
        }
      }
    } on Object {
      summary = '模型状态读取失败';
      account = '账号状态读取失败';
    }
    if (!mounted) return;
    setState(() {
      _modelSummary = summary;
      _accountMessage = account;
    });
  }

  Future<void> _loadWorkspace() async {
    final String? path = await _workspaceClient.fetchPath();
    if (mounted) setState(() => _workspacePath = path);
  }

  String get _workspaceLabel {
    final String? path = _workspacePath;
    if (path == null || path.isEmpty) return '未知';
    final List<String> parts = path
        .split(RegExp(r'[\\/]'))
        .where((String p) => p.isNotEmpty)
        .toList();
    return parts.isEmpty ? path : parts.last;
  }

  Future<void> _openModels() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ModelSettingsPage(
          engineBridge: widget.engineBridge,
          byokChannel: widget.byokChannel,
          authBackend: widget.authBackend,
        ),
      ),
    );
    unawaited(_loadAccount());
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
                      Text('账号与模型', style: ZmoType.title.copyWith(color: tokens.text)),
                      const SizedBox(height: 2),
                      Text(
                        _accountMessage,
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
          const SizedBox(height: 20),
          const ZmoSectionLabel('偏好'),
          ZmoListGroup(
            children: <Widget>[
              ZmoListRow(
                title: '账号与模型',
                subtitle: _modelSummary,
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
                title: '工作区',
                subtitle: _workspacePath ?? '未读取到工作区路径',
                value: _workspaceLabel,
                icon: Icons.folder_outlined,
              ),
              ZmoListRow(
                title: '引擎与运行时',
                subtitle:
                    '${_status.stageLabel}${_status.detail.isEmpty ? '' : ' · ${_status.detail}'}',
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
                title: 'M0 真机自检（G1/G2）',
                icon: Icons.health_and_safety_outlined,
                chevron: true,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (BuildContext context) => const SelfCheckPage()),
                ),
              ),
              ZmoListRow(
                title: '会话验证（E4）',
                subtitle: '本机引擎连通性与回帧',
                icon: Icons.forum_outlined,
                chevron: true,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (BuildContext context) => ConversationProbePage(status: _status),
                  ),
                ),
              ),
            ],
          ),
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
