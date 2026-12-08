// 协调私聊加密内容、媒体及入站处理。 / Coordinate private chat encrypted content, media and inbound processing.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:chat/media/vault.dart';
import 'package:chat/message/content.dart';
import 'package:chat/mls/protocol.dart';
import 'package:chat/models.dart';
import 'package:citizen_wallet/history/store.dart' show WalletTransferReference;
import 'package:chat/store.dart';
import 'package:chat/transport/connection.dart';
import 'package:citizen_network/message.dart';
import 'package:flutter/foundation.dart' show debugPrint;

// 协调私聊MLS加解密、可靠队列、每设备投递及附件处理。 / Coordinate private chat MLS plus decryption, reliable queue, delivery per device and attachment processing.

/// 投递一个密文 Message。[recipientUserId] 是收件人唯一身份主键和路由键。 / Deliver a secret message. [ ReceiverUserId] is the recipient's unique identity primary key and routing key.

typedef EncryptedMessageDeliverer =
    Future<ChatDeliveryResult> Function(
      EncryptedMessage message,
      List<int> messageBytes,
      String recipientUserId,
      String recipientDeviceId,
    );

/// 本地可靠队列落盘后，把网络投递交给按会话保序的后台执行器。调用方不得 / After the local reliable queue is settled, the network is delivered to the background actuator that is ordered by the session. The caller shall not
/// 在执行器内重新处理 MLS 或改写附件，只允许投递已持久化的密文消息并回写状态。 / Reprocess MLS or rewrite attachments in the actuator, and only persistent ciric messages and write back are allowed.
typedef EncryptedMessageDeliveryScheduler =
    void Function(String conversationId, Future<void> Function() delivery);

/// 媒体控制消息和发送方本地附件均已安全落盘，可以立即刷新本机聊天气泡。 / Media control messages and the sender's local attachments have been safely put on the disk, and the local chat bubble can be refreshed immediately.
typedef ChatMediaLocalCommitNotifier = Future<void> Function();

typedef ChatIncomingContentHandler =
    Future<void> Function(EncryptedMessage message, ChatContent content);

typedef ChatTraceSink = void Function(String message);

void discardChatTrace(String message) {}

/// 本轮 USB 验收只记录预定测试编号和阶段时间，不输出消息正文或身份。
final class ChatUsbTiming {
  static final _probe = RegExp(r'^775925([12])(0[1-9]|[12][0-9]|30)$');
  static final _expires = DateTime.utc(2026, 12, 7, 12);
  static final _outgoing = <String, String>{};

  static String? code(String? text) {
    if (text == null || !DateTime.now().isBefore(_expires)) return null;
    return _probe.firstMatch(text)?.group(0)?.substring(6);
  }

  static void record(String? code, String stage, {String? result}) {
    if (code == null || !DateTime.now().isBefore(_expires)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    debugPrint(
      'ChatUsb batch=775925 code=$code stage=$stage ms=$now'
      '${result == null ? '' : ' result=$result'}',
    );
  }

  static void queued(String? code, String messageId) {
    if (code == null) return;
    if (_outgoing.length >= 256) _outgoing.remove(_outgoing.keys.first);
    _outgoing[messageId] = code;
    record(code, 'encrypted');
  }

  static String? wireCode(String messageId) => _outgoing[messageId];
}

final class _DirectWireTarget {
  const _DirectWireTarget({required this.wire, required this.recipient});

  final MlsWireMessage wire;
  final MlsMemberIdentity recipient;
}

/// 待发送的本机明文媒体(图片 / 视频 / 文件 / 语音)。 / The local plaintext media (pictures/videos/files/voice) to be sent.
///
/// 承载**源文件路径**而非整块字节:发送走流式读盘,支持最大 5GB 且不 OOM。 / Carry **source file path** instead of a whole byte: send streaming disk reading, support up to 5GB and not OOM.
class ChatMediaDraft {
  const ChatMediaDraft({
    required this.kind,
    required this.fileName,
    required this.contentType,
    required this.sourcePath,
    required this.byteSize,
    this.width,
    this.height,
    this.durationMs,
    this.blurhash,
  });

  /// 媒体类型:image / video / file / audio。 / Media type: image / video / file / audio.
  final ChatMessageKind kind;

