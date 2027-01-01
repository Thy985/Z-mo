import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/platform_engine_bridge.dart';
import 'package:flutter/services.dart';
import 'package:zcode_mobile/features/workspace/workspace_client.dart';
import 'package:zcode_mobile/features/workspace/workspace_models.dart';
import 'package:zcode_mobile/features/workspace/workspace_page.dart';

class FakeWorkspaceBrowser implements WorkspaceBrowser {
  FakeWorkspaceBrowser({
    this.root = '/workspace/project',
    Map<String, List<WorkspaceEntry>>? tree,
    Map<String, WorkspaceFilePreview>? files,
    this.failRoot = false,
  }) : tree = tree ?? <String, List<WorkspaceEntry>>{},
       files = files ?? <String, WorkspaceFilePreview>{};

  final String root;
  final Map<String, List<WorkspaceEntry>> tree;
  final Map<String, WorkspaceFilePreview> files;
  bool failRoot;
  int listCalls = 0;
  int readCalls = 0;
  bool closed = false;

  @override
  Future<String> workspacePath() async => root;

  @override
  Future<List<WorkspaceEntry>> listDirectory(String path) async {
    listCalls += 1;
    if (failRoot) throw const WorkspaceException('连接引擎失败：timeout');
    return tree[path] ?? const <WorkspaceEntry>[];
  }

