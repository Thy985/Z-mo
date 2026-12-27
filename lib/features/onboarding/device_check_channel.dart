import 'package:flutter/services.dart';

import 'device_check.dart';

/// 原生 `zmo/device` 通道：设备事实 + 首启完成标记。
///
/// 与 `zmo/engine`、`zmo/selfcheck` 保持同一种 MethodChannel 风格：
/// 判定在 Dart（可单测），原生只负责读取系统信息与持久化标记。
class DeviceCheckChannel {
  DeviceCheckChannel({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('zmo/device');

  final MethodChannel _channel;

  /// 读取设备事实；无原生实现（测试/桌面）返回 null。
  Future<DeviceFacts?> facts() async {
    try {
      final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>('facts');
      return raw == null ? null : DeviceFacts.fromMap(raw);
    } on MissingPluginException {
      return null;
    }
  }

  /// 首启是否已完成；无原生实现返回 null，调用方按「不拦截」处理。
  Future<bool?> isOnboarded() async {
    try {
      return await _channel.invokeMethod<bool>('isOnboarded');
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> markOnboarded() async {
    try {
      await _channel.invokeMethod<void>('markOnboarded');
    } on MissingPluginException {
      // 桌面/测试环境没有持久化，忽略即可。
    }
  }
}
