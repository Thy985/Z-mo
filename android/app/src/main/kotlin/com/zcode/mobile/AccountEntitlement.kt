package com.zcode.mobile

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL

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
        AUTH_FAILED("auth_failed");

        companion object {
            fun fromWire(value: String?): Status? = when (value?.trim()?.lowercase()) {
                "active" -> ACTIVE
                "no_plan" -> NO_PLAN
                "auth_failed" -> AUTH_FAILED
                "unknown" -> UNKNOWN
                else -> null
            }
        }
    }

    data class HttpResult(val statusCode: Int, val body: String?)

    /** 便于 JVM 单测注入 fake HTTP；实现只允许 HTTPS。 */
    fun interface HttpGetter {
        fun get(url: String, headers: Map<String, String>, timeoutMs: Int): HttpResult
    }

    data class NetworkResult(val status: Status, val reason: String)

    data class Facts(
        val status: Status,
        val reason: String,
        val providerId: String? = null,
    )

    private data class ProviderRule(val key: String?, val json: JSONObject)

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
     * 官方个人订阅接口：`GET /api/biz/subscription/list`。
     * - Z.AI：`https://api.z.ai/api/biz/subscription/list`
     * - BigModel：`https://bigmodel.cn/api/biz/subscription/list`
     *
     * `Authorization` 直接放登录凭据里的业务 token，官方明确要求不要加 `Bearer`。
     * 只允许 HTTPS；超时由调用方传 8s；不做重试。
     */
    fun fetchSubscription(
        family: String,
        authorization: String,
        defaultProviderId: String?,
        http: HttpGetter = UrlConnectionHttpGetter,
        timeoutMs: Int = 8_000,
    ): NetworkResult {
        if (authorization.isBlank()) return NetworkResult(Status.UNKNOWN, "credentials_missing")
        val url = when (family) {
            "zai" -> "https://api.z.ai/api/biz/subscription/list"
            "bigmodel" -> "https://bigmodel.cn/api/biz/subscription/list"
            else -> return NetworkResult(Status.UNKNOWN, "unsupported_family_$family")
        }
        val response = try {
            http.get(
                url,
                mapOf(
                    "Authorization" to authorization,
                    "Accept" to "application/json",
                ),
                timeoutMs,
            )
        } catch (_: SocketTimeoutException) {
            return NetworkResult(Status.UNKNOWN, "network_timeout")
        } catch (_: IOException) {
            return NetworkResult(Status.UNKNOWN, "network_error")
        } catch (_: Exception) {
            return NetworkResult(Status.UNKNOWN, "network_error")
        }
        if (response.statusCode == 401 || response.statusCode == 403) {
            return NetworkResult(Status.AUTH_FAILED, "http_${response.statusCode}")
        }
        if (response.statusCode !in 200..299) {
            return NetworkResult(Status.UNKNOWN, "http_${response.statusCode}")
        }
        return parseSubscription(response.body, defaultProviderId)
    }

    private fun parseSubscription(body: String?, defaultProviderId: String?): NetworkResult {
        val text = body?.trim().orEmpty()
        if (text.isEmpty()) return NetworkResult(Status.UNKNOWN, "empty_body")
        val root = runCatching { JSONObject(text) }.getOrNull()
            ?: return NetworkResult(Status.UNKNOWN, "invalid_json")
        val code = if (root.has("code") && !root.isNull("code")) {
            root.optInt("code", -1)
        } else {
            null
        }
        val success = if (root.has("success") && !root.isNull("success")) {
            root.optBoolean("success", true)
        } else {
            true
        }
        if (!success || (code != null && code != 0 && code != 200)) {
            if (code == 401 || code == 403) {
                return NetworkResult(Status.AUTH_FAILED, "business_$code")
            }
            return NetworkResult(
                Status.UNKNOWN,
                if (code == null) "business_failed" else "business_$code",
            )
        }
        when (root.optString("unavailableReason").trim().lowercase()) {
            "no_plan" -> return NetworkResult(Status.NO_PLAN, "unavailable_no_plan")
            "not_authenticated" -> return NetworkResult(Status.AUTH_FAILED, "not_authenticated")
            "unavailable" -> return NetworkResult(Status.UNKNOWN, "unavailable")
        }
        when (root.optString("planStatus").trim().lowercase()) {
            "coding_plan", "start_plan" ->
                return NetworkResult(Status.ACTIVE, "plan_status_coding_plan")
            "no_plan" -> return NetworkResult(Status.NO_PLAN, "plan_status_no_plan")
            "unknown" -> return NetworkResult(Status.UNKNOWN, "plan_status_unknown")
        }
        val data = root.optJSONArray("data")
            ?: return NetworkResult(Status.UNKNOWN, "data_missing")
        var sawPlanProduct = false
        var malformedPlan = false
        for (index in 0 until data.length()) {
            val item = data.optJSONObject(index) ?: continue
            val name = buildString {
                append(item.optString("productId").trim())
                append(' ')
                append(item.optString("productName").trim())
            }.lowercase()
            // 官方个人订阅同时承载 Coding Plan / Start Plan，两者都算账号套餐。
            if (!name.contains("coding") && !name.contains("start")) continue
            sawPlanProduct = true
            val status = item.optString("status").trim().uppercase()
            val inCurrentPeriod = if (
                item.has("inCurrentPeriod") && !item.isNull("inCurrentPeriod")
            ) {
                item.optBoolean("inCurrentPeriod", false)
            } else {
                null
            }
            if (status.isEmpty() || inCurrentPeriod == null) {
                malformedPlan = true
                continue
            }
            if (status == "VALID" && inCurrentPeriod) {
                return NetworkResult(Status.ACTIVE, "coding_plan")
            }
        }
        if (malformedPlan) return NetworkResult(Status.UNKNOWN, "subscription_malformed")
        val noPlanSupported = supportsNoPlan(defaultProviderId)
        return if (sawPlanProduct || noPlanSupported) {
            NetworkResult(Status.NO_PLAN, "subscription_not_active")
        } else {
            // 默认是 Start Plan 时，subscription/list 不能证明无权益。
            NetworkResult(Status.UNKNOWN, "start_plan_unverified")
        }
    }

    private fun supportsNoPlan(defaultProviderId: String?): Boolean {
        if (defaultProviderId.isNullOrBlank()) return true
        val canonical = canonicalProviderId(defaultProviderId) ?: return true
        if (canonical.startsWith("byok-")) return true
        return canonical.contains("coding-plan")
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

/** 默认 HTTPS GET；不跟随跨域跳转，避免 Authorization 被带到非官方地址。 */
internal object UrlConnectionHttpGetter : AccountEntitlement.HttpGetter {
    private const val MAX_BODY_CHARS = 1_000_000

    override fun get(
        url: String,
        headers: Map<String, String>,
        timeoutMs: Int,
    ): AccountEntitlement.HttpResult {
        require(url.startsWith("https://")) { "only https is allowed" }
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = timeoutMs
            readTimeout = timeoutMs
            useCaches = false
            instanceFollowRedirects = false
            setRequestProperty("Accept", "application/json")
            headers.forEach { (key, value) -> setRequestProperty(key, value) }
        }
        return try {
            val code = connection.responseCode
            val stream: InputStream? = if (code in 200..299) {
                connection.inputStream
            } else {
                connection.errorStream
            }
            val body = stream?.bufferedReader(Charsets.UTF_8)?.use { reader ->
                val buffer = CharArray(8_192)
                val builder = StringBuilder()
                while (builder.length < MAX_BODY_CHARS) {
                    val read = reader.read(buffer)
                    if (read <= 0) break
                    builder.append(buffer, 0, read)
                }
                builder.toString()
            }
            AccountEntitlement.HttpResult(code, body)
        } finally {
            connection.disconnect()
        }
    }
}
