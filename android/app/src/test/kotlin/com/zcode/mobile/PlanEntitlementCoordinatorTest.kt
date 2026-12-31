package com.zcode.mobile

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.Executor

/** 缓存优先、TTL、登录强制刷新与网络失败回退。不触网、不访问 Android API。 */
class PlanEntitlementCoordinatorTest {
    private lateinit var directory: File
    private lateinit var cacheFile: File
    private var now = 1_700_000_000_000L

    @Before
    fun setUp() {
        directory = Files.createTempDirectory("zmo-plan-test").toFile()
        cacheFile = File(directory, "cache.json")
    }

    @After
    fun tearDown() {
        directory.deleteRecursively()
    }

    private val token = AccountProfile.AccessToken("zai", "super-secret-token")

    private fun offline(
        status: AccountEntitlement.Status,
        reason: String = "offline",
    ): AccountEntitlement.Facts = AccountEntitlement.Facts(
        status = status,
        reason = reason,
        providerId = "account:zai-individual-coding-plan",
    )

    private fun coordinator(
        fetcher: (AccountProfile.AccessToken) -> AccountEntitlement.NetworkResult,
        logs: MutableList<String> = mutableListOf(),
    ): PlanEntitlementCoordinator = PlanEntitlementCoordinator(
        cache = PlanEntitlementCache(cacheFile),
        fetcher = fetcher,
        clock = { now },
        executor = Executor { it.run() },
        logger = { logs += it },
    )

    private fun writeCache(entry: PlanEntitlementCache.Entry) {
        PlanEntitlementCache(cacheFile).write(entry)
    }

    @Test
    fun `冷启动未过期缓存先出 UI，再后台刷新覆盖`() {
        writeCache(
            PlanEntitlementCache.Entry(
                AccountEntitlement.Status.ACTIVE,
                "cached_active",
                now - 60_000,
            ),
        )
        var fetches = 0
        val coordinator = coordinator(
            fetcher = {
                fetches++
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.NO_PLAN, "subscription_not_active")
            },
        )

        val first = coordinator.snapshot(offline(AccountEntitlement.Status.NO_PLAN), token, force = false)
        val second = coordinator.snapshot(offline(AccountEntitlement.Status.NO_PLAN), token, force = false)

