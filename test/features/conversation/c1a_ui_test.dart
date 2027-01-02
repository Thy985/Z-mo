import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/model/effective_model_store.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/attachment/attachment_channel.dart';
import 'package:zcode_mobile/features/attachment/attachment_models.dart';
import 'package:zcode_mobile/features/conversation/chat_page.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/byok_channel.dart';
import 'package:zcode_mobile/features/settings/model_facts.dart';

import '../../support/chat_fakes.dart';
import '../../support/fakes.dart';

class _Calls {
  int newSession = 0;
  int model = 0;
}

Future<
  ({
    FakeChatTransportFactory factory,
    LocalSessionRepository repository,
    ChatSession session,
    _Calls calls,
  })
>
_pump(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  List<ChatBlock> blocks = const <ChatBlock>[],
  void Function(ChatSession session)? prepare,
  AttachmentPicker? attachmentPicker,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final MemorySessionStore store = MemorySessionStore();
  final LocalSessionRepository repository = LocalSessionRepository(store: store);
  final ChatSession session = repository.create();
  session.blocks.addAll(blocks);
  prepare?.call(session);
  final FakeChatTransportFactory factory = FakeChatTransportFactory();
  final EffectiveModelStore modelStore = EffectiveModelStore(
    observations: repository,
    account: AuthAccountFactsSource(backend: AuthChannel()),
    registry: ByokRegistryFactsSource(channel: ByokChannel()),
  );
  addTearDown(modelStore.dispose);
  modelStore.start();
  await modelStore.refresh();
  final _Calls calls = _Calls();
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
        onOpenModel: () => calls.model += 1,
        onNewSession: () => calls.newSession += 1,
        attachmentPicker: attachmentPicker,
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
  return (factory: factory, repository: repository, session: session, calls: calls);
}

Map<String, Object?> _usageSnapshot({
  int used = 6200,
  int max = 10000,
  String phase = 'idle',
  List<Map<String, Object?>> rows = const <Map<String, Object?>>[],
  Map<String, Object?>? availability,
}) => <String, Object?>{
  'kind': 'snapshot',
  'snapshot': <String, Object?>{
    'revision': 3,
    'logEpoch': 'epoch-1',
    'rows': <String, Object?>{'window': rows},
    'control': <String, Object?>{'phase': phase},
    'usage': <String, Object?>{
      'contextWindow': <String, Object?>{'usedTokens': used, 'maxTokens': max},
      'cumulative': <String, Object?>{'inputTokens': 1200, 'outputTokens': 300},
    },
    'availability': ?availability,
    'pendingInteractions': <Map<String, Object?>>[],
  },
};

Map<String, Object?> _markerRow(
  int rowId, {
  String type = 'compact',
  String status = 'success',
  String? origin = 'manual',
  int createdAt = 1700000000000,
  int? tokensBefore,
  int? tokensAfter,
}) => <String, Object?>{
  'rowId': rowId,
  'turnId': 'turn-1',
  'kind': 'timelineMarker',
  'createdAt': createdAt,
  'createdAtSeq': 0,
  'marker': <String, Object?>{
    'type': type,
    'status': status,
    'origin': ?origin,
    'tokensBefore': ?tokensBefore,
    'tokensAfter': ?tokensAfter,
  },
};

class _FakeAttachmentPicker implements AttachmentPicker {
  _FakeAttachmentPicker(this.items);
  final List<ChatAttachment> items;
  @override
  Future<List<ChatAttachment>> pick() async => items;
  @override
  Future<void> delete(ChatAttachment attachment) async {}
  @override
  Future<void> prune(Set<String> referencedIds) async {}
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

