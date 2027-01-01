import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';

/// 无第三方依赖的极简 Markdown 渲染：
/// - 围栏代码块 ``` → mono 容器（带复制键）；
/// - 行内 `code` → mono + surfaceSubtle 底（不露反引号）；
/// - **粗体** → w700；`- ` / `1. ` 列表 → 缩进 + 项目符号；
/// - 其余原样。标题/表格/图片不渲染。
class ZmoMarkdownText extends StatelessWidget {
  const ZmoMarkdownText({
    super.key,
    required this.text,
    required this.tokens,
    this.emptyText = '',
    this.style,
  });

  final String text;
  final ZmoTokens tokens;
  final String emptyText;
  final TextStyle? style;

  static final RegExp _fence = RegExp(r'```[^\n]*\n?([\s\S]*?)```');

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) {
      return SelectableText(
        emptyText.isEmpty ? '（无内容）' : emptyText,
        style: style ?? ZmoType.bodyRead.copyWith(color: tokens.textTertiary),
      );
    }
    final List<Widget> children = <Widget>[];
    int cursor = 0;
    int index = 0;
    for (final RegExpMatch match in _fence.allMatches(text)) {
      if (match.start > cursor) {
        final String prose = _stripUnclosedFence(text.substring(cursor, match.start).trimRight());
        if (prose.trim().isNotEmpty) children.add(_prose(prose));
      }
      final String code = (match.group(1) ?? '').trimRight();
      children.add(_codeBlock(code, index));
      index += 1;
      cursor = match.end;
    }
    if (cursor < text.length) {
      final String tail = _stripUnclosedFence(text.substring(cursor).trim());
      if (tail.isNotEmpty) children.add(_prose(tail));
    }
    if (children.isEmpty) children.add(_prose(_stripUnclosedFence(text)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (int i = 0; i < children.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: 6),
          children[i],
        ],
      ],
    );
  }

  /// 回合被中断时常有未闭合的 ``` 围栏：按普通文本处理，只去掉 ``` 语言标记行，
  /// 不让裸露的 ``` 出现在正文里。
  static String _stripUnclosedFence(String raw) {
    return raw.replaceAll(RegExp(r'```[^\n]*\n?'), '');
  }

  Widget _prose(String prose) {
    final List<InlineSpan> spans = <InlineSpan>[];
    final List<String> lines = prose.split('\n');
    for (int i = 0; i < lines.length; i++) {
      String line = lines[i];
      final RegExpMatch? bullet = RegExp(r'^\s*[-*]\s+(.*)$').firstMatch(line);
      final RegExpMatch? numbered = RegExp(r'^\s*(\d+)\.\s+(.*)$').firstMatch(line);
      if (bullet != null) {
        line = '• ${bullet.group(1)}';
      } else if (numbered != null) {
        line = '${numbered.group(1)}. ${numbered.group(2)}';
      }
      spans.addAll(_inlineSpans(line, style ?? ZmoType.bodyRead.copyWith(color: tokens.text)));
      if (i < lines.length - 1) spans.add(const TextSpan(text: '\n'));
    }
    return Semantics(
      label: _plain(prose),
      child: SelectableText.rich(
        TextSpan(
          style: style ?? ZmoType.bodyRead.copyWith(color: tokens.text),
          children: spans,
        ),
      ),
    );
  }

  List<InlineSpan> _inlineSpans(String line, TextStyle base) {
    final List<InlineSpan> spans = <InlineSpan>[];
    final RegExp pattern = RegExp(r'(\*\*[^*]+\*\*|`[^`]+`)');
    int cursor = 0;
    for (final RegExpMatch match in pattern.allMatches(line)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: line.substring(cursor, match.start), style: base));
      }
      final String token = match.group(0)!;
      if (token.startsWith('**') && token.endsWith('**') && token.length > 4) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: base.copyWith(fontWeight: FontWeight.w700),
          ),
        );
      } else if (token.startsWith('`') && token.endsWith('`') && token.length > 2) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: ZmoType.monoOf(
              12.5,
              color: tokens.text,
            ).copyWith(backgroundColor: tokens.surfaceSubtle),
          ),
        );
      } else {
        spans.add(TextSpan(text: token, style: base));
      }
      cursor = match.end;
    }
    if (cursor < line.length) {
      spans.add(TextSpan(text: line.substring(cursor), style: base));
    }
    return spans;
  }

  Widget _codeBlock(String code, int index) {
    return Container(
      key: Key('markdown-code-block-$index'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 8),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        border: Border.all(color: tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text('代码', style: ZmoType.micro.copyWith(color: tokens.textTertiary)),
              ),
              IconButton(
                key: Key('markdown-copy-$index'),
                onPressed: () => Clipboard.setData(ClipboardData(text: code)),
                tooltip: '复制代码',
                icon: Icon(Icons.copy_outlined, size: 15, color: tokens.textTertiary),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              ),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SelectableText(
              code.isEmpty ? ' ' : code,
              style: ZmoType.monoOf(12, color: tokens.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  static String _plain(String raw) => raw
      .replaceAll('**', '')
      .replaceAll('`', '')
      .replaceAll(RegExp(r'```[^\n]*\n?'), '')
      .replaceAll('```', '');
}
