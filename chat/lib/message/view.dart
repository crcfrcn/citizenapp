// 展示消息、媒体和群发送者信息。 / Display messages, media and group sender information.

import 'dart:async';
import 'dart:io';

import 'package:chat/compose/sticker.dart';
import 'package:chat/media/viewer.dart';
import 'package:chat/media/voice.dart';
import 'package:chat/message/content.dart';
import 'package:chat/models.dart';
import 'package:citizen_system/format.dart';
import 'package:citizen_system/sdk.dart' show formatFen;
import 'package:citizen_system/theme.dart';
import 'package:citizen_wallet/history/item.dart'
    show WalletTransactionStatusBadge;
import 'package:citizen_wallet/history/page.dart'
    show
        LocalTxRecordDetailPage,
        WalletTransferDetailPage,
        WalletTransferRecordBuilder;
import 'package:citizen_wallet/history/store.dart'
    show LocalTxStore, WalletTransferReference;

import 'package:flutter/material.dart';
import 'package:flutter_blurhash/flutter_blurhash.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';
import 'package:flutter_chat_ui/flutter_chat_ui.dart';
import 'package:language/language.dart';

// 将本机消息转换为聊天气泡模型，连接头像和媒体缓存展示。 / Convert local messages into chat bubble models, and connect avatars and media cache display.

typedef ChatGroupSenderBuilder =
    Widget Function(BuildContext context, String userId);
typedef ChatAvatarBuilder =
    Widget Function(BuildContext context, String userId);

/// 可复用的私聊与群聊消息视口，覆盖全部消息类别。 / Reusable direct/group message viewport, including all message categories.
class ChatMessageListView extends StatelessWidget {
  const ChatMessageListView({
    super.key,
    required this.currentUserId,
    required this.chatController,
    required this.onMessageSend,
    required this.resolveUser,
    required this.composerBuilder,
    required this.onDownloadAttachment,
    required this.onMessagesChanged,
    this.isGroup = false,
    this.groupSenderBuilder,
    this.avatarBuilder,
  });

