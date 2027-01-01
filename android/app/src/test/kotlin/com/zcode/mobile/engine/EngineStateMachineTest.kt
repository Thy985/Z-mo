package com.zcode.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** M2 状态机：主路径、异常出口与原因码约束。 */
class EngineStateMachineTest {
    @Test
    fun `主路径可以从头走到停止`() {
        val path = listOf(
            EnginePhase.NOT_PREPARED,
            EnginePhase.PREPARING,
            EnginePhase.PREPARED,
            EnginePhase.STARTING,
            EnginePhase.RUNNING,
            EnginePhase.STOPPING,
            EnginePhase.STOPPED,
        )
        for (index in 0 until path.lastIndex) {
            EngineStateMachine.requireTransition(path[index], path[index + 1], null)
            assertTrue("${path[index]} 应能到 ${path[index + 1]}", path[index].canMoveTo(path[index + 1]))
        }
    }

    @Test
    fun `任一阶段都能进入异常且必须带原因码`() {
        for (phase in EnginePhase.entries) {
            if (phase == EnginePhase.ABNORMAL) continue
            if (!phase.canMoveTo(EnginePhase.ABNORMAL)) continue
            EngineStateMachine.requireTransition(phase, EnginePhase.ABNORMAL, EngineReason.START_FAILED)
        }
        val error = runCatching {
            EngineStateMachine.requireTransition(EnginePhase.RUNNING, EnginePhase.ABNORMAL, null)
        }.exceptionOrNull()
        assertTrue(error is IllegalArgumentException)
    }

    @Test
    fun `非法迁移会被拒绝`() {
        assertFalse(EnginePhase.RUNNING.canMoveTo(EnginePhase.PREPARING))
        val error = runCatching {
            EngineStateMachine.requireTransition(EnginePhase.RUNNING, EnginePhase.PREPARING, null)
        }.exceptionOrNull()
        assertTrue(error is IllegalArgumentException)
    }

    @Test
    fun `旧通道值映射到同一套状态`() {
        assertEquals(EnginePhase.NOT_PREPARED, EnginePhase.fromWire("not_installed"))
        assertEquals(EnginePhase.PREPARING, EnginePhase.fromWire("installing"))
        assertEquals(EnginePhase.RUNNING, EnginePhase.fromWire("ready"))
        assertEquals(EnginePhase.STOPPED, EnginePhase.fromWire("stopped"))
        assertEquals(EnginePhase.STARTING, EnginePhase.fromWire("starting"))
        assertEquals(EnginePhase.ABNORMAL, EnginePhase.fromWire("failed"))
    }

    @Test
    fun `异常原因码都有稳定 code 与人话`() {
        val codes = listOf(
            EngineReason.PORT_UNAVAILABLE,
            EngineReason.NON_LOOPBACK_BIND,
            EngineReason.CRASH_RESTART_EXHAUSTED,
            EngineReason.CORE_CRASH_LOOP,
            EngineReason.START_FAILED,
            EngineReason.INSTALL_FAILED,
            EngineReason.STOP_FAILED,
        )
        for (code in codes) {
            assertTrue(EngineReason.human(code).isNotBlank())
        }
    }

    @Test
    fun `快照会带回合数与中断标记`() {
        val snapshot = EngineSnapshot(
            EnginePhase.RUNNING,
            detail = "127.0.0.1:1",
            runningTaskCount = 2,
            turnInterrupted = true,
        )
        assertTrue(snapshot.hasRunningTurn)
        assertEquals(2, snapshot.toMap()["runningTaskCount"])
        assertEquals(true, snapshot.toMap()["turnInterrupted"])
        assertNull(snapshot.toMap()["reasonCode"])
    }
    @Test
    fun `停止引擎时按运行回合或客户端上报判定中断`() {
        assertFalse(shouldMarkTurnInterrupted(0, false))
        assertTrue(shouldMarkTurnInterrupted(1, false))
        assertTrue(shouldMarkTurnInterrupted(0, true))
        assertTrue(shouldMarkTurnInterrupted(2, true))
    }

}
