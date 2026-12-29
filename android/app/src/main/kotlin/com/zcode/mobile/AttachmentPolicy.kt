package com.zcode.mobile

import java.util.concurrent.TimeUnit

/**
 * 附件策略：只保留纯函数，JVM 单测可直接覆盖命名、上限与清理判定。
 *
 * 文件内容只落在应用私有目录，不进入会话 JSON；未发送副本由用户移除时立即删除，
 * 其余冷启动按“未被引用且超过 7 天”清理。
 */
object AttachmentPolicy {
    const val MAX_ATTACHMENTS = 9
    const val MAX_BYTES = 20L * 1024 * 1024
    const val RETAIN_DAYS = 7

    /** 去掉路径分隔符与控制字符，空名回落到 attachment，最长 180 字符。 */
    fun sanitizeFileName(raw: String?): String {
        val base = (raw ?: "").substringAfterLast('/').substringAfterLast('\\').trim()
        val builder = StringBuilder(base.length)
        for (ch in base) {
            when {
                ch.code < 0x20 || ch in "\\/:*?\"<>|" -> builder.append('_')
                else -> builder.append(ch)
            }
        }
        val cleaned = builder.toString().trim('.', ' ')
        return if (cleaned.isEmpty()) "attachment" else cleaned.take(180)
    }

    fun isAcceptableSize(bytes: Long): Boolean = bytes in 0..MAX_BYTES

    fun shouldPrune(ageMillis: Long, referenced: Boolean, maxAgeDays: Int): Boolean {
        if (referenced) return false
        val retain = TimeUnit.DAYS.toMillis(maxAgeDays.coerceAtLeast(0).toLong())
        return ageMillis > retain
    }
}
