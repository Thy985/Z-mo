import 'dart:async';
import 'dart:convert';

import '../../core/model/effective_model_store.dart' show ModelObservationSource;
import '../../core/model/model_observation.dart';
import 'chat_models.dart';
import 'session_store.dart';
import 'session_summary.dart';

/// 会话列表来源；A 的首页/抽屉只读 [recent]，B1 对话页通过 [load]/[save] 读写全文。
///
/// 全局「当前生效模型」只由 [saveModelObservation] 单写者维护：保存/打开会话不再顺带改它。
abstract interface class SessionRepository implements ModelObservationSource {
  Future<List<SessionSummary>> recent({int limit = 3, bool includeArchived = false});

  Future<List<ChatSession>> list({bool includeArchived = false});

  Future<ChatSession?> load(String id);

  Future<void> save(ChatSession session);

  Future<void> delete(String id);

  /// 重命名：trim 后为空拒绝；超过 40 字截断；置 titleLocked；不改 updatedAt/unread。
  Future<bool> rename(String id, String title);

  /// 置顶：不改 updatedAt；归档会话不能置顶。
  Future<void> setPinned(String id, bool pinned);

  /// 软归档：不改 updatedAt/unread，归档时取消置顶。
  Future<void> archive(String id);

  Future<void> unarchive(String id);

  /// 搜索标题 + 预览 + user/assistant 正文；默认不含归档；不落盘不写日志。
  Future<List<SessionSummary>> search(String query, {bool includeArchived = false, int limit = 50});

  ChatSession create({String? workspace});

  /// 全局最近实际模型（冷启动首帧模型展示的唯一来源）。
  @override
  Future<ModelObservation?> lastModel();

  /// 唯一写者：真实回合观测落盘并广播给 [EffectiveModelStore]。
  ///
  /// 传 null 表示清除（用户切回账号默认：无可信实际模型，交回账号/registry 重新裁决）。
  Future<void> saveModelObservation(ModelObservation? observation);
}

/// 无持久化实现：测试/平台缺失时保持 A 的真空态，绝不放假会话。
class EmptySessionRepository implements SessionRepository {
  const EmptySessionRepository();

  @override
  Future<List<SessionSummary>> recent({int limit = 3, bool includeArchived = false}) async =>
      const <SessionSummary>[];

  @override
  Future<List<ChatSession>> list({bool includeArchived = false}) async => const <ChatSession>[];

  @override
  Future<ChatSession?> load(String id) async => null;

  @override
  Future<void> save(ChatSession session) async {}

  @override
  Future<void> delete(String id) async {}

  @override
  Future<bool> rename(String id, String title) async => false;

  @override
  Future<void> setPinned(String id, bool pinned) async {}

  @override
  Future<void> archive(String id) async {}

  @override
  Future<void> unarchive(String id) async {}

  @override
  Future<List<SessionSummary>> search(
    String query, {
    bool includeArchived = false,
    int limit = 50,
  }) async => const <SessionSummary>[];

  @override
  Future<ModelObservation?> lastModel() async => null;

  @override
  Stream<ModelObservation?> get observations => const Stream<ModelObservation?>.empty();

  @override
  Future<void> saveModelObservation(ModelObservation? observation) async {}

  @override
  ChatSession create({String? workspace}) => _newSession(workspace: workspace);
}

/// 本地 JSON 快照仓库：启动加载、按 updatedAt 倒序、保存时整份写回。
///
/// v2 起会话模型字段收敛为 `turnModel`，全局模型单独存 `modelObservation`；
/// v1 快照做幂等迁移：缺字段的记录标记 needsRefresh，由当前账号/registry 重新裁决。
/// v3 只新增可选字段（用户块附件元数据、回合 diff），旧记录按无附件/无 diff 读取，
/// 首次落盘即写成 v3；v4 再新增可选管理字段（pinned/archivedAt/titleLocked/queuedTurn），
/// v3→v4 只补默认值、幂等写回一次，不改写模型观测/消息块/草稿；v5 新增可选
/// `workspace`（创建时工作区名），v4→v5 仅补默认值（缺失读为 null=未记录），
/// 幂等写回一次，不改写其它字段。不做破坏性改写。
class LocalSessionRepository implements SessionRepository {
  LocalSessionRepository({SessionStore? store}) : _store = store ?? const ChannelSessionStore();

  static const int _schemaVersion = 5;

  final SessionStore _store;
  final List<ChatSession> _sessions = <ChatSession>[];
  final StreamController<ModelObservation?> _observationEvents =
      StreamController<ModelObservation?>.broadcast();
  ModelObservation? _observation;
  Future<void>? _loading;
  Future<void> _writeChain = Future<void>.value();
  bool _loaded = false;

  @override
  Future<ModelObservation?> lastModel() async {
    await _ensureLoaded();
    return _observation;
  }

  @override
  Stream<ModelObservation?> get observations => _observationEvents.stream;

