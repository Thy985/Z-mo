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
}