  @override
  Future<WorkspaceFilePreview> readFile(
    String path, {
    int offset = 0,
    int length = defaultReadBytes,
  }) async {
    readCalls += 1;
    final WorkspaceFilePreview? full = files[path];
    if (full == null) throw const WorkspaceException('文件不存在');
    final int start = offset.clamp(0, full.content.length);
    final int end = (start + length).clamp(0, full.content.length);
    return WorkspaceFilePreview(
      path: path,
      content: full.content.substring(start, end),
      offset: start,
      bytesRead: end - start,
      totalBytes: full.totalBytes,
      truncated: end < full.totalBytes,
      isBinary: full.isBinary,
    );
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

class ResettableFakeWorkspaceBrowser extends FakeWorkspaceBrowser
    implements WorkspaceCacheResettable {
  ResettableFakeWorkspaceBrowser({super.root, super.tree, super.files});

  int resetCalls = 0;

  @override
  Future<void> reset() async {
    resetCalls += 1;
  }
}

Future<void> _pump(
  WidgetTester tester,
  WorkspaceBrowser browser, {
  Future<void> Function()? onOpenWorkspaceSettings,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      home: WorkspacePage(browser: browser, onOpenWorkspaceSettings: onOpenWorkspaceSettings),
    ),
  );
  await tester.pumpAndSettle();
}

class _MergedClient extends EngineWorkspaceClient {
  _MergedClient() : super(channel: const MethodChannel('zmo/test-unused'));
  static const String root = '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace';
  @override
  Future<WorkspaceInfo?> fetchInfo() async =>
      const WorkspaceInfo(path: '$root/default', name: 'default', isDefault: true);
  @override
  Future<WorkspaceListResult> listWorkspaces() async => const WorkspaceListResult(
    items: <WorkspaceOption>[
      WorkspaceOption(name: 'default', path: '$root/default', isDefault: true),
      WorkspaceOption(name: 'project-a', path: '$root/project-a', isDefault: false),
    ],
    current: WorkspaceOption(name: 'default', path: '$root/default', isDefault: true),
  );
}

void main() {
  testWidgets('合并后的工作区页：当前卡 + 管理行 + 文件（只读）同页', (WidgetTester tester) async {
    final FakeWorkspaceBrowser browser = FakeWorkspaceBrowser(
      tree: <String, List<WorkspaceEntry>>{
        '/workspace/project': <WorkspaceEntry>[
          const WorkspaceEntry(
            name: 'README.md',
            path: '/workspace/project/README.md',
            isDirectory: false,
          ),
        ],
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
        home: WorkspacePage(browser: browser, client: _MergedClient()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('当前工作区：默认工作区'), findsOneWidget);
    expect(find.byKey(const Key('workspace-default-badge')), findsOneWidget);
    expect(find.byKey(const Key('workspace-select-directory')), findsOneWidget);
    expect(find.byKey(const Key('workspace-advanced-toggle')), findsOneWidget);
    expect(find.text('文件（只读）'), findsOneWidget);
    expect(find.text('README.md'), findsOneWidget);
    expect(find.text('工作区'), findsOneWidget);
  });

  testWidgets('工作区页更改入口跳转设置页并重置浏览缓存后重载', (WidgetTester tester) async {
    final ResettableFakeWorkspaceBrowser browser = ResettableFakeWorkspaceBrowser(
      root: '/workspace/project',
      tree: <String, List<WorkspaceEntry>>{
        '/workspace/project': <WorkspaceEntry>[
          const WorkspaceEntry(
            name: 'README.md',
            path: '/workspace/project/README.md',
            isDirectory: false,
          ),
        ],
      },
    );
    int opened = 0;
    await _pump(tester, browser, onOpenWorkspaceSettings: () async => opened += 1);
    expect(find.byKey(const Key('workspace-change')), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-change')));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(browser.resetCalls, 1);
    expect(browser.listCalls, 2);
  });

  testWidgets('目录可展开收起，文件打开只读预览', (WidgetTester tester) async {
    final FakeWorkspaceBrowser browser = FakeWorkspaceBrowser(
      tree: <String, List<WorkspaceEntry>>{
        '/workspace/project': <WorkspaceEntry>[
          const WorkspaceEntry(name: 'src', path: '/workspace/project/src', isDirectory: true),
          const WorkspaceEntry(
            name: 'README.md',
            path: '/workspace/project/README.md',
            isDirectory: false,
          ),
        ],
        '/workspace/project/src': <WorkspaceEntry>[
          const WorkspaceEntry(
            name: 'main.dart',
            path: '/workspace/project/src/main.dart',
            isDirectory: false,
          ),
        ],
      },
      files: <String, WorkspaceFilePreview>{
        '/workspace/project/README.md': const WorkspaceFilePreview(
          path: '/workspace/project/README.md',
          content: '# Z-mo\n工作区说明',
          offset: 0,
          bytesRead: 20,
          totalBytes: 20,
          truncated: false,
          isBinary: false,
        ),
      },
    );
    await _pump(tester, browser);

    expect(find.text('…/workspace/project'), findsOneWidget);
    expect(find.text('README.md'), findsOneWidget);
    expect(find.text('main.dart'), findsNothing, reason: '未展开目录不加载子项');

    await tester.tap(find.text('src'));
    await tester.pumpAndSettle();
    expect(find.text('main.dart'), findsOneWidget);
    expect(browser.listCalls, 2);

    await tester.tap(find.text('src'));
    await tester.pumpAndSettle();
    expect(find.text('main.dart'), findsNothing);

    await tester.tap(find.text('README.md'));
    await tester.pumpAndSettle();
    expect(find.textContaining('只读预览'), findsOneWidget);
    expect(find.textContaining('# Z-mo'), findsOneWidget);
  });

  testWidgets('空工作区有明确空态', (WidgetTester tester) async {
    await _pump(tester, FakeWorkspaceBrowser());
    expect(find.byKey(const Key('workspace-empty')), findsOneWidget);
    expect(find.text('工作区还没有文件'), findsOneWidget);
  });

  testWidgets('加载失败可重试', (WidgetTester tester) async {
    final FakeWorkspaceBrowser browser = FakeWorkspaceBrowser(failRoot: true);
    await _pump(tester, browser);
    expect(find.byKey(const Key('workspace-error')), findsOneWidget);
    browser.failRoot = false;
    await tester.tap(find.byKey(const Key('workspace-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-empty')), findsOneWidget);
  });

  testWidgets('二进制文件显示占位而不是乱码', (WidgetTester tester) async {
    final FakeWorkspaceBrowser browser = FakeWorkspaceBrowser(
      tree: <String, List<WorkspaceEntry>>{
        '/workspace/project': <WorkspaceEntry>[
          const WorkspaceEntry(
            name: 'logo.png',
            path: '/workspace/project/logo.png',
            isDirectory: false,
          ),
        ],
      },
      files: <String, WorkspaceFilePreview>{
        '/workspace/project/logo.png': const WorkspaceFilePreview(
          path: '/workspace/project/logo.png',
          content: '',
          offset: 0,
          bytesRead: 4096,
          totalBytes: 4096,
          truncated: false,
          isBinary: true,
        ),
      },
    );
    await _pump(tester, browser);
    await tester.tap(find.text('logo.png'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-binary')), findsOneWidget);
    expect(find.textContaining('二进制'), findsOneWidget);
  });

  testWidgets('大文本截断提示，加载更多追加内容', (WidgetTester tester) async {
    final String longText = List<String>.generate(5000, (int i) => 'line $i content').join('\n');
    final FakeWorkspaceBrowser browser = FakeWorkspaceBrowser(
      tree: <String, List<WorkspaceEntry>>{
        '/workspace/project': <WorkspaceEntry>[
          const WorkspaceEntry(
            name: 'big.txt',
            path: '/workspace/project/big.txt',
            isDirectory: false,
          ),
        ],
      },
      files: <String, WorkspaceFilePreview>{
        '/workspace/project/big.txt': WorkspaceFilePreview(
          path: '/workspace/project/big.txt',
          content: longText,
          offset: 0,
          bytesRead: longText.length,
          totalBytes: longText.length,
          truncated: false,
          isBinary: false,
        ),
      },
    );
    await _pump(tester, browser);
    await tester.tap(find.text('big.txt'));
    await tester.pumpAndSettle();

    expect(find.textContaining('line 0 content'), findsOneWidget);
    expect(find.textContaining('line 4999'), findsNothing);
    expect(find.byKey(const Key('workspace-file-more')), findsOneWidget);
    expect(find.textContaining('文件较大'), findsOneWidget);

    await tester.tap(find.byKey(const Key('workspace-file-more')));
    await tester.pumpAndSettle();
    expect(browser.readCalls, 2);
    expect(find.textContaining('line 4999'), findsOneWidget);
  });
}
