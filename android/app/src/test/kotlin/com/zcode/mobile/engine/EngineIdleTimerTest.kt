package com.zcode.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** 进程级空闲计时：重点验证 EngineService 销毁不会把 5 分钟计时清掉。 */
class EngineIdleTimerTest {
    private class FakeScheduler : EngineIdleTimer.Scheduler {
        var delayMs: Long? = null
        var task: Runnable? = null

        override fun schedule(delayMs: Long, task: Runnable) {
            this.delayMs = delayMs
            this.task = task
        }

        override fun cancel() {
            delayMs = null
            task = null
        }

        fun fire() {
            task?.run()
        }
    }

    @Test
    fun `服务销毁后后台无回合的计时仍会到点`() {
        var now = 0L
        var expired = 0
        val scheduler = FakeScheduler()
        val timer = EngineIdleTimer(
            policy = EngineIdlePolicy(),
            clock = { now },
            scheduler = scheduler,
            onExpire = { expired += 1 },
        )

        timer.update(appForeground = false, hasRunningTurn = false)
        assertEquals(EngineIdlePolicy.DEFAULT_IDLE_STOP_MS, scheduler.delayMs)

        timer.onServiceDetached()
        assertEquals("service detach 不能取消计时", EngineIdlePolicy.DEFAULT_IDLE_STOP_MS, scheduler.delayMs)

        now += EngineIdlePolicy.DEFAULT_IDLE_STOP_MS
        scheduler.fire()
        assertEquals(1, expired)
    }

    @Test
    fun `回到前台会取消计时`() {
        var now = 0L
        var expired = 0
        val scheduler = FakeScheduler()
        val timer = EngineIdleTimer(
            policy = EngineIdlePolicy(),
            clock = { now },
            scheduler = scheduler,
            onExpire = { expired += 1 },
        )

        timer.update(false, false)
        timer.update(true, false)
        assertNull(scheduler.delayMs)

        now += EngineIdlePolicy.DEFAULT_IDLE_STOP_MS
        scheduler.fire()
        assertEquals(0, expired)
    }

    @Test
    fun `有运行中回合时不计时`() {
        var now = 0L
        var expired = 0
        val scheduler = FakeScheduler()
        val timer = EngineIdleTimer(
            policy = EngineIdlePolicy(),
            clock = { now },
            scheduler = scheduler,
            onExpire = { expired += 1 },
        )

        timer.update(false, true)
        assertNull(scheduler.delayMs)

        now += EngineIdlePolicy.DEFAULT_IDLE_STOP_MS
        scheduler.fire()
        assertEquals(0, expired)
    }

    @Test
    fun `不足 5 分钟会按剩余时间重新调度`() {
        var now = 0L
        var expired = 0
        val scheduler = FakeScheduler()
        val timer = EngineIdleTimer(
            policy = EngineIdlePolicy(),
            clock = { now },
            scheduler = scheduler,
            onExpire = { expired += 1 },
        )

        timer.update(false, false)
        now = EngineIdlePolicy.DEFAULT_IDLE_STOP_MS - 1
        scheduler.fire()
        assertEquals(0, expired)
        assertEquals(1L, scheduler.delayMs)

        now += 1
        scheduler.fire()
        assertEquals(1, expired)
    }
}
