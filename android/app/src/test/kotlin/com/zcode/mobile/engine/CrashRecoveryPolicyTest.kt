package com.zcode.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 崩溃恢复预算：1s、3s 两次，用尽后交给异常。 */
class CrashRecoveryPolicyTest {
    @Test
    fun `重启间隔按 1 秒 3 秒递增且最多两次`() {
        val policy = CrashRecoveryPolicy()
        assertEquals(1_000L, policy.nextDelayMs())
        assertEquals(1, policy.restartCount)
        assertEquals(3_000L, policy.nextDelayMs())
        assertEquals(2, policy.restartCount)
        assertNull(policy.nextDelayMs())
        assertTrue(policy.exhausted)
    }

    @Test
    fun `reset 后重新获得两次预算`() {
        val policy = CrashRecoveryPolicy()
        policy.nextDelayMs()
        policy.nextDelayMs()
        policy.reset()
        assertEquals(0, policy.restartCount)
        assertEquals(1_000L, policy.nextDelayMs())
    }
}
