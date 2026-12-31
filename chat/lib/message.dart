import 'package:citizen_system/auth.dart' show MlsErrorCode, MlsException;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:citizen_chat/media.dart';
import 'package:citizen_chat/mls.dart';
import 'package:citizen_chat/runtime.dart' show chatAttachmentTrace, chatDiagnosticCode;
import 'package:citizen_chat/store.dart';
import 'package:citizen_chat/transport.dart';
import 'package:citizen_chat/content.dart' as protocol;
import 'package:citizen_chat/frame.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart' show formatFen;
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/user.dart' show SquareAuthenticationException;
import 'package:citizen_wallet/history.dart'
    show
        LocalTxRecordDetailPage,
        LocalTxStore,
        WalletTransactionStatusBadge,
        WalletTransferDetailPage,
        WalletTransferRecordBuilder,
        WalletTransferReference;
import 'package:crypto/crypto.dart' as crypto;
import 'package:fixnum/fixnum.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_blurhash/flutter_blurhash.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';
import 'package:flutter_chat_ui/flutter_chat_ui.dart';
import 'package:language/language.dart';
import 'package:protobuf/protobuf.dart';
import 'package:provider/provider.dart';

// 定义聊天内容、载荷分派与确定性消息标识。 / Define chat content, load distribution and deterministic message identification.

// 定义展示无关聊天内容，并统一分派基础和媒体载荷编解码。 / Define and display irrelevant chat content, and unify the distribution base and media load coding and decoding.

/// 聊天展示无关内容；唯一媒体合同由严格MLS描述编解码验证。 / Chat shows irrelevant content; the only media contract is verified by strict MLS description coding and decoding.
typedef ChatAttachmentSidecar = ({int size, String sha256, String rosterSha256});

String chatAttachmentRosterDigest(Iterable<String> roster) => crypto.sha256
    .convert(utf8.encode((roster.toList()..sort()).join('\n'))).toString();

final class ChatContent {
  const ChatContent({
    required this.kind,
    this.text,
    this.attachmentId,
    this.fileName,
    this.mime,
    this.byteSize,
    this.width,
    this.height,
    this.durationMs,
    this.blurhash,
    this.packId,
    this.stickerId,
    this.transfer,
    this.attachmentChatEpoch,
    this.attachmentGroupId,
    this.attachmentWelcome,
    this.attachmentMemberIdentities,
    this.senderIdentity,
    this.attachmentChunkCount,
    this.plainSha256,
    this.cipherByteSize,
    this.cipherSha256,
    this.groupSidecar,
  });

  factory ChatContent.text(String text) =>
      ChatContent(kind: ChatMessageKind.text, text: text);

  factory ChatContent.sticker({
    required String packId,
    required String stickerId,
  }) => ChatContent(
    kind: ChatMessageKind.sticker,
    packId: packId,
    stickerId: stickerId,
  );

  factory ChatContent.transfer(WalletTransferReference transfer) =>
      ChatContent(kind: ChatMessageKind.transfer, transfer: transfer);

  factory ChatContent.media({
    required ChatMessageKind kind,
    required String attachmentId,
    required String fileName,
    required String mime,
    required int byteSize,
    required int attachmentChatEpoch,
    required String attachmentGroupId,
    required String attachmentWelcome,
    required List<String> attachmentMemberIdentities,
    required String senderIdentity,
    required int attachmentChunkCount,
    required String plainSha256,
    required int cipherByteSize,
    required String cipherSha256,
    ChatAttachmentSidecar? groupSidecar,
    int? width,
    int? height,
    int? durationMs,
    String? blurhash,
  }) => ChatContent(
    kind: kind,
    attachmentId: attachmentId,
    fileName: fileName,
    mime: mime,
    byteSize: byteSize,
    width: width,
    height: height,
    durationMs: durationMs,
    blurhash: blurhash,
    attachmentChatEpoch: attachmentChatEpoch,
    attachmentGroupId: attachmentGroupId,
    attachmentWelcome: attachmentWelcome,
    attachmentMemberIdentities: attachmentMemberIdentities,
    senderIdentity: senderIdentity,
    attachmentChunkCount: attachmentChunkCount,
    plainSha256: plainSha256,
    cipherByteSize: cipherByteSize,
    cipherSha256: cipherSha256,
    groupSidecar: groupSidecar,
  );

  final ChatMessageKind kind;
  final String? text;
  final String? attachmentId;
  final String? fileName;
  final String? mime;
  final int? byteSize;
  final int? width;
  final int? height;
  final int? durationMs;
  final String? blurhash;
  final String? packId;
  final String? stickerId;
  final WalletTransferReference? transfer;
  final int? attachmentChatEpoch;
  final String? attachmentGroupId;
  final String? attachmentWelcome;
  final List<String>? attachmentMemberIdentities;
  final String? senderIdentity;
  final int? attachmentChunkCount;
  final String? plainSha256;
  final int? cipherByteSize;
  final String? cipherSha256;
  final ChatAttachmentSidecar? groupSidecar;

  bool get isMedia =>
      kind == ChatMessageKind.image ||
      kind == ChatMessageKind.video ||
      kind == ChatMessageKind.file ||
      kind == ChatMessageKind.audio;

  String get summary {
    if (kind == ChatMessageKind.image) return '[图片]';
    if (kind == ChatMessageKind.video) return '[视频]';
    if (kind == ChatMessageKind.audio) return '[语音]';
    if (kind == ChatMessageKind.file) {
      return '[文件] ${fileName ?? ''}'.trim();
    }
    if (kind == ChatMessageKind.sticker) return '[贴纸]';
    if (kind == ChatMessageKind.transfer) return '链上转账';
    return text ?? '';
  }
}

/// 将已校验的内容与它的编码正文一起传给加密和持久化。
final class ChatPayload {
  const ChatPayload._(this.wire, this.content);

  factory ChatPayload.decode(String wire) =>
      ChatPayload._(wire, ChatPayloadCodec.decode(wire));

  factory ChatPayload.encode(ChatContent content) =>
      ChatPayload._(ChatPayloadCodec.encode(content), content);

  final String wire;
  final ChatContent content;
}

/// 基础内容和媒体Protobuf载荷共用的规范base64url线上表示。 / One canonical base64url wire target for basic and media protobuf payloads.
final class ChatPayloadCodec {
  const ChatPayloadCodec._();

  static String encode(ChatContent content) {
    if (content.isMedia) {
      final media = MediaContent(
        kind: _wireMediaKind(content.kind),
        groupSidecar: content.groupSidecar,
        attachmentId: content.attachmentId ?? '',
        fileName: content.fileName ?? '',
        mime: content.mime ?? '',
        byteSize: content.byteSize ?? 0,
        width: content.width,
        height: content.height,
        durationMs: content.durationMs,
        blurhash: content.blurhash,
        attachmentChatEpoch: content.attachmentChatEpoch ?? -1,
        attachmentGroupId: content.attachmentGroupId ?? '',
        attachmentWelcome:
            content.groupSidecar != null && (content.attachmentWelcome?.isEmpty ?? true)
            ? const []
            : _decodeWire(content.attachmentWelcome ?? ''),
        attachmentMemberIdentities:
            content.attachmentMemberIdentities ?? const [],
        senderIdentity: content.senderIdentity ?? '',
        attachmentChunkCount: content.attachmentChunkCount ?? 0,
        plainSha256: _decodeHex(
          content.plainSha256 ?? '',
          field: 'plain_sha256',
          expectedBytes: 32,
        ),
        cipherByteSize: content.cipherByteSize ?? 0,
        cipherSha256: _decodeHex(
          content.cipherSha256 ?? '',
          field: 'cipher_sha256',
          expectedBytes: 32,
        ),
      );
      return _encodeWire(MediaContentCodec.encode(media));
    }

    late final BasicContent basic;
    if (content.kind == ChatMessageKind.sticker) {
      basic = BasicContent.sticker(
        packId: content.packId ?? '',
        stickerId: content.stickerId ?? '',
      );
    } else if (content.kind == ChatMessageKind.text) {
      basic = BasicContent.textInput(content.text ?? '');
    } else if (content.kind == ChatMessageKind.transfer &&
        content.transfer != null) {
      basic = BasicContent.transfer(content.transfer!);
    } else {
      throw const FormatException('unsupported chat content kind');
    }
    return _encodeWire(BasicContentCodec.encode(basic));
  }

  static ChatContent decode(String encoded) {
    final bytes = _decodeWire(encoded);
    try {
      // BasicPayload 和 MediaPayload 的外层字段号互斥。
      final field = CodedBufferReader(bytes).readTag() >>> 3;
      return switch (field) {
        >= 1 && <= 4 => _fromBasic(BasicContentCodec.decode(bytes)),
        >= 16 && <= 19 => _fromMedia(MediaContentCodec.decode(bytes)),
        _ => throw const FormatException('invalid chat payload'),
      };
    } on Object {
      throw const FormatException('invalid chat payload');
    }
  }

