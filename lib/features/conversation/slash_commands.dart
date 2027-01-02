/// `/` 命令纯函数表与解析（C1a：help / new / mode / model / compact）。
///
/// 规则（对齐任务卡 §2.1 与 UI 规格 §2）：
/// - `trim()` 后首 token 为已知命令且非多行 → 命令模式；已知命令不产生用户气泡、不发普通消息。
/// - 未知 `/xxx`（非文件路径、非多行）→ 普通文本 + 轻提示。
/// - 文件路径（`/data/...`、`/sdcard/...` 等绝对路径）→ 普通文本，不误判、不提示。
/// - 多行文本 / `/` 出现在行中间 → 普通文本。
/// - 带附件时命令禁用（面板不触发、按普通文本发并轻提示）。
class SlashCommandSpec {
  const SlashCommandSpec({
    required this.name,
    required this.description,
    required this.action,
    this.argsHint,
  });

  final String name;
  final String description;
  final String? argsHint;
  final SlashCommandAction action;
}

enum SlashCommandAction { help, newSession, mode, model, compact }

const List<SlashCommandSpec> kSlashCommands = <SlashCommandSpec>[
  SlashCommandSpec(name: 'help', description: '查看可用命令', action: SlashCommandAction.help),
  SlashCommandSpec(name: 'new', description: '新建会话', action: SlashCommandAction.newSession),
  SlashCommandSpec(
    name: 'mode',
    description: '切换权限模式',
    argsHint: 'guarded|build|plan|yolo',
    action: SlashCommandAction.mode,
  ),
  SlashCommandSpec(name: 'model', description: '选择模型', action: SlashCommandAction.model),
  SlashCommandSpec(name: 'compact', description: '压缩上下文', action: SlashCommandAction.compact),
];

/// zcode-cli 其余命令：/help 面板中灰显「未实现」，不可点（C1b/C2/C3 分批）。
const List<String> kSlashUnimplemented = <String>[
  'login',
  'logout',
  'init',
  'expert',
  'effort',
  'dwf',
  'fork',
  'locale',
  'mcp',
  'plugins',
  'resume',
  'rewind',
  'skill',
  'goal',
  'workflow',
  'memory',
];

/// 绝对路径首段：命中这些前缀的 `/xxx` 按普通文本，不误判为未知命令。
const List<String> kSlashPathRoots = <String>[
  'data',
  'sdcard',
  'storage',
  'system',
  'proc',
  'tmp',
  'etc',
  'usr',
  'home',
  'var',
  'dev',
  'mnt',
  'opt',
  'root',
  'apex',
  'vendor',
  'bin',
  'lib',
  'run',
  'sbin',
];

const List<String> kPermissionModeCodes = <String>['guarded', 'build', 'plan', 'yolo'];

class SlashParseResult {
  const SlashParseResult({
    required this.raw,
    required this.trimmed,
    required this.command,
    required this.args,
    required this.unknownCommand,
    required this.isPath,
    required this.multiline,
    required this.hasAttachments,
    required this.suggestions,
  });

  final String raw;
  final String trimmed;
  final SlashCommandSpec? command;
  final String args;

  /// 未知 `/xxx`（非路径、非多行、非空 `/`）。
  final bool unknownCommand;

  /// 首 token 是绝对路径（`/data/...` 等）。
  final bool isPath;
  final bool multiline;
  final bool hasAttachments;

  /// 建议面板当前应显示的命令（输入 `/` 或前缀时）。
  final List<SlashCommandSpec> suggestions;

  /// 已知命令且无附件 → 发送时按命令分发。
  bool get isCommand => command != null && !hasAttachments;

  /// 已知命令但带附件 → 命令禁用，按普通文本发并提示。
  bool get blockedByAttachments => command != null && hasAttachments;

  bool get showSuggestions => suggestions.isNotEmpty;
}

SlashCommandSpec? slashCommandByName(String name) {
  final String lower = name.toLowerCase();
  for (final SlashCommandSpec spec in kSlashCommands) {
    if (spec.name == lower) return spec;
  }
  return null;
}

bool isSlashPathToken(String token) {
  if (!token.startsWith('/') || token.length < 2) return false;
  if (token.indexOf('/', 1) > 0) return true;
  final String first = token.substring(1).toLowerCase();
  return kSlashPathRoots.contains(first);
}

SlashParseResult parseSlashInput(String raw, {bool hasAttachments = false}) {
  final String trimmed = raw.trim();
  final bool multiline = trimmed.contains('\n') || trimmed.contains('\r');
  if (trimmed.isEmpty || !trimmed.startsWith('/') || multiline) {
    return SlashParseResult(
      raw: raw,
      trimmed: trimmed,
      command: null,
      args: '',
      unknownCommand: false,
      isPath: false,
      multiline: multiline,
      hasAttachments: hasAttachments,
      suggestions: const <SlashCommandSpec>[],
    );
  }
  final String probe = raw.trimLeft();
  final int spaceIndex = probe.indexOf(RegExp(r'\s'));
  final String token = spaceIndex < 0 ? probe : probe.substring(0, spaceIndex);
  final String args = spaceIndex < 0 ? '' : probe.substring(spaceIndex + 1).trim();
  final String name = token.substring(1).toLowerCase();
  final SlashCommandSpec? command = slashCommandByName(name);
  final bool isPath = isSlashPathToken(token);
  final bool unknownCommand = command == null && !isPath && name.isNotEmpty;

  List<SlashCommandSpec> suggestions = const <SlashCommandSpec>[];
  // 完整已知命令（如 `/help`）直接按命令发送/执行，不再弹建议面板挡住发送键；
  // 输入 `/` 或未完成前缀（`/hel`）才弹建议。
  if (!hasAttachments && spaceIndex < 0 && command == null) {
    if (name.isEmpty) {
      suggestions = kSlashCommands;
    } else {
      suggestions = kSlashCommands
          .where((SlashCommandSpec spec) => spec.name.startsWith(name))
          .toList(growable: false);
    }
  }
  return SlashParseResult(
    raw: raw,
    trimmed: trimmed,
    command: command,
    args: args,
    unknownCommand: unknownCommand,
    isPath: isPath,
    multiline: false,
    hasAttachments: hasAttachments,
    suggestions: suggestions,
  );
}
