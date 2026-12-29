package com.zcode.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** 已落盘凭据与 provider 选择的纯解析单测（不触达 Android API）。 */
class AccountProfileTest {
    private val secret = "0123456789abcdefghijklmnopqrstuvwxyz-credential-secret"

    private fun encrypt(value: String, secretText: String): String {
        val key = MessageDigest.getInstance("SHA-256").digest(secretText.toByteArray(Charsets.UTF_8))
        val iv = ByteArray(12) { (it + 1).toByte() }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        val sealed = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val tag = sealed.copyOfRange(sealed.size - 16, sealed.size)
        val body = sealed.copyOfRange(0, sealed.size - 16)
        val encoder = Base64.getUrlEncoder().withoutPadding()
        val fingerprint =
            MessageDigest.getInstance("SHA-256").digest(key).joinToString("") { "%02x".format(it) }.take(24)
        return "enc:v2:env:$fingerprint:${encoder.encodeToString(iv)}." +
            "${encoder.encodeToString(tag)}.${encoder.encodeToString(body)}"
    }

    private fun credentials(userInfo: String?): String {
        val record = org.json.JSONObject()
        if (userInfo != null) record.put("oauth:zai:user_info", userInfo)
        record.put("oauth:zai:access_token", "enc:v2:env:abc:xx.yy.zz")
        return record.toString()
    }

    @Test
    fun `凭据存在：解密 user_info 并取名称`() {
        val raw = """{"user_id":"u-1","name":"星辰远征客","email":"dev@example.com"}"""
        val result = AccountProfile.identity(credentials(encrypt(raw, secret)), secret)

        assertEquals("星辰远征客", result.label)
        assertTrue(result.signedIn)
        assertEquals("", result.error)
    }

    @Test
    fun `凭据缺失：未登录且没有读取错误`() {
        val result = AccountProfile.identity("{}", null)

        assertFalse(result.signedIn)
        assertNull(result.label)
        assertEquals("", result.error)
    }

    @Test
    fun `凭据损坏：已登录但明确回传解析失败`() {
        val broken = AccountProfile.identity("{not-json", null)

        assertFalse(broken.signedIn)
        assertTrue(broken.error.contains("不是合法 JSON"))
    }

    @Test
    fun `user_info 解不开：仍是已登录，不能误判为未登录`() {
        val raw = """{"user_id":"u-1","name":"星辰远征客"}"""
        val result = AccountProfile.identity(credentials(encrypt(raw, secret)), "wrong-secret-wrong-secret-wrong-secret")

        assertTrue(result.signedIn)
        assertNull(result.label)
        assertTrue(result.error.contains("凭据解析失败"))
    }

    @Test
    fun `兼容归一化 profile 与明文 user_info`() {
        val raw = """{"id":"u-2","username":"dev","displayName":"开发者甲"}"""

        val result = AccountProfile.identity(credentials(raw), null)

        assertEquals("开发者甲", result.label)
        assertTrue(result.signedIn)
        assertEquals("", result.error)
    }

    @Test
    fun `provider_config：account provider 视为账号生效`() {
        val config = """
            {"schemaVersion":1,"config":{
              "defaultModelSelection":{"providerId":"account:zai-start-plan","modelId":"GLM-5.4"},
              "providerConfigRules":{"providerRules":[{"providerId":"byok-x","config":{
                "access":{"type":"api-key"}}}]}
            }}
        """.trimIndent()

        val selection = AccountProfile.providerSelection(config)

        assertEquals("account:zai-start-plan", selection.providerId)
        assertEquals("GLM-5.4", selection.defaultModelId)
        assertTrue(selection.accountActive)
    }

    @Test
    fun `provider_config：BYOK provider 不算账号生效`() {
        val config = """
            {"config":{
              "defaultModelSelection":{"providerId":"byok-developer","modelId":"Hy4.1-flash"},
              "providerConfigRules":{"providerRules":[{"providerId":"byok-developer","config":{
                "access":{"type":"api-key"}}}]}
            }}
        """.trimIndent()

        val selection = AccountProfile.providerSelection(config)

        assertFalse(selection.accountActive)
        assertEquals("Hy4.1-flash", selection.defaultModelId)
    }

    @Test
    fun `provider_config：zhipu-account access 也算账号生效`() {
        val config = """
            {"config":{
              "defaultModelSelection":{"providerId":"account:zai-start-plan","modelId":"GLM-5.4"},
              "providerConfigRules":{"providerRules":[{"providerId":"account:zai-start-plan","config":{
                "access":{"type":"zhipu-account"}}}]}
            }}
        """.trimIndent()

        assertTrue(AccountProfile.providerSelection(config).accountActive)
    }

    @Test
    fun `provider_config 缺失或损坏时按未生效处理`() {
        assertFalse(AccountProfile.providerSelection(null).accountActive)
        assertFalse(AccountProfile.providerSelection("{broken").accountActive)
    }

    @Test
    fun `accessToken：按 active provider 读取业务 token`() {
        val raw = """
            {"oauth:active_provider":"zai","oauth:zai:access_token":"zai-business-token"}
        """.trimIndent()

        val result = AccountProfile.accessToken(raw, null)

        assertEquals("", result.error)
        assertEquals("zai", result.token?.family)
        assertEquals("zai-business-token", result.token?.value())
    }

    @Test
    fun `accessToken：加密 token 按 credential-secret 解密`() {
        val token = "zai-business-token-encrypted"
        val raw = org.json.JSONObject()
            .put("oauth:active_provider", "zai")
            .put("oauth:zai:access_token", encrypt(token, secret))
            .toString()

        val result = AccountProfile.accessToken(raw, secret)

        assertEquals("", result.error)
        assertEquals(token, result.token?.value())
    }

    @Test
    fun `accessToken：zai_cn 没有已核实端点，不返回 token`() {
        val raw = """
            {"oauth:active_provider":"zai_cn","oauth:zai_cn:access_token":"cn-token"}
        """.trimIndent()

        val result = AccountProfile.accessToken(raw, null)

        assertNull(result.token)
        assertEquals("", result.error)
    }

    @Test
    fun `accessToken：active provider 缺失且两家 token 都在时不猜渠道`() {
        val raw = """
            {"oauth:zai:access_token":"zai-token","oauth:bigmodel:access_token":"bm-token"}
        """.trimIndent()

        val result = AccountProfile.accessToken(raw, null)

        assertNull(result.token)
        assertTrue(result.error.contains("无法确定"))
    }

    @Test
    fun `accessToken：解密失败只回错误，不回显 token`() {
        val raw = org.json.JSONObject()
            .put("oauth:active_provider", "zai")
            .put("oauth:zai:access_token", encrypt("secret-token", secret))
            .toString()

        val result = AccountProfile.accessToken(raw, "wrong-secret-wrong-secret-wrong-secret")

        assertNull(result.token)
        assertTrue(result.error.contains("凭据解析失败"))
        assertFalse(result.error.contains("secret-token"))
    }
}
