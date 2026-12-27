package com.zcode.mobile.engine

import android.os.Handler
import android.os.Looper
import android.os.SystemClock

/**
 * 进程级后台空闲计时：[EngineService] 只是触发入口，服务被系统回收不取消这里的计时。
 *
 * [EngineIdlePolicy] 负责「后台且无回合满 5 分钟」的纯逻辑；本类负责按剩余时间调度。
 * 时钟与调度器都可注入，单测不需要真等 5 分钟，也能验证 service detach 不影响计时。
 */
internal class EngineIdleTimer(
    private val policy: EngineIdlePolicy = EngineIdlePolicy(),
    private val clock: () -> Long = SystemClock::elapsedRealtime,
    private val scheduler: Scheduler,
    private val onExpire: () -> Unit,
) {
    interface Scheduler {
        fun schedule(delayMs: Long, task: Runnable)
        fun cancel()
    }

    /** 生产调度器：固定主线程 Handler，进程还活着就能到点执行。 */
    class HandlerScheduler(private val handler: Handler = Handler(Looper.getMainLooper())) : Scheduler {
        private var pending: Runnable? = null

        override fun schedule(delayMs: Long, task: Runnable) {
            cancel()
            val runnable = Runnable {
                pending = null
                task.run()
            }
            pending = runnable
            handler.postDelayed(runnable, delayMs.coerceAtLeast(0))
        }

        override fun cancel() {
            pending?.let(handler::removeCallbacks)
            pending = null
        }
    }

    /** 应用在前台或有运行中回合：清掉计时；否则从第一次进入后台无任务开始算 5 分钟。 */
    @Synchronized
    fun update(appForeground: Boolean, hasRunningTurn: Boolean) {
        if (appForeground || hasRunningTurn) {
            policy.reset()
            scheduler.cancel()
            return
        }
        val now = clock()
        if (policy.update(false, false, now)) {
            scheduler.cancel()
            onExpire()
            return
        }
        val remaining = policy.remainingMs(now)
        if (remaining == null) {
            scheduler.cancel()
        } else {
            scheduler.schedule(remaining) { fire() }
        }
    }

    /**
     * 服务被系统回收时调用；刻意不做任何取消。计时属于进程，不属于 service。
     * 保留方法名是为了让调用方语义明确，并让单测锁住「detach 后仍会到点」。
     */
    fun onServiceDetached() {
        // no-op：不能取消进程级计时。
    }

    @Synchronized
    fun cancel() {
        policy.reset()
        scheduler.cancel()
    }

    @Synchronized
    private fun fire() {
        val now = clock()
        if (!policy.shouldStop(now)) {
            val remaining = policy.remainingMs(now)
            if (remaining != null) scheduler.schedule(remaining) { fire() } else scheduler.cancel()
            return
        }
        scheduler.cancel()
        onExpire()
    }
}
