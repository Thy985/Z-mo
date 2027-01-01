import 'dart:async';

import '../../core/config/app_config.dart';
import '../../engine/l2_rpc_client.dart';
import '../../engine/platform_engine_bridge.dart';
import 'workspace_models.dart';

/// 可失效缓存的工作区浏览器（切换工作区后调用 reset，下一次读取走新目录）。
abstract interface class WorkspaceCacheResettable {
  Future<void> reset();
}

/// 真实引擎工作区浏览：独立 WS 连接 `zcode-agent` 通道的 file 服务，只读。
///
/// 不复用对话 transport：工作区面板可以在对话重连/后台时独立打开，
/// 且只调用 `readdir / stat / readTextFile`，不写任何工作区内容。
class EngineWorkspaceBrowser implements WorkspaceBrowser, WorkspaceCacheResettable {
  EngineWorkspaceBrowser({
    this.connectionClient = const EngineConnectionClient(),
    this.appVersion = AppConfig.appVersion,
    this.onLog,
  });

  final EngineConnectionClient connectionClient;
  final String appVersion;
  final void Function(String line)? onLog;

  EngineConnection? _connection;
  L2RpcClient? _client;
  Future<L2RpcClient>? _connecting;
  int _generation = 0;

  @override
  Future<String> workspacePath() async {
    final EngineConnection connection = await _connectionInfo();
    if (connection.workspacePath.trim().isEmpty) {
      throw const WorkspaceException('引擎未返回工作区路径');
    }
    return connection.workspacePath;
  }

  @override
  Future<List<WorkspaceEntry>> listDirectory(String path) async {
    final L2RpcClient client = await _ensureClient();
    try {
      final List<Map<String, Object?>> items = await client.readDirectory(path);
      final List<WorkspaceEntry> entries = <WorkspaceEntry>[];
      for (final Map<String, Object?> item in items) {
        final WorkspaceEntry? entry = WorkspaceEntry.fromWire(item);
        if (entry != null) entries.add(entry);
      }
      entries.sort(compareWorkspaceEntries);
      return entries;
    } on L2RpcException catch (error) {
      throw WorkspaceException(_messageFor(error));
    }
  }

  @override
  Future<WorkspaceFilePreview> readFile(
    String path, {
    int offset = 0,
    int length = defaultReadBytes,
  }) async {
    final L2RpcClient client = await _ensureClient();
    try {
      final Map<String, Object?> stat = await client.statFile(path);
      if ('${stat['type'] ?? 'file'}' != 'file') {
        throw const WorkspaceException('该路径不是文件');
      }
      final Object? size = stat['size'];
      if (size is num && size.toInt() == 0) {
        return WorkspaceFilePreview(
          path: path,
          content: '',
          offset: 0,
          bytesRead: 0,
          totalBytes: 0,
          truncated: false,
          isBinary: false,
        );
      }
      final Map<String, Object?> slice = await client.readTextFile(
        path,
        offset: offset,
        length: length,
      );
      return WorkspaceFilePreview.fromWire(slice);
    } on L2RpcException catch (error) {
      throw WorkspaceException(_messageFor(error));
    }
  }

  Future<EngineConnection> _connectionInfo() async {
    final EngineConnection? cached = _connection;
    if (cached != null) return cached;
    try {
      final EngineConnection connection = await connectionClient.fetch();
      _connection = connection;
      return connection;
    } on Object catch (error) {
      throw WorkspaceException('读取引擎连接失败：$error');
    }
  }

  Future<L2RpcClient> _ensureClient() {
    final L2RpcClient? ready = _client;
    if (ready != null) return Future<L2RpcClient>.value(ready);
    return _connecting ??= _connect();
  }

  Future<L2RpcClient> _connect() async {
    final int generation = _generation;
    final EngineConnection connection = await _connectionInfo();
    final L2RpcClient client = L2RpcClient(
      host: connection.host,
      port: connection.port,
      token: connection.token,
      onLog: onLog,
    );
    try {
      await client.connect();
      await client.helloConversation();
      await client.initializeConversation(appVersion: appVersion);
      if (generation != _generation) {
        await client.close();
        throw const WorkspaceException('工作区已切换，请重新打开');
      }
      _client = client;
      return client;
    } on Object catch (error) {
      await client.close();
      _connecting = null;
      throw error is L2RpcException
          ? WorkspaceException(_messageFor(error))
          : WorkspaceException('连接引擎失败：$error');
    }
  }

  @override
  Future<void> reset() async {
    _generation += 1;
    await close();
    _connection = null;
  }

  @override
  Future<void> close() async {
    _generation += 1;
    _connecting = null;
    _connection = null;
    final L2RpcClient? client = _client;
    _client = null;
    await client?.close();
  }

  static String _messageFor(L2RpcException error) {
    final String message = error.message.trim();
    return message.isEmpty ? '工作区读取失败' : '工作区读取失败：$message';
  }
}
