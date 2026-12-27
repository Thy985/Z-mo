import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../engine/engine_bridge.dart';
import '../../engine/platform_engine_bridge.dart';
import 'byok_channel.dart';
import 'connection_tester.dart';
import 'provider_config.dart';

/// 应用内模型配置（BYOK）：状态、表单、连接测试、保存并重启引擎。
///
/// Key 输入默认遮蔽；页面不打印、不回显 Key，原生侧加密后只存密文。
class ModelSettingsPage extends StatefulWidget {
  const ModelSettingsPage({super.key, this.engineBridge, this.byokChannel, this.connectionTester});

  final EngineBridge? engineBridge;
  final ByokChannel? byokChannel;
  final ConnectionTester? connectionTester;

  @override
  State<ModelSettingsPage> createState() => _ModelSettingsPageState();
}

class _ModelSettingsPageState extends State<ModelSettingsPage> {
  late final EngineBridge _engine = widget.engineBridge ?? defaultEngineBridge;
  late final ByokChannel _byok = widget.byokChannel ?? ByokChannel();
  late final ConnectionTester _tester = widget.connectionTester ?? ConnectionTester();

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

  @override
  void initState() {
    super.initState();
    _engineStatus = EngineViewStatus.of(_engine.status);
    _engine.statusStream.listen((EngineStatus status) {
      if (mounted) setState(() => _engineStatus = EngineViewStatus.of(status));
    });
    unawaited(_loadStatus());
  }

  @override
  void dispose() {
    _baseUrl.dispose();
    _apiKey.dispose();
    _providerName.dispose();
    _modelInput.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    try {
      final ByokStatus status = await _byok.status();
      if (!mounted) return;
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
          if (_providerName.text.isEmpty) _providerName.text = prefill.providerName;
          if (_models.isEmpty) _models.addAll(prefill.models);
          _protocol = prefill.protocol;
          _defaultModel = prefill.defaultModelId;
        }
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
      final String cleanup = externalCleanupNote(
        existed: saved.externalExisted,
        removed: saved.externalRemoved,
      );
      if (!mounted) return;
      // 配置已落盘：Key 输入框清空，避免明文长期停留在界面上。
      setState(() => _apiKey.clear());
      setState(() => _notice = '已写入 ${saved.path}，正在重启引擎…');

      final Future<EngineStatus> settle = _engine.statusStream
          .firstWhere(
            (EngineStatus s) => s.state == EngineState.ready || s.state == EngineState.failed,
          )
          .timeout(const Duration(seconds: 180));
      await _engine.stop();
      await _engine.start();
      final EngineStatus result = await settle;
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
          unawaited(_loadStatus());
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
            _StatusCard(status: _status, engine: _engineStatus),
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
            Text('模型 ID', style: theme.textTheme.titleSmall),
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
              Text(
                '点左侧圆点切换默认模型',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
              ),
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

/// 引擎状态的只读投影，避免页面直接依赖 EngineStatus 的空值。
class EngineViewStatus {
  const EngineViewStatus({required this.label, required this.detail, this.busy = false});

  const EngineViewStatus.loading() : label = '读取中…', detail = '', busy = true;

  factory EngineViewStatus.of(EngineStatus status) => EngineViewStatus(
    label: switch (status.state) {
      EngineState.notInstalled => '引擎未安装',
      EngineState.installing => '引擎安装中',
      EngineState.starting => '引擎启动中',
      EngineState.ready => '引擎已就绪',
      EngineState.failed => '引擎启动失败',
    },
    detail: status.detail,
    busy: status.state == EngineState.installing || status.state == EngineState.starting,
  );

  final String label;
  final String detail;
  final bool busy;
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status, required this.engine});

  final ByokStatus status;
  final EngineViewStatus engine;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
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
                  status.configured ? Icons.check_circle_outline : Icons.info_outline,
                  size: 18,
                  color: status.configured ? Colors.green : theme.hintColor,
                ),
                const SizedBox(width: 8),
                Text(
                  status.configured ? '模型配置：已配置' : '模型配置：未配置',
                  style: theme.textTheme.titleSmall,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text('供应商：${status.providerName ?? '—'}', style: theme.textTheme.bodySmall),
            Text('模型：$models', style: theme.textTheme.bodySmall),
            if (status.defaultModelId != null)
              Text('默认：${status.defaultModelId}', style: theme.textTheme.bodySmall),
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
