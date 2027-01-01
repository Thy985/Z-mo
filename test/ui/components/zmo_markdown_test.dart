import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/core/theme/zmo_tokens.dart';
import 'package:zcode_mobile/ui/components/zmo_markdown.dart';

Future<void> _pump(
  WidgetTester tester,
  String text, {
  Size size = const Size(390, 844),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: SingleChildScrollView(
              child: ZmoMarkdownText(text: text, tokens: ZmoTokens.of(context)),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('标题/表格/引用/链接/分隔线渲染，不裸出 ## | > 标记', (WidgetTester tester) async {
    const String md = '''
## 6. Complexity summary
### 结论
| Version | Average time | Worst time |
|---------|--------------|------------|
| List | O(n log n) | O(n²) |
| Dict | O(n) | O(n) |

> 这是一份引用说明
> 第二行

链接：[官网](https://example.com)
#### 四级标题
~~删除线~~
![图](https://example.com/a.png)
---
''';
    await _pump(tester, md);
    expect(find.textContaining('##'), findsNothing);
    expect(find.textContaining('|'), findsNothing);
    expect(find.textContaining('> 这'), findsNothing);
    expect(find.textContaining('####'), findsNothing);
    expect(find.textContaining('~~'), findsNothing);
    expect(find.textContaining('![图]'), findsNothing);
    expect(find.text('6. Complexity summary'), findsOneWidget);
    expect(find.byKey(const Key('markdown-table')), findsOneWidget);
    final bool hasLink = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .any((SelectableText t) => (t.textSpan?.toPlainText() ?? t.data ?? '').contains('官网'));
    expect(hasLink, isTrue);
    expect(find.textContaining('这是一份引用说明'), findsOneWidget);
    expect(find.byType(Divider), findsWidgets);
    expect(find.textContaining('[图片'), findsOneWidget);
  });

  testWidgets('表格列数 >4 降级为「表头：值」，360dp+1.3 不溢出', (WidgetTester tester) async {
    const String md = '''
| A | B | C | D | E |
|---|---|---|---|---|
| 1 | 2 | 3 | 4 | 5 |
''';
    await _pump(tester, md, size: const Size(360, 640), textScale: 1.3);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('markdown-table-fallback')), findsOneWidget);
    expect(find.textContaining('A：'), findsOneWidget);
    expect(find.textContaining('E：'), findsOneWidget);
  });

  testWidgets('代码块显示语言与复制反馈（2s 内 check + 已复制）', (WidgetTester tester) async {
    await _pump(tester, '```python\nprint("hi")\n```');
    expect(find.text('代码 · python'), findsOneWidget);
    expect(find.byKey(const Key('markdown-copy-0')), findsOneWidget);
    await tester.tap(find.byKey(const Key('markdown-copy-0')));
    await tester.pump();
    expect(find.byKey(const Key('markdown-copied-0')), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const Key('markdown-copied-0')), findsNothing);
    // 复制键保持 44dp。
    expect(
      tester.getSize(find.byKey(const Key('markdown-copy-0'))).width,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byKey(const Key('markdown-copy-0'))).height,
      greaterThanOrEqualTo(44),
    );
  });
}
