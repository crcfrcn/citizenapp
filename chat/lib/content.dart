// 汇集基础及媒体内容的Protobuf生成声明，字段号与编解码保持原样。 / Protobuf generates a declaration that gathers basic and media content, and the field number and code and decoding remain the same.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;
import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

enum BasicPayload_Content { text, emoji, sticker, transfer, notSet }

/// 定义基础聊天文本等内容的唯一Protobuf字段协议。 / Define the unique Protobuf field protocol for basic chat text and other contents.
/// 第一类聊天内容的唯一 wire 真源。协议依靠 protobuf 字段号演进，不增加 / The only wire source of the first type of chat content. The protocol relies on the protobuf field number to evolve without increasing
/// 自定义版本字段；未知字段和未知内容类型由 公民聊天 失败关闭。 / Custom version fields; unknown fields and unknown content types are closed by citizen chat failure.
class BasicPayload extends $pb.GeneratedMessage {
  factory BasicPayload({
    TextContent? text,
    EmojiContent? emoji,
    StickerContent? sticker,
    TransferContent? transfer,
  }) {
    final result = create();
    if (text != null) result.text = text;
    if (emoji != null) result.emoji = emoji;
    if (sticker != null) result.sticker = sticker;
    if (transfer != null) result.transfer = transfer;
    return result;
  }

  BasicPayload._();

