import 'dart:async';

import 'package:flutter/services.dart';
import 'package:zcode_mobile/core/model/model_observation.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';
import 'package:zcode_mobile/features/onboarding/device_check.dart';
import 'package:zcode_mobile/features/onboarding/device_check_channel.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';
import 'package:zcode_mobile/features/settings/appearance/appearance_store.dart';

/// 测试替身：回放给定引擎状态，记录启动/刷新次数。
class FakeEngineBridge implements EngineBridge {
  FakeEngineBridge(this._status, {this.readyOnStart = false});

  /// start() 是否像真实引擎一样进入 ready 并广播状态。
  final bool readyOnStart;

  EngineStatus _status;
  final StreamController<EngineStatus> _controller = StreamController<EngineStatus>.broadcast();
  int starts = 0;
  int refreshes = 0;
  int stops = 0;

  @override
  EngineStatus get status => _status;

  @override
  Stream<EngineStatus> get statusStream => _controller.stream;

  void emit(EngineStatus status) {
    _status = status;
    _controller.add(status);
  }

  @override
  Future<EngineStatus> refresh() async {
    refreshes += 1;
    return _status;
  }

  @override
  Future<void> start() async {
    starts += 1;
    if (readyOnStart) {
      emit(const EngineStatus(state: EngineState.ready, detail: '127.0.0.1:1'));
    }
  }

  @override
  Future<void> stop() async {
    stops += 1;
  }
}

/// 设备通道替身：不触达平台，按构造值返回。
class FakeDeviceChannel extends DeviceCheckChannel {
  FakeDeviceChannel({this.onboarded = true, this.factsValue});

  bool onboarded;
  DeviceFacts? factsValue;
  int marked = 0;

  @override
  Future<bool?> isOnboarded() async => onboarded;

  @override
  Future<DeviceFacts?> facts() async => factsValue;

  @override
  Future<void> markOnboarded() async {
    marked++;
    onboarded = true;
  }
}

/// 外观存储替身：记录写入顺序，便于断言持久化。
class MemoryAppearanceStore implements AppearanceStore {
  MemoryAppearanceStore([Map<String, Object?>? initial]) : values = initial ?? <String, Object?>{};

  Map<String, Object?> values;
  final List<Map<String, Object?>> writes = <Map<String, Object?>>[];

  @override
  Future<Map<Object?, Object?>?> read() async => Map<Object?, Object?>.from(values);

  @override
  Future<void> write(Map<String, Object?> next) async {
    writes.add(Map<String, Object?>.from(next));
    values = Map<String, Object?>.from(next);
  }
}

/// 工作区路径替身。
class FakeWorkspaceClient extends EngineWorkspaceClient {
  const FakeWorkspaceClient(this.path) : super(channel: _unused);

  static const MethodChannel _unused = MethodChannel('zmo/test-unused');

  final String? path;

  @override
  Future<String?> fetchPath() async => path;

  @override
  Future<WorkspaceInfo?> fetchInfo() async {
    final String? value = path;
    if (value == null || value.isEmpty) return null;
    final List<String> parts = value
        .split(RegExp(r'[\\/]'))
        .where((String p) => p.isNotEmpty)
        .toList();
    final String tail = parts.isEmpty ? value : parts.last;
    return WorkspaceInfo(path: value, name: tail, isDefault: tail == 'default');
  }

  @override
  Future<WorkspaceListResult> listWorkspaces() async {
    final WorkspaceInfo? info = await fetchInfo();
    if (info == null) {
      return const WorkspaceListResult(items: <WorkspaceOption>[], current: null);
    }
    final WorkspaceOption option = WorkspaceOption(
      name: info.name,
      path: info.path,
      isDefault: info.isDefault,
    );
    return WorkspaceListResult(items: <WorkspaceOption>[option], current: option);
  }

  @override
  Future<WorkspaceOption> setPath(String value) async {
    final String trimmed = value.trim();
    final String path = trimmed.startsWith('/')
        ? trimmed
        : '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/$trimmed';
    final List<String> parts = path.split('/').where((String p) => p.isNotEmpty).toList();
    final String tail = parts.isEmpty ? path : parts.last;
    return WorkspaceOption(name: tail, path: path, isDefault: tail == 'default');
  }

  @override
  Future<WorkspaceOption> createWorkspace(String name) async {
    return WorkspaceOption(
      name: name,
      path: '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/$name',
      isDefault: false,
    );
  }

