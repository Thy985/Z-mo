import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/model/effective_model.dart';
import '../../core/model/effective_model_store.dart';
import '../../core/model/model_observation.dart';
import '../../core/theme/zmo_tokens.dart';
import '../../ui/components/zmo_model_fallback.dart';

import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../engine/platform_engine_bridge.dart';
import '../session/session_repository.dart';
import 'account_display.dart';
import 'account_login_controller.dart';
import 'auth_channel.dart';
import 'byok_channel.dart';
import 'connection_tester.dart';
import 'provider_config.dart';
import 'provider_config_backup.dart';

/// 应用内模型配置（BYOK）：状态、表单、连接测试、保存并重启引擎。
///
/// Key 输入默认遮蔽；页面不打印、不回显 Key，原生侧加密后只存密文。
class ModelSettingsPage extends StatefulWidget {
  const ModelSettingsPage({
    super.key,
    this.engineBridge,
    this.byokChannel,
    this.connectionTester,
    this.authBackend,
    this.sessionRepository,
    required this.modelStore,
  });

  final EngineBridge? engineBridge;
  final ByokChannel? byokChannel;
  final ConnectionTester? connectionTester;

  /// 账号登录后端（测试注入点）；缺省用 `zmo/auth` 通道。
  final AuthBackend? authBackend;

  /// 全局最近实际模型的读取来源。
  final SessionRepository? sessionRepository;

  /// app 级生效模型：模型页只监听它，不再自己读账号/BYOK 做裁决。
  final EffectiveModelStore modelStore;

  @override
  State<ModelSettingsPage> createState() => _ModelSettingsPageState();
}

class _ModelSettingsPageState extends State<ModelSettingsPage> with WidgetsBindingObserver {
  late final EngineBridge _engine = widget.engineBridge ?? defaultEngineBridge;
  late final ByokChannel _byok = widget.byokChannel ?? ByokChannel();
  late final ConnectionTester _tester = widget.connectionTester ?? ConnectionTester();
  late final AuthBackend _authBackend = widget.authBackend ?? AuthChannel();

  final TextEditingController _baseUrl = TextEditingController();
  final TextEditingController _apiKey = TextEditingController();
  final TextEditingController _providerName = TextEditingController();
  final TextEditingController _modelInput = TextEditingController();

  final List<String> _models = <String>[];
  ProviderProtocol _protocol = ProviderProtocol.openai;
  String? _defaultModel;
  bool _prefilled = false;
  bool _obscure = true;
  bool _busy = false;
  ByokStatus _status = ByokStatus.empty;
  EngineViewStatus _engineStatus = const EngineViewStatus.loading();
  ProviderFormErrors? _errors;
  String? _notice;
  String? _noticeError;
  AccountLoginController? _account;
  AccountSnapshot _accountSnapshot = const AccountSnapshot();

