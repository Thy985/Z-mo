import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'device_check_channel.dart';
import 'device_check_page.dart';
import 'onboarding_page.dart';

/// 首启门禁：未完成引导时先走「引导 → 设备检查」，完成后才构建 [child]。
///
/// 完成标记存在原生 SharedPreferences（`zmo/device` 通道）。没有原生实现（桌面/测试）时
/// 视为已完成，避免测试或其它平台被拦在门外。
class OnboardingGate extends StatefulWidget {
  const OnboardingGate({super.key, required this.child, this.channel});

  final Widget child;

  /// 测试注入点；缺省使用真实通道。
  final DeviceCheckChannel? channel;

  @override
  State<OnboardingGate> createState() => _OnboardingGateState();
}

class _OnboardingGateState extends State<OnboardingGate> {
  late final DeviceCheckChannel _channel = widget.channel ?? DeviceCheckChannel();
  bool _loading = true;
  bool _needed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    bool? done;
    try {
      // 原生没应答（例如通道未注册）时不能把应用卡在启动转圈上：按「已完成」放行。
      done = await _channel.isOnboarded().timeout(
        const Duration(seconds: 2),
        onTimeout: () => null,
      );
    } on Object {
      done = null;
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _needed = done == false;
    });
  }

  void _openCheck() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => DeviceCheckPage(channel: _channel, onPassed: _finish),
      ),
    );
  }

  Future<void> _finish() async {
    await _channel.markOnboarded();
    if (!mounted) return;
    setState(() => _needed = false);
    Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_needed) return OnboardingPage(onContinue: _openCheck);
    return widget.child;
  }
}
