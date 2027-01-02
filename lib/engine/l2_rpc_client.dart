/// L2 RPC 客户端：直连本机 Core 的 `/ws?token=`，走官方 `@zcode/rpc` 二进制通道协议。
///
/// 只实现最小验证需要的部分：
/// - `SocketProtocol` 13 字节帧头（type/u32 id/u32 ack/u32 length）；
/// - VQL 序列化（字符串/整数/数组/JSON 对象），Channel 请求头 `[type, id, channel, method]`；
/// - ChannelClient 语义：等 Initialize(200) 后再发请求，PromiseSuccess(201)/PromiseError(202) 对应 ack；
/// - 事件订阅：`EventListen(102)` → `EventFire(204)`；
/// - `v4/conversation/frame` 的 `complete` / `fragment`（base64 + crc32 组装）两种物理帧。
///
/// 方法名与参数形状来自官方服务端暴露的 `zcode-agent` 频道：
/// `helloConversationV4` → `initializeConversationV4` → `subscribeConversationV4` /
/// `sendConversationCommandV4`，下行帧事件 `onDynamicConversationFrame`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// 与官方 `ServiceChannels.ZCodeAgent` 一致。
const String kAgentChannel = 'zcode-agent';

/// 官方 `ServiceChannels.Project`：远端客户端必须先有项目，createSession 才允许预留目录。
const String kProjectChannel = 'project';

/// 官方 `ServiceChannels.File`：`readdir` / `stat` / `readTextFile` 只读浏览工作区。
const String kFileChannel = 'file';

/// V4 physical wire 版本（`V4_WIRE_PROTOCOL_VERSION`）。
const int kWireProtocolVersion = 3;

/// 新注册项目的展示名：用工作区目录名（每个工作区唯一），不再固定 `Mobile`。
String workspaceProjectName(String workspacePath) {
  final List<String> parts = workspacePath
      .split(RegExp(r'[\\/]'))
      .where((String part) => part.isNotEmpty)
      .toList(growable: false);
  return parts.isEmpty ? 'Mobile' : parts.last;
}

/// RPC 调用失败：`type` 区分传输层、协议层与 PromiseError。
class L2RpcException implements Exception {
  L2RpcException(this.type, this.message, {this.name, this.code});

  final String type;
  final String message;
  final String? name;
  final String? code;

  @override
  String toString() => '$type: $message${code == null ? '' : ' ($code)'}';
}

/// 一条已组装的 conversation 逻辑帧（`ConversationTopicFrame`）。
class ConversationFrame {
  const ConversationFrame({
    required this.topic,
    required this.subscriptionId,
    required this.fromSeq,
    required this.toSeq,
    required this.payload,
  });

  /// `conversation/<sessionId>`。
  final String topic;
  final String subscriptionId;
  final int fromSeq;
  final int toSeq;

  /// `{kind: snapshot, snapshot: {...}}` 或 `{kind: deltas, deltas: [...]}`。
  final Map<String, Object?> payload;
}

/// Core 的 WS 连接信息（来自 status.json 与 run/ingress-token）。
class EngineConnection {
  const EngineConnection({
    required this.host,
    required this.port,
    required this.token,
    required this.workspacePath,
  });

  final String host;
  final int port;
  final String token;

  /// Core/Agent 视角的默认工作目录（PRoot 内与宿主同路径）。
  final String workspacePath;
}

/// 远端客户端可用的工作区：官方 `project.prepareSession` 返回的 `ProjectDirectories`。
///
/// `createSession.cwd` 是 host-only 字段（Host 侧 `assertNoHostOnlyWorktreeFields` 会直接拒绝），
/// 远端只能先走 project.saveProject → project.prepareSession 把工作区定下来，再让 createSession 的
/// `payload.workspaceId` 指向这个路径。
class WorkspaceProject {
  const WorkspaceProject({
    required this.projectId,
    required this.workspacePath,
    this.workspaceIdentity,
    this.additionalDirectories = const <String>[],
  });

