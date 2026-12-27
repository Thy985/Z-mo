package com.zcode.mobile.engine

/** 服务缺失时的纠正动作：重建前台服务，或交给进程级空闲计时继续收口。 */
internal enum class EngineServiceAction {
    NONE,
    ENSURE_SERVICE,
}

/**
 * EngineService 与引擎状态的一致性策略（纯函数，便于单测）。
 *
 * - 回前台发现引擎还在跑但 service 不在：重建 service，避免 UI 显示运行中而服务缺失；
 * - service 被系统回收、应用后台且无运行中回合：不提前停引擎，交给进程级 [EngineIdleTimer]
 *   继续计时，满 5 分钟正常停止（避免把「后台 5 分钟」缩短成 1 分钟）；
 * - 有运行中回合时先尝试重建 service（后台可能被 Android 12+ 拒绝，调用方需兜底记录）。
 */
internal object EngineForegroundGuard {
    fun onAppForeground(phase: EnginePhase, serviceAlive: Boolean): EngineServiceAction =
        if (needsService(phase) && !serviceAlive) EngineServiceAction.ENSURE_SERVICE else EngineServiceAction.NONE

    fun onServiceDestroyed(
        phase: EnginePhase,
        appForeground: Boolean,
        hasRunningTurn: Boolean,
    ): EngineServiceAction = when {
        !needsService(phase) -> EngineServiceAction.NONE
        appForeground -> EngineServiceAction.ENSURE_SERVICE
        hasRunningTurn -> EngineServiceAction.ENSURE_SERVICE
        // 后台无回合：进程级计时继续，到 5 分钟由 EngineController 停引擎。
        else -> EngineServiceAction.NONE
    }

    /** 只有「正在准备/启动/运行」需要服务；就绪但未启动、已停止都不需要。 */
    private fun needsService(phase: EnginePhase): Boolean =
        phase == EnginePhase.PREPARING ||
            phase == EnginePhase.STARTING ||
            phase == EnginePhase.RUNNING
}