  static ChatContent _fromBasic(BasicContent content) {
    if (content.kind == BasicContentKind.transfer) {
      return ChatContent.transfer(content.transfer!);
    }
    if (content.kind == BasicContentKind.sticker) {
      return ChatContent.sticker(
        packId: content.packId ?? '',
        stickerId: content.stickerId ?? '',
      );
    }
    return ChatContent.text(content.value ?? '');
  }

  static ChatContent _fromMedia(MediaContent content) => ChatContent.media(
    kind: _messageMediaKind(content.kind),
    groupSidecar: content.groupSidecar,
    attachmentId: content.attachmentId,
    fileName: content.fileName,
    mime: content.mime,
    byteSize: content.byteSize,
    width: content.width,
    height: content.height,
    durationMs: content.durationMs,
    blurhash: content.blurhash,
    attachmentChatEpoch: content.attachmentChatEpoch,
    attachmentGroupId: content.attachmentGroupId,
    attachmentWelcome: _encodeWire(content.attachmentWelcome),
    attachmentMemberIdentities: content.attachmentMemberIdentities,
    senderIdentity: content.senderIdentity,
    attachmentChunkCount: content.attachmentChunkCount,
    plainSha256: _encodeHex(content.plainSha256),
    cipherByteSize: content.cipherByteSize,
    cipherSha256: _encodeHex(content.cipherSha256),
  );

  static MediaContentKind _wireMediaKind(ChatMessageKind kind) {
    if (kind == ChatMessageKind.image) return MediaContentKind.image;
    if (kind == ChatMessageKind.video) return MediaContentKind.video;
    if (kind == ChatMessageKind.file) return MediaContentKind.file;
    if (kind == ChatMessageKind.audio) return MediaContentKind.audio;
    throw const FormatException('chat content is not media');
  }

  static ChatMessageKind _messageMediaKind(MediaContentKind kind) {
    switch (kind) {
      case MediaContentKind.image:
        return ChatMessageKind.image;
      case MediaContentKind.video:
        return ChatMessageKind.video;
      case MediaContentKind.file:
        return ChatMessageKind.file;
      case MediaContentKind.audio:
        return ChatMessageKind.audio;
    }
  }
}

String _encodeWire(List<int> bytes) =>
    base64UrlEncode(bytes).replaceAll('=', '');

List<int> _decodeWire(String encoded) {
  if (encoded.isEmpty ||
      encoded.trim() != encoded ||
      encoded.contains('=') ||
      encoded.contains(RegExp(r'\s'))) {
    throw const FormatException('chat payload is not canonical base64url');
  }
  try {
    final padding = '=' * ((4 - encoded.length % 4) % 4);
    final bytes = base64Url.decode('$encoded$padding');
    if (_encodeWire(bytes) != encoded) {
      throw const FormatException('chat payload is not canonical base64url');
    }
    return bytes;
  } on FormatException {
    rethrow;
  } on Object {
    throw const FormatException('chat payload is not valid base64url');
  }
}

List<int> _decodeHex(
  String encoded, {
  required String field,
  required int expectedBytes,
}) {
  if (encoded.length != expectedBytes * 2 ||
      !RegExp(r'^[0-9a-f]+$').hasMatch(encoded)) {
    throw FormatException('$field is not canonical lowercase hex');
  }
  return List<int>.generate(
    expectedBytes,
    (index) =>
        int.parse(encoded.substring(index * 2, index * 2 + 2), radix: 16),
    growable: false,
  );
}

String _encodeHex(List<int> bytes) =>
    bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();

// 从现有密文消息字段计算确定性消息标识。 / Calculate the deterministive message identification from the existing cidtext message field.

/// 根据当前密文消息的既有字段生成确定性 ID，不引入额外操作编号。 / Generate a deterministic ID based on the existing fields of the current cidtext message, without introducing additional operation numbers.
final class MessageId {
  MessageId._();

  static String derive({
    required String conversationId,
    required String senderUserId,
    required String recipientUserId,
    required int createdAtMillis,
    required List<int> encryptedMessage,
  }) {
    if (conversationId.isEmpty ||
        senderUserId.isEmpty ||
        recipientUserId.isEmpty ||
        createdAtMillis < 0 ||
        encryptedMessage.isEmpty) {
      throw ArgumentError('生成消息 ID 所需字段不完整');
    }
    final bytes = BytesBuilder(copy: false);
    _addField(bytes, utf8.encode('Chat Message'));
    _addField(bytes, utf8.encode(conversationId));
    _addField(bytes, utf8.encode(senderUserId));
    _addField(bytes, utf8.encode(recipientUserId));
    final time = ByteData(8)..setInt64(0, createdAtMillis, Endian.big);
    _addField(bytes, time.buffer.asUint8List());
    _addField(bytes, encryptedMessage);
    return crypto.sha256.convert(bytes.takeBytes()).toString();
  }

  static void _addField(BytesBuilder target, List<int> value) {
    final length = ByteData(4)..setUint32(0, value.length, Endian.big);
    target
      ..add(length.buffer.asUint8List())
      ..add(value);
  }
}

// 严格编解码聊天基础内容与MLS媒体描述。 / Strictly code and decode the basic content of the chat and MLS media description.

// 严格编解码私聊和群聊共用的基础文本、表情及贴纸内容。 / Strictly code and decode the basic text, expression and sticker content shared by private chat and group chat.

/// 第一类应用消息的闭集，媒体和通话各走所属协议。 / Closed set of basic application messages. Media and calls use their own protocols.
enum BasicContentKind { text, emoji, sticker, transfer }

/// 私聊和群聊共用的第一类消息内容模型。 / The first type of message content model shared by private chat and group chat.
final class BasicContent {
  const BasicContent._({
    required this.kind,
    this.value,
    this.packId,
    this.stickerId,
    this.transfer,
  });

  factory BasicContent.text(String value) =>
      BasicContent._(kind: BasicContentKind.text, value: value);

  factory BasicContent.emoji(String value) =>
      BasicContent._(kind: BasicContentKind.emoji, value: value);

  /// 输入框中的纯 emoji 自动进入 emoji 分支，其余内容进入文本分支。 / The pure emoji in the input box automatically enters the emoji branch, and the rest of the content enters the text branch.
  factory BasicContent.textInput(String value) =>
      isEmojiOnly(value) ? BasicContent.emoji(value) : BasicContent.text(value);

  factory BasicContent.sticker({
    required String packId,
    required String stickerId,
  }) => BasicContent._(
    kind: BasicContentKind.sticker,
    packId: packId,
    stickerId: stickerId,
  );

  factory BasicContent.transfer(WalletTransferReference transfer) =>
      BasicContent._(kind: BasicContentKind.transfer, transfer: transfer);

  final BasicContentKind kind;
  final String? value;
  final String? packId;
  final String? stickerId;
  final WalletTransferReference? transfer;

  static bool isEmojiOnly(String value) {
    if (value.isEmpty) return false;
    final runes = value.runes.toList(growable: false);
    final hasKeycap = runes.contains(0x20e3);
    var hasEmoji = false;
    for (final rune in runes) {
      if (rune == 0x200d ||
          rune == 0xfe0f ||
          rune == 0x20e3 ||
          (rune >= 0x1f3fb && rune <= 0x1f3ff)) {
        continue;
      }
      if (hasKeycap &&
          (rune == 0x23 || rune == 0x2a || (rune >= 0x30 && rune <= 0x39))) {
        hasEmoji = true;
        continue;
      }
      final emoji =
          (rune >= 0x1f000 && rune <= 0x1faff) ||
          (rune >= 0x2600 && rune <= 0x27ff) ||
          (rune >= 0x2300 && rune <= 0x23ff) ||
          rune == 0x00a9 ||
          rune == 0x00ae ||
          rune == 0x2122 ||
          rune == 0x3030 ||
          rune == 0x303d ||
          rune == 0x3297 ||
          rune == 0x3299;
      if (!emoji) return false;
      hasEmoji = true;
    }
    return hasEmoji;
  }
}

/// 第一类消息唯一 protobuf 编解码器，所有非法结构均失败关闭。 / The first type of message is the only protobuf codec, and all illegal structures fail to shut down.
final class BasicContentCodec {
  BasicContentCodec._();

  static const int maxTextBytes = 16 * 1024;
  static const int maxEmojiBytes = 256;
  static const int maxPayloadBytes = 64 * 1024;
  static final RegExp _stickerId = RegExp(r'^[A-Za-z0-9._-]{1,64}$');

