import 'dart:async';
import 'dart:convert';

import 'chat_models.dart';
import 'session_store.dart';
import 'session_summary.dart';

/// 全局最近一次真实回合的模型元数据：冷启动首帧即可展示，不必等重连。
class LastModelRecord {
  const LastModelRecord({
    this.providerId,
    this.modelId,
    this.requestedProviderId,
    this.requestedModelId,
    this.registryFallback = false,
  });

  factory LastModelRecord.fromSession(ChatSession session) => LastModelRecord(
    providerId: session.actualProviderId,
    modelId: session.actualModelId,
    requestedProviderId: session.requestedProviderId,
    requestedModelId: session.requestedModelId,
    registryFallback: session.registryFallback,
  );

  final String? providerId;
  final String? modelId;
  final String? requestedProviderId;
  final String? requestedModelId;
  final bool registryFallback;

  bool get hasModel => (modelId ?? '').trim().isNotEmpty;

  Map<String, Object?> toMap() => <String, Object?>{
    if (providerId != null) 'providerId': providerId,
    if (modelId != null) 'modelId': modelId,
    if (requestedProviderId != null) 'requestedProviderId': requestedProviderId,
    if (requestedModelId != null) 'requestedModelId': requestedModelId,
    if (registryFallback) 'registryFallback': true,
  };

  static LastModelRecord? fromMap(Map<Object?, Object?> map) {
    final LastModelRecord record = LastModelRecord(
      providerId: map['providerId'] is String ? map['providerId']! as String : null,
      modelId: map['modelId'] is String ? map['modelId']! as String : null,
      requestedProviderId: map['requestedProviderId'] is String
          ? map['requestedProviderId']! as String
          : null,
      requestedModelId: map['requestedModelId'] is String
          ? map['requestedModelId']! as String
          : null,
      registryFallback: map['registryFallback'] == true,
    );
    return record.hasModel ? record : null;
  }

  @override
  bool operator ==(Object other) =>
      other is LastModelRecord &&
      other.providerId == providerId &&
      other.modelId == modelId &&
      other.requestedProviderId == requestedProviderId &&
      other.requestedModelId == requestedModelId &&
      other.registryFallback == registryFallback;

  @override
  int get hashCode => Object.hash(
    providerId,
    modelId,
    requestedProviderId,
    requestedModelId,
    registryFallback,
  );
}

/// 会话列表来源；A 的首页/抽屉只读 [recent]，B1 对话页通过 [load]/[save] 读写全文。
abstract interface class SessionRepository {
  Future<List<SessionSummary>> recent({int limit = 3});

  Future<List<ChatSession>> list();

  Future<ChatSession?> load(String id);

  Future<void> save(ChatSession session);

  Future<void> delete(String id);

  ChatSession create();

  /// 全局最近实际模型（冷启动首帧模型展示的唯一来源）。
  Future<LastModelRecord?> lastModel();

  Future<void> saveLastModel(LastModelRecord record);
}

/// 无持久化实现：测试/平台缺失时保持 A 的真空态，绝不放假会话。
class EmptySessionRepository implements SessionRepository {
  const EmptySessionRepository();

  @override
  Future<List<SessionSummary>> recent({int limit = 3}) async => const <SessionSummary>[];

  @override
  Future<List<ChatSession>> list() async => const <ChatSession>[];

  @override
  Future<ChatSession?> load(String id) async => null;

  @override
  Future<void> save(ChatSession session) async {}

  @override
  Future<void> delete(String id) async {}

  @override
  Future<LastModelRecord?> lastModel() async => null;

  @override
  Future<void> saveLastModel(LastModelRecord record) async {}

  @override
  ChatSession create() => _newSession();
}

/// 本地 JSON 快照仓库：启动加载、按 updatedAt 倒序、保存时整份写回。
class LocalSessionRepository implements SessionRepository {
  LocalSessionRepository({SessionStore? store}) : _store = store ?? const ChannelSessionStore();

  static const int _schemaVersion = 1;

  final SessionStore _store;
  final List<ChatSession> _sessions = <ChatSession>[];
  LastModelRecord? _lastModel;
  Future<void>? _loading;
  Future<void> _writeChain = Future<void>.value();
  bool _loaded = false;

  @override
  Future<LastModelRecord?> lastModel() async {
    await _ensureLoaded();
    return _lastModel;
  }

