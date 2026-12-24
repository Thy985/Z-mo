import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/core/config/app_config.dart';

void main() {
  group('AppConfig', () {
    test('应用名与定位文案非空', () {
      expect(AppConfig.appName, isNotEmpty);
      expect(AppConfig.tagline, isNotEmpty);
    });

    test('包名符合 Android applicationId 规则', () {
      expect(AppConfig.applicationId, matches(RegExp(r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$')));
    });
  });
}
