import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/config/app_config.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/l2_rpc_client.dart';
import '../../engine/platform_engine_bridge.dart';

/// 最小会话验证页（E4）：连 Core 的 `/ws?token=`，走 v4 命令创建一个会话并展示引擎回帧。
///
/// 这不是产品级聊天界面：输入框 + 消息流 + 协议日志，用来证明「真机创建会话并收到回帧」。
class ConversationProbePage extends StatefulWidget {
  const ConversationProbePage({super.key, required this.status, this.connectionClient});

  final EngineStatus status;

  /// 测试注入点；缺省读原生 `connection` 方法。
  final EngineConnectionClient? connectionClient;

  @override
  State<ConversationProbePage> createState() => _ConversationProbePageState();
}

class _MessageRow {
  _MessageRow({required this.rowId, required this.kind, required this.text});

  final int rowId;
  final String kind;
  String text;
}

class _ConversationProbePageState extends State<ConversationProbePage> {
  final TextEditingController _input = TextEditingController();
  final List<_MessageRow> _rows = <_MessageRow>[];
  final List<String> _log = <String>[];
  final ScrollController _logScroll = ScrollController();
  final ScrollController _rowScroll = ScrollController();

  L2RpcClient? _client;
  EngineConnection? _connection;
  String? _projectId;
  String? _sessionId;
  String _state = '未连接';
  bool _busy = false;
  String? _lastError;

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  @override
  void dispose() {
    unawaited(_client?.close());
    _input.dispose();
    _logScroll.dispose();
    _rowScroll.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (widget.status.state != EngineState.ready) {
      setState(() => _state = '引擎未就绪（${widget.status.detail}）');
      return;
    }
    setState(() {
      _busy = true;
      _lastError = null;
      _state = '读取连接信息…';
    });
    try {
      final EngineConnection connection =
          await (widget.connectionClient ?? const EngineConnectionClient()).fetch();
      _connection = connection;
      _appendLog('连接信息: ws://${connection.host}:${connection.port}/ws');
      _appendLog('workspace: ${connection.workspacePath}');

      final L2RpcClient client = L2RpcClient(
        host: connection.host,
        port: connection.port,
        token: connection.token,
        onLog: _appendLog,
        onFrame: _onFrame,
      );
      _client = client;
      setState(() => _state = '连接中…');
      await client.connect();
      final Map<String, Object?> hello = await client.helloConversation();
      _appendLog('hello: connectionId=${hello['connectionId']} clientMode=${hello['clientMode']}');
      await client.initializeConversation(appVersion: AppConfig.appVersion);
      _appendLog('clientHello 已绑定: ${client.clientId}');
      // 远端客户端必须先有项目，否则 createSession 会被 project.remote-project-required 拒绝。
      final String projectId = await client.ensureProject(connection.workspacePath);
      _projectId = projectId;
      _appendLog('projectId: $projectId');
      await client.listenConversationFrames(
        workspacePath: connection.workspacePath,
        workspaceIdentity: projectId,
      );
      setState(() => _state = '已连接');
    } on Object catch (error) {
      setState(() {
        _state = '连接失败';
        _lastError = '$error';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createSession() async {
    final L2RpcClient? client = _client;
    final EngineConnection? connection = _connection;
    final String? projectId = _projectId;
    if (client == null || connection == null || projectId == null) return;
    setState(() {
      _busy = true;
      _lastError = null;
    });
    try {
      final String sessionId = client.newSessionId();
      _sessionId = sessionId;
      _appendLog('创建会话 $sessionId');
      final Map<String, Object?> ack = await client.sendCommand(
        workspacePath: connection.workspacePath,
        workspaceIdentity: projectId,
        projectId: projectId,
        envelope: client.createSessionEnvelope(
          sessionId: sessionId,
          workspaceId: projectId,
          cwd: connection.workspacePath,
        ),
      );
      _appendLog('createSession ACK: ${_ackSummary(ack)}');
      final Map<String, Object?> subscribe = await client.subscribeConversation(
        workspacePath: connection.workspacePath,
        workspaceIdentity: projectId,
        projectId: projectId,
        sessionId: sessionId,
      );
      final Object? ackBody = subscribe['ack'];
      final String subscriptionId = ackBody is Map ? '${ackBody['subscriptionId']}' : '';
      _appendLog('subscribe ACK: ${ackBody is Map ? ackBody['mode'] : '?'} sub=$subscriptionId');
      setState(() => _state = '会话已创建');
    } on Object catch (error) {
      setState(() => _lastError = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendText() async {
    final L2RpcClient? client = _client;
    final EngineConnection? connection = _connection;
    final String? projectId = _projectId;
    final String? sessionId = _sessionId;
    final String text = _input.text.trim();
    if (client == null || connection == null || projectId == null || sessionId == null) return;
    if (text.isEmpty) return;
    setState(() {
      _busy = true;
      _lastError = null;
    });
    try {
      _input.clear();
      final Map<String, Object?> ack = await client.sendCommand(
        workspacePath: connection.workspacePath,
        workspaceIdentity: projectId,
        projectId: projectId,
        envelope: client.sendTextEnvelope(sessionId: sessionId, text: text),
      );
      _appendLog('sendText ACK: ${_ackSummary(ack)}');
    } on Object catch (error) {
      setState(() => _lastError = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    final L2RpcClient? client = _client;
    final EngineConnection? connection = _connection;
    final String? projectId = _projectId;
    final String? sessionId = _sessionId;
    if (client == null || connection == null || projectId == null || sessionId == null) return;
    try {
      final Map<String, Object?> ack = await client.sendCommand(
        workspacePath: connection.workspacePath,
        workspaceIdentity: projectId,
        projectId: projectId,
        envelope: client.stopEnvelope(sessionId: sessionId),
      );
      _appendLog('stop ACK: ${_ackSummary(ack)}');
    } on Object catch (error) {
      setState(() => _lastError = '$error');
    }
  }

  void _onFrame(ConversationFrame frame) {
    final Object? payloadKind = frame.payload['kind'];
    if (payloadKind == 'snapshot') {
      final Object? snapshot = frame.payload['snapshot'];
      final Object? rows = snapshot is Map ? (snapshot['rows'] as Object?) : null;
      final Object? window = rows is Map ? rows['window'] : null;
      _rows.clear();
      if (window is List) {
        for (final Object? item in window) {
          if (item is Map) _upsertRow(Map<String, Object?>.from(item));
        }
      }
      _appendLog('snapshot: rows=${_rows.length} seq=${frame.fromSeq}..${frame.toSeq}');
    } else if (payloadKind == 'deltas') {
      final Object? deltas = frame.payload['deltas'];
      if (deltas is List) {
        for (final Object? item in deltas) {
          if (item is Map) _applyDelta(Map<String, Object?>.from(item));
        }
      }
      _appendLog(
        'deltas: ${deltas is List ? deltas.length : 0} seq=${frame.fromSeq}..${frame.toSeq}',
      );
    } else {
      _appendLog('frame: ${frame.payload}');
    }
    if (!mounted) return;
    setState(() {});
    _scrollToEnd(_rowScroll);
  }

  void _applyDelta(Map<String, Object?> delta) {
    switch ('${delta['op']}') {
      case 'row.appended':
      case 'row.upserted':
        final Object? row = delta['row'];
        if (row is Map) _upsertRow(Map<String, Object?>.from(row));
      case 'row.delta':
        final int rowId = (delta['rowId'] as num?)?.toInt() ?? -1;
        final String append = '${delta['append'] ?? ''}';
        final int index = _rows.indexWhere((_MessageRow row) => row.rowId == rowId);
        if (index >= 0) _rows[index].text += append;
      case 'row.removed':
        final int fromRowId = (delta['fromRowId'] as num?)?.toInt() ?? -1;
        _rows.removeWhere((_MessageRow row) => row.rowId >= fromRowId);
      case 'state.updated':
        final Object? patch = delta['patch'];
        if (patch is Map) {
          final Object? control = patch['control'];
          if (control is Map) {
            _appendLog('state: phase=${control['phase']} canStop=${control['canStop']}');
          }
          final Object? lastError = control is Map ? control['lastError'] : null;
          if (lastError is Map) _appendLog('引擎错误: ${lastError['code']} ${lastError['message']}');
        }
    }
  }

  void _upsertRow(Map<String, Object?> row) {
    final int rowId = (row['rowId'] as num?)?.toInt() ?? -1;
    if (rowId < 0) return;
    final String kind = '${row['kind']}';
    final String text = _rowText(row) ?? _rowSummary(row);
    final int index = _rows.indexWhere((_MessageRow item) => item.rowId == rowId);
    if (index >= 0) {
      _rows[index] = _MessageRow(rowId: rowId, kind: kind, text: text);
    } else {
      _rows.add(_MessageRow(rowId: rowId, kind: kind, text: text));
      if (_rows.length > 300) _rows.removeAt(0);
    }
  }

  String? _rowText(Map<String, Object?> row) {
    switch ('${row['kind']}') {
      case 'userInput':
      case 'assistantText':
      case 'reasoning':
        return '${row['text'] ?? ''}';
      default:
        return null;
    }
  }

  String _rowSummary(Map<String, Object?> row) {
    for (final String key in <String>['title', 'summary', 'name', 'toolName']) {
      final Object? value = row[key];
      if (value is String && value.trim().isNotEmpty) return value;
    }
    return '（${row['kind']}）';
  }

  String _ackSummary(Map<String, Object?> ack) {
    final Object? status = ack['status'];
    final Object? result = ack['result'];
    final Object? reason = ack['reasonCode'];
    final String resultText = result is Map
        ? 'type=${result['type']} session=${result['sessionId'] ?? '-'}'
        : '${result ?? '-'}';
    return 'status=$status $resultText${reason == null ? '' : ' reason=$reason'}';
  }

  void _appendLog(String line) {
    _log.add(line);
    if (_log.length > 120) _log.removeAt(0);
    if (mounted) setState(() {});
    _scrollToEnd(_logScroll);
  }

  void _scrollToEnd(ScrollController controller) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!controller.hasClients) return;
      controller.jumpTo(controller.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool ready = _client?.isConnected ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('会话验证（L2）')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text('状态: $_state', style: theme.textTheme.titleSmall),
              if (_sessionId != null)
                Text('session: $_sessionId', style: theme.textTheme.bodySmall),
              if (_lastError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _lastError!,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton(
                    onPressed: ready && !_busy && _sessionId == null ? _createSession : null,
                    child: const Text('创建会话'),
                  ),
                  OutlinedButton(
                    onPressed: ready && !_busy ? _connect : null,
                    child: const Text('重连'),
                  ),
                  TextButton(
                    onPressed: ready && !_busy && _sessionId != null ? _stop : null,
                    child: const Text('停止'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: theme.dividerColor),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: _rows.isEmpty
                      ? Center(
                          child: Text(
                            '还没有回帧。创建会话后，引擎的 snapshot 帧会出现在这里。',
                            style: theme.textTheme.bodySmall,
                            textAlign: TextAlign.center,
                          ),
                        )
                      : ListView.builder(
                          controller: _rowScroll,
                          padding: const EdgeInsets.all(8),
                          itemCount: _rows.length,
                          itemBuilder: (BuildContext context, int index) {
                            final _MessageRow row = _rows[index];
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text.rich(
                                TextSpan(
                                  children: <InlineSpan>[
                                    TextSpan(
                                      text: '[${row.kind}] ',
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: theme.hintColor,
                                      ),
                                    ),
                                    TextSpan(text: row.text),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _input,
                      enabled: _sessionId != null,
                      minLines: 1,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                        hintText: '输入要发送给引擎的文本',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: ready && !_busy && _sessionId != null ? _sendText : null,
                    child: const Text('发送'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 96,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: ListView.builder(
                    controller: _logScroll,
                    padding: const EdgeInsets.all(8),
                    itemCount: _log.length,
                    itemBuilder: (BuildContext context, int index) {
                      return Text(_log[index], style: theme.textTheme.bodySmall);
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
