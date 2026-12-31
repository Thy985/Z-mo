package com.zcode.mobile

import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AttachmentPolicyTest {
    @Test
    fun `sanitize 去掉路径与控制字符`() {
        assertEquals("b.txt", AttachmentPolicy.sanitizeFileName("../a/b.txt"))
        assertEquals("x_y", AttachmentPolicy.sanitizeFileName("x\u0000y"))
        assertEquals("attachment", AttachmentPolicy.sanitizeFileName("  ..  "))
        assertEquals(180, AttachmentPolicy.sanitizeFileName("a".repeat(300)).length)
    }

    @Test
    fun `20MB 是硬上限且包含边界`() {
        assertTrue(AttachmentPolicy.isAcceptableSize(0))
        assertTrue(AttachmentPolicy.isAcceptableSize(20L * 1024 * 1024))
        assertFalse(AttachmentPolicy.isAcceptableSize(20L * 1024 * 1024 + 1))
    }

    @Test
    fun `只清理未引用且超过保留期的副本`() {
        val eightDays = TimeUnit.DAYS.toMillis(8)
        assertTrue(AttachmentPolicy.shouldPrune(eightDays, referenced = false, maxAgeDays = 7))
        assertFalse(AttachmentPolicy.shouldPrune(eightDays, referenced = true, maxAgeDays = 7))
        assertFalse(
            AttachmentPolicy.shouldPrune(TimeUnit.DAYS.toMillis(2), referenced = false, maxAgeDays = 7),
        )
        assertFalse(AttachmentPolicy.shouldPrune(TimeUnit.DAYS.toMillis(7), referenced = false, maxAgeDays = 7))
    }

    @Test
    fun `保留期与数量上限口径一致`() {
        assertEquals(7, AttachmentPolicy.RETAIN_DAYS)
        assertEquals(9, AttachmentPolicy.MAX_ATTACHMENTS)
        assertEquals(20L * 1024 * 1024, AttachmentPolicy.MAX_BYTES)
    }
}
