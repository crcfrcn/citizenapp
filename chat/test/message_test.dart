import 'package:citizen_chat/frame.dart' show EncryptedMessage;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:citizen_chat/chat.dart';
import 'package:citizen_chat/content.dart' as protocol;
import 'package:citizen_chat/frame.dart' as pb;
import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:citizen_system/sdk.dart'
    show CitizenNetwork, citizenCc58FromAccountId;
import 'package:citizen_system/theme.dart' show AppLayout, AppTheme;
import './runtime.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../system/test/sdk.dart' show testCitizenNetwork;
import 'package:citizen_wallet/history.dart'
    show
        LocalTxRecordDetailPage,
        LocalTxStore,
        WalletTransactionStatusBadge,
        WalletTransferReference;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';
import 'package:flutter_chat_ui/flutter_chat_ui.dart' show SimpleTextMessage;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证媒体描述的精确大小、设备成员和规范线格式边界。 / Verify the exact size, device members and standard line format boundaries of the media description.

void _registerMediaContent() {
  final sender = 'CID-A:${'11' * 32}';
  final receiver = 'CID-B:${'22' * 32}';

  // 所有协议边界使用合成公开描述；不生成应用钥或读取设备秘密。 / All protocol boundaries use synthetic public descriptions; do not generate application keys or read device secrets.
  MediaContent content({
    MediaContentKind kind = MediaContentKind.file,
    int byteSize = 1024,
    int? cipherByteSize,
    String attachmentId = 'attachment-1',
    String? groupId,
    List<int> welcome = const [1, 2, 3],
    List<String>? members,
    String? senderIdentity,
    int? chunkCount,
    int epoch = 1,
    List<int>? plainHash,
    List<int>? cipherHash,
  }) => MediaContent(
    kind: kind,
    attachmentId: attachmentId,
    fileName: kind == MediaContentKind.video ? 'clip.mp4' : 'document.bin',
    mime: kind == MediaContentKind.video
        ? 'video/mp4'
        : 'application/octet-stream',
    byteSize: byteSize,
    durationMs: kind == MediaContentKind.video ? 3000 : null,
    attachmentChatEpoch: epoch,
    attachmentGroupId:
        groupId ?? 'attachment:${senderIdentity ?? sender}:$attachmentId',
    attachmentWelcome: welcome,
    attachmentMemberIdentities: members ?? [sender, receiver],
    senderIdentity: senderIdentity ?? sender,
    attachmentChunkCount:
        chunkCount ?? (byteSize + 1024 * 1024 - 1) ~/ (1024 * 1024),
    plainSha256: plainHash ?? List<int>.filled(32, 7),
    cipherByteSize: cipherByteSize ?? byteSize + 36,
    cipherSha256: cipherHash ?? List<int>.filled(32, 9),
  );

  test('唯一公开入口保留媒体入站类型和原内容合同', () {
    final incoming = DirectAttachmentInbound(
      conversationId: 'conversation-a',
      content: content(),
    );
    final decoded = MediaContentCodec.decode(
      MediaContentCodec.encode(incoming.content),
    );
    expect(incoming.conversationId, 'conversation-a');
    expect(decoded.attachmentId, incoming.content.attachmentId);
    expect(
      decoded.attachmentMemberIdentities,
      incoming.content.attachmentMemberIdentities,
    );
  });

  test('媒体合同保留超过四GiB的准确大小及MLS公开描述', () {
    const clearSize = 5 * 1024 * 1024 * 1024;
    final decoded = MediaContentCodec.decode(
      MediaContentCodec.encode(
        content(byteSize: clearSize, cipherByteSize: clearSize + 81920),
      ),
    );
    expect(decoded.byteSize, clearSize);
    expect(decoded.cipherByteSize, clearSize + 81920);
    expect(decoded.attachmentWelcome, [1, 2, 3]);
    expect(decoded.attachmentMemberIdentities, [sender, receiver]);
    expect(decoded.senderIdentity, sender);
    expect(decoded.plainSha256, List<int>.filled(32, 7));
  });

  test('未知外层字段、已禁用数字tag及非规范编码全部拒绝', () {
    final valid = MediaContentCodec.encode(content());
    expect(
      () => MediaContentCodec.decode([...valid, 0xa0, 0x01, 0x01]),
      throwsFormatException,
    );
    final unknown = protocol.MediaPayload.fromBuffer(valid);
    unknown.file.mergeFromBuffer([0x4a, 0x01, 0x00]);
    expect(
      () => MediaContentCodec.decode(unknown.writeToBuffer()),
      throwsFormatException,
    );
    // 外层file字段号18的冗长varint编码具有相同语义，仍不允许第二种线格式。 / The long varint encoding of the outer file field number 18 has the same semantics, but the second line format is still not allowed.
    expect(
      () => MediaContentCodec.decode([0x92, 0x81, 0x00, ...valid.sublist(2)]),
      throwsFormatException,
    );
  });

  test('Welcome、块数、epoch和开销上下界', () {
    final atLimit = content(
      welcome: List<int>.filled(48 * 1024, 1),
      epoch: 9007199254740991,
      cipherByteSize: 1024 + 4096,
    );
    expect(
      MediaContentCodec.decode(
        MediaContentCodec.encode(atLimit),
      ).attachmentWelcome.length,
      48 * 1024,
    );
    for (final invalid in [
      content(welcome: []),
      content(welcome: List<int>.filled(48 * 1024 + 1, 1)),
      content(welcome: [256]),
      content(plainHash: List<int>.filled(31, 1)),
      content(cipherHash: List<int>.filled(32, -1)),
      content(byteSize: 0),
      content(cipherByteSize: 1024),
      content(cipherByteSize: 1024 + 4097),
      content(chunkCount: 0),
      content(chunkCount: 2),
      content(byteSize: 0x100000000 * 1024 * 1024, chunkCount: 0x100000000),
      content(epoch: -1),
      content(epoch: 9007199254740992),
    ]) {
      expect(() => MediaContentCodec.encode(invalid), throwsFormatException);
    }
  });

  test('组、实际发送设备和闭集成员不能伪造或使用另一种排序', () {
    for (final invalid in [
      content(attachmentId: ''),
      content(attachmentId: 'x' * 129),
      content(groupId: 'ordinary-chat'),
      content(members: [sender]),
      content(members: [sender, sender]),
      content(members: [receiver, sender]),
      content(members: [sender, 'CID-B:${'AA' * 32}']),
      content(senderIdentity: 'CID-C:${'33' * 32}'),
      content(
        senderIdentity: '${'x' * 256}:${'11' * 32}',
        members: ['${'x' * 256}:${'11' * 32}', 'y:${'22' * 32}'],
      ),
    ]) {
      expect(() => MediaContentCodec.encode(invalid), throwsFormatException);
    }
    final large = [
      sender,
      receiver,
      for (var i = 0; i < 1987; i++)
        'CID-C:${i.toRadixString(16).padLeft(64, '0')}',
    ]..sort();
    expect(
      () => MediaContentCodec.encode(content(members: large)),
      throwsFormatException,
    );
    large.add('CID-D:${'44' * 32}');
    large.sort();
    expect(
      () => MediaContentCodec.encode(content(members: large)),
      throwsFormatException,
    );
  });

  test('媒体展示类型约束保留', () {
    expect(
      () => MediaContentCodec.encode(content(kind: MediaContentKind.audio)),
      throwsFormatException,
    );
    expect(
      MediaContentCodec.decode(
        MediaContentCodec.encode(content(kind: MediaContentKind.video)),
      ).durationMs,
      3000,
    );
  });
}

