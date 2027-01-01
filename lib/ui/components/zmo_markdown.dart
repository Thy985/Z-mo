import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';

/// 无第三方依赖的极简 Markdown 渲染：
/// - 围栏代码块 ```（带语言/复制反馈/横向滚动条）；
/// - 标题 #~###（分级字号，去 #）；表格（真表格横向滚动，超列/窄屏降级为「表头：值」）；
/// - 引用 >（左竖线+缩进）；链接 [文本](url)（样式化）；分隔线 ---；图片占位 [图片]；
/// - 行内 `code` / **粗体** / ~~删除~~ / 列表；
/// - 未支持语法剥离标记，不裸出 ## / | / > / `。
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

  static final RegExp _fence = RegExp(r'```([^\n]*)\n?([\s\S]*?)```');

  @override
  Widget build(BuildContext context) {
    _ctx = context;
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
        if (prose.trim().isNotEmpty) children.addAll(_blocks(prose));
      }
      final String language = _fenceLanguage(match.group(1) ?? '');
      final String code = (match.group(2) ?? '').trimRight();
      children.add(_CodeBlock(code: code, language: language, index: index, tokens: tokens));
      index += 1;
      cursor = match.end;
    }
    if (cursor < text.length) {
      final String tail = _stripUnclosedFence(text.substring(cursor).trim());
      if (tail.isNotEmpty) children.addAll(_blocks(tail));
    }
    if (children.isEmpty) children.addAll(_blocks(_stripUnclosedFence(text)));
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

  static String _fenceLanguage(String info) {
    final String trimmed = info.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.split(RegExp(r'\s+')).first;
  }

  /// 回合被中断时常有未闭合的 ``` 围栏：按普通文本处理，只去掉 ``` 语言标记行，
  /// 不让裸露的 ``` 出现在正文里。
  static String _stripUnclosedFence(String raw) {
    return raw.replaceAll(RegExp(r'```[^\n]*\n?'), '');
  }

  List<Widget> _blocks(String prose) {
    final List<String> lines = prose.split('\n');
    final List<Widget> widgets = <Widget>[];
    int i = 0;
    while (i < lines.length) {
      final String rawLine = lines[i];
      final String line = rawLine.trimRight();
      if (line.trim().isEmpty) {
        i += 1;
        continue;
      }
      // 分隔线 --- / *** / ___
      if (RegExp(r'^\s*(?:-{3,}|\*{3,}|_{3,})\s*$').hasMatch(line)) {
        widgets.add(Divider(height: 12, color: tokens.line));
        i += 1;
        continue;
      }
      // 标题 #~######
      final RegExpMatch? heading = RegExp(r'^\s*(#{1,6})\s+(.*?)\s*#*\s*$').firstMatch(line);
      if (heading != null) {
        final int level = heading.group(1)!.length;
        final String title = heading.group(2)!.replaceAll(RegExp(r'\s*#+\s*$'), '').trim();
        if (title.isNotEmpty) {
          widgets.add(_heading(level, title));
          i += 1;
          continue;
        }
      }
      // 表格：当前行以 | 开头且下一行是分隔行
      if (line.contains('|') && i + 1 < lines.length && _isTableSeparator(lines[i + 1])) {
        final List<String> header = _splitTableRow(line);
        i += 2;
        final List<List<String>> rows = <List<String>>[];
        while (i < lines.length && lines[i].contains('|') && lines[i].trim().isNotEmpty) {
          rows.add(_splitTableRow(lines[i]));
          i += 1;
        }
        if (header.isNotEmpty) {
          widgets.add(_table(header, rows));
          continue;
        }
      }
      // 引用 > 连续行
      if (RegExp(r'^\s*>\s?').hasMatch(line)) {
        final List<String> quote = <String>[];
        while (i < lines.length && RegExp(r'^\s*>\s?').hasMatch(lines[i])) {
          quote.add(lines[i].replaceFirst(RegExp(r'^\s*>\s?'), ''));
          i += 1;
        }
        widgets.add(_quote(quote.join('\n')));
        continue;
      }
      // 段落：连续非空、非特殊块行
      final List<String> paragraph = <String>[];
      while (i < lines.length) {
        final String current = lines[i];
        if (current.trim().isEmpty) break;
        if (paragraph.isNotEmpty) {
          if (RegExp(r'^\s*(?:-{3,}|\*{3,}|_{3,})\s*$').hasMatch(current)) break;
          if (RegExp(r'^\s*#{1,6}\s+').hasMatch(current)) break;
          if (RegExp(r'^\s*>\s?').hasMatch(current)) break;
          if (current.contains('|') && i + 1 < lines.length && _isTableSeparator(lines[i + 1])) {
            break;
          }
        }
        paragraph.add(current);
        i += 1;
      }
      if (paragraph.isNotEmpty) widgets.add(_paragraph(paragraph.join('\n')));
    }
    return widgets;
  }

  bool _isTableSeparator(String line) {
    final String trimmed = line.trim();
    if (!trimmed.contains('-')) return false;
    final List<String> cells = _splitTableRow(trimmed);
    if (cells.isEmpty) return false;
    return cells.every((String c) => RegExp(r'^:?-{2,}:?$').hasMatch(c.trim()));
  }

  List<String> _splitTableRow(String line) {
    String trimmed = line.trim();
    if (trimmed.startsWith('|')) trimmed = trimmed.substring(1);
    if (trimmed.endsWith('|')) trimmed = trimmed.substring(0, trimmed.length - 1);
    return trimmed.split('|').map((String c) => c.trim()).toList(growable: false);
  }

  Widget _heading(int level, String title) {
    final TextStyle base = switch (level) {
      1 => ZmoType.h2.copyWith(color: tokens.text),
      2 => ZmoType.title.copyWith(color: tokens.text, fontWeight: FontWeight.w600),
      _ => ZmoType.body.copyWith(color: tokens.text, fontWeight: FontWeight.w700),
    };
    final double size = level == 1 ? 20 : (level == 2 ? 16 : 14.5);
    final Widget text = Semantics(
      label: title,
      child: SelectableText(title, style: base.copyWith(fontSize: size)),
    );
    return Padding(padding: const EdgeInsets.only(top: 8, bottom: 4), child: text);
  }

  Widget _quote(String content) {
    final String plain = _plain(content);
    return Semantics(
      label: plain,
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: tokens.lineStrong, width: 3)),
        ),
        padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
        child: _inlineSelectable(
          content,
          baseStyle: ZmoType.body.copyWith(color: tokens.textSecondary),
        ),
      ),
    );
  }

  Widget _table(List<String> header, List<List<String>> rows) {
    final bool degrade = header.length > 4 || _narrowLongCell(header, rows);
    if (degrade) {
      final List<Widget> items = <Widget>[];
      for (final List<String> row in rows) {
        for (int c = 0; c < header.length; c++) {
          final String value = c < row.length ? row[c] : '';
          if (value.isEmpty) continue;
          items.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SelectableText.rich(
                TextSpan(
                  style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                  children: <InlineSpan>[
                    TextSpan(
                      text: '${header[c]}：',
                      style: ZmoType.label.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: tokens.text,
                      ),
                    ),
                    TextSpan(text: value),
                  ],
                ),
              ),
            ),
          );
        }
      }
      return Container(
        key: const Key('markdown-table-fallback'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: items),
      );
    }
    final List<TableRow> tableRows = <TableRow>[
      TableRow(
        decoration: BoxDecoration(color: tokens.surfaceSubtle),
        children: <Widget>[
          for (final String cell in header)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: SelectableText(
                cell,
                style: ZmoType.caption.copyWith(color: tokens.text, fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
      for (int r = 0; r < rows.length; r++)
        TableRow(
          decoration: BoxDecoration(color: r.isEven ? tokens.surface : tokens.bg),
          children: <Widget>[
            for (int c = 0; c < header.length; c++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: SelectableText(
                  c < rows[r].length ? rows[r][c] : '',
                  style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                ),
              ),
          ],
        ),
    ];
    return Semantics(
      label: '表格：${header.join('，')}',
      child: SingleChildScrollView(
        key: const Key('markdown-table'),
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: tokens.line),
          children: tableRows,
        ),
      ),
    );
  }

  bool _narrowLongCell(List<String> header, List<List<String>> rows) {
    final bool narrow = MediaQuery.sizeOf(_ctx).width < 400;
    if (!narrow) return false;
    for (final List<String> row in rows) {
      for (final String cell in row) {
        if (cell.runes.length > 18) return true;
      }
    }
    return false;
  }

  // 用静态变量传递当前 build context 给表格降级判断，避免改变私有方法签名。
  static late BuildContext _ctx;

  Widget _paragraph(String prose) {
    final List<String> lines = prose.split('\n');
    final List<InlineSpan> spans = <InlineSpan>[];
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

  Widget _inlineSelectable(String text, {required TextStyle baseStyle}) {
    final List<InlineSpan> spans = <InlineSpan>[];
    final List<String> lines = text.split('\n');
    for (int i = 0; i < lines.length; i++) {
      spans.addAll(_inlineSpans(lines[i], baseStyle));
      if (i < lines.length - 1) spans.add(const TextSpan(text: '\n'));
    }
    return SelectableText.rich(TextSpan(style: baseStyle, children: spans));
  }

  List<InlineSpan> _inlineSpans(String line, TextStyle base) {
    final List<InlineSpan> spans = <InlineSpan>[];
    // 预处理图片占位与删除线（不支持语法剥离标记）。
    String work = line.replaceAllMapped(
      RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
      (Match m) => m.group(1)?.trim().isNotEmpty == true ? '[图片：${m.group(1)}]' : '[图片]',
    );
    final RegExp pattern = RegExp(
      r'(\[[^\]]+\]\([^)]+\)|\*\*[^*]+\*\*|`[^`]+`|~~[^~]+~~|https?://[^\s]+)',
    );
    int cursor = 0;
    for (final RegExpMatch match in pattern.allMatches(work)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: _cleanInline(work.substring(cursor, match.start)), style: base));
      }
      final String token = match.group(0)!;
      if (token.startsWith('[') && token.contains('](') && token.endsWith(')')) {
        final int split = token.indexOf('](');
        final String label = token.substring(1, split);
        spans.add(
          TextSpan(
            text: label,
            style: base.copyWith(color: tokens.accent, decoration: TextDecoration.underline),
          ),
        );
      } else if (token.startsWith('**') && token.endsWith('**') && token.length > 4) {
        spans.add(
          TextSpan(
            text: _cleanInline(token.substring(2, token.length - 2)),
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
      } else if (token.startsWith('~~') && token.endsWith('~~') && token.length > 4) {
        spans.add(
          TextSpan(
            text: _cleanInline(token.substring(2, token.length - 2)),
            style: base.copyWith(decoration: TextDecoration.lineThrough),
          ),
        );
      } else if (token.startsWith('http://') || token.startsWith('https://')) {
        spans.add(
          TextSpan(
            text: token,
            style: base.copyWith(color: tokens.accent, decoration: TextDecoration.underline),
          ),
        );
      } else {
        spans.add(TextSpan(text: token, style: base));
      }
      cursor = match.end;
    }
    if (cursor < work.length) {
      spans.add(TextSpan(text: _cleanInline(work.substring(cursor)), style: base));
    }
    return spans;
  }

  static String _cleanInline(String raw) {
    return raw
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('~~', '')
        .replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '[图片]');
  }

  static String _plain(String raw) => raw
      .replaceAll(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), '[图片]')
      .replaceAll(RegExp(r'\[([^\]]+)\]\([^)]*\)'), r'$1')
      .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
      .replaceAll(RegExp(r'^\s*>\s?', multiLine: true), '')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('~~', '')
      .replaceAll('**', '')
      .replaceAll('`', '')
      .replaceAll(RegExp(r'```[^\n]*\n?'), '')
      .replaceAll('```', '')
      .replaceAll('|', ' ');
}

