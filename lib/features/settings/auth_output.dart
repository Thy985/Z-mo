/// 登录 stdout 的解析与脱敏（纯函数，便于单测）。
library;

/// 从多行 stdout 里找 OAuth 授权链接。
///
/// CLI 会把 URL 单独打出来，但输出里也可能混有文档链接、进度行；优先取带
/// `authorize` / `oauth` / `code=` 的那一条，否则退回最后一个 http(s) 链接。
String? extractAuthorizeUrl(String text) {
  final RegExp pattern = RegExp(r'''https?://[^\s"'<>）)】\]]+''');
  final List<String> urls = pattern
      .allMatches(text)
      .map((RegExpMatch match) => match.group(0)!)
      .toList(growable: false);
  if (urls.isEmpty) return null;
  for (final String url in urls.reversed) {
    final String lower = url.toLowerCase();
    if (lower.contains('authorize') || lower.contains('oauth') || lower.contains('code=')) {
      return url;
    }
  }
  return urls.last;
}

/// 把可能出现的密钥/授权码打码，确保日志与 UI 不出现 token。
///
/// - JWT（`eyJ...`）
/// - `Bearer xxx`
/// - `access_token=...` / `"refresh_token": "..."` / `code=...`
/// - 连续 32 位以上的 hex（poll token）
String redactSecrets(String line) {
  String result = line;
  result = result.replaceAll(
    RegExp(r'eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{4,}'),
    '<jwt>',
  );
  result = result.replaceAll(
    RegExp(r'(bearer\s+)[A-Za-z0-9._~+/-]{8,}=*', caseSensitive: false),
    r'$1<jwt>',
  );
  result = result.replaceAll(
    RegExp(
      r'''((?:access|refresh)_token["']?\s*[:=]\s*["']?)[^\s"',}]{8,}''',
      caseSensitive: false,
    ),
    r'$1<token>',
  );
  result = result.replaceAll(RegExp(r'(\bcode=)[^&\s"]{6,}', caseSensitive: false), r'$1<code>');
  result = result.replaceAll(RegExp(r'\b[0-9a-fA-F]{32,}\b'), '<token>');
  return result;
}
