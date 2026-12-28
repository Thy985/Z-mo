import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/conversation/chat_page.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';

import '../../support/chat_fakes.dart';
import '../../support/fakes.dart';

Future<({FakeChatTransportFactory factory, LocalSessionRepository repository, ChatSession session})>
_pumpChat(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  List<ChatBlock> blocks = const <ChatBlock>[],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final MemorySessionStore store = MemorySessionStore();
  final LocalSessionRepository repository = LocalSessionRepository(store: store);
  final ChatSession session = repository.create();
  session.blocks.addAll(blocks);
  final FakeChatTransportFactory factory = FakeChatTransportFactory();
  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ChatPage(
        session: session,
        repository: repository,
        engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        transportFactory: factory,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (factory: factory, repository: repository, session: session);
}

void main() {
  testWidgets('审批卡三键：只点本会话允许，回执与所点一致', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[permissionInteraction()],
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('approval-int-1-deny')), findsOneWidget);
    expect(find.byKey(const Key('approval-int-1-allow-session')), findsOneWidget);
    expect(find.byKey(const Key('approval-int-1-allow-once')), findsOneWidget);

    await tester.tap(find.byKey(const Key('approval-int-1-allow-session')));
    await tester.pumpAndSettle();

    expect(result.factory.transport.resolved, <String>['int-1:always-1']);
    expect(find.textContaining('已处理：本会话允许'), findsOneWidget);
    expect(find.textContaining('待确认'), findsNothing);
  });

  testWidgets('引擎离开 ready 后审批 stale，三键不可点、计数归零', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      pendingInteractions: <Map<String, Object?>>[permissionInteraction()],
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('待确认 1'), findsOneWidget);

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await tester.pumpAndSettle();

    expect(find.text('已失效'), findsOneWidget);
    expect(find.textContaining('待确认'), findsNothing);
    final OutlinedButton deny = tester.widget<OutlinedButton>(
      find.byKey(const Key('approval-int-1-deny')),
    );
    expect(deny.onPressed, isNull);
    final FilledButton once = tester.widget<FilledButton>(
      find.byKey(const Key('approval-int-1-allow-once')),
    );
    expect(once.onPressed, isNull);
  });

  testWidgets('上滑后出现回到底部，点击回到底部并隐藏', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      blocks: <ChatBlock>[
        for (int i = 0; i < 24; i++)
          ChatBlock(id: 'a$i', kind: ChatBlockKind.assistant, text: '第 $i 条较长的消息内容，用来把对话撑出滚动区域。'),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-jump-bottom')), findsNothing);

    await tester.drag(find.byKey(const Key('chat-list')), const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-jump-bottom')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat-jump-bottom')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-jump-bottom')), findsNothing);
  });

  testWidgets('360 宽 1.3 字号：消息与输入区不溢出', (WidgetTester tester) async {
    await _pumpChat(
      tester,
      size: const Size(360, 780),
      textScale: 1.3,
      blocks: <ChatBlock>[
        ChatBlock(id: 'u', kind: ChatBlockKind.user, text: '把登录页的错误提示改成中文，并补充一个测试'),
        ChatBlock(
          id: 'a',
          kind: ChatBlockKind.assistant,
          text: '已更新 src/login.ts，并新增 src/login.test.ts。现在错误提示会跟随当前语言。',
        ),
      ],
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('chat-input')), findsOneWidget);
    expect(find.byKey(const Key('chat-send')), findsOneWidget);
  });
}
