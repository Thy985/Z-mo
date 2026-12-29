package com.zcode.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.SocketTimeoutException

/** 官方 `/api/biz/subscription/list` 映射；全部走 fake HTTP，不触网。 */
class AccountEntitlementNetworkTest {
    private data class Call(
        val url: String,
        val headers: Map<String, String>,
        val timeoutMs: Int,
    )

    private fun getter(
        code: Int,
        body: String?,
        calls: MutableList<Call> = mutableListOf(),
    ): AccountEntitlement.HttpGetter = AccountEntitlement.HttpGetter { url, headers, timeout ->
        calls += Call(url, headers, timeout)
        AccountEntitlement.HttpResult(code, body)
    }

    private fun coding(
        status: String = "VALID",
        inCurrentPeriod: Boolean = true,
        productName: String = "GLM Coding Lite",
    ): String = """{"productId":"coding-lite","productName":"$productName",
        "status":"$status","inCurrentPeriod":$inCurrentPeriod}"""

    @Test
    fun `有效 Coding Plan 订阅：active`() {
        val calls = mutableListOf<Call>()
        val result = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "business-token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = getter(200, """{"code":200,"success":true,"data":[${coding()}]}""", calls),
            timeoutMs = 8_000,
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, result.status)
        assertEquals("coding_plan", result.reason)
        assertEquals("https://api.z.ai/api/biz/subscription/list", calls.single().url)
        assertEquals("business-token", calls.single().headers["Authorization"])
        assertEquals(8_000, calls.single().timeoutMs)
    }

    @Test
    fun `BigModel 使用官方域名，Authorization 不加 Bearer`() {
        val calls = mutableListOf<Call>()
        AccountEntitlement.fetchSubscription(
            family = "bigmodel",
            authorization = "bm-token",
            defaultProviderId = "account:bigmodel-individual-coding-plan",
            http = getter(200, """{"code":200,"data":[]}""", calls),
        )

        assertEquals("https://bigmodel.cn/api/biz/subscription/list", calls.single().url)
        assertEquals("bm-token", calls.single().headers["Authorization"])
        assertFalse(calls.single().headers.getValue("Authorization").startsWith("Bearer "))
    }

    @Test
    fun `空订阅列表：no_plan`() {
        val result = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = getter(200, """{"code":200,"success":true,"data":[]}"""),
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, result.status)
        assertEquals("subscription_not_active", result.reason)
    }

    @Test
    fun `过期订阅：no_plan`() {
        val result = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = getter(
                200,
                """{"code":200,"data":[${coding(status = "EXPIRED", inCurrentPeriod = false)}]}""",
            ),
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, result.status)
    }

    @Test
    fun `Start Plan 产品有效：active`() {
        val result = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-start-plan",
            http = getter(
                200,
                """{"code":200,"data":[${coding(productName = "GLM Start Plan")}]}""",
            ),
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, result.status)
    }

    @Test
    fun `Start Plan 默认但订阅列表为空：unknown，不能判无套餐`() {
        val result = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-start-plan",
            http = getter(200, """{"code":200,"data":[]}"""),
        )

        assertEquals(AccountEntitlement.Status.UNKNOWN, result.status)
        assertEquals("start_plan_unverified", result.reason)
    }

    @Test
    fun `HTTP 401 或 403：auth_failed`() {
        for (code in listOf(401, 403)) {
            val result = AccountEntitlement.fetchSubscription(
                family = "zai",
                authorization = "expired-token",
                defaultProviderId = "account:zai-individual-coding-plan",
                http = getter(code, """{"code":$code}"""),
            )
            assertEquals(AccountEntitlement.Status.AUTH_FAILED, result.status)
            assertEquals("http_$code", result.reason)
        }
    }

    @Test
    fun `业务信封 401：auth_failed`() {
        val result = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "expired-token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = getter(200, """{"code":401,"success":false,"msg":"unauthorized"}"""),
        )

        assertEquals(AccountEntitlement.Status.AUTH_FAILED, result.status)
        assertEquals("business_401", result.reason)
    }

    @Test
    fun `超时：unknown，不抛异常`() {
        val result = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = AccountEntitlement.HttpGetter { _, _, _ ->
                throw SocketTimeoutException("timeout")
            },
        )

        assertEquals(AccountEntitlement.Status.UNKNOWN, result.status)
        assertEquals("network_timeout", result.reason)
    }

    @Test
    fun `字段缺失或损坏：unknown`() {
        val missing = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = getter(200, """{"code":200,"success":true}"""),
        )
        assertEquals(AccountEntitlement.Status.UNKNOWN, missing.status)
        assertEquals("data_missing", missing.reason)

        val malformed = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = getter(
                200,
                """{"code":200,"data":[{"productId":"coding-lite","status":"VALID"}]}""",
            ),
        )
        assertEquals(AccountEntitlement.Status.UNKNOWN, malformed.status)
        assertEquals("subscription_malformed", malformed.reason)
    }

    @Test
    fun `明确 unavailableReason 或 planStatus 按官方语义映射`() {
        val noPlan = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = getter(200, """{"code":200,"unavailableReason":"no_plan"}"""),
        )
        assertEquals(AccountEntitlement.Status.NO_PLAN, noPlan.status)

        val startPlan = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-start-plan",
            http = getter(200, """{"code":200,"planStatus":"start_plan"}"""),
        )
        assertEquals(AccountEntitlement.Status.ACTIVE, startPlan.status)

        val unknown = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "token",
            defaultProviderId = "account:zai-individual-coding-plan",
            http = getter(200, """{"code":200,"planStatus":"unknown"}"""),
        )
        assertEquals(AccountEntitlement.Status.UNKNOWN, unknown.status)
    }

    @Test
    fun `无 token 或 zai_cn：不发起 HTTP`() {
        var called = false
        val http = AccountEntitlement.HttpGetter { _, _, _ ->
            called = true
            AccountEntitlement.HttpResult(200, "{}")
        }
        val blank = AccountEntitlement.fetchSubscription(
            family = "zai",
            authorization = "",
            defaultProviderId = null,
            http = http,
        )
        val unsupported = AccountEntitlement.fetchSubscription(
            family = "zai_cn",
            authorization = "cn-token",
            defaultProviderId = null,
            http = http,
        )

        assertEquals("credentials_missing", blank.reason)
        assertEquals("unsupported_family_zai_cn", unsupported.reason)
        assertTrue(!called)
    }
}
