import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../engine/platform_engine_bridge.dart';
import '../conversation/chat_page.dart';
import '../home/home_page.dart';
import '../onboarding/device_check.dart';
import '../onboarding/device_check_channel.dart';
import '../session/chat_models.dart';
import '../session/session_repository.dart';
import '../session/session_summary.dart';
import '../settings/auth_channel.dart';
import '../settings/byok_channel.dart';
import '../settings/effective_model.dart';
import '../settings/model_settings_page.dart';
import '../settings/settings_page.dart';
import 'zmo_engine_sheet.dart';
import 'zmo_session_drawer.dart';
import 'zmo_top_bar.dart';

/// 应用壳：顶栏 + 左抽屉 + 首页。
///
/// 引擎生命周期、账号模型摘要、工作区与空间读数都收在这里，页面只拿结果渲染；
/// 首页发送与最近会话进入 B1 对话页；E4 仍保留在设置里做诊断。
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    this.engineBridge,
    this.deviceCheckChannel,
    this.byokChannel,
    this.authBackend,
    this.sessionRepository,
    this.initialLastModel,
    this.workspaceClient,
  });

  final EngineBridge? engineBridge;
  final DeviceCheckChannel? deviceCheckChannel;
  final ByokChannel? byokChannel;
  final AuthBackend? authBackend;
  final SessionRepository? sessionRepository;

  /// main() 冷启动预读的最近实际模型，保证首帧模型行就是 BYOK。
  final LastModelRecord? initialLastModel;
  final EngineWorkspaceClient? workspaceClient;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  late final EngineBridge _engine = widget.engineBridge ?? defaultEngineBridge;
  late final DeviceCheckChannel _deviceChannel = widget.deviceCheckChannel ?? DeviceCheckChannel();
  late final EngineWorkspaceClient _workspaceClient =
      widget.workspaceClient ?? const EngineWorkspaceClient();
  late final SessionRepository _sessions = widget.sessionRepository ?? LocalSessionRepository();

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _draft = TextEditingController();
  final FocusNode _composerFocus = FocusNode(debugLabel: 'home-composer');

  late EngineStatus _status = _engine.status;
  StreamSubscription<EngineStatus>? _subscription;
  late EffectiveModel _modelDisplay;
  Timer? _modelRefreshTimer;
  String? _workspacePath;
  int? _availableBytes;
  List<SessionSummary> _recentSessions = const <SessionSummary>[];

  @override
  void initState() {
    super.initState();
    _modelDisplay = seedEffectiveModel(widget.initialLastModel);
    WidgetsBinding.instance.addObserver(this);
    // 账号/BYOK 通道可能比首帧晚就绪：周期性刷新全局模型与回退提示，避免稳定态永远缺失。
    _modelRefreshTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted) unawaited(_loadModelSummary());
    });
    _draft.addListener(_onDraftChanged);
    _subscription = _engine.statusStream.listen((EngineStatus status) {
      if (mounted) setState(() => _status = status);
    });
    unawaited(_bootstrapEngine());
    unawaited(_loadModelSummary());
    unawaited(_loadWorkspace());
    unawaited(_loadDeviceFacts());
    unawaited(_loadSessions());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _modelRefreshTimer?.cancel();
    _subscription?.cancel();
    _draft.removeListener(_onDraftChanged);
    _draft.dispose();
    _composerFocus.dispose();
    super.dispose();
  }

  void _onDraftChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _bootstrapEngine() async {
    final EngineStatus current = await _engine.refresh();
    final bool shouldStart =
        current.state == EngineState.notInstalled ||
        current.state == EngineState.prepared ||
        (current.state == EngineState.stopped && current.autoStartAllowed);
    if (shouldStart) await _engine.start();
    if (mounted) setState(() => _status = _engine.status);
  }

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

  Future<void> _loadModelSummary() async {
    final EffectiveModel model = await loadEffectiveModel(
      byokChannel: widget.byokChannel,
      authBackend: widget.authBackend,
      repository: _sessions,
    );
    if (!mounted) return;
    // 账号通道偶发读取失败时，不要用「非回退」结果覆盖已知的同模型回退态，
    // 否则稳定态提示条会闪一下就消失。
    final EffectiveModel next =
        !model.fallback &&
            _modelDisplay.fallback &&
            (model.modelId ?? '') == (_modelDisplay.modelId ?? '')
        ? _modelDisplay
        : model;
    setState(() => _modelDisplay = next);
  }

  Future<void> _loadWorkspace() async {
    final String? path = await _workspaceClient.fetchPath();
    if (mounted) setState(() => _workspacePath = path);
  }

  Future<void> _loadDeviceFacts() async {
    try {
      final DeviceFacts? facts = await _deviceChannel.facts();
      if (facts != null && mounted) {
        setState(() => _availableBytes = facts.availableBytes);
      }
    } on Object {
      // 读不到空间就显示「空间未知」，不估一个数字。
    }
  }

  Future<void> _loadSessions() async {
    try {
      final List<ChatSession> all = await _sessions.list();
      // 没有用户消息、没有内容的空会话（极早期强杀遗留）直接清掉，不算历史任务。
      for (final ChatSession session in all) {
        if (session.blocks.isEmpty) {
          // 零消息会话（含旧版本遗留的「新会话」）无条件清掉，抽屉里不留空条目。
          await _sessions.delete(session.id);
        }
      }
      final List<SessionSummary> sessions = await _sessions.recent(limit: 50);
      if (mounted) setState(() => _recentSessions = sessions);
      unawaited(_loadModelSummary());
    } on Object {
      if (mounted) setState(() => _recentSessions = const <SessionSummary>[]);
    }
  }

  bool get _canSend => _status.canSend && _draft.text.trim().isNotEmpty;

  Future<void> _send() async {
    if (!_canSend) return;
    final String text = _draft.text.trim();
    final ChatSession session = _sessions.create();
    final DateTime now = DateTime.now();
    // 发送动作开始就把首条用户消息落盘：0.9s 内强杀也保留可恢复回合。
    session.blocks.add(
      ChatBlock(
        id: 'local-user-${now.microsecondsSinceEpoch}',
        kind: ChatBlockKind.user,
        text: text,
        status: ChatBlockStatus.complete,
        createdAt: now,
      ),
    );
    session.updateTitleFromFirstUser();
    session.draft = '';
    session.runState = SessionRunState.running;
    session.updatedAt = now;
    session.refreshPreview();
    await _sessions.save(session);
    if (!mounted) return;
    _draft.clear();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ChatPage(
          session: session,
          repository: _sessions,
          engine: _engine,
          initialText: text,
          initialMessagePersisted: true,
          initialModel: _modelDisplay,
          byokChannel: widget.byokChannel,
          authBackend: widget.authBackend,
          onOpenModel: _openModel,
          onRelogin: _openModel,
        ),
      ),
    );
    if (session.blocks.isEmpty && session.draft.trim().isEmpty) {
      // 连接失败就退回，不留下空白假会话。
      await _sessions.delete(session.id);
    }
    unawaited(_loadSessions());
  }

  Future<void> _openSession(SessionSummary summary) async {
    final ChatSession? session = await _sessions.load(summary.id);
    if (!mounted) return;
    if (session == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('会话不存在或已被移除')));
      unawaited(_loadSessions());
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ChatPage(
          session: session,
          repository: _sessions,
          engine: _engine,
          initialModel: _modelDisplay,
          byokChannel: widget.byokChannel,
          authBackend: widget.authBackend,
          onOpenModel: _openModel,
          onRelogin: _openModel,
        ),
      ),
    );
    unawaited(_loadSessions());
  }

  void _focusComposer() {
    _composerFocus.requestFocus();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => SettingsPage(
          engineBridge: widget.engineBridge,
          deviceCheckChannel: widget.deviceCheckChannel,
          byokChannel: widget.byokChannel,
          authBackend: widget.authBackend,
          sessionRepository: _sessions,
          initialModel: _modelDisplay,
          workspaceClient: widget.workspaceClient,
        ),
      ),
    );
    unawaited(_loadModelSummary());
    unawaited(_loadWorkspace());
    unawaited(_loadSessions());
  }

  Future<void> _openModel() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ModelSettingsPage(
          engineBridge: widget.engineBridge,
          byokChannel: widget.byokChannel,
          authBackend: widget.authBackend,
          sessionRepository: _sessions,
          initialModel: _modelDisplay,
        ),
      ),
    );
    unawaited(_loadModelSummary());
  }

  @override
  Widget build(BuildContext context) {
    final List<SessionSummary> recent = _recentSessions.take(3).toList(growable: false);
    return Scaffold(
      key: _scaffoldKey,
      drawerEdgeDragWidth: 20,
      drawer: ZmoSessionDrawer(
        sessions: _recentSessions,
        freeSpaceLabel: formatSpaceBytes(_availableBytes),
        onNewSession: _focusComposer,
        onSettings: _openSettings,
        onSessionTap: _openSession,
      ),
      appBar: ZmoTopBar(
        status: _status,
        onMenu: () => _scaffoldKey.currentState?.openDrawer(),
        onSettings: _openSettings,
        onEngineTap: () => showZmoEngineSheet(context, engine: _engine, initialStatus: _status),
      ),
      body: HomePage(
        status: _status,
        modelSummary: _modelDisplay.chipLabel,
        modelFallbackNotice: _modelDisplay.fallbackNotice,
        workspacePath: _workspacePath,
        availableBytes: _availableBytes,
        sessions: recent,
        totalSessions: _recentSessions.length,
        draft: _draft,
        canSend: _canSend,
        onSend: _send,
        onStartEngine: () {
          unawaited(_engine.start());
        },
        onOpenEngine: () => showZmoEngineSheet(context, engine: _engine, initialStatus: _status),
        onOpenModel: _openModel,
        onRelogin: _openModel,
        onOpenDrawer: () => _scaffoldKey.currentState?.openDrawer(),
        onSessionTap: _openSession,
        onExample: (String text) {
          _draft.text = text;
          _draft.selection = TextSelection.collapsed(offset: text.length);
          _focusComposer();
        },
      ),
    );
  }
}
