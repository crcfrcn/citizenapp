import 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;
import 'package:citizen_chat/frame.dart' show EncryptedMessage;
import 'dart:async';
import 'dart:io';

import 'package:citizen_chat/chat.dart';
import 'package:citizen_storage/chat.dart';
import 'package:citizen_chat/frame.dart' as pb;
import 'package:citizen_system/security.dart';
import '../../storage/test/database.dart';
import 'package:citizen_wallet/history.dart' show WalletTransferReference;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_community/isar.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证最终绑定推进后旧聊天上下文失去读写能力。 / After verifying the final binding, the old chat context loses the ability to read and write.

void _registerChatStoreIdentityIsolation() {
  useIsolatedIsar();
  test('finalized 公开绑定推进代次，旧上下文不能读取或继续写入', () async {
    const first = ChatBinding(
      bindingScope:
          '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      userId: 'CID-A',

      accountId: 'account-a',
    );
    const next = ChatBinding(
      bindingScope:
          '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      userId: 'CID-A',

      accountId: 'account-b',
    );
    final a = ChatStore(), b = ChatStore.withIndependentBindingGateForTest();
    final token = await a.activateBindingFence(first);
    final current = await b.convergeFinalizedBinding(next);
    expect(current.generation, greaterThan(token.generation));
    await expectLater(a.validateBindingFenceToken(token), throwsStateError);
    await expectLater(a.captureBindingFenceToken(first), throwsStateError);
    await expectLater(
      a.captureBindingFenceToken(
        const ChatBinding(
          bindingScope:
              '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          userId: 'CID-B',

          accountId: 'account-b',
        ),
      ),
      throwsStateError,
    );

  });

  test('服务端恢复身份可继续使用登记链历史，旧写入门闩失效', () async {
    const scope = '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const prior = ChatBinding(bindingScope: scope, userId: 'CID-A',
        accountId: 'account-a');
    const recovered = ChatBinding(bindingScope: scope, userId: 'CID-A',
        accountId: 'account-b');
    final store = ChatStore();
    final old = await store.activateBindingFence(prior);
    final current = await store.convergeFinalizedBinding(recovered);
    expect(current.generation, greaterThan(old.generation));
    await expectLater(store.validateBindingFenceToken(old), throwsStateError);
    await store.validateBindingFenceToken(current);
    expect((await store.convergeFinalizedBinding(recovered)).generation, current.generation);
    await expectLater(store.convergeFinalizedBinding(const ChatBinding(
      bindingScope: '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      userId: 'CID-A', accountId: 'account-a',
    )), throwsStateError);
  });

}

// 验证聊天正文与搜索索引只保存在独立本机数据库。 / Verify that the chat body and search index are only saved in an independent native database.

void _registerChatStoreSystemProtection() {
  useIsolatedIsar();
  test('ChatIsar 本文和搜索索引只保存于独立本地数据库', () async {
    const cid = 'CID-A';
    const account =
        '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final store = ChatStore();
    final token = await store.activateBindingFence(
      const ChatBinding(
        bindingScope:
            '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        userId: cid,

        accountId: account,
      ),
    );
    final wire =
        const MlsWireMessage(
          conversationId: 'conversation',
          wireBytes: [1, 2],
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'message',
          senderUserId: cid,
          senderDeviceId: 'device',
          recipientUserId: 'CID-B',
          recipientDeviceId: 'peer',
          createdAtMillis: 1,
        );
    final payload = ChatPayloadCodec.encode(ChatContent.text('本地查询内容'));
    await store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: cid,
      currentAccountId: account,
      message: wire,
      messageBytes: wire.writeToBuffer(),
      recipientUserId: 'CID-B',
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.sent,
      plaintext: payload,
    );
    final row = await ChatIsar.instance.read(
      (isar) =>
          isar.chatMessageEntitys.getByOwnerUserIdMessageId(cid, 'message'),
    );
    expect(row!.payloadJson, payload);
    expect(row.searchTokens, contains('查询'));
    expect(
      (await store.searchMessages(
        ownerUserId: cid,
        currentAccountId: account,
        keyword: '查询',
      )).single.messageId,
      'message',
    );
    expect(wire.openmlsCiphertext, [1, 2]);
  });
}

// 验证聊天路径保护失败及越界或链接目录拒绝。 / Verification chat path protection failure and cross-boundary or link directory rejection.

void _registerSystemProtectedStorage() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('citizenapp/chat/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test('系统保护失败不返回可用聊天路径', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'data_storage_unavailable'),
    );
    await expectLater(
      SystemProtectedStorage.prepareChatDataDirectory(),
      throwsA(isA<PlatformException>()),
    );
  });
  test('SDK所属路径之外和链接子目录均拒绝', () async {
    final temporary = await Directory.systemTemp.createTemp('chat_policy_');
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    final child = await Directory('${root.path}/child').create();
    await SystemProtectedStorage.verifyChatDirectory(child);
    await expectLater(
      SystemProtectedStorage.verifyChatDirectory(root.parent),
      throwsStateError,
    );
    await Link('${root.path}/link').create(child.path);
    await expectLater(
      SystemProtectedStorage.verifyChatDirectory(
        Directory('${root.path}/link'),
      ),
      throwsStateError,
    );
  });
  test('聊天根和数据库校验各走原生限定范围', () async {
    final root = Directory.systemTemp.resolveSymbolicLinksSync();
    final scopes = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'prepareDataStorage');
      scopes.add(call.arguments['scope'] as String);
      return root;
    });
    expect((await SystemProtectedStorage.chatDataDirectory()).path, root);
    await SystemProtectedStorage.verifyChatDirectory(
      Directory(root), verifyTree: false,
    );
    await SystemProtectedStorage.verifyChatDatabase();
    expect(scopes, ['root', 'root', 'database']);
  });
}

void _runStorageProtection() {
  group(
    "storage/chat_store_identity_isolation_test",
    _registerChatStoreIdentityIsolation,
  );
  group(
    "storage/chat_store_system_protection_test",
    _registerChatStoreSystemProtection,
  );
  group(
    "storage/system_protected_storage_test",
    _registerSystemProtectedStorage,
  );
}

// 验证聊天设备路由缓存的创建、读取和替换。 / Verify the creation, reading and replacement of the chat device route cache.


const _ownerUserIdStorageRoute = 'CN220-CTZN2-100000001-2026';
const _peerUserId = 'CN220-CTZN2-100000002-2026';
const _accountId =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const _binding = ChatBinding(
  bindingScope:
      '0x4242424242424242424242424242424242424242424242424242424242424242',
  userId: _ownerUserIdStorageRoute,

  accountId: _accountId,
);

