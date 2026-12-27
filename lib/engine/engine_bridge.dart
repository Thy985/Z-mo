/// 本机 Agent 引擎的桥接边界。
///
/// UI 只依赖这里的状态语义，不直接碰平台通道；Android 侧负责安装运行时、在 PRoot 里拉起
/// 官方 Server CLI 并做 L0 健康检查（见 `android/.../engine/EngineController.kt`）。
library;

import 'package:flutter/foundation.dart';

/// 引擎生命周期状态，与原生侧 `zmo/engine` 通道的 `state` 字段一一对应。
enum EngineState {
  /// 还没有可用的运行时（首次启动）。
  notInstalled,

  /// 运行时已安装，引擎当前未运行（用户停止、或后台被系统拒绝启动）。
  stopped,

  /// 正在校验并解压运行时。
  installing,

  /// 运行时已就绪，正在拉起 Server CLI 并等 status.json 报告 ready。
  starting,

  /// L0 健康检查通过，可以发起会话（RPC 客户端属后续批次）。
  ready,

  /// 安装或启动失败。
  failed,
}

@immutable
class EngineStatus {
  const EngineStatus({required this.state, this.detail = '', this.port, this.releaseId});

  final EngineState state;

  /// 面向用户的一句话说明（失败时是原因）。
  final String detail;

  /// 就绪时 Server Core 监听的本机端口。
  final int? port;

  /// 当前生效的运行时 release id（`版本-target-归档sha12`）。
  final String? releaseId;

  static const EngineStatus initial = EngineStatus(
    state: EngineState.notInstalled,
    detail: '运行时未安装',
  );

  EngineStatus copyWith({EngineState? state, String? detail, int? port, String? releaseId}) {
    return EngineStatus(
      state: state ?? this.state,
      detail: detail ?? this.detail,
      port: port ?? this.port,
      releaseId: releaseId ?? this.releaseId,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is EngineStatus &&
        other.state == state &&
        other.detail == detail &&
        other.port == port &&
        other.releaseId == releaseId;
  }

  @override
  int get hashCode => Object.hash(state, detail, port, releaseId);
}

abstract interface class EngineBridge {
  /// 当前快照，用于构建首帧。
  EngineStatus get status;

  /// 状态变化流（原生侧推送）。
  Stream<EngineStatus> get statusStream;

  /// 幂等启动：安装（如需要）→ 启动 → L0 健康检查；进行中重复调用会被忽略。
  Future<void> start();

  /// 结束引擎进程。
  Future<void> stop();
}