  final String projectId;
  final String workspacePath;
  final String? workspaceIdentity;
  final List<String> additionalDirectories;

  /// 官方 UI 同款：`payload.workspaceId = workspaceIdentity || workspacePath`。
  String get workspaceId {
    final String? identity = workspaceIdentity?.trim();
    return identity == null || identity.isEmpty ? workspacePath : identity;
  }
}

class L2RpcClient {
  L2RpcClient({
    required this.host,
    required this.port,
    required this.token,
    this.onLog,
    this.onFrame,
    this.onClosed,
  });

  final String host;
  final int port;
  final String token;
  final void Function(String line)? onLog;
  final void Function(ConversationFrame frame)? onFrame;

  /// 连接因引擎停止/WS 断开而结束时回调一次；客户端不会自动重连或重放回合。
  final void Function(Object? error)? onClosed;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  final Completer<void> _initialized = Completer<void>();
  final Map<int, Completer<Object?>> _pending = <int, Completer<Object?>>{};
  final Map<int, void Function(Object? data)> _events = <int, void Function(Object?)>{};
  final Map<String, _FrameAssembly> _assemblies = <String, _FrameAssembly>{};

  Uint8List _buffer = Uint8List(0);
  int _offset = 0;
  int _nextRequestId = 0;
  bool _closed = false;
  bool _closeNotified = false;

  String clientId = 'mobile-${DateTime.now().microsecondsSinceEpoch}';

  bool get isConnected => _socket != null && !_closed;

  /// 建立 WS 连接并等待 Core 的 Initialize 帧。
  Future<void> connect({Duration timeout = const Duration(seconds: 15)}) async {
    final Uri uri = Uri.parse('ws://$host:$port/ws?token=${Uri.encodeQueryComponent(token)}');
    _log('连接 $uri');
    final WebSocket socket;
    try {
      socket = await WebSocket.connect(uri.toString()).timeout(timeout);
    } on Exception catch (error) {
      throw L2RpcException('transport', 'WebSocket 连接失败: $error');
    }
    socket.pingInterval = const Duration(seconds: 20);
    _socket = socket;
    _subscription = socket.listen(
      _onData,
      onError: (Object error) {
        final L2RpcException failure = L2RpcException('transport', 'WS 错误: $error');
        _failAll(failure);
        _notifyClosed(failure);
      },
      onDone: () {
        _closed = true;
        _failAll(L2RpcException('transport', 'WS 已关闭'));
        _notifyClosed(null);
      },
      cancelOnError: false,
    );
    await _initialized.future.timeout(
      timeout,
      onTimeout: () => throw L2RpcException('protocol', '等待 Initialize 超时'),
    );
  }

  /// 握手第一步：取服务端 hello（含 connectionId 与能力声明）。
  Future<Map<String, Object?>> helloConversation() =>
      _call('helloConversationV4', const <Object?>[]);

  /// 握手第二步：绑定本次连接的 clientId（之后的命令 envelope 必须与它一致）。
  Future<Map<String, Object?>> initializeConversation({required String appVersion}) {
    return _call('initializeConversationV4', <Object?>[
      <String, Object?>{
        'kind': 'clientHello',
        'protocolVersion': kWireProtocolVersion,
        'clientId': clientId,
        'clientKind': 'mobileApp',
        'appVersion': appVersion,
      },
    ]);
  }

  /// 订阅 `onDynamicConversationFrame`；帧通过 [onFrame] 回调。
  ///
  /// `workspacePath` / `workspaceIdentity` 必须与命令、订阅使用的同一份 key 一致，否则 Host 的路由会丢弃帧。
  Future<void> listenConversationFrames({
    required String workspacePath,
    String? workspaceIdentity,
  }) async {
    final int id = _nextRequestId++;
    _events[id] = _onWireCandidate;
    _sendRequest(
      <Object?>[102, id, kAgentChannel, 'onDynamicConversationFrame'],
      <String, Object?>{
        'workspacePath': workspacePath,
        if (workspaceIdentity != null && workspaceIdentity.trim().isNotEmpty)
          'workspaceIdentity': workspaceIdentity,
      },
    );
    _log('已订阅 v4/conversation/frame');
  }

