package com.zcode.mobile

import org.junit.Assert.assertEquals
import org.junit.Test

/** 账号权益离线判定：四种状态 + 字段缺失，不触达网络与 Android API。 */
class AccountEntitlementTest {
    private fun providers(vararg rules: String): String {
        return """{"providerRules":[${rules.joinToString(",")}]}"""
    }

    private fun accountRule(
        providerId: String = "account:zai-start-plan",
        enabled: Boolean? = true,
        reason: String? = null,
        accessType: String = "zhipu-account",
    ): String {
        val fields = buildList {
            if (enabled != null) add(""""enabled":$enabled""")
            if (reason != null) add(""""systemDisabledReason":"$reason"""")
            add(""""access":{"type":"$accessType"}""")
        }
        return """{"providerId":"$providerId","config":{${fields.joinToString(",")}}}"""
    }

    private fun config(providerId: String = "account:zai-start-plan"): String =
        """{"config":{"defaultModelSelection":{"providerId":"$providerId","modelId":"GLM-5.4"}}}"""

    @Test
    fun `账号 Provider 启用且无禁用原因：active`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(accountRule()),
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, facts.status)
        assertEquals("", facts.reason)
        assertEquals("account:zai-start-plan", facts.providerId)
    }

    @Test
    fun `coding_plan_not_entitled：no_plan`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(
                accountRule(enabled = false, reason = "coding_plan_not_entitled"),
            ),
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, facts.status)
        assertEquals("coding_plan_not_entitled", facts.reason)
    }

    @Test
    fun `凭据不可用：auth_failed`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(accountRule()),
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "凭据解析失败：IllegalArgumentException",
        )

        assertEquals(AccountEntitlement.Status.AUTH_FAILED, facts.status)
        assertEquals("credential_unavailable", facts.reason)
    }

    @Test
    fun `禁用原因指向鉴权失败：auth_failed`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(
                accountRule(enabled = false, reason = "oauth_token_expired"),
            ),
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.AUTH_FAILED, facts.status)
        assertEquals("oauth_token_expired", facts.reason)
    }

    @Test
    fun `字段缺失无法判定：unknown，不猜成无套餐`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(
                """{"providerId":"account:zai-start-plan","config":{}}""",
            ),
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.UNKNOWN, facts.status)
        assertEquals("enabled_missing", facts.reason)
    }

    @Test
    fun `model-providers 缺失：退回 provider_config 的 providerRules`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = null,
            providerConfigJson = """{"config":{"providerConfigRules":{"providerRules":[
                ${accountRule()}
            ]}}}""",
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, facts.status)
    }

    @Test
    fun `model-providers 只有 BYOK 规则：继续看 provider_config 的账号规则`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(
                """{"providerId":"byok-developer","config":{"enabled":true}}""",
            ),
            providerConfigJson = """{"config":{"providerConfigRules":{"providerRules":[
                ${accountRule()}
            ]}}}""",
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, facts.status)
    }

    @Test
    fun `文件缺失或没有账号 Provider：unknown`() {
        assertEquals(
            AccountEntitlement.Status.UNKNOWN,
            AccountEntitlement.resolve(null, null, credentialsPresent = true, credentialError = "")
                .status,
        )
        val noAccount = AccountEntitlement.resolve(
            modelProvidersJson = providers(
                """{"providerId":"byok-developer","config":{"enabled":true}}""",
            ),
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )
        assertEquals(AccountEntitlement.Status.UNKNOWN, noAccount.status)
        assertEquals(
            "account_provider_missing:account:zai-start-plan",
            noAccount.reason,
        )
    }

    @Test
    fun `没有凭据：unknown（未登录不等于鉴权失败）`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(accountRule()),
            providerConfigJson = config(),
            credentialsPresent = false,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.UNKNOWN, facts.status)
        assertEquals("credentials_missing", facts.reason)
    }

    @Test
    fun `其它禁用原因保留但按 unknown 处理；provider disabled 也是 unknown`() {
        val otherReason = AccountEntitlement.resolve(
            modelProvidersJson = providers(accountRule(enabled = false, reason = "region_restricted")),
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )
        assertEquals(AccountEntitlement.Status.UNKNOWN, otherReason.status)
        assertEquals("region_restricted", otherReason.reason)

        val disabled = AccountEntitlement.resolve(
            modelProvidersJson = providers(accountRule(enabled = false)),
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )
        assertEquals(AccountEntitlement.Status.UNKNOWN, disabled.status)
        assertEquals("provider_disabled", disabled.reason)
    }

    @Test
    fun `嵌套 config 容器同样能读到 providerRules`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{"config":{"providerRules":[${accountRule()}]}}""",
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, facts.status)
    }

    @Test
    fun `官方 v2 providers：id、顶层 enabled 与 access_entitled 生效`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{"schemaVersion":"zcode.model-providers.v2","providers":[{
                "id":"account:zai-start-plan",
                "name":"Z.ai",
                "enabled":true,
                "access":{"type":"zhipu-account","family":"zai","mode":"start-plan","entitled":true},
                "apiKey":"",
                "models":[]
            }]}""",
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, facts.status)
        assertEquals("account:zai-start-plan", facts.providerId)
    }

    @Test
    fun `官方 v2 access_entitled=false：no_plan`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{"schemaVersion":"zcode.model-providers.v2","providers":[{
                "id":"account:zai-start-plan",
                "enabled":true,
                "access":{"type":"zhipu-account","family":"zai","mode":"start-plan","entitled":false}
            }]}""",
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, facts.status)
        assertEquals("access_not_entitled", facts.reason)
    }

    @Test
    fun `官方 v2 coding_plan_not_authenticated：auth_failed`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{"schemaVersion":"zcode.model-providers.v2","providers":[{
                "id":"account:zai-start-plan",
                "enabled":true,
                "systemDisabledReason":"coding_plan_not_authenticated",
                "access":{"type":"zhipu-account","family":"zai","mode":"start-plan","entitled":false}
            }]}""",
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.AUTH_FAILED, facts.status)
        assertEquals("coding_plan_not_authenticated", facts.reason)
    }

    @Test
    fun `账号 Provider 未启用：即使有资格也按 unknown 处理`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{"schemaVersion":"zcode.model-providers.v2","providers":[{
                "id":"account:zai-start-plan",
                "enabled":false,
                "access":{"type":"zhipu-account","family":"zai","mode":"start-plan","entitled":true}
            }]}""",
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.UNKNOWN, facts.status)
        assertEquals("provider_disabled", facts.reason)
    }

    @Test
    fun `oauth_provider_inactive 不是鉴权失败，按待确认处理`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{"schemaVersion":"zcode.model-providers.v2","providers":[{
                "id":"account:zai-start-plan",
                "enabled":false,
                "systemDisabledReason":"oauth_provider_inactive",
                "access":{"type":"zhipu-account","family":"zai","mode":"start-plan"}
            }]}""",
            providerConfigJson = config(),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.UNKNOWN, facts.status)
        assertEquals("oauth_provider_inactive", facts.reason)
    }

    @Test
    fun `account zai-individual-coding-plan 且 entitled=false：no_plan`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{"providers":[{
                "id":"account:zai-individual-coding-plan",
                "enabled":true,
                "access":{"type":"zhipu-account","family":"zai","mode":"individual-coding-plan","entitled":false}
            }]}""",
            providerConfigJson = config("account:zai-individual-coding-plan"),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, facts.status)
        assertEquals("access_not_entitled", facts.reason)
        assertEquals("account:zai-individual-coding-plan", facts.providerId)
    }

    @Test
    fun `account zai-start-plan 且 coding_plan_not_entitled：no_plan`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(
                accountRule(providerId = "account:zai-start-plan", enabled = false, reason = "coding_plan_not_entitled"),
            ),
            providerConfigJson = config("account:zai-start-plan"),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, facts.status)
        assertEquals("coding_plan_not_entitled", facts.reason)
    }

    @Test
    fun `provider id 为 map key 时也能命中权益`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{
                "account:zai-individual-coding-plan":{
                    "enabled":true,
                    "access":{"type":"zhipu-account","entitled":false}
                }
            }""",
            providerConfigJson = config("account:zai-individual-coding-plan"),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, facts.status)
        assertEquals("access_not_entitled", facts.reason)
        assertEquals("account:zai-individual-coding-plan", facts.providerId)
    }

    @Test
    fun `去掉 account 前缀的 zai-individual-coding-plan 规则同样命中`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = """{"providers":[{
                "id":"zai-individual-coding-plan",
                "enabled":true,
                "access":{"type":"zhipu-account","entitled":false}
            }]}""",
            providerConfigJson = config("account:zai-individual-coding-plan"),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.NO_PLAN, facts.status)
    }

    @Test
    fun `老内置 id builtin zai-coding-plan 归一后命中 individual 计划`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(
                accountRule(providerId = "builtin:zai-coding-plan", enabled = true),
            ),
            providerConfigJson = config("account:zai-individual-coding-plan"),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, facts.status)
        assertEquals("builtin:zai-coding-plan", facts.providerId)
    }

    @Test
    fun `默认账号 Provider 没有对应规则：unknown 且原因带 id，不拿别的套餐顶替`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = providers(
                accountRule(providerId = "account:zai-start-plan", enabled = true),
            ),
            providerConfigJson = config("account:zai-individual-coding-plan"),
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.UNKNOWN, facts.status)
        assertEquals(
            "account_provider_rule_missing:account:zai-individual-coding-plan",
            facts.reason,
        )
        assertEquals("account:zai-individual-coding-plan", facts.providerId)
    }

    @Test
    fun `provider_config 的 providerRules 为 map 时也能读到嵌套 config`() {
        val facts = AccountEntitlement.resolve(
            modelProvidersJson = null,
            providerConfigJson = """{
                "config":{
                    "defaultModelSelection":{
                        "providerId":"account:zai-individual-coding-plan",
                        "modelId":"GLM-5.4"
                    },
                    "providerConfigRules":{
                        "providerRules":{
                            "account:zai-individual-coding-plan":{
                                "config":{
                                    "enabled":true,
                                    "access":{"type":"zhipu-account","entitled":true}
                                }
                            }
                        }
                    }
                }
            }""",
            credentialsPresent = true,
            credentialError = "",
        )

        assertEquals(AccountEntitlement.Status.ACTIVE, facts.status)
    }
}
