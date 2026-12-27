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
      // Android 12+ 在后台禁止 startForegroundService：引擎仍是「已停止」而不是「未安装」。
      if (error.code == 'start-blocked') {
        _emit(EngineStatus(state: EngineState.stopped, detail: error.message ?? '应用在后台，无法启动引擎'));
      } else {
        _emit(EngineStatus(state: EngineState.failed, detail: error.message ?? error.code));
      }
    }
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

  /// 取一次原生快照（例如热重启后），避免 UI 停在"未安装"。
  Future<EngineStatus> refresh() async {
    try {
      final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>('status');
      if (raw != null) _emit(_decode(raw));
    } on MissingPluginException {
      _emit(const EngineStatus(state: EngineState.failed, detail: '当前平台没有本机引擎实现（仅 Android）'));
    } on PlatformException catch (error) {
      _emit(EngineStatus(state: EngineState.failed, detail: error.message ?? error.code));
    }
    return _status;
  }

  void dispose() {
    _disposed = true;
    _controller.close();
  }

  Future<dynamic> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'state':
        final Object? arguments = call.arguments;
        if (arguments is Map<Object?, Object?>) _emit(_decode(arguments));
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

  EngineStatus _decode(Map<Object?, Object?> map) {
    return EngineStatus(
      state: switch ('${map['state']}') {
        'stopped' => EngineState.stopped,
        'installing' => EngineState.installing,
        'starting' => EngineState.starting,
        'ready' => EngineState.ready,
        'failed' => EngineState.failed,
        _ => EngineState.notInstalled,
      },
      detail: '${map['detail'] ?? ''}',
      port: map['port'] is int ? map['port']! as int : null,
      releaseId: map['releaseId'] is String ? map['releaseId']! as String : null,
    );
  }
}

/// 全应用共用的默认桥接实例（顶层 final 是懒加载的）。
final EngineBridge defaultEngineBridge = PlatformEngineBridge();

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
