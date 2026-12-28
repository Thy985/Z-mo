import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/app/app.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/onboarding/device_check.dart';
import 'package:zcode_mobile/features/onboarding/device_check_channel.dart';

class _FakeEngineBridge implements EngineBridge {
  final StreamController<EngineStatus> _controller = StreamController<EngineStatus>.broadcast();

  @override
  EngineStatus get status => EngineStatus.initial;

  @override
  Stream<EngineStatus> get statusStream => _controller.stream;

  @override
  Future<EngineStatus> refresh() async => EngineStatus.initial;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}
}

/// 不触达平台通道的替身：用来验证首启门禁与设备检查页的跳转。
class _FakeDeviceChannel extends DeviceCheckChannel {
  _FakeDeviceChannel({required this.onboarded, required this.factsValue});

  bool onboarded;
  final DeviceFacts? factsValue;
  int marked = 0;

  @override
  Future<bool?> isOnboarded() async => onboarded;

  @override
  Future<DeviceFacts?> facts() async => factsValue;

  @override
  Future<void> markOnboarded() async {
    marked++;
    onboarded = true;
  }
}

DeviceFacts _facts({int sdkInt = 34, int availableBytes = 1024 * 1024 * 1024}) => DeviceFacts(
  sdkInt: sdkInt,
  abis: const <String>['arm64-v8a'],
  availableBytes: availableBytes,
  totalMemBytes: 8 * 1024 * 1024 * 1024,
);

void main() {
  testWidgets('已完成引导时直接进首页', (WidgetTester tester) async {
    final _FakeDeviceChannel channel = _FakeDeviceChannel(onboarded: true, factsValue: _facts());
    await tester.pumpWidget(
      ZCodeApp(engineBridge: _FakeEngineBridge(), deviceCheckChannel: channel),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('home-hero')), findsOneWidget);
    expect(find.text('侧载安装'), findsNothing);
  });

  testWidgets('首启未完成时先显示引导，再进入设备检查', (WidgetTester tester) async {
    final _FakeDeviceChannel channel = _FakeDeviceChannel(onboarded: false, factsValue: _facts());
    await tester.pumpWidget(
      ZCodeApp(engineBridge: _FakeEngineBridge(), deviceCheckChannel: channel),
    );
    await tester.pumpAndSettle();

    expect(find.text('侧载安装'), findsOneWidget);
    expect(find.text('卸载会删除本机数据'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '继续'));
    await tester.pumpAndSettle();

    expect(find.text('重新检查'), findsOneWidget);
    expect(find.textContaining('建议 ≥ 500 MB'), findsOneWidget);
  });

  testWidgets('硬性项失败时不能继续，重新检查后通过可进入首页', (WidgetTester tester) async {
    final _FakeDeviceChannel channel = _FakeDeviceChannel(
      onboarded: false,
      factsValue: _facts(sdkInt: 28),
    );
    await tester.pumpWidget(
      ZCodeApp(engineBridge: _FakeEngineBridge(), deviceCheckChannel: channel),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '继续'));
    await tester.pumpAndSettle();

    FilledButton continueButton = tester
        .widgetList<FilledButton>(find.widgetWithText(FilledButton, '继续'))
        .last;
    expect(continueButton.onPressed, isNull);
    expect(find.textContaining('Android 10'), findsWidgets);

    // 换成满足条件的设备后「重新检查」，按钮恢复可用并写入完成标记。
    final _FakeDeviceChannel passing = _FakeDeviceChannel(onboarded: false, factsValue: _facts());
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      ZCodeApp(engineBridge: _FakeEngineBridge(), deviceCheckChannel: passing),
    );
    await tester.pumpAndSettle();
    expect(find.text('侧载安装'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '继续'));
    await tester.pumpAndSettle();
    continueButton = tester.widgetList<FilledButton>(find.widgetWithText(FilledButton, '继续')).last;
    expect(continueButton.onPressed, isNotNull);

    await tester.tap(find.widgetWithText(FilledButton, '继续').last);
    await tester.pumpAndSettle();

    expect(passing.marked, 1);
    expect(find.byKey(const Key('home-hero')), findsOneWidget);
  });

  testWidgets('回看入口以只读方式展示检查结果', (WidgetTester tester) async {
    final _FakeDeviceChannel channel = _FakeDeviceChannel(onboarded: true, factsValue: _facts());
    await tester.pumpWidget(
      ZCodeApp(engineBridge: _FakeEngineBridge(), deviceCheckChannel: channel),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('topbar-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设备检查'));
    await tester.pumpAndSettle();

    expect(find.text('重新检查'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '继续'), findsNothing);
    expect(find.text('CPU 架构'), findsOneWidget);
  });
}
