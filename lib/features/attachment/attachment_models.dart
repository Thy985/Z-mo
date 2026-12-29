/// 附件只持久化元数据与本机副本路径；文件内容永远不进会话 JSON。
///
/// 副本位于应用私有目录（Android `filesDir/attachments/<id>/<name>`），
/// 发送成功后引擎返回 `ref`，重开会话仍可用 `localPath` 预览、用 `ref` 重发。
enum ChatAttachmentStatus { ready, uploading, failed, sent }

class ChatAttachment {
  const ChatAttachment({
    required this.id,
    required this.name,
    required this.mime,
    required this.sizeBytes,
    required this.localPath,
    this.remoteRef,
    this.status = ChatAttachmentStatus.ready,
    this.error,
  });

  final String id;
  final String name;
  final String mime;
  final int sizeBytes;
  final String localPath;

  /// 引擎 `attachmentCommitV4` 返回的引用；未上传成功时为空。
  final String? remoteRef;
  final ChatAttachmentStatus status;
  final String? error;

  bool get uploaded => (remoteRef ?? '').trim().isNotEmpty;
  bool get isImage => mime.startsWith('image/');
  bool get isText => mime.startsWith('text/') || _textExtensions.contains(_extension);

  String get _extension {
    final int dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  ChatAttachment copyWith({
    String? remoteRef,
    ChatAttachmentStatus? status,
    String? error,
    bool clearError = false,
  }) => ChatAttachment(
    id: id,
    name: name,
    mime: mime,
    sizeBytes: sizeBytes,
    localPath: localPath,
    remoteRef: remoteRef ?? this.remoteRef,
    status: status ?? this.status,
    error: clearError ? null : (error ?? this.error),
  );

  /// 只写元数据：不含 `data`/`bytes`，避免把文件内容写进会话快照。
  Map<String, Object?> toMap() => <String, Object?>{
    'id': id,
    'name': name,
    'mime': mime,
    'sizeBytes': sizeBytes,
    'localPath': localPath,
    if (uploaded) 'remoteRef': remoteRef,
  };

  static ChatAttachment? fromMap(Map<Object?, Object?> map) {
    final String id = '${map['id'] ?? ''}'.trim();
    final String localPath = '${map['localPath'] ?? ''}'.trim();
    if (id.isEmpty || localPath.isEmpty) return null;
    final String? remote = '${map['remoteRef'] ?? ''}'.trim().isEmpty
        ? null
        : '${map['remoteRef']}'.trim();
    final Object? rawSize = map['sizeBytes'];
    return ChatAttachment(
      id: id,
      name: '${map['name'] ?? '附件'}',
      mime: '${map['mime'] ?? 'application/octet-stream'}',
      sizeBytes: rawSize is num ? rawSize.toInt() : 0,
      localPath: localPath,
      remoteRef: remote,
      // 冷启动时未完成的“上传中”不再成立；已带 ref 的按已发送展示。
      status: remote != null ? ChatAttachmentStatus.sent : ChatAttachmentStatus.ready,
    );
  }

  static const Set<String> _textExtensions = <String>{
    'md',
    'markdown',
    'txt',
    'json',
    'yaml',
    'yml',
    'toml',
    'xml',
    'html',
    'css',
    'js',
    'ts',
    'tsx',
    'jsx',
    'dart',
    'kt',
    'java',
    'py',
    'go',
    'rs',
    'sh',
    'sql',
    'csv',
    'log',
  };
}

/// 界面统一口径：B / KB / MB，保留一位小数，字节数用等宽数字显示。
/// 附件上限与设计基线一致：最多 9 个、单文件 20MB；任一失败整条不发送。
const int kMaxAttachments = 9;
const int kMaxAttachmentBytes = 20 * 1024 * 1024;
