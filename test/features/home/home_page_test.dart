import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/app/app.dart';
import 'package:zcode_mobile/core/config/app_config.dart';

void main() {
  testWidgets('占位首页展示应用名、定位与引擎占位状态', (WidgetTester tester) async {
    await tester.pumpWidget(const ZCodeApp());
    await tester.pumpAndSettle();

    expect(find.text(AppConfig.appName), findsWidgets);
    expect(find.text(AppConfig.tagline), findsOneWidget);
    expect(find.text('引擎未接入（占位）'), findsOneWidget);
  });
}
