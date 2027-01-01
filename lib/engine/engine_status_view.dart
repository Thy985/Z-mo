/// 引擎生命周期 → 产品状态的唯一映射。
///
/// 四类核心状态：可发送（running 无回合）、执行中（running 有回合）、
/// 已停止（stopped/prepared）、异常（failed/notInstalled）；启动/停止/准备
/// 过渡态如实显示，不伪装成运行中。顶栏胶囊、首页抬头、引擎弹层都从这里取值。
/// UI 文案不超过 4 个汉字。
library;

import 'engine_bridge.dart';

/// 引擎 detail 是否为技术读数（host:port · vX.Y.Z）：只在「技术详情」里展示，
/// 设置页/模型页/对话页顶部不平铺。
bool isTechnicalEngineDetail(String detail) {
  final String text = detail.trim();
  return RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}:\d+').hasMatch(text) ||
      RegExp(r'\bv\d+\.\d+\.\d+\b').hasMatch(text);
}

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

  /// 顶栏/抬头可见读数：可发送、执行中、已停止、异常；过渡态如实显示。
  String get phaseLabel {
    if (state == EngineState.failed || state == EngineState.notInstalled) return '异常';
    if (state == EngineState.installing) return '准备中';
    if (state == EngineState.starting) return '启动中';
    if (state == EngineState.stopping) return '停止中';
    if (state == EngineState.ready) {
      return runningTaskCount > 0 ? '执行中' : '运行中';
    }
    return '已停止';
  }

  /// 胶囊的无障碍描述：一句话说清运行态与可执行动作，避免和可见文字重复。
  String get phaseSemanticsLabel {
    if (state == EngineState.failed || state == EngineState.notInstalled) {
      return '引擎异常，需处理';
    }
    if (state == EngineState.installing) return '引擎准备中';
    if (state == EngineState.starting) return '引擎启动中';
    if (state == EngineState.stopping) return '引擎停止中';
    if (state == EngineState.ready) {
      return runningTaskCount > 0 ? '引擎运行中，有回合正在执行' : '引擎运行中';
    }
    return '引擎已停止，需启动';
  }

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
