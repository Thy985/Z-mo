package com.zcode.mobile.engine

/**
 * 后台空闲策略：应用在后台且没有运行中回合时开始计时，满 5 分钟才停引擎。
 *
 * 两个条件任一不满足（回到前台、有回合运行）就清掉计时；回合结束后重新从 0 开始计。
 * 时钟由调用方传入，单测可以直接推进，不依赖真实等待。
 */
internal class EngineIdlePolicy(
    private val idleDelayMs: Long = DEFAULT_IDLE_STOP_MS,
) {
    companion object {
        const val DEFAULT_IDLE_STOP_MS: Long = 5 * 60 * 1_000L
    }

    private var idleSinceMs: Long? = null

    val idleSince: Long? get() = idleSinceMs

    /** 返回此刻是否已经满足「后台无任务满 5 分钟」。 */
    fun update(appForeground: Boolean, hasRunningTurn: Boolean, nowMs: Long): Boolean {
        if (appForeground || hasRunningTurn) {
            idleSinceMs = null
        } else if (idleSinceMs == null) {
            idleSinceMs = nowMs
        }
        return shouldStop(nowMs)
    }

    fun shouldStop(nowMs: Long): Boolean {
        val since = idleSinceMs ?: return false
        return nowMs - since >= idleDelayMs
    }

    /** 距离可以停引擎还剩多少毫秒；不在后台空闲计时中返回 null。 */
    fun remainingMs(nowMs: Long): Long? {
        val since = idleSinceMs ?: return null
        return (since + idleDelayMs - nowMs).coerceAtLeast(0)
    }

    fun reset() {
        idleSinceMs = null
    }
}
