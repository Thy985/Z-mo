package com.zcode.mobile.engine

/**
 * 崩溃恢复预算：非用户停止的引擎进程退出后，按 1s、3s 各重启一次。
 *
 * 两次都失败就进异常；只有引擎稳定运行一段时间后才由控制器 [reset]，避免「重启成功一秒又崩」
 * 被当成新预算无限循环。
 */
internal class CrashRecoveryPolicy(
    private val delaysMs: List<Long> = DEFAULT_DELAYS_MS,
) {
    companion object {
        val DEFAULT_DELAYS_MS: List<Long> = listOf(1_000L, 3_000L)
        val MAX_RESTARTS: Int = DEFAULT_DELAYS_MS.size
    }

    private var restarts = 0

    val restartCount: Int get() = restarts

    val exhausted: Boolean get() = restarts >= delaysMs.size

    /** 返回下一次重启的延迟；预算用尽返回 null。 */
    fun nextDelayMs(): Long? {
        val delay = delaysMs.getOrNull(restarts) ?: return null
        restarts += 1
        return delay
    }

    fun reset() {
        restarts = 0
    }
}