  /// 远端客户端准备会话工作区的官方序列：`project.saveProject` → `project.prepareSession`。
  ///
  /// 为什么要两步：
  /// - 远端（持库 Host 的 ownerHostId 非 local）创建会话必须带项目，否则
  ///   `assertRemoteTaskDirectories` 报 `project.remote-project-required`；
  /// - 会话 cwd 由 Host 用项目主目录固化，远端不能通过 `createSession.cwd` 指定（host-only，会被
  ///   `assertNoHostOnlyWorktreeFields` 以 `worktree.host-only-field` 拒绝）；
  /// - `prepareSession` 会复检主目录、必要时为空项目创建默认目录，并给出权威的 `workspacePath`。
  Future<WorkspaceProject> prepareWorkspaceProject(String workspacePath) async {
    final Map<String, Object?> tree = await _call('readTree', <Object?>[
      <String, Object?>{},
    ], channelName: kProjectChannel);
    String? projectId;
    final Object? projects = tree['projects'];
    if (projects is List) {
      for (final Object? item in projects) {
        if (item is! Map || item['deleted'] == true || item['legacySingleRoot'] == true) {
          continue;
        }
        final Object? roots = item['roots'];
        if (roots is! List || roots.length != 1) continue;
        final Object? root = roots.first;
        final Object? rootPath = root is Map ? root['rootPath'] : null;
        if ('$rootPath' == workspacePath) {
          projectId = '${item['id']}';
          break;
        }
      }
    }
    if (projectId == null) {
      final Map<String, Object?> saved = await _call('saveProject', <Object?>[
        <String, Object?>{
          'name': workspaceProjectName(workspacePath),
          'roots': <String>[workspacePath],
          'primaryRoot': workspacePath,
        },
      ], channelName: kProjectChannel);
      final Object? project = saved['project'];
      final String? id = project is Map ? project['id']?.toString() : saved['id']?.toString();
      if (id == null || id.isEmpty) {
        throw L2RpcException('rpc', 'saveProject 未返回 projectId');
      }
      projectId = id;
      _log('已注册项目 $id → $workspacePath');
    }
    final Map<String, Object?> directories = await _call('prepareSession', <Object?>[
      <String, Object?>{'projectId': projectId},
    ], channelName: kProjectChannel);
    final String preparedPath = directories['workspacePath']?.toString() ?? '';
    if (preparedPath.isEmpty) {
      throw L2RpcException('rpc', 'prepareSession 未返回 workspacePath');
    }
    final Object? identity = directories['workspaceIdentity'];
    final Object? additional = directories['additionalDirectories'];
    return WorkspaceProject(
      projectId: '${directories['projectId'] ?? projectId}',
      workspacePath: preparedPath,
      workspaceIdentity: identity is String && identity.trim().isNotEmpty ? identity : null,
      additionalDirectories: additional is List
          ? additional.map((Object? dir) => '$dir').toList(growable: false)
          : const <String>[],
    );
  }

  /// 订阅会话 topic（ACK 只含 subscriptionId/mode/logEpoch，首帧随后以通知到达）。
  Future<Map<String, Object?>> subscribeConversation({
    required WorkspaceProject workspace,
    required String sessionId,
  }) {
    return _call('subscribeConversationV4', <Object?>[
      <String, Object?>{
        'workspacePath': workspace.workspacePath,
        if (workspace.workspaceIdentity != null) 'workspaceIdentity': workspace.workspaceIdentity,
        'projectId': workspace.projectId,
        'sessionId': sessionId,
      },
    ], timeout: const Duration(seconds: 120));
  }

