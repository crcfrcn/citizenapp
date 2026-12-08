// 验证各类消息的真实状态、媒体路径及占位模型转换。 / Verify the real state, media path and place-occupying model conversion of various messages.

import 'package:chat/chat.dart';
import 'package:citizen_network/message.dart' as pb;
import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:citizen_system/sdk.dart'
    show CitizenNetwork, citizenCc58FromAccountId;
import 'package:citizen_testing/chat/runtime.dart';
import 'package:citizen_testing/database.dart';
import 'package:citizen_testing/language.dart';
import 'package:citizen_testing/sdk.dart' show testCitizenNetwork;
import 'package:citizen_wallet/history/item.dart'
    show WalletTransactionStatusBadge;
import 'package:citizen_wallet/history/page.dart' show LocalTxRecordDetailPage;
import 'package:citizen_wallet/history/store.dart'
    show LocalTxStore, WalletTransferReference;
import 'package:flutter/material.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// 验证各类消息的真实状态、媒体路径及占位模型转换。 / Verify the real state, media path and place-occupying model conversion of various messages.

const _aliceUserId = 'CN220-CTZN2-100000001-2026';
const _bobUserId = 'CN220-CTZN2-100000002-2026';
const _cipherSha256 =
    '0000000000000000000000000000000000000000000000000000000000000000';

ChatStoredMessage _stored({
  required String messageId,
  required ChatMessageKind kind,
  required String plaintext,
  String direction = 'outgoing',
  ChatMessageDeliveryState state = ChatMessageDeliveryState.sent,
}) {
  final outgoing = direction == 'outgoing';
  return ChatStoredMessage(
    messageId: messageId,
    conversationId: 'dm:alice:bob',
    direction: direction,
    senderUserId: outgoing ? _aliceUserId : _bobUserId,
    recipientUserId: outgoing ? _bobUserId : _aliceUserId,
    messageKind: kind,
    deliveryState: state,
    createdAtMillis: 1000,
    plaintext: plaintext,
  );
}

