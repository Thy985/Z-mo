package com.zcode.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** TTL 到期只触发一次刷新；频繁 status() 不得取消/饿死已排程的 TTL 定时器。 */
class PlanEntitlementRefreshSchedulerTest {
    private val ttlMs = 10 * 60 * 1_000L
    private var now = 1_700_000_000_000L
    private var scheduledDelay: Long? = null
    private var cancelCount = 0
    private var refreshCount = 0
    private val fetchedAt = now - 60_000L

    private fun scheduler(): PlanEntitlementRefreshScheduler = PlanEntitlementRefreshScheduler(
        ttlMs = ttlMs,
        clock = { now },
        schedule = { scheduledDelay = it },
        cancel = { cancelCount++; scheduledDelay = null },
        refresh = { refreshCount++ },
    )

    @Test
    fun `同一 fetchedAt 重复 status 不取消已排程 TTL`() {
        val scheduler = scheduler()
        scheduler.onFacts(fetchedAt)
        assertEquals(ttlMs - 60_000L, scheduledDelay)
        scheduler.onFacts(fetchedAt)
        scheduler.onFacts(fetchedAt)
        assertEquals(0, cancelCount)
        assertEquals(0, refreshCount)
    }

    @Test
    fun `TTL 到期定时器触发一次刷新`() {
        val scheduler = scheduler()
        scheduler.onFacts(fetchedAt)
        now = fetchedAt + ttlMs
        scheduler.onTimerFired(fetchedAt)
        assertEquals(1, refreshCount)
        scheduler.onFacts(fetchedAt)
        assertEquals(1, refreshCount)
    }

    @Test
    fun `定时器迟到时下一次 status 兜底触发一次刷新`() {
        val scheduler = scheduler()
        scheduler.onFacts(fetchedAt)
        now = fetchedAt + ttlMs + 1_000L
        scheduler.onFacts(fetchedAt)
        assertEquals(1, refreshCount)
        scheduler.onFacts(fetchedAt)
        assertEquals(1, refreshCount)
    }

    @Test
    fun `刷新成功写入新 fetchedAt 后重新排程 TTL`() {
        val scheduler = scheduler()
        scheduler.onFacts(fetchedAt)
        val newFetchedAt = fetchedAt + ttlMs
        now = newFetchedAt
        scheduler.onTimerFired(fetchedAt)
        assertEquals(1, refreshCount)
        scheduler.onFacts(newFetchedAt)
        assertEquals(ttlMs, scheduledDelay)
        scheduler.onTimerFired(newFetchedAt)
        assertEquals(2, refreshCount)
    }

    @Test
    fun `无缓存时取消排程且不触发刷新`() {
        val scheduler = scheduler()
        scheduler.onFacts(fetchedAt)
        scheduler.onFacts(null)
        assertNull(scheduledDelay)
        assertEquals(1, cancelCount)
        assertEquals(0, refreshCount)
    }
}