  static Uint8List encode(BasicContent content) {
    _validate(content);
    final payload = switch (content.kind) {
      BasicContentKind.text => protocol.BasicPayload(
        text: protocol.TextContent(value: content.value),
      ),
      BasicContentKind.emoji => protocol.BasicPayload(
        emoji: protocol.EmojiContent(value: content.value),
      ),
      BasicContentKind.sticker => protocol.BasicPayload(
        sticker: protocol.StickerContent(
          packId: content.packId,
          stickerId: content.stickerId,
        ),
      ),
      BasicContentKind.transfer => protocol.BasicPayload(
        transfer: _encodeTransfer(content.transfer!),
      ),
    };
    final encoded = Uint8List.fromList(payload.writeToBuffer());
    if (encoded.length > maxPayloadBytes) {
      throw const FormatException('第一类消息超过最大载荷');
    }
    return encoded;
  }

  static BasicContent decode(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > maxPayloadBytes) {
      throw const FormatException('第一类消息载荷大小不合法');
    }
    late final protocol.BasicPayload payload;
    try {
      payload = protocol.BasicPayload.fromBuffer(bytes);
    } on Object {
      throw const FormatException('第一类消息不是合法 protobuf');
    }
    if (payload.unknownFields.isNotEmpty) {
      throw const FormatException('第一类消息包含未知字段');
    }
    final content = switch (payload.whichContent()) {
      protocol.BasicPayload_Content.text => _decodeText(payload.text),
      protocol.BasicPayload_Content.emoji => _decodeEmoji(payload.emoji),
      protocol.BasicPayload_Content.sticker => _decodeSticker(payload.sticker),
      protocol.BasicPayload_Content.transfer => _decodeTransfer(
        payload.transfer,
      ),
      protocol.BasicPayload_Content.notSet => throw const FormatException(
        '第一类消息内容类型缺失',
      ),
    };
    _validate(content);
    return content;
  }

  static BasicContent _decodeText(protocol.TextContent value) {
    _rejectUnknown(value);
    return BasicContent.text(value.value);
  }

  static BasicContent _decodeEmoji(protocol.EmojiContent value) {
    _rejectUnknown(value);
    return BasicContent.emoji(value.value);
  }

  static BasicContent _decodeSticker(protocol.StickerContent value) {
    _rejectUnknown(value);
    return BasicContent.sticker(
      packId: value.packId,
      stickerId: value.stickerId,
    );
  }

  static protocol.TransferContent _encodeTransfer(
    WalletTransferReference transfer,
  ) => protocol.TransferContent(
    genesisHash: transfer.genesisHash,
    txHash: transfer.txHash,
    payerAccount: transfer.payerAccount,
    recipientAccount: transfer.recipientAccount,
    amountFen: transfer.amountFen.toString(),
  );

  static BasicContent _decodeTransfer(protocol.TransferContent value) {
    _rejectUnknown(value);
    if (!RegExp(r'^[1-9][0-9]{0,38}$').hasMatch(value.amountFen)) {
      throw const FormatException('链上转账金额不是规范十进制分');
    }
    return BasicContent.transfer(
      WalletTransferReference(
        genesisHash: value.genesisHash,
        txHash: value.txHash,
        payerAccount: value.payerAccount,
        recipientAccount: value.recipientAccount,
        amountFen: BigInt.parse(value.amountFen),
      ),
    );
  }

  static void _rejectUnknown(GeneratedMessage message) {
    if (message.unknownFields.isNotEmpty) {
      throw const FormatException('第一类消息子结构包含未知字段');
    }
  }

  static void _validate(BasicContent content) {
    switch (content.kind) {
      case BasicContentKind.text:
        final value = content.value ?? '';
        final length = utf8.encode(value).length;
        if (length == 0 || length > maxTextBytes) {
          throw const FormatException('文本消息大小不合法');
        }
      case BasicContentKind.emoji:
        final value = content.value ?? '';
        final length = utf8.encode(value).length;
        if (length == 0 ||
            length > maxEmojiBytes ||
            !BasicContent.isEmojiOnly(value)) {
          throw const FormatException('emoji 消息内容不合法');
        }
      case BasicContentKind.sticker:
        if (!_stickerId.hasMatch(content.packId ?? '') ||
            !_stickerId.hasMatch(content.stickerId ?? '')) {
          throw const FormatException('贴纸标识不合法');
        }
      case BasicContentKind.transfer:
        assert(content.transfer != null);
    }
  }
}

/// 已完成端到端解密与严格协议校验的私聊第一类消息。 / The first type of private chat message with end-to-end decryption and strict protocol verification has been completed.
final class DirectMessageInbound {
  const DirectMessageInbound({
    required this.conversationId,
    required this.content,
  });

  final String conversationId;
  final BasicContent content;
}

// 严格编解码MLS媒体附件描述并校验文件组和实际收件设备。 / Strictly code and decode the description of MLS media attachments and verify the file group and the actual receiving device.

enum MediaContentKind { image, video, file, audio }

/// 普通MLS消息内的唯一附件描述；文件组与实际设备叶子均须严格核验。 / The only attachment description in the ordinary MLS message; both the file group and the actual equipment leaf must be strictly verified.
/// App保留选择、压缩和展示策略，聊天包拥有 MLS 线格式及体积界限。 / The app retains selection, compression and display strategies, and the chat package has MLS line format and volume boundaries.
final class MediaContent {
  factory MediaContent({
    required MediaContentKind kind,
    required String attachmentId,
    required String fileName,
    required String mime,
    required int byteSize,
    required int attachmentChatEpoch,
    required String attachmentGroupId,
    required List<int> attachmentWelcome,
    required List<String> attachmentMemberIdentities,
    required String senderIdentity,
    required int attachmentChunkCount,
    required List<int> plainSha256,
    required int cipherByteSize,
    required List<int> cipherSha256,
    ChatAttachmentSidecar? groupSidecar,
    int? width,
    int? height,
    int? durationMs,
    String? blurhash,
  }) => MediaContent._(
    kind: kind,
    groupSidecar: groupSidecar,
    attachmentId: attachmentId,
    fileName: fileName,
    mime: mime,
    byteSize: byteSize,
    attachmentChatEpoch: attachmentChatEpoch,
    attachmentGroupId: attachmentGroupId,
    attachmentWelcome: List<int>.unmodifiable(attachmentWelcome),
    attachmentMemberIdentities: List<String>.unmodifiable(
      attachmentMemberIdentities,
    ),
    senderIdentity: senderIdentity,
    attachmentChunkCount: attachmentChunkCount,
    plainSha256: List<int>.unmodifiable(plainSha256),
    cipherByteSize: cipherByteSize,
    cipherSha256: List<int>.unmodifiable(cipherSha256),
    width: width,
    height: height,
    durationMs: durationMs,
    blurhash: blurhash,
  );

  const MediaContent._({
    required this.kind,
    required this.groupSidecar,
    required this.attachmentId,
    required this.fileName,
    required this.mime,
    required this.byteSize,
    required this.attachmentChatEpoch,
    required this.attachmentGroupId,
    required this.attachmentWelcome,
    required this.attachmentMemberIdentities,
    required this.senderIdentity,
    required this.attachmentChunkCount,
    required this.plainSha256,
    required this.cipherByteSize,
    required this.cipherSha256,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.blurhash,
  });

  final MediaContentKind kind;
  final ChatAttachmentSidecar? groupSidecar;
  final String attachmentId;
  final String fileName;
  final String mime;
  final int byteSize;
  final int? width;
  final int? height;
  final int? durationMs;
  final String? blurhash;
  final int attachmentChatEpoch;
  final String attachmentGroupId;
  final List<int> attachmentWelcome;
  final List<String> attachmentMemberIdentities;
  final String senderIdentity;
  final int attachmentChunkCount;
  final List<int> plainSha256;
  final int cipherByteSize;
  final List<int> cipherSha256;
}

final class MediaContentCodec {
  const MediaContentCodec._();

