package com.zcode.mobile

/**
 * 权益缓存 TTL 到期重查的状态机（纯 JVM，便于单测）。
 *
 * 修复两点：
 * - 同一 fetchedAt 的重复 status() 不取消/重排已排程的 TTL 定时器，避免频繁读取饿死定时器；
 * - 已过期时直接触发一次重查（定时器迟到时由下一次 status() 兜底），同一过期条目只触发一次。
 */
internal class PlanEntitlementRefreshScheduler(
    private val ttlMs: Long,
    private val clock: () -> Long,
    private val schedule: (Long) -> Unit,
    private val cancel: () -> Unit,
    private val refresh: () -> Unit,
) {
    private var scheduledFor: Long? = null
    private var triggeredFor: Long? = null

    fun onFacts(fetchedAt: Long?) {
        if (fetchedAt == null) {
            cancelPending()
            return
        }
        val remaining = fetchedAt + ttlMs - clock()
        if (remaining <= 0L) {
            cancelPending()
            if (triggeredFor != fetchedAt) {
                triggeredFor = fetchedAt
                refresh()
            }
            return
        }
        if (scheduledFor == fetchedAt) return
        cancelPending()
        scheduledFor = fetchedAt
        schedule(remaining)
    }

    fun onTimerFired(fetchedAt: Long?) {
        // 定时器到点：若确实是本条缓存的排程，则直接触发一次（不依赖 wall clock 与 uptime 的偏差）。
        val wasScheduled = scheduledFor == fetchedAt
        scheduledFor = null
        if (wasScheduled && fetchedAt != null && triggeredFor != fetchedAt) {
            triggeredFor = fetchedAt
            refresh()
            return
        }
        onFacts(fetchedAt)
    }

    private fun cancelPending() {
        if (scheduledFor == null) return
        scheduledFor = null
        cancel()
    }
}