  final String currentUserId;
  final ChatController chatController;
  final Future<void> Function(String text) onMessageSend;
  final Future<User> Function(String userId) resolveUser;
  final Widget Function(BuildContext context) composerBuilder;
  final Future<void> Function(String controlPlaintext) onDownloadAttachment;
  final Future<void> Function() onMessagesChanged;
  final bool isGroup;
  final ChatGroupSenderBuilder? groupSenderBuilder;
  final ChatAvatarBuilder? avatarBuilder;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: Chat(
            currentUserId: currentUserId,
            chatController: chatController,
            onMessageSend: (text) => unawaited(onMessageSend(text)),
            backgroundColor: AppTheme.scaffoldBg,
            builders: Builders(
              // iOS 从最近消息端布局首帧，避免历史快照到达后再从顶部滚动。
              chatAnimatedListBuilder: (context, itemBuilder) =>
                  ChatAnimatedList(
                    itemBuilder: itemBuilder,
                    reversed: Theme.of(context).platform == TargetPlatform.iOS,
                  ),
              chatMessageBuilder: _buildMessage,
              textMessageBuilder: isGroup ? _buildGroupTextMessage : null,
              imageMessageBuilder: _buildImageMessage,
              videoMessageBuilder: _buildVideoMessage,
              fileMessageBuilder: _buildFileMessage,
              audioMessageBuilder: _buildAudioMessage,
              customMessageBuilder: _buildCustomMessage,
              composerBuilder: composerBuilder,
              emptyChatListBuilder: (context) => const SizedBox.shrink(),
            ),
            resolveUser: resolveUser,
          ),
        ),
      ],
    );
  }

  /// 消息沿用原 ChatMessage 外壳装配头像和内容。 / Messages use the original ChatMessage shell for avatars and content.
  Widget _buildMessage(
    BuildContext context,
    Message message,
    int index,
    Animation<double> animation,
    Widget child, {
    bool? isRemoved,
    required bool isSentByMe,
    MessageGroupStatus? groupStatus,
  }) {
    final avatar = avatarBuilder?.call(context, message.authorId);
    final gap = AppLayout.scaled(context, 8);
    return ChatMessage(
      key: ValueKey('chat-message-row-${message.id}'),
      message: message,
      index: index,
      animation: animation,
      isRemoved: isRemoved,
      groupStatus: groupStatus,
      sentMessageRowAlignment: CrossAxisAlignment.start,
      receivedMessageRowAlignment: CrossAxisAlignment.start,
      leadingWidget: !isSentByMe && avatar != null
          ? Padding(
              padding: EdgeInsets.only(right: gap),
              child: avatar,
            )
          : null,
      trailingWidget: isSentByMe && avatar != null
          ? Padding(
              padding: EdgeInsets.only(left: gap),
              child: avatar,
            )
          : null,
      child: KeyedSubtree(
        key: ValueKey('chat-message-content-${message.id}'),
        child: child,
      ),
    );
  }

  Widget _buildGroupTextMessage(
    BuildContext context,
    TextMessage message,
    int index, {
    required bool isSentByMe,
    MessageGroupStatus? groupStatus,
  }) {
    final showSender = !isSentByMe && (groupStatus?.isFirst ?? true);
    return SimpleTextMessage(
      message: message,
      index: index,
      topWidget: showSender ? _sender(context, message.authorId) : null,
    );
  }

  Widget _buildImageMessage(
    BuildContext context,
    ImageMessage message,
    int index, {
    required bool isSentByMe,
    MessageGroupStatus? groupStatus,
  }) {
    final maxWidth = MediaQuery.sizeOf(context).width * 0.62;
    final hasFile = message.source.isNotEmpty;
    final control =
        message.metadata?['attachment_control_plaintext']?.toString() ?? '';
    final ratio = _mediaAspectRatio(message.width, message.height);
    final cacheWidth = (maxWidth * MediaQuery.devicePixelRatioOf(context))
        .round();
    final Widget content = hasFile
        ? GestureDetector(
            onTap: () => _openImageViewer(context, message),
            child: Image.file(
              File(message.source),
              fit: BoxFit.cover,
              cacheWidth: cacheWidth,
              errorBuilder: (_, _, _) => _mediaPlaceholder(
                context,
                icon: Icons.broken_image_rounded,
                label: '图片无法显示',
              ),
            ),
          )
        : GestureDetector(
            onTap: control.isEmpty
                ? null
                : () => unawaited(_downloadAndReload(control)),
            child: _blurhashOrPlaceholder(
              context,
              message.blurhash,
              '[图片]',
              key: const ValueKey('chat-image-blurhash'),
            ),
          );
    return _mediaContent(
      context,
      isSentByMe,
      ClipRRect(
        borderRadius: BorderRadius.circular(AppLayout.scaled(context, 14)),
        child: SizedBox(
          width: maxWidth,
          child: AspectRatio(aspectRatio: ratio, child: content),
        ),
      ),
      senderId: message.authorId,
      groupStatus: groupStatus,
    );
  }

  Widget _buildVideoMessage(
    BuildContext context,
    VideoMessage message,
    int index, {
    required bool isSentByMe,
    MessageGroupStatus? groupStatus,
  }) {
    final maxWidth = MediaQuery.sizeOf(context).width * 0.62;
    final hasFile = message.source.isNotEmpty;
    final control =
        message.metadata?['attachment_control_plaintext']?.toString() ?? '';
    final hash = message.metadata?['blurhash']?.toString();
    return _mediaContent(
      context,
      isSentByMe,
      GestureDetector(
        onTap: hasFile
            ? () => _openVideoPlayer(context, message)
            : control.isEmpty
            ? null
            : () => unawaited(_downloadAndReload(control)),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppLayout.scaled(context, 14)),
          child: SizedBox(
            width: maxWidth,
            child: AspectRatio(
              aspectRatio: _mediaAspectRatio(message.width, message.height),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (hash != null && hash.isNotEmpty)
                    BlurHash(
                      key: const ValueKey('chat-video-blurhash'),
                      hash: hash,
                      imageFit: BoxFit.cover,
                    )
                  else
                    Container(color: AppTheme.surfaceCard),
                  Center(
                    child: Icon(
                      Icons.play_circle_fill_rounded,
                      size: AppLayout.scaled(context, 44),
                      color: Colors.white70,
                    ),
                  ),
                  if (!hasFile)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: AppLayout.scaled(context, 8),
                      child: Text(
                        Language.of(context).uiVideo,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 12),
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
      senderId: message.authorId,
      groupStatus: groupStatus,
    );
  }

  Widget _buildFileMessage(
    BuildContext context,
    FileMessage message,
    int index, {
    required bool isSentByMe,
    MessageGroupStatus? groupStatus,
  }) {
    final control =
        message.metadata?['attachment_control_plaintext']?.toString() ?? '';
    return _mediaContent(
      context,
      isSentByMe,
      GestureDetector(
        onTap: control.isEmpty
            ? null
            : () => unawaited(_downloadAndReload(control)),
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.7,
          ),
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 14),
            vertical: AppLayout.scaled(context, 12),
          ),
          decoration: BoxDecoration(
            color: AppTheme.surfaceCard,
            borderRadius: BorderRadius.circular(AppLayout.scaled(context, 14)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.insert_drive_file_rounded,
                size: AppLayout.scaled(context, 28),
                color: AppTheme.textSecondary,
              ),
              SizedBox(width: AppLayout.scaled(context, 10)),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      message.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 14),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (message.size != null)
                      Text(
                        formatChatByteSize(message.size!),
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 11),
                          color: AppTheme.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      senderId: message.authorId,
      groupStatus: groupStatus,
    );
  }

  Widget _buildAudioMessage(
    BuildContext context,
    AudioMessage message,
    int index, {
    required bool isSentByMe,
    MessageGroupStatus? groupStatus,
  }) {
    final control =
        message.metadata?['attachment_control_plaintext']?.toString() ?? '';
    return _mediaContent(
      context,
      isSentByMe,
      VoiceMessagePlayer(
        message: message,
        isSentByMe: isSentByMe,
        onRequestDownload: () => _downloadAndReload(control),
      ),
      senderId: message.authorId,
      groupStatus: groupStatus,
    );
  }

  Widget _buildCustomMessage(
    BuildContext context,
    CustomMessage message,
    int index, {
    required bool isSentByMe,
    MessageGroupStatus? groupStatus,
  }) {
    final transfer = message.metadata?['transfer_payload'];
    if (transfer is String) {
      return _TransferCard(
        transfer: ChatPayloadCodec.decode(transfer).transfer!,
        isPayer: isSentByMe,
      );
    }
    final packId = message.metadata?['pack_id']?.toString() ?? '';
    final stickerId = message.metadata?['sticker_id']?.toString() ?? '';
    final known = StickerPack.isKnown(packId: packId, stickerId: stickerId);
    final content = known
        ? Image.asset(
            StickerPack.assetPath(stickerId),
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => _stickerFallback(context),
          )
        : _stickerFallback(context);
    return _mediaContent(
      context,
      isSentByMe,
      SizedBox(
        key: ValueKey('chat-sticker-message-${message.id}'),
        width: 128,
        height: 128,
        child: content,
      ),
      senderId: message.authorId,
      groupStatus: groupStatus,
    );
  }

  Widget _mediaContent(
    BuildContext context,
    bool isSentByMe,
    Widget child, {
    String? senderId,
    MessageGroupStatus? groupStatus,
  }) {
    final showSender =
        isGroup &&
        !isSentByMe &&
        senderId != null &&
        (groupStatus?.isFirst ?? true);
    if (!showSender) {
      return child;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: AppLayout.scaled(context, 16),
            top: AppLayout.scaled(context, 4),
          ),
          child: _sender(context, senderId),
        ),
        child,
      ],
    );
  }

  Widget _sender(BuildContext context, String userId) {
    return groupSenderBuilder?.call(context, userId) ??
        Text(
          formatIdentityCidText(userId),
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 11),
            color: AppTheme.textSecondary,
          ),
        );
  }

  Widget _blurhashOrPlaceholder(
    BuildContext context,
    String? hash,
    String label, {
    Key? key,
  }) {
    if (hash != null && hash.isNotEmpty) {
      return Stack(
        key: key,
        fit: StackFit.expand,
        children: [
          BlurHash(hash: hash, imageFit: BoxFit.cover),
          Positioned(
            left: 0,
            right: 0,
            bottom: AppLayout.scaled(context, 8),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12),
                color: Colors.white,
              ),
            ),
          ),
        ],
      );
    }
    return _mediaPlaceholder(context, icon: Icons.image_rounded, label: label);
  }

  Widget _mediaPlaceholder(
    BuildContext context, {
    required IconData icon,
    required String label,
  }) {
    return Container(
      color: AppTheme.surfaceCard,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            color: AppTheme.textSecondary,
            size: AppLayout.scaled(context, 28),
          ),
          SizedBox(height: AppLayout.scaled(context, 6)),
          Text(
            label,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 12),
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stickerFallback(BuildContext context) => _mediaPlaceholder(
    context,
    icon: Icons.emoji_emotions_outlined,
    label: '[贴纸]',
  );

  Future<void> _downloadAndReload(String control) async {
    if (control.isEmpty) {
      return;
    }
    await onDownloadAttachment(control);
    await onMessagesChanged();
  }

  void _openImageViewer(BuildContext context, ImageMessage message) {
    final fileName = message.metadata?['file_name']?.toString() ?? '图片';
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            ImageViewerPage(filePath: message.source, fileName: fileName),
      ),
    );
  }

  void _openVideoPlayer(BuildContext context, VideoMessage message) {
    final fileName =
        message.metadata?['file_name']?.toString() ?? message.name ?? '视频';
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            VideoPlayerPage(filePath: message.source, fileName: fileName),
      ),
    );
  }
}

