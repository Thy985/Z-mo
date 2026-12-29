package com.zcode.mobile

import org.json.JSONObject
import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 已落盘账号状态的只读解析：`credentials.json` 的 `oauth:*:user_info` 与
 * `provider_config.json` 的 `defaultModelSelection`。
 *
 * 官方凭据容器可能把值加密成 `enc:v2:env:<指纹>:<iv>.<tag>.<密文>`（密钥来自同目录
 * `credential-secret`），因此展示账号身份前要先按官方算法解密；这里只读，不写回、
 * 不打印任何凭据值。纯函数便于 JVM 单测。
 */
internal object AccountProfile {
    private const val CREDENTIAL_PREFIX = "enc:v2:"
    private const val IV_BYTES = 12
    private const val TAG_BYTES = 16

    /** 账号身份读取结果：区分「未登录」「已登录但身份未知」「读取失败」。 */
    data class Identity(val label: String?, val signedIn: Boolean, val error: String)

    /** `provider_config.json` 的默认选择；`accountActive` 表示当前生效的是账号 Provider。 */
    data class ProviderSelection(
        val providerId: String?,
        val defaultModelId: String?,
        val accountActive: Boolean,
    )

    /** 只读账号业务 token；禁止日志/URL/持久化输出。 */
    class AccessToken internal constructor(
        val family: String,
        private val token: String,
    ) {
        fun value(): String = token

        override fun toString(): String = "AccessToken(family=$family, token=<redacted>)"
    }

    data class TokenResult(val token: AccessToken?, val error: String)

    private val identityFields = listOf("name", "displayName", "username", "email", "user_id", "id")
    private val userInfoKeys = listOf(
        "oauth:zai:user_info",
        "oauth:zai_cn:user_info",
        "oauth:bigmodel:user_info",
    )

    /**
     * 解析凭据容器：有 oauth token / user_info 即视为已登录；user_info 解不开时
     * 仍保留已登录判断，同时把原因回给 UI（不能误判为未登录）。
     */
    fun identity(credentialsJson: String, secretText: String?): Identity {
        val record = runCatching { JSONObject(credentialsJson) }.getOrElse {
            return Identity(null, false, "凭据文件不是合法 JSON")
        }
        val oauthKeys = record.keys().asSequence().filter { it.startsWith("oauth:") }.toList()
        val signedIn = oauthKeys.any { it.endsWith(":user_info") || it.endsWith(":access_token") }
        if (!signedIn) return Identity(null, false, "")

        val active = record.optString("oauth:active_provider").trim().takeIf { it.isNotEmpty() }
        val candidates = buildList {
            if (active != null) add("oauth:$active:user_info")
            addAll(userInfoKeys)
        }.distinct()

        var lastError: String? = null
        for (key in candidates) {
            val raw = record.optString(key)
            if (raw.isBlank()) continue
            try {
                val label = labelFromUserInfo(decryptIfNeeded(raw, secretText))
                if (!label.isNullOrBlank()) return Identity(label, true, "")
            } catch (error: Exception) {
                lastError = "凭据解析失败：${error.javaClass.simpleName}"
            }
        }
        // 有 token 但还没有可读的 user_info：仍算已登录，只是身份未知。
        return Identity(null, true, lastError ?: "")
    }

