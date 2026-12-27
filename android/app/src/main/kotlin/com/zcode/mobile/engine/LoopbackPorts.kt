package com.zcode.mobile.engine

import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket

/**
 * 回环端口分配：只碰 127.0.0.1，端口随机，被占用就换一个。
 *
 * Server CLI 的 Core 默认 `listen(0, "127.0.0.1")`，这里先在宿主上挑一个可绑定的端口，
 * 启动时通过 `ZMO_FORCE_PORT` 让 Core 绑定同一个端口；连续 3 次拿不到端口就交给控制器报异常。
 */
internal object LoopbackPorts {
    const val MAX_ATTEMPTS = 3
    const val HOST = "127.0.0.1"

    private val loopback: InetAddress = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))

    fun allocate(): Int = ServerSocket(0, 1, loopback).use { it.localPort }

    fun isAvailable(port: Int): Boolean = runCatching {
        ServerSocket().use { socket ->
            socket.reuseAddress = false
            socket.bind(InetSocketAddress(loopback, port))
        }
        true
    }.getOrDefault(false)

    /**
     * 最多尝试 [MAX_ATTEMPTS] 次；`excluded` 记录已经试过的端口，调用方可在同一轮启动里复用。
     * 返回 null 表示连续 3 次都没有可用端口。
     */
    fun choose(
        excluded: MutableSet<Int>,
        allocate: () -> Int = ::allocate,
        available: (Int) -> Boolean = ::isAvailable,
    ): Int? {
        repeat(MAX_ATTEMPTS) {
            val port = runCatching(allocate).getOrNull() ?: return@repeat
            if (port !in 1..65535 || port in excluded) return@repeat
            if (!available(port)) return@repeat
            excluded += port
            return port
        }
        return null
    }

    /** 从 Core 的 lastExitReason / 日志尾部识别端口冲突，只有这类失败才值得换端口重试。 */
    fun looksLikePortConflict(text: String): Boolean {
        val lower = text.lowercase()
        return lower.contains("eaddrinuse") ||
            lower.contains("address already in use") ||
            lower.contains("port already in use")
    }
}