  @override
  Future<void> saveModelObservation(ModelObservation? observation) async {
    await _ensureLoaded();
    if (observation == null) {
      if (_observation == null) return;
      _observation = null;
      await _persist();
      if (!_observationEvents.isClosed) _observationEvents.add(null);
      return;
    }
    // 只接受真实回合观测：缺字段/needsRefresh 的记录不得成为全局事实。
    if (!observation.hasModel || observation.needsRefresh) return;
    if (_sameObservation(observation, _observation)) return;
    _observation = observation;
    await _persist();
    if (!_observationEvents.isClosed) _observationEvents.add(observation);
  }

  @override
  Future<List<SessionSummary>> recent({int limit = 3, bool includeArchived = false}) async {
    await _ensureLoaded();
    _sort();
    return _sessions
        .where((ChatSession session) => includeArchived || !session.archived)
        .take(limit)
        .map((ChatSession session) => session.toSummary())
        .toList(growable: false);
  }

  @override
  Future<List<ChatSession>> list({bool includeArchived = false}) async {
    await _ensureLoaded();
    _sort();
    return _sessions
        .where((ChatSession session) => includeArchived || !session.archived)
        .map((ChatSession session) => session.copy())
        .toList(growable: false);
  }

  @override
  Future<ChatSession?> load(String id) async {
    await _ensureLoaded();
    for (final ChatSession session in _sessions) {
      if (session.id == id) {
        // 打开会话只清未读：不改 updatedAt、不写全局模型、不落盘。
        session.unread = false;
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
  Future<bool> rename(String id, String title) async {
    await _ensureLoaded();
    final String trimmed = title.trim();
    if (trimmed.isEmpty) return false;
    final String clipped = trimmed.runes.length > 40
        ? String.fromCharCodes(trimmed.runes.take(40))
        : trimmed;
    final int index = _sessions.indexWhere((ChatSession session) => session.id == id);
    if (index < 0) return false;
    _sessions[index]
      ..title = clipped
      ..titleLocked = true;
    await _persist();
    return true;
  }

  @override
  Future<void> setPinned(String id, bool pinned) async {
    await _ensureLoaded();
    final int index = _sessions.indexWhere((ChatSession session) => session.id == id);
    if (index < 0) return;
    final ChatSession session = _sessions[index];
    // 归档会话不能置顶；状态未变不落盘。
    if (pinned && session.archived) return;
    if (session.pinned == pinned) return;
    session.pinned = pinned;
    await _persist();
  }

  @override
  Future<void> archive(String id) async {
    await _ensureLoaded();
    final int index = _sessions.indexWhere((ChatSession session) => session.id == id);
    if (index < 0) return;
    final ChatSession session = _sessions[index];
    if (session.archived) return;
    session
      ..archivedAt = DateTime.now().toIso8601String()
      ..pinned = false;
    await _persist();
  }

  @override
  Future<void> unarchive(String id) async {
    await _ensureLoaded();
    final int index = _sessions.indexWhere((ChatSession session) => session.id == id);
    if (index < 0) return;
    final ChatSession session = _sessions[index];
    if (!session.archived) return;
    session.archivedAt = null;
    await _persist();
  }

  @override
  Future<List<SessionSummary>> search(
    String query, {
    bool includeArchived = false,
    int limit = 50,
  }) async {
    await _ensureLoaded();
    final String trimmed = query.trim();
    if (trimmed.isEmpty || limit <= 0) return const <SessionSummary>[];
    final String needle = trimmed.toLowerCase();
    _sort();
    final List<SessionSummary> results = <SessionSummary>[];
    for (final ChatSession session in _sessions) {
      if (!includeArchived && session.archived) continue;
      final String? snippet = _searchSnippet(session, needle);
      if (snippet == null) continue;
      results.add(session.toSummary().withSnippet(snippet));
      if (results.length >= limit) break;
    }
    return results;
  }

  /// 只搜标题、预览、user/assistant 正文与工作区名；tool/diff/reasoning 与草稿不参与。
  static String? _searchSnippet(ChatSession session, String needle) {
    // 工作区名命中：片段显示「工作区：xxx」，优先于标题/正文命中。
    final String? workspace = session.workspace;
    if (workspace != null && workspace.trim().isNotEmpty) {
      final String raw = workspace.toLowerCase();
      final String display = workspaceDisplayName(workspace).toLowerCase();
      if (raw.contains(needle) || display.contains(needle)) {
        return '工作区：$workspace';
      }
    }
    final List<String> candidates = <String>[];
    if (session.title.trim().isNotEmpty) candidates.add(session.title);
    final List<String> messageTexts = <String>[];
    for (final ChatBlock block in session.blocks) {
      if (block.kind != ChatBlockKind.user && block.kind != ChatBlockKind.assistant) continue;
      final String text = block.text;
      if (text.trim().isEmpty) continue;
      candidates.add(text);
      messageTexts.add(text);
    }
    // 预览可能来自 tool/diff；只有能追溯到 user/assistant 正文时才纳入搜索。
    final String preview = session.lastPreview.trim();
    if (preview.isNotEmpty &&
        messageTexts.any((String text) => text.contains(preview) || preview.contains(text))) {
      candidates.add(preview);
    }
    for (final String text in candidates) {
      final int index = text.toLowerCase().indexOf(needle);
      if (index < 0) continue;
      if (text.length <= 80) return text;
      int start = index - 20;
      if (start < 0) start = 0;
      if (start + 80 > text.length) start = text.length - 80;
      return text.substring(start, start + 80);
    }
    return null;
  }

  @override
  ChatSession create({String? workspace}) => _newSession(workspace: workspace);

  Future<void> _ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    bool migrated = false;
    try {
      final String? raw = await _store.read();
      if (raw != null && raw.trim().isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        final int version = decoded is Map && decoded['version'] is num
            ? (decoded['version']! as num).toInt()
            : 1;
        final Object? list = decoded is Map ? decoded['sessions'] : decoded;
        if (list is List) {
          for (final Object? item in list) {
            if (item is! Map) continue;
            final ChatSession? session = ChatSession.fromMap(Map<Object?, Object?>.from(item));
            if (session == null) continue;
            if (version < 2) {
              // v1 会话的模型字段（含平铺 actualProviderId/actualModelId）一律不可信：
              // 有 model 也要标 needsRefresh，由当前账号/registry 重新裁决。
              session.turnModel = session.turnModel.toMap().isEmpty
                  ? TurnModel.unknown
                  : session.turnModel.copyWith(needsRefresh: true);
              migrated = true;
            } else if (version < _schemaVersion) {
              // v2/v3/v4 → v5：只补可选字段默认值（workspace 缺失读为 null），
              // 不动 turnModel/观测/消息块/草稿/排队/置顶/归档/标题锁。
              migrated = true;
            }
            _sessions.add(session);
          }
        }
        if (decoded is Map) {
          final Object? rawObservation = decoded['modelObservation'] ?? decoded['lastModel'];
          if (rawObservation is Map) {
            final ModelObservation? parsed = ModelObservation.fromMap(
              Map<Object?, Object?>.from(rawObservation),
            );
            if (parsed != null) {
              // v1 记录没有 registryFallback/observedAt：标 needsRefresh，交给当前账号重新裁决。
              _observation = _migrateObservation(
                parsed,
                version: version,
                raw: Map<Object?, Object?>.from(rawObservation),
              );
              // v2 早期版本缺选择来源：补写一次，二次加载不再改写。
              if (!rawObservation.containsKey('selectionSource')) migrated = true;
            }
          }
          if (version < _schemaVersion) migrated = true;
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
    if (migrated) {
      // 幂等：迁移后写成 v5，再次打开看到 version=5 就不再改写。
      await _persist();
    }
  }

  Future<void> _persist() {
    final String json = jsonEncode(<String, Object?>{
      'version': _schemaVersion,
      'sessions': _sessions.map((ChatSession session) => session.toMap()).toList(),
      if (_observation != null) 'modelObservation': _observation!.toMap(),
    });
    _writeChain = _writeChain.then((_) => _store.write(json));
    return _writeChain;
  }

  /// 去重只看稳定字段；observedAt 每次都新，不能参与比较。
  /// 旧观测迁移：
  /// - v1 记录标记 needsRefresh（不默认可信）；
  /// - 缺 selectionSource 且实际落点 BYOK 的旧 v2 记录，保守视为 fallback，
  ///   不能继续当作「用户主动选择 BYOK」（真机回退来源丢失的根因）。
  static ModelObservation _migrateObservation(
    ModelObservation parsed, {
    required int version,
    required Map<Object?, Object?> raw,
  }) {
    final bool missingSource = !raw.containsKey('selectionSource');
    final bool byokActual = (parsed.providerId ?? '').startsWith('byok');
    final ModelSelectionSource source = missingSource && byokActual
        ? ModelSelectionSource.fallback
        : parsed.selectionSource;
    return ModelObservation(
      providerId: parsed.providerId,
      modelId: parsed.modelId,
      requestedProviderId: parsed.requestedProviderId,
      requestedModelId: parsed.requestedModelId,
      registryFallback: parsed.registryFallback,
      selectionSource: source,
      observedAt: parsed.observedAt,
      needsRefresh: version < 2 || parsed.needsRefresh,
    );
  }

  static bool _sameObservation(ModelObservation? a, ModelObservation? b) =>
      a != null &&
      b != null &&
      a.providerId == b.providerId &&
      a.modelId == b.modelId &&
      a.requestedProviderId == b.requestedProviderId &&
      a.requestedModelId == b.requestedModelId &&
      a.registryFallback == b.registryFallback &&
      a.selectionSource == b.selectionSource;

  void _sort() {
    _sessions.sort((ChatSession a, ChatSession b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
  }
}

ChatSession _newSession({String? workspace}) {
  final DateTime now = DateTime.now();
  return ChatSession(
    id: 'sess_${now.microsecondsSinceEpoch}',
    createdAt: now,
    updatedAt: now,
    title: '新会话',
    workspace: workspace,
  );
}