  factory BasicPayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory BasicPayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, BasicPayload_Content>
      _BasicPayload_ContentByTag = {
    1: BasicPayload_Content.text,
    2: BasicPayload_Content.emoji,
    3: BasicPayload_Content.sticker,
    4: BasicPayload_Content.transfer,
    0: BasicPayload_Content.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BasicPayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..oo(0, [1, 2, 3, 4])
    ..aOM<TextContent>(1, _omitFieldNames ? '' : 'text',
        subBuilder: TextContent.create)
    ..aOM<EmojiContent>(2, _omitFieldNames ? '' : 'emoji',
        subBuilder: EmojiContent.create)
    ..aOM<StickerContent>(3, _omitFieldNames ? '' : 'sticker',
        subBuilder: StickerContent.create)
    ..aOM<TransferContent>(4, _omitFieldNames ? '' : 'transfer',
        subBuilder: TransferContent.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BasicPayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BasicPayload copyWith(void Function(BasicPayload) updates) =>
      super.copyWith((message) => updates(message as BasicPayload))
          as BasicPayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static BasicPayload create() => BasicPayload._();
  @$core.override
  BasicPayload createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static BasicPayload getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BasicPayload>(create);
  static BasicPayload? _defaultInstance;

  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  BasicPayload_Content whichContent() =>
      _BasicPayload_ContentByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  void clearContent() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  TextContent get text => $_getN(0);
  @$pb.TagNumber(1)
  set text(TextContent value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasText() => $_has(0);
  @$pb.TagNumber(1)
  void clearText() => $_clearField(1);
  @$pb.TagNumber(1)
  TextContent ensureText() => $_ensure(0);

  @$pb.TagNumber(2)
  EmojiContent get emoji => $_getN(1);
  @$pb.TagNumber(2)
  set emoji(EmojiContent value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasEmoji() => $_has(1);
  @$pb.TagNumber(2)
  void clearEmoji() => $_clearField(2);
  @$pb.TagNumber(2)
  EmojiContent ensureEmoji() => $_ensure(1);

  @$pb.TagNumber(3)
  StickerContent get sticker => $_getN(2);
  @$pb.TagNumber(3)
  set sticker(StickerContent value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasSticker() => $_has(2);
  @$pb.TagNumber(3)
  void clearSticker() => $_clearField(3);
  @$pb.TagNumber(3)
  StickerContent ensureSticker() => $_ensure(2);

  @$pb.TagNumber(4)
  TransferContent get transfer => $_getN(3);
  @$pb.TagNumber(4)
  set transfer(TransferContent value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasTransfer() => $_has(3);
  @$pb.TagNumber(4)
  void clearTransfer() => $_clearField(4);
  @$pb.TagNumber(4)
  TransferContent ensureTransfer() => $_ensure(3);
}

class TextContent extends $pb.GeneratedMessage {
  factory TextContent({
    $core.String? value,
  }) {
    final result = create();
    if (value != null) result.value = value;
    return result;
  }

  TextContent._();

  factory TextContent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory TextContent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'TextContent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'value')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TextContent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TextContent copyWith(void Function(TextContent) updates) =>
      super.copyWith((message) => updates(message as TextContent))
          as TextContent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static TextContent create() => TextContent._();
  @$core.override
  TextContent createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static TextContent getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<TextContent>(create);
  static TextContent? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get value => $_getSZ(0);
  @$pb.TagNumber(1)
  set value($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasValue() => $_has(0);
  @$pb.TagNumber(1)
  void clearValue() => $_clearField(1);
}

class EmojiContent extends $pb.GeneratedMessage {
  factory EmojiContent({
    $core.String? value,
  }) {
    final result = create();
    if (value != null) result.value = value;
    return result;
  }

  EmojiContent._();

  factory EmojiContent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory EmojiContent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'EmojiContent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'value')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EmojiContent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EmojiContent copyWith(void Function(EmojiContent) updates) =>
      super.copyWith((message) => updates(message as EmojiContent))
          as EmojiContent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static EmojiContent create() => EmojiContent._();
  @$core.override
  EmojiContent createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static EmojiContent getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<EmojiContent>(create);
  static EmojiContent? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get value => $_getSZ(0);
  @$pb.TagNumber(1)
  set value($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasValue() => $_has(0);
  @$pb.TagNumber(1)
  void clearValue() => $_clearField(1);
}

class StickerContent extends $pb.GeneratedMessage {
  factory StickerContent({
    $core.String? packId,
    $core.String? stickerId,
  }) {
    final result = create();
    if (packId != null) result.packId = packId;
    if (stickerId != null) result.stickerId = stickerId;
    return result;
  }

  StickerContent._();

  factory StickerContent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory StickerContent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'StickerContent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'packId')
    ..aOS(2, _omitFieldNames ? '' : 'stickerId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StickerContent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StickerContent copyWith(void Function(StickerContent) updates) =>
      super.copyWith((message) => updates(message as StickerContent))
          as StickerContent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static StickerContent create() => StickerContent._();
  @$core.override
  StickerContent createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static StickerContent getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<StickerContent>(create);
  static StickerContent? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get packId => $_getSZ(0);
  @$pb.TagNumber(1)
  set packId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPackId() => $_has(0);
  @$pb.TagNumber(1)
  void clearPackId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get stickerId => $_getSZ(1);
  @$pb.TagNumber(2)
  set stickerId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasStickerId() => $_has(1);
  @$pb.TagNumber(2)
  void clearStickerId() => $_clearField(2);
}

/// 已签转账的公开定位与本金。交易状态由各端的钱包记录核实。 / Public reference and principal of a signed transfer. Each device verifies status through its own wallet history.
class TransferContent extends $pb.GeneratedMessage {
  factory TransferContent({
    $core.String? genesisHash,
    $core.String? txHash,
    $core.String? payerAccount,
    $core.String? recipientAccount,
    $core.String? amountFen,
  }) {
    final result = create();
    if (genesisHash != null) result.genesisHash = genesisHash;
    if (txHash != null) result.txHash = txHash;
    if (payerAccount != null) result.payerAccount = payerAccount;
    if (recipientAccount != null) result.recipientAccount = recipientAccount;
    if (amountFen != null) result.amountFen = amountFen;
    return result;
  }

  TransferContent._();

  factory TransferContent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory TransferContent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'TransferContent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'genesisHash')
    ..aOS(2, _omitFieldNames ? '' : 'txHash')
    ..aOS(3, _omitFieldNames ? '' : 'payerAccount')
    ..aOS(4, _omitFieldNames ? '' : 'recipientAccount')
    ..aOS(5, _omitFieldNames ? '' : 'amountFen')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TransferContent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TransferContent copyWith(void Function(TransferContent) updates) =>
      super.copyWith((message) => updates(message as TransferContent))
          as TransferContent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static TransferContent create() => TransferContent._();
  @$core.override
  TransferContent createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static TransferContent getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<TransferContent>(create);
  static TransferContent? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get genesisHash => $_getSZ(0);
  @$pb.TagNumber(1)
  set genesisHash($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasGenesisHash() => $_has(0);
  @$pb.TagNumber(1)
  void clearGenesisHash() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get txHash => $_getSZ(1);
  @$pb.TagNumber(2)
  set txHash($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTxHash() => $_has(1);
  @$pb.TagNumber(2)
  void clearTxHash() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get payerAccount => $_getSZ(2);
  @$pb.TagNumber(3)
  set payerAccount($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasPayerAccount() => $_has(2);
  @$pb.TagNumber(3)
  void clearPayerAccount() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get recipientAccount => $_getSZ(3);
  @$pb.TagNumber(4)
  set recipientAccount($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasRecipientAccount() => $_has(3);
  @$pb.TagNumber(4)
  void clearRecipientAccount() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get amountFen => $_getSZ(4);
  @$pb.TagNumber(5)
  set amountFen($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasAmountFen() => $_has(4);
  @$pb.TagNumber(5)
  void clearAmountFen() => $_clearField(5);
}

/// 普通MLS聊天消息内的附件公开协议描述，不携带应用密钥。 / The attachment in the ordinary MLS chat message discloses the protocol description, and does not carry the application key.
class MediaDescriptor extends $pb.GeneratedMessage {
  factory MediaDescriptor({
    $core.String? attachmentId,
    $core.String? fileName,
    $core.String? mime,
    $fixnum.Int64? byteSize,
    $core.int? width,
    $core.int? height,
    $core.int? durationMs,
    $core.String? blurhash,
    $fixnum.Int64? cipherByteSize,
    $core.List<$core.int>? cipherSha256,
    $core.String? attachmentGroupId,
    $core.List<$core.int>? attachmentWelcome,
    $core.Iterable<$core.String>? attachmentMemberIdentities,
    $core.String? senderIdentity,
    $core.int? attachmentChunkCount,
    $core.List<$core.int>? plainSha256,
    $fixnum.Int64? attachmentChatEpoch,
  }) {
    final result = create();
    if (attachmentId != null) result.attachmentId = attachmentId;
    if (fileName != null) result.fileName = fileName;
    if (mime != null) result.mime = mime;
    if (byteSize != null) result.byteSize = byteSize;
    if (width != null) result.width = width;
    if (height != null) result.height = height;
    if (durationMs != null) result.durationMs = durationMs;
    if (blurhash != null) result.blurhash = blurhash;
    if (cipherByteSize != null) result.cipherByteSize = cipherByteSize;
    if (cipherSha256 != null) result.cipherSha256 = cipherSha256;
    if (attachmentGroupId != null) result.attachmentGroupId = attachmentGroupId;
    if (attachmentWelcome != null) result.attachmentWelcome = attachmentWelcome;
    if (attachmentMemberIdentities != null)
      result.attachmentMemberIdentities.addAll(attachmentMemberIdentities);
    if (senderIdentity != null) result.senderIdentity = senderIdentity;
    if (attachmentChunkCount != null)
      result.attachmentChunkCount = attachmentChunkCount;
    if (plainSha256 != null) result.plainSha256 = plainSha256;
    if (attachmentChatEpoch != null)
      result.attachmentChatEpoch = attachmentChatEpoch;
    return result;
  }

  MediaDescriptor._();

  factory MediaDescriptor.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory MediaDescriptor.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MediaDescriptor',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'attachmentId')
    ..aOS(2, _omitFieldNames ? '' : 'fileName')
    ..aOS(3, _omitFieldNames ? '' : 'mime')
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'byteSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(5, _omitFieldNames ? '' : 'width', fieldType: $pb.PbFieldType.OU3)
    ..aI(6, _omitFieldNames ? '' : 'height', fieldType: $pb.PbFieldType.OU3)
    ..aI(7, _omitFieldNames ? '' : 'durationMs', fieldType: $pb.PbFieldType.OU3)
    ..aOS(8, _omitFieldNames ? '' : 'blurhash')
    ..a<$fixnum.Int64>(
        10, _omitFieldNames ? '' : 'cipherByteSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$core.List<$core.int>>(
        11, _omitFieldNames ? '' : 'cipherSha256', $pb.PbFieldType.OY)
    ..aOS(12, _omitFieldNames ? '' : 'attachmentGroupId')
    ..a<$core.List<$core.int>>(
        13, _omitFieldNames ? '' : 'attachmentWelcome', $pb.PbFieldType.OY)
    ..pPS(14, _omitFieldNames ? '' : 'attachmentMemberIdentities')
    ..aOS(15, _omitFieldNames ? '' : 'senderIdentity')
    ..aI(16, _omitFieldNames ? '' : 'attachmentChunkCount',
        fieldType: $pb.PbFieldType.OU3)
    ..a<$core.List<$core.int>>(
        17, _omitFieldNames ? '' : 'plainSha256', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(
        18, _omitFieldNames ? '' : 'attachmentChatEpoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(19, _omitFieldNames ? '' : 'groupSidecarSize', fieldType: $pb.PbFieldType.OU3)
    ..a<$core.List<$core.int>>(20, _omitFieldNames ? '' : 'groupSidecarSha256', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(21, _omitFieldNames ? '' : 'groupRosterSha256', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MediaDescriptor clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MediaDescriptor copyWith(void Function(MediaDescriptor) updates) =>
      super.copyWith((message) => updates(message as MediaDescriptor))
          as MediaDescriptor;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static MediaDescriptor create() => MediaDescriptor._();
  @$core.override
  MediaDescriptor createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static MediaDescriptor getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<MediaDescriptor>(create);
  static MediaDescriptor? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get attachmentId => $_getSZ(0);
  @$pb.TagNumber(1)
  set attachmentId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAttachmentId() => $_has(0);
  @$pb.TagNumber(1)
  void clearAttachmentId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get fileName => $_getSZ(1);
  @$pb.TagNumber(2)
  set fileName($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasFileName() => $_has(1);
  @$pb.TagNumber(2)
  void clearFileName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get mime => $_getSZ(2);
  @$pb.TagNumber(3)
  set mime($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasMime() => $_has(2);
  @$pb.TagNumber(3)
  void clearMime() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get byteSize => $_getI64(3);
  @$pb.TagNumber(4)
  set byteSize($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasByteSize() => $_has(3);
  @$pb.TagNumber(4)
  void clearByteSize() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get width => $_getIZ(4);
  @$pb.TagNumber(5)
  set width($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasWidth() => $_has(4);
  @$pb.TagNumber(5)
  void clearWidth() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.int get height => $_getIZ(5);
  @$pb.TagNumber(6)
  set height($core.int value) => $_setUnsignedInt32(5, value);
  @$pb.TagNumber(6)
  $core.bool hasHeight() => $_has(5);
  @$pb.TagNumber(6)
  void clearHeight() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.int get durationMs => $_getIZ(6);
  @$pb.TagNumber(7)
  set durationMs($core.int value) => $_setUnsignedInt32(6, value);
  @$pb.TagNumber(7)
  $core.bool hasDurationMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearDurationMs() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get blurhash => $_getSZ(7);
  @$pb.TagNumber(8)
  set blurhash($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasBlurhash() => $_has(7);
  @$pb.TagNumber(8)
  void clearBlurhash() => $_clearField(8);

  @$pb.TagNumber(10)
  $fixnum.Int64 get cipherByteSize => $_getI64(8);
  @$pb.TagNumber(10)
  set cipherByteSize($fixnum.Int64 value) => $_setInt64(8, value);
  @$pb.TagNumber(10)
  $core.bool hasCipherByteSize() => $_has(8);
  @$pb.TagNumber(10)
  void clearCipherByteSize() => $_clearField(10);

  @$pb.TagNumber(11)
  $core.List<$core.int> get cipherSha256 => $_getN(9);
  @$pb.TagNumber(11)
  set cipherSha256($core.List<$core.int> value) => $_setBytes(9, value);
  @$pb.TagNumber(11)
  $core.bool hasCipherSha256() => $_has(9);
  @$pb.TagNumber(11)
  void clearCipherSha256() => $_clearField(11);

  @$pb.TagNumber(12)
  $core.String get attachmentGroupId => $_getSZ(10);
  @$pb.TagNumber(12)
  set attachmentGroupId($core.String value) => $_setString(10, value);
  @$pb.TagNumber(12)
  $core.bool hasAttachmentGroupId() => $_has(10);
  @$pb.TagNumber(12)
  void clearAttachmentGroupId() => $_clearField(12);

  @$pb.TagNumber(13)
  $core.List<$core.int> get attachmentWelcome => $_getN(11);
  @$pb.TagNumber(13)
  set attachmentWelcome($core.List<$core.int> value) => $_setBytes(11, value);
  @$pb.TagNumber(13)
  $core.bool hasAttachmentWelcome() => $_has(11);
  @$pb.TagNumber(13)
  void clearAttachmentWelcome() => $_clearField(13);

  @$pb.TagNumber(14)
  $pb.PbList<$core.String> get attachmentMemberIdentities => $_getList(12);

  @$pb.TagNumber(15)
  $core.String get senderIdentity => $_getSZ(13);
  @$pb.TagNumber(15)
  set senderIdentity($core.String value) => $_setString(13, value);
  @$pb.TagNumber(15)
  $core.bool hasSenderIdentity() => $_has(13);
  @$pb.TagNumber(15)
  void clearSenderIdentity() => $_clearField(15);

  @$pb.TagNumber(16)
  $core.int get attachmentChunkCount => $_getIZ(14);
  @$pb.TagNumber(16)
  set attachmentChunkCount($core.int value) => $_setUnsignedInt32(14, value);
  @$pb.TagNumber(16)
  $core.bool hasAttachmentChunkCount() => $_has(14);
  @$pb.TagNumber(16)
  void clearAttachmentChunkCount() => $_clearField(16);

  @$pb.TagNumber(17)
  $core.List<$core.int> get plainSha256 => $_getN(15);
  @$pb.TagNumber(17)
  set plainSha256($core.List<$core.int> value) => $_setBytes(15, value);
  @$pb.TagNumber(17)
  $core.bool hasPlainSha256() => $_has(15);
  @$pb.TagNumber(17)
  void clearPlainSha256() => $_clearField(17);

  @$pb.TagNumber(18)
  $fixnum.Int64 get attachmentChatEpoch => $_getI64(16);
  @$pb.TagNumber(18)
  set attachmentChatEpoch($fixnum.Int64 value) => $_setInt64(16, value);
  @$pb.TagNumber(18)
  $core.bool hasAttachmentChatEpoch() => $_has(16);
  @$pb.TagNumber(18)
  void clearAttachmentChatEpoch() => $_clearField(18);
  @$pb.TagNumber(19)
  $core.int get groupSidecarSize => $_getIZ(17);
  @$pb.TagNumber(19)
  set groupSidecarSize($core.int value) => $_setUnsignedInt32(17, value);
  @$pb.TagNumber(20)
  $core.List<$core.int> get groupSidecarSha256 => $_getN(18);
  @$pb.TagNumber(20)
  set groupSidecarSha256($core.List<$core.int> value) => $_setBytes(18, value);
  @$pb.TagNumber(21)
  $core.List<$core.int> get groupRosterSha256 => $_getN(19);
  @$pb.TagNumber(21)
  set groupRosterSha256($core.List<$core.int> value) => $_setBytes(19, value);

}

enum MediaPayload_Content { image, video, file, audio, notSet }

/// 媒体oneof使用16至19，与基本载荷1至4互斥；未知字段与非规范编码必须拒绝。 / Media oneof uses 16 to 19, which is mutually exclusive with basic loads 1 to 4; unknown fields and non-standard coding must be rejected.
class MediaPayload extends $pb.GeneratedMessage {
  factory MediaPayload({
    MediaDescriptor? image,
    MediaDescriptor? video,
    MediaDescriptor? file,
    MediaDescriptor? audio,
  }) {
    final result = create();
    if (image != null) result.image = image;
    if (video != null) result.video = video;
    if (file != null) result.file = file;
    if (audio != null) result.audio = audio;
    return result;
  }

  MediaPayload._();

  factory MediaPayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory MediaPayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, MediaPayload_Content>
      _MediaPayload_ContentByTag = {
    16: MediaPayload_Content.image,
    17: MediaPayload_Content.video,
    18: MediaPayload_Content.file,
    19: MediaPayload_Content.audio,
    0: MediaPayload_Content.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MediaPayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..oo(0, [16, 17, 18, 19])
    ..aOM<MediaDescriptor>(16, _omitFieldNames ? '' : 'image',
        subBuilder: MediaDescriptor.create)
    ..aOM<MediaDescriptor>(17, _omitFieldNames ? '' : 'video',
        subBuilder: MediaDescriptor.create)
    ..aOM<MediaDescriptor>(18, _omitFieldNames ? '' : 'file',
        subBuilder: MediaDescriptor.create)
    ..aOM<MediaDescriptor>(19, _omitFieldNames ? '' : 'audio',
        subBuilder: MediaDescriptor.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MediaPayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MediaPayload copyWith(void Function(MediaPayload) updates) =>
      super.copyWith((message) => updates(message as MediaPayload))
          as MediaPayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static MediaPayload create() => MediaPayload._();
  @$core.override
  MediaPayload createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static MediaPayload getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<MediaPayload>(create);
  static MediaPayload? _defaultInstance;

  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  @$pb.TagNumber(19)
  MediaPayload_Content whichContent() =>
      _MediaPayload_ContentByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  @$pb.TagNumber(19)
  void clearContent() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(16)
  MediaDescriptor get image => $_getN(0);
  @$pb.TagNumber(16)
  set image(MediaDescriptor value) => $_setField(16, value);
  @$pb.TagNumber(16)
  $core.bool hasImage() => $_has(0);
  @$pb.TagNumber(16)
  void clearImage() => $_clearField(16);
  @$pb.TagNumber(16)
  MediaDescriptor ensureImage() => $_ensure(0);

  @$pb.TagNumber(17)
  MediaDescriptor get video => $_getN(1);
  @$pb.TagNumber(17)
  set video(MediaDescriptor value) => $_setField(17, value);
  @$pb.TagNumber(17)
  $core.bool hasVideo() => $_has(1);
  @$pb.TagNumber(17)
  void clearVideo() => $_clearField(17);
  @$pb.TagNumber(17)
  MediaDescriptor ensureVideo() => $_ensure(1);

  @$pb.TagNumber(18)
  MediaDescriptor get file => $_getN(2);
  @$pb.TagNumber(18)
  set file(MediaDescriptor value) => $_setField(18, value);
  @$pb.TagNumber(18)
  $core.bool hasFile() => $_has(2);
  @$pb.TagNumber(18)
  void clearFile() => $_clearField(18);
  @$pb.TagNumber(18)
  MediaDescriptor ensureFile() => $_ensure(2);

  @$pb.TagNumber(19)
  MediaDescriptor get audio => $_getN(3);
  @$pb.TagNumber(19)
  set audio(MediaDescriptor value) => $_setField(19, value);
  @$pb.TagNumber(19)
  $core.bool hasAudio() => $_has(3);
  @$pb.TagNumber(19)
  void clearAudio() => $_clearField(19);
  @$pb.TagNumber(19)
  MediaDescriptor ensureAudio() => $_ensure(3);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
