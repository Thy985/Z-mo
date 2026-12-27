package com.zcode.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 登录失败摘要的筛选与脱敏单测。 */
class LoginFailureTest {
    @Test
    fun `识别 CLI 错误行与 timeout 关键字`() {
        assertTrue(LoginFailure.isErrorLine("Error: authorization failed"))
        assertTrue(LoginFailure.isErrorLine("request timeout while polling"))
        assertTrue(LoginFailure.isErrorLine("Error code: 3004"))
        assertTrue(LoginFailure.isErrorLine("授权码已过期"))
        assertFalse(LoginFailure.isErrorLine("Login successful as 星辰远征客."))
    }

    @Test
    fun `脱敏 URL query、token 与长 hex`() {
        val raw = "Error: get https://chat.z.ai/callback?code=abcd&state=0123456789abcdef0123456789abcdef failed"

        val redacted = LoginFailure.redact(raw)

        assertFalse(redacted.contains("abcd"))
        assertFalse(redacted.contains("0123456789abcdef0123456789abcdef"))
        assertTrue(redacted.contains("https://chat.z.ai/callback?<redacted>"))
        assertTrue(redacted.startsWith("Error:"))
    }

    @Test
    fun `脱敏 key=value 形式的凭据`() {
        val redacted = LoginFailure.redact("Error: token=secret-value access_token=abc123 Bearer xyz.abc")

        assertFalse(redacted.contains("secret-value"))
        assertFalse(redacted.contains("abc123"))
        assertFalse(redacted.contains("xyz.abc"))
        assertTrue(redacted.contains("token=<token>"))
        assertTrue(redacted.contains("Bearer <token>"))
    }

    @Test
    fun `保留 3004 与 timeout 关键字并截断过长文本`() {
        val redacted = LoginFailure.redact("Error: 3004 timeout " + "x".repeat(400))

        assertTrue(redacted.contains("3004"))
        assertTrue(redacted.contains("timeout"))
        assertEquals(201, redacted.length)
        assertTrue(redacted.endsWith("…"))
    }
}