// 验证基础内容Protobuf严格往返和同会话密码学串行执行。 / Verify the strict round-trip and serial execution of the basic content of Protobuf and the same session cryptography.

void _registerMessageContentContract() {
  group('第一类消息协议', () {
    test('文字、emoji、贴纸均通过唯一 protobuf 往返', () {
      final contents = <BasicContent>[
        BasicContent.text('hello'),
        BasicContent.textInput('😀'),
        BasicContent.sticker(packId: 'fluent3d', stickerId: 'hello_1'),
      ];
      final decoded = contents
          .map(
            (content) =>
                BasicContentCodec.decode(BasicContentCodec.encode(content)),
          )
          .toList(growable: false);
      expect(decoded.map((item) => item.kind), <BasicContentKind>[
        BasicContentKind.text,
        BasicContentKind.emoji,
        BasicContentKind.sticker,
      ]);
    });

    test('未知字段、空内容和超限内容全部失败关闭', () {
      final valid = BasicContentCodec.encode(BasicContent.text('x'));
      expect(
        () => BasicContentCodec.decode(<int>[...valid, 0x20, 0x01]),
        throwsFormatException,
      );
      expect(
        () => BasicContentCodec.encode(BasicContent.text('')),
        throwsFormatException,
      );
      expect(
        () => BasicContentCodec.encode(
          BasicContent.text('x' * (BasicContentCodec.maxTextBytes + 1)),
        ),
        throwsFormatException,
      );
    });
  });

  test('同一会话严格串行，不同任务不会越过前序密码学操作', () async {
    final serial = SerialExecutor();
    final gate = Completer<void>();
    final order = <int>[];
    final first = serial.run('conversation', () async {
      order.add(1);
      await gate.future;
      order.add(2);
    });
    final second = serial.run('conversation', () async => order.add(3));
    await Future<void>.delayed(Duration.zero);
    expect(order, <int>[1]);
    gate.complete();
    await Future.wait<void>(<Future<void>>[first, second]);
    expect(order, <int>[1, 2, 3]);
  });
}

