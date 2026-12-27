import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/config/app_config.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/platform_engine_bridge.dart';
import '../conversation/conversation_probe_page.dart';
import '../onboarding/device_check_channel.dart';
import '../onboarding/device_check_page.dart';
import '../selfcheck/selfcheck_page.dart';
import '../settings/account_display.dart';
import '../settings/auth_channel.dart';
import '../settings/byok_channel.dart';
import '../settings/model_settings_page.dart';

/// 首页：展示本机引擎的真实生命周期状态，并提供自检入口。
///
/// 状态由 [EngineBridge] 推送，页面不在本地猜测进度：
/// 未准备 → 准备中 → 就绪 → 启动中 → 运行中 → 停止中 → 已停止；任一阶段可进入异常。
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    this.engineBridge,
    this.deviceCheckChannel,
    this.byokChannel,
    this.authBackend,
  });

  /// 测试注入点；缺省使用平台实现。
  final EngineBridge? engineBridge;

  /// 「设备检查」回看入口的通道；缺省使用平台实现。
  final DeviceCheckChannel? deviceCheckChannel;

  /// 读取已保存的模型配置摘要（不回传 Key）；测试注入点。
  final ByokChannel? byokChannel;

  /// 账号登录状态（读账号名）；测试注入点。
  final AuthBackend? authBackend;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  late final EngineBridge _engine = widget.engineBridge ?? defaultEngineBridge;
  late EngineStatus _status = _engine.status;
  StreamSubscription<EngineStatus>? _subscription;
  String? _modelSummary;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subscription = _engine.statusStream.listen((EngineStatus status) {
      if (mounted) setState(() => _status = status);
    });
    // 先刷新原生实际状态（强停重开不假设上次运行中），再幂等启动。
    unawaited(_bootstrapEngine());
    unawaited(_loadModelSummary());
  }

  Future<void> _bootstrapEngine() async {
    final EngineStatus current = await _engine.refresh();
    final bool shouldStart =
        current.state == EngineState.notInstalled ||
        current.state == EngineState.prepared ||
        (current.state == EngineState.stopped && current.autoStartAllowed);
    if (shouldStart) await _engine.start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _subscription?.cancel();
    super.dispose();
  }

  /// 启动时机：回到前台且运行时已就绪时自动启动；用户手动停止的由原生标记抑制。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_autoStartOnResume());
  }

  Future<void> _autoStartOnResume() async {
    final EngineStatus current = await _engine.refresh();
    final bool canAutoStart =
        current.state == EngineState.prepared ||
        (current.state == EngineState.stopped && current.autoStartAllowed);
    if (canAutoStart) await _engine.start();
  }

  Future<void> _start() => _engine.start();

  /// 运行时已装但引擎未运行时，同样给出「启动引擎」入口。
  bool get _canStart =>
      _status.state == EngineState.notInstalled ||
      _status.state == EngineState.prepared ||
      _status.state == EngineState.stopped;

  /// 首页只展示摘要：账号优先（身份 + 账号默认模型），未登录才退回 BYOK。
  Future<void> _loadModelSummary() async {
    try {
      final AuthStatus? auth = await _accountStatus();
      if (!mounted) return;
      final AccountDisplay account = auth == null
          ? const AccountDisplay(signedIn: false)
          : AccountDisplay.from(auth);
      if (account.signedIn || account.readFailed) {
        // 凭据存在但读不出来时明确报错，不能退回 BYOK 误导成「账号未登录」。
        setState(() => _modelSummary = account.homeSummary);
        return;
      }
      final ByokStatus? saved = await _readSavedStatus();
      if (!mounted) return;
      if (saved == null || !saved.configured) {
        setState(() => _modelSummary = null);
        return;
      }
      final String provider = saved.providerName ?? saved.providerId ?? '自定义供应商';
      final String model =
          saved.defaultModelId ?? (saved.modelIds.isNotEmpty ? saved.modelIds.first : '—');
      setState(() {
        _modelSummary = '$provider / $model';
      });
    } on Object {
      if (mounted) setState(() => _modelSummary = null);
    }
  }

  /// 读已保存配置摘要；通道不可用时不阻断账号行展示。
  Future<ByokStatus?> _readSavedStatus() async {
    try {
      return await (widget.byokChannel ?? ByokChannel()).status();
    } on Object {
      return null;
    }
  }

  /// 账号通道可能不存在（桌面/测试），失败就当没有账号状态。
  Future<AuthStatus?> _accountStatus() async {
    try {
      return await (widget.authBackend ?? AuthChannel()).status();
    } on Object {
      return null;
    }
  }

  Future<void> _openModelSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ModelSettingsPage(engineBridge: widget.engineBridge),
      ),
    );
    unawaited(_loadModelSummary());
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text(AppConfig.appName)),
      body: Center(
        child: SingleChildScrollView(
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
              _EngineStatusCard(status: _status, onRetry: _start, modelSummary: _modelSummary),
              if (_canStart) ...<Widget>[
                const SizedBox(height: 4),
                TextButton.icon(
                  onPressed: _engine.start,
                  icon: const Icon(Icons.play_circle_outline, size: 18),
                  label: const Text('启动引擎'),
                ),
              ],
              if (!_canStart && _status.state != EngineState.failed) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  '前台服务托管：有运行中回合时保持后台执行，无任务切后台满 5 分钟自动停止',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
                  textAlign: TextAlign.center,
                ),
                TextButton.icon(
                  onPressed: _status.state == EngineState.stopping ? null : _engine.stop,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: Text(_status.state == EngineState.stopping ? '正在停止…' : '停止引擎'),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _status.state.isRunning
                    ? () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (BuildContext context) => ConversationProbePage(status: _status),
                        ),
                      )
                    : null,
                icon: const Icon(Icons.forum_outlined),
                label: const Text('会话验证（E4）'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _openModelSettings,
                icon: const Icon(Icons.key_outlined),
                label: const Text('模型设置'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (BuildContext context) => const SelfCheckPage()),
                ),
                icon: const Icon(Icons.health_and_safety_outlined),
                label: const Text('M0 真机自检（G1/G2）'),
              ),
              TextButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (BuildContext context) =>
                        DeviceCheckPage(reviewOnly: true, channel: widget.deviceCheckChannel),
                  ),
                ),
                icon: const Icon(Icons.fact_check_outlined, size: 18),
                label: const Text('设备检查'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 引擎状态卡：一行状态、一行说明（失败时是原因），必要时给一个重试按钮。
class _EngineStatusCard extends StatelessWidget {
  const _EngineStatusCard({required this.status, required this.onRetry, this.modelSummary});

  final EngineStatus status;
  final Future<void> Function() onRetry;

  /// 已保存配置的摘要（provider / 默认模型）；为空表示未配置。
  final String? modelSummary;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool busy = status.state.isBusy;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (busy) ...<Widget>[
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                ] else
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Icon(_icon, size: 18, color: _color(theme)),
                  ),
                Text(_label, style: theme.textTheme.titleSmall),
              ],
            ),
            if (status.detail.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(status.detail, style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
            ],
            if (status.reasonCode != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                '原因码：${status.reasonCode}',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                textAlign: TextAlign.center,
              ),
            ],
            if (status.turnInterrupted) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                '上次回合已中断（引擎重启或停止），请重新发送；客户端不会自动重放',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                textAlign: TextAlign.center,
              ),
            ],
            if (status.runningTaskCount > 0) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                '运行中回合：${status.runningTaskCount}',
                style: theme.textTheme.bodySmall?.copyWith(color: Colors.green),
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 4),
            Text(
              '模型：${modelSummary ?? '未配置模型'}',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
              textAlign: TextAlign.center,
            ),
            if (status.releaseId != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                'release: ${status.releaseId}',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
                textAlign: TextAlign.center,
              ),
            ],
            if (status.restartCount > 0) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                '已自动重启 ${status.restartCount} 次'
                '${status.lastExitReason == null ? '' : '：${status.lastExitReason}'}',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
                textAlign: TextAlign.center,
              ),
            ],
            if (status.state == EngineState.failed) ...<Widget>[
              const SizedBox(height: 12),
              FilledButton(onPressed: onRetry, child: const Text('重试')),
            ],
          ],
        ),
      ),
    );
  }

  String get _label => switch (status.state) {
    EngineState.notInstalled => '引擎未准备',
    EngineState.installing => '正在准备运行时…',
    EngineState.prepared => '运行时已就绪',
    EngineState.starting => '引擎启动中…',
    EngineState.ready => '引擎运行中',
    EngineState.stopping => '引擎停止中…',
    EngineState.stopped => '引擎已停止',
    EngineState.failed => '引擎异常',
  };

  IconData get _icon => switch (status.state) {
    EngineState.notInstalled => Icons.inventory_2_outlined,
    EngineState.installing => Icons.downloading_outlined,
    EngineState.prepared => Icons.check_circle_outline,
    EngineState.starting => Icons.play_circle_outline,
    EngineState.ready => Icons.check_circle,
    EngineState.stopping => Icons.timelapse,
    EngineState.stopped => Icons.stop_circle_outlined,
    EngineState.failed => Icons.error_outline,
  };

  Color? _color(ThemeData theme) => switch (status.state) {
    EngineState.ready => Colors.green,
    EngineState.prepared => theme.colorScheme.primary,
    EngineState.failed => theme.colorScheme.error,
    _ => theme.hintColor,
  };
}
