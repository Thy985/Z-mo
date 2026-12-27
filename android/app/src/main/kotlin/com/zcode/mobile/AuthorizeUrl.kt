package com.zcode.mobile

/**
 * 授权 URL 的脱敏诊断与规范化。
 *
 * 上次真机现象：浏览器拿到 chat.z.ai 授权页后服务端 422 `missing query.response_type`，
 * 而 CLI 直接 `target.write(url)`（`login-command.ts`）不做 HTML 转义，所以 `&amp;`
 * 只能来自服务端返回的 authorize_url。打开浏览器前先把实体还原成 `&`，参数值不变。
 *
 * [inspect] 只输出结构（参数名、分隔符计数、是否含实体），不含任何参数值，便于日志脱敏。
 */
internal object AuthorizeUrl {
    data class Inspection(
        val rawParams: List<String>,
        val normalizedParams: List<String>,
        val length: Int,
        val ampCount: Int,
        val escapedAmpCount: Int,
        val hasAmpEntity: Boolean,
        val hasPct26: Boolean,
        val hasLiteralAmp: Boolean,
        val redirectKind: String?,
    ) {
        fun summary(): String =
            "params=$rawParams normalized=$normalizedParams len=$length amp=$ampCount " +
                "ampEntity=$escapedAmpCount pct26=$hasPct26 literalAmp=$hasLiteralAmp " +
                "redirect=${redirectKind ?: "none"}"
    }

    /** 把服务端可能带上的 HTML 实体还原；其它内容原样保留。 */
    fun normalize(raw: String): String = raw
        .replace("&amp;", "&")
        .replace("&#38;", "&")
        .replace("&#x26;", "&", ignoreCase = true)

    fun inspect(raw: String): Inspection {
        val rawQuery = queryOf(raw)
        val normalized = normalize(raw)
        val normalizedQuery = queryOf(normalized)
        val hasEntity = raw.contains("&amp;") || raw.contains("&#38;") ||
            raw.contains("&#x26;", ignoreCase = true)
        return Inspection(
            rawParams = paramNames(rawQuery),
            normalizedParams = paramNames(normalizedQuery),
            length = raw.length,
            ampCount = raw.count { it == '&' },
            escapedAmpCount = Regex("&amp;|&#38;|&#x26;", RegexOption.IGNORE_CASE)
                .findAll(raw).count(),
            hasAmpEntity = hasEntity,
            hasPct26 = raw.contains("%26", ignoreCase = true),
            hasLiteralAmp = rawQuery.contains("amp;"),
            redirectKind = redirectKindOf(normalizedQuery),
        )
    }

    private fun queryOf(url: String): String {
        val start = url.indexOf('?')
        if (start < 0 || start == url.length - 1) return ""
        val rest = url.substring(start + 1)
        val hash = rest.indexOf('#')
        return if (hash >= 0) rest.substring(0, hash) else rest
    }

    private fun paramNames(query: String): List<String> =
        query.split('&').filter { it.isNotEmpty() }.map { it.substringBefore('=') }

    /** 只判断 redirect_uri 的形态，不记录值（先做一次百分号解码再分类）。 */
    private fun redirectKindOf(query: String): String? {
        val value = query.split('&')
            .map { it.split('=', limit = 2) }
            .firstOrNull { it.size == 2 && it[0] == "redirect_uri" }
            ?.get(1)
            ?: return null
        val lower = decodePercent(value).lowercase()
        return when {
            lower.startsWith("http://127.0.0.1") ||
                lower.startsWith("http://localhost") ||
                lower.startsWith("http://[::1]") -> "loopback"
            lower.startsWith("http://") || lower.startsWith("https://") -> "http"
            Regex("^[a-z][a-z0-9+.-]*://").containsMatchIn(lower) -> "custom"
            lower.startsWith("/") -> "path"
            else -> "other"
        }
    }

    private fun decodePercent(value: String): String =
        Regex("%([0-9a-fA-F]{2})").replace(value) { match ->
            match.groupValues[1].toInt(16).toChar().toString()
        }
}