// 验证文本、表情、贴纸及媒体载荷分派和非法描述拒绝。 / Verify text, emojis, stickers and media load distribution and illegal description rejection.

void _registerPayload() {
  test('text content round-trips through the 公民聊天 codec', () {
    final encoded = ChatPayloadCodec.encode(ChatContent.text('你好'));
    final wire = BasicContentCodec.decode(_decodeWireBytes(encoded));
    expect(wire.kind, BasicContentKind.text);
    expect(wire.value, '你好');
    final decoded = ChatPayloadCodec.decode(encoded);
    expect(decoded.kind, ChatMessageKind.text);
    expect(decoded.text, '你好');
    expect(decoded.summary, '你好');
  });

  test('pure emoji uses the dedicated 公民聊天 emoji branch', () {
    final encoded = ChatPayloadCodec.encode(ChatContent.text('😀'));
    final wire = BasicContentCodec.decode(_decodeWireBytes(encoded));
    expect(wire.kind, BasicContentKind.emoji);
    expect(ChatPayloadCodec.decode(encoded).text, '😀');
  });

  test('all four media kinds use the 公民聊天 protobuf descriptor', () {
    final basic = _decodeWireBytes(ChatPayloadCodec.encode(ChatContent.text('你好')));
    final cases =
        <ChatMessageKind, ({String name, String mime, int? duration})>{
          ChatMessageKind.image: (
            name: 'IMG.jpg',
            mime: 'image/jpeg',
            duration: null,
          ),
          ChatMessageKind.video: (
            name: 'clip.mp4',
            mime: 'video/mp4',
            duration: 4200,
          ),
          ChatMessageKind.file: (
            name: 'doc.pdf',
            mime: 'application/pdf',
            duration: null,
          ),
          ChatMessageKind.audio: (
            name: 'voice.m4a',
            mime: 'audio/mp4',
            duration: 12500,
          ),
        };
    for (final entry in cases.entries) {
      final visual =
          entry.key == ChatMessageKind.image ||
          entry.key == ChatMessageKind.video;
      final encoded = ChatPayloadCodec.encode(
        ChatContent.media(
          kind: entry.key,
          attachmentId: 'att-1',
          fileName: entry.value.name,
          mime: entry.value.mime,
          byteSize: 2048,
          width: visual ? 1080 : null,
          height: visual ? 1920 : null,
          durationMs: entry.value.duration,
          blurhash: visual ? 'L6Pj0' : null,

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
          cipherByteSize: 2084,
          cipherSha256:
              '0000000000000000000000000000000000000000000000000000000000000000',
        ),
      );
      final wire = MediaContentCodec.decode(_decodeWireBytes(encoded));
      expect(wire.attachmentId, 'att-1');
      final decoded = ChatPayloadCodec.decode(encoded);
      expect(decoded.kind, entry.key);
      expect(decoded.isMedia, isTrue);
      expect(decoded.fileName, entry.value.name);
      expect(decoded.mime, entry.value.mime);
      expect(decoded.byteSize, 2048);
      expect(decoded.durationMs, entry.value.duration);
      expect(decoded.cipherByteSize, 2084);
      final media = _decodeWireBytes(encoded);
      for (final mixed in [[...basic, ...media], [...media, ...basic]]) {
        final malformed = base64UrlEncode(mixed).replaceAll('=', '');
        expect(() => ChatPayloadCodec.decode(malformed), throwsFormatException);
      }
    }
  });

  test('媒体非法描述与非协议JSON拒绝', () {
    expect(
      () => ChatPayloadCodec.encode(
        ChatContent.media(
          kind: ChatMessageKind.audio,
          attachmentId: 'voice-1',
          fileName: 'voice.m4a',
          mime: 'video/mp4',
          byteSize: 1,
          durationMs: 1000,

          attachmentChatEpoch: 1,
          attachmentGroupId: 'attachment:CID-A:${'11' * 32}:voice-1',
          attachmentWelcome: 'AQID',
          attachmentMemberIdentities: [
            'CID-A:${'11' * 32}',
            'CID-B:${'22' * 32}',
          ],
          senderIdentity: 'CID-A:${'11' * 32}',
          attachmentChunkCount: ((1) + 1024 * 1024 - 1) ~/ (1024 * 1024),
          plainSha256: '00' * 32,
          cipherByteSize: 21,
          cipherSha256:
              '1111111111111111111111111111111111111111111111111111111111111111',
        ),
      ),
      throwsFormatException,
    );
    for (final raw in const <String>[
      '',
      'not json {{{',
      '{"kind":"text","text":"x"}',
      '{"kind":"image","attachment_id":"a"}',
    ]) {
      expect(() => ChatPayloadCodec.decode(raw), throwsFormatException);
    }
  });

  test('sticker carries only ids and JSON-looking text remains text', () {
    final sticker = ChatPayloadCodec.decode(
      ChatPayloadCodec.encode(
        ChatContent.sticker(packId: 'fluent3d', stickerId: 'grinning_face'),
      ),
    );
    expect(sticker.kind, ChatMessageKind.sticker);
    expect(sticker.packId, 'fluent3d');
    expect(sticker.stickerId, 'grinning_face');
    expect(sticker.summary, '[贴纸]');
    expect(sticker.isMedia, isFalse);

    const jsonyText = '{"type":"unknown_chat_attachment","file_name":"x"}';
    final text = ChatPayloadCodec.decode(
      ChatPayloadCodec.encode(ChatContent.text(jsonyText)),
    );
    expect(text.kind, ChatMessageKind.text);
    expect(text.text, jsonyText);
  });

  test('media summaries are typed placeholders', () {
    String summaryOf(ChatContent content) =>
        ChatPayloadCodec.decode(ChatPayloadCodec.encode(content)).summary;
    ChatContent media(
      ChatMessageKind kind,
      String name,
      String mime, {
      int? durationMs,
    }) => ChatContent.media(
      kind: kind,
      attachmentId: 'a',
      fileName: name,
      mime: mime,
      byteSize: 1,
      durationMs: durationMs,

      attachmentChatEpoch: 1,
      attachmentGroupId: 'attachment:CID-A:${'11' * 32}:a',
      attachmentWelcome: 'AQID',
      attachmentMemberIdentities: ['CID-A:${'11' * 32}', 'CID-B:${'22' * 32}'],
      senderIdentity: 'CID-A:${'11' * 32}',
      attachmentChunkCount: ((1) + 1024 * 1024 - 1) ~/ (1024 * 1024),
      plainSha256: '00' * 32,
      cipherByteSize: 21,
      cipherSha256:
          '2222222222222222222222222222222222222222222222222222222222222222',
    );
    expect(
      summaryOf(media(ChatMessageKind.image, 'p.png', 'image/png')),
      '[图片]',
    );
    expect(
      summaryOf(
        media(ChatMessageKind.video, 'v.mp4', 'video/mp4', durationMs: 1000),
      ),
      '[视频]',
    );
    expect(
      summaryOf(media(ChatMessageKind.file, 'doc.pdf', 'application/pdf')),
      '[文件] doc.pdf',
    );
    expect(
      summaryOf(
        media(ChatMessageKind.audio, 'v.m4a', 'audio/mp4', durationMs: 1000),
      ),
      '[语音]',
    );
  });
}