  /// 用户本机可见文件名。该字段只会进入 OpenMLS 明文，不写入 Worker 明文表。 / The file name can be seen by the user. This field will only enter OpenMLS intext, not in Worker intext.
  final String fileName;

  /// 文件 MIME 类型。 / File MIME type.
  final String contentType;

  /// 本机源文件路径。字节从此路径流式读取,不整块载入内存。 / The path of the native source file. Bytes are streamed from this path and not loaded into memory.
  final String sourcePath;

  /// 源文件字节数(= File(sourcePath).length())。 / The number of bytes of the source file (= File(sourcePath).length()).
  final int byteSize;

  /// image/video 像素宽高(可空;步骤2 采集时补齐)。 / Image/video pixel width and height (can be empty; step 2 complete when collecting).
  final int? width;
  final int? height;

  /// video/audio 时长毫秒(可空)。 / Video/audio duration milliseconds (can be empty).
  final int? durationMs;

  /// image/video 低清占位串(blurhash，可空;步骤2 生成)。 / Image/video low-definition placeor string (blurhash, can be empty; step 2 generated).
  final String? blurhash;
}

/// 已在本机缓存就绪的媒体句柄。 / The media handle that has been cached on the machine is ready.
///
/// 只返回路径与大小,**不返回整块字节**:5GB 媒体不允许载入内存,读取由调用方 / Only return the path and size, **do not return the whole byte**: 5GB media is not allowed to load memory, read by the caller
/// 按需流式进行。 / Stream on demand.
class ChatDownloadedAttachment {
  const ChatDownloadedAttachment({
    required this.attachmentId,
    required this.fileName,
    required this.contentType,
    required this.clearByteSize,
    required this.filePath,
  });

  /// OpenMLS 附件控制消息中的附件 ID。 / The attachment ID in the OpenMLS attachment control message.
  final String attachmentId;

  /// 用户可见文件名。 / The user can see the file name.
  final String fileName;

  /// 文件 MIME 类型。 / File MIME type.
  final String contentType;

  /// 明文字节数。 / The number of clear text sections.
  final int clearByteSize;

  /// App 私有缓存中的保存路径。 / The save path in the private cache of the App.
  final String filePath;
}

/// Chat 入站处理结果。 / Chat inbound processing results.
class ChatIncomingProcessResult {
  const ChatIncomingProcessResult({
    required this.messageId,
    required this.accepted,
    required this.queuedPending,
    this.plaintext,
    this.acceptedMessages = const <EncryptedMessage>[],
  });

  final String messageId;
  final bool accepted;
  final bool queuedPending;
  final String? plaintext;

  /// 本次处理及 Welcome、Commit 回放中已有精确确认的消息；运行态据此发送 / There has been a precise confirmation message in this processing and Welcome and Commit playback; the running state is sent accordingly.
  /// 内部设备确认，不代表用户已读。 / Internal device confirmation does not mean that the user has read it.
  final List<EncryptedMessage> acceptedMessages;
}

/// 公民聊天 消息收发状态机。 / Citizen chat message sending and receiving status machine.
///
/// 本类是聊天收发编排层。它不实现密码学，只负责把 native OpenMLS、 / This category is the arrangement layer of chat sending and receiving. It does not realize cryptography, but is only responsible for native OpenMLS,
/// EncryptedMessage、本地 Isar 和正式 transport 串起来。 / EncryptedMessage, local Isar and official transport are strung together.
class ChatFlow<TBindingToken> {
  const ChatFlow({
    required MlsGroupCrypto crypto,
    required ChatFlowStore<TBindingToken> store,
    required EncryptedMessageDeliverer deliverer,
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    this.groupIdBytes = const [],
    this.deliveryScheduler,
    this.afterIncomingStore,
    this.mediaLimits = const ChatMediaLimits(),
    this.trace = discardChatTrace,
  }) : _crypto = crypto,
       _store = store,
       _deliverer = deliverer,
       _bindingToken = bindingToken,
       _ownerUserId = ownerUserId,
       _currentAccountId = currentAccountId;