  static const int maxWireBytes = 64 * 1024;
  static const int _maxUint32 = 0xffffffff;
  static final RegExp _attachmentId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static final RegExp _mime = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*$',
  );

  static List<int> encode(MediaContent content) {
    _validate(content);
    final descriptor = protocol.MediaDescriptor()
      ..attachmentId = content.attachmentId
      ..fileName = content.fileName
      ..mime = content.mime
      ..byteSize = Int64(content.byteSize)
      ..attachmentChatEpoch = Int64(content.attachmentChatEpoch)
      ..attachmentGroupId = content.attachmentGroupId
      ..attachmentWelcome = content.attachmentWelcome
      ..attachmentMemberIdentities.addAll(content.attachmentMemberIdentities)
      ..senderIdentity = content.senderIdentity
      ..attachmentChunkCount = content.attachmentChunkCount
      ..plainSha256 = content.plainSha256
      ..cipherByteSize = Int64(content.cipherByteSize)
      ..cipherSha256 = content.cipherSha256;
    if (content.groupSidecar case final sidecar?) {
      descriptor
        ..groupSidecarSize = sidecar.size
        ..groupSidecarSha256 = _decodeHex(sidecar.sha256, field: 'group_sidecar_sha256', expectedBytes: 32)
        ..groupRosterSha256 = _decodeHex(sidecar.rosterSha256, field: 'group_roster_sha256', expectedBytes: 32);
    }
    if (content.width case final value?) descriptor.width = value;
    if (content.height case final value?) descriptor.height = value;
    if (content.durationMs case final value?) descriptor.durationMs = value;
    if (content.blurhash case final value?) descriptor.blurhash = value;

    final payload = protocol.MediaPayload();
    switch (content.kind) {
      case MediaContentKind.image:
        payload.image = descriptor;
      case MediaContentKind.video:
        payload.video = descriptor;
      case MediaContentKind.file:
        payload.file = descriptor;
      case MediaContentKind.audio:
        payload.audio = descriptor;
    }
    final bytes = payload.writeToBuffer();
    if (bytes.length > maxWireBytes) {
      throw const FormatException('media payload exceeds the wire limit');
    }
    return bytes;
  }

  static MediaContent decode(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > maxWireBytes) {
      throw const FormatException('invalid media payload size');
    }
    late final protocol.MediaPayload payload;
    try {
      payload = protocol.MediaPayload.fromBuffer(bytes);
    } on Object {
      throw const FormatException('invalid media payload');
    }
    if (payload.unknownFields.isNotEmpty ||
        !_sameBytes(bytes, payload.writeToBuffer())) {
      throw const FormatException('non-canonical media payload');
    }

    late final MediaContentKind kind;
    late final protocol.MediaDescriptor descriptor;
    switch (payload.whichContent()) {
      case protocol.MediaPayload_Content.image:
        kind = MediaContentKind.image;
        descriptor = payload.image;
      case protocol.MediaPayload_Content.video:
        kind = MediaContentKind.video;
        descriptor = payload.video;
      case protocol.MediaPayload_Content.file:
        kind = MediaContentKind.file;
        descriptor = payload.file;
      case protocol.MediaPayload_Content.audio:
        kind = MediaContentKind.audio;
        descriptor = payload.audio;
      case protocol.MediaPayload_Content.notSet:
        throw const FormatException('media payload has no content');
    }
    if (descriptor.unknownFields.isNotEmpty) {
      throw const FormatException('media descriptor has unknown fields');
    }
    final hasSidecar = descriptor.groupSidecarSize != 0 ||
        descriptor.groupSidecarSha256.isNotEmpty || descriptor.groupRosterSha256.isNotEmpty;
    final content = MediaContent(
      kind: kind,
      groupSidecar: hasSidecar ? (
        size: descriptor.groupSidecarSize,
        sha256: _encodeHex(descriptor.groupSidecarSha256),
        rosterSha256: _encodeHex(descriptor.groupRosterSha256),
      ) : null,
      attachmentId: descriptor.attachmentId,
      fileName: descriptor.fileName,
      mime: descriptor.mime,
      byteSize: descriptor.byteSize.toInt(),
      width: descriptor.width == 0 ? null : descriptor.width,
      height: descriptor.height == 0 ? null : descriptor.height,
      durationMs: descriptor.durationMs == 0 ? null : descriptor.durationMs,
      blurhash: descriptor.blurhash.isEmpty ? null : descriptor.blurhash,
      attachmentChatEpoch: descriptor.attachmentChatEpoch.toInt(),
      attachmentGroupId: descriptor.attachmentGroupId,
      attachmentWelcome: descriptor.attachmentWelcome,
      attachmentMemberIdentities: descriptor.attachmentMemberIdentities,
      senderIdentity: descriptor.senderIdentity,
      attachmentChunkCount: descriptor.attachmentChunkCount,
      plainSha256: descriptor.plainSha256,
      cipherByteSize: descriptor.cipherByteSize.toInt(),
      cipherSha256: descriptor.cipherSha256,
    );
    _validate(content);
    return content;
  }

  static bool _validAudience(MediaContent content, List<String> members, List<String> sorted) {
    if (content.groupSidecar case final sidecar?) {
      final validHash = RegExp(r'^[0-9a-f]{64}$');
      return content.attachmentWelcome.isEmpty && members.isEmpty &&
          sidecar.size > 0 && sidecar.size <= chatGroupWireMaxBytes &&
          validHash.hasMatch(sidecar.sha256) && validHash.hasMatch(sidecar.rosterSha256);
    }
    return content.attachmentWelcome.isNotEmpty && content.attachmentWelcome.length <= 48 * 1024 &&
        members.length >= 2 && members.length <= 1989 && members.toSet().length == members.length &&
        members.contains(content.senderIdentity) && _sameStrings(members, sorted) &&
        members.every((m) => RegExp(r'^[^:\x00-\x20]{1,256}:[0-9a-f]{64}$').hasMatch(m));
  }

  static void _validate(MediaContent content) {
    if (!_attachmentId.hasMatch(content.attachmentId)) {
      throw const FormatException('invalid attachment id');
    }
    final fileNameBytes = utf8.encode(content.fileName);
    if (fileNameBytes.isEmpty ||
        fileNameBytes.length > 255 ||
        content.fileName.contains('/') ||
        content.fileName.contains('\\') ||
        content.fileName.contains('\u0000')) {
      throw const FormatException('invalid attachment file name');
    }
    if (!_mime.hasMatch(content.mime)) {
      throw const FormatException('invalid attachment MIME type');
    }
    if (content.byteSize <= 0 || content.cipherByteSize <= content.byteSize) {
      throw const FormatException('invalid attachment byte size');
    }
    final members = content.attachmentMemberIdentities;
    final sorted = [...members]..sort();
    if (content.attachmentChatEpoch < 0 ||
        content.attachmentChatEpoch > 9007199254740991 ||
        content.byteSize > 9007199254740991 ||
        content.attachmentChunkCount > _maxUint32 ||
        utf8.encode(content.attachmentGroupId).length > 320 ||
        [
          content.attachmentWelcome,
          content.plainSha256,
          content.cipherSha256,
        ].any((bytes) => bytes.any((b) => b < 0 || b > 255)) ||
        content.attachmentChunkCount !=
            (content.byteSize + 1024 * 1024 - 1) ~/ (1024 * 1024) ||
        content.cipherByteSize >
            content.byteSize + content.attachmentChunkCount * 4096 ||
        content.plainSha256.length != 32 ||
        content.cipherSha256.length != 32 ||
        content.attachmentGroupId !=
            'attachment:${content.senderIdentity}:${content.attachmentId}' ||
        !_validAudience(content, members, sorted)) {
      throw const FormatException('附件MLS合同无效');
    }
    if ((content.width == null) != (content.height == null) ||
        (content.width != null &&
            (content.width! <= 0 || content.width! > _maxUint32)) ||
        (content.height != null &&
            (content.height! <= 0 || content.height! > _maxUint32)) ||
        (content.durationMs != null &&
            (content.durationMs! <= 0 || content.durationMs! > _maxUint32)) ||
        (content.blurhash != null &&
            (content.blurhash!.isEmpty ||
                utf8.encode(content.blurhash!).length > 512))) {
      throw const FormatException('invalid attachment presentation metadata');
    }
    switch (content.kind) {
      case MediaContentKind.image:
        if (!content.mime.startsWith('image/') || content.durationMs != null) {
          throw const FormatException('invalid image descriptor');
        }
      case MediaContentKind.video:
        if (!content.mime.startsWith('video/')) {
          throw const FormatException('invalid video descriptor');
        }
      case MediaContentKind.audio:
        if (!content.mime.startsWith('audio/') ||
            content.width != null ||
            content.blurhash != null) {
          throw const FormatException('invalid audio descriptor');
        }
      case MediaContentKind.file:
        if (content.width != null ||
            content.durationMs != null ||
            content.blurhash != null) {
          throw const FormatException('invalid file descriptor');
        }
    }
  }

  static bool _sameStrings(List<String> a, List<String> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);

  static bool _sameBytes(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index += 1) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }
}

/// 已完成端到端解密与严格协议校验的私聊第二类媒体消息。 / The second type of private chat media message has been completed with end-to-end decryption and strict protocol verification.
final class DirectAttachmentInbound {
  const DirectAttachmentInbound({
    required this.conversationId,
    required this.content,
  });

  final String conversationId;
  final MediaContent content;
}

// 协调私聊加密内容、媒体及入站处理。 / Coordinate private chat encrypted content, media and inbound processing.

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

List<String> recentChatTiming() => AppLog.recentChatTiming();