  /// 账号卡的基础文案（不含回退说明）：回退消失后要能恢复。
  String? _accountBaseMessage;
  AuthStatus _authStatus = AuthStatus.idle;
  EffectiveModel get _effective => widget.modelStore.value;
  final GlobalKey _modelsKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _engineStatus = EngineViewStatus.of(_engine.status);
    _engine.statusStream.listen((EngineStatus status) {
      if (mounted) setState(() => _engineStatus = EngineViewStatus.of(status));
    });
    widget.modelStore.addListener(_onModelChanged);
    unawaited(widget.modelStore.refresh());
    unawaited(_loadStatus());
    unawaited(_initAccount());
  }

  void _onModelChanged() {
    ZmoFallbackNoticeDismissal.instance.syncStatus(_effective.planStatus);
    if (!mounted) return;
    setState(_syncAccountCardMessage);
  }

  /// 账号卡文案跟随当前裁决：回退时说明回退，回退清除后恢复账号身份文案。
  void _syncAccountCardMessage() {
    if (_accountSnapshot.phase != AccountPhase.success) return;
    final String? note = widget.modelStore.value.fallback
        ? widget.modelStore.value.accountNote
        : null;
    final String? message = note ?? _accountBaseMessage;
    if (message == null || message == _accountSnapshot.message) return;
    _accountSnapshot = AccountSnapshot(
      phase: AccountPhase.success,
      message: message,
      accountLabel: _accountSnapshot.accountLabel,
    );
  }

  /// 回到前台时补做「登录成功但当时在后台」欠下的引擎重启。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final AccountLoginController? account = _account;
    if (account != null) unawaited(account.onAppResumed());
  }

  /// 是否在前台；拿不到生命周期时按前台处理。
  bool _isAppInForeground() {
    final AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  /// ZCode 账号卡片：状态机与备份都在 Dart 侧，原生只跑登录进程。
  /// 用户在模型页显式保存 BYOK：记录选择来源，清除回退提示。
  /// 记录用户显式选择 BYOK。
  ///
  /// provider/model 直接取本次保存写入的值，不依赖 `_loadStatus()`：
  /// 首次配置前状态为空、账号切 BYOK 时还是旧账号值，读取失败更会写错事实。
  Future<void> _recordUserByokSelection({
    required String providerId,
    required String modelId,
  }) async {
    final SessionRepository? repository = widget.sessionRepository;
    if (repository == null) return;
    final String savedProvider = providerId.trim();
    final String savedModel = modelId.trim();
    if (savedProvider.isEmpty || savedModel.isEmpty) return;
    await repository.saveModelObservation(
      ModelObservation(
        providerId: savedProvider,
        modelId: savedModel,
        requestedProviderId: savedProvider,
        requestedModelId: savedModel,
        selectionSource: ModelSelectionSource.userSelected,
        observedAt: DateTime.now(),
      ),
    );
    await widget.modelStore.refresh();
  }

  /// 账号默认重新生效（登录/回到账号 Provider）：清掉「用户选了 BYOK」的旧事实，
  /// 让回退提示按账号是否真正生效重新裁决。
  Future<void> _clearUserByokSelectionIfAccountDefault(AuthStatus status) async {
    if (!status.signedIn || !status.accountActive) return;
    final SessionRepository? repository = widget.sessionRepository;
    if (repository == null) return;
    final ModelObservation? current = await repository.lastModel();
    if (current?.selectionSource != ModelSelectionSource.userSelected) return;
    await repository.saveModelObservation(null);
    await widget.modelStore.refresh();
  }

  Future<void> _initAccount() async {
    try {
      final AuthStatus status = await _authBackend.status();
      unawaited(_clearUserByokSelectionIfAccountDefault(status));
      final String path = await _authBackend.providerConfigPath();
      if (path.isEmpty) throw StateError('未拿到 provider_config.json 路径');
      // 账号默认模型：优先原生读 provider_config；读不到再退回 BYOK 摘要（只读，不写）。
      String? model = status.defaultModelId;
      if (model == null && status.signedIn) {
        try {
          model = (await _byok.status()).defaultModelId;
        } on Object {
          model = null;
        }
      }
      final AccountDisplay display = AccountDisplay.from(status, fallbackModelId: model);
      final AccountLoginController controller = AccountLoginController(
        backend: _authBackend,
        backup: ProviderConfigBackup(configFile: File(path)),
        restartEngine: _restartEngine,
        readDefaultModelId: _readDefaultModelId,
        openBrowser: _authBackend.openBrowser,
        isAppInForeground: _isAppInForeground,
        // 已登录时进入页面：重新登录失败/取消要回到这个身份。
        initialAccountLabel: display.signedIn ? display.label : null,
      );
      controller.addListener(() {
        if (!mounted) return;
        final AccountSnapshot next = controller.snapshot;
        final bool settled =
            next.phase == AccountPhase.success || next.phase == AccountPhase.restartPending;
        final bool wasSettled =
            _accountSnapshot.phase == AccountPhase.success ||
            _accountSnapshot.phase == AccountPhase.restartPending;
        setState(() => _accountSnapshot = next);
        // 登录成功（含回到前台补重启）后刷新账号身份与配置摘要。
        if (settled && !wasSettled) {
          unawaited(_refreshAuthStatus());
          unawaited(_loadStatus());
        }
      });
      controller.attach();
      if (!mounted) {
        controller.dispose();
        return;
      }
      setState(() {
        _authStatus = status;
        _account = controller;
        if (display.signedIn) {
          _accountBaseMessage = display.cardMessage;
          _accountSnapshot = AccountSnapshot(
            phase: AccountPhase.success,
            message: _effective.fallback
                ? (_effective.accountNote ?? display.cardMessage)
                : display.cardMessage,
            accountLabel: display.label,
          );
        } else if (display.readFailed) {
          // 凭据存在但读不出来：显示失败原因，不能当成未登录。
          _accountSnapshot = AccountSnapshot(
            phase: AccountPhase.failed,
            message: display.cardMessage,
          );
        }
        if (display.accountActive) _defaultModel = null;
      });
    } on Object catch (error) {
      if (mounted) {
        setState(
          () => _accountSnapshot = AccountSnapshot(
            phase: AccountPhase.failed,
            message: '账号通道不可用：$error',
          ),
        );
      }
    }
  }

  /// 重启后读默认模型：优先原生读 provider_config 的 defaultModelSelection，再退回 BYOK。
  Future<String?> _readDefaultModelId() async {
    try {
      final AuthStatus status = await _authBackend.status();
      unawaited(_clearUserByokSelectionIfAccountDefault(status));
      if ((status.defaultModelId ?? '').isNotEmpty) return status.defaultModelId;
    } on Object {
      // 原生通道不可用时继续走 BYOK 摘要。
    }
    try {
      return (await _byok.status()).defaultModelId;
    } on Object {
      return null;
    }
  }

  /// 登录成功后刷新账号身份/默认模型；失败保留上一次可用的状态。
  Future<void> _refreshAuthStatus() async {
    try {
      final AuthStatus status = await _authBackend.status();
      if (!mounted) return;
      setState(() {
        _authStatus = status;
        if (status.accountActive) _defaultModel = null;
      });
    } on Object {
      // 保留上一次可用的账号状态。
    }
  }

  /// 重启引擎并等终态（ready / failed / stopped）。
  ///
  /// 先等「停止」落地再启动：stopped 也是终端态，避免把停止事件误判成启动结果。
  /// 应用在后台时原生会拒绝启动前台服务，这里如实返回 stopped 与原因。
  Future<EngineStatus> _restartEngine() async {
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
    return settle;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.modelStore.removeListener(_onModelChanged);
    _account?.dispose();
    _baseUrl.dispose();
    _apiKey.dispose();
    _providerName.dispose();
    _modelInput.dispose();
    super.dispose();
  }

  /// 「切换模型」：滚动到 BYOK 模型列表，不另开页面（这里就是模型页）。
  Future<void> _scrollToModels() async {
    final BuildContext? target = _modelsKey.currentContext;
    if (target == null) return;
    await Scrollable.ensureVisible(
      target,
      duration: const Duration(milliseconds: 250),
      alignment: 0.15,
    );
  }

  Future<void> _loadStatus() async {
    try {
      final ByokStatus status = await _byok.status();
      await widget.modelStore.refresh();
      if (!mounted) return;
      final EffectiveModel effective = widget.modelStore.value;
      final ProviderPrefill prefill = prefillFromSaved(
        baseUrl: status.baseUrl,
        providerName: status.providerName,
        modelIds: status.modelIds,
        apiType: status.apiType,
        defaultModelId: status.defaultModelId,
      );
      setState(() {
        _status = status;
        if (!_prefilled && status.configured) {
          _prefilled = true;
          if (_baseUrl.text.isEmpty) _baseUrl.text = prefill.baseUrl;
          if (_providerName.text.isEmpty) {
            _providerName.text = prefill.providerName;
          }
          if (_models.isEmpty) _models.addAll(prefill.models);
          _protocol = prefill.protocol;
          // 账号生效时不能把 BYOK 的第一个模型标成默认（默认以 provider_config 为准）。
          _defaultModel = _authStatus.accountActive ? null : prefill.defaultModelId;
        }
        // 账号未生效、实际跑在 BYOK：默认标记必须跟实际模型走，不能挂账号的 GLM。
        final String? actual = effective.modelId;
        if (effective.source == ModelSource.byok && actual != null && _models.contains(actual)) {
          _defaultModel = actual;
        }
        _syncAccountCardMessage();
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _noticeError = '读取当前配置失败：$error');
    }
  }

  ProviderDraft get _draft => ProviderDraft(
    baseUrl: _baseUrl.text,
    apiKey: _apiKey.text,
    modelIds: _models,
    protocol: _protocol,
    providerName: _providerName.text,
  );

  String? _resolveKeyForTest() {
    final String typed = _apiKey.text.trim();
    if (typed.isNotEmpty) return typed;
    return null;
  }

  void _addModel() {
    final String id = _modelInput.text.trim();
    if (id.isEmpty) return;
    if (_models.contains(id)) {
      _modelInput.clear();
      return;
    }
    setState(() {
      _models.add(id);
      _defaultModel ??= id;
      _modelInput.clear();
      _errors = validateDraft(_draft, hasSavedKey: _status.hasKey);
    });
  }

  Future<void> _testConnection() async {
    final ProviderFormErrors errors = validateDraft(_draft, hasSavedKey: _status.hasKey);
    setState(() {
      _errors = errors;
      _notice = null;
      _noticeError = null;
    });
    String? key = _resolveKeyForTest();
    if (key == null && _status.hasKey) key = await _byok.loadKey();
    if (key == null || key.isEmpty) {
      setState(() => _noticeError = '请先填写 API Key（或先保存一次）');
      return;
    }
    if (errors.baseUrl != null || errors.models != null) return;

    setState(() => _busy = true);
    final ConnectionTestResult result = await _tester.test(
      baseUrl: _baseUrl.text.trim(),
      apiKey: key,
      protocol: _protocol,
      modelId: _models.first,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (result.ok) {
        _notice =
            '连接成功：${result.stage} · HTTP ${result.statusCode ?? '-'} · ${result.elapsed.inMilliseconds} ms';
        _noticeError = null;
      } else {
        _notice = null;
        _noticeError =
            '连接失败：${result.stage} · ${result.elapsed.inMilliseconds} ms · ${result.message}';
      }
    });
  }

  Future<void> _saveAndRestart() async {
    final ProviderFormErrors errors = validateDraft(_draft, hasSavedKey: _status.hasKey);
    if (!errors.isEmpty) {
      setState(() {
        _errors = errors;
        _notice = null;
        _noticeError = '请先修正表单里的错误';
      });
      return;
    }
    setState(() {
      _busy = true;
      _errors = null;
      _notice = null;
      _noticeError = null;
    });
    try {
      String key = _apiKey.text.trim();
      if (key.isNotEmpty) {
        await _byok.saveKey(key);
      } else {
        key = (await _byok.loadKey()) ?? '';
      }
      if (key.isEmpty) throw StateError('没有可用的 API Key');
      final Map<String, Object?> config = buildProviderConfig(
        draft: ProviderDraft(
          baseUrl: _baseUrl.text,
          apiKey: key,
          modelIds: _models,
          protocol: _protocol,
          providerName: _providerName.text,
        ),
        defaultModelId: _defaultModel,
      );
      final ByokWriteResult saved = await _byok.writeConfig(encodeProviderConfig(config));
      // 本次保存实际写入的 provider/model：记录选择来源时只认这份事实。
      final List<String> savedModels = _models;
      final String savedProviderId = deriveProviderId(
        providerName: _providerName.text,
        baseUrl: _baseUrl.text,
      );
      final String savedModelId = _defaultModel != null && savedModels.contains(_defaultModel)
          ? _defaultModel!
          : savedModels.first;
      final String cleanup = externalCleanupNote(
        existed: saved.externalExisted,
        removed: saved.externalRemoved,
      );
      if (!mounted) return;
      // 配置已落盘：Key 输入框清空，避免明文长期停留在界面上。
      setState(() => _apiKey.clear());
      setState(() => _notice = '已写入 ${saved.path}，正在重启引擎…');

      final EngineStatus result = await _restartEngine();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = _status.copyWith(
          configured: true,
          hasKey: true,
          externalImport: saved.externalRemoved ? false : _status.externalImport,
        );
        if (result.state == EngineState.ready) {
          _notice = '已保存并生效：${_models.length} 个模型（默认 $_defaultModel），引擎已就绪$cleanup';
          _noticeError = null;
          // 记为「用户主动选择 BYOK」，回退提示应消失；provider/model 用本次保存值。
          unawaited(_recordUserByokSelection(providerId: savedProviderId, modelId: savedModelId));
        } else {
          _notice = null;
          _noticeError = '已保存，但重启引擎失败：${result.detail.isEmpty ? '未知错误' : result.detail}$cleanup';
        }
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = null;
        _noticeError = '保存失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('模型设置')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          children: <Widget>[
            _AccountCard(
              snapshot: _accountSnapshot,
              accountLabel: _authStatus.accountLabel,
              onLogin: _account?.login,
              onRetryRestart: _account?.retryRestart,
              onRefreshAuth: _account?.refreshAuthorization,
              onCancel: _accountSnapshot.canCancel ? _account?.cancel : null,
            ),
            const SizedBox(height: 16),
            _StatusCard(status: _status, engine: _engineStatus, effective: _effective),
            if (_effective.fallbackNotice != null)
              ListenableBuilder(
                listenable: ZmoFallbackNoticeDismissal.instance,
                builder: (BuildContext context, Widget? _) {
                  if (!ZmoFallbackNoticeDismissal.instance.shouldShow(_effective.planStatus)) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: ZmoModelFallbackNotice(
                      key: const Key('model-fallback'),
                      text: _effective.fallbackNotice!,
                      planStatus: _effective.planStatus,
                      onSwitch: _scrollToModels,
                      onRelogin: _account?.login,
                      switchKey: const Key('model-switch'),
                      reloginKey: const Key('model-relogin'),
                      closeKey: const Key('model-fallback-close'),
                    ),
                  );
                },
              ),
            const SizedBox(height: 20),
            TextField(
              controller: _baseUrl,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Base URL',
                hintText: 'https://example.com/v1',
                errorText: _errors?.baseUrl,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _apiKey,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'API Key',
                hintText: _status.hasKey ? '已保存，留空则沿用' : 'sk-...',
                errorText: _errors?.apiKey,
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  tooltip: _obscure ? '显示' : '隐藏',
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _providerName,
              decoration: const InputDecoration(labelText: '供应商名称（可选）', hintText: '留空则用域名生成'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<ProviderProtocol>(
              initialValue: _protocol,
              decoration: const InputDecoration(labelText: '协议类型'),
              items: <DropdownMenuItem<ProviderProtocol>>[
                for (final ProviderProtocol protocol in ProviderProtocol.values)
                  DropdownMenuItem<ProviderProtocol>(value: protocol, child: Text(protocol.label)),
              ],
              onChanged: (ProviderProtocol? value) {
                if (value != null) setState(() => _protocol = value);
              },
            ),
            const SizedBox(height: 16),
            Text('模型 ID', key: _modelsKey, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _modelInput,
                    autocorrect: false,
                    decoration: InputDecoration(
                      hintText: '例如 Hy4.1-flash',
                      errorText: _errors?.models,
                    ),
                    onSubmitted: (_) => _addModel(),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(onPressed: _addModel, child: const Text('添加')),
              ],
            ),
            if (_models.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              for (final String model in _models)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: IconButton(
                    tooltip: '设为默认',
                    onPressed: () => setState(() => _defaultModel = model),
                    icon: Icon(
                      _defaultModel == model
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 20,
                    ),
                  ),
                  title: Text(model),
                  subtitle: _defaultModel == model ? const Text('默认模型') : null,
                  trailing: IconButton(
                    tooltip: '删除',
                    onPressed: () => setState(() {
                      _models.remove(model);
                      if (_defaultModel == model) {
                        _defaultModel = _models.isEmpty ? null : _models.first;
                      }
                    }),
                    icon: const Icon(Icons.delete_outline, size: 20),
                  ),
                ),
            ],
            const SizedBox(height: 20),
            if (_notice != null)
              Text(_notice!, style: theme.textTheme.bodySmall)
            else if (_noticeError != null)
              Text(
                _noticeError!,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _testConnection,
              icon: const Icon(Icons.wifi_tethering, size: 18),
              label: const Text('测试连接'),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy ? null : _saveAndRestart,
              child: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('保存并生效'),
            ),
            const SizedBox(height: 12),
            Text(
              '保存后会自动重启引擎；Key 由 Android Keystore 加密保存，但 provider_config.json 是引擎要求的明文配置。',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
            ),
          ],
        ),
      ),
    );
  }
}

