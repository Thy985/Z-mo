import 'package:flutter/services.dart';

/// 外观偏好的存储边界。
///
/// 沿用现有 `zmo/device`、`zmo/byok` 的做法：Dart 只表达语义，原生用
/// SharedPreferences 落盘；无原生实现（桌面/单测）时读回 null、写入静默忽略。
abstract interface class AppearanceStore {
  Future<Map<Object?, Object?>?> read();

  Future<void> write(Map<String, Object?> values);
}

/// 原生 `zmo/appearance` 通道。
class ChannelAppearanceStore implements AppearanceStore {
  const ChannelAppearanceStore({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('zmo/appearance');

  final MethodChannel _channel;

  @override
  Future<Map<Object?, Object?>?> read() async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>('read');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> write(Map<String, Object?> values) async {
    try {
      await _channel.invokeMethod<void>('write', values).timeout(const Duration(seconds: 2));
    } on MissingPluginException {
      // 没有原生持久化（桌面/测试）时不影响本次运行。
    } on PlatformException {
      // 写失败只影响下次启动的偏好恢复，不阻断当前交互。
    }
  }
}