        assertEquals(AccountEntitlement.Status.ACTIVE, first.status)
        assertEquals("cached_active", first.reason)
        assertEquals(AccountEntitlement.Status.NO_PLAN, second.status)
        assertEquals(1, fetches)
    }

    @Test
    fun `缓存过期且离线 unknown：后台查询并覆盖`() {
        writeCache(
            PlanEntitlementCache.Entry(
                AccountEntitlement.Status.NO_PLAN,
                "old",
                now - 11 * 60 * 1_000L,
            ),
        )
        var fetches = 0
        val coordinator = coordinator(
            fetcher = {
                fetches++
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.ACTIVE, "coding_plan")
            },
        )

        val first = coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        val second = coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)

        assertEquals(AccountEntitlement.Status.UNKNOWN, first.status)
        assertEquals(AccountEntitlement.Status.ACTIVE, second.status)
        assertEquals(1, fetches)
    }

    @Test
    fun `登录强制刷新绕过 TTL，网络结果覆盖缓存`() {
        writeCache(
            PlanEntitlementCache.Entry(
                AccountEntitlement.Status.NO_PLAN,
                "cached_no_plan",
                now - 60_000,
            ),
        )
        var fetches = 0
        val coordinator = coordinator(
            fetcher = {
                fetches++
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.ACTIVE, "coding_plan")
            },
        )

        val first = coordinator.snapshot(offline(AccountEntitlement.Status.NO_PLAN), token, force = true)
        val second = coordinator.snapshot(offline(AccountEntitlement.Status.NO_PLAN), token, force = false)

        assertEquals(AccountEntitlement.Status.NO_PLAN, first.status)
        assertEquals(AccountEntitlement.Status.ACTIVE, second.status)
        assertEquals(1, fetches)
    }

    @Test
    fun `网络失败沿用未过期缓存，且不覆盖缓存`() {
        writeCache(
            PlanEntitlementCache.Entry(
                AccountEntitlement.Status.ACTIVE,
                "cached_active",
                now - 60_000,
            ),
        )
        val logs = mutableListOf<String>()
        val coordinator = coordinator(
            fetcher = {
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.UNKNOWN, "network_timeout")
            },
            logs = logs,
        )

        val first = coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        val second = coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        val persisted = PlanEntitlementCache(cacheFile).read()

        assertEquals(AccountEntitlement.Status.ACTIVE, first.status)
        assertEquals(AccountEntitlement.Status.ACTIVE, second.status)
        assertEquals(AccountEntitlement.Status.ACTIVE, persisted?.status)
        assertEquals(1, logs.size)
        assertTrue(logs.single().contains("status=active"))
        assertTrue(logs.single().contains("fetchedAt="))
        assertFalse(logs.single().contains("super-secret-token"))
    }

    @Test
    fun `网络失败且无缓存：保持 unknown，不写缓存`() {
        var fetches = 0
        val coordinator = coordinator(
            fetcher = {
                fetches++
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.UNKNOWN, "invalid_json")
            },
        )

        val first = coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        val second = coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)

        assertEquals(AccountEntitlement.Status.UNKNOWN, first.status)
        assertEquals(AccountEntitlement.Status.UNKNOWN, second.status)
        assertFalse(cacheFile.exists())
        assertEquals(1, fetches)
    }

    @Test
    fun `冷启动离线已知：先回离线结果，后台校正一次`() {
        var fetches = 0
        val coordinator = coordinator(
            fetcher = {
                fetches++
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.ACTIVE, "coding_plan")
            },
        )

        val first = coordinator.snapshot(
            offline(AccountEntitlement.Status.NO_PLAN, "coding_plan_not_entitled"),
            token,
            force = false,
        )
        val second = coordinator.snapshot(
            offline(AccountEntitlement.Status.NO_PLAN, "coding_plan_not_entitled"),
            token,
            force = false,
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, first.status)
        assertEquals(AccountEntitlement.Status.ACTIVE, second.status)
        assertEquals(1, fetches)
    }

    @Test
    fun `没有 token：不发请求`() {
        var fetches = 0
        val coordinator = coordinator(
            fetcher = {
                fetches++
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.ACTIVE, "coding_plan")
            },
        )

        val result = coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), null, force = true)

        assertEquals(AccountEntitlement.Status.UNKNOWN, result.status)
        assertEquals(0, fetches)
        assertNull(coordinator.fetchedAt())
    }

    @Test
    fun `缓存只写 planStatus reason fetchedAt，不含 token`() {
        val logs = mutableListOf<String>()
        val coordinator = coordinator(
            fetcher = {
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.ACTIVE, "coding_plan")
            },
            logs = logs,
        )

        coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = true)
        val content = cacheFile.readText()

        assertTrue(content.contains("planStatus"))
        assertTrue(content.contains("reason"))
        assertTrue(content.contains("fetchedAt"))
        assertFalse(content.contains("super-secret-token"))
        assertFalse(content.contains("Authorization"))
        assertFalse(logs.joinToString("\n").contains("super-secret-token"))
        assertEquals(1, logs.size)
        assertNotNull(PlanEntitlementCache(cacheFile).read())
    }

    @Test
    fun `缓存过期且冷启动已消费：再次 snapshot 触发一次刷新，失败不重复风暴`() {
        writeCache(
            PlanEntitlementCache.Entry(
                AccountEntitlement.Status.NO_PLAN,
                "old",
                now - 60_000,
            ),
        )
        var fetches = 0
        val coordinator = coordinator(
            fetcher = {
                fetches++
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.ACTIVE, "coding_plan")
            },
        )
        // 冷启动第一次 snapshot 消费 coldStart 并刷新，fetchedAt 更新为 now。
        coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        assertEquals(1, fetches)

        // 推进 11 分钟：缓存过期（TTL 10 分钟）。
        now += 11 * 60 * 1_000L
        coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        assertEquals(2, fetches)
        // 同一过期缓存条目不再重复触发刷新（避免每次 status 都发请求）。
        coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        assertEquals(2, fetches)
    }

    @Test
    fun `缓存过期且冷启动已消费：刷新失败后不重复自动重试`() {
        writeCache(
            PlanEntitlementCache.Entry(
                AccountEntitlement.Status.NO_PLAN,
                "old",
                now - 60_000,
            ),
        )
        var fetches = 0
        val coordinator = coordinator(
            fetcher = {
                fetches++
                AccountEntitlement.NetworkResult(AccountEntitlement.Status.UNKNOWN, "network_timeout")
            },
        )
        coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        assertEquals(1, fetches)

        now += 11 * 60 * 1_000L
        coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        assertEquals(2, fetches)
        coordinator.snapshot(offline(AccountEntitlement.Status.UNKNOWN), token, force = false)
        assertEquals(2, fetches)
    }
}
