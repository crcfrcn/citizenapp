// 定义会话、消息及队列模型，并保留会员媒体限额适配。 / Define session, message and queue models, and keep the membership media limit adaptation.

library;

import 'package:citizen_user/membership/service.dart' show SubscriptionService;

// 定义本机会话、消息、队列和待处理媒体等公开运行模型。 / Define the public operation models of this opportunity call, message, queue and pending media.

/// App应用 conversation-list presentation snapshot. / App application conversation-list presentation snapshot.
class ChatConversationPreview {
  const ChatConversationPreview({
    required this.conversationId,
    required this.title,
    required this.peerUserId,
    required this.lastMessage,
    required this.lastUpdatedAt,
    required this.unreadCount,
    this.conversationKind = 'dm',
    this.isPinned = false,
  });

  /// 公民聊天 conversation identifier. / Citizen chat conversation identifier.
  final String conversationId;

  /// App应用-visible title. / App application-visible title.
  final String title;

  /// App将该用户标识映射为公民聊天内部不透明的对端用户标识。 / App应用 maps this user ID to 公民聊天's opaque peer user ID.
  final String peerUserId;

  /// 解密后的本地摘要；明文绝不来自服务端。 / Decrypted local summary. Plaintext never comes from the service.
  final String lastMessage;

  final DateTime lastUpdatedAt;
  final int unreadCount;

  /// 当前永久身份的本机置顶状态。 / The local top status of the current permanent identity.
  final bool isPinned;

  /// dm表示私聊，group表示私有群聊。 / dm for direct chat, group for a private group.
  final String conversationKind;

  bool get isGroup => conversationKind == 'group';
}

/// App应用 chat-tab overview. / App application chat-tab overview.
class ChatInboxOverview {
  const ChatInboxOverview({
    required this.userId,
    required this.pendingOutgoing,
    required this.unreadCount,
  });

  final String? userId;
  final int pendingOutgoing;
  final int unreadCount;

  static const empty = ChatInboxOverview(
    userId: null,
    pendingOutgoing: 0,
    unreadCount: 0,
  );
}

/// 已解码的本地消息批次，以及被本地完整性验证拒绝的记录数。
/// A decoded local-message batch plus the number of rows rejected by local
/// integrity verification.
class ChatMessageDisplayBatch {
  const ChatMessageDisplayBatch({
    required this.messages,
    required this.integrityFailureCount,
  });

  final List<ChatStoredMessage> messages;
  final int integrityFailureCount;
}

/// 存储适配器暴露的本地聊天消息，与具体部署方式无关。 / Deployment-neutral local chat message exposed by a storage adapter.
class ChatStoredMessage {
  const ChatStoredMessage({
    required this.messageId,
    required this.conversationId,
    required this.direction,
    required this.senderUserId,
    required this.recipientUserId,
    required this.messageKind,
    required this.deliveryState,
    required this.createdAtMillis,
    this.plaintext,
  });

  final String messageId;
  final String conversationId;
  final String direction;
  final String senderUserId;
  final String recipientUserId;
  final ChatMessageKind messageKind;
  final ChatMessageDeliveryState deliveryState;
  final int createdAtMillis;
  final String? plaintext;
}

/// 由发送端保留至投递成功的一条加密消息。 / One encrypted message retained by the sender until delivery succeeds.
class ChatQueuedMessage {
  const ChatQueuedMessage({
    required this.messageId,
    required this.recipientUserId,
    required this.messageBytes,
  });

  final String messageId;
  final String recipientUserId;
  final List<int> messageBytes;
}

/// 等待生成对应加密消息的本地出站消息。 / A local outgoing message waiting for its encrypted message.
class ChatPendingOutgoingMessage {
  const ChatPendingOutgoingMessage({
    required this.localMessageId,
    required this.conversationId,
    required this.recipientUserId,
    required this.messageKind,
    required this.createdAtMillis,
    required this.payload,
  });

  final String localMessageId;
  final String conversationId;
  final String recipientUserId;
  final ChatMessageKind messageKind;
  final int createdAtMillis;
  final String payload;
}

