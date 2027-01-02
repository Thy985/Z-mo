import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/model/effective_model.dart';
import '../../core/model/effective_model_store.dart';
import '../../core/model/model_observation.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../engine/platform_engine_bridge.dart';
import '../attachment/attachment_channel.dart';
import '../attachment/attachment_models.dart';
import '../conversation/chat_controller.dart';
import '../conversation/chat_page.dart';
import '../home/home_page.dart';
import '../onboarding/device_check.dart';
import '../onboarding/device_check_channel.dart';
import '../session/chat_models.dart';
import '../session/session_filter.dart';
import '../session/session_repository.dart';
import '../session/session_summary.dart';
import '../settings/auth_channel.dart';
import '../settings/byok_channel.dart';
import '../settings/account_default_store.dart';
import '../settings/model_facts.dart';
import '../settings/model_picker_sheet.dart';
import '../settings/provider_config.dart';
import '../settings/model_settings_page.dart';
import '../settings/settings_page.dart';
import '../workspace/workspace_client.dart';
import '../workspace/workspace_page.dart';
import '../../ui/components/zmo_model_fallback.dart';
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
  final ModelObservation? initialLastModel;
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
  late final AuthAccountFactsSource _accountFacts = AuthAccountFactsSource(
    backend: widget.authBackend,
  );
  late final EffectiveModelStore _models = EffectiveModelStore(
    observations: _sessions,
    account: _accountFacts,
    registry: ByokRegistryFactsSource(channel: widget.byokChannel),
    engine: _engine,
    seed: widget.initialLastModel,
  );
  String? _workspacePath;
  List<String>? _workspaceNames;
  Map<String, int> _workspaceCounts = const <String, int>{};
  final ValueNotifier<SessionFilter> _sessionFilter = ValueNotifier<SessionFilter>(
    const SessionFilter(),
  );
  int? _availableBytes;
  bool _prunedAttachments = false;
  List<SessionSummary> _recentSessions = const <SessionSummary>[];
  List<SessionSummary> _archivedSessions = const <SessionSummary>[];
  ChatController? _activeController;
  final Map<String, ChatController> _backgroundControllers = <String, ChatController>{};
  final ValueNotifier<bool> _workspaceSwitchBlockedNotifier = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 冷启动 / Activity 重建：清空进程内的提示条关闭记忆，按当前 planStatus 重新显示。
    ZmoFallbackNoticeDismissal.instance.reset();
    // 全局模型只有一个来源：账号事实、engine 状态与持久化观测都汇到 store.refresh()。
    _models.addListener(_onModelChanged);
    _models.start();
    _draft.addListener(_onDraftChanged);
    _subscription = _engine.statusStream.listen((EngineStatus status) {
      if (mounted) setState(() => _status = status);
    });
    unawaited(_bootstrapEngine());
    unawaited(_loadWorkspace());
    unawaited(_loadDeviceFacts());
    unawaited(_loadSessions());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final ChatController controller in _backgroundControllers.values) {
      controller.removeListener(_onBackgroundControllerChanged);
      controller.dispose();
    }
    _backgroundControllers.clear();
    _activeController?.removeListener(_onActiveControllerChanged);
    final EngineBridge engine = _engine;
    if (engine is PlatformEngineBridge) {
      unawaited(engine.reportTurnActive(false));
    }
    _workspaceSwitchBlockedNotifier.dispose();
    _sessionFilter.dispose();
    _subscription?.cancel();
    _models.removeListener(_onModelChanged);
    _models.dispose();
    _draft.removeListener(_onDraftChanged);
    _draft.dispose();
    _composerFocus.dispose();
    super.dispose();
  }

  void _onModelChanged() {
    if (mounted) setState(() {});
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
    // 回到前台补齐账号/BYOK 通道：仍只触发同一个 refresh；并触发一次权益重查。
    unawaited(_accountFacts.refreshPlan());
    unawaited(_models.refresh());
    final EngineStatus current = await _engine.refresh();
    final bool canAutoStart =
        current.state == EngineState.prepared ||
        (current.state == EngineState.stopped && current.autoStartAllowed);
    if (canAutoStart) await _engine.start();
  }

  Future<void> _loadWorkspace() async {
    final WorkspaceInfo? info = await _workspaceClient.fetchInfo();
    final String? path = info?.path ?? await _workspaceClient.fetchPath();
    List<String>? names;
    try {
      final WorkspaceListResult listed = await _workspaceClient.listWorkspaces();
      names = listed.items.map((WorkspaceOption option) => option.name).toList(growable: false);
    } on Object {
      // 读不到列表时保持 null：不把未知工作区误判成已移除。
    }
    if (mounted) {
      setState(() {
        _workspacePath = path;
        if (names != null) _workspaceNames = names;
      });
    }
  }

  List<(String, String)> get _workspaceChoices =>
      workspaceFilterChoices(_recentSessions, _workspaceNames);

  void _resetSessionFilter() {
    _sessionFilter.value = const SessionFilter();
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已清除筛选'), duration: Duration(seconds: 2)));
    }
  }

  bool get _workspaceSwitchBlocked =>
      _activeController?.turnActive == true ||
      _backgroundControllers.values.any((ChatController controller) => controller.turnActive);

  void _refreshWorkspaceSwitchBlocked() {
    final bool blocked = _workspaceSwitchBlocked;
    if (_workspaceSwitchBlockedNotifier.value != blocked) {
      _workspaceSwitchBlockedNotifier.value = blocked;
      final EngineBridge engine = _engine;
      if (engine is PlatformEngineBridge) {
        unawaited(engine.reportTurnActive(blocked));
      }
    }
  }

  void _onActiveControllerChanged() {
    _refreshWorkspaceSwitchBlocked();
  }

  void _setActiveController(ChatController? controller) {
    if (identical(_activeController, controller)) return;
    _activeController?.removeListener(_onActiveControllerChanged);
    _activeController = controller;
    _activeController?.addListener(_onActiveControllerChanged);
    _refreshWorkspaceSwitchBlocked();
  }

  void _adoptBackgroundController(ChatController controller) {
    _backgroundControllers[controller.session.id] = controller;
    controller.addListener(_onBackgroundControllerChanged);
    _refreshWorkspaceSwitchBlocked();
  }

  void _onBackgroundControllerChanged() {
    final List<String> finished = <String>[];
    for (final MapEntry<String, ChatController> entry in _backgroundControllers.entries) {
      if (!entry.value.turnActive) finished.add(entry.key);
    }
    for (final String id in finished) {
      final ChatController? controller = _backgroundControllers.remove(id);
      if (controller == null) continue;
      controller.removeListener(_onBackgroundControllerChanged);
      controller.dispose();
    }
    _refreshWorkspaceSwitchBlocked();
    if (finished.isEmpty) return;
    unawaited(_loadSessions());
    if (mounted) setState(() {});
  }

  ChatController? _takeBackgroundController(String sessionId) {
    final ChatController? existing = _backgroundControllers.remove(sessionId);
    if (existing != null) existing.removeListener(_onBackgroundControllerChanged);
    _refreshWorkspaceSwitchBlocked();
    return existing;
  }

  Future<void> _goStop() async {
    // 跳转前清掉工作区页的提示条，避免它跨页残留并盖住输入区。
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..clearSnackBars();
    final NavigatorState navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
    final String? runningId =
        _activeController?.session.id ??
        _backgroundControllers.values
            .cast<ChatController?>()
            .firstWhere((ChatController? c) => c?.turnActive == true, orElse: () => null)
            ?.session
            .id;
    if (runningId == null || !mounted) return;
    final SessionSummary? summary = _recentSessions.cast<SessionSummary?>().firstWhere(
      (SessionSummary? s) => s!.id == runningId,
      orElse: () => null,
    );
    if (summary != null) await _openSession(summary);
  }

  Future<void> _openWorkspaceSettings() async {
    final Map<String, int> counts = _workspaceCounts;
    final bool testClient = _workspaceClient.runtimeType != EngineWorkspaceClient;
    final EngineWorkspaceBrowser? browser = testClient ? null : EngineWorkspaceBrowser();
    final bool blocked = _workspaceSwitchBlocked;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => WorkspacePage(
          browser: browser,
          client: _workspaceClient,
          canSwitchWorkspace: () => !_workspaceSwitchBlocked,
          switchGuardListenable: _workspaceSwitchBlockedNotifier,
          onGoStop: blocked ? _goStop : null,
          sessionCounts: counts,
          onWorkspaceChanged: () async {
            await _loadWorkspace();
            final ChatController? controller = _activeController;
            if (controller != null) {
              await controller.detachForWorkspaceChange();
            }
          },
        ),
      ),
    );
    await browser?.close();
    await _loadWorkspace();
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
      final List<ChatSession> all = await _sessions.list(includeArchived: true);
      // 没有用户消息、没有内容的空会话（极早期强杀遗留）直接清掉，不算历史任务。
      for (final ChatSession session in all) {
        if (session.blocks.isEmpty) {
          // 零消息会话（含旧版本遗留的「新会话」）无条件清掉，抽屉里不留空条目。
          await _sessions.delete(session.id);
        }
      }
      if (!_prunedAttachments) {
        _prunedAttachments = true;
        // 附件清理口径：未被任何会话引用且超过 7 天的私有副本在冷启动时删除；
        // 归档会话仍计入引用，避免归档后被 prune 误删。
        final List<ChatSession> remaining = await _sessions.list(includeArchived: true);
        final Set<String> referenced = <String>{
          for (final ChatSession session in remaining)
            for (final ChatAttachment attachment in session.attachments)
              if (attachment.id.trim().isNotEmpty) attachment.id,
        };
        unawaited(const PlatformAttachmentPicker().prune(referenced));
      }
      final List<SessionSummary> sessions = await _sessions.recent(limit: 50);
      final List<ChatSession> archived = (await _sessions.list(includeArchived: true))
          .where((ChatSession session) => session.archived)
          .toList(growable: false);
      final Map<String, int> counts = <String, int>{};
      for (final ChatSession session in all) {
        final String? ws = session.workspace;
        if (ws == null || ws.isEmpty) continue;
        counts[ws] = (counts[ws] ?? 0) + 1;
      }
      if (mounted) {
        setState(() {
          _recentSessions = sessions;
          _archivedSessions = archived
              .map((ChatSession session) => session.toSummary())
              .toList(growable: false);
          _workspaceCounts = counts;
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _recentSessions = const <SessionSummary>[];
          _archivedSessions = const <SessionSummary>[];
        });
      }
    }
  }

  Future<void> _renameSession(String id, String title) async {
    await _sessions.rename(id, title);
    unawaited(_loadSessions());
  }

  Future<void> _setPinned(String id, bool pinned) async {
    await _sessions.setPinned(id, pinned);
    unawaited(_loadSessions());
  }

  Future<void> _archiveSession(String id) async {
    await _sessions.archive(id);
    unawaited(_loadSessions());
  }

  Future<void> _unarchiveSession(String id) async {
    await _sessions.unarchive(id);
    unawaited(_loadSessions());
  }

  Future<void> _deleteSession(String id) async {
    final ChatController? active = _activeController;
    if (active != null && active.session.id == id && active.turnActive) {
      await active.stop();
    }
    await _sessions.delete(id);
    final List<ChatSession> remaining = await _sessions.list(includeArchived: true);
    final Set<String> referenced = <String>{
      for (final ChatSession session in remaining)
        for (final ChatAttachment attachment in session.attachments)
          if (attachment.id.trim().isNotEmpty) attachment.id,
    };
    unawaited(const PlatformAttachmentPicker().prune(referenced));
    unawaited(_loadSessions());
  }

  Future<List<SessionSummary>> _searchSessions(String query) => _sessions.search(query);

  bool get _canSend => _status.canSend && _draft.text.trim().isNotEmpty;

  Future<void> _send() async {
    if (!_canSend) return;
    final String text = _draft.text.trim();
    // 会话归属 = 创建时固定：读取当前工作区名写入；读取失败写 null 不阻塞发送。
    String? workspaceName;
    try {
      final WorkspaceInfo? info = await _workspaceClient.fetchInfo().timeout(
        const Duration(milliseconds: 500),
      );
      workspaceName = info?.name;
    } on Object {
      workspaceName = null;
    }
    if (!mounted) return;
    final ChatSession session = _sessions.create(workspace: workspaceName);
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
    // 回退态创建的新会话：requested 仍记账号默认，显式标记 fallback，
    // 避免后续把它误认成「用户主动选择 BYOK」。
    session.turnModel = sessionTurnModelFor(_models.value);
    session.pendingInitialSend = TurnIntent(
      attemptId: 'att_${now.microsecondsSinceEpoch}',
      text: text,
    );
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
          modelStore: _models,
          onOpenModel: _openModel,
          onRelogin: _openModelSettings,
          onControllerReady: _setActiveController,
          onControllerBackground: _adoptBackgroundController,
          onNewSession: _focusComposer,
          workspaceClient: _workspaceClient,
        ),
      ),
    );
    _setActiveController(null);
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
    final ChatController? background = _takeBackgroundController(session.id);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ChatPage(
          session: background?.session ?? session,
          controller: background,
          repository: _sessions,
          engine: _engine,
          modelStore: _models,
          onOpenModel: _openModel,
          onRelogin: _openModelSettings,
          onControllerReady: _setActiveController,
          onControllerBackground: _adoptBackgroundController,
          onNewSession: _focusComposer,
          workspaceClient: _workspaceClient,
        ),
      ),
    );
    _setActiveController(null);
    unawaited(_loadSessions());
  }

  void _focusComposer() {
    _composerFocus.requestFocus();
  }

  Future<void> _openSettings() async {
    final Map<String, int> counts = _workspaceCounts;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => SettingsPage(
          engineBridge: widget.engineBridge,
          deviceCheckChannel: widget.deviceCheckChannel,
          byokChannel: widget.byokChannel,
          authBackend: widget.authBackend,
          sessionRepository: _sessions,
          modelStore: _models,
          workspaceClient: widget.workspaceClient,
          onWorkspaceChanged: _loadWorkspace,
          canSwitchWorkspace: () => !_workspaceSwitchBlocked,
          switchGuardListenable: _workspaceSwitchBlockedNotifier,
          onGoStop: _goStop,
          workspaceSessionCounts: counts,
        ),
      ),
    );
    unawaited(_loadWorkspace());
    unawaited(_loadSessions());
  }

  Future<void> _openModelSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ModelSettingsPage(
          engineBridge: widget.engineBridge,
          byokChannel: widget.byokChannel,
          authBackend: widget.authBackend,
          sessionRepository: _sessions,
          modelStore: _models,
        ),
      ),
    );
    unawaited(_models.refresh());
  }

  Future<String> _providerConfigPath() async {
    try {
      final AuthBackend backend = widget.authBackend ?? AuthChannel();
      return await backend.providerConfigPath();
    } on Object {
      return '';
    }
  }

  Future<AccountDefaultRecord?> _readAccountDefault() async {
    final String path = await _providerConfigPath();
    if (path.isEmpty) return null;
    return AccountDefaultStore(path).read();
  }

  /// 健康态下记录的账号默认（providerId 必须是 account:*，且模型不在 BYOK 列表里）。
  AccountDefaultRecord? _healthyAccountDefault(EffectiveModel effective, ByokStatus status) {
    final String provider = (effective.accountProviderId ?? '').trim();
    final String model = (effective.accountDefaultModelId ?? '').trim();
    if (!effective.accountSignedIn || provider.isEmpty || model.isEmpty) return null;
    if (!provider.startsWith('account:')) return null;
    if (status.modelIds.contains(model)) return null;
    return AccountDefaultRecord(providerId: provider, modelId: model);
  }

  Future<void> _openModel() async {
    final ByokChannel byok = widget.byokChannel ?? ByokChannel();
    ByokStatus status = ByokStatus.empty;
    try {
      status = await byok.status();
    } on Object {
      // 读不到自定义模型列表时仍可进管理页配置。
    }
    if (!mounted) return;
    final EffectiveModel effective = _models.value;
    final AccountDefaultRecord? saved = await _readAccountDefault();
    if (!mounted) return;
    final AccountDefaultRecord? healthy = _healthyAccountDefault(effective, status);
    final AccountDefaultRecord? accountDefault = saved ?? healthy;
    if (saved == null && healthy != null) {
      final String path = await _providerConfigPath();
      if (path.isNotEmpty) await AccountDefaultStore(path).write(healthy);
    }
    if (!mounted) return;
    await showModelPickerSheet(
      context,
      effective: effective,
      models: status.modelIds,
      accountModel: accountDefault?.modelId,
      accountLabel: effective.accountLabel,
      onSelectModel: (String model) => _selectModel(model, byok, status, accountDefault),
      onManage: () => unawaited(_openModelSettings()),
      onRestartEngine: () => _restartEngineForModelSwitch(),
      onRestoreAccount: () => _restoreAccountDefault(byok, status, accountDefault),
      canSwitchModel: () => !_workspaceSwitchBlocked,
      switchGuardListenable: _workspaceSwitchBlockedNotifier,
    );
  }

  /// 模型面板切换后重启引擎：对齐模型页「保存并生效」通道，下一回合采用新模型。
  Future<EngineStatus> _restartEngineForModelSwitch() async {
    final Future<EngineStatus> stopped = _engine.statusStream
        .firstWhere(
          (EngineStatus s) => s.state == EngineState.stopped || s.state == EngineState.failed,
        )
        .timeout(const Duration(seconds: 30), onTimeout: () => _engine.status);
    await _engine.stop();
    await stopped;
    final Future<EngineStatus> settle = _engine.statusStream
        .firstWhere(
          (EngineStatus s) =>
              s.state == EngineState.ready ||
              s.state == EngineState.failed ||
              s.state == EngineState.stopped,
        )
        .timeout(const Duration(seconds: 180));
    await _engine.start();
    final EngineStatus status = await settle;
    await _models.refresh();
    return status;
  }

  Future<void> _selectModel(
    String model,
    ByokChannel byok,
    ByokStatus status,
    AccountDefaultRecord? accountRecord,
  ) async {
    final EffectiveModel effective = _models.value;
    final bool accountSelected =
        model == (accountRecord?.modelId ?? effective.accountDefaultModelId) &&
        !status.modelIds.contains(model);
    try {
      if (accountSelected) {
        if (accountRecord != null) await _applyAccountDefaultSelection(accountRecord);
        await _sessions.saveModelObservation(null);
        await _models.refresh();
        return;
      }
      if (!status.modelIds.contains(model)) return;
      final String key = (await byok.loadKey()) ?? '';
      if (key.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('请先在「管理模型」里保存 API Key')));
        }
        return;
      }
      final ProviderProtocol protocol = status.apiType == ProviderProtocol.anthropic.wireName
          ? ProviderProtocol.anthropic
          : ProviderProtocol.openai;
      final String providerName = status.providerName ?? '';
      final String baseUrl = status.baseUrl ?? '';
      // 生效模型必须是所选 BYOK 模型（引擎重启后按 defaultModelSelection 执行）；
      // 账号默认可恢复性保存在 sidecar + 保留的账号 Provider 规则里，不占 defaultModelSelection。
      final String? accountDefaultModel = accountRecord?.modelId ?? effective.accountDefaultModelId;
      final String? accountProvider = accountRecord?.providerId ?? effective.accountProviderId;
      final bool keepAccountDefault =
          effective.accountSignedIn &&
          (accountDefaultModel ?? '').trim().isNotEmpty &&
          (accountProvider ?? '').trim().startsWith('account');
      Map<String, Object?> config = buildProviderConfig(
        draft: ProviderDraft(
          baseUrl: baseUrl,
          apiKey: key,
          modelIds: status.modelIds,
          protocol: protocol,
          providerName: providerName,
        ),
        defaultModelId: model,
      );
      // 保留账号 Provider 规则，避免写 BYOK 配置时把账号默认一起抹掉。
      final String configPath = await _providerConfigPath();
      if (configPath.isNotEmpty) {
        try {
          final File file = File(configPath);
          if (file.existsSync()) {
            final Object? existing = jsonDecode(file.readAsStringSync());
            if (existing is Map) {
              config = mergePreservedProviderRules(config, Map<String, Object?>.from(existing));
            }
          }
        } on Object {
          // 旧配置读不到时按新配置写入；账号默认仍由 sidecar 保留。
        }
      }
      // 记录账号默认（只记录健康态事实，脏状态不覆盖旧记录）。
      final String recordPath = configPath.isNotEmpty ? configPath : (await _providerConfigPath());
      if (recordPath.isNotEmpty) {
        final AccountDefaultRecord? toSave =
            accountRecord ??
            (keepAccountDefault
                ? AccountDefaultRecord(providerId: accountProvider!, modelId: accountDefaultModel!)
                : null);
        if (toSave != null) await AccountDefaultStore(recordPath).write(toSave);
      }
      await byok.writeConfig(encodeProviderConfig(config));
      final String providerId =
          status.providerId ?? deriveProviderId(providerName: providerName, baseUrl: baseUrl);
      await _sessions.saveModelObservation(
        ModelObservation(
          providerId: providerId,
          modelId: model,
          requestedProviderId: providerId,
          requestedModelId: model,
          selectionSource: ModelSelectionSource.userSelected,
          observedAt: DateTime.now(),
        ),
      );
      await _models.refresh();
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('切换模型失败：$error')));
      }
    }
  }

  /// 切回账号默认：恢复 provider_config 的 defaultModelSelection 并清 userSelected 观测。
  /// 返回 true 表示已恢复（需要重启引擎）；false 表示脏状态无记录，已打开模型页引导重新登录。
  Future<bool> _applyAccountDefaultSelection(AccountDefaultRecord record) async {
    final String configPath = await _providerConfigPath();
    if (configPath.isEmpty) return false;
    try {
      final File file = File(configPath);
      if (!file.existsSync()) return false;
      final Object? decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return false;
      final Map<String, Object?> config = Map<String, Object?>.from(decoded);
      final Object? inner = config['config'];
      if (inner is! Map) return false;
      final Map<String, Object?> innerConfig = Map<String, Object?>.from(inner);
      innerConfig['defaultModelSelection'] = <String, Object?>{
        'providerId': record.providerId,
        'modelId': record.modelId,
      };
      config['config'] = innerConfig;
      file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(config), flush: true);
      return true;
    } on Object {
      return false;
    }
  }

  Future<bool> _restoreAccountDefault(
    ByokChannel byok,
    ByokStatus status,
    AccountDefaultRecord? accountRecord,
  ) async {
    if (accountRecord == null) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('账号默认模型已被覆盖，请在模型页重新登录账号以恢复')));
        await _openModelSettings();
      }
      return false;
    }
    final bool applied = await _applyAccountDefaultSelection(accountRecord);
    if (!applied) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('未找到模型配置，请在模型页重新保存')));
        await _openModelSettings();
      }
      return false;
    }
    await _sessions.saveModelObservation(null);
    await _models.refresh();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      drawerEdgeDragWidth: 20,
      drawer: ZmoSessionDrawer(
        sessions: _recentSessions,
        archivedSessions: _archivedSessions,
        workspaceNames: _workspaceNames,
        filter: _sessionFilter.value,
        filterNotifier: _sessionFilter,
        workspaceChoices: _workspaceChoices,
        onResetFilter: _resetSessionFilter,
        freeSpaceLabel: formatSpaceBytes(_availableBytes),
        onNewSession: _focusComposer,
        onSettings: _openSettings,
        onSessionTap: _openSession,
        onRename: _renameSession,
        onSetPinned: _setPinned,
        onArchive: _archiveSession,
        onUnarchive: _unarchiveSession,
        onDelete: _deleteSession,
        onSearch: _searchSessions,
      ),
      appBar: ZmoTopBar(
        status: _status,
        onMenu: () => _scaffoldKey.currentState?.openDrawer(),
        onSettings: _openSettings,
        onEngineTap: () => showZmoEngineSheet(context, engine: _engine, initialStatus: _status),
      ),
      body: HomePage(
        status: _status,
        modelSummary: _models.value.chipLabel,
        modelFallbackNotice: _models.value.fallbackNotice,
        modelPlanStatus: _models.value.planStatus,
        workspacePath: _workspacePath,
        onOpenWorkspaceSettings: _openWorkspaceSettings,
        availableBytes: _availableBytes,
        sessions: _recentSessions,
        filter: _sessionFilter.value,
        filterNotifier: _sessionFilter,
        workspaceChoices: _workspaceChoices,
        onResetFilter: _resetSessionFilter,
        totalSessions: _recentSessions.length,
        draft: _draft,
        canSend: _canSend,
        onSend: _send,
        onStartEngine: () {
          unawaited(_engine.start());
        },
        onOpenEngine: () => showZmoEngineSheet(context, engine: _engine, initialStatus: _status),
        onOpenModel: _openModel,
        onRelogin: _openModelSettings,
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