/// 记录脱敏引用、耗时和固定接口的失败信息，禁止记录请求或响应正文。
void chatMessageTrace(
  String id,
  String stage,
  String code, {
  String? dispatchId,
  String? pendingId,
  int? elapsedMicros,
  SquareAuthenticationException? authenticationFailure,
}) {
  if (!AppLog.diagnosticsEnabled) return;
  String reference(String value) =>
      crypto.sha256.convert(utf8.encode(value)).toString().substring(0, 12);
  final ref = reference(id);
  final ms = DateTime.now().millisecondsSinceEpoch;
  final dispatch = dispatchId == null ? null : reference(dispatchId);
  final pending = pendingId == null ? null : reference(pendingId);
  final links =
      '${dispatch == null ? '' : ' dispatch_ref=$dispatch'}'
      '${pending == null ? '' : ' pending_ref=$pending'}';
  final safe = RegExp(r'^[a-z][a-z0-9_]{0,63}$').hasMatch(code)
      ? code
      : 'operation_failed';
  final duration = elapsedMicros == null ? '' : ' elapsed_us=$elapsedMicros';
  if (const {
        'pending_start',
        'pending_ready',
        'session_prepare_start',
        'session_prepare_end',
        'gate_requested',
        'gate_entered',
        'pending_selected',
        'group_prepare_start',
        'group_prepare_end',
        'mls_encrypt_start',
        'mls_encrypt_end',
        'queued',
        'stored',
        'frame_sent',
        'frame_received',
        'mailbox_frame_sent',
        'mailbox_frame_reply',
        'inbound_verify_start',
        'mailbox_ack_start',
        'displayed',
        'outbound_status_displayed',
        'reply',
        'upload_slot_wait',
        'upload_slot_acquired',
      }.contains(stage) ||
      elapsedMicros != null || safe != 'ok') {
    AppLog.recordChatTiming(
      ms,
      stage: stage,
      reference: ref,
      elapsedMicros: elapsedMicros,
      dispatchReference: dispatch,
      pendingReference: pending,
      code: safe,
      authentication: authenticationFailure == null ? null : (
        route: authenticationFailure.request.route,
        operation: authenticationFailure.request.name,
        status: authenticationFailure.statusCode,
        code: authenticationFailure.errorCode,
        parse: false,
      ),
    );
  }
  debugPrint(
    '[ChatMessage] side=app stage=$stage ref=$ref code=$safe '
    'ms=$ms$duration$links',
  );
}

final class _DirectWireTarget {
  const _DirectWireTarget({required this.wire, required this.recipient});

  final MlsWireMessage wire;
  final MlsMemberIdentity recipient;
}