/// 按收件人保留的附件投递元数据。 / Attachment delivery metadata retained per recipient.
class ChatPendingMedia {
  const ChatPendingMedia({
    required this.attachmentId,
    required this.recipientUserId,
    required this.conversationId,
    required this.fileName,
    required this.contentType,
    required this.byteSize,
  });

  final String attachmentId;
  final String recipientUserId;
  final String conversationId;
  final String fileName;
  final String contentType;
  final int byteSize;
}

// 定义共享消息种类、投递状态及媒体超限错误。 / Define the type of shared message, delivery status and media over-limit error.

enum ChatMessageKind {
  /// 纯文本或行内表情。 / Plain text or an inline emoji.
  text,

  /// 端到端加密的图片附件。 / An end-to-end encrypted image attachment.
  image,

  /// 端到端加密的视频附件。 / An end-to-end encrypted video attachment.
  video,

  /// 端到端加密的通用文件附件。 / An end-to-end encrypted generic file attachment.
  file,

  /// 端到端加密的语音消息。 / An end-to-end encrypted voice message.
  audio,

  /// 由贴纸包标识和贴纸标识定位的内置贴纸。 / A bundled sticker identified by pack and sticker IDs.
  sticker,

  /// 已签的链上转账引用。 / A signed on-chain transfer reference.
  transfer,
}

/// 本地投递状态，不是已读回执。 / Local delivery state. It is not a read receipt.
enum ChatMessageDeliveryState {
  /// 已持久化到本地出站队列。 / Persisted in the local outgoing queue.
  queued,

  /// 正在提交到已配置的加密传输通道。 / Being submitted to the configured encrypted transport.
  sending,

  /// 传输通道已接纳。 / Accepted by the transport.
  sent,

  /// 收件设备已确认。 / Confirmed by a recipient device.
  receivedByDevice,

  /// 投递以失败结束。 / Delivery ended in failure.
  failed,
}

/// 单条语音或视频消息的最长时长。 / Maximum duration for one voice or video message.
const Duration chatMessageMaximumDuration = Duration(minutes: 3);

/// 附件超过宿主应用给出的字节上限。 / An attachment exceeds the byte limit supplied by the host application.
class ChatMediaTooLargeException implements Exception {
  const ChatMediaTooLargeException({
    required this.byteSize,
    required this.limitBytes,
    this.kind,
  });

  final int byteSize;
  final int limitBytes;
  final ChatMessageKind? kind;

  @override
  String toString() =>
      'attachment size $byteSize exceeds limit $limitBytes bytes';
}

/// 语音或视频消息超过[chatMessageMaximumDuration]。 / A voice or video message exceeds [chatMessageMaximumDuration].
class ChatMediaTooLongException implements Exception {
  const ChatMediaTooLongException({
    required this.kind,
    required this.durationMs,
  });

  final ChatMessageKind kind;
  final int durationMs;

  @override
  String toString() => 'voice and video messages are limited to three minutes';
}

const Duration chatMessageRetention = Duration(days: 7);

// 将会员模块提供的真实规格适配为聊天附件限额。 / Adapt the real specifications provided by the member module to the chat attachment limit.

/// 公民聊天模块的无状态会员适配；会员事实与附件额度唯一来自会员模块。 / The statusless member adaptation of the citizen chat module; the member facts and the attached quota are only from the member module.
class ChatMediaLimits {
  const ChatMediaLimits();

  int get _limit => SubscriptionService.currentChatFileMaxBytes;

  int limitForKind(ChatMessageKind kind) => switch (kind) {
    ChatMessageKind.image ||
    ChatMessageKind.video ||
    ChatMessageKind.file ||
    ChatMessageKind.audio => _limit,
    ChatMessageKind.text ||
    ChatMessageKind.sticker ||
    ChatMessageKind.transfer => 0,
  };

  int limitForMime(String contentType) => _limit;

  bool exceedsForKind(ChatMessageKind kind, int byteSize) {
    if (kind == ChatMessageKind.text || kind == ChatMessageKind.sticker) {
      return false;
    }
    return byteSize > _limit;
  }
}