  @override
  Future<WorkspaceOption> removeWorkspace(String name) async {
    return WorkspaceOption(
      name: 'default',
      path: '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/default',
      isDefault: true,
    );
  }

  @override
  Future<WorkspaceOption> resetWorkspace() async {
    return WorkspaceOption(
      name: 'default',
      path: '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/default',
      isDefault: true,
    );
  }
}

/// 会话仓库替身：默认返回空，验证真空态；也可注入真实摘要。
class FakeSessionRepository implements SessionRepository {
  FakeSessionRepository([this.items = const <SessionSummary>[]]);

  final List<SessionSummary> items;
  final List<ChatSession> sessions = <ChatSession>[];
  ModelObservation? lastModelValue;
  final StreamController<ModelObservation?> _observationEvents =
      StreamController<ModelObservation?>.broadcast();

  @override
  Future<List<SessionSummary>> recent({int limit = 3, bool includeArchived = false}) async =>
      items.where((SessionSummary item) => includeArchived || !item.archived).take(limit).toList();

  @override
  Future<ModelObservation?> lastModel() async => lastModelValue;

  @override
  Stream<ModelObservation?> get observations => _observationEvents.stream;

  @override
  Future<void> saveModelObservation(ModelObservation? observation) async {
    if (observation != null && (!observation.hasModel || observation.needsRefresh)) return;
    lastModelValue = observation;
    _observationEvents.add(observation);
  }

  @override
  Future<List<ChatSession>> list({bool includeArchived = false}) async =>
      includeArchived ? sessions : sessions.where((ChatSession item) => !item.archived).toList();

  @override
  Future<ChatSession?> load(String id) async {
    for (final ChatSession session in sessions) {
      if (session.id == id) return session;
    }
    return null;
  }

  @override
  Future<void> save(ChatSession session) async {
    final int index = sessions.indexWhere((ChatSession item) => item.id == session.id);
    if (index >= 0) {
      sessions[index] = session;
    } else {
      sessions.add(session);
    }
  }

  @override
  Future<void> delete(String id) async => sessions.removeWhere((ChatSession item) => item.id == id);

  @override
  Future<bool> rename(String id, String title) async {
    final String trimmed = title.trim();
    if (trimmed.isEmpty) return false;
    for (final ChatSession item in sessions) {
      if (item.id == id) {
        item
          ..title = trimmed
          ..titleLocked = true;
        return true;
      }
    }
    return false;
  }

  @override
  Future<void> setPinned(String id, bool pinned) async {
    for (final ChatSession item in sessions) {
      if (item.id == id) {
        if (pinned && item.archived) return;
        item.pinned = pinned;
      }
    }
  }

  @override
  Future<void> archive(String id) async {
    for (final ChatSession item in sessions) {
      if (item.id == id && !item.archived) {
        item
          ..archivedAt = DateTime.now().toIso8601String()
          ..pinned = false;
      }
    }
  }

  @override
  Future<void> unarchive(String id) async {
    for (final ChatSession item in sessions) {
      if (item.id == id) item.archivedAt = null;
    }
  }

  @override
  Future<List<SessionSummary>> search(
    String query, {
    bool includeArchived = false,
    int limit = 50,
  }) async {
    final String needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const <SessionSummary>[];
    final List<SessionSummary> results = <SessionSummary>[];
    for (final ChatSession item in sessions) {
      if (!includeArchived && item.archived) continue;
      final String? workspace = item.workspace;
      final bool workspaceHit =
          workspace != null &&
          (workspace.toLowerCase().contains(needle) ||
              workspaceDisplayName(workspace).toLowerCase().contains(needle));
      if (!workspaceHit && !item.title.toLowerCase().contains(needle)) continue;
      results.add(item.toSummary().withSnippet(workspaceHit ? '工作区：$workspace' : null));
      if (results.length >= limit) break;
    }
    return results;
  }

  @override
  ChatSession create({String? workspace}) {
    final DateTime now = DateTime.now();
    return ChatSession(
      id: 'sess_test_${now.microsecondsSinceEpoch}',
      createdAt: now,
      updatedAt: now,
      workspace: workspace,
    );
  }
}

DeviceFacts deviceFacts({
  int sdkInt = 34,
  int availableBytes = 4 * 1024 * 1024 * 1024,
  int totalMemBytes = 8 * 1024 * 1024 * 1024,
}) {
  return DeviceFacts(
    sdkInt: sdkInt,
    abis: const <String>['arm64-v8a'],
    availableBytes: availableBytes,
    totalMemBytes: totalMemBytes,
  );
}