List<int> _decodeWireBytes(String encoded) {
  final padding = '=' * ((4 - encoded.length % 4) % 4);
  return base64Url.decode('$encoded$padding');
}

void _runMessageContent() {
  test('链上转账从 Protobuf 往返完整引用并拒绝非规范本金', () {
    final transfer = WalletTransferReference(
      genesisHash: '0x${'aa' * 32}',
      txHash: '0x${'bb' * 32}',
      payerAccount: '0x${'cc' * 32}',
      recipientAccount: '0x${'dd' * 32}',
      amountFen: (BigInt.one << 128) - BigInt.one,
    );
    final payload = ChatPayloadCodec.encode(ChatContent.transfer(transfer));
    final decoded = ChatPayloadCodec.decode(payload);
    expect(decoded.kind, ChatMessageKind.transfer);
    expect(decoded.transfer, transfer);
    expect(decoded.summary, '链上转账');
    final wire = protocol.BasicPayload.fromBuffer(_decodeWireBytes(payload));
    expect(wire.whichContent(), protocol.BasicPayload_Content.transfer);
    for (final invalid in [
      '0',
      '012850',
      '128.50',
      (BigInt.one << 128).toString(),
    ]) {
      wire.transfer.amountFen = invalid;
      final malformed = base64UrlEncode(
        wire.writeToBuffer(),
      ).replaceAll('=', '');
      expect(() => ChatPayloadCodec.decode(malformed), throwsFormatException);
    }
  });
  group("message/media_content_test", _registerMediaContent);
  group(
    "message/message_content_contract_test",
    _registerMessageContentContract,
  );
  group("message/payload_test", _registerPayload);
}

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

