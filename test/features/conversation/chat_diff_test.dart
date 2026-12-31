import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/features/conversation/turn_diff_page.dart';
import 'package:zcode_mobile/features/session/chat_diff.dart';

Map<String, Object?> _result({int files = 1, int patches = 1}) => <String, Object?>{
  'items': <Object?>[
    for (int index = 0; index < files; index++)
      <String, Object?>{
        'path': 'lib/file_$index.dart',
        'additions': 2,
        'deletions': 1,
        'patches': <Object?>[
          for (int patch = 0; patch < patches; patch++)
            <String, Object?>{
              'oldStart': 10 + patch,
              'oldLines': 2,
              'newStart': 10 + patch,
              'newLines': 3,
              'lines': <Object?>[' context', '-old line', '+new line', '+another'],
            },
        ],
      },
  ],
};

void main() {
  test('解析 structuredPatch 为统一 diff 行与统计', () {
    final ChatDiff? diff = parseTurnFileChanges(_result());
    expect(diff, isNotNull);
    expect(diff!.files.single.path, 'lib/file_0.dart');
    expect(diff.additions, 2);
    expect(diff.deletions, 1);
    expect(diff.truncated, isFalse);
    expect(diff.files.single.lines.first, '@@ -10,2 +10,3 @@');
    expect(diff.files.single.lines, contains('-old line'));
    expect(diff.files.single.lines, contains('+new line'));
  });

  test('无改动不生成空 diff', () {
    expect(parseTurnFileChanges(<String, Object?>{'items': <Object?>[]}), isNull);
    expect(parseTurnFileChanges(<String, Object?>{}), isNull);
  });

  test('超出存储上限时裁剪并标记 truncated', () {
    final ChatDiff? diff = parseTurnFileChanges(_result(files: 2, patches: 2), maxLines: 5);
    expect(diff, isNotNull);
    expect(diff!.truncated, isTrue);
    final int lines = diff.files.fold<int>(
      0,
      (int sum, ChatDiffFile file) => sum + file.lines.length,
    );
    expect(lines, lessThanOrEqualTo(5));
  });

  test('diff 可持久化往返，缺字段旧数据不崩', () {
    final ChatDiff diff = parseTurnFileChanges(_result())!;
    final ChatDiff? restored = ChatDiff.fromMap(diff.toMap());
    expect(restored!.files.single.path, diff.files.single.path);
    expect(restored.files.single.lines, diff.files.single.lines);
    expect(ChatDiff.fromMap(<Object?, Object?>{}), isNull);
    expect(ChatDiff.fromMap(<Object?, Object?>{'files': <Object?>[]}), isNull);
  });

  test('回退：工具结果含 diff 结构时生成统一 diff 并统计增删', () {
    final List<Map<String, String>> results = <Map<String, String>>[
      <String, String>{
        'path': 'lib/main.dart',
        'text': '@@ -1,2 +1,3 @@\n context\n-old\n+new\n+another',
      },
    ];
    final ChatDiff? diff = diffFromToolResults(results);
    expect(diff, isNotNull);
    expect(diff!.files.single.path, 'lib/main.dart');
    expect(diff.additions, 2);
    expect(diff.deletions, 1);
    expect(diff.truncated, isFalse);
    expect(diff.files.single.lines.first, '@@ -1,2 +1,3 @@');
    expect(diff.files.single.lines, contains('+new'));
    expect(diff.files.single.lines, contains('-old'));
  });

  test('回退：无 diff 结构的工具结果不生成空卡', () {
    final List<Map<String, String>> results = <Map<String, String>>[
      <String, String>{'path': 'run.sh', 'text': 'OK, done'},
    ];
    expect(diffFromToolResults(results), isNull);
    expect(diffFromToolResults(<Map<String, String>>[]), isNull);
  });

  test('回退：超上限裁剪并标记 truncated', () {
    final String repeatedLines = ('+line\n' * 500);
    final String text = '@@ -1,1 +1,500 @@\n$repeatedLines';
    final List<Map<String, String>> results = <Map<String, String>>[
      <String, String>{'path': 'big.dart', 'text': text},
    ];
    final ChatDiff? diff = diffFromToolResults(results, maxLines: 50);
    expect(diff, isNotNull);
    expect(diff!.truncated, isTrue);
    expect(diff.files.single.lines.length, lessThanOrEqualTo(50));
  });

  test('回退：文件头 +/- 标记不误计为增删行', () {
    final List<Map<String, String>> results = <Map<String, String>>[
      <String, String>{'path': 'a.dart', 'text': '+++ a.dart\n--- a.dart\n+add\n-del'},
    ];
    final ChatDiff? diff = diffFromToolResults(results);
    expect(diff, isNotNull);
    expect(diff!.files.single.additions, 1, reason: '+++ 文件头不算新增');
    expect(diff.files.single.deletions, 1, reason: '--- 文件头不算删除');
  });

  testWidgets('diff 页按行区分增删改，超 300 行可展开', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final List<String> lines = <String>[
      '@@ -1,200 +1,200 @@',
      for (int i = 0; i < 400; i++) i.isEven ? '+add $i' : '-del $i',
    ];
    final ChatDiff diff = ChatDiff(
      files: <ChatDiffFile>[
        ChatDiffFile(path: 'lib/big.dart', additions: 200, deletions: 200, lines: lines),
      ],
      truncated: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: TurnDiffPage(diff: diff),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('diff-file-0')), findsOneWidget);
    expect(find.text('+add 0'), findsOneWidget);
    expect(find.text('-del 1'), findsOneWidget);
    expect(find.byKey(const Key('diff-expand')), findsOneWidget);
    expect(find.textContaining('展开全部'), findsOneWidget);
    expect(find.byKey(const Key('diff-truncated')), findsOneWidget);

    await tester.tap(find.byKey(const Key('diff-expand')));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
  });
}