void main() {
  testWidgets('iOS 首批历史消息直接显示最近一屏', (tester) async {
    final controller = InMemoryChatController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      TestLanguageApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: Scaffold(
          body: ChatMessageListView(
            currentUserId: _aliceUserId,
            chatController: controller,
            onMessageSend: (_) async {},
            resolveUser: (id) async => User(id: id),
            composerBuilder: (_) => const SizedBox(height: 48),
            onDownloadAttachment: (_) async {},
            onMessagesChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pump();

    await controller.setMessages(
      List.generate(
        48,
        (index) => TextMessage(
          id: 'history-$index',
          authorId: _bobUserId,
          createdAt: DateTime.utc(2026, 1, 1, 0, index),
          text: '历史消息 $index',
        ),
      ),
      animated: false,
    );
    await tester.pump();

    final latest = find.byKey(const ValueKey('chat-message-row-history-47'));
    final previous = find.byKey(const ValueKey('chat-message-row-history-46'));
    expect(find.text('历史消息 47').hitTestable(), findsOneWidget);
    expect(find.text('历史消息 46').hitTestable(), findsOneWidget);
    expect(find.text('历史消息 0').hitTestable(), findsNothing);
    final fade = tester.widget<FadeTransition>(
      find.descendant(of: latest, matching: find.byType(FadeTransition)),
    );
    expect(fade.opacity.value, 1);
    final position = tester.getCenter(latest);
    expect(tester.getCenter(previous).dy, lessThan(position.dy));

    await tester.pumpAndSettle();
    expect(tester.getCenter(latest), position);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  group('聊天链上转账卡片', () {
    useIsolatedIsar();

    for (final isPayer in [true, false]) {
      testWidgets(isPayer ? '付款卡实时显示失败并打开对应记录' : '收款卡在小屏大字体下打开详情，流水到达后实时确认', (
        tester,
      ) async {
        final network = testCitizenNetwork;
        final transfer = WalletTransferReference(
          genesisHash: network.genesisHash,
          txHash: '0x${'12' * 32}',
          payerAccount: '0x${'ab' * 32}',
          recipientAccount: '0x${'cd' * 32}',
          amountFen: BigInt.from(12850),
        );
        final message = storedMessageToChatMessage(
          _stored(
            messageId: 'transfer-1',
            kind: ChatMessageKind.transfer,
            direction: isPayer ? 'outgoing' : 'incoming',
            plaintext: ChatPayloadCodec.encode(ChatContent.transfer(transfer)),
          ),
          currentUserId: _aliceUserId,
        );
        final controller = InMemoryChatController(messages: [message]);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 640);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: network,
            child: TestLanguageApp(
              home: Builder(
                builder: (context) {
                  return MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.linear(isPayer ? 1 : 2)),
                    child: Scaffold(
                      body: ChatMessageListView(
                        currentUserId: _aliceUserId,
                        chatController: controller,
                        onMessageSend: (_) async {},
                        resolveUser: (id) async => User(id: id),
                        composerBuilder: (_) => const SizedBox.shrink(),
                        onDownloadAttachment: (_) async {},
                        onMessagesChanged: () async {},
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(WalletTransactionStatusBadge), findsOneWidget);
        expect(find.text('待确认'), findsOneWidget);
        expect(find.text('128.50元'), findsOneWidget);
        expect(
          tester.getCenter(find.text('GMB')).dx,
          greaterThan(tester.getCenter(find.text('128.50元')).dx),
        );
        expect(tester.takeException(), isNull);

        if (!isPayer) {
          await tester.tap(find.text('链上转账'));
          await tester.pumpAndSettle();
          expect(find.text(transfer.txHash), findsOneWidget);
        }
        final status = isPayer
            ? LocalTxStore.statusFailed
            : LocalTxStore.statusFinalized;
        final row = wallet_store.Entry()
          ..accountId = isPayer
              ? transfer.payerAccount
              : transfer.recipientAccount
          ..entryKind = 'transfer'
          ..entrySource = isPayer ? 'local_submit' : 'sdk_finalized_event'
          ..entryState = status
          ..amountDelta = isPayer ? '0' : '12850'
          ..transferAmount = transfer.amountFen.toString()
          ..fromAddress = citizenCc58FromAccountId(
            network,
            transfer.payerAccount,
          )
          ..toAddress = citizenCc58FromAccountId(
            network,
            transfer.recipientAccount,
          )
          ..txHash = transfer.txHash
          ..blockHash = '0x${'ef' * 32}'
          ..eventIndex = isPayer ? null : 1
          ..createdAt = 1000;
        await tester.runAsync(() => LocalTxStore.upsert(row));
        final updated = isPayer
            ? find.text('失败')
            : find.byType(LocalTxRecordDetailPage);
        for (
          var attempt = 0;
          attempt < 50 && updated.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(updated, findsOneWidget);
        if (isPayer) {
          await tester.tap(find.text('链上转账'));
          await tester.pumpAndSettle();
        }
        expect(
          tester
              .widget<LocalTxRecordDetailPage>(
                find.byType(LocalTxRecordDetailPage),
              )
              .record
              .txHash,
          transfer.txHash,
        );
        if (!isPayer) {
          tester.state<NavigatorState>(find.byType(Navigator)).pop();
          await tester.pumpAndSettle();
          expect(find.text('已确认'), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      });
    }
  });
  test('待发和失败只投影消息行真实状态，不生成确认时间', () {
    for (final row in [
      (ChatMessageDeliveryState.queued, MessageStatus.sending),
      (ChatMessageDeliveryState.sending, MessageStatus.sending),
      (ChatMessageDeliveryState.failed, MessageStatus.error),
    ]) {
      final ui = storedMessageToChatMessage(
        _stored(
          messageId: 'row',
          kind: ChatMessageKind.text,
          state: row.$1,
          plaintext: ChatPayloadCodec.encode(ChatContent.text('text')),
        ),
        currentUserId: _aliceUserId,
      );
      expect(ui.status, row.$2);
      expect(ui.sentAt, isNull);
      expect(ui.deliveredAt, isNull);
    }
  });

  test(
    'text messages project actual local delivery state without inventing read receipts',
    () {
      final outgoing =
          storedMessageToChatMessage(
                mediaLimits: const TestChatMediaLimits(),
                _stored(
                  messageId: 'env-out',
                  kind: ChatMessageKind.text,
                  plaintext: ChatPayloadCodec.encode(ChatContent.text('hello')),
                ),
                currentUserId: _aliceUserId,
              )
              as TextMessage;
      expect(outgoing.text, 'hello');
      expect(outgoing.status, MessageStatus.sent);
      expect(outgoing.sentAt, isNull);
      expect(outgoing.deliveredAt, isNull);
      expect(outgoing.failedAt, isNull);
      expect(outgoing.metadata?['is_mine'], isTrue);

      final incoming =
          storedMessageToChatMessage(
                mediaLimits: const TestChatMediaLimits(),
                _stored(
                  messageId: 'env-in',
                  kind: ChatMessageKind.text,
                  direction: 'incoming',
                  state: ChatMessageDeliveryState.receivedByDevice,
                  plaintext: ChatPayloadCodec.encode(ChatContent.text('hi')),
                ),
                currentUserId: _aliceUserId,
              )
              as TextMessage;
      expect(incoming.text, 'hi');
      expect(incoming.status, isNull);
      expect(incoming.sentAt, isNull);
      expect(incoming.deliveredAt, isNull);
      expect(incoming.failedAt, isNull);
      expect(incoming.metadata?['is_mine'], isFalse);
    },
  );

  test(
    'image maps to ImageMessage with resolved local path and dimensions',
    () {
      final payload = ChatPayloadCodec.encode(
        ChatContent.media(
          kind: ChatMessageKind.image,
          attachmentId: 'att-1',
          fileName: 'p.jpg',
          mime: 'image/jpeg',
          byteSize: 2048,

          attachmentChatEpoch: 1,
          attachmentGroupId: 'attachment:CID-A:${'11' * 32}:att-1',
          attachmentWelcome: 'AQID',
          attachmentMemberIdentities: [
            'CID-A:${'11' * 32}',
            'CID-B:${'22' * 32}',
          ],
          senderIdentity: 'CID-A:${'11' * 32}',
          attachmentChunkCount: ((2048) + 1024 * 1024 - 1) ~/ (1024 * 1024),
          plainSha256: '00' * 32,
          cipherByteSize: (2048) + 512,
          cipherSha256: _cipherSha256,
          width: 800,
          height: 600,
          blurhash: 'L6',
        ),
      );
      final msg =
          storedMessageToChatMessage(
                mediaLimits: const TestChatMediaLimits(),
                _stored(
                  messageId: 'env-img',
                  kind: ChatMessageKind.image,
                  plaintext: payload,
                ),
                currentUserId: _aliceUserId,
                resolveLocalMediaPath: (c) =>
                    c.attachmentId == 'att-1' ? '/cache/p.jpg' : null,
              )
              as ImageMessage;
      expect(msg.source, '/cache/p.jpg');
      expect(msg.width, 800);
      expect(msg.height, 600);
      expect(msg.blurhash, 'L6');
      expect(msg.metadata?['message_kind'], 'image');
      expect(
        msg.metadata?['file_name'],
        'p.jpg',
      ); // 全屏查看/存相册用 / Full-screen viewing/for saving albums
      expect(msg.metadata?['attachment_control_plaintext'], payload);
    },
  );

  test(
    'image without cached bytes yields empty source for the placeholder',
    () {
      final payload = ChatPayloadCodec.encode(
        ChatContent.media(
          kind: ChatMessageKind.image,
          attachmentId: 'att-2',
          fileName: 'p.jpg',
          mime: 'image/jpeg',
          byteSize: 2048,

          attachmentChatEpoch: 1,
          attachmentGroupId: 'attachment:CID-A:${'11' * 32}:att-2',
          attachmentWelcome: 'AQID',
          attachmentMemberIdentities: [
            'CID-A:${'11' * 32}',
            'CID-B:${'22' * 32}',
          ],
          senderIdentity: 'CID-A:${'11' * 32}',
          attachmentChunkCount: ((2048) + 1024 * 1024 - 1) ~/ (1024 * 1024),
          plainSha256: '00' * 32,
          cipherByteSize: (2048) + 512,
          cipherSha256: _cipherSha256,
        ),
      );
      final msg =
          storedMessageToChatMessage(
                mediaLimits: const TestChatMediaLimits(),
                _stored(
                  messageId: 'env-img2',
                  kind: ChatMessageKind.image,
                  plaintext: payload,
                ),
                currentUserId: _aliceUserId,
                resolveLocalMediaPath: (_) => null,
              )
              as ImageMessage;
      expect(msg.source, '');
    },
  );

  test(
    'video maps to VideoMessage with dims and tap-to-save control metadata',
    () {
      final payload = ChatPayloadCodec.encode(
        ChatContent.media(
          kind: ChatMessageKind.video,
          attachmentId: 'att-v',
          fileName: 'clip.mp4',
          mime: 'video/mp4',
          byteSize: 8192,

          attachmentChatEpoch: 1,
          attachmentGroupId: 'attachment:CID-A:${'11' * 32}:att-v',
          attachmentWelcome: 'AQID',
          attachmentMemberIdentities: [
            'CID-A:${'11' * 32}',
            'CID-B:${'22' * 32}',
          ],
          senderIdentity: 'CID-A:${'11' * 32}',
          attachmentChunkCount: ((8192) + 1024 * 1024 - 1) ~/ (1024 * 1024),
          plainSha256: '00' * 32,
          cipherByteSize: (8192) + 512,
          cipherSha256: _cipherSha256,
          width: 1920,
          height: 1080,
          durationMs: 4200,
          blurhash: 'L6Pj0',
        ),
      );
      final msg =
          storedMessageToChatMessage(
                mediaLimits: const TestChatMediaLimits(),
                _stored(
                  messageId: 'env-vid',
                  kind: ChatMessageKind.video,
                  plaintext: payload,
                ),
                currentUserId: _aliceUserId,
                resolveLocalMediaPath: (_) => '/cache/clip.mp4',
              )
              as VideoMessage;
      expect(msg.name, 'clip.mp4');
      expect(msg.width, 1920);
      expect(msg.height, 1080);
      expect(msg.size, 8192);
      expect(msg.source, '/cache/clip.mp4');
      expect(msg.metadata?['message_kind'], 'video');
      // _buildVideoMessage 读这些键:blurhash 出封面占位、file_name 供播放页存相册、 / _buildVideoMessage Read these keys: blurhash out the cover place, file_name for playback page storage album,
      // 控制载荷供另存。 / Control the load for storage.
      expect(msg.metadata?['blurhash'], 'L6Pj0');
      expect(msg.metadata?['file_name'], 'clip.mp4');
      expect(msg.metadata?['attachment_control_plaintext'], payload);
    },
  );

  test('file maps to FileMessage with name/size/mime', () {
    final payload = ChatPayloadCodec.encode(
      ChatContent.media(
        kind: ChatMessageKind.file,
        attachmentId: 'att-3',
        fileName: 'doc.pdf',
        mime: 'application/pdf',
        byteSize: 4096,

        attachmentChatEpoch: 1,
        attachmentGroupId: 'attachment:CID-A:${'11' * 32}:att-3',
        attachmentWelcome: 'AQID',
        attachmentMemberIdentities: [
          'CID-A:${'11' * 32}',
          'CID-B:${'22' * 32}',
        ],
        senderIdentity: 'CID-A:${'11' * 32}',
        attachmentChunkCount: ((4096) + 1024 * 1024 - 1) ~/ (1024 * 1024),
        plainSha256: '00' * 32,
        cipherByteSize: (4096) + 512,
        cipherSha256: _cipherSha256,
      ),
    );
    final msg =
        storedMessageToChatMessage(
              mediaLimits: const TestChatMediaLimits(),
              _stored(
                messageId: 'env-file',
                kind: ChatMessageKind.file,
                plaintext: payload,
              ),
              currentUserId: _aliceUserId,
              resolveLocalMediaPath: (_) => '/cache/doc.pdf',
            )
            as FileMessage;
    expect(msg.name, 'doc.pdf');
    expect(msg.size, 4096);
    expect(msg.mimeType, 'application/pdf');
    expect(msg.source, '/cache/doc.pdf');
  });

  test('audio maps to AudioMessage with duration and local path', () {
    final payload = ChatPayloadCodec.encode(
      ChatContent.media(
        kind: ChatMessageKind.audio,
        attachmentId: 'att-audio',
        fileName: 'voice.m4a',
        mime: 'audio/mp4',
        byteSize: 2048,

        attachmentChatEpoch: 1,
        attachmentGroupId: 'attachment:CID-A:${'11' * 32}:att-audio',
        attachmentWelcome: 'AQID',
        attachmentMemberIdentities: [
          'CID-A:${'11' * 32}',
          'CID-B:${'22' * 32}',
        ],
        senderIdentity: 'CID-A:${'11' * 32}',
        attachmentChunkCount: ((2048) + 1024 * 1024 - 1) ~/ (1024 * 1024),
        plainSha256: '00' * 32,
        cipherByteSize: (2048) + 512,
        cipherSha256: _cipherSha256,
        durationMs: 9200,
      ),
    );
    final message =
        storedMessageToChatMessage(
              mediaLimits: const TestChatMediaLimits(),
              _stored(
                messageId: 'env-audio',
                kind: ChatMessageKind.audio,
                plaintext: payload,
              ),
              currentUserId: _aliceUserId,
              resolveLocalMediaPath: (_) => '/cache/voice.m4a',
            )
            as AudioMessage;
    expect(message.source, '/cache/voice.m4a');
    expect(message.duration, const Duration(milliseconds: 9200));
    expect(message.size, 2048);
    expect(message.metadata?['message_kind'], 'audio');
    expect(message.metadata?['attachment_control_plaintext'], payload);
  });

  test('sticker maps to a custom message carrying pack/sticker ids', () {
    final payload = ChatPayloadCodec.encode(
      ChatContent.sticker(packId: 'fluent3d', stickerId: 'grinning_face'),
    );
    final msg =
        storedMessageToChatMessage(
              mediaLimits: const TestChatMediaLimits(),
              _stored(
                messageId: 'env-st',
                kind: ChatMessageKind.sticker,
                plaintext: payload,
              ),
              currentUserId: _aliceUserId,
            )
            as CustomMessage;
    // 贴纸走 Message.custom,由 chat_page 的 customMessageBuilder 按 id 渲染; / The sticker goes to Message.custom, which is rendered by customMessageBuilder of chat_page by id;
    // id 只经 metadata 携带,不占正文文本。 / Id is only carried by metadata and does not occupy the body text.
    expect(msg.metadata?['pack_id'], 'fluent3d');
    expect(msg.metadata?['sticker_id'], 'grinning_face');
  });

  test('门④:声明超限的媒体渲染为拒收占位,且不解析本机路径', () {
    final payload = ChatPayloadCodec.encode(
      ChatContent.media(
        kind: ChatMessageKind.image,
        attachmentId: 'att-big',
        fileName: 'big.jpg',
        mime: 'image/jpeg',
        byteSize: _TestMediaLimitPolicy.maxBytes + 1,

        attachmentChatEpoch: 1,
        attachmentGroupId: 'attachment:CID-A:${'11' * 32}:att-big',
        attachmentWelcome: 'AQID',
        attachmentMemberIdentities: [
          'CID-A:${'11' * 32}',
          'CID-B:${'22' * 32}',
        ],
        senderIdentity: 'CID-A:${'11' * 32}',
        attachmentChunkCount:
            ((_TestMediaLimitPolicy.maxBytes + 1) + 1024 * 1024 - 1) ~/
            (1024 * 1024),
        plainSha256: '00' * 32,
        cipherByteSize: _TestMediaLimitPolicy.maxBytes + 1024,
        cipherSha256: _cipherSha256,
      ),
    );
    var resolverCalled = false;
    final msg =
        storedMessageToChatMessage(
              _stored(
                messageId: 'env-big',
                kind: ChatMessageKind.image,
                plaintext: payload,
              ),
              currentUserId: _aliceUserId,
              mediaLimits: const _TestMediaLimitPolicy(),
              resolveLocalMediaPath: (_) {
                resolverCalled = true;
                return '/cache/big.jpg';
              },
            )
            as TextMessage;
    expect(msg.metadata?['oversized'], isTrue);
    expect(msg.text, contains('已拒收'));
    // 拒收媒体不解析路径,不诱导用户去拉取。 / Refusing to receive the media does not parse the path and does not induce users to pull it.
    expect(resolverCalled, isFalse);
  });

  test('generated protobuf exposes device-scoped MLS message', () {
    final message = pb.EncryptedMessage(
      deliveries: <pb.EncryptedDelivery>[
        pb.EncryptedDelivery(
          recipient: pb.Recipient(userId: 'user-b', deviceId: 'device-b'),
        ),
      ],
    );
    expect(message.recipientDeviceId, 'device-b');
  });
}

class _TestMediaLimitPolicy implements ChatMediaLimits {
  const _TestMediaLimitPolicy();

  static const int maxBytes = 10 * 1024 * 1024;

  @override
  int limitForKind(ChatMessageKind kind) => maxBytes;

  @override
  int limitForMime(String contentType) => maxBytes;

  @override
  bool exceedsForKind(ChatMessageKind kind, int byteSize) =>
      byteSize > maxBytes;
}