/// 待发送的本机明文媒体(图片 / 视频 / 文件 / 语音)。 / The local plaintext media (pictures/videos/files/voice) to be sent.
///
/// 承载**源文件路径**而非整块字节:发送走流式读盘,支持最大 5GB 且不 OOM。 / Carry **source file path** instead of a whole byte: send streaming disk reading, support up to 5GB and not OOM.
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
    this.onQueued,
    this.afterIncomingStore,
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
  final Future<void> Function(List<ChatQueuedMessage>)? onQueued;
  final List<int> groupIdBytes;

  /// 应用消息已经安全落库后的独立后置任务。附件下载失败不得撤销消息或阻塞邮箱 ACK。 / An independent follow-up task after the application message is safely persisted. Attachment download failures must not undo the message or block mailbox ACKs.
  final ChatIncomingContentHandler? afterIncomingStore;

  /// 用同一份载荷加密和落盘。媒体控制由 Runtime 确认原附件已上传。
  Future<List<ChatDeliveryResult>> sendPayload({
    required String conversationId,
    required String senderUserId,
    required String senderDeviceId,
    required ChatPayload payload,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) async {
    final content = payload.content;
    final now = createdAtMillis ?? DateTime.now().millisecondsSinceEpoch;
    final nativeId = pendingLocalMessageId ?? '$conversationId:$now';
    final outbound = await _crypto.withMessage(
      nativeId,
      () => _createApplicationOutbound(
        conversationId: conversationId,
        senderDeviceId: senderDeviceId,
        plaintext: utf8.encode(payload.wire),
        messageId: nativeId,
        media: content.isMedia ? content : null,
        traceEncryption:
            content.kind == ChatMessageKind.text ||
            content.kind == ChatMessageKind.sticker,
      ),
    );
    return _deliverOutbound(
      outbound: outbound,
      conversationId: conversationId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      nowMillis: now,
      payload: payload,
      pendingLocalMessageId: pendingLocalMessageId,
    );
  }

  /// 应用密文先写入消息表和设备队列，投递结果回写消息状态。 / Apply the midtext to write to the message table and device queue first, and write the message status back to the delivery result.
  Future<List<ChatDeliveryResult>> _deliverOutbound({
    required List<_DirectWireTarget> outbound,
    required String conversationId,
    required String senderUserId,
    required String senderDeviceId,
    required int nowMillis,
    required ChatPayload payload,
    String? pendingLocalMessageId,
  }) async {
    final messageKind = payload.content.kind;
    final queued = <({EncryptedMessage message, List<int> messageBytes})>[];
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
          plaintext: payload.wire,
          parsed: payload,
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
      if (messageKind == ChatMessageKind.text) {
        chatMessageTrace(
          message.messageId,
          'queued',
          'ok',
          pendingId: pendingLocalMessageId,
        );
      }
      index += 1;
    }
    await _crypto.acknowledgeMessage(
      pendingLocalMessageId ?? '$conversationId:$nowMillis',
    );

    final queuedHandler = onQueued;
    if (queuedHandler != null) {
      await queuedHandler([
        for (final item in queued)
          ChatQueuedMessage(
            messageId: item.message.messageId,
            recipientUserId: item.message.recipientUserId,
            messageBytes: item.messageBytes,
          ),
      ]);
      return const <ChatDeliveryResult>[];
    }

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
          chatMessageTrace(
            item.message.messageId,
            'delivery_failed',
            error is ChatConnectionException
                ? error.code
                : _safeTraceError(error),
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
      final storageTimer = content.kind == ChatMessageKind.text && AppLog.diagnosticsEnabled
          ? (Stopwatch()..start())
          : null;
      await _store.saveIncomingMessage(
        bindingToken: _bindingToken,
        ownerUserId: _ownerUserId,
        currentAccountId: _currentAccountId,
        message: message,
        messageBytes: messageBytes,
        messageKind: content.kind,
        plaintext: plaintext,
      );
      if (content.kind == ChatMessageKind.text) {
        chatMessageTrace(
          message.messageId,
          'stored',
          'ok',
          elapsedMicros: storageTimer?.elapsedMicroseconds,
        );
      }
      await _crypto.acknowledgeMessage(message.messageId);
      await _ackPendingInbound(message.messageId);
      final postStore = afterIncomingStore?.call(message, content);
      if (postStore != null) {
        unawaited(
          postStore.catchError((Object error) {
            // 附件是消息落库后的独立资源；失败只保留附件待重试，不能反向毒化邮箱。 / Attachments are independent resources processed after message persistence. On failure, leave only the attachment pending for retry; never poison mailbox processing.
            chatMessageTrace(
              message.messageId,
              'attachment_receive_deferred_failed',
              _safeTraceError(error),
            );
          }),
        );
      }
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
      chatMessageTrace(
        message.messageId,
        'receive_failed',
        chatDiagnosticCode(error),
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
    bool traceEncryption = false,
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
    if (traceEncryption) chatMessageTrace(messageId, 'mls_encrypt_start', 'ok');
    late final MlsWireMessage wire;
    try {
      wire = await _crypto.groupCreateMessage(group, plaintext);
    } catch (error) {
      if (traceEncryption) {
        chatMessageTrace(
          messageId,
          'mls_encrypt_end',
          error is ChatConnectionException
              ? error.code
              : _safeTraceError(error),
        );
      }
      rethrow;
    }
    if (traceEncryption) chatMessageTrace(messageId, 'mls_encrypt_end', 'ok');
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
    final timer = traceEncryption ? (Stopwatch()..start()) : null;
    Object? failure;
    try {
      final recipients = membersFromMemberIdentities(
        await _crypto.messageMemberIdentities(group, messageId),
      ).where(
        (member) =>
            member.wireValue != '$_ownerUserId:$senderDeviceId' &&
            (recovery == null || recovery.contains(member.wireValue)),
      ).map(
        (member) => _DirectWireTarget(wire: envelope, recipient: member),
      ).toList();
      if (recipients.isEmpty ||
          recovery != null && recipients.length != recovery.length) {
        throw StateError('MLS 私聊缺少待投递的接收设备');
      }
      return recipients;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      if (timer != null) {
        chatMessageTrace(
          messageId,
          'direct_recipients',
          failure == null ? 'ok' : chatDiagnosticCode(failure),
          elapsedMicros: timer.elapsedMicroseconds,
        );
      }
    }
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
  /// 保留 MLS 已确认的暂存前缀。调用方核验最终缓存后负责清理。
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
    if (byteSize > maxByteSize) return null;
    return importAttachmentFileToCache(
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: fileName,
      contentType: contentType,
      sourcePath: tempFilePath,
      byteSize: byteSize,
      moveSource: false,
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

// 展示消息、媒体和群发送者信息。 / Display messages, media and group sender information.

// 将本机消息转换为聊天气泡模型，连接头像和媒体缓存展示。 / Convert local messages into chat bubble models, and connect avatars and media cache display.

typedef ChatGroupSenderBuilder =
    Widget Function(BuildContext context, String userId);
typedef ChatAvatarBuilder =
    Widget Function(BuildContext context, String userId);

/// 可复用的私聊与群聊消息视口，覆盖全部消息类别。 / Reusable direct/group message viewport, including all message categories.
class ChatMessageListView extends StatefulWidget {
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
    this.onVoiceFileAction,
  });

  static const double avatarSize = 32;

  final String currentUserId;
  final ChatController chatController;
  final Future<void> Function(String text) onMessageSend;
  final Future<User> Function(String userId) resolveUser;
  final Widget Function(BuildContext context) composerBuilder;
  final Future<ChatDownloadedAttachment?> Function(String controlPlaintext)
  onDownloadAttachment;
  final Future<void> Function() onMessagesChanged;
  final bool isGroup;
  final ChatGroupSenderBuilder? groupSenderBuilder;
  final ChatAvatarBuilder? avatarBuilder;
  final void Function(String messageId, String control, bool outgoing)?
  onVoiceFileAction;

  @override
  State<ChatMessageListView> createState() => _ChatMessageListViewState();
}

class _ChatMessageListViewState extends State<ChatMessageListView> {
  static const double _avatarGap = 8;
  static const double _tailWidth = 6;
  static const _bubbleRadius = Radius.circular(6);
  final _scroll = ScrollController(keepScrollOffset: false);
  final _viewingHistory = ValueNotifier(false);
  bool _scrollingTowardHistory = false;
  final _displayed = <String>{};

  bool _trackHistory(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification) {
      _scrollingTowardHistory = notification.direction == ScrollDirection.reverse;
    }
    if (notification is ScrollUpdateNotification ||
        notification is ScrollEndNotification) {
      final metrics = notification.metrics;
      if (metrics.pixels <= metrics.minScrollExtent + 1) {
        _viewingHistory.value = false;
      } else if (_scrollingTowardHistory &&
          notification is ScrollUpdateNotification) {
        _viewingHistory.value = true;
      }
    }
    return false;
  }

  @override
  void dispose() {
    _viewingHistory.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _trackHistory,
      child: Chat(
        currentUserId: widget.currentUserId,
        chatController: widget.chatController,
        onMessageSend: (text) => unawaited(widget.onMessageSend(text)),
        backgroundColor: AppTheme.scaffoldBg,
        builders: Builders(
          // 两端从最新消息端布局，首批历史迟到时也以该端为锚点。
          chatAnimatedListBuilder: (context, itemBuilder) => ChatAnimatedList(
            itemBuilder: itemBuilder,
            reversed: true,
            scrollController: _scroll,
          ),
          scrollToBottomBuilder: (context, animation, onPressed) =>
              ValueListenableBuilder<bool>(
                valueListenable: _viewingHistory,
                builder: (context, visible, _) => visible
                    ? ScrollToBottom(animation: animation, onPressed: onPressed)
                    : const SizedBox.shrink(),
              ),
          chatMessageBuilder: _buildMessage,
          textMessageBuilder: _buildTextMessage,
          imageMessageBuilder: _buildImageMessage,
          videoMessageBuilder: _buildVideoMessage,
          fileMessageBuilder: _buildFileMessage,
          audioMessageBuilder: _buildAudioMessage,
          customMessageBuilder: _buildCustomMessage,
          composerBuilder: widget.composerBuilder,
          emptyChatListBuilder: (context) => const SizedBox.shrink(),
        ),
        resolveUser: widget.resolveUser,
      ),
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
    final avatar = widget.avatarBuilder?.call(context, message.authorId);
    final hasTail = avatar != null &&
        (message is TextMessage ||
            message is ImageMessage ||
            message is VideoMessage ||
            message is AudioMessage ||
            message is FileMessage ||
            message.metadata?['transfer_payload'] is String);
    final gap = AppLayout.scaled(
      context,
      _avatarGap - (hasTail ? _tailWidth : 0),
    );
    final content = hasTail
        ? LayoutBuilder(
            builder: (context, constraints) => ConstrainedBox(
              // 另一侧也留出头像及间距，使长气泡的边界在不同消息行对齐。
              constraints: BoxConstraints(
                maxWidth: math.max(
                  0.0,
                  constraints.maxWidth -
                      AppLayout.scaled(context, ChatMessageListView.avatarSize + _avatarGap),
                ),
              ),
              child: child,
            ),
          )
        : child;
    final row = ChatMessage(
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
        child: content,
      ),
    );
    if (!AppLog.diagnosticsEnabled || _displayed.contains(message.id)) {
      return row;
    }
    final stage = isSentByMe
        ? switch (message.status) {
            MessageStatus.sent || MessageStatus.delivered => 'outbound_status_displayed',
            _ => null,
          }
        : message.metadata?['direction'] == 'incoming' ? 'displayed' : null;
    final createdAt = message.createdAt;
    if (stage == null || createdAt == null ||
        DateTime.now().difference(createdAt) > const Duration(minutes: 15)) {
      return row;
    }
    final route = ModalRoute.of(context);
    return CustomPaint(
      foregroundPainter: _ChatDisplayPainter(() {
        final binding = WidgetsBinding.instance;
        if (route?.isCurrent == false ||
            binding.lifecycleState != AppLifecycleState.resumed ||
            !_displayed.add(message.id)) {
          return;
        }
        binding.addPostFrameCallback((_) {
          chatMessageTrace(message.id, stage, 'ok');
        });
      }),
      child: row,
    );
  }

  Widget _buildTextMessage(
    BuildContext context,
    TextMessage message,
    int index, {
    required bool isSentByMe,
    MessageGroupStatus? groupStatus,
  }) {
    final showSender = widget.isGroup && !isSentByMe && (groupStatus?.isFirst ?? true);
    final theme = context.watch<ChatTheme>();
    final text = SimpleTextMessage(
      message: message,
      index: index,
      borderRadius: const BorderRadius.all(_bubbleRadius),
      sentBackgroundColor: Colors.transparent,
      receivedBackgroundColor: Colors.transparent,
      sentTextStyle: theme.typography.bodyMedium.copyWith(
        color: AppTheme.textOnPrimary,
      ),
      timeStyle: isSentByMe
          ? theme.typography.labelSmall.copyWith(color: AppTheme.textOnPrimary)
          : null,
      topWidget: showSender ? _sender(context, message.authorId) : null,
    );
    return _bubble(
      context,
      isSentByMe,
      text,
      key: ValueKey('chat-text-bubble-${message.id}'),
      color: isSentByMe ? AppTheme.primary : const Color(0xFFF8BBD0),
      radius: _bubbleRadius,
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
      bubbleColor: AppTheme.surfaceCard,
      messageId: message.id,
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
            ? () => _openVideoPlayer(Navigator.of(context), message)
            : control.isEmpty
            ? null
            : () async {
                final navigator = Navigator.of(context);
                final route = ModalRoute.of(context);
                final downloaded = await widget.onDownloadAttachment(control);
                if (downloaded == null ||
                    downloaded.attachmentId !=
                        message.metadata?['attachment_id'] ||
                    downloaded.filePath.isEmpty ||
                    !navigator.mounted ||
                    route?.isCurrent != true ||
                    !widget.chatController.messages.any(
                      (current) =>
                          current is VideoMessage &&
                          current.id == message.id &&
                          current.source == downloaded.filePath,
                    )) {
                  return;
                }
                _openVideoPlayer(
                  navigator,
                  message.copyWith(source: downloaded.filePath),
                );
              },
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
      bubbleColor: AppTheme.surfaceCard,
      messageId: message.id,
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
            : () => unawaited(_openFile(
                context, control, message.metadata?['attachment_id']?.toString())),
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
              if (isSentByMe) ...[
                SizedBox(width: AppLayout.scaled(context, 8)),
                TimeAndStatus(
                  time: message.resolvedTime,
                  status: message.resolvedStatus,
                  showTime: false,
                  textStyle: TextStyle(color: AppTheme.textSecondary),
                ),
              ],
            ],
          ),
        ),
      ),
      senderId: message.authorId,
      groupStatus: groupStatus,
      bubbleColor: AppTheme.surfaceCard,
      messageId: message.id,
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
        onResolvePath: () async => control.isEmpty
            ? null
            : (await widget.onDownloadAttachment(control))?.filePath,
        onFileAction:
            control.isNotEmpty &&
                widget.onVoiceFileAction != null &&
                (isSentByMe == message.source.isNotEmpty)
            ? () => widget.onVoiceFileAction!(message.id, control, isSentByMe)
            : null,
      ),
      senderId: message.authorId,
      groupStatus: groupStatus,
      bubbleColor: isSentByMe
          ? Color.alphaBlend(
              Theme.of(context).colorScheme.secondary.withValues(alpha: 0.16),
              AppTheme.scaffoldBg,
            )
          : Theme.of(context).colorScheme.surface,
      messageId: message.id,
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
      return _bubble(
        context,
        isSentByMe,
        _TransferCard(
          transfer: ChatPayloadCodec.decode(transfer).transfer!,
          isPayer: isSentByMe,
        ),
        key: ValueKey('chat-bubble-${message.id}'),
        color: _TransferCard.background,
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
    Color? bubbleColor,
    String? messageId,
  }) {
    final content = bubbleColor == null
        ? child
        : _bubble(
            context,
            isSentByMe,
            child,
            key: ValueKey('chat-bubble-$messageId'),
            color: bubbleColor,
          );
    final showSender =
        widget.isGroup &&
        !isSentByMe &&
        senderId != null &&
        (groupStatus?.isFirst ?? true);
    if (!showSender) {
      return content;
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
        content,
      ],
    );
  }

  Widget _bubble(
    BuildContext context,
    bool isSentByMe,
    Widget child, {
    required Key key,
    required Color color,
    Radius? radius,
  }) {
    final hasAvatar = widget.avatarBuilder != null;
    final tailWidth = hasAvatar ? AppLayout.scaled(context, _tailWidth) : 0.0;
    final avatarHeight = hasAvatar
        ? AppLayout.scaled(context, ChatMessageListView.avatarSize)
        : 0.0;
    final tailOnLeft =
        isSentByMe == (Directionality.of(context) == TextDirection.rtl);
    return CustomPaint(
      key: key,
      painter: radius == null
          ? null
          : _ChatBubblePainter(
              color: color,
              radius: radius,
              tailWidth: tailWidth,
              tailCenter: avatarHeight / 2,
              tailOnLeft: tailOnLeft,
            ),
      foregroundPainter: radius != null || !hasAvatar
          ? null
          : _ChatBubblePainter(
              color: color,
              tailWidth: tailWidth,
              tailCenter: avatarHeight / 2,
              tailOnLeft: tailOnLeft,
            ),
      child: Padding(
        padding: EdgeInsets.only(
          left: tailOnLeft ? tailWidth : 0,
          right: tailOnLeft ? 0 : tailWidth,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: avatarHeight),
          child: child,
        ),
      ),
    );
  }

  Widget _sender(BuildContext context, String userId) {
    return widget.groupSenderBuilder?.call(context, userId) ??
        Text(
          userId,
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
    await widget.onDownloadAttachment(control);
    await widget.onMessagesChanged();
  }

  Future<void> _openFile(
    BuildContext context,
    String control,
    String? attachmentId,
  ) async {
    try {
      final file = await widget.onDownloadAttachment(control);
      if (!context.mounted) return;
      if (file == null) {
        throw const ChatConnectionException('attachment_open_unavailable');
      }
      if (file.contentType == 'text/plain' && file.clearByteSize <= 256 * 1024) {
        final text = utf8.decode(
          await File(file.filePath).readAsBytes(),
          allowMalformed: true,
        );
        if (!context.mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              appBar: AppBar(title: Text(file.fileName)),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: SelectableText(text),
              ),
            ),
          ),
        );
      } else {
        await const ChatAttachmentPlatform().openFile(file);
      }
    } on Object catch (error) {
      chatAttachmentTrace(attachmentId, 'file_open', error: error);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法打开文件')),
        );
      }
    }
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

  void _openVideoPlayer(NavigatorState navigator, VideoMessage message) {
    final fileName =
        message.metadata?['file_name']?.toString() ?? message.name ?? '视频';
    navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            VideoPlayerPage(filePath: message.source, fileName: fileName),
      ),
    );
  }
}