  testWidgets('D1 反例：/ 建议面板不抢焦点、键盘不收；连续输入过滤，关闭/清空收起不丢输入', (WidgetTester tester) async {
    final result = await _pump(tester);
    final EditableText editable = tester.widget<EditableText>(
      find.descendant(of: find.byKey(const Key('chat-input')), matching: find.byType(EditableText)),
    );
    final FocusNode focus = editable.focusNode;
    // 输入 / 弹面板：焦点保持，键盘（模拟 viewInsets）不被收起。
    await tester.enterText(find.byKey(const Key('chat-input')), '/');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsOneWidget);
    expect(focus.hasFocus, isTrue, reason: '面板不得抢走输入框焦点');
    tester.view.viewInsets = const FakeViewPadding(bottom: 290);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsOneWidget, reason: '键盘弹起面板仍在');
    expect(focus.hasFocus, isTrue);

    // 锚定硬约束（390×844 档）：面板底 ≥ composer 顶 + 4，不盖 AppBar，命中分离。
    final Rect panel = tester.getRect(find.byKey(const Key('slash-panel')));
    final Rect composer = tester.getRect(find.byKey(const Key('chat-composer')));
    expect(panel.bottom, lessThanOrEqualTo(composer.top - 4), reason: '面板底不压 composer');
    expect(panel.top, greaterThanOrEqualTo(56), reason: '面板不盖 AppBar（顶栏 56dp）');
    expect(
      tester
          .getRect(find.byKey(const Key('slash-panel')))
          .contains(tester.getRect(find.byKey(const Key('chat-send'))).center),
      isFalse,
      reason: '发送键不被面板拦截',
    );
    expect(
      tester
          .getRect(find.byKey(const Key('slash-panel')))
          .contains(tester.getRect(find.byKey(const Key('chat-input'))).center),
      isFalse,
      reason: '输入框不被面板拦截',
    );

    // 连续输入过滤：/hel → /help；面板打开时字符继续进入 controller。
    await tester.enterText(find.byKey(const Key('chat-input')), '/hel');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-command-help')), findsOneWidget);
    expect(find.byKey(const Key('slash-command-new')), findsNothing);
    expect(find.textContaining('查看可用命令'), findsOneWidget);
    expect(focus.hasFocus, isTrue);

