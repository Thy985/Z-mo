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

    /** 官方明确表示账号未通过鉴权/未连接的原因值。 */
    private val authReasons = setOf(
        "coding_plan_not_authenticated",
        "coding_plan_not_connected",
        "coding_plan_auth_failed",
        "unauthorized",
        "unauthenticated",
        "not_authenticated",
        "login_required",
        "token_expired",
        "token_invalid",
        "auth_required",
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
        // 兼容两代落盘：provider_config 的 rule.config 与官方 v2 providers[] 的顶层字段。
        val config = providerConfig(rule)
        val enabled = nullableBoolean(config, "enabled")
        val reason = config.optString("systemDisabledReason").trim()
        val entitled = nullableBoolean(access(rule), "entitled")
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
        // 未启用且没有官方禁用原因：无法判定权益，保持 unknown。
        if (enabled == false) return Facts(Status.UNKNOWN, "provider_disabled", providerId)
        // 官方 v2 把账号资格收敛到 zhipu-account.access.entitled。
        if (entitled == false) {
            return Facts(Status.NO_PLAN, "access_not_entitled", providerId)
        }
        if (entitled == true) return Facts(Status.ACTIVE, "", providerId)
        if (enabled == true) return Facts(Status.ACTIVE, "", providerId)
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

    private fun providerId(rule: JSONObject): String? {
        val id = rule.optString("providerId").ifEmpty { rule.optString("id") }
        return id.trim().takeIf { it.isNotEmpty() }
    }

    /** provider_config 的规则字段在 `config` 下；官方 v2 providers[] 直接在顶层。 */
    private fun providerConfig(rule: JSONObject): JSONObject =
        rule.optJSONObject("config") ?: rule

    private fun access(rule: JSONObject): JSONObject? =
        providerConfig(rule).optJSONObject("access")

    private fun nullableBoolean(source: JSONObject?, key: String): Boolean? {
        if (source == null || !source.has(key) || source.isNull(key)) return null
        return source.optBoolean(key, false)
    }

    private fun isAccountProvider(rule: JSONObject): Boolean {
        val id = providerId(rule) ?: ""
        if (id.startsWith("account:")) return true
        val type = access(rule)?.optString("type")?.trim()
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
        if (lower in authReasons) return true
        // 不按裸 "auth" 子串匹配：`oauth_provider_inactive` 不是鉴权失败。
        return lower.contains("credential") ||
            lower.contains("auth_failed") ||
            lower.contains("not_authenticated") ||
            lower.contains("unauthorized") ||
            lower.contains("token_expired") ||
            lower.contains("token_invalid")
    }
}
