/// 引擎生命周期 → 产品三态（空闲 / 执行中 / 异常）的唯一映射。
///
/// 顶栏胶囊、首页抬头、引擎弹层都从这里取值，避免各页面各自判断
/// `starting` / `stopped` 之类的阶段。UI 文案不超过 4 个汉字。
library;

import 'engine_bridge.dart';

enum ZmoEnginePhase { idle, busy, bad }

extension EngineStatusView on EngineStatus {
  ZmoEnginePhase get phase {
    if (state == EngineState.failed || state == EngineState.notInstalled) {
      return ZmoEnginePhase.bad;
    }
    if (state == EngineState.installing ||
        state == EngineState.starting ||
        state == EngineState.stopping) {
      return ZmoEnginePhase.busy;
    }
    if (state == EngineState.ready && runningTaskCount > 0) {
      return ZmoEnginePhase.busy;
    }
    return ZmoEnginePhase.idle;
  }

  /// 顶栏/抬头读数：空闲、执行中、异常。
  String get phaseLabel => switch (phase) {
    ZmoEnginePhase.idle => '空闲',
    ZmoEnginePhase.busy => '执行中',
    ZmoEnginePhase.bad => '异常',
  };

  /// 引擎详情副值：阶段原文，不进入顶栏读数。
  String get stageLabel => switch (state) {
    EngineState.notInstalled => '未准备',
    EngineState.installing => '准备中',
    EngineState.prepared => '已就绪',
    EngineState.starting => '启动中',
    EngineState.ready => '运行中',
    EngineState.stopping => '停止中',
    EngineState.stopped => '已停止',
    EngineState.failed => '启动失败',
  };

  /// 只有就绪才允许发送；停止/准备/启动中都禁用发送并给动作。
  bool get canSend => state == EngineState.ready;

  /// 可以拉起引擎的状态。
  bool get canStartEngine =>
      state == EngineState.notInstalled ||
      state == EngineState.prepared ||
      state == EngineState.stopped ||
      state == EngineState.failed;
}