  // ---- 官方 file 频道（只读工作区浏览）----

  Future<List<Map<String, Object?>>> readDirectory(String path) async {
    final Map<String, Object?> result = await _call('readdir', <Object?>[
      <String, Object?>{'path': path, 'includeHidden': false},
    ], channelName: kFileChannel);
    final Object? items = result['value'];
    if (items is! List) return const <Map<String, Object?>>[];
    return items
        .whereType<Map<Object?, Object?>>()
        .map((Map<Object?, Object?> item) => Map<String, Object?>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, Object?>> statFile(String path) => _call('stat', <Object?>[
    <String, Object?>{'path': path},
  ], channelName: kFileChannel);

  Future<Map<String, Object?>> readTextFile(
    String path, {
    int offset = 0,
    int length = 256 * 1024,
  }) => _call('readTextFile', <Object?>[
    <String, Object?>{'path': path, 'offset': offset, 'length': length},
  ], channelName: kFileChannel);

  // ---- 官方 v4 附件事务与回合改动查询 ----

  Future<Map<String, Object?>> conversationFileChanges({
    required WorkspaceProject workspace,
    required String sessionId,
    required int rowId,
    required String entityId,
    required int baseRevision,
    required String baseLogEpoch,
  }) => _call('conversationFileChangesV4', <Object?>[
    <String, Object?>{
      'workspacePath': workspace.workspacePath,
      if (workspace.workspaceIdentity != null) 'workspaceIdentity': workspace.workspaceIdentity,
      'sessionId': sessionId,
      'target': <String, Object?>{'rowId': rowId, 'entityId': entityId},
      'baseRevision': baseRevision,
      'baseLogEpoch': baseLogEpoch,
    },
  ], timeout: const Duration(seconds: 30));

  Future<Map<String, Object?>> attachmentBegin({
    required WorkspaceProject workspace,
    required String sessionId,
    required String uploadId,
    required String fileName,
    required String mime,
    required int totalBytes,
    required int totalChunks,
    required String checksum,
  }) => _call('attachmentBeginV4', <Object?>[
    <String, Object?>{
      'workspacePath': workspace.workspacePath,
      if (workspace.workspaceIdentity != null) 'workspaceIdentity': workspace.workspaceIdentity,
      'sessionId': sessionId,
      'uploadId': uploadId,
      'fileName': fileName,
      'mime': mime,
      'totalBytes': totalBytes,
      'totalChunks': totalChunks,
      'checksum': checksum,
    },
  ], timeout: const Duration(seconds: 30));

  Future<Map<String, Object?>> attachmentChunk({
    required WorkspaceProject workspace,
    required String sessionId,
    required String uploadId,
    required int chunkIndex,
    required String dataBase64,
  }) => _call('attachmentChunkV4', <Object?>[
    <String, Object?>{
      'workspacePath': workspace.workspacePath,
      if (workspace.workspaceIdentity != null) 'workspaceIdentity': workspace.workspaceIdentity,
      'sessionId': sessionId,
      'uploadId': uploadId,
      'chunkIndex': chunkIndex,
      'dataBase64': dataBase64,
    },
  ]);

  Future<Map<String, Object?>> attachmentCommit({
    required WorkspaceProject workspace,
    required String sessionId,
    required String uploadId,
  }) => _call('attachmentCommitV4', <Object?>[
    <String, Object?>{
      'workspacePath': workspace.workspacePath,
      if (workspace.workspaceIdentity != null) 'workspaceIdentity': workspace.workspaceIdentity,
      'sessionId': sessionId,
      'uploadId': uploadId,
    },
  ]);

  Future<void> attachmentAbort({
    required WorkspaceProject workspace,
    required String sessionId,
    required String uploadId,
  }) async {
    await _call('attachmentAbortV4', <Object?>[
      <String, Object?>{
        'workspacePath': workspace.workspacePath,
        if (workspace.workspaceIdentity != null) 'workspaceIdentity': workspace.workspaceIdentity,
        'sessionId': sessionId,
        'uploadId': uploadId,
      },
    ]);
  }

  /// v4 命令统一入口（createSession / sendText / stop）。
  Future<Map<String, Object?>> sendCommand({
    required WorkspaceProject workspace,
    required Map<String, Object?> envelope,
  }) {
    return _call('sendConversationCommandV4', <Object?>[
      <String, Object?>{
        'workspacePath': workspace.workspacePath,
        if (workspace.workspaceIdentity != null) 'workspaceIdentity': workspace.workspaceIdentity,
        'projectId': workspace.projectId,
        'envelope': envelope,
      },
    ], timeout: const Duration(seconds: 120));
  }

  /// 新建会话信封。`workspaceId` 是执行目录的来源（远端必须给真实路径或 identity），
  /// 不能再带 `cwd`：那是 Host worktree 服务的 host-only 字段。
  Map<String, Object?> createSessionEnvelope({
    required String sessionId,
    required WorkspaceProject workspace,
  }) {
    return <String, Object?>{
      'commandId': _newId('cmd'),
      'clientId': clientId,
      'sessionId': null,
      'type': 'createSession',
      'payload': <String, Object?>{'workspaceId': workspace.workspaceId, 'sessionId': sessionId},
      'issuedAt': DateTime.now().millisecondsSinceEpoch,
    };
  }

  Map<String, Object?> sendTextEnvelope({
    required String sessionId,
    required String text,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
  }) {
    return <String, Object?>{
      'commandId': _newId('cmd'),
      'clientId': clientId,
      'sessionId': sessionId,
      'type': 'sendText',
      'payload': <String, Object?>{
        'text': text,
        if (attachments.isNotEmpty) 'attachments': attachments,
      },
      'issuedAt': DateTime.now().millisecondsSinceEpoch,
    };
  }

  Map<String, Object?> stopEnvelope({required String sessionId}) {
    return <String, Object?>{
      'commandId': _newId('cmd'),
      'clientId': clientId,
      'sessionId': sessionId,
      'type': 'stop',
      'payload': <String, Object?>{},
      'issuedAt': DateTime.now().millisecondsSinceEpoch,
    };
  }

  /// 切换会话权限/协作模式（guarded / build / plan / yolo）。
  Map<String, Object?> switchCollaborationModeEnvelope({
    required String sessionId,
    required String mode,
    required int baseRevision,
    String? baseLogEpoch,
  }) {
    return <String, Object?>{
      'commandId': _newId('cmd'),
      'clientId': clientId,
      'sessionId': sessionId,
      'type': 'switchCollaborationMode',
      // v4 schema：payload 只有 mode；sessionId 在信封顶层。
      'payload': <String, Object?>{'mode': mode},
      'baseRevision': baseRevision,
      'baseLogEpoch': ?baseLogEpoch,
      'issuedAt': DateTime.now().millisecondsSinceEpoch,
    };
  }

  Future<Map<String, Object?>> switchCollaborationMode({
    required WorkspaceProject workspace,
    required String sessionId,
    required String mode,
    required int baseRevision,
    String? baseLogEpoch,
  }) {
    return sendCommand(
      workspace: workspace,
      envelope: switchCollaborationModeEnvelope(
        sessionId: sessionId,
        mode: mode,
        baseRevision: baseRevision,
        baseLogEpoch: baseLogEpoch,
      ),
    );
  }

  /// 上下文压缩命令（v4 `compact`）：输入型维护命令，idle 立即执行、busy/held 进引擎 FIFO；
  /// 不在 COMMANDS_REQUIRING_BASE_REVISION，payload 可空（modelSelection 可选）。
  Map<String, Object?> compactEnvelope({required String sessionId}) {
    return <String, Object?>{
      'commandId': _newId('cmd'),
      'clientId': clientId,
      'sessionId': sessionId,
      'type': 'compact',
      'payload': <String, Object?>{},
      'issuedAt': DateTime.now().millisecondsSinceEpoch,
    };
  }

  Future<Map<String, Object?>> compact({
    required WorkspaceProject workspace,
    required String sessionId,
  }) {
    return sendCommand(
      workspace: workspace,
      envelope: compactEnvelope(sessionId: sessionId),
    );
  }

  /// 生成会话 id；createSession 用自己的 id 预留，命令与订阅必须同一个。
  String newSessionId() => 'sess_${_newId('m')}';

  void _notifyClosed(Object? error) {
    if (_closeNotified) return;
    _closeNotified = true;
    onClosed?.call(error);
  }

  Future<void> close() async {
    _closed = true;
    _closeNotified = true;
    await _subscription?.cancel();
    await _socket?.close();
    _socket = null;
  }

  // ---- 通道协议 ----

  Future<Map<String, Object?>> _call(
    String method,
    List<Object?> args, {
    String channelName = kAgentChannel,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    await _initialized.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () => throw L2RpcException('protocol', '连接尚未完成 Initialize'),
    );
    final int id = _nextRequestId++;
    final Completer<Object?> completer = Completer<Object?>();
    _pending[id] = completer;
    _sendRequest(<Object?>[100, id, channelName, method], args);
    final Object? value;
    try {
      value = await completer.future.timeout(timeout);
    } on TimeoutException {
      _pending.remove(id);
      throw L2RpcException('rpc', '$method 超时');
    }
    if (value is Map) return Map<String, Object?>.from(value);
    if (value == null) return <String, Object?>{};
    return <String, Object?>{'value': value};
  }

  void _sendRequest(Object? header, Object? arg) {
    final BytesBuilder body = BytesBuilder(copy: false);
    _writeValue(body, header);
    _writeValue(body, arg);
    _sendFrame(body.takeBytes());
  }

  void _sendFrame(Uint8List payload) {
    final WebSocket? socket = _socket;
    if (socket == null) throw L2RpcException('transport', '连接已关闭');
    final ByteData header = ByteData(13);
    header.setUint8(0, 1);
    header.setUint32(1, 0);
    header.setUint32(5, 0);
    header.setUint32(9, payload.length);
    socket.add(header.buffer.asUint8List());
    socket.add(payload);
  }

  void _onData(dynamic raw) {
    final Uint8List chunk = raw is Uint8List
        ? raw
        : raw is List<int>
        ? Uint8List.fromList(raw)
        : Uint8List.fromList(utf8.encode('$raw'));
    final Uint8List joined = Uint8List(_buffer.length - _offset + chunk.length);
    joined.setRange(0, _buffer.length - _offset, _buffer, _offset);
    joined.setRange(_buffer.length - _offset, joined.length, chunk);
    _buffer = joined;
    _offset = 0;
    _drain();
  }

  void _drain() {
    while (_buffer.length - _offset >= 13) {
      final ByteData header = ByteData.sublistView(
        Uint8List.sublistView(_buffer, _offset, _offset + 13),
      );
      final int type = header.getUint8(0);
      final int length = header.getUint32(9);
      final int total = 13 + length;
      if (_buffer.length - _offset < total) return;
      final Uint8List payload = Uint8List.sublistView(_buffer, _offset + 13, _offset + total);
      _offset += total;
      if (type == 1) _handleMessage(payload);
    }
    if (_offset > 0) {
      _buffer = _buffer.length == _offset ? Uint8List(0) : Uint8List.sublistView(_buffer, _offset);
      _offset = 0;
    }
  }

  void _handleMessage(Uint8List payload) {
    try {
      final _Reader reader = _Reader(payload);
      final Object? header = _readValue(reader);
      if (header is! List || header.isEmpty) return;
      final int type = header[0] as int;
      switch (type) {
        case 200: // Initialize
          if (!_initialized.isCompleted) _initialized.complete();
          return;
        case 201: // PromiseSuccess
          _pending.remove(header[1] as int)?.complete(_readValue(reader));
          return;
        case 202: // PromiseError
          final Object? data = _readValue(reader);
          final Map<String, Object?> error = data is Map
              ? Map<String, Object?>.from(data)
              : <String, Object?>{'message': '$data'};
          _pending
              .remove(header[1] as int)
              ?.completeError(
                L2RpcException(
                  'rpc',
                  '${error['message'] ?? 'RPC 失败'}',
                  name: error['name'] as String?,
                  code: error['code']?.toString(),
                ),
              );
          return;
        case 203: // PromiseErrorObj
          final Object? data = _readValue(reader);
          _pending.remove(header[1] as int)?.completeError(L2RpcException('rpc', '$data'));
          return;
        case 204: // EventFire
          final void Function(Object?)? handler = _events[header[1] as int];
          handler?.call(_readValue(reader));
          return;
        case 205: // EventError
          final Object? data = _readValue(reader);
          final Map<String, Object?> error = data is Map
              ? Map<String, Object?>.from(data)
              : <String, Object?>{'message': '$data'};
          _log('事件订阅失败: ${error['message']}');
          return;
      }
    } on Object catch (error) {
      _log('协议解码失败: $error');
    }
  }

  void _failAll(L2RpcException error) {
    for (final Completer<Object?> completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
    if (!_initialized.isCompleted) _initialized.completeError(error);
  }

  // ---- v4/conversation/frame ----

  void _onWireCandidate(Object? data) {
    if (data is! Map) return;
    final Map<String, Object?> wire = Map<String, Object?>.from(data);
    final Object? kind = wire['kind'];
    if (kind == 'complete') {
      final Object? frame = wire['frame'];
      if (frame is Map) _emit(Map<String, Object?>.from(frame));
      return;
    }
    if (kind != 'fragment') return;
    final String logicalFrameId = '${wire['logicalFrameId']}';
    final int fragmentIndex = (wire['fragmentIndex'] as num?)?.toInt() ?? -1;
    final int fragmentCount = (wire['fragmentCount'] as num?)?.toInt() ?? 0;
    final Object? checksum = wire['checksum'];
    final String expected = checksum is Map ? '${checksum['value']}'.toLowerCase() : '';
    if (fragmentIndex < 0 || fragmentCount <= 0) return;
    final _FrameAssembly assembly = _assemblies.putIfAbsent(
      logicalFrameId,
      () => _FrameAssembly(fragmentCount, expected),
    );
    assembly.parts[fragmentIndex] = '${wire['dataBase64']}';
    if (assembly.parts.length < assembly.count) return;
    _assemblies.remove(logicalFrameId);
    final BytesBuilder builder = BytesBuilder(copy: false);
    for (int index = 0; index < assembly.count; index++) {
      final String? part = assembly.parts[index];
      if (part == null) return;
      builder.add(base64Decode(part));
    }
    final Uint8List bytes = builder.takeBytes();
    final String actual = _crc32Hex(bytes);
    if (assembly.expected.isNotEmpty && assembly.expected != actual) {
      _log('帧校验失败 $logicalFrameId: crc32 $actual != ${assembly.expected}');
      return;
    }
    try {
      final Object? decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map) _emit(Map<String, Object?>.from(decoded));
    } on Object catch (error) {
      _log('帧 JSON 解码失败: $error');
    }
  }

  void _emit(Map<String, Object?> frame) {
    final Object? payload = frame['payload'];
    final ConversationFrame event = ConversationFrame(
      topic: '${frame['topic']}',
      subscriptionId: '${frame['subscriptionId']}',
      fromSeq: (frame['fromSeq'] as num?)?.toInt() ?? 0,
      toSeq: (frame['toSeq'] as num?)?.toInt() ?? 0,
      payload: payload is Map
          ? Map<String, Object?>.from(payload)
          : <String, Object?>{'kind': 'unknown'},
    );
    onFrame?.call(event);
  }

  void _log(String line) => onLog?.call(line);

  String _newId(String prefix) =>
      '$prefix-${DateTime.now().millisecondsSinceEpoch}-${_randomSuffix()}';

  String _randomSuffix() {
    final Random random = Random();
    final StringBuffer buffer = StringBuffer();
    for (int index = 0; index < 8; index++) {
      buffer.write(random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }
}

class _FrameAssembly {
  _FrameAssembly(this.count, this.expected);

  final int count;
  final String expected;
  final Map<int, String> parts = <int, String>{};
}

String _crc32Hex(Uint8List bytes) {
  int crc = 0xFFFFFFFF;
  for (final int byte in bytes) {
    crc ^= byte;
    for (int bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  crc = (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  return crc.toRadixString(16).padLeft(8, '0');
}

// ---- VQL 序列化（与 packages/rpc/src/serialization.ts 对偶）----

void _writeVql(BytesBuilder builder, int value) {
  if (value == 0) {
    builder.addByte(0);
    return;
  }
  int remaining = value;
  while (remaining != 0) {
    int byte = remaining & 0x7f;
    remaining = remaining >>> 7;
    if (remaining > 0) byte |= 0x80;
    builder.addByte(byte);
  }
}

void _writeValue(BytesBuilder builder, Object? value) {
  if (value == null) {
    builder.addByte(0);
    return;
  }
  if (value is String) {
    final Uint8List bytes = Uint8List.fromList(utf8.encode(value));
    builder.addByte(1);
    _writeVql(builder, bytes.length);
    builder.add(bytes);
    return;
  }
  if (value is int && value >= 0 && value <= 0x7fffffff) {
    builder.addByte(6);
    _writeVql(builder, value);
    return;
  }
  if (value is List) {
    builder.addByte(4);
    _writeVql(builder, value.length);
    for (final Object? element in value) {
      _writeValue(builder, element);
    }
    return;
  }
  // 其余（对象、超出 int32 的时间戳、double）走 JSON fallback，与官方一致。
  final Uint8List json = Uint8List.fromList(utf8.encode(jsonEncode(value)));
  builder.addByte(5);
  _writeVql(builder, json.length);
  builder.add(json);
}

class _Reader {
  _Reader(this.bytes);

  final Uint8List bytes;
  int position = 0;

  int readByte() {
    if (position >= bytes.length) throw L2RpcException('protocol', '读取越界');
    return bytes[position++];
  }

  Uint8List read(int count) {
    if (position + count > bytes.length) {
      throw L2RpcException('protocol', '读取越界');
    }
    final Uint8List slice = Uint8List.sublistView(bytes, position, position + count);
    position += count;
    return slice;
  }

  int readVql() {
    int value = 0;
    for (int shift = 0; ; shift += 7) {
      final int next = readByte();
      value |= (next & 0x7f) << shift;
      if ((next & 0x80) == 0) return value;
    }
  }
}

Object? _readValue(_Reader reader) {
  final int type = reader.readByte();
  switch (type) {
    case 0:
      return null;
    case 1:
      return utf8.decode(reader.read(reader.readVql()));
    case 2:
    case 3:
      return reader.read(reader.readVql());
    case 4:
      final int length = reader.readVql();
      final List<Object?> items = <Object?>[];
      for (int index = 0; index < length; index++) {
        items.add(_readValue(reader));
      }
      return items;
    case 5:
      return jsonDecode(utf8.decode(reader.read(reader.readVql())));
    case 6:
      return reader.readVql();
    default:
      throw L2RpcException('protocol', '未知序列化类型 $type');
  }
}
