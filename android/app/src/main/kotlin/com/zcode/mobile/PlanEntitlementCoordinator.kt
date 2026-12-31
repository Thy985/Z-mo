package com.zcode.mobile

import android.util.Log
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/** 只持久化 planStatus/reason/fetchedAt，绝不落盘 token 或账号信息。 */
internal class PlanEntitlementCache(private val file: File?) {
    data class Entry(
        val status: AccountEntitlement.Status,
        val reason: String,
        val fetchedAt: Long,
    ) {
        fun isFresh(now: Long, ttlMs: Long): Boolean {
            val age = now - fetchedAt
            return age in 0..ttlMs
        }

        fun toFacts(providerId: String?): AccountEntitlement.Facts =
            AccountEntitlement.Facts(status, reason, providerId)
    }

    fun read(): Entry? {
        val source = file ?: return null
        if (!source.isFile) return null
        return runCatching {
            val root = JSONObject(source.readText(Charsets.UTF_8))
            val status = AccountEntitlement.Status.fromWire(root.optString("planStatus"))
            val fetchedAt = root.optLong("fetchedAt", 0L)
            if (status == null || status == AccountEntitlement.Status.UNKNOWN || fetchedAt <= 0L) {
                return null
            }
            Entry(
                status = status,
                reason = root.optString("reason").trim().take(200),
                fetchedAt = fetchedAt,
            )
        }.getOrNull()
    }

    fun write(entry: Entry) {
        val target = file ?: return
        runCatching {
            target.parentFile?.mkdirs()
            val payload = JSONObject()
                .put("planStatus", entry.status.wire)
                .put("reason", entry.reason.take(200))
                .put("fetchedAt", entry.fetchedAt)
            val temporary = File(target.parentFile, "${target.name}.tmp")
            temporary.writeText(payload.toString(), Charsets.UTF_8)
            if (!temporary.renameTo(target)) {
                target.writeText(payload.toString(), Charsets.UTF_8)
                temporary.delete()
            }
        }
    }
}

/**
 * 离线快速路径 + 官方订阅查询的协调器。
 *
 * - 冷启动：未过期缓存先出 UI；无缓存且离线 unknown 时后台查网络。
 * - 登录成功/显式刷新：force 绕过 TTL。
 * - 网络未知：不覆盖未过期缓存，也不覆盖已知离线事实。
 * - 只有一个并发请求；失败不自动重试。
 */
internal class PlanEntitlementCoordinator(
    private val cache: PlanEntitlementCache,
    private val fetcher: (AccountProfile.AccessToken) -> AccountEntitlement.NetworkResult,
    private val clock: () -> Long = System::currentTimeMillis,
    private val executor: Executor = defaultExecutor(),
    private val logger: (String) -> Unit = { Log.i("ZmoAuth", it) },
    private val onChanged: () -> Unit = {},
) {
    private val lock = Any()
    private var entry: PlanEntitlementCache.Entry? = cache.read()
    private var inFlight = false
    private var pendingForceToken: AccountProfile.AccessToken? = null
    private var coldStart = true

    /** 已为哪一次过期缓存条目触发过 TTL 重查；同一过期条目不再重复触发。 */
    private var staleRefreshFor: Long? = null

    fun fetchedAt(): Long? = synchronized(lock) { entry?.fetchedAt }

    fun cacheTtlMs(): Long = TTL_MS

    fun snapshot(
        offline: AccountEntitlement.Facts,
        token: AccountProfile.AccessToken?,
        force: Boolean,
    ): AccountEntitlement.Facts {
        val now = clock()
        val fresh = synchronized(lock) {
            entry?.takeIf { it.isFresh(now, TTL_MS) }
        }
        val base = fresh?.toFacts(offline.providerId) ?: offline
        if (token == null) return base

        val cold = synchronized(lock) { coldStart }
        synchronized(lock) { coldStart = false }
        // TTL 过期（fetchedAt 早于 10 分钟）时触发一次重查；同一过期条目失败后不重复风暴。
        val expiredRefresh = synchronized(lock) {
            val current = entry
            if (fresh == null && current != null && staleRefreshFor != current.fetchedAt) {
                staleRefreshFor = current.fetchedAt
                true
            } else {
                false
            }
        }
        // 冷启动一次后台校正；cache 命中时先回 cache，离线已知时先回离线结果。
        val shouldRefresh = force || cold || expiredRefresh
        if (shouldRefresh) requestRefresh(token, offline, force)
        return base
    }

    private fun requestRefresh(
        token: AccountProfile.AccessToken,
        offline: AccountEntitlement.Facts,
        force: Boolean,
    ) {
        synchronized(lock) {
            if (inFlight) {
                if (force) pendingForceToken = token
                return
            }
            inFlight = true
        }
        executor.execute { runRefresh(token, offline) }
    }

    private fun runRefresh(
        token: AccountProfile.AccessToken,
        offline: AccountEntitlement.Facts,
    ) {
        val result = runCatching { fetcher(token) }
            .getOrElse { AccountEntitlement.NetworkResult(AccountEntitlement.Status.UNKNOWN, "network_error") }
        val now = clock()
        val fresh = synchronized(lock) {
            entry?.takeIf { it.isFresh(now, TTL_MS) }
        }
        val chosen = when (result.status) {
            AccountEntitlement.Status.ACTIVE,
            AccountEntitlement.Status.NO_PLAN,
            AccountEntitlement.Status.AUTH_FAILED,
            -> {
                val next = PlanEntitlementCache.Entry(result.status, result.reason, now)
                synchronized(lock) { entry = next }
                cache.write(next)
                next.toFacts(offline.providerId)
            }
            AccountEntitlement.Status.UNKNOWN -> {
                fresh?.toFacts(offline.providerId)
                    ?: AccountEntitlement.Facts(
                        AccountEntitlement.Status.UNKNOWN,
                        result.reason,
                        offline.providerId,
                    )
            }
        }
        runCatching {
            logger(
                "[entitlement] status=${chosen.status.wire} " +
                    "reason=${chosen.reason.ifEmpty { "-" }} fetchedAt=$now",
            )
        }
        val nextToken = synchronized(lock) {
            inFlight = false
            val pending = pendingForceToken
            pendingForceToken = null
            if (pending != null) inFlight = true
            pending
        }
        runCatching { onChanged() }
        if (nextToken != null) executor.execute { runRefresh(nextToken, offline) }
    }

    private companion object {
        const val TTL_MS = 10 * 60 * 1_000L

        fun defaultExecutor(): Executor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "zmo-plan-entitlement").apply { isDaemon = true }
        }
    }
}