void _runStorageRoute() {
  useIsolatedChatIsar();

  test('Chat route cache creates, reads, and replaces route records', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_binding);

    await store.upsertRouteRecord(
      _ownerUserIdStorageRoute,
      const ChatRouteRecord(
        peerUserId: _peerUserId,
        routeDisplayName: 'Bob',
        deviceId: 'bob-phone',
        safetyNumber: '12 34',
        nearbyPeerHint: 'bob-nearby',
        note: 'first',
      ),
      bindingToken: bindingToken,
    );

    final created = await store.getRouteRecord(
      _ownerUserIdStorageRoute,
      _peerUserId,
    );
    expect(created, isNotNull);
    expect(created!.routeDisplayName, 'Bob');
    expect(created.nearbyPeerHint, 'bob-nearby');

    await store.upsertRouteRecord(
      _ownerUserIdStorageRoute,
      ChatRouteRecord(
        peerUserId: _peerUserId,
        routeDisplayName: 'Bob New',
        deviceId: created.deviceId,
        safetyNumber: created.safetyNumber,
        nearbyPeerHint: created.nearbyPeerHint,
        createdAtMillis: created.createdAtMillis,
      ),
      bindingToken: bindingToken,
    );

    final routes = await store.readRouteRecords(_ownerUserIdStorageRoute);
    expect(routes, hasLength(1));
    expect(routes.single.routeDisplayName, 'Bob New');
    expect(routes.single.createdAtMillis, created.createdAtMillis);
    expect(
      routes.single.updatedAtMillis,
      greaterThanOrEqualTo(created.updatedAtMillis ?? 0),
    );
  });
}

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证损坏或类型冲突消息被逐条隔离而不影响有效历史。 / Verify that damaged or type conflict messages are isolated one by one without affecting the valid history.

void _registerHistoryDisplay() {
  // 中文注释：统一构造已落盘的接收消息，确保各场景只改变待验证的载荷或消息类型。 / Chinese annotation: Uniformly construct the received messages that have been dropped to ensure that each scenario only changes the load or message type to be verified.
  ChatStoredMessage message({
    required String messageId,
    required ChatMessageKind messageKind,
    required String plaintext,
  }) => ChatStoredMessage(
    messageId: messageId,
    conversationId: 'conv-display',
    direction: 'incoming',
    senderUserId: 'sender-user',
    recipientUserId: 'owner-user',
    messageKind: messageKind,
    deliveryState: ChatMessageDeliveryState.receivedByDevice,
    createdAtMillis: 1,
    plaintext: plaintext,
  );

  // 中文注释：历史记录中单条损坏消息不能导致同一批其余有效消息从聊天窗口消失。 / Chinese annotation: A single damaged message in the history cannot cause the remaining valid messages of the same batch to disappear from the chat window.
  test('单条畸形载荷只被隔离，其余严格载荷继续显示', () {
    final validA = message(
      messageId: 'valid-a',
      messageKind: ChatMessageKind.text,
      plaintext: ChatPayloadCodec.encode(ChatContent.text('第一条')),
    );
    final malformed = message(
      messageId: 'malformed',
      messageKind: ChatMessageKind.text,
      plaintext: '不是目标聊天 JSON',
    );
    final validB = message(
      messageId: 'valid-b',
      messageKind: ChatMessageKind.text,
      plaintext: ChatPayloadCodec.encode(ChatContent.text('第二条')),
    );

    final batch = filterChatMessagesForDisplay([validA, malformed, validB]);

    expect(batch.messages.map((item) => item.messageId), [
      'valid-a',
      'valid-b',
    ]);
    expect(batch.integrityFailureCount, 1);
  });

  // 中文注释：落盘类型与加密载荷解码后的类型冲突时，必须按完整性失败处理而不是错误渲染。 / Chinese annotation: When the disk type conflicts with the type after the encryption load is decoded, it must be treated as integrity failure instead of error rendering.
  test('记录类型与载荷类型不一致时严格隔离', () {
    final mismatch = message(
      messageId: 'kind-mismatch',
      messageKind: ChatMessageKind.image,
      plaintext: ChatPayloadCodec.encode(ChatContent.text('正文')),
    );

    final batch = filterChatMessagesForDisplay([
      mismatch,
    ], initialIntegrityFailureCount: 1);

    expect(batch.messages, isEmpty);
    expect(batch.integrityFailureCount, 2);
  });
}

// 验证聊天集合结构、可靠队列、置顶、路由事务及重复投递。 / Verify the chat collection structure, reliable queue, pinned, routing transactions and repeated delivery.

/// user ID 是消息、MLS 名册和待投递路由的唯一身份键；当前账户和公开版本用于操作围栏。 / User ID is the unique identity key for messages, MLS rosters and routes to be delivered; the current account and public version are used to operate the fence.
const _bobUserId = 'CN220-CTZN2-100000002-2026';
const _ownerUserIdStorageStore = 'CN220-CTZN2-100000001-2026';
const _aliceAccountId =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const _nextAccountId =
    '0x2222222222222222222222222222222222222222222222222222222222222222';
const _carolUserId = 'CN220-CTZN2-100000003-2026';
const _testBinding = ChatBinding(
  bindingScope:
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  userId: _ownerUserIdStorageStore,

  accountId: _aliceAccountId,
);
const _nextBinding = ChatBinding(
  bindingScope:
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  userId: _ownerUserIdStorageStore,

  accountId: _nextAccountId,
);

String _payload(String text) => ChatPayloadCodec.encode(ChatContent.text(text));

const _physicalColumns = <String, Set<String>>{
  'conversation': {
    'id',
    'owner_id',
    'account_id',
    'conversation_id',
    'peer_id',
    'conversation_title',
    'message_summary',
    'updated_at',
    'unread_count',
    'conversation_kind',
    'is_pinned',
  },
  'message': {
    'id',
    'owner_id',
    'account_id',
    'message_id',
    'conversation_id',
    'message_direction',
    'sender_id',
    'recipient_id',
    'message_kind',
    'delivery_state',
    'payload_json',
    'search_tokens',
    'message_bytes',
    'created_at',
  },
  'outbound': {
    'id',
    'owner_id',
    'message_id',
    'conversation_id',
    'recipient_id',
    'message_bytes',
    'updated_at',
  },
  'media': {
    'id',
    'owner_id',
    'attachment_id',
    'recipient_id',
    'conversation_id',
    'file_name',
    'content_type',
    'byte_size',
    'created_at',
  },
  'inbound': {
    'id',
    'owner_id',
    'message_id',
    'conversation_id',
    'message_bytes',
    'created_at',
  },
  'route': {
    'id',
    'owner_id',
    'peer_id',
    'route_name',
    'device_id',
    'safety_number',
    'nearby_hint',
    'route_note',
    'created_at',
    'updated_at',
  },
  'group': {
    'id',
    'owner_id',
    'group_id',
    'group_name',
    'creator_id',
    'group_epoch',
    'has_left',
  },
  'member': {'id', 'owner_id', 'group_id', 'member_id', 'member_role'},
  'commit': {
    'id',
    'owner_id',
    'message_id',
    'group_id',
    'message_epoch',
    'message_bytes',
    'created_at',
  },
  'fence': {
    'id',
    'owner_id',
    'account_id',
    'bind_scope',
    'fence_rev',
    'fence_state',
  },
};

