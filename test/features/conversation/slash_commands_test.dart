import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/conversation/slash_commands.dart';

void main() {
  test('五个已知命令进入命令模式（不产生普通消息）', () {
    for (final String name in <String>['help', 'new', 'mode', 'model', 'compact']) {
      final SlashParseResult parsed = parseSlashInput('/$name');
      expect(parsed.isCommand, isTrue, reason: '/$name');
      expect(parsed.command?.name, name);
      expect(parsed.args, '');
      expect(parsed.unknownCommand, isFalse);
      expect(parsed.isPath, isFalse);
    }
  });

  test('/mode 带参数解析 args；/compact 带多余文本仍识别命令', () {
    final SlashParseResult mode = parseSlashInput('/mode build');
    expect(mode.isCommand, isTrue);
    expect(mode.command?.action, SlashCommandAction.mode);
    expect(mode.args, 'build');

    final SlashParseResult compact = parseSlashInput('  /compact  ');
    expect(compact.isCommand, isTrue);
    expect(compact.args, '');
  });

  test('未知 /xxx 标记 unknownCommand 且非命令模式', () {
    final SlashParseResult parsed = parseSlashInput('/xx');
    expect(parsed.isCommand, isFalse);
    expect(parsed.unknownCommand, isTrue);
    expect(parsed.isPath, isFalse);
    expect(parsed.showSuggestions, isFalse);
  });

  test('文件路径不误判为命令或未知命令', () {
    for (final String path in <String>[
      '/data/app.log',
      '/sdcard/DCIM/a.png',
      '/data',
      '/system/bin/sh',
      '/tmp/x',
    ]) {
      final SlashParseResult parsed = parseSlashInput(path);
      expect(parsed.isCommand, isFalse, reason: path);
      expect(parsed.isPath, isTrue, reason: path);
      expect(parsed.unknownCommand, isFalse, reason: path);
      expect(parsed.showSuggestions, isFalse, reason: path);
    }
  });

  test('多行与行中 / 一律普通文本', () {
    expect(parseSlashInput('/help\n第二行').isCommand, isFalse);
    expect(parseSlashInput('/help\n第二行').multiline, isTrue);
    expect(parseSlashInput('你好 /help').isCommand, isFalse);
    expect(parseSlashInput('你好 /help').unknownCommand, isFalse);
  });

  test('带附件时已知命令禁用（blockedByAttachments，不显示建议面板）', () {
    final SlashParseResult parsed = parseSlashInput('/help', hasAttachments: true);
    expect(parsed.command, isNotNull);
    expect(parsed.isCommand, isFalse);
    expect(parsed.blockedByAttachments, isTrue);
    expect(parsed.showSuggestions, isFalse);
  });

  test('建议面板：/ 显示 5 条；前缀过滤；带空格/未知不显示', () {
    expect(parseSlashInput('/').suggestions.map((SlashCommandSpec s) => s.name).toList(), <String>[
      'help',
      'new',
      'mode',
      'model',
      'compact',
    ]);
    expect(
      parseSlashInput('/hel').suggestions.map((SlashCommandSpec s) => s.name).toList(),
      <String>['help'],
    );
    expect(
      parseSlashInput('/mo').suggestions.map((SlashCommandSpec s) => s.name).toList(),
      <String>['mode', 'model'],
    );
    expect(parseSlashInput('/mode ').showSuggestions, isFalse);
    expect(parseSlashInput('/mode build').showSuggestions, isFalse);
    expect(parseSlashInput('/xx').showSuggestions, isFalse);
  });

  test('未实现命令表包含 zcode-cli 其余命令且不重复已实现 5 项', () {
    expect(
      kSlashUnimplemented,
      containsAll(<String>['login', 'logout', 'rewind', 'resume', 'goal', 'workflow', 'memory']),
    );
    for (final SlashCommandSpec spec in kSlashCommands) {
      expect(kSlashUnimplemented.contains(spec.name), isFalse);
    }
  });
}