class _WhyAccountDisclosure extends StatefulWidget {
  const _WhyAccountDisclosure({required this.effective});

  final EffectiveModel effective;

  @override
  State<_WhyAccountDisclosure> createState() => _WhyAccountDisclosureState();
}

class _WhyAccountDisclosureState extends State<_WhyAccountDisclosure> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final EffectiveModel effective = widget.effective;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        InkWell(
          key: const Key('model-why-account'),
          onTap: () => setState(() => _open = !_open),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: <Widget>[
                Text(
                  '为什么没走账号套餐？',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
                ),
                const Spacer(),
                Icon(
                  _open ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: theme.hintColor,
                ),
              ],
            ),
          ),
        ),
        if (_open) ...<Widget>[
          Text(effective.configTitle, style: theme.textTheme.bodySmall),
          Text(effective.defaultLine, style: theme.textTheme.bodySmall),
          Text(effective.currentLine, style: theme.textTheme.bodySmall),
        ],
      ],
    );
  }
}

/// 引擎状态的只读投影，避免页面直接依赖 EngineStatus 的空值。
class EngineViewStatus {
  const EngineViewStatus({required this.label, required this.detail, this.busy = false});

  const EngineViewStatus.loading() : label = '读取中…', detail = '', busy = true;

  factory EngineViewStatus.of(EngineStatus status) => EngineViewStatus(
    label: switch (status.state) {
      EngineState.notInstalled => '引擎未准备',
      EngineState.installing => '引擎准备中',
      EngineState.prepared => '运行时已就绪',
      EngineState.starting => '引擎启动中',
      EngineState.ready => '引擎运行中',
      EngineState.stopping => '引擎停止中',
      EngineState.stopped => '引擎已停止',
      EngineState.failed => '引擎异常',
    },
    detail: isTechnicalEngineDetail(status.detail)
        ? (status.reasonCode == null ? '' : status.reasonCode!)
        : (status.reasonCode == null ? status.detail : '${status.detail}（${status.reasonCode}）'),
    busy: status.state.isBusy,
  );

