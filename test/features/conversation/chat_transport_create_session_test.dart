import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/engine/l2_rpc_client.dart';
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';
import 'package:zcode_mobile/features/conversation/chat_controller.dart';
import 'package:zcode_mobile/features/conversation/chat_transport.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';

import '../../support/fakes.dart';

const String _workspace =
    '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/smoke_ws1';

class _FakeConnectionClient extends EngineConnectionClient {
  _FakeConnectionClient(this.port, this.workspacePath);

  final int port;
  final String workspacePath;

  @override
  Future<EngineConnection> fetch() async {
    return EngineConnection(
      host: '127.0.0.1',
      port: port,
      token: 't',
      workspacePath: workspacePath,
    );
  }
}

void main() {
  test('旧 engineSessionId createSession 抛 UNIQUE constraint 时换新 id 成功，历史保留', () async {
    final _FakeSessionServer server = _FakeSessionServer();
    await server.start();
    addTearDown(server.close);

    final MemorySessionStore store = MemorySessionStore();
    final LocalSessionRepository repository = LocalSessionRepository(store: store);
    final ChatSession created = repository.create()
      ..engineSessionId = 'sess_old'
      ..blocks.add(
        ChatBlock(
          id: 'local-user-1',
          kind: ChatBlockKind.user,
          text: '历史消息',
          status: ChatBlockStatus.complete,
        ),
      );
    await repository.save(created);

    final FakeEngineBridge engine = FakeEngineBridge(const EngineStatus(state: EngineState.ready));
    final ChatController controller = ChatController(
      engine: engine,
      repository: repository,
      session: created,
      transportFactory: L2ChatTransportFactory(
        connectionClient: _FakeConnectionClient(server.port, _workspace),
      ),
    );
    addTearDown(controller.dispose);

    await controller.initialize();
    await Future<void>.delayed(Duration.zero);

    expect(controller.connection, ChatConnectionState.ready);
    expect(controller.session.engineSessionId, isNot('sess_old'));
    expect(controller.session.engineSessionId, startsWith('sess_'));
    expect(controller.session.blocks.any((ChatBlock b) => b.text == '历史消息'), isTrue);
    expect(server.createSessionIds, hasLength(2));
    expect(server.createSessionIds.first, 'sess_old');
    expect(server.createSessionIds.last, isNot('sess_old'));
  });

  test('旧 id 换新 id 重试仍失败时抛出明确错误，不吞掉真实原因', () async {
    final _FakeSessionServer server = _FakeSessionServer(failAllCreates: true);
    await server.start();
    addTearDown(server.close);

    final L2ChatTransportFactory factory = L2ChatTransportFactory(
      connectionClient: _FakeConnectionClient(server.port, _workspace),
    );
    final ChatSession session = ChatSession(
      id: 'local-1',
      createdAt: DateTime(2027, 1, 1),
      updatedAt: DateTime(2027, 1, 1),
      engineSessionId: 'sess_old',
    );

    await expectLater(
      factory.connect(session: session, onFrame: (_) {}, onClosed: (_) {}),
      throwsA(
        isA<ChatTransportException>()
            .having((ChatTransportException e) => e.message, 'message', contains('创建会话失败'))
            .having(
              (ChatTransportException e) => e.message,
              'message',
              contains('UNIQUE constraint'),
            ),
      ),
    );
    expect(server.createSessionIds, hasLength(2));
    expect(server.createSessionIds.first, 'sess_old');
    expect(server.createSessionIds.last, isNot('sess_old'));
  });

  test('非旧 id 失效类 RPC 错误不换新 id，直接抛出真实原因', () async {
    final _FakeSessionServer server = _FakeSessionServer(otherError: 'database is locked');
    await server.start();
    addTearDown(server.close);

    final L2ChatTransportFactory factory = L2ChatTransportFactory(
      connectionClient: _FakeConnectionClient(server.port, _workspace),
    );
    final ChatSession session = ChatSession(
      id: 'local-1',
      createdAt: DateTime(2027, 1, 1),
      updatedAt: DateTime(2027, 1, 1),
      engineSessionId: 'sess_old',
    );

    await expectLater(
      factory.connect(session: session, onFrame: (_) {}, onClosed: (_) {}),
      throwsA(
        isA<L2RpcException>().having(
          (L2RpcException e) => e.message,
          'message',
          'database is locked',
        ),
      ),
    );
    expect(server.createSessionIds, <String>['sess_old']);
  });
}

class _FakeSessionServer {
  _FakeSessionServer({this.failAllCreates = false, this.otherError});

  final bool failAllCreates;
  final String? otherError;
  final List<String> createSessionIds = <String>[];
  late HttpServer _server;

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
    final Object? rawArgs = reader.readValue();
    final List<Object?> args = rawArgs is List ? rawArgs.cast<Object?>() : <Object?>[];
    final int type = header[0]! as int;
    if (type != 100) return;
    final int id = header[1]! as int;
    final String method = header[3]! as String;
    final Map<String, Object?> params = args.isNotEmpty && args.first is Map
        ? Map<String, Object?>.from(args.first! as Map)
        : <String, Object?>{};
    switch (method) {
      case 'sendConversationCommandV4':
        final Map<String, Object?> envelope = Map<String, Object?>.from(params['envelope']! as Map);
        if (envelope['type'] == 'createSession') {
          final Map<String, Object?> payload = Map<String, Object?>.from(
            envelope['payload']! as Map,
          );
          final String sessionId = '${payload['sessionId']}';
          createSessionIds.add(sessionId);
          if (otherError != null) {
            socket.add(_encodeFrame(<Object?>[202, id], <String, Object?>{'message': otherError}));
            return;
          }
          if (failAllCreates || sessionId == 'sess_old') {
            socket.add(
              _encodeFrame(
                <Object?>[202, id],
                <String, Object?>{
                  'message': 'UNIQUE constraint failed: tasks.host_id, tasks.task_id',
                  'code': 'ERR_SQLITE_ERROR',
                },
              ),
            );
            return;
          }
        }
        socket.add(_encodeFrame(<Object?>[201, id], <String, Object?>{'status': 'accepted'}));
      case 'readTree':
        socket.add(_encodeFrame(<Object?>[201, id], <String, Object?>{'projects': <Object?>[]}));
      case 'saveProject':
        socket.add(
          _encodeFrame(
            <Object?>[201, id],
            <String, Object?>{
              'project': <String, Object?>{'id': 'project-1'},
            },
          ),
        );
      case 'prepareSession':
        socket.add(
          _encodeFrame(
            <Object?>[201, id],
            <String, Object?>{
              'projectId': 'project-1',
              'workspacePath': _workspace,
              'workspaceIdentity': 'remote:server:phone:$_workspace',
            },
          ),
        );
      case 'subscribeConversationV4':
        socket.add(
          _encodeFrame(
            <Object?>[201, id],
            <String, Object?>{'subscriptionId': 'sub-1', 'mode': 'snapshot', 'logEpoch': '1'},
          ),
        );
      default:
        socket.add(_encodeFrame(<Object?>[201, id], <String, Object?>{}));
    }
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
        final int length = readVql();
        return utf8.decode(read(length));
      case 4:
        final int length = readVql();
        return List<Object?>.generate(length, (_) => readValue());
      case 5:
        final int length = readVql();
        return jsonDecode(utf8.decode(read(length)));
      case 6:
        return readVql();
      default:
        throw StateError('unsupported vql type $type');
    }
  }
}
