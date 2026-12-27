package com.zcode.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 授权 URL 的实体还原与结构指纹（不打参数值）。 */
class AuthorizeUrlTest {
    private val escaped =
        "https://chat.z.ai/api/oauth/authorize?client_id=abc" +
            "&amp;redirect_uri=https%3A%2F%2Fchat.z.ai%2Foauth%2Fdone" +
            "&amp;response_type=code&amp;state=xyz"

    private val normal =
        "https://chat.z.ai/api/oauth/authorize?client_id=abc" +
            "&redirect_uri=https%3A%2F%2Fchat.z.ai%2Foauth%2Fdone" +
            "&response_type=code&state=xyz"

    @Test
    fun `normalize 把实体还原成 & 且不动参数值`() {
        val fixed = AuthorizeUrl.normalize(escaped)
        assertEquals(normal, fixed)
        assertFalse(fixed.contains("&amp;"))
        assertTrue(fixed.contains("response_type=code"))
    }

    @Test
    fun `正常 URL 不受影响`() {
        assertEquals(normal, AuthorizeUrl.normalize(normal))
    }

    @Test
    fun `结构指纹能识别转义并给出规范化后的参数顺序`() {
        val info = AuthorizeUrl.inspect(escaped)
        assertTrue(info.hasAmpEntity)
        assertEquals(3, info.escapedAmpCount)
        // 转义后每个参数名都被 `amp;` 前缀污染，规范化后才是服务端期望的名字。
        assertEquals(
            listOf("client_id", "amp;redirect_uri", "amp;response_type", "amp;state"),
            info.rawParams,
        )
        assertEquals(
            listOf("client_id", "redirect_uri", "response_type", "state"),
            info.normalizedParams,
        )
        assertEquals("http", info.redirectKind)
    }

    @Test
    fun `正常 URL 的指纹不误报`() {
        val info = AuthorizeUrl.inspect(normal)
        assertFalse(info.hasAmpEntity)
        assertEquals(3, info.ampCount)
        assertEquals(
            listOf("client_id", "redirect_uri", "response_type", "state"),
            info.rawParams,
        )
    }

    @Test
    fun `redirect_uri 形态分类：回环 自定义 缺失`() {
        val loopback = AuthorizeUrl.inspect(
            "https://chat.z.ai/oauth/authorize?a=1&redirect_uri=http%3A%2F%2F127.0.0.1%3A53682%2Fcallback",
        )
        assertEquals("loopback", loopback.redirectKind)

        val custom = AuthorizeUrl.inspect(
            "https://chat.z.ai/oauth/authorize?a=1&redirect_uri=zcode%3A%2F%2Foauth%2Fcallback",
        )
        assertEquals("custom", custom.redirectKind)

        assertNull(AuthorizeUrl.inspect("https://chat.z.ai/oauth/authorize?a=1").redirectKind)
    }

    @Test
    fun `pct26 与字面 amp 也能识别`() {
        val pct = AuthorizeUrl.inspect("https://x/oauth?a=1%26b=2")
        assertTrue(pct.hasPct26)

        val literal = AuthorizeUrl.inspect("https://x/oauth?a=1&amp;b=2")
        assertTrue(literal.hasLiteralAmp)
    }
}
