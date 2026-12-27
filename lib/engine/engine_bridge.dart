/// 本机 Agent 引擎的桥接边界。
///
/// UI 只依赖这里的状态语义，不直接碰平台通道；Android 侧负责安装运行时、在 PRoot 里拉起
/// 官方 Server CLI 并做 L0 健康检查（见 `android/.../engine/EngineController.kt`）。
library;

import 'package:flutter/foundation.dart';

/// 引擎生命周期状态，与原生侧 `zmo/engine` 通道的 `state` 字段一一对应。
///
/// M2 完整状态机：未准备 → 准备中 → 就绪 → 启动中 → 运行中 → 停止中 → 已停止；
/// 任一阶段可进入 [failed]。旧通道值 `not_installed / installing / ready`
/// 会映射到同一套枚举（未准备 / 准备中 / 运行中），UI 不再区分新旧。
enum EngineState {
  /// 还没有可用的运行时（首次启动）。
  notInstalled,

  /// 正在校验并解压运行时。
  installing,

  /// 运行时已准备完成，引擎尚未启动。
  prepared,

  /// 运行时已就绪，正在拉起 Server CLI 并等待 status.json 报告 ready。
  starting,

  /// L0 健康检查通过，引擎正在运行。
  ready,

  /// 正在结束引擎进程树。
  stopping,

  /// 运行时已准备，引擎当前未运行（用户停止、后台空闲停止、或启动被系统拒绝）。
  stopped,

  /// 准备、启动、停止或崩溃恢复失败。
  failed;

  /// 运行中（L0 已通过）。
  bool get isRunning => this == EngineState.ready;

  /// 正在迁移，UI 显示进度而不是终端操作。
  bool get isBusy =>
      this == EngineState.installing ||
      this == EngineState.starting ||
      this == EngineState.stopping;

  /// 原生 wire 值 → 枚举；兼容升级前的 `not_installed / installing / ready`。
  static EngineState fromWire(String value) => switch (value) {
    'not_prepared' || 'not_installed' => EngineState.notInstalled,
    'preparing' || 'installing' => EngineState.installing,
    'prepared' => EngineState.prepared,
    'starting' => EngineState.starting,
    'running' || 'ready' => EngineState.ready,
    'stopping' => EngineState.stopping,
    'stopped' => EngineState.stopped,
    'failed' || 'abnormal' => EngineState.failed,
    _ => EngineState.notInstalled,
  };
}

@immutable
class EngineStatus {
  const EngineStatus({
    required this.state,
    this.detail = '',
    this.reasonCode,
    this.port,
    this.releaseId,
    this.runningTaskCount = 0,
    this.restartCount = 0,
    this.lastExitReason,
    this.turnInterrupted = false,
    this.autoStartAllowed = true,
  });

  final EngineState state;

  /// 面向用户的一句话说明（失败时是原因的人话）。
  final String detail;

  /// 异常原因码（`port_unavailable` / `crash_restart_exhausted` 等），正常状态为空。
  final String? reasonCode;

  /// 就绪时 Server Core 监听的本机端口。
  final int? port;

  /// 当前生效的运行时 release id（`版本-target-归档sha12`）。
  final String? releaseId;

  /// 引擎自己报告的运行中回合数（官方 status.json 的 `runningTaskCount`）。
  final int runningTaskCount;

  /// 本进程内已用掉的崩溃自动重启次数（0–2）。
  final int restartCount;

  /// 最近一次非用户退出的原因摘要，用于诊断与「已中断」提示。
  final String? lastExitReason;

  /// 上次停止/崩溃时仍有回合在跑：客户端只提示已中断，不回放命令。
  final bool turnInterrupted;

  /// 原生侧是否允许回到前台自动启动（用户手动停止后为 false）。
  final bool autoStartAllowed;

  static const EngineStatus initial = EngineStatus(
    state: EngineState.notInstalled,
    detail: '运行时未准备',
  );

  EngineStatus copyWith({
    EngineState? state,
    String? detail,
    String? reasonCode,
    int? port,
    String? releaseId,
    int? runningTaskCount,
    int? restartCount,
    String? lastExitReason,
    bool? turnInterrupted,
    bool? autoStartAllowed,
  }) {
    return EngineStatus(
      state: state ?? this.state,
      detail: detail ?? this.detail,
      reasonCode: reasonCode ?? this.reasonCode,
      port: port ?? this.port,
      releaseId: releaseId ?? this.releaseId,
      runningTaskCount: runningTaskCount ?? this.runningTaskCount,
      restartCount: restartCount ?? this.restartCount,
      lastExitReason: lastExitReason ?? this.lastExitReason,
      turnInterrupted: turnInterrupted ?? this.turnInterrupted,
      autoStartAllowed: autoStartAllowed ?? this.autoStartAllowed,
    );
  }

  /// 原生 `state` 事件解码；单独成静态方法便于单测。
  static EngineStatus fromNative(Map<Object?, Object?> map) {
    final Object? rawCount = map['runningTaskCount'];
    final Object? rawRestarts = map['restartCount'];
    final Object? rawPort = map['port'];
    final Object? rawReason = map['reasonCode'];
    final Object? rawExit = map['lastExitReason'];
    return EngineStatus(
      state: EngineState.fromWire('${map['state']}'),
      detail: '${map['detail'] ?? ''}',
      reasonCode: rawReason is String && rawReason.isNotEmpty ? rawReason : null,
      port: rawPort is num ? rawPort.toInt() : null,
      releaseId: map['releaseId'] is String ? map['releaseId']! as String : null,
      runningTaskCount: rawCount is num ? rawCount.toInt() : 0,
      restartCount: rawRestarts is num ? rawRestarts.toInt() : 0,
      lastExitReason: rawExit is String && rawExit.isNotEmpty ? rawExit : null,
      turnInterrupted: map['turnInterrupted'] == true,
      autoStartAllowed: map['autoStartAllowed'] != false,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is EngineStatus &&
        other.state == state &&
        other.detail == detail &&
        other.reasonCode == reasonCode &&
        other.port == port &&
        other.releaseId == releaseId &&
        other.runningTaskCount == runningTaskCount &&
        other.restartCount == restartCount &&
        other.lastExitReason == lastExitReason &&
        other.turnInterrupted == turnInterrupted &&
        other.autoStartAllowed == autoStartAllowed;
  }

  @override
  int get hashCode => Object.hash(
    state,
    detail,
    reasonCode,
    port,
    releaseId,
    runningTaskCount,
    restartCount,
    lastExitReason,
    turnInterrupted,
    autoStartAllowed,
  );
}

abstract interface class EngineBridge {
  /// 当前快照，用于构建首帧。
  EngineStatus get status;

  /// 状态变化流（原生侧推送）。
  Stream<EngineStatus> get statusStream;

  /// 读取原生实际状态（应用被强停后重开时以引擎事实为准）。
  Future<EngineStatus> refresh();

  /// 幂等启动：安装（如需要）→ 启动 → L0 健康检查；进行中重复调用会被忽略。
  ///
  /// 需要「以引擎实际状态为准」的冷启动场景，先调 [refresh] 再 [start]。
  Future<void> start();

  /// 结束引擎进程。
  Future<void> stop();
}
