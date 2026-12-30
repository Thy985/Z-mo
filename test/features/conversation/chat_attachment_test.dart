import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/attachment/attachment_models.dart';
import 'package:zcode_mobile/features/conversation/chat_controller.dart';
import 'package:zcode_mobile/features/session/chat_diff.dart';
import 'package:zcode_mobile/features/session/chat_models.dart';
import 'package:zcode_mobile/features/session/session_repository.dart';
import 'package:zcode_mobile/features/session/session_store.dart';
import 'package:zcode_mobile/features/session/session_summary.dart';

import '../../support/chat_fakes.dart';
import '../../support/fakes.dart';

ChatAttachment _attachment(String id) => ChatAttachment(
  id: id,
  name: '$id.png',
  mime: 'image/png',
  sizeBytes: 2048,
  localPath: '/data/user/0/com.zcode.mobile/files/attachments/$id/$id.png',
);

Future<
  ({
    ChatController controller,
    FakeChatTransportFactory factory,
    LocalSessionRepository repository,
    MemorySessionStore store,
  })
>
_pump() async {
  final MemorySessionStore store = MemorySessionStore();
  final LocalSessionRepository repository = LocalSessionRepository(store: store);
  final ChatSession session = repository.create();
  final FakeChatTransportFactory factory = FakeChatTransportFactory();
  final ChatController controller = ChatController(
    engine: FakeEngineBridge(const EngineStatus(state: EngineState.ready)),
    repository: repository,
    session: session,
    transportFactory: factory,
  );
  await controller.initialize();
  return (controller: controller, factory: factory, repository: repository, store: store);
}

