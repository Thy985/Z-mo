import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/l2_rpc_client.dart';

void main() {
  const WorkspaceProject workspace = WorkspaceProject(
    projectId: 'project-1',
    workspacePath: '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/default',
  );

  test('createSession 的 workspaceId 用真实路径，且不再携带 host-only 的 cwd', () {
    final L2RpcClient client = L2RpcClient(host: '127.0.0.1', port: 1, token: 't');
    final Map<String, Object?> envelope = client.createSessionEnvelope(
      sessionId: 'sess_1',
      workspace: workspace,
    );
    final Map<String, Object?> payload = envelope['payload']! as Map<String, Object?>;

    expect(payload['workspaceId'], workspace.workspacePath);
    expect(payload.containsKey('cwd'), isFalse);
    expect(payload.containsKey('worktreeCreation'), isFalse);
  });

  test('prepareSession 返回 identity 时优先作为 workspaceId', () {
    const WorkspaceProject remote = WorkspaceProject(
      projectId: 'project-1',
      workspacePath: '/srv/repo',
      workspaceIdentity: 'remote:server:phone:/srv/repo',
    );
    final L2RpcClient client = L2RpcClient(host: '127.0.0.1', port: 1, token: 't');
    final Map<String, Object?> envelope = client.createSessionEnvelope(
      sessionId: 'sess_2',
      workspace: remote,
    );
    final Map<String, Object?> payload = envelope['payload']! as Map<String, Object?>;

    expect(payload['workspaceId'], 'remote:server:phone:/srv/repo');
  });

  test('attachmentChunk/Commit/Abort 必须携带 workspace，Host 才能路由到同一工作区客户端', () async {
    const WorkspaceProject remote = WorkspaceProject(
      projectId: 'project-1',
      workspacePath: '/srv/repo',
      workspaceIdentity: 'remote:server:phone:/srv/repo',
    );
    final _FakeEngineServer server = _FakeEngineServer();
    await server.start();
    addTearDown(server.close);
    final L2RpcClient client = L2RpcClient(host: '127.0.0.1', port: server.port, token: 't');
    addTearDown(client.close);
    await client.connect();

    await client.attachmentBegin(
      workspace: remote,
      sessionId: 'sess_1',
      uploadId: 'upload-1',
      fileName: 'a.txt',
      mime: 'text/plain',
      totalBytes: 2,
      totalChunks: 1,
      checksum: 'sha256:${'0' * 64}',
    );
    await client.attachmentChunk(
      workspace: remote,
      sessionId: 'sess_1',
      uploadId: 'upload-1',
      chunkIndex: 0,
      dataBase64: 'aGk=',
    );
    await client.attachmentCommit(workspace: remote, sessionId: 'sess_1', uploadId: 'upload-1');
    await client.attachmentAbort(workspace: remote, sessionId: 'sess_1', uploadId: 'upload-1');

    for (final String method in <String>[
      'attachmentChunkV4',
      'attachmentCommitV4',
      'attachmentAbortV4',
    ]) {
      final ({String method, List<Object?> args}) call = server.calls.firstWhere(
        (({String method, List<Object?> args}) item) => item.method == method,
      );
      final Map<String, Object?> params = Map<String, Object?>.from(call.args.first! as Map);
      expect(
        params['workspacePath'],
        remote.workspacePath,
        reason: '$method 缺 workspacePath 时 Host getClient 解析不到工作区客户端',
      );
      expect(
        params['workspaceIdentity'],
        remote.workspaceIdentity,
        reason: '$method 需带 workspaceIdentity 保持同一路由',
      );
    }
  });
  test('switchCollaborationMode 信封：含 baseRevision，payload 只有 mode', () {
    final L2RpcClient client = L2RpcClient(host: '127.0.0.1', port: 1, token: 't');
    final Map<String, Object?> envelope = client.switchCollaborationModeEnvelope(
      sessionId: 'sess_1',
      mode: 'yolo',
      baseRevision: 7,
    );
    expect(envelope['type'], 'switchCollaborationMode');
    expect(envelope['sessionId'], 'sess_1');
    expect(envelope['baseRevision'], 7);
    expect(envelope['payload'], <String, Object?>{'mode': 'yolo'});
  });

  test('compact 信封：type/payload 空，无 CAS 字段', () {
    final L2RpcClient client = L2RpcClient(host: '127.0.0.1', port: 1, token: 't');
    final Map<String, Object?> envelope = client.compactEnvelope(sessionId: 'sess_1');
    expect(envelope['type'], 'compact');
    expect(envelope['sessionId'], 'sess_1');
    expect(envelope['clientId'], isNotEmpty);
    expect(envelope['commandId'], isNotEmpty);
    expect(envelope['issuedAt'], isA<int>());
    expect(envelope['payload'], <String, Object?>{});
    expect(envelope.containsKey('baseRevision'), isFalse);
    expect(envelope.containsKey('baseLogEpoch'), isFalse);
  });
}

