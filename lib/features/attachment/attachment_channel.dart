import 'package:flutter/services.dart';

import 'attachment_models.dart';

/// 附件选择与私有副本管理；UI 只依赖这个接口，测试注入假实现。
abstract interface class AttachmentPicker {
  /// 打开系统文件选择器；用户取消返回空列表。
  Future<List<ChatAttachment>> pick();

  /// 删除本机副本（未发送的 chip 被移除时调用）。
  Future<void> delete(ChatAttachment attachment);

  /// 冷启动清理：删除未被任何会话引用、且超过保留期的副本。
  Future<void> prune(Set<String> referencedIds);
}

class AttachmentPickException implements Exception {
  const AttachmentPickException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Android 实现：系统 `ACTION_OPEN_DOCUMENT` 选择后立即复制到
/// `filesDir/attachments/<id>/<name>`，返回元数据与私有路径。
class PlatformAttachmentPicker implements AttachmentPicker {
  const PlatformAttachmentPicker({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('zmo/attachment');

  final MethodChannel _channel;

  @override
  Future<List<ChatAttachment>> pick() async {
    try {
      final Map<Object?, Object?>? raw = await _channel.invokeMapMethod<Object?, Object?>('pick');
      final Object? items = raw?['items'];
      if (items is! List) return const <ChatAttachment>[];
      final List<ChatAttachment> result = <ChatAttachment>[];
      for (final Object? item in items) {
        if (item is! Map) continue;
        final ChatAttachment? attachment = _fromMap(Map<Object?, Object?>.from(item));
        if (attachment != null) result.add(attachment);
      }
      return result;
    } on MissingPluginException {
      throw const AttachmentPickException('当前平台不支持选择文件');
    } on PlatformException catch (error) {
      throw AttachmentPickException(error.message ?? '选择文件失败');
    }
  }

  @override
  Future<void> delete(ChatAttachment attachment) async {
    try {
      await _channel.invokeMethod<void>('delete', <String, Object?>{'id': attachment.id});
    } on MissingPluginException {
      // 平台没有实现时保留副本；不影响会话展示。
    } on PlatformException {
      // 删除失败不阻塞 UI：下次冷启动清理会按引用关系再处理。
    }
  }

  @override
  Future<void> prune(Set<String> referencedIds) async {
    try {
      await _channel.invokeMethod<void>('prune', <String, Object?>{
        'referencedIds': referencedIds.toList(growable: false),
        'maxAgeDays': 7,
      });
    } on MissingPluginException {
      // 无实现时跳过。
    } on PlatformException {
      // 清理失败不阻塞启动。
    }
  }

  static ChatAttachment? _fromMap(Map<Object?, Object?> map) {
    final String id = '${map['id'] ?? ''}'.trim();
    final String path = '${map['path'] ?? ''}'.trim();
    if (id.isEmpty || path.isEmpty) return null;
    final Object? size = map['size'];
    return ChatAttachment(
      id: id,
      name: '${map['name'] ?? '附件'}',
      mime: '${map['mime'] ?? 'application/octet-stream'}',
      sizeBytes: size is num ? size.toInt() : 0,
      localPath: path,
    );
  }
}