  @override
  Future<void> saveLastModel(LastModelRecord record) async {
    await _ensureLoaded();
    final LastModelRecord next = _withLegacyFallback(record);
    if (!next.hasModel || _lastModel == next) return;
    _lastModel = next;
    await _persist();
  }

  /// 旧数据迁移：实际跑在 BYOK、请求的不是 BYOK，即账号选择未生效。
  static bool _legacyFallback(String? providerId, String? requestedProviderId) {
    final String provider = (providerId ?? '').trim().toLowerCase();
    final String requested = (requestedProviderId ?? '').trim().toLowerCase();
    return provider.startsWith('byok') && !requested.startsWith('byok');
  }

  static LastModelRecord _withLegacyFallback(LastModelRecord record) {
    if (record.registryFallback) return record;
    if (!_legacyFallback(record.providerId, record.requestedProviderId)) return record;
    return LastModelRecord(
      providerId: record.providerId,
      modelId: record.modelId,
      requestedProviderId: record.requestedProviderId,
      requestedModelId: record.requestedModelId,
      registryFallback: true,
    );
  }

  @override
  Future<List<SessionSummary>> recent({int limit = 3}) async {
    await _ensureLoaded();
    _sort();
    return _sessions
        .take(limit)
        .map((ChatSession session) => session.toSummary())
        .toList(growable: false);
  }

  @override
  Future<List<ChatSession>> list() async {
    await _ensureLoaded();
    _sort();
    return _sessions.map((ChatSession session) => session.copy()).toList(growable: false);
  }

  @override
  Future<ChatSession?> load(String id) async {
    await _ensureLoaded();
    for (final ChatSession session in _sessions) {
      if (session.id == id) {
        session.unread = false;
        session.updatedAt = DateTime.now();
        unawaited(_persist());
        return session.copy();
      }
    }
    return null;
  }

  @override
  Future<void> save(ChatSession session) async {
    await _ensureLoaded();
    final int index = _sessions.indexWhere((ChatSession item) => item.id == session.id);
    if (index >= 0) {
      _sessions[index] = session.copy();
    } else {
      _sessions.add(session.copy());
    }
    if (session.hasObservedModel) {
      _lastModel = LastModelRecord.fromSession(session);
    }
    _sort();
    await _persist();
  }

  @override
  Future<void> delete(String id) async {
    await _ensureLoaded();
    _sessions.removeWhere((ChatSession session) => session.id == id);
    await _persist();
  }

  @override
  ChatSession create() => _newSession();

  Future<void> _ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final String? raw = await _store.read();
      if (raw != null && raw.trim().isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        final Object? list = decoded is Map ? decoded['sessions'] : decoded;
        if (list is List) {
          for (final Object? item in list) {
            if (item is! Map) continue;
            final ChatSession? session = ChatSession.fromMap(Map<Object?, Object?>.from(item));
            if (session != null) {
              if (!session.registryFallback &&
                  _legacyFallback(session.actualProviderId, session.requestedProviderId)) {
                session.registryFallback = true;
              }
              _sessions.add(session);
            }
          }
        }
        final Object? rawLast = decoded is Map ? decoded['lastModel'] : null;
        if (rawLast is Map) {
          final LastModelRecord? record = LastModelRecord.fromMap(
            Map<Object?, Object?>.from(rawLast),
          );
          if (record != null) _lastModel = _withLegacyFallback(record);
        }
      }
      // 零消息会话（含旧版本遗留的「新会话」）迁移时无条件清理，抽屉不留空条目。
      _sessions.removeWhere((ChatSession session) => session.blocks.isEmpty);
    } on Object {
      // 损坏/旧格式不阻塞启动，按无会话处理，下一轮保存覆盖为新格式。
      _sessions.clear();
    } finally {
      _loaded = true;
    }
  }

  Future<void> _persist() {
    final String json = jsonEncode(<String, Object?>{
      'version': _schemaVersion,
      'sessions': _sessions.map((ChatSession session) => session.toMap()).toList(),
      if (_lastModel != null) 'lastModel': _lastModel!.toMap(),
    });
    _writeChain = _writeChain.then((_) => _store.write(json));
    return _writeChain;
  }

  void _sort() {
    _sessions.sort((ChatSession a, ChatSession b) => b.updatedAt.compareTo(a.updatedAt));
  }
}

ChatSession _newSession() {
  final DateTime now = DateTime.now();
  return ChatSession(
    id: 'sess_${now.microsecondsSinceEpoch}',
    createdAt: now,
    updatedAt: now,
    title: '新会话',
  );
}