  final String label;
  final String detail;
  final bool busy;
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.snapshot,
    required this.accountLabel,
    required this.onLogin,
    required this.onRetryRestart,
    required this.onRefreshAuth,
    required this.onCancel,
  });

  final AccountSnapshot snapshot;
  final String? accountLabel;
  final Future<void> Function()? onLogin;
  final Future<void> Function()? onRetryRestart;

  /// 重新获取授权链接：作废旧 flow 后重跑登录，不能重开旧 URL。
  final Future<void> Function()? onRefreshAuth;
  final Future<void> Function()? onCancel;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool loggedIn =
        snapshot.signedIn || (snapshot.phase == AccountPhase.idle && accountLabel != null);
    final String status = switch (snapshot.phase) {
      AccountPhase.idle =>
        loggedIn
            ? (snapshot.message.isEmpty
                  ? '已登录（${snapshot.accountLabel ?? accountLabel}）'
                  : snapshot.message)
            : '未登录（可登录 Z-mo 账号，默认使用账号模型）',
      AccountPhase.starting => '正在启动登录…',
      AccountPhase.waitingAuth => snapshot.message.isEmpty ? '等待浏览器授权…' : snapshot.message,
      AccountPhase.restarting => snapshot.message.isEmpty ? '正在重启引擎…' : snapshot.message,
      AccountPhase.restartPending =>
        snapshot.message.isEmpty ? '登录成功，返回应用后自动重启引擎' : snapshot.message,
      AccountPhase.success => snapshot.message.isEmpty ? '已登录' : snapshot.message,
      AccountPhase.restartFailed => snapshot.message.isEmpty ? '登录成功，但引擎重启失败' : snapshot.message,
      AccountPhase.failed => snapshot.message.isEmpty ? '登录失败' : snapshot.message,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  loggedIn ? Icons.verified_user_outlined : Icons.person_outline,
                  size: 18,
                  color: loggedIn ? ZmoTokens.of(context).success : theme.hintColor,
                ),
                const SizedBox(width: 8),
                Text('Z-mo 账号', style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              status,
              style: theme.textTheme.bodySmall?.copyWith(
                color:
                    snapshot.phase == AccountPhase.failed ||
                        snapshot.phase == AccountPhase.restartFailed
                    ? theme.colorScheme.error
                    : null,
              ),
            ),
            if (snapshot.authorizeUrl != null && snapshot.phase == AccountPhase.waitingAuth)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '若浏览器没自动打开或链接已过期，点「重新获取授权链接」。',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: <Widget>[
                if (onLogin != null && !snapshot.busy)
                  OutlinedButton.icon(
                    onPressed: () => onLogin!.call(),
                    icon: const Icon(Icons.login, size: 18),
                    label: Text(loggedIn ? '重新登录' : '登录'),
                  ),
                if (onRetryRestart != null && snapshot.canRetryRestart)
                  FilledButton.icon(
                    onPressed: () => onRetryRestart!.call(),
                    icon: const Icon(Icons.restart_alt, size: 18),
                    label: const Text('重启引擎'),
                  ),
                if (onCancel != null)
                  TextButton(onPressed: () => onCancel!.call(), child: const Text('取消')),
                if (onRefreshAuth != null && snapshot.phase == AccountPhase.waitingAuth)
                  TextButton(onPressed: () => onRefreshAuth!.call(), child: const Text('重新获取授权链接')),
              ],
            ),
            const SizedBox(height: 4),
            Text('重新登录会重启引擎。', style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor)),
          ],
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status, required this.engine, required this.effective});

  final ByokStatus status;
  final EngineViewStatus engine;
  final EffectiveModel effective;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool configured = (effective.modelId ?? '').trim().isNotEmpty;
    final String models = status.modelIds.isEmpty ? '—' : status.modelIds.join('、');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  configured ? Icons.check_circle_outline : Icons.info_outline,
                  size: 18,
                  color: configured ? ZmoTokens.of(context).success : theme.hintColor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    effective.currentLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${effective.source == ModelSource.account ? '自定义模型' : '模型'}：$models',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: theme.textTheme.bodySmall,
            ),
            _WhyAccountDisclosure(effective: effective),
            const SizedBox(height: 6),
            Text(
              engine.busy ? '${engine.label}…' : engine.label,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
            ),
            if (engine.detail.isNotEmpty)
              Text(
                engine.detail,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
              ),
            if (status.externalImport) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '检测到 /sdcard 导入的配置：应用内保存后会覆盖它，之后启动不再用外部文件（adb 导入仍可作兜底）。',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

extension on ByokStatus {
  /// 保存成功后的本地乐观更新：不必等下一次 status 读取。
  ByokStatus copyWith({bool? configured, bool? hasKey, bool? externalImport}) => ByokStatus(
    configured: configured ?? this.configured,
    hasKey: hasKey ?? this.hasKey,
    externalImport: externalImport ?? this.externalImport,
    providerId: providerId,
    providerName: providerName,
    baseUrl: baseUrl,
    apiType: apiType,
    modelIds: modelIds,
    defaultModelId: defaultModelId,
    path: path,
  );
}