void _runMessageView() {
  testWidgets('文字气泡顶边对齐头像，长气泡在两侧头像内收边', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final controller = InMemoryChatController(
      messages: [
        TextMessage(
          id: 'incoming',
          authorId: _bobUserId,
          createdAt: DateTime.utc(2026, 1, 1),
          text: List.filled(20, '收到的消息').join(' '),
        ),
        TextMessage(
          id: 'outgoing',
          authorId: _aliceUserId,
          createdAt: DateTime.utc(2026, 1, 1, 0, 1),
          text: List.filled(20, '发出的消息').join(' '),
        ),
      ],
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatMessageListView(
            currentUserId: _aliceUserId,
            chatController: controller,
            onMessageSend: (_) async {},
            resolveUser: (id) async => User(id: id),
            composerBuilder: (_) => const SizedBox.shrink(),
            onDownloadAttachment: (_) async => null,
            onMessagesChanged: () async {},
            avatarBuilder: (context, id) => SizedBox.square(
              key: ValueKey(id),
              dimension: AppLayout.scaled(
                context,
                ChatMessageListView.avatarSize,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final incoming = find.byKey(const ValueKey('chat-text-bubble-incoming'));
    final outgoing = find.byKey(const ValueKey('chat-text-bubble-outgoing'));
    final received = tester.getRect(incoming);
    final sent = tester.getRect(outgoing);
    final peerAvatar = tester.getRect(find.byKey(const ValueKey(_bobUserId)));
    final myAvatar = tester.getRect(find.byKey(const ValueKey(_aliceUserId)));
    final tip = AppLayout.scaled(tester.element(outgoing), 6);
    expect(received.top, peerAvatar.top);
    expect(sent.top, myAvatar.top);
    expect(received.left, greaterThan(peerAvatar.right));
    expect(sent.right, lessThan(myAvatar.left));
    expect(received.right, closeTo(sent.right - tip, 0.01));
    expect(sent.left, closeTo(received.left + tip, 0.01));
    expect(outgoing, paints..path(color: AppTheme.primary));
    expect(incoming, paints..path(color: const Color(0xFFF8BBD0)));
    final text = tester.widget<SimpleTextMessage>(
      find.descendant(of: outgoing, matching: find.byType(SimpleTextMessage)),
    );
    expect(text.borderRadius, BorderRadius.circular(6));
    expect(text.sentTextStyle?.color, AppTheme.textOnPrimary);
    expect(text.timeStyle?.color, AppTheme.textOnPrimary);
  });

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
            onDownloadAttachment: (_) async => null,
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
                        onDownloadAttachment: (_) async => null,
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
    final row = _stored(
      messageId: 'env-audio',
      kind: ChatMessageKind.audio,
      plaintext: payload,
    );
    const limits = TestChatMediaLimits(maximumBytes: 1024);
    final missing = storedMessageToChatMessage(
      row,
      currentUserId: _aliceUserId,
      mediaLimits: limits,
    );
    expect(missing.metadata?['oversized'], isTrue);
    final message = storedMessageToChatMessage(
      row,
      currentUserId: _aliceUserId,
      mediaLimits: limits,
      resolveLocalMediaPath: (_) => '/cache/voice.m4a',
    ) as AudioMessage;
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

  test('额度未知时显示原48字节文件，超过已确认额度才显示拒收', () {
    final bytes = utf8.encode(
      'Citizen Chat acceptance Q74 / Android to iPhone\n',
    );
    expect(bytes, hasLength(48));
    final message = _stored(
      messageId: 'file-48',
      kind: ChatMessageKind.file,
      plaintext: ChatPayloadCodec.encode(
        ChatContent.media(
          kind: ChatMessageKind.file,
          attachmentId: 'att-48',
          fileName: 'CChat-Q74-file.txt',
          mime: 'text/plain',
          byteSize: bytes.length,
          attachmentChatEpoch: 1,
          attachmentGroupId: 'attachment:CID-A:${'11' * 32}:att-48',
          attachmentWelcome: 'AQID',
          attachmentMemberIdentities: [
            'CID-A:${'11' * 32}',
            'CID-B:${'22' * 32}',
          ],
          senderIdentity: 'CID-A:${'11' * 32}',
          attachmentChunkCount: 1,
          plainSha256: '00' * 32,
          cipherByteSize: bytes.length + 512,
          cipherSha256: _cipherSha256,
        ),
      ),
    );
    for (final limit in [0, 48, 47]) {
      var resolved = false;
      final view = storedMessageToChatMessage(
        message,
        currentUserId: _aliceUserId,
        mediaLimits: _TestMediaLimitPolicy(bytes: limit),
        resolveLocalMediaPath: (_) {
          resolved = true;
          return '/cache/CChat-Q74-file.txt';
        },
      );
      if (limit == 47) {
        expect(view, isA<TextMessage>());
        expect(view.metadata?['oversized'], isTrue);
        expect(resolved, isFalse);
      } else {
        final file = view as FileMessage;
        expect(file.name, 'CChat-Q74-file.txt');
        expect(file.size, 48);
        expect(file.source, '/cache/CChat-Q74-file.txt');
        expect(
          file.metadata?['attachment_control_plaintext'],
          message.plaintext,
        );
      }
    }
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
  const _TestMediaLimitPolicy({this.bytes = maxBytes});

  static const int maxBytes = 10 * 1024 * 1024;
  final int bytes;

  @override
  int limitForKind(ChatMessageKind kind) => bytes;

  @override
  int limitForMime(String contentType) => bytes;

  @override
  bool exceedsForKind(ChatMessageKind kind, int byteSize) => byteSize > bytes;
}

// 验证私聊群信封隔离、私信拒绝及持久化前后的确认顺序。 / Verify the confirmation order before and after the envelope isolation of the private chat group, the rejection of the private message and the persistence.

// 直接执行收件流程并记录持久化边界，源码文字位置不能证明异步顺序。 / Directly execute the receiving process and record the persistence boundary. The source code text position cannot prove the asynchronous order.
void _runRuntimeDelivery() {
  test('私聊MLS组不得放进群聊信封，空私聊组同样拒绝', () {
    final packet =
        const MlsWireMessage(
          wireBytes: [1],
          conversationId: 'dm:local:peer',
          groupIdBytes: [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
        ).toEncryptedMessage(
          messageId: 'route-test',
          senderUserId: 'local',
          recipientUserId: 'peer',
          senderDeviceId: 'phone',
          recipientDeviceId: 'tablet',
          createdAtMillis: 1,
        );
    validateChatEnvelope(packet);
    packet.conversationId = 'grp:local:fake';
    expect(() => validateChatEnvelope(packet), throwsFormatException);
    packet.groupId = [];
    validateChatEnvelope(packet);
    packet.conversationId = 'dm:local:peer';
    expect(() => validateChatEnvelope(packet), throwsFormatException);
  });

  test('私信拒绝固定文案，不作为连接失败', () {
    expect(
      chatUserErrorMessage(const ChatConnectionException('dm_forbidden')),
      '对方不接收你的私信',
    );
  });

  for (final fails in [false, true]) {
    test('业务落盘${fails ? '失败不确认' : '成功后才确认原生结果，重投不重复落盘'}', () async {
      final events = <String>[];
      final crypto = _Crypto(events);
      final store = _Store(events, fails);
      final flow = ChatFlow<Object>(
        crypto: crypto,
        store: store,
        bindingToken: Object(),
        ownerUserId: 'local',
        currentAccountId: 'account',
        deliverer: (_, _, _, _) async => throw StateError('收件不得触发发送'),
      );
      final message =
          MlsWireMessage(
            conversationId: 'dm:local:peer',
            wireBytes: utf8.encode(
              ChatPayloadCodec.encode(ChatContent.text('hello')),
            ),
          ).toEncryptedMessage(
            messageId: 'message',
            senderUserId: 'peer',
            senderDeviceId: 'device',
            recipientUserId: 'local',
            recipientDeviceId: 'local-device',
            createdAtMillis: 1,
          );
      final processing = flow.processIncomingMessageBytes(
        message.writeToBuffer(),
      );
      if (fails) {
        await expectLater(processing, throwsStateError);
        expect(events, ['process', 'store']);
        expect(crypto.confirmed, false);
      } else {
        final result = await processing;
        expect(result.accepted, true);
        expect(events, ['process', 'store', 'ack']);
        events.clear();
        expect(
          (await flow.processIncomingMessageBytes(
            message.writeToBuffer(),
          )).accepted,
          true,
        );
        expect(events, ['process']);
      }
    });
  }
}

class _Crypto implements MlsGroupCrypto, MlsPersistentCrypto {
  _Crypto(this.events);
  final List<String> events;
  bool confirmed = false;
  @override
  Future<T> withMessage<T>(String id, Future<T> Function() operation) =>
      operation();
  @override
  Future<void> acknowledgeMessage(String id) async {
    events.add('ack');
    confirmed = true;
  }

  @override
  Future<GroupInbound> groupProcess(MlsWireMessage wire) async {
    events.add('process');
    return GroupInbound(
      groupId: wire.conversationId,
      kind: GroupInboundKind.application,
      status: confirmed ? GroupProcessStatus.stale : GroupProcessStatus.applied,
      messageEpoch: 0,
      groupEpoch: 0,
      selfRemoved: false,
      plaintext: wire.wireBytes,
      senderMemberIdentity: 'peer:device',
      committed: confirmed,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected crypto');
}

class _Store implements ChatFlowStore<Object> {
  _Store(this.events, this.fails);
  final List<String> events;
  final bool fails;
  @override
  Future<void> saveIncomingMessage({
    required Object bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required ChatMessageKind messageKind,
    required String plaintext,
  }) async {
    events.add('store');
    if (fails) throw StateError('synthetic persistence failure');
  }

  @override
  Future<void> acknowledgePendingInbound({
    required Object bindingToken,
    required String ownerUserId,
    required Iterable<String> messageIds,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected store');
}

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证全部内置贴纸PNG可从实际资源包加载。 / Verify that all built-in sticker PNG can be loaded from the actual resource package.

void _registerAssets() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('实际资源包可加载全部PNG，文件签名有效', () async {
    for (final item in StickerPack.items) {
      final bytes = await rootBundle.load(StickerPack.assetPath(item.id));
      expect(bytes.buffer.asUint8List(bytes.offsetInBytes, 8), [
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
      ]);
      expect(bytes.lengthInBytes, greaterThan(24));
    }
  });
}

// 验证贴纸清单、磁盘资源、分类和标识的一一对应。 / Verify the one-to-one correspondence of the sticker list, disk resources, classification and identification.

void _registerStickerPack() {
  test('清单 ⇔ 磁盘 png 一一对应,零死引用零孤儿', () {
    final dir = Directory('assets/stickers');
    expect(dir.existsSync(), isTrue, reason: '贴纸资产目录必须存在');
    final diskIds = dir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => n.endsWith('.png'))
        .map((n) => n.substring(0, n.length - 4))
        .toSet();
    final listIds = StickerPack.items.map((item) => item.id).toSet();
    // 清单每个 id 都有磁盘 png(渲染不会死引用) / Each id of the list has a disk png (rendering will not be dead reference)
    expect(listIds.difference(diskIds), isEmpty, reason: '清单有 id 缺对应 png');
    // 磁盘每个 png 都在清单(不留孤儿资产打包进 app) / Each png of the disk is on the list (no orphan assets are packaged into the app)
    expect(diskIds.difference(listIds), isEmpty, reason: '磁盘有孤儿 png');
  });

  test('items id 唯一且计数为 48', () {
    final ids = StickerPack.items.map((item) => item.id).toList();
    expect(ids.toSet().length, ids.length, reason: 'id 不得重复');
    expect(ids.length, 48);
  });

  test('assetPath 由 id 稳定推导', () {
    expect(
      StickerPack.assetPath('grinning_face'),
      'packages/citizen_assets/stickers/grinning_face.png',
    );
  });

  test('isKnown:已知贴纸真、未知 id 假、错包假', () {
    expect(
      StickerPack.isKnown(packId: 'fluent3d', stickerId: 'grinning_face'),
      isTrue,
    );
    expect(
      StickerPack.isKnown(packId: 'fluent3d', stickerId: 'not_a_sticker'),
      isFalse,
    );
    expect(
      StickerPack.isKnown(packId: 'other_pack', stickerId: 'grinning_face'),
      isFalse,
    );
  });

  test('grouped 覆盖全部且每类计数正确', () {
    final grouped = StickerPack.grouped();
    final total = grouped.values.fold<int>(0, (sum, list) => sum + list.length);
    expect(total, StickerPack.items.length);
    expect(grouped[StickerCategory.smileys]!.length, 16);
    expect(grouped[StickerCategory.gestures]!.length, 12);
    expect(grouped[StickerCategory.hearts]!.length, 10);
    expect(grouped[StickerCategory.celebration]!.length, 10);
  });
}

void _runCompose() {
  group("compose/assets_test", _registerAssets);
  group("compose/sticker_pack_test", _registerStickerPack);
}

void main() {
  group('message content', _runMessageContent);
  group('message view', _runMessageView);
  group('runtime delivery', _runRuntimeDelivery);
  group('compose', _runCompose);
}
