package com.zcode.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Test

/** 服务缺失时的一致性策略：不能 UI 显示运行中而 service 不存在，也不能后台无回合裸跑。 */
class EngineForegroundGuardTest {
    @Test
    fun `回前台运行中但服务缺失时重建服务`() {
        assertEquals(
            EngineServiceAction.ENSURE_SERVICE,
            EngineForegroundGuard.onAppForeground(EnginePhase.RUNNING, serviceAlive = false),
        )
        assertEquals(
            EngineServiceAction.NONE,
            EngineForegroundGuard.onAppForeground(EnginePhase.RUNNING, serviceAlive = true),
        )
    }

    @Test
    fun `后台无回合且服务被回收时交给进程级计时`() {
        assertEquals(
            EngineServiceAction.NONE,
            EngineForegroundGuard.onServiceDestroyed(EnginePhase.RUNNING, appForeground = false, hasRunningTurn = false),
        )
        assertEquals(
            EngineServiceAction.NONE,
            EngineForegroundGuard.onServiceDestroyed(EnginePhase.STARTING, appForeground = false, hasRunningTurn = false),
        )
    }

    @Test
    fun `前台服务被回收时重建而不是停引擎`() {
        assertEquals(
            EngineServiceAction.ENSURE_SERVICE,
            EngineForegroundGuard.onServiceDestroyed(EnginePhase.RUNNING, appForeground = true, hasRunningTurn = false),
        )
    }

    @Test
    fun `有运行中回合时服务被回收要先尝试重建`() {
        assertEquals(
            EngineServiceAction.ENSURE_SERVICE,
            EngineForegroundGuard.onServiceDestroyed(EnginePhase.RUNNING, appForeground = false, hasRunningTurn = true),
        )
    }

    @Test
    fun `就绪未启动或已停止不需要服务`() {
        assertEquals(
            EngineServiceAction.NONE,
            EngineForegroundGuard.onAppForeground(EnginePhase.PREPARED, serviceAlive = false),
        )
        assertEquals(
            EngineServiceAction.NONE,
            EngineForegroundGuard.onServiceDestroyed(EnginePhase.STOPPED, appForeground = false, hasRunningTurn = false),
        )
    }
}
