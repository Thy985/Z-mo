import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/settings/auth_output.dart';

void main() {
  group('authorize_url 解析', () {
    test('单行 URL', () {
      expect(
        extractAuthorizeUrl('Open https://zcode.z.ai/oauth/authorize?flow=abc in your browser\n'),
        'https://zcode.z.ai/oauth/authorize?flow=abc',
      );
    });

    test('多行 stdout 与噪声：优先取授权链接而不是文档链接', () {
      const String output = '''
[info] starting login...
Docs: https://docs.z.ai/guide/login
Visit this URL:
  https://zcode.z.ai/api/v1/oauth/cli/authorize?flow_id=xyz&code=123
waiting for authorization...
''';
      expect(
        extractAuthorizeUrl(output),
        'https://zcode.z.ai/api/v1/oauth/cli/authorize?flow_id=xyz&code=123',
      );
    });

    test('没有授权特征时退回最后一个链接', () {
      const String output = 'see https://a.example/x and https://b.example/y\n';
      expect(extractAuthorizeUrl(output), 'https://b.example/y');
    });

    test('没有链接返回 null', () {
      expect(extractAuthorizeUrl('waiting for authorization...'), isNull);
      expect(extractAuthorizeUrl(''), isNull);
    });
  });

  group('日志脱敏', () {
    test('JWT 与 Bearer 被替换', () {
      final String line = redactSecrets(
        'token=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdef send with Bearer abc.def.ghi',
      );
      expect(line, isNot(contains('eyJhbGci')));
      expect(line, isNot(contains('abc.def.ghi')));
      expect(line, contains('<jwt>'));
    });

    test('access_token / code / 长 hex 被替换', () {
      final String line = redactSecrets(
        'access_token=sk-abcdefgh123 refresh_token:"r-12345678" code=abc123456 '
        'poll_token=0123456789abcdef0123456789abcdef',
      );
      expect(line, isNot(contains('sk-abcdefgh123')));
      expect(line, isNot(contains('r-12345678')));
      expect(line, isNot(contains('abc123456')));
      expect(line, isNot(contains('0123456789abcdef0123456789abcdef')));
    });
  });

  group('授权 URL 与脱敏的顺序', () {
    // 32 位 hex 的 state 正是脱敏会换成 <token> 的片段，真机 422 就栽在这一步。
    const String state = '0123456789abcdef0123456789abcdef';
    // 参数顺序与真机一致：state 在 response_type 之前，截断会把后面的授权参数全丢掉。
    const String rawLine =
        'https://chat.z.ai/api/oauth/authorize?client_id=zcode-cli'
        '&redirect_uri=http%3A%2F%2F127.0.0.1%3A1455%2Fcallback'
        '&state=$state&response_type=code&scope=openid+profile'
        '&code_challenge=abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG'
        '&code_challenge_method=S256';

    test('原文提取：长度与原文一致，参数齐全', () {
      final String url = extractAuthorizeUrl(rawLine)!;
      expect(url.length, rawLine.length);
      expect(url, contains('response_type=code'));
      expect(url, contains('state=$state'));
      expect(url, contains('client_id=zcode-cli'));
      expect(url, contains('redirect_uri=http%3A%2F%2F127.0.0.1%3A1455%2Fcallback'));
      expect(url, endsWith('code_challenge_method=S256'));
    });

    test('反例：先脱敏再提取会被 <token> 截断，不许再用这种顺序', () {
      // 这里断言的是「错误做法的后果」，用于锁定回归：URL 停在 state=，丢 response_type 之后的全部参数。
      final String url = extractAuthorizeUrl(redactSecrets(rawLine))!;
      expect(url, isNot(contains('response_type')));
      expect(url, endsWith('state='));
    });

    test('展示副本保留 URL 骨架，但不含 state 值', () {
      final String display = redactSecrets(rawLine);
      expect(display, startsWith('https://chat.z.ai/api/oauth/authorize?client_id=zcode-cli'));
      expect(display, contains('&state=<token>&response_type=code&scope=openid+profile'));
      expect(display, contains('&code_challenge_method=S256'));
      expect(display, isNot(contains(state)));
      expect(display, contains('state=<token>'));
    });
  });
}