/// 代码块：标题「代码 · 语言」、复制反馈（2s check + 已复制）、横向滚动条/渐隐提示。
class _CodeBlock extends StatefulWidget {
  const _CodeBlock({
    required this.code,
    required this.language,
    required this.index,
    required this.tokens,
  });

  final String code;
  final String language;
  final int index;
  final ZmoTokens tokens;

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  final ScrollController _scroll = ScrollController();
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = widget.tokens;
    final String title = widget.language.isEmpty ? '代码' : '代码 · ${widget.language}';
    return Container(
      key: Key('markdown-code-block-${widget.index}'),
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
                child: Text(
                  title,
                  key: Key('markdown-code-title-${widget.index}'),
                  style: ZmoType.micro.copyWith(color: tokens.textTertiary),
                ),
              ),
              if (_copied)
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: Text(
                    '已复制',
                    key: Key('markdown-copied-${widget.index}'),
                    style: ZmoType.micro.copyWith(color: tokens.success),
                  ),
                ),
              IconButton(
                key: Key('markdown-copy-${widget.index}'),
                onPressed: _copy,
                tooltip: _copied ? '已复制' : '复制代码',
                icon: Icon(
                  _copied ? Icons.check : Icons.copy_outlined,
                  size: 15,
                  color: _copied ? tokens.success : tokens.textTertiary,
                ),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              ),
            ],
          ),
          Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              child: SelectableText(
                widget.code.isEmpty ? ' ' : widget.code,
                style: ZmoType.monoOf(12, color: tokens.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
