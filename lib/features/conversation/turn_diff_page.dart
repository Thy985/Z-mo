import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../session/chat_diff.dart';

/// 回合改动只读页：统一 diff、按行着色；默认只渲染前 300 行，可展开。
///
/// 不提供编辑、保存或跳转行号——这里只回答“这一回合改了什么”。
class TurnDiffPage extends StatefulWidget {
  const TurnDiffPage({super.key, required this.diff});

  final ChatDiff diff;

  @override
  State<TurnDiffPage> createState() => _TurnDiffPageState();
}

class _TurnDiffPageState extends State<TurnDiffPage> {
  static const int _previewLines = 300;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final List<_DiffRow> rows = _rows();
    final bool collapsible = rows.length > _previewLines;
    final List<_DiffRow> visible = _expanded || !collapsible
        ? rows
        : rows.take(_previewLines).toList(growable: false);
    final int longest = visible.fold<int>(
      24,
      (int value, _DiffRow row) => row.text.length > value ? row.text.length : value,
    );
    final double width = longest * 7.2 + 32;
    return Scaffold(
      backgroundColor: tokens.bg,
      appBar: AppBar(
        toolbarHeight: 56,
        backgroundColor: tokens.bg,
        title: Text('改动', style: ZmoType.title.copyWith(color: tokens.text)),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: <Widget>[
            _summary(tokens),
            if (widget.diff.truncated)
              Padding(
                padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 6),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.info_outline, size: 14, color: tokens.warning),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '改动过大，仅保留前 $kMaxStoredDiffLines 行',
                        key: const Key('diff-truncated'),
                        style: ZmoType.caption.copyWith(color: tokens.textSecondary),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: Scrollbar(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: width < MediaQuery.sizeOf(context).width
                        ? MediaQuery.sizeOf(context).width
                        : width,
                    child: ListView.builder(
                      key: const Key('diff-page'),
                      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 4, tokens.pagePadding, 24),
                      itemCount: visible.length,
                      itemBuilder: (BuildContext context, int index) =>
                          _line(tokens, visible[index]),
                    ),
                  ),
                ),
              ),
            ),
            if (collapsible)
              Padding(
                padding: EdgeInsets.fromLTRB(tokens.pagePadding, 4, tokens.pagePadding, 8),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    key: const Key('diff-expand'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(44, 44)),
                    onPressed: () => setState(() => _expanded = !_expanded),
                    child: Text(_expanded ? '收起' : '展开全部（${rows.length} 行）'),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _summary(ZmoTokens tokens) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(tokens.pagePadding, 0, tokens.pagePadding, 8),
      child: Row(
        children: <Widget>[
          Icon(Icons.difference_outlined, size: 16, color: tokens.accent),
          const SizedBox(width: 6),
          Text(
            '${widget.diff.files.length} 个文件',
            style: ZmoType.label.copyWith(color: tokens.textSecondary),
          ),
          const SizedBox(width: 8),
          Text(
            '+${widget.diff.additions}',
            style: ZmoType.monoOf(12, color: tokens.diffAdd, weight: FontWeight.w600),
          ),
          const SizedBox(width: 4),
          Text(
            '−${widget.diff.deletions}',
            style: ZmoType.monoOf(12, color: tokens.diffDel, weight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  List<_DiffRow> _rows() {
    final List<_DiffRow> rows = <_DiffRow>[];
    for (int fileIndex = 0; fileIndex < widget.diff.files.length; fileIndex++) {
      final ChatDiffFile file = widget.diff.files[fileIndex];
      rows.add(_DiffRow(text: '── ${file.path}', kind: _DiffLineKind.file, fileIndex: fileIndex));
      for (final String line in file.lines) {
        rows.add(_DiffRow(text: line, kind: _kindOf(line), fileIndex: fileIndex));
      }
    }
    return rows;
  }

  static _DiffLineKind _kindOf(String line) {
    if (line.startsWith('@@')) return _DiffLineKind.hunk;
    if (line.startsWith('+')) return _DiffLineKind.addition;
    if (line.startsWith('-')) return _DiffLineKind.deletion;
    if (line.startsWith('\\')) return _DiffLineKind.meta;
    return _DiffLineKind.context;
  }

  Widget _line(ZmoTokens tokens, _DiffRow row) {
    final Color background = switch (row.kind) {
      _DiffLineKind.addition => tokens.diffAddSoft,
      _DiffLineKind.deletion => tokens.diffDelSoft,
      _DiffLineKind.hunk => tokens.accentSoft,
      _DiffLineKind.file => tokens.surfaceSubtle,
      _ => Colors.transparent,
    };
    final Color foreground = switch (row.kind) {
      _DiffLineKind.addition => tokens.diffAdd,
      _DiffLineKind.deletion => tokens.diffDel,
      _DiffLineKind.hunk => tokens.accent,
      _DiffLineKind.file => tokens.text,
      _DiffLineKind.meta => tokens.textTertiary,
      _DiffLineKind.context => tokens.textSecondary,
    };
    return Container(
      key: row.kind == _DiffLineKind.file ? Key('diff-file-${row.fileIndex}') : null,
      color: background,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      child: Text(row.text.isEmpty ? ' ' : row.text, style: ZmoType.monoOf(11, color: foreground)),
    );
  }
}

enum _DiffLineKind { file, hunk, addition, deletion, context, meta }

class _DiffRow {
  const _DiffRow({required this.text, required this.kind, required this.fileIndex});

  final String text;
  final _DiffLineKind kind;
  final int fileIndex;
}
