package com.zcode.mobile

/**
 * 登录失败摘要的脱敏与筛选：只保留 CLI 最后一条 `Error: ...` / timeout 关键字，
 * 去掉 URL query、token、授权码、长 hex 等敏感值后再回给 UI。
 */
internal object LoginFailure {
    private val urlQuery = Regex("""(https?://[^\s?#]+)\?[^\s]*""")
    private val bearer = Regex("""(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+""")
    private val jwt = Regex("""\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b""")
    private val secretValue = Regex(
        """(?i)\b(token|access_token|refresh_token|id_token|code|state|secret|api[_-]?key)\s*[=:]\s*[^\s&,;]+""",
    )
    private val longHex = Regex("""\b[0-9a-fA-F]{24,}\b""")
    private const val MAX_LENGTH = 200

    /** CLI 最后一条错误行或超时提示的判定（由调用方只保留最后一条）。 */
    fun isErrorLine(line: String): Boolean {
        val lower = line.lowercase()
        return lower.contains("error:") ||
            lower.contains("timeout") ||
            lower.contains("timed out") ||
            lower.contains("3004") ||
            line.contains("超时") ||
            line.contains("过期")
    }

    fun redact(text: String): String {
        var value = text.trim().replace(Regex("\\s+"), " ")
        value = urlQuery.replace(value, "$1?<redacted>")
        value = bearer.replace(value, "Bearer <token>")
        value = jwt.replace(value, "<token>")
        value = secretValue.replace(value, "$1=<token>")
        value = longHex.replace(value, "<token>")
        return if (value.length > MAX_LENGTH) "${value.take(MAX_LENGTH)}…" else value
    }
}