// 气泡本体与朝向头像圆心的尾尖共用一条填色轮廓。
class _ChatDisplayPainter extends CustomPainter {
  const _ChatDisplayPainter(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(covariant _ChatDisplayPainter oldDelegate) =>
      oldDelegate.onPaint != onPaint;
}

class _ChatBubblePainter extends CustomPainter {
  const _ChatBubblePainter({
    required this.color,
    this.radius,
    required this.tailWidth,
    required this.tailCenter,
    required this.tailOnLeft,
  });

  final Color color;
  final Radius? radius;
  final double tailWidth;
  final double tailCenter;
  final bool tailOnLeft;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTRB(
      tailOnLeft ? tailWidth : 0,
      0,
      tailOnLeft ? size.width : size.width - tailWidth,
      size.height,
    );
    final radius = this.radius;
    final body = radius == null
        ? Path()
        : (Path()..addRRect(RRect.fromRectAndRadius(rect, radius)));
    final paint = Paint()..color = color;
    if (tailWidth == 0) {
      canvas.drawPath(body, paint);
      return;
    }

    final direction = tailOnLeft ? 1.0 : -1.0;
    final edge = tailOnLeft ? rect.left : rect.right;
    // 原生聚合弹窗的圆肩和圆尖用同一尺度缩到头像旁，收发方向镜像。
    double x(double offset) => edge + direction * tailWidth * offset;
    double y(double offset) => tailCenter + tailWidth * offset;
    final tail = Path()
      ..moveTo(x(0.2), y(-1.28))
      ..lineTo(x(0), y(-1.28))
      ..cubicTo(x(0), y(-1.04), x(-0.12), y(-0.91), x(-0.28), y(-0.73))
      ..lineTo(x(-0.89), y(-0.22))
      ..cubicTo(x(-1.04), y(-0.10), x(-1.04), y(0.10), x(-0.89), y(0.22))
      ..lineTo(x(-0.28), y(0.73))
      ..cubicTo(x(-0.12), y(0.91), x(0), y(1.04), x(0), y(1.28))
      ..lineTo(x(0.2), y(1.28))
      ..close();
    canvas.drawPath(
      radius == null ? tail : Path.combine(PathOperation.union, body, tail),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _ChatBubblePainter old) =>
      color != old.color ||
      radius != old.radius ||
      tailWidth != old.tailWidth ||
      tailCenter != old.tailCenter ||
      tailOnLeft != old.tailOnLeft;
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

  static Color get background =>
      Color.alphaBlend(AppTheme.primary.withAlpha(26), AppTheme.surfaceCard);

