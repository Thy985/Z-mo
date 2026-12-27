package com.zcode.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 回环端口选择：3 次机会、排除已试端口、只把 EADDRINUSE 当端口冲突。 */
class LoopbackPortsTest {
    @Test
    fun `前两次不可用时会换到第三个端口`() {
        val candidates = ArrayDeque(listOf(41_001, 41_002, 41_003))
        var probes = 0
        val port = LoopbackPorts.choose(
            excluded = mutableSetOf(),
            allocate = { candidates.removeFirst() },
            available = {
                probes += 1
                it == 41_003
            },
        )
        assertEquals(41_003, port)
        assertEquals(3, probes)
    }

    @Test
    fun `连续三次不可用返回 null`() {
        var allocated = 0
        val port = LoopbackPorts.choose(
            excluded = mutableSetOf(),
            allocate = {
                allocated += 1
                42_000 + allocated
            },
            available = { false },
        )
        assertNull(port)
        assertEquals(3, allocated)
    }

    @Test
    fun `已排除端口会被跳过`() {
        val candidates = ArrayDeque(listOf(43_002, 43_001))
        val port = LoopbackPorts.choose(
            excluded = mutableSetOf(43_002),
            allocate = { candidates.removeFirst() },
            available = { true },
        )
        assertEquals(43_001, port)
    }

    @Test
    fun `重复候选不可用时继续换端口`() {
        val candidates = ArrayDeque(listOf(43_001, 43_001, 43_003))
        val port = LoopbackPorts.choose(
            excluded = mutableSetOf(),
            allocate = { candidates.removeFirst() },
            available = { it == 43_003 },
        )
        assertEquals(43_003, port)
    }

    @Test
    fun `真实分配的回环端口可用`() {
        val port = LoopbackPorts.allocate()
        assertTrue(port in 1..65535)
        assertTrue(LoopbackPorts.isAvailable(port))
    }

    @Test
    fun `只把端口占用识别为可重试冲突`() {
        assertTrue(LoopbackPorts.looksLikePortConflict("listen EADDRINUSE: address already in use 127.0.0.1:41234"))
        assertTrue(LoopbackPorts.looksLikePortConflict("Error: address already in use"))
        assertFalse(LoopbackPorts.looksLikePortConflict("cannot find module server-core.js"))
        assertFalse(LoopbackPorts.looksLikePortConflict("listen EACCES: permission denied"))
    }
}