    // 点面板命令项：执行并关闭，输入框焦点仍在。
    await tester.tap(find.byKey(const Key('slash-command-help')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsNothing);
    expect(find.byKey(const Key('slash-help-panel')), findsOneWidget);
    // /help 是模态面板：打开即接管焦点属预期；建议面板阶段已验证焦点不被抢。
    expect(result.session.blocks, isEmpty);
    await tester.tap(find.byKey(const Key('slash-help-panel-close')));
    await tester.pumpAndSettle();

    // 清空输入收起面板；未知 /xx 不弹空面板。
    await tester.enterText(find.byKey(const Key('chat-input')), '/hel');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('chat-input')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsNothing);
    await tester.enterText(find.byKey(const Key('chat-input')), '/xx');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsNothing);

    // 键盘回车执行 /mode build：连续输入不被面板阻断。
    await tester.enterText(find.byKey(const Key('chat-input')), '/mode build');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsNothing, reason: '完整命令不再弹建议面板');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(result.factory.transport.switchedModes, <String>['build']);
  });

  testWidgets('用量条：≥50% 显示并点开数字面板；<50% / 无数据隐藏；≥85% 警示+压缩入口', (WidgetTester tester) async {
    final result = await _pump(tester);
    // 无 usage → 隐藏
    expect(find.byKey(const Key('context-usage')), findsNothing);
    // <50% → 隐藏
    result.factory.emit(_usageSnapshot(used: 4000, max: 10000));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-usage')), findsNothing);
    // 62% → 显示
    result.factory.emit(_usageSnapshot(used: 6200, max: 10000));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-usage')), findsOneWidget);
    expect(find.text('62%'), findsOneWidget);
    expect(tester.getSize(find.byKey(const Key('context-usage'))).height, greaterThanOrEqualTo(44));
    await tester.tap(find.byKey(const Key('context-usage')));
    await tester.pumpAndSettle();
    expect(find.text('已用 6200 / 窗口 10000'), findsOneWidget);
    expect(find.textContaining('本会话累计'), findsOneWidget);
    await tester.tap(find.byKey(const Key('context-usage-close')));
    await tester.pumpAndSettle();
    // ≥85% → danger + 压缩入口
    result.factory.emit(_usageSnapshot(used: 9000, max: 10000));
    await tester.pumpAndSettle();
    expect(find.text('90%'), findsOneWidget);
    expect(find.byKey(const Key('context-usage-compact')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('context-usage-compact'))).height,
      greaterThanOrEqualTo(44),
    );
    await tester.tap(find.byKey(const Key('context-usage-compact')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.compacts, 1);
    expect(find.byKey(const Key('compact-status')), findsOneWidget);
    expect(find.text('正在压缩上下文…'), findsOneWidget);
  });

  testWidgets('用量条：键盘弹起收起；busy 时仍显示且压缩入口不置灰（进 FIFO 排队文案）', (WidgetTester tester) async {
    final result = await _pump(tester);
    result.factory.emit(_usageSnapshot(used: 9000, max: 10000));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 290);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-usage')), findsNothing);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-usage')), findsOneWidget);

    result.factory.emit(
      _usageSnapshot(
        used: 9000,
        max: 10000,
        phase: 'running',
        rows: <Map<String, Object?>>[userRow(0, '跑测试'), assistantRow(1, '处理中')],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-usage')), findsOneWidget);
    final TextButton compact = tester.widget<TextButton>(
      find.byKey(const Key('context-usage-compact')),
    );
    expect(compact.onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('context-usage-compact')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.compacts, 1);
    // 引擎 queue 投影回报 compact 队列项 → 排队文案；stop 暂停后切暂停文案。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{'kind': 'compact', 'queueItemId': 'q1'},
            ],
            'autoDrain': true,
          },
        },
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-queued')), findsOneWidget);
    expect(find.text('排队中·不可取消：回合结束后自动压缩'), findsOneWidget);
    expect(find.byKey(const Key('compact-status')), findsNothing);
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{'kind': 'compact', 'queueItemId': 'q1'},
            ],
            'autoDrain': false,
            'pauseReason': 'stopped',
          },
        },
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.text('已暂停：恢复发送后自动压缩'), findsOneWidget);
    // 队列清空 → 排队提示消失。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'state.updated',
        'patch': <String, Object?>{
          'queue': <String, Object?>{'items': <Object?>[]},
        },
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-queued')), findsNothing);
  });

  testWidgets('availability.compact=false：用量条压缩入口与 /compact 面板项灰显并给原因', (
    WidgetTester tester,
  ) async {
    final result = await _pump(tester);
    result.factory.emit(
      _usageSnapshot(
        used: 9000,
        max: 10000,
        availability: <String, Object?>{
          'compact': <String, Object?>{'allowed': false, 'reasonCode': 'guard.compact.notEnough'},
        },
      ),
    );
    await tester.pumpAndSettle();
    final TextButton compact = tester.widget<TextButton>(
      find.byKey(const Key('context-usage-compact')),
    );
    expect(compact.onPressed, isNull);

    await tester.enterText(find.byKey(const Key('chat-input')), '/');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsOneWidget);
    final InkWell compactRow = tester.widget<InkWell>(
      find.byKey(const Key('slash-command-compact')),
    );
    expect(compactRow.onTap, isNull);
    expect(find.text('消息太少，暂时不用压缩'), findsOneWidget);
  });

  testWidgets('/ 面板：输入 / 弹 5 命令（44dp 行），/hel 过滤 /help，未知不弹空面板', (WidgetTester tester) async {
    await _pump(tester);
    await tester.enterText(find.byKey(const Key('chat-input')), '/');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsOneWidget);
    expect(find.byKey(const Key('slash-list')), findsOneWidget);
    for (final String name in <String>['help', 'new', 'mode', 'model', 'compact']) {
      expect(find.byKey(Key('slash-command-$name')), findsOneWidget);
      expect(
        tester.getSize(find.byKey(Key('slash-command-$name'))).height,
        greaterThanOrEqualTo(44),
      );
    }
    // 面板为非模态浮层：关闭键收起，不重置焦点。
    await tester.tap(find.byKey(const Key('slash-panel-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsNothing);

    await tester.enterText(find.byKey(const Key('chat-input')), '/hel');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsOneWidget);
    expect(find.byKey(const Key('slash-command-help')), findsOneWidget);
    expect(find.byKey(const Key('slash-command-new')), findsNothing);
    await tester.tap(find.byKey(const Key('slash-command-help')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-help-panel')), findsOneWidget);
    expect(find.text('以下命令暂未实现'), findsOneWidget);
    expect(find.text('未实现'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('/rewind'),
      80,
      scrollable: find.descendant(
        of: find.byKey(const Key('slash-help-panel')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('/rewind'), findsOneWidget);
  });

  testWidgets('/help 本地命令表：不产生用户气泡、不发引擎', (WidgetTester tester) async {
    final result = await _pump(tester);
    await tester.enterText(find.byKey(const Key('chat-input')), '/help');
    await tester.pump();
    expect(find.byKey(const Key('slash-panel')), findsNothing);
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-help-panel')), findsOneWidget);
    expect(result.factory.transport.sent, isEmpty);
    expect(result.session.blocks, isEmpty);
  });

  testWidgets('/mode 带参直接切换（含 yolo 确认）与非法参数/活跃回合守卫', (WidgetTester tester) async {
    final result = await _pump(tester);
    await tester.enterText(find.byKey(const Key('chat-input')), '/mode build');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.switchedModes, <String>['build']);
    expect(result.session.blocks, isEmpty);

    await tester.enterText(find.byKey(const Key('chat-input')), '/mode nope');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(find.textContaining('用法：/mode'), findsOneWidget);
    expect(result.factory.transport.switchedModes, <String>['build']);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('chat-input')), '/mode yolo');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(find.text('开启完全权限？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('permission-yolo-confirm')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.switchedModes, <String>['build', 'yolo']);

    result.factory.emit(
      _usageSnapshot(
        phase: 'running',
        rows: <Map<String, Object?>>[userRow(0, '跑测试'), assistantRow(1, '处理中')],
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('chat-input')), '/mode plan');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-queue-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-mode-guard')), findsOneWidget);
    expect(result.factory.transport.switchedModes, <String>['build', 'yolo']);
  });

  testWidgets('/model 复用模型弹层；/new 无草稿直接新会话、有草稿先确认且保留草稿', (WidgetTester tester) async {
    final result = await _pump(tester);
    await tester.enterText(find.byKey(const Key('chat-input')), '/model');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(result.calls.model, 1);
    expect(result.session.blocks, isEmpty);

    // 无草稿 /new：直接触发
    await tester.enterText(find.byKey(const Key('chat-input')), '/new');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(result.calls.newSession, 1);

    // 有草稿 /new：先确认，取消保留；确认后触发并保留草稿
    await tester.enterText(find.byKey(const Key('chat-input')), '/new');
    await tester.pump();
    result.session.draft = '未发草稿';
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(find.textContaining('会保留为草稿'), findsOneWidget);
    await tester.tap(find.byKey(const Key('slash-new-cancel')));
    await tester.pumpAndSettle();
    expect(result.calls.newSession, 1);
    expect(result.session.draft, '未发草稿');

    await tester.enterText(find.byKey(const Key('chat-input')), '/new');
    await tester.pump();
    result.session.draft = '未发草稿';
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('slash-new-confirm')));
    await tester.pumpAndSettle();
    expect(result.calls.newSession, 2);
    expect(result.session.draft, '未发草稿');
    expect(result.session.blocks, isEmpty);
  });

  testWidgets('/compact idle 发引擎并渲染 timelineMarker 分隔行（展开看触发方式/时间，不持久化）', (
    WidgetTester tester,
  ) async {
    final result = await _pump(tester);
    result.factory.emitSnapshot(rows: <Map<String, Object?>>[userRow(0, '你好')], phase: 'idle');
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('chat-input')), '/compact');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.compacts, 1);
    expect(find.byKey(const Key('compact-status')), findsOneWidget);
    expect(result.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length, 1);

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.appended', 'row': _markerRow(7)},
    ]);
    await tester.pumpAndSettle();
    expect(find.text('上下文已压缩'), findsOneWidget);
    expect(find.byKey(const Key('timeline-marker-7')), findsOneWidget);
    expect(find.text('上下文已压缩（此前内容已摘要）'), findsOneWidget);
    expect(find.byKey(const Key('timeline-marker-detail-7')), findsNothing);
    await tester.tap(find.byKey(const Key('timeline-marker-7')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('timeline-marker-detail-7')), findsOneWidget);
    expect(find.textContaining('触发方式：手动'), findsOneWidget);
    // 不持久化：blocks 不含 marker
    expect(result.session.blocks.length, 1);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-status')), findsNothing);
  });

  testWidgets('timelineMarker 展开行：tokens 显示「压缩前 x → 压缩后 y」（中性标注，不做节省断言）', (
    WidgetTester tester,
  ) async {
    final result = await _pump(tester);
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': _markerRow(
          21,
          status: 'success',
          origin: 'manual',
          tokensBefore: 2940,
          tokensAfter: 5556,
        ),
      },
    ]);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('timeline-marker-21')));
    await tester.pumpAndSettle();
    expect(find.textContaining('压缩前 2940 → 压缩后 5556'), findsOneWidget);
    expect(find.textContaining('节省'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动压缩：提示 2s 消失、marker 可渲染、无开关；失败给错误条+重试；cancelled/origin 缺失边界', (
    WidgetTester tester,
  ) async {
    final result = await _pump(tester);
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': _markerRow(11, status: 'success', origin: 'auto'),
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-auto')), findsOneWidget);
    expect(find.text('已自动压缩上下文'), findsOneWidget);
    expect(find.byKey(const Key('timeline-marker-11')), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-auto')), findsNothing);

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': _markerRow(12, status: 'failed', origin: 'manual'),
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-error')), findsOneWidget);
    expect(find.text('上下文压缩失败'), findsOneWidget);
    expect(find.byKey(const Key('compact-retry')), findsOneWidget);
    await tester.tap(find.byKey(const Key('compact-retry')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.compacts, 1);

    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{
        'op': 'row.appended',
        'row': _markerRow(13, status: 'cancelled', origin: null),
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('timeline-marker-13')), findsOneWidget);
    await tester.tap(find.byKey(const Key('timeline-marker-13')));
    await tester.pumpAndSettle();
    expect(find.textContaining('触发方式'), findsNothing);
    expect(find.byKey(const Key('timeline-marker-detail-13')), findsOneWidget);
  });

  testWidgets('360×640@1.3 + 键盘 290：面板不被裁切，标题/关闭键/命令行可见可点，坐标分离', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(tester, size: const Size(360, 640), textScale: 1.3, settle: true);
    final EditableText editable = tester.widget<EditableText>(
      find.descendant(of: find.byKey(const Key('chat-input')), matching: find.byType(EditableText)),
    );
    await tester.enterText(find.byKey(const Key('chat-input')), '/');
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 290);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-panel')), findsOneWidget, reason: '键盘弹起面板仍弹');
    expect(editable.focusNode.hasFocus, isTrue, reason: '焦点不被抢');

    final Rect panel = tester.getRect(find.byKey(const Key('slash-panel')));
    final Rect composer = tester.getRect(find.byKey(const Key('chat-composer')));
    expect(panel.bottom, lessThanOrEqualTo(composer.top - 4), reason: '面板底不压 composer');
    expect(panel.top, greaterThanOrEqualTo(56), reason: '面板不盖 AppBar（不裁切）');
    // 标题/关闭键可见可点（此前被裁切的回归点）。
    final Rect closeBtn = tester.getRect(find.byKey(const Key('slash-panel-close')));
    expect(panel.contains(closeBtn.center), isTrue, reason: '关闭键在面板内可见可点');
    expect(find.text('命令'), findsOneWidget);
    // 命令行在面板内且可滚动到达（compact 行可能需滚动）。
    final Rect helpRow = tester.getRect(find.byKey(const Key('slash-command-help')));
    expect(panel.contains(helpRow.center), isTrue);
    await tester.scrollUntilVisible(
      find.byKey(const Key('slash-command-compact')),
      40,
      scrollable: find.descendant(
        of: find.byKey(const Key('slash-panel')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.byKey(const Key('slash-command-compact')), findsOneWidget);
    // 命中分离。
    expect(panel.contains(tester.getRect(find.byKey(const Key('chat-send'))).center), isFalse);
    expect(panel.contains(tester.getRect(find.byKey(const Key('chat-input'))).center), isFalse);
    expect(tester.takeException(), isNull);
  });
  testWidgets('未知 /xx 按普通文本发送+轻提示；路径与多行不误判、不提示', (WidgetTester tester) async {
    final result = await _pump(tester);
    await tester.enterText(find.byKey(const Key('chat-input')), '/xx');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.sent, <String>['/xx']);
    expect(find.byKey(const Key('slash-unknown-hint')), findsOneWidget);
    expect(find.text('未知命令，已作为普通消息发送'), findsOneWidget);
    expect(result.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length, 1);
    result.factory.emitSnapshot(rows: <Map<String, Object?>>[], phase: 'idle');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('chat-input')), '/data/app.log');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.sent.last, '/data/app.log');
    expect(find.byKey(const Key('slash-unknown-hint')), findsNothing);
    result.factory.emitSnapshot(rows: <Map<String, Object?>>[], phase: 'idle');
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('chat-input')), '/help\n第二行');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(result.factory.transport.sent.last, '/help\n第二行');
    expect(find.byKey(const Key('slash-unknown-hint')), findsNothing);
    expect(find.byKey(const Key('slash-attach-hint')), findsNothing);
  });

  testWidgets('带附件时 / 命令禁用：按普通文本带附件发送 + 轻提示', (WidgetTester tester) async {
    final result = await _pump(
      tester,
      attachmentPicker: _FakeAttachmentPicker(<ChatAttachment>[
        const ChatAttachment(
          id: 'a1',
          name: 'note.txt',
          mime: 'text/plain',
          sizeBytes: 10,
          localPath: '/data/files/a1/note.txt',
        ),
      ]),
    );
    await tester.tap(find.byKey(const Key('attachment-pick')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attachment-sheet-file')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('chat-input')), '/help');
    await tester.pump();
    expect(find.byKey(const Key('slash-panel')), findsNothing);
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slash-attach-hint')), findsOneWidget);
    expect(find.text('命令不支持附件'), findsOneWidget);
    expect(result.factory.transport.sent.last, '/help');
    expect(result.factory.transport.sentAttachments.last, isNotEmpty);
    expect(result.session.blocks.where((ChatBlock b) => b.kind == ChatBlockKind.user).length, 1);
  });

  testWidgets('360×640@1.3 键盘弹起：用量条收起、composer ≤110dp、消息区 ≥1/3 屏', (WidgetTester tester) async {
    final result = await _pump(
      tester,
      size: const Size(360, 640),
      textScale: 1.3,
      blocks: <ChatBlock>[
        for (int i = 0; i < 12; i++)
          ChatBlock(id: 'a$i', kind: ChatBlockKind.assistant, text: '第 $i 条消息内容，用来撑开消息区域。'),
      ],
    );
    result.factory.emit(_usageSnapshot(used: 9000, max: 10000));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 290);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-usage')), findsNothing);
    expect(tester.getSize(find.byKey(const Key('chat-composer'))).height, lessThanOrEqualTo(110));
    expect(
      tester.getSize(find.byKey(const Key('chat-list'))).height,
      greaterThanOrEqualTo(640 / 3),
    );
    expect(tester.takeException(), isNull);
  });
}
