/// 回合改动的可读 diff：只存统一 diff 行与文件级统计，不做编辑器。
///
/// 来源是官方 `conversationFileChangesV4`（按 turn header 行 + revision/logEpoch 授权），
/// 每个文件带 `structuredPatch`；存储前统一裁剪，避免会话 JSON 被超大 diff 撑爆。
library;

class ChatDiffFile {
  const ChatDiffFile({
    required this.path,
    required this.additions,
    required this.deletions,
    required this.lines,
  });

  final String path;
  final int additions;
  final int deletions;

  /// 统一 diff 行（`@@`、`+`、`-`、空格上下文），不含 `---/+++` 文件头。
  final List<String> lines;

  Map<String, Object?> toMap() => <String, Object?>{
    'path': path,
    'additions': additions,
    'deletions': deletions,
    'lines': lines,
  };

  static ChatDiffFile? fromMap(Map<Object?, Object?> map) {
    final String path = '${map['path'] ?? ''}'.trim();
    if (path.isEmpty) return null;
    final Object? rawLines = map['lines'];
    final List<String> lines = rawLines is List
        ? rawLines.map((Object? line) => '$line').toList(growable: false)
        : const <String>[];
    final Object? additions = map['additions'];
    final Object? deletions = map['deletions'];
    return ChatDiffFile(
      path: path,
      additions: additions is num ? additions.toInt() : 0,
      deletions: deletions is num ? deletions.toInt() : 0,
      lines: lines,
    );
  }
}

class ChatDiff {
  const ChatDiff({required this.files, required this.truncated});

  final List<ChatDiffFile> files;

  /// 存储时超过行数上限被裁掉（界面显示“仅保留前 N 行”）。
  final bool truncated;

  int get additions => files.fold<int>(0, (int sum, ChatDiffFile file) => sum + file.additions);
  int get deletions => files.fold<int>(0, (int sum, ChatDiffFile file) => sum + file.deletions);
  bool get isEmpty => files.isEmpty;

  Map<String, Object?> toMap() => <String, Object?>{
    'files': files.map((ChatDiffFile file) => file.toMap()).toList(),
    if (truncated) 'truncated': true,
  };

  static ChatDiff? fromMap(Map<Object?, Object?> map) {
    final Object? rawFiles = map['files'];
    if (rawFiles is! List) return null;
    final List<ChatDiffFile> files = <ChatDiffFile>[];
    for (final Object? item in rawFiles) {
      if (item is! Map) continue;
      final ChatDiffFile? file = ChatDiffFile.fromMap(Map<Object?, Object?>.from(item));
      if (file != null) files.add(file);
    }
    if (files.isEmpty) return null;
    return ChatDiff(files: files, truncated: map['truncated'] == true);
  }
}

/// 单回合最多保留 2000 行 diff；超出部分不写盘，界面明确提示已截断。
const int kMaxStoredDiffLines = 2000;

/// 解析 `conversationFileChangesV4` 结果；无改动返回 null（不生成空 diff 卡）。
ChatDiff? parseTurnFileChanges(Map<String, Object?> result, {int maxLines = kMaxStoredDiffLines}) {
  final Object? items = result['items'];
  if (items is! List || items.isEmpty) return null;
  final List<ChatDiffFile> files = <ChatDiffFile>[];
  int remaining = maxLines;
  bool truncated = false;
  for (final Object? item in items) {
    if (item is! Map) continue;
    final Map<String, Object?> file = Map<String, Object?>.from(item);
    final String path = '${file['path'] ?? ''}'.trim();
    if (path.isEmpty) continue;
    final List<String> lines = <String>[];
    final Object? patches = file['patches'];
    if (patches is List) {
      for (final Object? rawPatch in patches) {
        if (rawPatch is! Map) continue;
        final Map<String, Object?> patch = Map<String, Object?>.from(rawPatch);
        if (remaining <= 0) {
          truncated = true;
          break;
        }
        final String header = _hunkHeader(patch);
        if (header.isNotEmpty) {
          lines.add(header);
          remaining -= 1;
        }
        final Object? rawLines = patch['lines'];
        if (rawLines is! List) continue;
        for (final Object? rawLine in rawLines) {
          if (remaining <= 0) {
            truncated = true;
            break;
          }
          lines.add(_normalizeLine('$rawLine'));
          remaining -= 1;
        }
      }
    }
    final Object? additions = file['additions'];
    final Object? deletions = file['deletions'];
    files.add(
      ChatDiffFile(
        path: path,
        additions: additions is num ? additions.toInt() : 0,
        deletions: deletions is num ? deletions.toInt() : 0,
        lines: lines,
      ),
    );
  }
  if (files.isEmpty) return null;
  return ChatDiff(files: files, truncated: truncated);
}

String _hunkHeader(Map<String, Object?> patch) {
  final Object? oldStart = patch['oldStart'];
  final Object? oldLines = patch['oldLines'];
  final Object? newStart = patch['newStart'];
  final Object? newLines = patch['newLines'];
  if (oldStart is! num || newStart is! num) return '';
  return '@@ -${oldStart.toInt()},${oldLines is num ? oldLines.toInt() : 0} '
      '+${newStart.toInt()},${newLines is num ? newLines.toInt() : 0} @@';
}

/// structuredPatch 的行通常自带前缀；缺失时按上下文补齐，保证可读。
String _normalizeLine(String raw) {
  if (raw.isEmpty) return ' ';
  final String first = raw.substring(0, 1);
  if (first == '+' || first == '-' || first == ' ' || first == '\\') return raw;
  return ' $raw';
}