void _registerStore() {
  useIsolatedChatIsar();
  test('私信拒绝终止本条队列但保留失败消息', () async {
    final store = ChatStore();
    final token = await store.activateBindingFence(_testBinding);
    final message =
        const MlsWireMessage(
          wireBytes: [1, 2],
          conversationId: 'dm:local:peer',
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'denied-message',
          senderUserId: _ownerUserIdStorageStore,
          recipientUserId: _bobUserId,
          senderDeviceId: 'sender',
          recipientDeviceId: 'receiver',
          createdAtMillis: 10,
        );
    await store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      message: message,
      messageBytes: message.writeToBuffer(),
      recipientUserId: _bobUserId,
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: _payload('拒绝测试'),
    );
    await store.markOutgoingDelivery(
      bindingToken: token,
      ownerUserId: _ownerUserIdStorageStore,
      messageId: message.messageId,
      state: ChatMessageDeliveryState.failed,
      errorMessage: 'dm_forbidden',
    );
    expect(
      await store.readQueuedMessages(
        bindingToken: token,
        ownerUserId: _ownerUserIdStorageStore,
      ),
      isEmpty,
    );
    final saved = await store.readMessages(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      conversationId: 'dm:local:peer',
    );
    expect(saved.single.deliveryState, ChatMessageDeliveryState.failed);
    expect(ChatPayloadCodec.decode(saved.single.plaintext!).text, '拒绝测试');
  });

  test('实际开库及关闭重开只使用最终聊天文件名', () async {
    final first = await ChatIsar.instance.db();
    expect(first.name, 'chat');
    expect(first.path, isNotNull);
    expect(File(first.path!).existsSync(), isTrue);
    final files = Directory(first.directory!)
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.isar'))
        .map((file) => file.uri.pathSegments.last);
    expect(files, ['chat.isar']);
    final path = first.path;
    await first.close();
    final reopened = await ChatIsar.instance.db();
    expect(reopened.name, 'chat');
    expect(reopened.path, path);
    expect(reopened.isOpen, isTrue);
    expect(File(reopened.path!).existsSync(), isTrue);
  });

  test('十集合使用规范物理名，逐收件人事实用三元自然索引', () async {
    const schemas = <CollectionSchema<dynamic>>[
      ChatConversationEntitySchema,
      ChatMessageEntitySchema,
      ChatOutboundQueueEntitySchema,
      ChatOutgoingMediaEntitySchema,
      ChatPendingInboundEntitySchema,
      ChatRouteCacheEntitySchema,
      ChatGroupEntitySchema,
      ChatGroupMemberEntitySchema,
      ChatGroupPendingCommitEntitySchema,
      ChatBindingFenceEntitySchema,
    ];
    expect(schemas.map((schema) => schema.name).toSet(), {
      'conversation',
      'message',
      'outbound',
      'media',
      'inbound',
      'route',
      'group',
      'member',
      'commit',
      'fence',
    });
    for (final schema in schemas) {
      expect(schema.idName, 'id');
      expect({
        schema.idName,
        ...schema.properties.keys,
      }, _physicalColumns[schema.name]);
    }
    expect(
      ChatOutgoingMediaEntitySchema.properties,
      isNot(contains('pending_key')),
    );
    expect(
      ChatGroupMemberEntitySchema.properties,
      isNot(contains('member_key')),
    );
    expect(ChatGroupEntitySchema.properties, isNot(contains('member_count')));
    final db = await ChatIsar.instance.db();
    await db.writeTxn(() async {
      for (final key in [
        ('owner', 'a|b', 'c'),
        ('owner', 'a', 'b|c'),
        ('other', 'a|b', 'c'),
      ]) {
        await db.chatOutgoingMediaEntitys
            .putByOwnerUserIdAttachmentIdRecipientUserId(
              ChatOutgoingMediaEntity()
                ..ownerUserId = key.$1
                ..attachmentId = key.$2
                ..recipientUserId = key.$3
                ..conversationId = 'conversation'
                ..fileName = 'file'
                ..contentType = 'application/octet-stream'
                ..byteSize = 1
                ..createdAtMillis = 1,
            );
        await db.chatGroupMemberEntitys.putByOwnerUserIdGroupIdMemberUserId(
          ChatGroupMemberEntity()
            ..ownerUserId = key.$1
            ..groupId = key.$2
            ..memberUserId = key.$3
            ..role = 'member',
        );
      }
    });
    expect(await db.chatOutgoingMediaEntitys.count(), 3);
    expect(await db.chatGroupMemberEntitys.count(), 3);
    await db.writeTxn(() async {
      expect(
        await db.chatOutgoingMediaEntitys
            .deleteByOwnerUserIdAttachmentIdRecipientUserId(
              'owner',
              'a|b',
              'c',
            ),
        isTrue,
      );
      expect(
        await db.chatGroupMemberEntitys.deleteByOwnerUserIdGroupIdMemberUserId(
          'owner',
          'a|b',
          'c',
        ),
        isTrue,
      );
    });
    expect(await db.chatOutgoingMediaEntitys.count(), 2);
    expect(await db.chatGroupMemberEntitys.count(), 2);
    expect(
      await db.chatOutgoingMediaEntitys
          .getByOwnerUserIdAttachmentIdRecipientUserId('owner', 'a', 'b|c'),
      isNotNull,
    );
    expect(
      await db.chatGroupMemberEntitys.getByOwnerUserIdGroupIdMemberUserId(
        'other',
        'a|b',
        'c',
      ),
      isNotNull,
    );
  });

  test('Isar store persists outgoing, pending, and incoming Chat records', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);
    final message =
        const MlsWireMessage(
          wireBytes: [0x68, 0x69],
          conversationId: 'conv-store',
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'env-store',
          senderUserId: _ownerUserIdStorageStore,
          recipientUserId: _bobUserId,
          senderDeviceId: 'alice-phone',
          recipientDeviceId: 'recipient-phone',
          createdAtMillis: 10,
        );

    await store.saveOutgoingMessage(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      message: message,
      messageBytes: message.writeToBuffer(),
      recipientUserId: _bobUserId,
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: _payload('hi'),
    );
    await store.setConversationPinned(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      conversationId: 'conv-store',
      isPinned: true,
    );
    await store.markOutgoingDelivery(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      messageId: 'env-store',
      state: ChatMessageDeliveryState.sent,
    );

    final outgoing = await store.readMessages(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      conversationId: 'conv-store',
    );
    expect(outgoing.single.deliveryState, ChatMessageDeliveryState.sent);
    expect(ChatPayloadCodec.decode(outgoing.single.plaintext!).text, 'hi');
    // sent 表示App聊天服务已持久保存密文，本机可靠重试副本立即收口。 / Sent means that the App chat service has persistently saved the text, and the local machine can reliably retry the copy immediately.
    expect(await store.outboundQueueCount(_ownerUserIdStorageStore), 0);

    await store.savePendingInbound(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      message: message,
      messageBytes: message.writeToBuffer(),
    );
    expect(await store.pendingInboundCount(_ownerUserIdStorageStore), 1);

    final pending = await store.readPendingInbound(
      _ownerUserIdStorageStore,
      'conv-store',
      bindingToken: bindingToken,
    );
    expect(pending.single.messageId, 'env-store');
    expect(await store.pendingInboundCount(_ownerUserIdStorageStore), 1);
    await store.acknowledgePendingInbound(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      messageIds: ['env-store'],
    );
    expect(await store.pendingInboundCount(_ownerUserIdStorageStore), 0);

    final incomingMessage = message.deepCopy()
      ..messageId = 'env-store-incoming'
      ..senderUserId = _bobUserId
      ..deliveries.single.recipient.userId = _ownerUserIdStorageStore;

    await store.saveIncomingMessage(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      message: incomingMessage,
      messageBytes: incomingMessage.writeToBuffer(),
      messageKind: ChatMessageKind.text,
      plaintext: _payload('hi back'),
    );
    // 同一 Message 可同时经 WSS 与七天邮箱到达；第二次只 ACK，未读不能累加。 / The same Message can be reached through WSS and the seven-day mailbox at the same time; the second time is only ACK, and the unread cannot be accumulated.
    await store.saveIncomingMessage(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      message: incomingMessage,
      messageBytes: incomingMessage.writeToBuffer(),
      messageKind: ChatMessageKind.text,
      plaintext: _payload('hi back'),
    );
    final conversations = await store.readConversationPreviews(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
    );
    expect(conversations.single.unreadCount, 1);
    expect(conversations.single.lastMessage, 'hi back');
    expect(conversations.single.isPinned, isTrue);

    // 当前窗口只清除已展示时间点以内的未读数，保证稍后到达的新消息不会被误标已读。 / The current window only clears the unread number within the displayed time point to ensure that new messages arriving later will not be mistakenly marked as read.
    await store.markConversationRead(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      conversationId: 'conv-store',
      readThroughMillis: 10,
    );
    expect(
      (await store.readConversationPreviews(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
      )).single.unreadCount,
      0,
    );
  });

  test('删除提交后真实 Isar 订阅重建会话，只保留新消息和其附件', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);
    const conversationId = 'conv-reopen';
    final sender = '$_bobUserId:${'b' * 64}';
    final receiver = '$_ownerUserIdStorageStore:${'a' * 64}';
    final events = StreamIterator<void>(
      store.watchConversationChanges(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
      ),
    );
    addTearDown(events.cancel);
    const timeout = Duration(seconds: 3);
    expect(await events.moveNext().timeout(timeout), isTrue);

    Future<void> receive(String messageId, String attachmentId) async {
      final members = [sender, receiver]..sort();
      final content = ChatContent.media(
        kind: ChatMessageKind.file,
        attachmentId: attachmentId,
        fileName: '$attachmentId.bin',
        mime: 'application/octet-stream',
        byteSize: 1,
        attachmentChatEpoch: 1,
        attachmentGroupId: 'attachment:$sender:$attachmentId',
        attachmentWelcome: 'AQ',
        attachmentMemberIdentities: members,
        senderIdentity: sender,
        attachmentChunkCount: 1,
        plainSha256: 'a' * 64,
        cipherByteSize: 2,
        cipherSha256: 'b' * 64,
      );
      final message =
          const MlsWireMessage(
            wireBytes: [1, 2],
            conversationId: conversationId,
            messageKind: MlsMessageKind.application,
          ).toEncryptedMessage(
            messageId: messageId,
            senderUserId: _bobUserId,
            recipientUserId: _ownerUserIdStorageStore,
            senderDeviceId: 'sender',
            recipientDeviceId: 'receiver',
            createdAtMillis: 10,
          );
      await store.saveIncomingMessage(
        bindingToken: bindingToken,
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
        message: message,
        messageBytes: message.writeToBuffer(),
        messageKind: content.kind,
        plaintext: ChatPayloadCodec.encode(content),
      );
    }

    Future<bool> hasAttachment(String id, {String? messageId}) =>
        store.hasIncomingAttachment(
          bindingToken: bindingToken,
          conversationId: conversationId,
          attachmentId: id,
          messageKind: ChatMessageKind.file,
          messageId: messageId,
        );

    var changed = events.moveNext();
    await receive('before-delete', 'old-file');
    expect(await changed.timeout(timeout), isTrue);
    expect(await hasAttachment('old-file', messageId: 'before-delete'), isTrue);
    expect(await hasAttachment('old-file'), isTrue);

    changed = events.moveNext();
    await store.deleteConversation(
      _ownerUserIdStorageStore,
      conversationId,
      bindingToken: bindingToken,
    );
    expect(await changed.timeout(timeout), isTrue);
    expect(
      await hasAttachment('old-file', messageId: 'before-delete'),
      isFalse,
    );
    expect(await hasAttachment('old-file'), isFalse);
    expect(
      await store.readConversationPreviews(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
      ),
      isEmpty,
    );

    changed = events.moveNext();
    await receive('after-delete', 'new-file');
    expect(await changed.timeout(timeout), isTrue);
    expect(await hasAttachment('new-file', messageId: 'after-delete'), isTrue);
    expect(
      await hasAttachment('new-file', messageId: 'before-delete'),
      isFalse,
    );
    expect(await hasAttachment('old-file', messageId: 'after-delete'), isFalse);
    final previews = await store.readConversationPreviews(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
    );
    expect(previews.single.conversationId, conversationId);
    expect(previews.single.unreadCount, 1);
    final records = await store.readMessages(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      conversationId: conversationId,
    );
    expect(records.single.messageId, 'after-delete');
  });

  test('置顶持久化、分组内按消息时间排序、取消置顶及绑定隔离', () async {
    final store = ChatStore();
    await store.activateBindingFence(_testBinding);
    await ChatIsar.instance.writeTxn((isar) async {
      for (var i = 1; i <= 3; i++) {
        await isar.chatConversationEntitys.put(
          ChatConversationEntity()
            ..ownerUserId = _ownerUserIdStorageStore
            ..accountId = _aliceAccountId
            ..conversationId = 'pin-$i'
            ..peerUserId = _bobUserId
            ..lastMessageSummary = '消息$i'
            ..updatedAtMillis = i
            ..unreadCount = i,
        );
      }
      await isar.chatConversationEntitys.put(
        ChatConversationEntity()
          ..ownerUserId = _carolUserId
          ..accountId = _aliceAccountId
          ..conversationId = 'pin-1'
          ..peerUserId = _bobUserId
          ..lastMessageSummary = '其他身份'
          ..updatedAtMillis = 1
          ..unreadCount = 0,
      );
    });
    Future<List<ChatConversationPreview>> previews() =>
        store.readConversationPreviews(
          ownerUserId: _ownerUserIdStorageStore,
          currentAccountId: _aliceAccountId,
        );
    expect((await previews()).map((p) => p.conversationId), [
      'pin-3',
      'pin-2',
      'pin-1',
    ]);
    for (final id in ['pin-1', 'pin-2']) {
      await store.setConversationPinned(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
        conversationId: id,
        isPinned: true,
      );
    }
    await (await ChatIsar.instance.db()).close();
    final pinned = await previews();
    expect(pinned.map((p) => p.conversationId), ['pin-2', 'pin-1', 'pin-3']);
    expect(pinned.first.unreadCount, 2);
    expect(pinned.first.lastUpdatedAt.millisecondsSinceEpoch, 2);
    final other = await ChatIsar.instance.read(
      (isar) => isar.chatConversationEntitys.getByOwnerUserIdConversationId(
        _carolUserId,
        'pin-1',
      ),
    );
    expect(other!.isPinned, isFalse);
    await expectLater(
      store.setConversationPinned(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _nextAccountId,
        conversationId: 'pin-1',
        isPinned: false,
      ),
      throwsStateError,
    );
    for (final id in ['pin-1', 'pin-2']) {
      await store.setConversationPinned(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
        conversationId: id,
        isPinned: false,
      );
    }
    expect((await previews()).map((p) => p.conversationId), [
      'pin-3',
      'pin-2',
      'pin-1',
    ]);
  });

  test('群存储直接保留冻结设备路由、摘要和索引，坏路由整笔回滚', () async {
    final store = ChatStore();
    final token = await store.activateBindingFence(_testBinding);
    const groupId = 'grp:owner:routes';
    await store.upsertGroupShell(
      bindingToken: token,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      groupId: groupId,
      groupName: '测试群',
      creatorUserId: _ownerUserIdStorageStore,
      epoch: 1,
    );
    // 消息时间晚于新建群会话，旧消息不得覆盖较新的摘要规则仍保持。 / The message time is later than the new group session, and the old message cannot overwrite the newer summary rules.
    final createdAtMillis = DateTime.now().millisecondsSinceEpoch + 1;
    const wire = MlsWireMessage(
      wireBytes: [1, 2, 3],
      conversationId: groupId,
      messageKind: MlsMessageKind.application,
    );
    final messages = [
      for (final device in ['phone', 'tablet'])
        wire.toEncryptedMessage(
          messageId: 'delivery-$device',
          senderUserId: _ownerUserIdStorageStore,
          senderDeviceId: 'owner-phone',
          recipientUserId: _bobUserId,
          recipientDeviceId: device,
          createdAtMillis: createdAtMillis,
        ),
    ];
    Future<void> save(
      String id,
      List<EncryptedMessage> deliveries,
      String payload,
    ) => store.saveOutgoingGroupMessage(
      bindingToken: token,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      groupId: groupId,
      senderUserId: _ownerUserIdStorageStore,
      logicalMessageId: id,
      messageKind: ChatMessageKind.text,
      payload: payload,
      createdAtMillis: createdAtMillis,
      messages: deliveries,
    );
    final payload = _payload('Hello 群消息');
    await save('logical', messages, payload);
    final queued = await store.readQueuedMessages(
      bindingToken: token,
      ownerUserId: _ownerUserIdStorageStore,
      conversationId: groupId,
    );
    expect(queued.map((m) => m.recipientUserId), [_bobUserId, _bobUserId]);
    final decoded = queued.map(
      (m) => EncryptedMessage.fromBuffer(m.messageBytes),
    );
    expect(decoded.map((m) => m.recipientDeviceId).toSet(), {
      'phone',
      'tablet',
    });
    expect(
      queued.map((m) => m.messageBytes),
      messages.map((m) => m.writeToBuffer()),
    );
    expect(
      (await store.readConversationPreviews(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
      )).single.lastMessage,
      'Hello 群消息',
    );
    expect(
      await store.searchMessages(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
        keyword: 'hello',
      ),
      hasLength(1),
    );
    final bad = messages.first.deepCopy()
      ..messageId = 'bad-delivery'
      ..deliveries.single.recipient.userId = '';
    await expectLater(save('bad-route', [bad], payload), throwsStateError);
    await expectLater(
      save('bad-payload', messages, 'invalid'),
      throwsFormatException,
    );
    expect(await store.outboundQueueCount(_ownerUserIdStorageStore), 2);
    expect(
      await store.readMessages(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
        conversationId: groupId,
      ),
      hasLength(1),
    );
  });

  test('队列与待投递媒体动作读取拒绝 fence generation 推进前的旧 token', () async {
    final store = ChatStore();
    final oldToken = await store.activateBindingFence(_testBinding);
    final message =
        const MlsWireMessage(
          wireBytes: [0x68, 0x69],
          conversationId: 'conv-stale-action',
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'env-stale-action',
          senderUserId: _ownerUserIdStorageStore,
          recipientUserId: _bobUserId,
          senderDeviceId: 'alice-phone',
          recipientDeviceId: 'recipient-phone',
          createdAtMillis: 10,
        );
    await store.saveOutgoingMessage(
      bindingToken: oldToken,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      message: message,
      messageBytes: message.writeToBuffer(),
      recipientUserId: _bobUserId,
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: _payload('stale action'),
    );
    await store.recordOutgoingMedia(
      bindingToken: oldToken,
      ownerUserId: _ownerUserIdStorageStore,
      attachmentId: 'att-stale-action',
      recipientUserId: _bobUserId,
      conversationId: 'conv-stale-action',
      fileName: 'stale.bin',
      contentType: 'application/octet-stream',
      byteSize: 3,
    );
    expect(
      await store.readQueuedMessages(
        bindingToken: oldToken,
        ownerUserId: _ownerUserIdStorageStore,
      ),
      hasLength(1),
    );
    expect(
      await store.readPendingOutgoingMedia(
        bindingToken: oldToken,
        ownerUserId: _ownerUserIdStorageStore,
      ),
      hasLength(1),
    );

    await store.convergeFinalizedBinding(_nextBinding);

    await expectLater(
      store.readQueuedMessages(
        bindingToken: oldToken,
        ownerUserId: _ownerUserIdStorageStore,
      ),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.readPendingOutgoingMedia(
        bindingToken: oldToken,
        ownerUserId: _ownerUserIdStorageStore,
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('出站重试按 message 创建时间排序，Welcome 始终先于 Application', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);
    pb.EncryptedMessage message({
      required String id,
      required int createdAt,
      required MlsMessageKind kind,
    }) =>
        MlsWireMessage(
          wireBytes: <int>[createdAt],
          conversationId: 'conv-order',
          messageKind: kind,
        ).toEncryptedMessage(
          messageId: id,
          senderUserId: _ownerUserIdStorageStore,
          recipientUserId: _bobUserId,
          senderDeviceId: 'alice-phone',
          recipientDeviceId: 'recipient-phone',
          createdAtMillis: createdAt,
        );
    final application = message(
      id: 'env-application',
      createdAt: 11,
      kind: MlsMessageKind.application,
    );
    final welcome = message(
      id: 'env-welcome',
      createdAt: 10,
      kind: MlsMessageKind.welcome,
    );
    // 故意反序写入，读取仍必须按 MLS 创建顺序返回。 / Deliberately reverse-order writing, the reading must still be returned in the order of MLS creation.
    for (final item in <pb.EncryptedMessage>[application, welcome]) {
      await store.queueOutgoingMessage(
        bindingToken: bindingToken,
        ownerUserId: _ownerUserIdStorageStore,
        message: item,
        messageBytes: item.writeToBuffer(),
        recipientUserId: _bobUserId,
      );
    }

    final queued = await store.readQueuedMessages(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
    );
    expect(queued.map((item) => item.messageId), <String>[
      'env-welcome',
      'env-application',
    ]);
  });

  test('聊天窗口只按当前 conversationId 索引读取待发送队列', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);

    Future<void> queue(String conversationId, String messageId) async {
      final message =
          MlsWireMessage(
            wireBytes: const <int>[1],
            conversationId: conversationId,
            messageKind: MlsMessageKind.application,
          ).toEncryptedMessage(
            messageId: messageId,
            senderUserId: _ownerUserIdStorageStore,
            recipientUserId: _bobUserId,
            senderDeviceId: 'alice-phone',
            recipientDeviceId: 'recipient-phone',
            createdAtMillis: 10,
          );
      await store.queueOutgoingMessage(
        bindingToken: bindingToken,
        ownerUserId: _ownerUserIdStorageStore,
        message: message,
        messageBytes: message.writeToBuffer(),
        recipientUserId: _bobUserId,
      );
    }

    await queue('conv-current', 'env-current');
    await queue('conv-unrelated', 'env-unrelated');

    final current = await store.readQueuedMessages(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      conversationId: 'conv-current',
    );
    expect(current.map((item) => item.messageId), <String>['env-current']);
  });

  test('同一笔转账在待加密和正式消息阶段都只保留一张卡', () async {
    final store = ChatStore();
    final token = await store.activateBindingFence(_testBinding);
    const conversation = 'conv-transfer';
    final reference = WalletTransferReference(
      genesisHash: '0x${'aa' * 32}',
      txHash: '0x${'bb' * 32}',
      payerAccount: '0x${'cc' * 32}',
      recipientAccount: '0x${'dd' * 32}',
      amountFen: BigInt.from(12850),
    );
    final payload = ChatPayloadCodec.encode(ChatContent.transfer(reference));
    Future<void> queue(String id) => store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      localMessageId: id,
      conversationId: conversation,
      recipientUserId: _bobUserId,
      messageKind: ChatMessageKind.transfer,
      payload: payload,
      createdAtMillis: 10,
    );
    Future<List<ChatStoredMessage>> read() => store.readMessages(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      conversationId: conversation,
    );

    await queue('pending:transfer-first');
    await Future.wait([queue('pending:repeat-a'), queue('pending:repeat-b')]);
    expect((await read()).single.messageId, 'pending:transfer-first');

    final encrypted =
        const MlsWireMessage(
          wireBytes: [1],
          conversationId: conversation,
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'encrypted-transfer',
          senderUserId: _ownerUserIdStorageStore,
          recipientUserId: _bobUserId,
          senderDeviceId: 'alice-phone',
          recipientDeviceId: 'recipient-phone',
          createdAtMillis: 10,
        );
    await store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      message: encrypted,
      messageBytes: encrypted.writeToBuffer(),
      recipientUserId: _bobUserId,
      messageKind: ChatMessageKind.transfer,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: payload,
      pendingLocalMessageId: 'pending:transfer-first',
    );
    await queue('pending:repeat-after-encryption');
    expect((await read()).single.messageId, 'encrypted-transfer');
  });

  test(
    'Isar store deletes one local conversation without touching others',
    () async {
      final store = ChatStore();
      final bindingToken = await store.activateBindingFence(_testBinding);
      final targetMessage =
          const MlsWireMessage(
            wireBytes: [0x01],
            conversationId: 'conv-delete',
            messageKind: MlsMessageKind.application,
          ).toEncryptedMessage(
            messageId: 'env-delete',
            senderUserId: _ownerUserIdStorageStore,
            recipientUserId: _bobUserId,
            senderDeviceId: 'alice-phone',
            recipientDeviceId: 'recipient-phone',
            createdAtMillis: 10,
          );
      final keptMessage =
          const MlsWireMessage(
            wireBytes: [0x02],
            conversationId: 'conv-keep',
            messageKind: MlsMessageKind.application,
          ).toEncryptedMessage(
            messageId: 'env-keep',
            senderUserId: _ownerUserIdStorageStore,
            recipientUserId: _carolUserId,
            senderDeviceId: 'alice-phone',
            recipientDeviceId: 'recipient-phone',
            createdAtMillis: 20,
          );

      await store.saveOutgoingMessage(
        bindingToken: bindingToken,
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
        message: targetMessage,
        messageBytes: targetMessage.writeToBuffer(),
        recipientUserId: _bobUserId,
        messageKind: ChatMessageKind.text,
        deliveryState: ChatMessageDeliveryState.queued,
        plaintext: _payload('delete me'),
      );
      await store.savePendingInbound(
        bindingToken: bindingToken,
        ownerUserId: _ownerUserIdStorageStore,
        message: targetMessage,
        messageBytes: targetMessage.writeToBuffer(),
      );
      await store.saveOutgoingMessage(
        bindingToken: bindingToken,
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
        message: keptMessage,
        messageBytes: keptMessage.writeToBuffer(),
        recipientUserId: _carolUserId,
        messageKind: ChatMessageKind.text,
        deliveryState: ChatMessageDeliveryState.sent,
        plaintext: _payload('keep me'),
      );

      expect(await store.outboundQueueCount(_ownerUserIdStorageStore), 2);
      expect(await store.pendingInboundCount(_ownerUserIdStorageStore), 1);

      await store.deleteConversation(
        _ownerUserIdStorageStore,
        'conv-delete',
        bindingToken: bindingToken,
      );

      expect(
        await store.readMessages(
          ownerUserId: _ownerUserIdStorageStore,
          currentAccountId: _aliceAccountId,
          conversationId: 'conv-delete',
        ),
        isEmpty,
      );
      expect(await store.pendingInboundCount(_ownerUserIdStorageStore), 0);
      expect(await store.outboundQueueCount(_ownerUserIdStorageStore), 1);

      final conversations = await store.readConversationPreviews(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
      );
      expect(conversations.single.conversationId, 'conv-keep');
      expect(
        ChatPayloadCodec.decode(
          (await store.readMessages(
            ownerUserId: _ownerUserIdStorageStore,
            currentAccountId: _aliceAccountId,
            conversationId: 'conv-keep',
          )).single.plaintext!,
        ).text,
        'keep me',
      );
    },
  );

  test('附件控制投递事实:登记 / 按对端读 / 删 / 会话删连带清理', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);
    await store.recordOutgoingMedia(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      attachmentId: 'att-1',
      recipientUserId: _bobUserId,
      conversationId: 'conv-a',
      fileName: 'p.jpg',
      contentType: 'image/jpeg',
      byteSize: 100,
    );
    await store.recordOutgoingMedia(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      attachmentId: 'att-2',
      recipientUserId: _carolUserId,
      conversationId: 'conv-b',
      fileName: 'v.mp4',
      contentType: 'video/mp4',
      byteSize: 200,
    );
    expect(await store.outgoingMediaCount(_ownerUserIdStorageStore), 2);

    final forBob = await store.readPendingOutgoingMedia(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      recipientUserId: _bobUserId,
    );
    expect(forBob.single.attachmentId, 'att-1');
    expect(forBob.single.fileName, 'p.jpg');
    expect(forBob.single.conversationId, 'conv-a');
    expect(forBob.single.byteSize, 100);

    await store.deleteOutgoingMedia(
      _ownerUserIdStorageStore,
      'att-1',
      _bobUserId,
      bindingToken: bindingToken,
    ); // 当前收件人的附件投递完成后删除 / Delete the attachment of the current recipient after delivery is completed.
    expect(await store.outgoingMediaCount(_ownerUserIdStorageStore), 1);

    // 删会话 conv-b 连带清理其附件投递事实，不留孤儿。 / Delete the conversation conv-b and clean up the fact of its attachment delivery, leaving no orphans.
    await store.deleteConversation(
      _ownerUserIdStorageStore,
      'conv-b',
      bindingToken: bindingToken,
    );
    expect(await store.outgoingMediaCount(_ownerUserIdStorageStore), 0);
  });

  test('群媒体:同一 attachmentId 发多成员各占一行,按成员删', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);
    for (final memberUserId in [
      'CN220-CTZN2-100000004-2026',
      'CN220-CTZN2-100000005-2026',
      'CN220-CTZN2-100000006-2026',
    ]) {
      await store.recordOutgoingMedia(
        bindingToken: bindingToken,
        ownerUserId: _ownerUserIdStorageStore,
        attachmentId: 'att-grp',
        recipientUserId: memberUserId,
        conversationId: 'grp:a:n',
        fileName: 'g.jpg',
        contentType: 'image/jpeg',
        byteSize: 100,
      );
    }
    expect(await store.outgoingMediaCount(_ownerUserIdStorageStore), 3);
    // 仅 c 完成附件投递：删 c 的行，b/d 待投递事实保留。 / Only c completes the attachment delivery: delete the line of c, and keep the fact of b/d to be delivered.
    await store.deleteOutgoingMedia(
      _ownerUserIdStorageStore,
      'att-grp',
      'CN220-CTZN2-100000005-2026',
      bindingToken: bindingToken,
    );
    expect(await store.outgoingMediaCount(_ownerUserIdStorageStore), 2);
    final forB = await store.readPendingOutgoingMedia(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      recipientUserId: 'CN220-CTZN2-100000004-2026',
    );
    expect(forB.single.attachmentId, 'att-grp');
  });

  test('clearAllForUserId 连带清理该 user ID 会话的附件投递事实', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);
    // 以出站消息建立 owner user ID 的会话行(conversationId=conv-own)。 / Establish the session line of owner user ID with outbound messages (conversationId=conv-own).
    final message =
        const MlsWireMessage(
          wireBytes: [1],
          conversationId: 'conv-own',
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'env-own',
          senderUserId: _ownerUserIdStorageStore,
          recipientUserId: _bobUserId,
          senderDeviceId: 'alice-phone',
          recipientDeviceId: 'recipient-phone',
          createdAtMillis: 1,
        );
    await store.saveOutgoingMessage(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      message: message,
      messageBytes: message.writeToBuffer(),
      recipientUserId: _bobUserId,
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: _payload('hi'),
    );
    await store.recordOutgoingMedia(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      attachmentId: 'att-own',
      recipientUserId: _bobUserId,
      conversationId: 'conv-own',
      fileName: 'p.jpg',
      contentType: 'image/jpeg',
      byteSize: 5,
    );
    await store.upsertGroupShell(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      groupId: 'group-clear',
      groupName: '待清理群',
      creatorUserId: _ownerUserIdStorageStore,
      epoch: 1,
    );
    await store.reconcileGroupRoster(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      groupId: 'group-clear',
      members: const <String, GroupMemberRole>{
        _ownerUserIdStorageStore: GroupMemberRole.admin,
        _bobUserId: GroupMemberRole.member,
      },
      epoch: 1,
    );
    await store.bufferGroupCommit(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      groupId: 'group-clear',
      messageEpoch: 2,
      message: message,
      messageBytes: message.writeToBuffer(),
    );
    expect(await store.outgoingMediaCount(_ownerUserIdStorageStore), 1);
    final before = await ChatIsar.instance.read(
      (isar) async => (
        groups: await isar.chatGroupEntitys
            .filter()
            .ownerUserIdEqualTo(_ownerUserIdStorageStore)
            .count(),
        members: await isar.chatGroupMemberEntitys
            .filter()
            .ownerUserIdEqualTo(_ownerUserIdStorageStore)
            .count(),
        commits: await isar.chatGroupPendingCommitEntitys
            .filter()
            .ownerUserIdEqualTo(_ownerUserIdStorageStore)
            .count(),
      ),
    );
    expect(before.groups, 1);
    expect(before.members, 2);
    expect(before.commits, 1);

    await store.clearAllForUserId(_ownerUserIdStorageStore);
    expect(await store.outgoingMediaCount(_ownerUserIdStorageStore), 0);
    final after = await ChatIsar.instance.read(
      (isar) async => (
        groups: await isar.chatGroupEntitys
            .filter()
            .ownerUserIdEqualTo(_ownerUserIdStorageStore)
            .count(),
        members: await isar.chatGroupMemberEntitys
            .filter()
            .ownerUserIdEqualTo(_ownerUserIdStorageStore)
            .count(),
        commits: await isar.chatGroupPendingCommitEntitys
            .filter()
            .ownerUserIdEqualTo(_ownerUserIdStorageStore)
            .count(),
      ),
    );
    expect(after.groups, 0);
    expect(after.members, 0);
    expect(after.commits, 0);
  });

  test('finalized换绑保留同用户历史并清空此前绑定的瞬时状态', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);
    final message =
        const MlsWireMessage(
          wireBytes: [0x68, 0x69],
          conversationId: 'conv-isolate',
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'env-isolate',
          senderUserId: _ownerUserIdStorageStore,
          recipientUserId: _bobUserId,
          senderDeviceId: 'alice-phone',
          recipientDeviceId: 'recipient-phone',
          createdAtMillis: 10,
        );

    await store.saveOutgoingMessage(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      message: message,
      messageBytes: message.writeToBuffer(),
      recipientUserId: _bobUserId,
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: _payload('必须保留的历史内容'),
    );
    await store.savePendingInbound(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      message: message,
      messageBytes: message.writeToBuffer(),
    );
    await store.recordOutgoingMedia(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      attachmentId: 'att-isolate',
      recipientUserId: _bobUserId,
      conversationId: 'conv-isolate',
      fileName: 'pending.bin',
      contentType: 'application/octet-stream',
      byteSize: 2,
    );
    await store.upsertRouteRecord(
      _ownerUserIdStorageStore,
      const ChatRouteRecord(
        peerUserId: _bobUserId,
        routeDisplayName: 'Bob',
        deviceId: 'bob-phone',
        safetyNumber: '123456',
      ),
      bindingToken: bindingToken,
    );
    await store.upsertGroupShell(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      groupId: 'group-isolate',
      groupName: '此前群上下文',
      creatorUserId: _ownerUserIdStorageStore,
      epoch: 1,
    );
    await store.reconcileGroupRoster(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      groupId: 'group-isolate',
      members: const <String, GroupMemberRole>{
        _ownerUserIdStorageStore: GroupMemberRole.admin,
        _bobUserId: GroupMemberRole.member,
      },
      epoch: 1,
    );
    await store.bufferGroupCommit(
      bindingToken: bindingToken,
      ownerUserId: _ownerUserIdStorageStore,
      groupId: 'group-isolate',
      messageEpoch: 2,
      message: message,
      messageBytes: message.writeToBuffer(),
    );

    // finalized公开绑定在同一事务清理旧队列并保留当前CID历史。 / The finalized public binding clears old queues and preserves history for the current CID within the same transaction.
    await store.convergeFinalizedBinding(_nextBinding);
    final nextBindingToken = await store.captureBindingFenceToken(_nextBinding);

    expect(await store.outboundQueueCount(_ownerUserIdStorageStore), 0);
    expect(await store.pendingInboundCount(_ownerUserIdStorageStore), 0);
    expect(await store.outgoingMediaCount(_ownerUserIdStorageStore), 0);
    expect(await store.readRouteRecords(_ownerUserIdStorageStore), isEmpty);
    expect(
      (await store.readGroup(_ownerUserIdStorageStore, 'group-isolate'))!.name,
      '此前群上下文',
    );
    final previews = await store.readConversationPreviews(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _nextAccountId,
    );
    expect(previews.map((p) => p.conversationId), contains('group-isolate'));
    expect(
      previews.firstWhere((p) => p.conversationId == 'group-isolate').title,
      '此前群上下文',
    );
    expect(
      await store.readGroupPendingCommit(
        _ownerUserIdStorageStore,
        'group-isolate',
        2,
        bindingToken: nextBindingToken,
        processed: {},
      ),
      isNull,
    );

    // 换绑只移除不能跨绑定续用的任务，群资料及历史继续属于同一用户，不删除同用户历史记录。 / Rebinding only removes tasks that cannot be extended across binding. Group information and history continue to belong to the same user, and the history of the same user is not deleted.
    final retained = await store.readMessages(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _nextAccountId,
      conversationId: 'conv-isolate',
    );
    expect(
      ChatPayloadCodec.decode(retained.single.plaintext!).text,
      '必须保留的历史内容',
    );
  });

  test('searchMessages 跨会话按解码摘要检索：大小写不敏感、时间倒序、limit 截断', () async {
    final store = ChatStore();
    final bindingToken = await store.activateBindingFence(_testBinding);
    const sender = _ownerUserIdStorageStore;
    const peer = _bobUserId;

    Future<void> save({
      required String messageId,
      required String conversationId,
      required int createdAtMillis,
      required String plaintext,
    }) async {
      final message =
          MlsWireMessage(
            wireBytes: const [0x68, 0x69],
            conversationId: conversationId,
            messageKind: MlsMessageKind.application,
          ).toEncryptedMessage(
            messageId: messageId,
            senderUserId: sender,
            recipientUserId: peer,
            senderDeviceId: 'alice-phone',
            recipientDeviceId: 'recipient-phone',
            createdAtMillis: createdAtMillis,
          );
      await store.saveOutgoingMessage(
        bindingToken: bindingToken,
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: _aliceAccountId,
        message: message,
        messageBytes: message.writeToBuffer(),
        recipientUserId: _bobUserId,
        messageKind: ChatMessageKind.text,
        deliveryState: ChatMessageDeliveryState.sent,
        plaintext: _payload(plaintext),
      );
    }

    await save(
      messageId: 'env-search-a',
      conversationId: 'conv-search-1',
      createdAtMillis: 10,
      plaintext: '明天开会的材料',
    );
    await save(
      messageId: 'env-search-b',
      conversationId: 'conv-search-2',
      createdAtMillis: 30,
      plaintext: 'Meeting MATERIAL ready',
    );
    await save(
      messageId: 'env-search-c',
      conversationId: 'conv-search-2',
      createdAtMillis: 20,
      plaintext: '开会通知',
    );

    // 跨会话命中并按时间倒序（conv-search-2 的 env-c 比 conv-search-1 的 env-a 新） / Cross-session hit and reverse in time order (env-c of conv-search-2 is newer than env-a of conv-search-1)
    final ordered = await store.searchMessages(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      keyword: '开会',
    );
    expect(ordered.map((item) => item.messageId).toList(), <String>[
      'env-search-c',
      'env-search-a',
    ]);

    // limit 截断保留最新的一条 / Limit truncated to keep the latest one
    final limited = await store.searchMessages(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      keyword: '开会',
      limit: 1,
    );
    expect(limited.map((item) => item.messageId).toList(), <String>[
      'env-search-c',
    ]);

    // 大小写不敏感 / Case-insensitive
    final caseInsensitive = await store.searchMessages(
      ownerUserId: _ownerUserIdStorageStore,
      currentAccountId: _aliceAccountId,
      keyword: 'material',
    );
    expect(caseInsensitive.map((item) => item.messageId).toList(), <String>[
      'env-search-b',
    ]);

    // 空关键词 / 空账户不检索；他人账户查不到本账户消息 / Empty keywords / empty accounts are not retrieved; other people's accounts cannot find this account message
    expect(
      await store.searchMessages(
        ownerUserId: _ownerUserIdStorageStore,
        currentAccountId: sender,
        keyword: '   ',
      ),
      isEmpty,
    );
    expect(
      await store.searchMessages(
        ownerUserId: '',
        currentAccountId: sender,
        keyword: '开会',
      ),
      isEmpty,
    );
    await expectLater(
      store.searchMessages(
        ownerUserId: 'CN220-CTZN2-999999999-2026',
        currentAccountId: peer,
        keyword: '开会',
      ),
      throwsStateError,
    );
  });
}

void _runStorageStore() {
  group("storage/history_display_test", _registerHistoryDisplay);
  group("storage/store_test", _registerStore);
}

void main() {
  group('storage protection', _runStorageProtection);
  group('storage route', _runStorageRoute);
  group('storage store', _runStorageStore);
}
