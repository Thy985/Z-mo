package com.zcode.mobile

import org.json.JSONArray
import org.json.JSONObject

/**
 * 账号权益事实：只离线读官方落盘文件，不请求任何网络端点。
 *
 * 优先级：
 * 1. `~/.zcode/v2/model-providers.json` 的 `providerRules[]`；
 * 2. 缺失时退回 `provider_config.json` 的 `providerConfigRules.providerRules`。
 *
 * 判定只看账号 Provider 规则里的 `config.enabled` 与
 * `config.systemDisabledReason`：
 * - `coding_plan_not_entitled` → [Status.NO_PLAN]；
 * - 鉴权失败/凭据不可用 → [Status.AUTH_FAILED]；
 * - 启用且没有禁用原因 → [Status.ACTIVE]；
 * - 其余字段缺失/无法判定 → [Status.UNKNOWN]，绝不猜测成「无可用套餐」。
 */
internal object AccountEntitlement {
    enum class Status(val wire: String) {
        ACTIVE("active"),
        NO_PLAN("no_plan"),
        UNKNOWN("unknown"),
        AUTH_FAILED("auth_failed"),
    }

    data class Facts(
        val status: Status,
        val reason: String,
        val providerId: String? = null,
    )

    private const val NO_PLAN_REASON = "coding_plan_not_entitled"

    /** 官方禁用原因里可能表示鉴权/凭据问题的关键字（小写匹配）。 */
    private val authReasonMarkers = listOf(
        "auth",
        "credential",
        "unauthorized",
        "unauthenticated",
        "not_authenticated",
        "login_required",
        "token_expired",
        "token_invalid",
    )

    /**
     * @param modelProvidersJson `model-providers.json` 原文；文件不存在传 null。
     * @param providerConfigJson `provider_config.json` 原文；文件不存在传 null。
     * @param credentialsPresent 凭据文件是否存在。
     * @param credentialError 凭据存在但解析失败的原因；为空表示没有错误。
     */
    fun resolve(
        modelProvidersJson: String?,
        providerConfigJson: String?,
        credentialsPresent: Boolean,
        credentialError: String,
    ): Facts {
        if (credentialError.trim().isNotEmpty()) {
            return Facts(Status.AUTH_FAILED, "credential_unavailable")
        }
        if (!credentialsPresent) {
            // 没有凭据不等于鉴权失败：无法判定权益，保持 unknown。
            return Facts(Status.UNKNOWN, "credentials_missing")
        }
        val primary = providerRules(modelProvidersJson)
        // 主文件没有账号 Provider 时再看 provider_config 的规则，避免漏掉账号权益。
        val rules = primary?.takeIf { candidates -> candidates.any(::isAccountProvider) }
            ?: providerRules(providerConfigJson)
            ?: primary
            ?: return Facts(Status.UNKNOWN, "provider_rules_missing")
        val accountRules = rules.filter(::isAccountProvider)
        if (accountRules.isEmpty()) {
            return Facts(Status.UNKNOWN, "account_provider_missing")
        }
        val rule = selectedAccountRule(accountRules, providerConfigJson)
        val providerId = providerId(rule)
        val config = rule.optJSONObject("config") ?: JSONObject()
        val enabled = if (config.has("enabled") && !config.isNull("enabled")) {
            config.optBoolean("enabled", false)
        } else {
            null
        }
        val reason = config.optString("systemDisabledReason").trim()
        if (reason == NO_PLAN_REASON) {
            return Facts(Status.NO_PLAN, reason, providerId)
        }
        if (isAuthReason(reason)) {
            return Facts(Status.AUTH_FAILED, reason, providerId)
        }
        if (reason.isNotEmpty()) {
            // 其它官方禁用原因不猜语义，保留原因让上层按「待确认」展示。
            return Facts(Status.UNKNOWN, reason, providerId)
        }
        if (enabled == true) return Facts(Status.ACTIVE, "", providerId)
        if (enabled == false) return Facts(Status.UNKNOWN, "provider_disabled", providerId)
        return Facts(Status.UNKNOWN, "enabled_missing", providerId)
    }

    /** 兼容官方可能出现的几种容器形态，始终只取 `providerRules[]`。 */
    private fun providerRules(json: String?): List<JSONObject>? {
        if (json.isNullOrBlank()) return null
        val text = json.trim()
        val rules = if (text.startsWith("[")) {
            runCatching { JSONArray(text) }.getOrNull()?.let(::objects)
        } else {
            runCatching { JSONObject(text) }.getOrNull()?.let(::findRulesArray)?.let(::objects)
        }
        return rules?.takeIf { it.isNotEmpty() }
    }

    private fun findRulesArray(root: JSONObject): JSONArray? =
        root.optJSONArray("providerRules")
            ?: root.optJSONObject("config")?.optJSONArray("providerRules")
            ?: root.optJSONObject("config")
                ?.optJSONObject("providerConfigRules")
                ?.optJSONArray("providerRules")
            ?: root.optJSONObject("providerConfigRules")?.optJSONArray("providerRules")
            ?: root.optJSONArray("providers")

    private fun objects(array: JSONArray): List<JSONObject> =
        (0 until array.length()).mapNotNull { array.optJSONObject(it) }

    private fun providerId(rule: JSONObject): String? =
        rule.optString("providerId").trim().takeIf { it.isNotEmpty() }

    private fun isAccountProvider(rule: JSONObject): Boolean {
        val id = providerId(rule) ?: ""
        if (id.startsWith("account:")) return true
        val type = rule.optJSONObject("config")
            ?.optJSONObject("access")
            ?.optString("type")
            ?.trim()
        return type == "zhipu-account" || type == "zcode-account"
    }

    /** 默认选择若指向账号 Provider，优先用它；否则取第一条账号规则。 */
    private fun selectedAccountRule(
        accountRules: List<JSONObject>,
        providerConfigJson: String?,
    ): JSONObject {
        val defaultProvider = providerConfigJson?.let { json ->
            runCatching {
                JSONObject(json)
                    .optJSONObject("config")
                    ?.optJSONObject("defaultModelSelection")
                    ?.optString("providerId")
                    ?.trim()
            }.getOrNull()
        }
        if (!defaultProvider.isNullOrEmpty()) {
            accountRules.firstOrNull { providerId(it) == defaultProvider }?.let { return it }
        }
        return accountRules.first()
    }

    private fun isAuthReason(reason: String): Boolean {
        if (reason.isEmpty()) return false
        val lower = reason.lowercase()
        return authReasonMarkers.any { lower.contains(it) }
    }
}
