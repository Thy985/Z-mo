package com.zcode.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 前后台 5 分钟策略：注入时间戳，不真实等待。 */
class EngineIdlePolicyTest {
    @Test
    fun `后台无任务满 5 分钟才停引擎`() {
        val policy = EngineIdlePolicy()
        assertFalse(policy.update(appForeground = false, hasRunningTurn = false, nowMs = 1_000L))
        assertFalse(policy.update(appForeground = false, hasRunningTurn = false, nowMs = 1_000L + 299_999L))
        assertTrue(policy.update(appForeground = false, hasRunningTurn = false, nowMs = 1_000L + 300_000L))
    }

    @Test
    fun `回到前台会取消计时`() {
        val policy = EngineIdlePolicy()
        assertFalse(policy.update(appForeground = false, hasRunningTurn = false, nowMs = 0L))
        assertFalse(policy.update(appForeground = true, hasRunningTurn = false, nowMs = 200_000L))
        assertNull(policy.idleSince)
        assertFalse(policy.update(appForeground = false, hasRunningTurn = false, nowMs = 400_000L))
        assertFalse(policy.shouldStop(699_999L))
        assertTrue(policy.shouldStop(700_000L))
    }

    @Test
    fun `有运行中回合时不会停引擎`() {
        val policy = EngineIdlePolicy()
        assertFalse(policy.update(appForeground = false, hasRunningTurn = true, nowMs = 0L))
        assertFalse(policy.shouldStop(10 * 60_000L))
        assertNull(policy.idleSince)
    }

    @Test
    fun `回合结束后从回合结束时刻重新计 5 分钟`() {
        val policy = EngineIdlePolicy()
        policy.update(appForeground = false, hasRunningTurn = false, nowMs = 0L)
        policy.update(appForeground = false, hasRunningTurn = true, nowMs = 10_000L)
        policy.update(appForeground = false, hasRunningTurn = false, nowMs = 20_000L)
        assertFalse(policy.shouldStop(20_000L + 299_999L))
        assertTrue(policy.shouldStop(20_000L + 300_000L))
    }

    @Test
    fun `remaining 给出距离停止的毫秒数`() {
        val policy = EngineIdlePolicy()
        policy.update(appForeground = false, hasRunningTurn = false, nowMs = 5_000L)
        assertEquals(300_000L, policy.remainingMs(5_000L))
        assertEquals(1_000L, policy.remainingMs(5_000L + 299_000L))
        assertEquals(0L, policy.remainingMs(5_000L + 400_000L))
    }
}
