package com.zcode.mobile.engine

/**
 * M2 引擎生命周期状态机：未准备 → 准备中 → 就绪 → 启动中 → 运行中 → 停止中 → 已停止。
 *
 * 任一阶段都可以进入「异常」，异常必须带原因码与一句人话。旧通道里的
 * `not_installed / installing / ready` 仍能解析（分别等于未准备 / 准备中 / 运行中），
 * 新代码统一发这组 canonical wire 值。
 */
internal enum class EnginePhase(val wire: String, val label: String) {
    NOT_PREPARED("not_prepared", "未准备"),
    PREPARING("preparing", "准备中"),
    PREPARED("prepared", "就绪"),
    STARTING("starting", "启动中"),
    RUNNING("running", "运行中"),
    STOPPING("stopping", "停止中"),
    STOPPED("stopped", "已停止"),
    ABNORMAL("failed", "异常"),
    ;

    /** 只描述产品主路径；同状态刷新（如端口重试时的 detail 更新）由调用方先行放行。 */
    fun canMoveTo(next: EnginePhase): Boolean = when (this) {
        NOT_PREPARED -> next == PREPARING || next == ABNORMAL
        PREPARING -> next == PREPARED || next == STARTING || next == STOPPED || next == ABNORMAL
        PREPARED -> next == PREPARING || next == STARTING || next == STOPPED || next == ABNORMAL
        STARTING -> next == RUNNING || next == STOPPING || next == STOPPED || next == ABNORMAL
        RUNNING -> next == STARTING || next == STOPPING || next == STOPPED || next == ABNORMAL
        STOPPING -> next == STOPPED || next == ABNORMAL
        STOPPED -> next == PREPARING || next == PREPARED || next == STARTING || next == ABNORMAL
        ABNORMAL -> next == PREPARING || next == PREPARED || next == STARTING || next == STOPPED
    }

    companion object {
        /** 兼容旧通道值，避免升级后 UI 把 stopped 误判成未准备。 */
        fun fromWire(value: String?): EnginePhase = when (value) {
            "not_prepared", "not_installed" -> NOT_PREPARED
            "preparing", "installing" -> PREPARING
            "prepared" -> PREPARED
            "starting" -> STARTING
            "running", "ready" -> RUNNING
            "stopping" -> STOPPING
            "stopped" -> STOPPED
            "failed", "abnormal" -> ABNORMAL
            else -> NOT_PREPARED
        }
    }
}

/** 异常原因码：UI 显示一句人话，logcat 与单测用稳定 code。 */
internal object EngineReason {
    const val PORT_UNAVAILABLE = "port_unavailable"
    const val NON_LOOPBACK_BIND = "non_loopback_bind"
    const val CRASH_RESTART_EXHAUSTED = "crash_restart_exhausted"
    const val CORE_CRASH_LOOP = "core_crash_loop"
    const val START_FAILED = "start_failed"
    const val INSTALL_FAILED = "install_failed"
    const val STOP_FAILED = "stop_failed"

    fun human(code: String): String = when (code) {
        PORT_UNAVAILABLE -> "连续 3 次都无法分配或绑定本机端口，请稍后重试"
        NON_LOOPBACK_BIND -> "引擎监听了非 127.0.0.1 地址，已中止并等待重试"
        CRASH_RESTART_EXHAUSTED -> "引擎连续异常退出，已自动重启 2 次仍失败，请重试或进入救援"
        CORE_CRASH_LOOP -> "引擎核心反复崩溃，官方 Supervisor 已停止自愈，请重试或进入救援"
        INSTALL_FAILED -> "运行时准备失败，请重试或重新安装应用"
        STOP_FAILED -> "引擎停止未完成，请重试"
        else -> "引擎启动失败，请查看诊断日志后重试"
    }
}

/** 一次状态快照：通过 `zmo/engine` 的 `state` 事件整体下发。 */
internal data class EngineSnapshot(
    val phase: EnginePhase,
    val detail: String,
    val reasonCode: String? = null,
    val port: Int? = null,
    val releaseId: String? = null,
    val runningTaskCount: Int = 0,
    val restartCount: Int = 0,
    val lastExitReason: String? = null,
    val turnInterrupted: Boolean = false,
    val autoStartAllowed: Boolean = true,
) {
    val hasRunningTurn: Boolean get() = runningTaskCount > 0

    fun toMap(): Map<String, Any?> = mapOf(
        "state" to phase.wire,
        "detail" to detail,
        "reasonCode" to reasonCode,
        "port" to port,
        "releaseId" to releaseId,
        "runningTaskCount" to runningTaskCount,
        "restartCount" to restartCount,
        "lastExitReason" to lastExitReason,
        "turnInterrupted" to turnInterrupted,
        "autoStartAllowed" to autoStartAllowed,
    )
}

/**
 * 停止引擎时是否应标记「刚才的回合被中断」。
 *
 * status.json 的 runningTaskCount 有 1s 轮询延迟，前台真实回合在跑时可能仍为 0；
 * Dart 侧 AppShell 会把 active/background controller 的 turnActive 上报到原生，
 * 两者任一为真都视为有活跃回合。
 */
internal fun shouldMarkTurnInterrupted(activeTurnCount: Int, clientTurnActive: Boolean): Boolean =
    activeTurnCount > 0 || clientTurnActive

/** 状态迁移校验；单测覆盖主路径与异常出口。 */
internal object EngineStateMachine {
    fun requireTransition(from: EnginePhase, to: EnginePhase, reasonCode: String?) {
        if (from == to) return
        require(from.canMoveTo(to)) { "非法状态迁移: ${from.wire} → ${to.wire}" }
        if (to == EnginePhase.ABNORMAL) {
            require(!reasonCode.isNullOrBlank()) { "进入异常必须带原因码" }
        }
    }
}