void main() {
  test('选择附件后发送：先上传再随消息发送，气泡只 1 条', () async {
    final result = await _pump();
    final ChatController controller = result.controller;
    controller.addAttachments(<ChatAttachment>[_attachment('a1'), _attachment('a2')]);
    expect(controller.pendingAttachments.length, 2);

    await controller.sendText('看下这两张图');

    expect(result.factory.transport.uploaded, <String>['a1', 'a2']);
    expect(result.factory.transport.sent, <String>['看下这两张图']);
    final List<ChatAttachment> sent = result.factory.transport.sentAttachments.single;
    expect(sent.map((ChatAttachment item) => item.remoteRef), <String>['ref-a1', 'ref-a2']);
    final List<ChatBlock> users = controller.session.blocks
        .where((ChatBlock block) => block.kind == ChatBlockKind.user)
        .toList();
    expect(users, hasLength(1));
    expect(users.single.attachments.map((ChatAttachment item) => item.name), <String>[
      'a1.png',
      'a2.png',
    ]);
    expect(controller.pendingAttachments, isEmpty);
    controller.dispose();
  });

  test('上传失败：整条不发送，附件保留 failed 可重试', () async {
    final result = await _pump();
    final ChatController controller = result.controller;
    result.factory.transport.failUpload = true;
    controller.addAttachments(<ChatAttachment>[_attachment('a1')]);
    await controller.sendText('带附件');

    expect(result.factory.transport.sent, isEmpty);
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user),
      isEmpty,
    );
    expect(controller.pendingAttachments.single.status, ChatAttachmentStatus.failed);
    expect(controller.pendingAttachments.single.error, isNotNull);
    expect(controller.session.runState, SessionRunState.failed);
    expect(controller.error, contains('附件上传失败'));

    result.factory.transport.failUpload = false;
    await controller.retryAttachment(controller.pendingAttachments.single);
    expect(controller.pendingAttachments.single.status, ChatAttachmentStatus.sent);
    expect(controller.pendingAttachments.single.remoteRef, 'ref-a1');

    // 重试成功后再次发送，走已上传 ref，不重复上传。
    await controller.sendText('带附件');
    expect(result.factory.transport.sent, <String>['带附件']);
    expect(result.factory.transport.uploaded, <String>['a1']);
    controller.dispose();
  });

  test('仅附件无文本也可发送；标题回落为附件名', () async {
    final result = await _pump();
    final ChatController controller = result.controller;
    controller.addAttachments(<ChatAttachment>[_attachment('a1')]);
    await controller.sendText('');
    expect(result.factory.transport.sent, <String>['']);
    expect(controller.session.title, 'a1.png');
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length,
      1,
    );
    controller.dispose();
  });

  test('附件持久化：只存元数据与私有路径，重开仍可读且无文件内容', () async {
    final result = await _pump();
    final ChatController controller = result.controller;
    controller.addAttachments(<ChatAttachment>[_attachment('a1')]);
    await controller.sendText('持久化');
    await controller.flushSaves();

    final Map<String, Object?> raw = jsonDecode(result.store.raw!) as Map<String, Object?>;
    final String serialized = jsonEncode(raw);
    expect(serialized, isNot(contains('dataBase64')));
    expect(serialized, isNot(contains('bytes:')));
    expect(serialized, contains('remoteRef'));
    expect(serialized, contains('localPath'));

    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    final ChatSession session = (await reopened.load(controller.session.id))!;
    final ChatBlock user = session.blocks.firstWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.user,
    );
    expect(user.attachments.single.name, 'a1.png');
    expect(user.attachments.single.sizeBytes, 2048);
    expect(user.attachments.single.mime, 'image/png');
    expect(user.attachments.single.localPath, contains('/attachments/a1/'));
    expect(user.attachments.single.remoteRef, 'ref-a1');
    controller.dispose();
  });

  test('重新发送沿用原用户气泡与已上传附件引用', () async {
    final result = await _pump();
    final ChatController controller = result.controller;
    controller.addAttachments(<ChatAttachment>[_attachment('a1')]);
    await controller.sendText('重发我');
    // 回合结束（中断），使重新发送可用。
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': turnHeaderRow('completedInterrupted')},
    ]);
    await controller.resendTurn();
    expect(result.factory.transport.sent, <String>['重发我', '重发我']);
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user).length,
      1,
    );
    expect(result.factory.transport.sentAttachments.last.single.remoteRef, 'ref-a1');
    expect(result.factory.transport.uploaded, <String>['a1'], reason: '已上传附件不重复上传');
    controller.dispose();
  });

  test('发送失败后手动重发：沿用原气泡附件引用，不重复上传', () async {
    final result = await _pump();
    final ChatController controller = result.controller;
    controller.addAttachments(<ChatAttachment>[_attachment('a1')]);
    result.factory.transport.failSend = true;
    await controller.sendText('发送失败');
    expect(controller.session.runState, SessionRunState.failed);
    ChatBlock user = controller.session.blocks.firstWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.user,
    );
    expect(user.attachments.single.remoteRef, 'ref-a1');

    result.factory.transport.failSend = false;
    await controller.sendText('发送失败');
    expect(result.factory.transport.sent, <String>['发送失败']);
    expect(result.factory.transport.sentAttachments.single.single.remoteRef, 'ref-a1');
    expect(result.factory.transport.uploaded, <String>['a1'], reason: '已上传附件不重复上传');
    user = controller.session.blocks.firstWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.user,
    );
    expect(user.attachments, hasLength(1));
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.user),
      hasLength(1),
    );
    controller.dispose();
  });

  test('超过 9 个或单文件 20MB 被拒绝', () async {
    final result = await _pump();
    final ChatController controller = result.controller;
    controller.addAttachments(<ChatAttachment>[for (int i = 0; i < 10; i++) _attachment('a$i')]);
    expect(controller.pendingAttachments.length, kMaxAttachments);
    expect(controller.error, contains('最多'));

    controller.addAttachments(<ChatAttachment>[
      ChatAttachment(
        id: 'huge',
        name: 'huge.bin',
        mime: 'application/octet-stream',
        sizeBytes: kMaxAttachmentBytes + 1,
        localPath: '/tmp/huge.bin',
      ),
    ]);
    expect(controller.pendingAttachments.any((ChatAttachment item) => item.id == 'huge'), isFalse);
    expect(controller.error, contains('20MB'));
    controller.dispose();
  });

  test('回合 fileChanges>0 时补可读 diff 块并落盘；0 时不生成', () async {
    final result = await _pump();
    final ChatController controller = result.controller;
    result.factory.transport.diffResult = const ChatDiff(
      files: <ChatDiffFile>[
        ChatDiffFile(
          path: 'lib/main.dart',
          additions: 1,
          deletions: 1,
          lines: <String>['@@ -1,1 +1,1 @@', '-old', '+new'],
        ),
      ],
      truncated: false,
    );
    final Map<String, Object?> changed = turnHeaderRow('completedSuccess')
      ..['fileChanges'] = <String, Object?>{'files': 1, 'additions': 1, 'deletions': 1};
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': changed},
    ]);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final ChatBlock diffBlock = controller.session.blocks.lastWhere(
      (ChatBlock block) => block.kind == ChatBlockKind.diff,
    );
    expect(diffBlock.diff!.files.single.path, 'lib/main.dart');
    await controller.flushSaves();

    final LocalSessionRepository reopened = LocalSessionRepository(store: result.store);
    final ChatSession persisted = (await reopened.load(controller.session.id))!;
    expect(
      persisted.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.diff),
      hasLength(1),
    );

    result.factory.transport.diffResult = null;
    final Map<String, Object?> unchanged = turnHeaderRow('completedSuccess', turnId: 'turn-2')
      ..['fileChanges'] = <String, Object?>{'files': 0};
    result.factory.emitDeltas(<Map<String, Object?>>[
      <String, Object?>{'op': 'row.upserted', 'row': unchanged},
    ]);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(
      controller.session.blocks.where((ChatBlock block) => block.kind == ChatBlockKind.diff),
      hasLength(1),
      reason: '无改动的回合不生成空 diff',
    );
    controller.dispose();
  });
}
