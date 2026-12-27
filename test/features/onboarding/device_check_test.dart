import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/onboarding/device_check.dart';

DeviceFacts _facts({
  int sdkInt = 34,
  List<String> abis = const <String>['arm64-v8a', 'armeabi-v7a'],
  int availableBytes = 2 * 1024 * 1024 * 1024,
  int totalMemBytes = 8 * 1024 * 1024 * 1024,
}) => DeviceFacts(
  sdkInt: sdkInt,
  abis: abis,
  availableBytes: availableBytes,
  totalMemBytes: totalMemBytes,
);

CheckItem _item(DeviceCheckReport report, CheckId id) =>
    report.items.firstWhere((CheckItem item) => item.id == id);

void main() {
  group('Android 版本', () {
    test('API 29 及以上通过', () {
      expect(
        _item(DeviceCheckReport.evaluate(_facts(sdkInt: 29)), CheckId.apiLevel).state,
        CheckState.pass,
      );
      expect(
        _item(DeviceCheckReport.evaluate(_facts(sdkInt: 36)), CheckId.apiLevel).state,
        CheckState.pass,
      );
    });

    test('API 28 及以下失败并给原因', () {
      final CheckItem item = _item(
        DeviceCheckReport.evaluate(_facts(sdkInt: 28)),
        CheckId.apiLevel,
      );
      expect(item.state, CheckState.fail);
      expect(item.hint, contains('Android 10'));
      expect(DeviceCheckReport.evaluate(_facts(sdkInt: 28)).canContinue, isFalse);
    });
  });

  group('CPU 架构', () {
    test('包含 arm64-v8a 通过', () {
      final CheckItem item = _item(
        DeviceCheckReport.evaluate(_facts(abis: const <String>['arm64-v8a'])),
        CheckId.abi,
      );
      expect(item.state, CheckState.pass);
      expect(item.detail, 'arm64-v8a');
    });

    test('缺少 arm64-v8a 失败', () {
      final CheckItem item = _item(
        DeviceCheckReport.evaluate(_facts(abis: const <String>['x86_64'])),
        CheckId.abi,
      );
      expect(item.state, CheckState.fail);
      expect(
        DeviceCheckReport.evaluate(_facts(abis: const <String>['x86_64'])).canContinue,
        isFalse,
      );
    });
  });

  group('可用存储', () {
    test('达到建议阈值 500MB 通过', () {
      expect(
        _item(
          DeviceCheckReport.evaluate(_facts(availableBytes: 500 * 1024 * 1024)),
          CheckId.storage,
        ).state,
        CheckState.pass,
      );
    });

    test('低于 500MB 但够 350MB 只警告，不阻断', () {
      final CheckItem item = _item(
        DeviceCheckReport.evaluate(_facts(availableBytes: 400 * 1024 * 1024)),
        CheckId.storage,
      );
      expect(item.state, CheckState.warn);
      expect(item.hint, contains('清理'));
      expect(
        DeviceCheckReport.evaluate(_facts(availableBytes: 400 * 1024 * 1024)).canContinue,
        isTrue,
      );
    });

    test('低于 350MB 失败并提示清理', () {
      final CheckItem item = _item(
        DeviceCheckReport.evaluate(_facts(availableBytes: 300 * 1024 * 1024)),
        CheckId.storage,
      );
      expect(item.state, CheckState.fail);
      expect(item.hint, contains('清理存储'));
      expect(
        DeviceCheckReport.evaluate(_facts(availableBytes: 300 * 1024 * 1024)).canContinue,
        isFalse,
      );
    });
  });

  group('内存', () {
    test('低于 2GB 只警告，不阻断', () {
      final CheckItem item = _item(
        DeviceCheckReport.evaluate(_facts(totalMemBytes: 1024 * 1024 * 1024)),
        CheckId.memory,
      );
      expect(item.state, CheckState.warn);
      expect(item.hint, contains('不影响继续'));
      expect(
        DeviceCheckReport.evaluate(_facts(totalMemBytes: 1024 * 1024 * 1024)).canContinue,
        isTrue,
      );
    });

    test('2GB 及以上通过', () {
      expect(
        _item(
          DeviceCheckReport.evaluate(_facts(totalMemBytes: 2 * 1024 * 1024 * 1024)),
          CheckId.memory,
        ).state,
        CheckState.pass,
      );
    });
  });

  test('四项齐全且展示事实', () {
    final DeviceCheckReport report = DeviceCheckReport.evaluate(_facts());
    expect(report.items.map((CheckItem item) => item.id).toList(), CheckId.values);
    expect(report.canContinue, isTrue);
    expect(report.items.every((CheckItem item) => item.detail.isNotEmpty), isTrue);
  });

  test('全部失败时不可继续，任一硬性项失败即阻断', () {
    final DeviceCheckReport report = DeviceCheckReport.evaluate(
      _facts(sdkInt: 28, abis: const <String>['x86'], availableBytes: 10, totalMemBytes: 10),
    );
    expect(report.canContinue, isFalse);
  });

  test('formatBytes 按 GB/MB 展示', () {
    expect(formatBytes(500 * 1024 * 1024), '500 MB');
    expect(formatBytes(2 * 1024 * 1024 * 1024), '2.0 GB');
  });
}