double _mediaAspectRatio(double? width, double? height) {
  if (width != null && height != null && width > 0 && height > 0) {
    return (width / height).clamp(0.6, 1.9);
  }
  return 1;
}

String formatChatByteSize(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class _TransferCard extends StatelessWidget {
  const _TransferCard({required this.transfer, required this.isPayer});

  final WalletTransferReference transfer;
  final bool isPayer;

  @override
  Widget build(BuildContext context) => WalletTransferRecordBuilder(
    transfer: transfer,
    isPayer: isPayer,
    builder: (context, record) {
      final radius = BorderRadius.circular(AppLayout.scaled(context, 12));
      return SizedBox(
        width: AppLayout.scaled(context, 234),
        child: Material(
          color: Color.alphaBlend(
            AppTheme.primary.withAlpha(26),
            AppTheme.surfaceCard,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: AppTheme.primary.withAlpha(56)),
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => record == null
                    ? WalletTransferDetailPage(
                        transfer: transfer,
                        isPayer: isPayer,
                      )
                    : LocalTxRecordDetailPage(record: record),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.all(AppLayout.scaled(context, 12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          '链上转账',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: AppLayout.scaled(context, 13),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      WalletTransactionStatusBadge(
                        status:
                            record?.entryState ?? LocalTxStore.statusPending,
                      ),
                    ],
                  ),
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Text(
                          '${formatFen(transfer.amountFen)}元',
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: AppLayout.scaled(context, 24),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'GMB',
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: AppLayout.scaled(context, 12),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 解析媒体消息在本机缓存中的绝对路径。字节尚未到达时返回 null,由 UI 占位。 / Parse the absolute path of media messages in the local cache. When the byte has not yet arrived, it returns null and is occupied by the UI.
typedef ChatMediaPathResolver = String? Function(ChatContent content);

/// 把 公民聊天 本地消息转换为现成聊天 UI 的消息模型。 / Convert citizen chat local messages into a ready-made chat UI message model.
///
/// 消息类型来自端到端载荷([ChatPayloadCodec]),按 kind 分发为文本 / 图片 / / The message type comes from the end-to-end load ([ChatPayloadCodec]), which is distributed by kind as text / picture /
/// 视频 / 文件 / 语音 / 贴纸 / 链上转账。附件字节走既有端到端通道，渲染时用 / Video / file / voice / sticker / on-chain transfer. Attachments use the existing end-to-end channel. When rendering,
/// [resolveLocalMediaPath] 查本机缓存路径,未到达则留空 source 由 UI 占位。 / [resolveLocalMediaPath] Check the local cache path. If it does not arrive, leave it blank. Source is occupied by UI.
Message storedMessageToChatMessage(
  ChatStoredMessage message, {
  required String currentUserId,
  ChatMediaLimits mediaLimits = const ChatMediaLimits(),
  ChatMediaPathResolver? resolveLocalMediaPath,
}) {
  final createdAt = DateTime.fromMillisecondsSinceEpoch(
    message.createdAtMillis,
  ).toUtc();
  final content = ChatPayloadCodec.decode(message.plaintext ?? '');
  final metadata = <String, dynamic>{
    'conversation_id': message.conversationId,
    'direction': message.direction,
    'is_mine': message.senderUserId == currentUserId,
    'message_kind': message.messageKind.name,
  };

  final status = message.direction != 'outgoing'
      ? null
      : switch (message.deliveryState) {
          ChatMessageDeliveryState.queued ||
          ChatMessageDeliveryState.sending => MessageStatus.sending,
          ChatMessageDeliveryState.sent => MessageStatus.sent,
          ChatMessageDeliveryState.failed => MessageStatus.error,
          ChatMessageDeliveryState.receivedByDevice => MessageStatus.delivered,
        };
  // 门④:控制消息声明的大小超出该类型上限 → 渲染"已拒收"占位,永不解析/展示其 / Gate 4: Control the size of the message declaration to exceed the upper limit of this type → render "rejected" place, never parse/display it
  // 字节(接收端本就在字节层拒收,此处保证 UI 一致,不诱导用户去拉取)。 / Bytes (the receiving end is originally rejected at the byte layer, which ensures that the UI is consistent and does not induce users to pull).
  if (content.isMedia &&
      mediaLimits.exceedsForKind(content.kind, content.byteSize ?? 0)) {
    return Message.text(
      status: status,
      id: message.messageId,
      authorId: message.senderUserId,
      createdAt: createdAt,
      text: '⚠️ 对方发送的媒体超出大小上限，已拒收',
      metadata: {...metadata, 'oversized': true},
    );
  }

  switch (content.kind) {
    case ChatMessageKind.text:
      return Message.text(
        status: status,
        id: message.messageId,
        authorId: message.senderUserId,
        createdAt: createdAt,
        text: content.text ?? '',
        metadata: metadata,
      );
    case ChatMessageKind.image:
      return Message.image(
        status: status,
        id: message.messageId,
        authorId: message.senderUserId,
        createdAt: createdAt,
        source: resolveLocalMediaPath?.call(content) ?? '',
        blurhash: content.blurhash,
        width: content.width?.toDouble(),
        height: content.height?.toDouble(),
        size: content.byteSize,
        metadata: {
          ...metadata,
          'attachment_id': content.attachmentId,
          'attachment_control_plaintext': message.plaintext ?? '',
          'file_name': content.fileName,
        },
      );
    case ChatMessageKind.video:
      return Message.video(
        status: status,
        id: message.messageId,
        authorId: message.senderUserId,
        createdAt: createdAt,
        source: resolveLocalMediaPath?.call(content) ?? '',
        name: content.fileName,
        width: content.width?.toDouble(),
        height: content.height?.toDouble(),
        size: content.byteSize,
        metadata: {
          ...metadata,
          'attachment_id': content.attachmentId,
          'attachment_control_plaintext': message.plaintext ?? '',
          'blurhash': content.blurhash,
          'file_name': content.fileName,
        },
      );
    case ChatMessageKind.file:
      return Message.file(
        status: status,
        id: message.messageId,
        authorId: message.senderUserId,
        createdAt: createdAt,
        source: resolveLocalMediaPath?.call(content) ?? '',
        name: content.fileName ?? '文件',
        size: content.byteSize,
        mimeType: content.mime,
        metadata: {
          ...metadata,
          'attachment_id': content.attachmentId,
          'attachment_control_plaintext': message.plaintext ?? '',
        },
      );
    case ChatMessageKind.audio:
      return Message.audio(
        status: status,
        id: message.messageId,
        authorId: message.senderUserId,
        createdAt: createdAt,
        source: resolveLocalMediaPath?.call(content) ?? '',
        duration: Duration(milliseconds: content.durationMs ?? 0),
        size: content.byteSize,
        metadata: {
          ...metadata,
          'attachment_id': content.attachmentId,
          'attachment_control_plaintext': message.plaintext ?? '',
          'file_name': content.fileName,
        },
      );
    case ChatMessageKind.sticker:
      // 贴纸走 Message.custom,由 host chat page 的 customMessageBuilder 按 id 渲染内置 / The sticker goes to Message.custom, which is built-in by customMessageBuilder of host chat page.
      // Fluent 3D PNG(无气泡大图);id 未内置(对端资产旧/缺)时降级为占位。 / Fluent 3D PNG (large picture without bubbles); id downgraded to place when it is not built-in (the other end assets are old/lacking).
      return Message.custom(
        status: status,
        id: message.messageId,
        authorId: message.senderUserId,
        createdAt: createdAt,
        metadata: {
          ...metadata,
          'pack_id': content.packId,
          'sticker_id': content.stickerId,
        },
      );
    case ChatMessageKind.transfer:
      return Message.custom(
        status: status,
        id: message.messageId,
        authorId: message.senderUserId,
        createdAt: createdAt,
        metadata: {...metadata, 'transfer_payload': message.plaintext},
      );
  }
}

/// 把本地消息列表转换为聊天 UI controller 的初始列表。 / Convert the local message list to the initial list of the chat UI controller.
List<Message> storedMessagesToChatMessages(
  List<ChatStoredMessage> messages, {
  required String currentUserId,
  ChatMediaLimits mediaLimits = const ChatMediaLimits(),
  ChatMediaPathResolver? resolveLocalMediaPath,
}) {
  return messages
      .map(
        (message) => storedMessageToChatMessage(
          message,
          currentUserId: currentUserId,
          mediaLimits: mediaLimits,
          resolveLocalMediaPath: resolveLocalMediaPath,
        ),
      )
      .toList(growable: false);
}
