import 'dart:async';

import 'package:flutter/services.dart';

import 'engine_bridge.dart';
import 'l2_rpc_client.dart';

/// 真实平台实现：状态由 Android 侧 `zmo/engine` 通道推送，这里只做映射与广播。
///
/// 日志不在此通道回传 UI——原生侧把完整输出写进 logcat（tag: `ZmoEngine`），
/// 界面只关心状态与失败原因。
class PlatformEngineBridge implements EngineBridge {
  PlatformEngineBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName) {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static const String _channelName = 'zmo/engine';

  final MethodChannel _channel;
  final StreamController<EngineStatus> _controller = StreamController<EngineStatus>.broadcast();

  EngineStatus _status = EngineStatus.initial;
  bool _disposed = false;

  @override
  EngineStatus get status => _status;

  @override
  Stream<EngineStatus> get statusStream => _controller.stream;

  @override
  Future<void> start() async {
    try {
      await _channel.invokeMethod<bool>('start');
    } on MissingPluginException {
      _emit(const EngineStatus(state: EngineState.failed, detail: '当前平台没有本机引擎实现（仅 Android）'));
    } on PlatformException catch (error) {
      // Android 12+ 在后台禁止 startForegroundService：引擎仍是「已停止」而不是「未准备」。
      if (error.code == 'start-blocked') {
        _emit(EngineStatus(state: EngineState.stopped, detail: error.message ?? '应用在后台，无法启动引擎'));
      } else {
        _emit(EngineStatus(state: EngineState.failed, detail: error.message ?? error.code));
      }
    }
  }

  @override
  Future<EngineStatus> refresh() async {
    try {
      final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>('status');
      if (raw != null) _emit(EngineStatus.fromNative(raw));
    } on MissingPluginException {
      _emit(const EngineStatus(state: EngineState.failed, detail: '当前平台没有本机引擎实现（仅 Android）'));
    } on PlatformException catch (error) {
      _emit(EngineStatus(state: EngineState.failed, detail: error.message ?? error.code));
    }
    return _status;
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<bool>('stop');
    } on MissingPluginException {
      // 无原生实现时无事可做。
    } on PlatformException catch (error) {
      _emit(EngineStatus(state: EngineState.failed, detail: error.message ?? error.code));
    }
  }

  /// 上报 Dart 侧是否有活跃回合：原生停止引擎时据此标记 turnInterrupted。
  Future<void> reportTurnActive(bool active) async {
    try {
      await _channel.invokeMethod<bool>('turnActive', <String, Object?>{'active': active});
    } on MissingPluginException {
      // 测试/非 Android 平台无原生实现。
    } on PlatformException {
      // 上报失败不影响聊天主链路；原生仍可用 status.json 的 runningTaskCount 兜底。
    }
  }

  void dispose() {
    _disposed = true;
    _controller.close();
  }

  Future<dynamic> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'state':
        final Object? arguments = call.arguments;
        if (arguments is Map<Object?, Object?>) _emit(EngineStatus.fromNative(arguments));
      case 'log':
        // 日志以 logcat 为准，UI 不需要逐行消费。
        return null;
    }
    return null;
  }

  void _emit(EngineStatus next) {
    _status = next;
    if (!_disposed) _controller.add(next);
  }
}

/// 全应用共用的默认桥接实例（顶层 final 是懒加载的）。
final EngineBridge defaultEngineBridge = PlatformEngineBridge();

/// 当前工作区信息（原生 `workspace` 通道）。
class WorkspaceInfo {
  const WorkspaceInfo({
    required this.path,
    required this.name,
    required this.isDefault,
    this.fallbackReason,
  });

  final String path;
  final String name;
  final bool isDefault;

  /// 冷启动回退默认时的原因（仅回退后非空，供设置页提示）。
  final String? fallbackReason;

  static WorkspaceInfo? fromMap(Map<Object?, Object?>? map) {
    if (map == null) return null;
    final String path = '${map['path'] ?? ''}'.trim();
    if (path.isEmpty) return null;
    final String rawName = '${map['name'] ?? ''}'.trim();
    final String name = rawName.isEmpty ? _tailName(path) : rawName;
    final String? reason = '${map['fallbackReason'] ?? ''}'.trim().isEmpty
        ? null
        : '${map['fallbackReason']}'.trim();
    return WorkspaceInfo(
      path: path,
      name: name,
      isDefault: map['isDefault'] == true || name == 'default',
      fallbackReason: reason,
    );
  }

  static String _tailName(String path) {
    final List<String> parts = path
        .split(RegExp(r'[\\/]'))
        .where((String part) => part.isNotEmpty)
        .toList(growable: false);
    return parts.isEmpty ? path : parts.last;
  }
}

/// 工作区列表项。
class WorkspaceOption {
  const WorkspaceOption({required this.path, required this.name, required this.isDefault});

  final String path;
  final String name;
  final bool isDefault;

  static WorkspaceOption? fromMap(Map<Object?, Object?>? map) {
    if (map == null) return null;
    final String path = '${map['path'] ?? ''}'.trim();
    if (path.isEmpty) return null;
    final String rawName = '${map['name'] ?? ''}'.trim();
    final String name = rawName.isEmpty ? WorkspaceInfo._tailName(path) : rawName;
    return WorkspaceOption(
      path: path,
      name: name,
      isDefault: map['isDefault'] == true || name == 'default',
    );
  }
}