class _FakeEngineServer {
  late HttpServer _server;
  final List<({String method, List<Object?> args})> calls =
      <({String method, List<Object?> args})>[];

  int get port => _server.port;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((HttpRequest request) async {
      final WebSocket socket = await WebSocketTransformer.upgrade(request);
      socket.add(_encodeFrame(<Object?>[200, 0], null));
      Uint8List buffer = Uint8List(0);
      socket.listen((dynamic raw) {
        final Uint8List chunk = raw is Uint8List
            ? raw
            : Uint8List.fromList((raw as List<dynamic>).cast<int>());
        final Uint8List joined = Uint8List(buffer.length + chunk.length);
        joined.setRange(0, buffer.length, buffer);
        joined.setRange(buffer.length, joined.length, chunk);
        buffer = joined;
        int offset = 0;
        while (buffer.length - offset >= 13) {
          final ByteData head = ByteData.sublistView(buffer, offset, offset + 13);
          final int length = head.getUint32(9);
          if (buffer.length - offset < 13 + length) break;
          final Uint8List payload = Uint8List.sublistView(
            buffer,
            offset + 13,
            offset + 13 + length,
          );
          offset += 13 + length;
          _handle(socket, payload);
        }
        if (offset > 0) {
          buffer = offset == buffer.length ? Uint8List(0) : Uint8List.sublistView(buffer, offset);
        }
      });
    });
  }

  void _handle(WebSocket socket, Uint8List payload) {
    final _VqlReader reader = _VqlReader(payload);
    final List<Object?> header = (reader.readValue()! as List).cast<Object?>();
    final List<Object?> args = (reader.readValue()! as List).cast<Object?>();
    final String method = header[3] as String;
    final int id = header[1] as int;
    calls.add((method: method, args: args));
    final Map<String, Object?> params = args.isNotEmpty && args.first is Map
        ? Map<String, Object?>.from(args.first! as Map)
        : <String, Object?>{};
    Object? result;
    switch (method) {
      case 'attachmentBeginV4':
        result = <String, Object?>{
          'uploadId': params['uploadId'],
          'state': 'staging',
          'nextChunkIndex': 0,
        };
      case 'attachmentChunkV4':
        result = <String, Object?>{
          'uploadId': params['uploadId'],
          'nextChunkIndex': (params['chunkIndex']! as int) + 1,
        };
      case 'attachmentCommitV4':
        result = <String, Object?>{'ref': 'att_ref_1'};
      default:
        result = <String, Object?>{};
    }
    socket.add(_encodeFrame(<Object?>[201, id, result], result));
  }

  Future<void> close() async {
    await _server.close(force: true);
  }
}

Uint8List _encodeFrame(List<Object?> header, Object? value) {
  final BytesBuilder body = BytesBuilder(copy: false);
  _writeValue(body, header);
  _writeValue(body, value);
  final Uint8List payload = body.takeBytes();
  final ByteData head = ByteData(13);
  head.setUint8(0, 1);
  head.setUint32(9, payload.length);
  final Uint8List frame = Uint8List(13 + payload.length);
  frame.setRange(0, 13, head.buffer.asUint8List());
  frame.setRange(13, frame.length, payload);
  return frame;
}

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
  final Uint8List json = Uint8List.fromList(utf8.encode(jsonEncode(value)));
  builder.addByte(5);
  _writeVql(builder, json.length);
  builder.add(json);
}

class _VqlReader {
  _VqlReader(this.bytes);

  final Uint8List bytes;
  int position = 0;

  int readByte() => bytes[position++];

  Uint8List read(int count) {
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

  Object? readValue() {
    final int type = readByte();
    switch (type) {
      case 0:
        return null;
      case 1:
        return utf8.decode(read(readVql()));
      case 2:
      case 3:
        return read(readVql());
      case 4:
        final int length = readVql();
        return <Object?>[for (int i = 0; i < length; i++) readValue()];
      case 5:
        return jsonDecode(utf8.decode(read(readVql())));
      case 6:
        return readVql();
      default:
        throw StateError('unknown vql type $type');
    }
  }
}
