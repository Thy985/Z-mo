/// 工作区只读浏览的模型：与官方 `IFileService.readdir / readTextFile` 字段一一对应。
library;

class WorkspaceException implements Exception {
  const WorkspaceException(this.message);

  final String message;

  @override
  String toString() => message;
}

class WorkspaceEntry {
  const WorkspaceEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    this.isSymbolicLink = false,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final bool isSymbolicLink;

  static WorkspaceEntry? fromWire(Map<Object?, Object?> map) {
    final String name = '${map['name'] ?? ''}'.trim();
    final String path = '${map['path'] ?? ''}'.trim();
    if (name.isEmpty || path.isEmpty) return null;
    final bool directory = '${map['type'] ?? 'file'}' == 'directory';
    return WorkspaceEntry(
      name: name,
      path: path,
      isDirectory: directory,
      isSymbolicLink: map['isSymbolicLink'] == true,
    );
  }
}

/// 只读预览片段：`readTextFile` 已按二进制识别与 512KB 上限截断。
class WorkspaceFilePreview {
  const WorkspaceFilePreview({
    required this.path,
    required this.content,
    required this.offset,
    required this.bytesRead,
    required this.totalBytes,
    required this.truncated,
    required this.isBinary,
  });

  final String path;
  final String content;
  final int offset;
  final int bytesRead;
  final int totalBytes;
  final bool truncated;
  final bool isBinary;

  /// 下一次“加载更多”的偏移；不可继续时为 null。
  int? get nextOffset => truncated ? offset + bytesRead : null;

  static WorkspaceFilePreview fromWire(Map<Object?, Object?> map) {
    final Object? offset = map['offset'];
    final Object? bytesRead = map['bytesRead'];
    final Object? totalBytes = map['totalBytes'];
    return WorkspaceFilePreview(
      path: '${map['path'] ?? ''}',
      content: '${map['content'] ?? ''}',
      offset: offset is num ? offset.toInt() : 0,
      bytesRead: bytesRead is num ? bytesRead.toInt() : 0,
      totalBytes: totalBytes is num ? totalBytes.toInt() : 0,
      truncated: map['truncated'] == true,
      isBinary: map['isBinary'] == true,
    );
  }
}

/// 工作区浏览接口；测试注入假实现，不触碰真实 WS。
abstract interface class WorkspaceBrowser {
  Future<String> workspacePath();

  Future<List<WorkspaceEntry>> listDirectory(String path);

  Future<WorkspaceFilePreview> readFile(
    String path, {
    int offset = 0,
    int length = defaultReadBytes,
  });

  Future<void> close();
}

/// 单次预览最多读 64KB；累计最多展示 256KB，避免手机侧一次性布局超大文本。
const int defaultReadBytes = 64 * 1024;
const int maxPreviewBytes = 256 * 1024;

/// 目录排序：目录在前，同类按名称自然序（忽略大小写）。
int compareWorkspaceEntries(WorkspaceEntry a, WorkspaceEntry b) {
  if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}
