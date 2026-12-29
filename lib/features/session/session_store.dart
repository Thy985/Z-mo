import 'dart:async';

import 'package:flutter/services.dart';

/// 会话快照存储：整份 JSON 读写，沿用 A 阶段的原生 SharedPreferences 习惯。
///
/// 不引入 path_provider / 数据库等新依赖；写入由 repository 串行化并去抖。
abstract interface class SessionStore {
  Future<String?> read();
  Future<void> write(String json);
}

class ChannelSessionStore implements SessionStore {
  const ChannelSessionStore({MethodChannel? channel}) : _channel = channel ?? _channelName;

  static const MethodChannel _channelName = MethodChannel('zmo/sessions');
  final MethodChannel _channel;

  @override
  Future<String?> read() async {
    try {
      final String? raw = await _channel.invokeMethod<String>('read');
      return raw;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> write(String json) async {
    try {
      await _channel.invokeMethod<void>('write', <String, Object?>{'json': json});
    } on MissingPluginException {
      // 测试/桌面没有原生实现时保持内存态，不阻塞 UI。
    } on PlatformException {
      // 存储失败不应让流式中断；下次保存会重试整份快照。
    }
  }
}

/// 测试用内存存储。
class MemorySessionStore implements SessionStore {
  MemorySessionStore([this.raw]);

  String? raw;
  int writes = 0;

  @override
  Future<String?> read() async => raw;

  @override
  Future<void> write(String json) async {
    raw = json;
    writes += 1;
  }
}