    /**
     * 读取当前登录渠道的业务 access token：只读、不解密以外不处理。
     * `zai` 的 `oauth:zai:access_token` 已是官方业务 token；`zai_cn` 尚无已核实业务端点，
     * 返回空 token 让上层保持离线判定，不猜端点。
     */
    fun accessToken(credentialsJson: String, secretText: String?): TokenResult {
        val record = runCatching { JSONObject(credentialsJson) }.getOrElse {
            return TokenResult(null, "凭据文件不是合法 JSON")
        }
        val active = runCatching {
            decryptIfNeeded(record.optString("oauth:active_provider").trim(), secretText).trim()
        }.getOrElse {
            return TokenResult(null, "凭据解析失败：${it.javaClass.simpleName}")
        }
        val families = when (active) {
            "zai" -> listOf("zai")
            "bigmodel" -> listOf("bigmodel")
            "zai_cn" -> return TokenResult(null, "")
            "" -> listOf("zai", "bigmodel")
            else -> return TokenResult(null, "")
        }
        val present = families.filter { family ->
            record.optString("oauth:$family:access_token").trim().isNotEmpty()
        }
        if (present.isEmpty()) return TokenResult(null, "")
        // 没有 active_provider 时，两家 token 同时存在不能猜渠道。
        if (active.isEmpty() && present.size > 1) {
            return TokenResult(null, "无法确定当前账号渠道")
        }
        val family = present.first()
        val raw = record.optString("oauth:$family:access_token").trim()
        return try {
            val token = decryptIfNeeded(raw, secretText).trim()
            if (token.isEmpty()) {
                TokenResult(null, "凭据为空")
            } else {
                TokenResult(AccessToken(family, token), "")
            }
        } catch (error: Exception) {
            TokenResult(null, "凭据解析失败：${error.javaClass.simpleName}")
        }
    }

    /** 官方 v2 凭据密文：AES-256-GCM，key = sha256(credential-secret 原文)。 */
    fun decryptIfNeeded(value: String, secretText: String?): String {
        if (!value.startsWith("enc:")) return value
        if (!value.startsWith(CREDENTIAL_PREFIX)) {
            throw IllegalStateException("不支持的凭据密文版本")
        }
        val parts = value.split(":", limit = 5)
        if (parts.size != 5 || parts[0] != "enc" || parts[1] != "v2") {
            throw IllegalArgumentException("凭据密文格式无效")
        }
        val payload = parts[4].split(".")
        if (payload.size != 3) throw IllegalArgumentException("凭据密文格式无效")
        val secret = secretText
        if (secret == null || secret.toByteArray(Charsets.UTF_8).size !in 32..4096) {
            throw IllegalStateException("缺少可用的 credential-secret")
        }
        val decoder = Base64.getUrlDecoder()
        val iv = decoder.decode(payload[0])
        val tag = decoder.decode(payload[1])
        val body = decoder.decode(payload[2])
        if (iv.size != IV_BYTES || tag.size != TAG_BYTES) {
            throw IllegalArgumentException("凭据密文格式无效")
        }
        val key = MessageDigest.getInstance("SHA-256").digest(secret.toByteArray(Charsets.UTF_8))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        return String(cipher.doFinal(body + tag), Charsets.UTF_8)
    }

    /** 官方两种结构：后端 `data.user`（`name`/`email`/`user_id`）与归一化 profile。 */
    fun labelFromUserInfo(json: String): String? {
        val root = JSONObject(json)
        val user = root.optJSONObject("rawProfile") ?: root
        for (field in identityFields) {
            val value = user.optString(field).trim()
            if (value.isNotEmpty()) return value
        }
        return null
    }

    /** 读 `defaultModelSelection`；Provider 为 `account:*` 或 `access.type=zhipu-account` 视为账号生效。 */
    fun providerSelection(configJson: String?): ProviderSelection {
        if (configJson.isNullOrBlank()) return ProviderSelection(null, null, false)
        return runCatching {
            val config = JSONObject(configJson).getJSONObject("config")
            val selection = config.optJSONObject("defaultModelSelection")
            val providerId = selection?.optString("providerId")?.trim()?.takeIf { it.isNotEmpty() }
            val modelId = selection?.optString("modelId")?.trim()?.takeIf { it.isNotEmpty() }
            val rules = config.optJSONObject("providerConfigRules")?.optJSONArray("providerRules")
            var account = providerId?.startsWith("account:") == true
            if (!account && rules != null) {
                account = (0 until rules.length()).any { index ->
                    rules.optJSONObject(index)?.optJSONObject("config")
                        ?.optJSONObject("access")?.optString("type") == "zhipu-account"
                }
            }
            ProviderSelection(providerId, modelId, account)
        }.getOrElse { ProviderSelection(null, null, false) }
    }
}