/// 工作区列表 + 当前项 + 回退原因。
class WorkspaceListResult {
  const WorkspaceListResult({required this.items, required this.current, this.fallbackReason});

  final List<WorkspaceOption> items;
  final WorkspaceOption? current;
  final String? fallbackReason;
}

/// 工作区切换/校验失败：message 为原生给出的中文原因，code 为稳定错误码。
class WorkspaceChangeException implements Exception {
  const WorkspaceChangeException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

/// 读取/切换当前工作区；与引擎运行态无关，首页抬头/设置页/工作区页共用同一通道。
class EngineWorkspaceClient {
  const EngineWorkspaceClient({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(PlatformEngineBridge._channelName);

  final MethodChannel _channel;

  Future<String?> fetchPath() async {
    final WorkspaceInfo? info = await fetchInfo();
    return info?.path;
  }

  Future<WorkspaceInfo?> fetchInfo() async {
    try {
      final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>(
        'workspace',
      );
      return WorkspaceInfo.fromMap(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<WorkspaceListResult> listWorkspaces() async {
    try {
      final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>(
        'workspace.list',
      );
      if (raw == null) {
        return const WorkspaceListResult(items: <WorkspaceOption>[], current: null);
      }
      final List<WorkspaceOption> items = <WorkspaceOption>[];
      final Object? rawItems = raw['items'];
      if (rawItems is List) {
        for (final Object? item in rawItems) {
          if (item is! Map) continue;
          final WorkspaceOption? option = WorkspaceOption.fromMap(Map<Object?, Object?>.from(item));
          if (option != null) items.add(option);
        }
      }
      final WorkspaceOption? current = raw['current'] is Map
          ? WorkspaceOption.fromMap(Map<Object?, Object?>.from(raw['current']! as Map))
          : null;
      final String? reason = '${raw['fallbackReason'] ?? ''}'.trim().isEmpty
          ? null
          : '${raw['fallbackReason']}'.trim();
      return WorkspaceListResult(items: items, current: current, fallbackReason: reason);
    } on MissingPluginException {
      return const WorkspaceListResult(items: <WorkspaceOption>[], current: null);
    } on PlatformException catch (error) {
      throw WorkspaceChangeException(error.message ?? '读取工作区列表失败', code: error.code);
    }
  }

  Future<WorkspaceOption> setPath(String value) async {
    final Map<Object?, Object?>? raw = await _invokeOption('workspace.set', <String, Object?>{
      'path': value,
    });
    final WorkspaceOption? option = WorkspaceOption.fromMap(raw);
    if (option == null) throw const WorkspaceChangeException('工作区切换失败');
    return option;
  }

  Future<WorkspaceOption> createWorkspace(String name) async {
    final Map<Object?, Object?>? raw = await _invokeOption('workspace.create', <String, Object?>{
      'name': name,
    });
    final WorkspaceOption? option = WorkspaceOption.fromMap(raw);
    if (option == null) throw const WorkspaceChangeException('新建工作区失败');
    return option;
  }

  Future<WorkspaceOption> removeWorkspace(String name) async {
    try {
      final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>(
        'workspace.remove',
        <String, Object?>{'name': name},
      );
      final Object? current = raw?['current'];
      final WorkspaceOption? option = current is Map
          ? WorkspaceOption.fromMap(Map<Object?, Object?>.from(current))
          : null;
      if (option == null) throw const WorkspaceChangeException('移除工作区失败');
      return option;
    } on PlatformException catch (error) {
      throw WorkspaceChangeException(error.message ?? '移除工作区失败', code: error.code);
    }
  }

  Future<WorkspaceOption> resetWorkspace() async {
    final Map<Object?, Object?>? raw = await _invokeOption('workspace.reset', null);
    final WorkspaceOption? option = WorkspaceOption.fromMap(raw);
    if (option == null) throw const WorkspaceChangeException('恢复默认工作区失败');
    return option;
  }

  Future<Map<Object?, Object?>?> _invokeOption(String method, Map<String, Object?>? args) async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>(method, args);
    } on MissingPluginException {
      throw const WorkspaceChangeException('当前平台不支持更改工作区');
    } on PlatformException catch (error) {
      throw WorkspaceChangeException(error.message ?? '工作区操作失败', code: error.code);
    }
  }
}

/// 读取 L2 连接信息（端口 + `run/ingress-token` + 默认工作目录）。
///
/// 与状态通道同一个原生 handler，但单独成类：状态接口不为 UI 验证页扩容。
class EngineConnectionClient {
  const EngineConnectionClient({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(PlatformEngineBridge._channelName);

  final MethodChannel _channel;

  Future<EngineConnection> fetch() async {
    final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>(
      'connection',
    );
    if (raw == null) throw StateError('原生侧没有返回连接信息');
    return EngineConnection(
      host: '${raw['host'] ?? '127.0.0.1'}',
      port: (raw['port'] as num?)?.toInt() ?? 0,
      token: '${raw['token'] ?? ''}',
      workspacePath: '${raw['workspacePath'] ?? ''}',
    );
  }
}
