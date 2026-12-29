package com.zcode.mobile

import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * 账号权益事实：只离线读官方落盘文件，不请求任何网络端点。
 *
 * 优先级：
 * 1. `~/.zcode/v2/model-providers.json` 的 provider 规则；
 * 2. 缺失或没有账号 Provider 时，退回 `provider_config.json` 的
 *    `providerConfigRules.providerRules`。
 *
 * 兼容三种落盘形态：
 * - legacy `providerRules[]`，字段在 `config.enabled/systemDisabledReason`；
 * - 官方 v2 `providers[]`，字段在顶层 `id/enabled/systemDisabledReason`、
 *   `access.type/access.entitled`；
 * - 以 Provider id 为 key 的 map（root / `providers` / `providerRules`）。
 *
 * 判定只看账号 Provider 规则：
 * - `coding_plan_not_entitled` / `access.entitled=false` → [Status.NO_PLAN]；
 * - 鉴权失败/凭据不可用 → [Status.AUTH_FAILED]；
 * - 启用且没有禁用原因/明确有资格 → [Status.ACTIVE]；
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

    private data class ProviderRule(val key: String?, val json: JSONObject)

    private const val TAG = "ZmoAuth"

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

    private val accountAccessTypes = setOf("zhipu-account", "zcode-account")

    private val knownIdPrefixes = listOf("account:", "builtin:", "preset:", "custom:", "provider:")

    /** 官方账号 Provider 的规范 id（去掉前缀后的形态）。 */
    private val accountCanonicalIds = setOf(
        "zai-individual-coding-plan",
        "zai-team-coding-plan",
        "zai-start-plan",
        "zai-offpeak-idle-plan",
        "zai-highspeed-card",
        "bigmodel-individual-coding-plan",
        "bigmodel-team-coding-plan",
        "bigmodel-start-plan",
        "bigmodel-offpeak-idle-plan",
        "bigmodel-highspeed-card",
    )

    /** 老版本内置 id 与新账号 id 的别名。 */
    private val legacyIdAliases = mapOf(
        "zai-coding-plan" to "zai-individual-coding-plan",
        "bigmodel-coding-plan" to "bigmodel-individual-coding-plan",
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
        val defaultProviderId = defaultProviderId(providerConfigJson)
        val primary = providerRules(modelProvidersJson)
        val fallback = providerRules(providerConfigJson)
        val rules = primary?.takeIf { list -> list.any(::isAccountProvider) }
            ?: fallback?.takeIf { list -> list.any(::isAccountProvider) }
            ?: primary
            ?: fallback
            ?: return Facts(Status.UNKNOWN, "provider_rules_missing", defaultProviderId)
        val accountRules = rules.filter(::isAccountProvider)
        if (accountRules.isEmpty()) {
            return Facts(
                Status.UNKNOWN,
                missingProviderReason(defaultProviderId),
                defaultProviderId,
            )
        }
        val rule = selectedAccountRule(accountRules, defaultProviderId)
            ?: return Facts(
                Status.UNKNOWN,
                "account_provider_rule_missing:$defaultProviderId",
                defaultProviderId,
            )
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

    /**
     * 只读诊断入口：行为与 [resolve] 完全一致，仅额外把候选文件与规则判定写到 logcat。
     * 所有日志都是 best-effort，任何解析/打印异常都不影响返回结果。
     */
    fun diagnose(
        modelProvidersFile: File?,
        providerConfigFile: File?,
        modelProvidersJson: String?,
        providerConfigJson: String?,
        credentialsPresent: Boolean,
        credentialError: String,
    ): Facts {
        val facts = resolve(
            modelProvidersJson = modelProvidersJson,
            providerConfigJson = providerConfigJson,
            credentialsPresent = credentialsPresent,
            credentialError = credentialError,
        )
        runCatching {
            logDiagnostics(
                modelProvidersFile = modelProvidersFile,
                providerConfigFile = providerConfigFile,
                modelProvidersJson = modelProvidersJson,
                providerConfigJson = providerConfigJson,
                credentialsPresent = credentialsPresent,
                facts = facts,
            )
        }
        return facts
    }

    private fun logDiagnostics(
        modelProvidersFile: File?,
        providerConfigFile: File?,
        modelProvidersJson: String?,
        providerConfigJson: String?,
        credentialsPresent: Boolean,
        facts: Facts,
    ) {
        Log.i(TAG, "[entitlement] credentialsPresent=$credentialsPresent")
        logCandidate("model-providers.json", modelProvidersFile, modelProvidersJson)
        logCandidate("provider_config.json", providerConfigFile, providerConfigJson)
        Log.i(TAG, "[entitlement] defaultProviderId=${defaultProviderId(providerConfigJson) ?: "-"}")
        logRules("model-providers.json", providerRules(modelProvidersJson))
        logRules("provider_config.json", providerRules(providerConfigJson))
        Log.i(
            TAG,
            "[entitlement] selectedProviderId=${facts.providerId ?: "-"} " +
                "planStatus=${facts.status.wire} reason=${facts.reason.ifEmpty { "-" }}",
        )
    }

    private fun logCandidate(label: String, file: File?, json: String?) {
        val exists = file?.isFile == true
        val size = if (exists) runCatching { file.length() }.getOrDefault(-1L) else -1L
        Log.i(
            TAG,
            "[entitlement] candidate=$label path=${file?.absolutePath ?: "-"} " +
                "exists=$exists sizeBytes=$size readable=${json != null}",
        )
        if (json.isNullOrBlank()) {
            Log.i(TAG, "[entitlement] source=$label shape=missing rules=0")
            return
        }
        val text = json.trim()
        val shape = when {
            text.startsWith("[") -> "array"
            text.startsWith("{") -> "object"
            else -> "invalid"
        }
        val detail = if (shape == "object") {
            val root = runCatching { JSONObject(text) }.getOrNull()
            if (root == null) {
                "parseError=JSONObject"
            } else {
                "topKeys=${keysOf(root)}"
            }
        } else if (shape == "array") {
            val array = runCatching { JSONArray(text) }.getOrNull()
            if (array == null) {
                "parseError=JSONArray"
            } else {
                "length=${array.length()} firstKeys=${array.optJSONObject(0)?.let(::keysOf) ?: "[]"}"
            }
        } else {
            "parseError=not_json"
        }
        Log.i(TAG, "[entitlement] source=$label shape=$shape $detail")
    }

    private fun keysOf(json: JSONObject): String {
        val keys = json.keys()
        val values = mutableListOf<String>()
        while (keys.hasNext() && values.size < 20) values += keys.next()
        val suffix = if (keys.hasNext()) ",..." else ""
        return values.joinToString(prefix = "[", postfix = "$suffix]")
    }

    private fun logRules(label: String, rules: List<ProviderRule>?) {
        if (rules == null) {
            Log.i(TAG, "[entitlement] source=$label parsedRules=0")
            return
        }
        Log.i(TAG, "[entitlement] source=$label parsedRules=${rules.size}")
        rules.forEachIndexed { index, rule ->
            val access = access(rule)
            val config = providerConfig(rule)
            val type = access?.optString("type")?.trim().orEmpty().ifEmpty { "-" }
            val enabled = nullableBoolean(config, "enabled")?.toString() ?: "missing"
            val reason = config.optString("systemDisabledReason").trim().ifEmpty { "-" }
            val entitled = nullableBoolean(access, "entitled")?.toString() ?: "missing"
            val (account, why) = accountDecision(rule)
            Log.i(
                TAG,
                "[entitlement] rule[$label][$index] id=${providerId(rule) ?: "-"} " +
                    "access.type=$type config.enabled=$enabled " +
                    "config.systemDisabledReason=$reason access.entitled=$entitled " +
                    "accountProvider=$account why=$why",
            )
        }
    }

    /** 兼容官方可能出现的几种容器形态，始终只取 provider 规则列表。 */
    private fun providerRules(json: String?): List<ProviderRule>? {
        if (json.isNullOrBlank()) return null
        val text = json.trim()
        if (text.startsWith("[")) {
            val array = runCatching { JSONArray(text) }.getOrNull() ?: return null
            return arrayRules(array).takeIf { it.isNotEmpty() }
        }
        val root = runCatching { JSONObject(text) }.getOrNull() ?: return null
        val containers = listOf(
            root.opt("providerRules"),
            root.optJSONObject("config")?.opt("providerRules"),
            root.optJSONObject("config")
                ?.optJSONObject("providerConfigRules")
                ?.opt("providerRules"),
            root.optJSONObject("providerConfigRules")?.opt("providerRules"),
            root.opt("providers"),
            root.optJSONObject("config")?.opt("providers"),
            root.opt("accountProviders"),
            root.optJSONObject("config")?.opt("accountProviders"),
        )
        for (container in containers) {
            val rules = rulesFrom(container)
            if (!rules.isNullOrEmpty()) return rules
        }
        // root 本身也可能是以 Provider id 为 key 的 map。
        return objectRules(root, onlyProviderKeys = true)?.takeIf { it.isNotEmpty() }
    }

    private fun rulesFrom(value: Any?): List<ProviderRule>? = when (value) {
        is JSONArray -> arrayRules(value).takeIf { it.isNotEmpty() }
        is JSONObject -> objectRules(value, onlyProviderKeys = true)?.takeIf { it.isNotEmpty() }
        else -> null
    }

    private fun arrayRules(array: JSONArray): List<ProviderRule> =
        (0 until array.length())
            .mapNotNull { array.optJSONObject(it) }
            .map { ProviderRule(null, it) }

    private fun objectRules(
        source: JSONObject,
        onlyProviderKeys: Boolean,
    ): List<ProviderRule>? {
        val rules = mutableListOf<ProviderRule>()
        val keys = source.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            if (onlyProviderKeys && !looksLikeProviderId(key)) continue
            val value = source.optJSONObject(key) ?: continue
            rules += ProviderRule(key, value)
        }
        return rules.takeIf { it.isNotEmpty() }
    }

    private fun looksLikeProviderId(key: String): Boolean {
        val lower = key.trim().lowercase()
        if (lower.isEmpty()) return false
        return lower.contains(":") ||
            lower.startsWith("zai-") ||
            lower.startsWith("bigmodel-") ||
            lower.startsWith("byok-")
    }

    private fun rawProviderId(rule: ProviderRule): String {
        val explicit = rule.json.optString("providerId")
            .ifEmpty { rule.json.optString("id") }
            .ifEmpty { rule.json.optJSONObject("config")?.optString("providerId").orEmpty() }
            .trim()
        if (explicit.isNotEmpty() && explicit != "null") return explicit
        return rule.key?.trim().orEmpty()
    }

    private fun providerId(rule: ProviderRule): String? =
        rawProviderId(rule).takeIf { it.isNotEmpty() }

    /** 去掉 `account:` / `builtin:` 等前缀，并把老内置 id 归一到新账号 id。 */
    private fun canonicalProviderId(raw: String?): String? {
        var id = raw?.trim()?.lowercase().orEmpty()
        if (id.isEmpty()) return null
        var changed = true
        while (changed) {
            changed = false
            for (prefix in knownIdPrefixes) {
                if (id.startsWith(prefix)) {
                    id = id.substring(prefix.length)
                    changed = true
                }
            }
        }
        id = legacyIdAliases[id] ?: id
        return id.takeIf { it.isNotEmpty() }
    }

    private fun isAccountCanonical(canonical: String?): Boolean {
        if (canonical == null) return false
        return canonical in accountCanonicalIds ||
            canonical.startsWith("zai-") ||
            canonical.startsWith("bigmodel-")
    }

    /** provider_config 的规则字段在 `config` 下；官方 v2 providers[] 直接在顶层。 */
    private fun providerConfig(rule: ProviderRule): JSONObject =
        rule.json.optJSONObject("config") ?: rule.json

    private fun access(rule: ProviderRule): JSONObject? =
        providerConfig(rule).optJSONObject("access") ?: rule.json.optJSONObject("access")

    private fun nullableBoolean(source: JSONObject?, key: String): Boolean? {
        if (source == null || !source.has(key) || source.isNull(key)) return null
        return source.optBoolean(key, false)
    }

    private fun isAccountProvider(rule: ProviderRule): Boolean = accountDecision(rule).first

    private fun accountDecision(rule: ProviderRule): Pair<Boolean, String> {
        val rawId = rawProviderId(rule).lowercase()
        if (rawId.startsWith("account:")) return true to "id_account_prefix"
        val canonical = canonicalProviderId(rawId)
        if (isAccountCanonical(canonical)) {
            return true to "id_account_family:${canonical ?: "-"}"
        }
        val type = access(rule)?.optString("type")?.trim()?.lowercase()
        if (type in accountAccessTypes) return true to "access_type:$type"
        // 只有账号 Provider 的 access 才会带 entitled；字段存在即可确认身份。
        if (access(rule)?.has("entitled") == true) return true to "access_entitled_present"
        val reason = providerConfig(rule)
            .optString("systemDisabledReason")
            .trim()
            .lowercase()
        if (reason.startsWith("coding_plan_")) return true to "reason:$reason"
        return false to "not_account_provider"
    }

    /**
     * 默认选择若指向账号 Provider，必须精确命中同一条规则，避免拿别的套餐顶替；
     * 默认选择是 BYOK 时，任取一条账号规则描述账号权益。
     */
    private fun selectedAccountRule(
        accountRules: List<ProviderRule>,
        defaultProviderId: String?,
    ): ProviderRule? {
        if (defaultProviderId.isNullOrBlank()) return accountRules.firstOrNull()
        val defaultCanonical = canonicalProviderId(defaultProviderId)
        if (defaultCanonical != null) {
            accountRules.firstOrNull {
                canonicalProviderId(rawProviderId(it)) == defaultCanonical
            }?.let { return it }
        }
        if (!defaultLooksLikeAccount(defaultProviderId)) return accountRules.firstOrNull()
        return null
    }

    private fun defaultLooksLikeAccount(providerId: String): Boolean {
        val lower = providerId.trim().lowercase()
        return lower.startsWith("account:") ||
            isAccountCanonical(canonicalProviderId(lower))
    }

    private fun defaultProviderId(providerConfigJson: String?): String? {
        if (providerConfigJson.isNullOrBlank()) return null
        val root = runCatching { JSONObject(providerConfigJson) }.getOrNull() ?: return null
        val selection = root.optJSONObject("defaultModelSelection")
            ?: root.optJSONObject("config")?.optJSONObject("defaultModelSelection")
            ?: root.optJSONObject("modelSelection")
            ?: root.optJSONObject("config")?.optJSONObject("modelSelection")
        return selection?.optString("providerId")?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun missingProviderReason(defaultProviderId: String?): String =
        if (defaultProviderId.isNullOrBlank()) {
            "account_provider_missing"
        } else {
            "account_provider_missing:$defaultProviderId"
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