  final MlsGroupCrypto _crypto;
  final ChatFlowStore<TBindingToken> _store;
  final EncryptedMessageDeliverer _deliverer;
  final TBindingToken _bindingToken;
  final String _ownerUserId;
  final String _currentAccountId;
  final EncryptedMessageDeliveryScheduler? deliveryScheduler;
  final List<int> groupIdBytes;

  /// 应用消息已经安全落库后的独立后置任务。附件下载失败不得撤销消息或阻塞邮箱 ACK。 / An independent follow-up task after the application message is safely persisted. Attachment download failures must not undo the message or block mailbox ACKs.
  final ChatIncomingContentHandler? afterIncomingStore;
  final ChatMediaLimits mediaLimits;
  final ChatTraceSink trace;

  Future<List<ChatDeliveryResult>> sendText({
    required String conversationId,
    required String senderUserId,
    required String recipientUserId,
    required String senderDeviceId,
    required String text,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) => _sendBasic(
    conversationId: conversationId,
    senderUserId: senderUserId,
    recipientUserId: recipientUserId,
    senderDeviceId: senderDeviceId,
    content: ChatContent.text(text),
    pendingLocalMessageId: pendingLocalMessageId,
    createdAtMillis: createdAtMillis,
  );

  /// 发送内置贴纸：只走控制消息(几十字节)，不经 WebRTC、不落缓存。 / Send built-in stickers: only control messages (tens of bytes), without going through WebRTC, without cache.
  Future<List<ChatDeliveryResult>> sendSticker({
    required String conversationId,
    required String senderUserId,
    required String recipientUserId,
    required String senderDeviceId,
    required String packId,
    required String stickerId,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) => _sendBasic(
    conversationId: conversationId,
    senderUserId: senderUserId,
    recipientUserId: recipientUserId,
    senderDeviceId: senderDeviceId,
    content: ChatContent.sticker(packId: packId, stickerId: stickerId),
    pendingLocalMessageId: pendingLocalMessageId,
    createdAtMillis: createdAtMillis,
  );

  Future<List<ChatDeliveryResult>> sendTransfer({
    required String conversationId,
    required String senderUserId,
    required String recipientUserId,
    required String senderDeviceId,
    required WalletTransferReference transfer,
    required String pendingLocalMessageId,
    required int createdAtMillis,
  }) => _sendBasic(
    conversationId: conversationId,
    senderUserId: senderUserId,
    recipientUserId: recipientUserId,
    senderDeviceId: senderDeviceId,
    content: ChatContent.transfer(transfer),
    pendingLocalMessageId: pendingLocalMessageId,
    createdAtMillis: createdAtMillis,
  );

  Future<List<ChatDeliveryResult>> _sendBasic({
    required String conversationId,
    required String senderUserId,
    required String recipientUserId,
    required String senderDeviceId,
    required ChatContent content,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) async {
    final now = createdAtMillis ?? DateTime.now().millisecondsSinceEpoch;
    final payload = ChatPayloadCodec.encode(content);
    final outbound = await _crypto.withMessage(
      pendingLocalMessageId ?? '$conversationId:$now',
      () => _createApplicationOutbound(
        conversationId: conversationId,
        senderDeviceId: senderDeviceId,
        plaintext: utf8.encode(payload),
        messageId: pendingLocalMessageId ?? '$conversationId:$now',
      ),
    );
    return _deliverOutbound(
      outbound: outbound,
      conversationId: conversationId,
      senderUserId: senderUserId,
      recipientUserId: recipientUserId,
      senderDeviceId: senderDeviceId,
      nowMillis: now,
      messageKind: content.kind,
      payload: payload,
      pendingLocalMessageId: pendingLocalMessageId,
    );
  }

  /// R2完成后发送唯一MLS附件描述；不携带应用密钥。 / After R2 is completed, send a unique MLS attachment description; do not bring the application key.
  Future<List<ChatDeliveryResult>> sendMediaControl({
    required String conversationId,
    required String senderUserId,
    required String recipientUserId,
    required String senderDeviceId,
    required ChatContent media,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) async {
    if (!media.isMedia ||
        media.byteSize == null ||
        mediaLimits.exceedsForKind(media.kind, media.byteSize!)) {
      throw ChatMediaTooLargeException(
        byteSize: media.byteSize ?? 0,
        limitBytes: mediaLimits.limitForKind(media.kind),
        kind: media.kind,
      );
    }
    final now = createdAtMillis ?? DateTime.now().millisecondsSinceEpoch;
    final payload = ChatPayloadCodec.encode(media);
    final outbound = await _crypto.withMessage(
      pendingLocalMessageId ?? '$conversationId:$now',
      () => _createApplicationOutbound(
        conversationId: conversationId,
        media: media,
        senderDeviceId: senderDeviceId,
        plaintext: utf8.encode(payload),
        messageId: pendingLocalMessageId ?? '$conversationId:$now',
      ),
    );
    return _deliverOutbound(
      outbound: outbound,
      conversationId: conversationId,
      senderUserId: senderUserId,
      recipientUserId: recipientUserId,
      senderDeviceId: senderDeviceId,
      nowMillis: now,
      messageKind: media.kind,
      payload: payload,
      pendingLocalMessageId: pendingLocalMessageId,
    );
  }

  /// 应用密文先写入消息表和设备队列，投递结果回写消息状态。 / Apply the midtext to write to the message table and device queue first, and write the message status back to the delivery result.
  Future<List<ChatDeliveryResult>> _deliverOutbound({
    required List<_DirectWireTarget> outbound,
    required String conversationId,
    required String senderUserId,
    required String recipientUserId,
    required String senderDeviceId,
    required int nowMillis,
    required ChatMessageKind messageKind,
    required String payload,
    ChatMediaLocalCommitNotifier? onApplicationStored,
    String? pendingLocalMessageId,
  }) async {
    final queued = <({EncryptedMessage message, List<int> messageBytes})>[];
    final timingCode = messageKind == ChatMessageKind.text
        ? ChatUsbTiming.code(ChatPayloadCodec.decode(payload).text)
        : null;
    var applicationStored = false;
    var index = 0;
    for (final target in outbound) {
      final wireMessage = target.wire;
      // 应用消息仍使用既有稳定编号；组握手由正式Commit入口单独投递。 / The application message still uses the existing stable number; the group handshake is delivered separately by the official commit entrance.
      final messageIndex = pendingLocalMessageId == null ? index : 2;
      // 每种内容均按精确设备区分可靠投递键，逻辑消息仍只保存一行。 / Each content is distinguished by the exact device and the reliable delivery key, and only one line of logical messages is still saved.
      final seed =
          '${pendingLocalMessageId ?? conversationId}:${target.recipient.wireValue}';
      final message = wireMessage.toEncryptedMessage(
        // 本地待发送行用稳定 ID 与语义序号做 seed；初始化或网络失败后重试 / The local line to be sent uses the stable ID and semantic serial number as seed; try again after initialization or network failure
        // 仍得到同一 Message ID，Store/收端幂等去重。 / The same Message ID is returned; the store and receiver deduplicate idempotently.
        messageId: _newMessageId(seed, nowMillis, messageIndex),
        senderUserId: senderUserId,
        recipientUserId: target.recipient.userId,
        senderDeviceId: senderDeviceId,
        recipientDeviceId: target.recipient.deviceId,
        createdAtMillis: nowMillis + messageIndex,
      );
      final messageBytes = message.writeToBuffer();
      if (!applicationStored) {
        await _store.saveOutgoingMessage(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          currentAccountId: _currentAccountId,
          message: message,
          messageBytes: messageBytes,
          recipientUserId: target.recipient.userId,
          messageKind: messageKind,
          deliveryState: ChatMessageDeliveryState.queued,
          plaintext: payload,
          pendingLocalMessageId: pendingLocalMessageId,
        );
        applicationStored = true;
      } else {
        await _store.queueOutgoingMessage(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          message: message,
          messageBytes: messageBytes,
          recipientUserId: target.recipient.userId,
        );
      }
      queued.add((message: message, messageBytes: messageBytes));
      ChatUsbTiming.queued(timingCode, message.messageId);
      trace(
        '[ChatTrace] message.queued id=${message.messageId} '
        'wire=${wireMessage.messageKind.name} peer=$recipientUserId',
      );
      index += 1;
    }
    if (applicationStored) {
      await onApplicationStored?.call();
    }

    await _crypto.acknowledgeMessage(
      pendingLocalMessageId ?? '$conversationId:$nowMillis',
    );

    Future<List<ChatDeliveryResult>> deliverQueued() async {
      final results = <ChatDeliveryResult>[];
      for (final item in queued) {
        late final ChatDeliveryResult result;
        try {
          result = await _deliverer(
            item.message,
            item.messageBytes,
            item.message.recipientUserId,
            item.message.recipientDeviceId,
          );
        } on Object catch (error) {
          trace(
            '[ChatTrace] message.delivery_failed '
            'id=${item.message.messageId} code=${_safeTraceError(error)}',
          );
          rethrow;
        }
        await _store.markOutgoingDelivery(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          messageId: item.message.messageId,
          state: result.state,
          errorMessage: result.errorMessage,
        );
        trace(
          '[ChatTrace] message.delivery id=${item.message.messageId} '
          'state=${result.state.name} '
          'code=${result.errorMessage ?? '-'}',
        );
        results.add(result);
      }
      return results;
    }

    // Runtime 页面链路在本地可靠落盘后立即返回；网络投递在独立后台队列中 / The Runtime page link returns immediately after the local reliable landing; the network delivery is in the independent background queue.
    // 按会话保序。低层测试未注入执行器时仍等待并返回真实投递结果。 / Keep the order according to the conversation. When the low-level test is not injected into the actuator, it still waits and returns the real delivery result.
    final scheduler = deliveryScheduler;
    if (scheduler != null) {
      scheduler(conversationId, () async {
        await deliverQueued();
      });
      return const <ChatDeliveryResult>[];
    }
    return deliverQueued();
  }

  Future<ChatIncomingProcessResult> processIncomingMessageBytes(
    List<int> messageBytes, {
    bool replayPending = true,
  }) async {
    final message = EncryptedMessage.fromBuffer(messageBytes);
    trace(
      '[ChatTrace] message.incoming id=${message.messageId} '
      'sender=${message.senderUserId}',
    );
    final wireMessage = mlsWireMessageFromEncryptedMessage(message);
    try {
      final inbound = await _crypto.withMessage(
        message.messageId,
        () => _crypto.groupProcess(wireMessage),
      );
      if (inbound.status == GroupProcessStatus.stale && inbound.committed) {
        await _ackPendingInbound(message.messageId);
        return ChatIncomingProcessResult(
          messageId: message.messageId,
          accepted: true,
          queuedPending: false,
          acceptedMessages: <EncryptedMessage>[message],
        );
      }
      if (inbound.status == GroupProcessStatus.outOfOrder) {
        await _store.savePendingInbound(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          message: message,
          messageBytes: messageBytes,
        );
        return ChatIncomingProcessResult(
          messageId: message.messageId,
          accepted: false,
          queuedPending: true,
        );
      }
      if (inbound.kind == GroupInboundKind.welcome ||
          inbound.kind == GroupInboundKind.commit) {
        if (!inbound.isApplied) {
          throw StateError('OpenMLS 未应用握手消息');
        }
        await _crypto.acknowledgeMessage(message.messageId);
        await _ackPendingInbound(message.messageId);
        final accepted = <EncryptedMessage>[message];
        if (replayPending && !inbound.selfRemoved) {
          accepted.addAll(
            await _store.replayPendingInbound(
              bindingToken: _bindingToken,
              ownerUserId: _ownerUserId,
              after: message,
              process: (bytes) async => (await processIncomingMessageBytes(
                bytes,
                replayPending: false,
              )).acceptedMessages,
            ),
          );
        }
        return ChatIncomingProcessResult(
          messageId: message.messageId,
          accepted: true,
          queuedPending: false,
          acceptedMessages: List<EncryptedMessage>.unmodifiable(accepted),
        );
      }
      if (inbound.kind != GroupInboundKind.application || !inbound.isApplied) {
        throw StateError('OpenMLS 未生成可接受的应用消息');
      }
      final plaintext = utf8.decode(inbound.plaintext ?? const []);
      final content = ChatPayloadCodec.decode(plaintext);
      final timingCode = content.kind == ChatMessageKind.text
          ? ChatUsbTiming.code(content.text)
          : null;
      ChatUsbTiming.record(timingCode, 'decrypted');
      if (content.kind == ChatMessageKind.transfer &&
          inbound.senderMemberIdentity !=
              '${message.senderUserId}:${message.senderDeviceId}') {
        throw StateError('链上转账消息的实际 MLS 发送者不一致');
      }
      if (content.isMedia &&
          (inbound.senderMemberIdentity !=
                  '${message.senderUserId}:${message.senderDeviceId}' ||
              content.senderIdentity != inbound.senderMemberIdentity)) {
        throw StateError('附件控制实际MLS发送者不一致');
      }
      await _store.saveIncomingMessage(
        bindingToken: _bindingToken,
        ownerUserId: _ownerUserId,
        currentAccountId: _currentAccountId,
        message: message,
        messageBytes: messageBytes,
        messageKind: content.kind,
        plaintext: plaintext,
      );
      ChatUsbTiming.record(timingCode, 'received');
      await _crypto.acknowledgeMessage(message.messageId);
      await _ackPendingInbound(message.messageId);
      final postStore = afterIncomingStore?.call(message, content);
      if (postStore != null) {
        unawaited(
          postStore.catchError((Object error) {
            // 附件是消息落库后的独立资源；失败只保留附件待重试，不能反向毒化邮箱。 / Attachments are independent resources processed after message persistence. On failure, leave only the attachment pending for retry; never poison mailbox processing.
            trace(
              '[ChatTrace] attachment.receive_deferred_failed '
              'id=${message.messageId} code=${_safeTraceError(error)}',
            );
          }),
        );
      }
      trace(
        '[ChatTrace] message.received id=${message.messageId} '
        'kind=${content.kind.name}',
      );
      return ChatIncomingProcessResult(
        messageId: message.messageId,
        accepted: true,
        queuedPending: false,
        plaintext: plaintext,
        acceptedMessages: <EncryptedMessage>[message],
      );
    } catch (error) {
      // Welcome 尚未到达时保留同一 Message；其他解密、载荷或存储失败上抛， / Welcome keeps the same Message when it hasn't arrived; other decryption, load or storage failures are thrown up,
      // 让服务端邮箱继续保存密文，禁止错误 ACK。 / Let the server mailbox continue to save the cidtext, and prohibit the error ACK.
      if (error is MlsException && error.code == MlsErrorCode.groupMissing) {
        await _store.savePendingInbound(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          message: message,
          messageBytes: messageBytes,
        );
        return ChatIncomingProcessResult(
          messageId: message.messageId,
          accepted: false,
          queuedPending: true,
        );
      }
      trace(
        '[ChatTrace] message.receive_failed '
        'id=${message.messageId} code=${_safeTraceError(error)}',
      );
      rethrow;
    }
  }

  Future<void> _ackPendingInbound(String messageId) =>
      _store.acknowledgePendingInbound(
        bindingToken: _bindingToken,
        ownerUserId: _ownerUserId,
        messageIds: [messageId],
      );

  static Future<ChatDeliveryResult> deliverWithTransport({
    required ChatTransport transport,
    required EncryptedMessage message,
    required String recipientUserId,
  }) {
    return transport.sendEncryptedMessage(
      messageId: message.messageId,
      messageBytes: message.writeToBuffer(),
      recipientUserId: recipientUserId,
      recipientDeviceId: message.recipientDeviceId,
    );
  }

  /// 私聊是仅含双方活跃设备的 MLS 群；新设备通过标准 Welcome 加入。 / Private chat is an MLS group that only includes active devices on both parties; new devices can join through the standard Welcome.
  /// 文件控制只使用已固定的聊天组，不能为附件补新人或重新创建会话。 / File control only uses fixed chat groups, and cannot supplement new attachments or recreate sessions.
  /// 使用唯一已确认 MLS 组生成应用密文；建组、Commit、Welcome 不走应用发件队列。 / Use the unique confirmed MLS group to generate application passwords; build groups, commit, welcome do not go through the application sending queue.
  Future<List<_DirectWireTarget>> _createApplicationOutbound({
    required String conversationId,
    required String senderDeviceId,
    required List<int> plaintext,
    required String messageId,
    ChatContent? media,
  }) async {
    if (groupIdBytes.length != 16) {
      throw StateError('缺少已确认的私聊MLS组');
    }
    final group = mlsGroupId(groupIdBytes);
    if (media != null) {
      final saved = await _crypto.pendingMessageResults(messageId);
      if (!saved.any(
        (r) => (r['result'] as Map)['application_wire_hex'] is String,
      )) {
        final state = await _crypto.groupState(group);
        if (state.epoch != media.attachmentChatEpoch ||
            jsonEncode([...state.memberIdentities]..sort()) !=
                jsonEncode(media.attachmentMemberIdentities)) {
          throw StateError('附件控制的聊天设备名册已失效');
        }
      }
    }
    final wire = await _crypto.groupCreateMessage(group, plaintext);
    final envelope = MlsWireMessage(
      wireBytes: wire.wireBytes,
      conversationId: conversationId,
      groupIdBytes: groupIdBytes,
      messageKind: MlsMessageKind.application,
    );
    final recovery = messageId.startsWith('pending:recover:')
        ? utf8
              .decode(base64Url.decode(messageId.split(':')[2]))
              .split(',')
              .toSet()
        : null;
    final recipients =
        membersFromMemberIdentities(
              await _crypto.messageMemberIdentities(group, messageId),
            )
            .where(
              (member) =>
                  member.wireValue != '$_ownerUserId:$senderDeviceId' &&
                  (recovery == null || recovery.contains(member.wireValue)),
            )
            .map(
              (member) => _DirectWireTarget(wire: envelope, recipient: member),
            )
            .toList();
    if (recipients.isEmpty ||
        recovery != null && recipients.length != recovery.length) {
      throw StateError('MLS 私聊缺少待投递的接收设备');
    }
    return recipients;
  }

  static Future<ChatDownloadedAttachment> downloadAttachment({
    required String conversationId,
    required String controlPlaintext,
    required Directory cacheDirectory,
    required Directory plainDirectory,
  }) async {
    final content = ChatPayloadCodec.decode(controlPlaintext);
    final attachmentId = content.attachmentId ?? '';
    final fileName = content.fileName ?? '';
    if (!content.isMedia || attachmentId.isEmpty || fileName.isEmpty) {
      throw const FormatException('不是有效的 Chat 媒体控制消息');
    }
    final cached = await readCachedAttachment(
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: fileName,
      contentType: content.mime ?? 'application/octet-stream',
      clearByteSize: content.byteSize ?? 0,
      cacheDirectory: cacheDirectory,
      plainDirectory: plainDirectory,
    );
    if (cached != null) return cached;
    throw StateError('附件尚未完成设备间传输');
  }

  /// 把一份本机文件导入 App 私有缓存(流式,零整块内存)。 / Import a native file into the App's private cache (streaming, zero whole memory).
  ///
  /// 接收文件经MLS及完整性核验后流式收入系统保护缓存；moveSource只删除准确临时源。 / After receiving files through MLS and integrity verification, the streaming revenue system protects the cache; moveSource only deletes accurate temporary sources.
  /// 发送方保留用户源文件，两端共用唯一缓存路径。 / The sender keeps the user's source file, and the two ends share a unique cache path.
  static Future<ChatDownloadedAttachment> importAttachmentFileToCache({
    required String conversationId,
    required String attachmentId,
    required String fileName,
    required String contentType,
    required String sourcePath,
    required int byteSize,
    required bool moveSource,
    required Directory cacheDirectory,
    required Directory plainDirectory,
  }) async {
    final cachePath = attachmentCachePath(
      cacheDirectory: cacheDirectory,
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: fileName,
    );
    // 已核验的明文流式写入系统保护缓存，不存在应用钥或再次加解密。 / The verified plaintext stream writes to the system protection cache, and there is no application key or decryption again.
    final source = File(sourcePath);
    if (await source.length() != byteSize) throw StateError('附件缓存大小不一致');
    final cached = await AttachmentVault.cache(
      source: source,
      cachePath: cachePath,
    );
    if (moveSource && source.path != cached.path) await source.delete();
    return ChatDownloadedAttachment(
      attachmentId: attachmentId,
      fileName: fileName,
      contentType: contentType,
      clearByteSize: byteSize,
      filePath: cached.path,
    );
  }

  /// 门③:接收端把落盘的临时文件收入缓存前的**落盘二次门控**。 / Door 3: The receiving end caches the temporary documents of the disk into the **second gate control** of the disk.
  ///
  /// 大小超出该 mime 上限 → 删临时、返回 null(不入缓存,纵深防御,即便传输层门② / The size exceeds the upper limit of the mime → delete temporarily, return null (not into the cache, deep defense, even if the transmission layer gate 2
  /// 被绕过);否则把临时文件移入缓存并返回句柄。cacheDirectory 注入以便单测。 / Bypassed); otherwise, move the temporary file into the cache and return the handle. cacheDirectory is injected for single testing.
  static Future<ChatDownloadedAttachment?> acceptReceivedMediaToCache({
    required String conversationId,
    required String attachmentId,
    required String fileName,
    required String contentType,
    required String tempFilePath,
    required int byteSize,
    required int maxByteSize,
    required Directory cacheDirectory,
    required Directory plainDirectory,
  }) async {
    if (byteSize > maxByteSize) {
      final temp = File(tempFilePath);
      if (await temp.exists()) {
        await temp.delete();
      }
      return null;
    }
    return importAttachmentFileToCache(
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: fileName,
      contentType: contentType,
      sourcePath: tempFilePath,
      byteSize: byteSize,
      moveSource: true,
      plainDirectory: plainDirectory,
      cacheDirectory: cacheDirectory,
    );
  }

  /// 媒体在本机缓存中的确定路径(离线补发时按当前 Documents 目录重算)。 / The determined path of the media in the local cache (recalculation according to the current Documents directory when reissued offline).
  static String attachmentCachePath({
    required Directory cacheDirectory,
    required String conversationId,
    required String attachmentId,
    required String fileName,
  }) {
    return _attachmentCacheFile(
      cacheDirectory: cacheDirectory,
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: fileName,
    ).path;
  }

  /// 系统保护缓存只读；明文长度不符明确失败，不重新推进MLS接收链。 / System protection cache read-only; plaintext length does not match clear failure, do not re-promote the MLS receiving chain.
  static Future<ChatDownloadedAttachment?> readCachedAttachment({
    required String conversationId,
    required String attachmentId,
    required String fileName,
    required String contentType,
    required int clearByteSize,
    required Directory cacheDirectory,
    required Directory plainDirectory,
  }) async {
    final cachePath = attachmentCachePath(
      cacheDirectory: cacheDirectory,
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: fileName,
    );
    if (!plainDirectory.isAbsolute) throw StateError('附件目录必须是绝对路径');
    if (!await AttachmentVault.hasCache(cachePath)) return null;
    final plain = File(cachePath);
    final length = await plain.length();
    if (length != clearByteSize) throw StateError('附件缓存大小不一致');
    return ChatDownloadedAttachment(
      attachmentId: attachmentId,
      fileName: fileName,
      contentType: contentType,
      clearByteSize: length,
      filePath: plain.path,
    );
  }
}

/// 只允许稳定服务端错误码进入诊断日志；其他异常仅记录类型，避免泄漏响应正文。 / Only stable server error codes are allowed to enter the diagnostic log; other exceptions are only recorded types to avoid leaking the response body.
String _safeTraceError(Object error) {
  final value = error.toString();
  return RegExp(r'^[a-z0-9_]{1,64}$').hasMatch(value)
      ? value
      : error.runtimeType.toString();
}

String _newMessageId(String conversationId, int millis, int index) {
  final normalized = conversationId.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
  return '$normalized-$millis-$index';
}

String _safePath(String value) {
  return value.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
}

String _safeFileName(String value) {
  final cleaned = value
      .split(RegExp(r'[/\\]'))
      .last
      .replaceAll(RegExp(r'[^a-zA-Z0-9_.() -]'), '_')
      .trim();
  return cleaned.isEmpty ? 'attachment.bin' : cleaned;
}

File _attachmentCacheFile({
  required Directory cacheDirectory,
  required String conversationId,
  required String attachmentId,
  required String fileName,
}) {
  final targetDirectory = Directory(
    '${cacheDirectory.path}/${_safePath(conversationId)}/${_safePath(attachmentId)}',
  );
  return File('${targetDirectory.path}/${_safeFileName(fileName)}');
}
