import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/model/effective_model_store.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/conversation/chat_page.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/settings/model_facts.dart';

import '../../support/chat_fakes.dart';
import '../../support/fakes.dart';

Future<({FakeChatTransportFactory factory, LocalSessionRepository repository, ChatSession session})>
_pumpChat(WidgetTester tester, {Size size = const Size(390, 844), double textScale = 1}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final MemorySessionStore store = MemorySessionStore();
  final LocalSessionRepository repository = LocalSessionRepository(store: store);
  final ChatSession session = repository.create();
  final FakeChatTransportFactory factory = FakeChatTransportFactory();
  final EffectiveModelStore modelStore = EffectiveModelStore(
    observations: repository,
    account: AuthAccountFactsSource(backend: null),
    registry: ByokRegistryFactsSource(channel: null),
  );
  addTearDown(modelStore.dispose);
  modelStore.start();
  await modelStore.refresh();
  await tester.pumpWidget(
    MaterialApp(
      theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: Brightness.light),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ChatPage(
        key: UniqueKey(),
        session: session,
        repository: repository,
        engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
        transportFactory: factory,
        modelStore: modelStore,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (factory: factory, repository: repository, session: session);
}

void main() {
  const MethodChannel defaultAuth = MethodChannel('zmo/auth');
  const MethodChannel defaultByok = MethodChannel('zmo/byok');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      defaultAuth,
      (MethodCall call) async => <String, Object?>{'state': 'idle'},
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      defaultByok,
      (MethodCall call) async => <String, Object?>{'configured': false},
    );
  });

  tearDown(() {
    for (final MethodChannel channel in <MethodChannel>[defaultAuth, defaultByok]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    }
  });

  testWidgets('运行中显示排队发送入口：入队显示 chip，取消后清空', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '跑测试'), assistantRow(1, '正在处理')],
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-stop')), findsOneWidget);
    expect(find.byKey(const Key('chat-queue-send')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('chat-input')), '排队文本');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-queue-send')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-queued-turn')), findsOneWidget);
    expect(find.text('排队中：排队文本'), findsOneWidget);
    expect(result.factory.transport.sent, isEmpty, reason: '运行中排队不立即发送');

    final Finder cancel = find.byKey(const Key('chat-queue-cancel'));
    expect(tester.getSize(cancel).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(cancel).height, greaterThanOrEqualTo(44));
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-queued-turn')), findsNothing);
    expect(find.byKey(const Key('chat-input')), findsOneWidget);
  });

  testWidgets('360 宽 1.3 字号：运行中排队态输入区不溢出', (WidgetTester tester) async {
    final result = await _pumpChat(tester, size: const Size(360, 780), textScale: 1.3);
    result.factory.emitSnapshot(
      rows: <Map<String, Object?>>[userRow(0, '把登录页的错误提示改成中文'), assistantRow(1, '正在处理中，请稍候。')],
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('chat-input')), '排队一条比较长的消息文本');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-queue-send')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('chat-queued-turn')), findsOneWidget);
    expect(find.byKey(const Key('chat-stop')), findsOneWidget);
    expect(find.byKey(const Key('chat-queue-send')), findsOneWidget);
  });

  testWidgets('长按标题重命名：空标题禁用，提交后标题与 titleLocked 落盘', (WidgetTester tester) async {
    final result = await _pumpChat(tester);
    await tester.longPress(find.byKey(const Key('chat-title')));
    await tester.pumpAndSettle();
    expect(find.text('重命名会话'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('session-rename-input')), '   ');
    await tester.pump();
    final FilledButton save = tester.widget<FilledButton>(
      find.byKey(const Key('session-rename-confirm')),
    );
    expect(save.onPressed, isNull);

    await tester.enterText(find.byKey(const Key('session-rename-input')), '手改标题');
    await tester.pump();
    await tester.tap(find.byKey(const Key('session-rename-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('手改标题'), findsOneWidget);
    final ChatSession? persisted = await result.repository.load(result.session.id);
    expect(persisted, isNotNull);
    expect(persisted!.title, '手改标题');
    expect(persisted.titleLocked, isTrue);
  });
}