  @override
  Widget build(BuildContext context) => WalletTransferRecordBuilder(
    transfer: transfer,
    isPayer: isPayer,
    builder: (context, record) {
      final radius = BorderRadius.circular(AppLayout.scaled(context, 12));
      return SizedBox(
        width: AppLayout.scaled(context, 234),
        child: Material(
          color: background,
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
  final localVoicePath = content.kind == ChatMessageKind.audio
      ? resolveLocalMediaPath?.call(content) ?? ''
      : '';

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
        source: localVoicePath,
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
  ChatMediaPathResolver? resolveLocalMediaPath,
}) {
  return messages
      .map(
        (message) => storedMessageToChatMessage(
          message,
          currentUserId: currentUserId,
          resolveLocalMediaPath: resolveLocalMediaPath,
        ),
      )
      .toList(growable: false);
}

// 定义贴纸清单、稳定标识及选择组件。 / Define the sticker list, stabilize the logo and select components.

// 定义内置贴纸分类及稳定贴纸标识。 / Define the built-in sticker classification and stabilize the sticker logo.

enum StickerCategory { smileys, gestures, hearts, celebration }

/// 单个内置贴纸。id 同时是资产文件名(不含扩展名)。 / A single built-in sticker. Id is also the asset file name (without extension).
class StickerItem {
  const StickerItem(this.id, this.category);

  final String id;
  final StickerCategory category;
}

// 维护内置Fluent贴纸清单，以包和贴纸标识定位本机资源。 / Maintain the built-in Fluent sticker list to locate local resources with bags and stickers.

/// 内置 Fluent 3D 贴纸包的**唯一清单单源**。 / **The only list source** of the built-in Fluent 3D sticker package.
///
/// 贴纸不上链、不上云、不走 WebRTC:发送只把 `(packId, stickerId)` 两个短串塞进 / Stickers don't go to the chain, don't go to the cloud, don't go WebRTC: Send only two short strings `(packId, stickerId)`
/// MLS 明文消息(见 `chat_flow.sendSticker`),接收端按 id 查本包内置 PNG 渲染。 / MLS text message (see `chat_flow.sendSticker`), the receiving end checks the built-in PNG rendering of this package by id.
/// 此文件是 id 与资产的唯一真源——面板展示、渲染解析、降级判断都只读这里;新增 / This file is the sole source of truth for IDs and assets: panel display, render-time lookup, and fallback decisions all read from it; adding
/// /删除贴纸只改这里 + `stickers/` 目录,由 `sticker_pack_test` / /Delete stickers only change here + `stickers/` directory, by `sticker_pack_test`
/// 反核对"清单 ⇔ 磁盘 png 一一对应、零孤儿"。 / Counter-check "list ⇔ disk png one-to-one correspondence, zero orphans".
///
/// 素材来自 microsoft/fluentui-emoji(MIT),3D 风格,256×256 PNG,已内置分发。 / The material comes from microsoft/fluentui-emoji(MIT), 3D style, 256×256 PNG, which has been distributed in.

/// Fluent 3D 内置贴纸包。 / Fluent 3D built-in sticker package.
class StickerPack {
  StickerPack._();

  /// 唯一内置包 id。载荷的 `pack_id` 与此比对,不匹配即渲染降级。 / The only built-in package id. The `pack_id` of the load is compared with this. If it does not match, it will render downgrade.
  static const String packId = 'fluent3d';

  static const String _assetDir = 'stickers';

  /// 清单单源。**列表顺序即面板内展示顺序**;分类字段仅用于分组标题。 / List single source. **The list order is the display order in the panel**; the classification field is only used for group titles.
  static const List<StickerItem> items = [
    // 笑脸表情（16个） / smileys (16)
    StickerItem('grinning_face', StickerCategory.smileys),
    StickerItem('face_with_tears_of_joy', StickerCategory.smileys),
    StickerItem('rolling_on_the_floor_laughing', StickerCategory.smileys),
    StickerItem('smiling_face_with_heart_eyes', StickerCategory.smileys),
    StickerItem('smiling_face_with_sunglasses', StickerCategory.smileys),
    StickerItem('winking_face', StickerCategory.smileys),
    StickerItem('face_blowing_a_kiss', StickerCategory.smileys),
    StickerItem('thinking_face', StickerCategory.smileys),
    StickerItem('face_with_rolling_eyes', StickerCategory.smileys),
    StickerItem('loudly_crying_face', StickerCategory.smileys),
    StickerItem('pleading_face', StickerCategory.smileys),
    StickerItem('star_struck', StickerCategory.smileys),
    StickerItem('partying_face', StickerCategory.smileys),
    StickerItem('woozy_face', StickerCategory.smileys),
    StickerItem('smiling_face_with_halo', StickerCategory.smileys),
    StickerItem('zany_face', StickerCategory.smileys),
    // 手势表情（12个） / gestures (12)
    StickerItem('thumbs_up', StickerCategory.gestures),
    StickerItem('thumbs_down', StickerCategory.gestures),
    StickerItem('waving_hand', StickerCategory.gestures),
    StickerItem('folded_hands', StickerCategory.gestures),
    StickerItem('clapping_hands', StickerCategory.gestures),
    StickerItem('victory_hand', StickerCategory.gestures),
    StickerItem('raising_hands', StickerCategory.gestures),
    StickerItem('flexed_biceps', StickerCategory.gestures),
    StickerItem('backhand_index_pointing_up', StickerCategory.gestures),
    StickerItem('call_me_hand', StickerCategory.gestures),
    StickerItem('raised_fist', StickerCategory.gestures),
    StickerItem('ok_hand', StickerCategory.gestures),
    // 爱心表情（10个） / hearts (10)
    StickerItem('red_heart', StickerCategory.hearts),
    StickerItem('sparkling_heart', StickerCategory.hearts),
    StickerItem('two_hearts', StickerCategory.hearts),
    StickerItem('broken_heart', StickerCategory.hearts),
    StickerItem('heart_with_arrow', StickerCategory.hearts),
    StickerItem('growing_heart', StickerCategory.hearts),
    StickerItem('beating_heart', StickerCategory.hearts),
    StickerItem('blue_heart', StickerCategory.hearts),
    StickerItem('purple_heart', StickerCategory.hearts),
    StickerItem('revolving_hearts', StickerCategory.hearts),
    // 庆祝表情（10个） / celebration (10)
    StickerItem('party_popper', StickerCategory.celebration),
    StickerItem('confetti_ball', StickerCategory.celebration),
    StickerItem('balloon', StickerCategory.celebration),
    StickerItem('birthday_cake', StickerCategory.celebration),
    StickerItem('wrapped_gift', StickerCategory.celebration),
    StickerItem('trophy', StickerCategory.celebration),
    StickerItem('hundred_points', StickerCategory.celebration),
    StickerItem('rocket', StickerCategory.celebration),
    StickerItem('sparkles', StickerCategory.celebration),
    StickerItem('fire', StickerCategory.celebration),
  ];

  static final Set<String> _ids = {for (final item in items) item.id};

  /// id → 资产路径,供 `Image.asset` 渲染与面板缩略。 / Id → asset path, for `Image.asset` rendering and panel timation.
  static String assetPath(String stickerId) =>
      'packages/citizen_assets/$_assetDir/$stickerId.png';

  /// `(packId, stickerId)` 是否为本包已知贴纸;未知则渲染端降级为占位。 / `(packId, stickerId)` whether this package is a known sticker; if unknown, the rendering end is downgraded to placeholder.
  static bool isKnown({required String packId, required String stickerId}) =>
      packId == StickerPack.packId && _ids.contains(stickerId);

  /// 按分类分组(面板用),保持 [items] 内的相对顺序。 / Group by category (for panel) and maintain the relative order in [items].
  static Map<StickerCategory, List<StickerItem>> grouped() {
    final map = <StickerCategory, List<StickerItem>>{};
    for (final item in items) {
      (map[item.category] ??= <StickerItem>[]).add(item);
    }
    return map;
  }
}

// 按分类展示内置贴纸网格并返回选择结果。 / Display the built-in sticker grid by classification and return the selection results.

/// 贴纸选择面板:Fluent 3D 内置包按分类分组的网格,点选回调 `(packId, stickerId)`。 / Sticker selection panel: Fluent 3D built-in package grid grouped by classification, click callback `(packId, stickerId)`.
///
/// 纯展示 + 回调,不含发送/加密逻辑(发送在 `chat_page`)。清单只读 [StickerPack] / Pure display + callback, without sending/encryption logic (sent in `chat_page`). List read-only [StickerPack]
/// 单源;缺图/解码失败由 `errorBuilder` 降级为占位图标,绝不崩。 / Single source; missing diagram/decoding failure is downgraded from `errorBuilder` to placeholding icon, never collapse.
class StickerPanel extends StatelessWidget {
  const StickerPanel({super.key, required this.onPick, this.height = 264});

  /// 点选一个贴纸时回调,参数为 `(packId, stickerId)`。 / Click back when a sticker, the parameter is `(packId, stickerId)`.
  final void Function(String packId, String stickerId) onPick;

  /// 面板期望高度(含分类 Tab)。实际按视口高夹取上限,横屏/小屏不挤压消息列表。 / Expected height of the panel (including classification Tab). In fact, the upper limit is pinched according to the high viewport, and the horizontal screen/small screen does not squeeze the message list.
  final double height;

  static const Map<StickerCategory, String> _categoryLabels = {
    StickerCategory.smileys: '表情',
    StickerCategory.gestures: '手势',
    StickerCategory.hearts: '爱心',
    StickerCategory.celebration: '庆祝',
  };

  @override
  Widget build(BuildContext context) {
    final grouped = StickerPack.grouped();
    final categories = grouped.keys.toList();
    // 横屏/小屏可用高很低,固定 264 会把消息列表挤到不可用;按视口 40% 夹取。 / The horizontal screen/small screen is very high, and the fixed 264 will squeeze the message list to the point that it is not available; click 40% of the viewport.
    final effectiveHeight = math.min(
      height,
      MediaQuery.sizeOf(context).height * 0.4,
    );
    return SizedBox(
      height: effectiveHeight,
      child: DefaultTabController(
        length: categories.length,
        child: Column(
          children: [
            TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                for (final category in categories)
                  Tab(
                    height: 36,
                    text: _categoryLabels[category] ?? category.name,
                  ),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  for (final category in categories)
                    _StickerGrid(items: grouped[category]!, onPick: onPick),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StickerGrid extends StatelessWidget {
  const _StickerGrid({required this.items, required this.onPick});

  final List<StickerItem> items;
  final void Function(String packId, String stickerId) onPick;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.all(8),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 5,
        mainAxisSpacing: 4,
        crossAxisSpacing: 4,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return InkWell(
          key: ValueKey('sticker-${item.id}'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => onPick(StickerPack.packId, item.id),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Image.asset(
              StickerPack.assetPath(item.id),
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.broken_image_rounded, color: Colors.grey),
            ),
          ),
        );
      },
    );
  }
}
