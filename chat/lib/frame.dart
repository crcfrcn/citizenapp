// 从 frame.proto 归并的聊天帧、信封、设备路由与附件控制声明。

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core';
import 'dart:core' as $core;
import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;
import 'package:citizen_system/resource.dart' show ResourceUsage;


enum ChatFrame_Body {
  ready,
  failure,
  success,
  ping,
  pong,
  publishKeyPackage,
  resolveKeyPackages,
  keyPackageBatch,
  sendMessage,
  syncMessages,
  messageBatch,
  acknowledgeMessages,
  messageAvailable,
  resolveGroup,
  groupBinding,
  submitCommit,
  reportMissing,
  recoverCommit,
  beginAttachment,
  completeAttachment,
  attachmentReady,
  acknowledgeAttachment,
  abortAttachment,
  confirmMissing,
  registerPush,
  removePush,
  notSet
}

/// WSS 唯一顶层二进制帧。业务相关性只使用消息、附件或密钥包自身编号。 / The only top-level binary frame of WSS. Business relevance only uses the message, attachment or key package itself number.
class ChatFrame extends $pb.GeneratedMessage {
  factory ChatFrame({
    Ready? ready,
    Failure? failure,
    Success? success,
    Ping? ping,
    Pong? pong,
    PublishKeyPackage? publishKeyPackage,
    ResolveKeyPackages? resolveKeyPackages,
    KeyPackageBatch? keyPackageBatch,
    SendMessage? sendMessage,
    SyncMessages? syncMessages,
    MessageBatch? messageBatch,
    AcknowledgeMessages? acknowledgeMessages,
    MessageAvailable? messageAvailable,
    ResolveGroup? resolveGroup,
    GroupBinding? groupBinding,
    SubmitCommit? submitCommit,
    GroupBinding? reportMissing,
    RecoverCommit? recoverCommit,
    BeginAttachment? beginAttachment,
    CompleteAttachment? completeAttachment,
    AttachmentReady? attachmentReady,
    AcknowledgeAttachment? acknowledgeAttachment,
    AbortAttachment? abortAttachment,
    GroupBinding? confirmMissing,
    RegisterPush? registerPush,
    RemovePush? removePush,
    ResourceUsage? resourceUsage,
  }) {
    final result = create();
    if (ready != null) result.ready = ready;
    if (failure != null) result.failure = failure;
    if (success != null) result.success = success;
    if (ping != null) result.ping = ping;
    if (pong != null) result.pong = pong;
    if (publishKeyPackage != null) result.publishKeyPackage = publishKeyPackage;
    if (resolveKeyPackages != null)
      result.resolveKeyPackages = resolveKeyPackages;
    if (keyPackageBatch != null) result.keyPackageBatch = keyPackageBatch;
    if (sendMessage != null) result.sendMessage = sendMessage;
    if (syncMessages != null) result.syncMessages = syncMessages;
    if (messageBatch != null) result.messageBatch = messageBatch;
    if (acknowledgeMessages != null)
      result.acknowledgeMessages = acknowledgeMessages;
    if (messageAvailable != null) result.messageAvailable = messageAvailable;
    if (resolveGroup != null) result.resolveGroup = resolveGroup;
    if (groupBinding != null) result.groupBinding = groupBinding;
    if (submitCommit != null) result.submitCommit = submitCommit;
    if (reportMissing != null) result.reportMissing = reportMissing;
    if (recoverCommit != null) result.recoverCommit = recoverCommit;
    if (beginAttachment != null) result.beginAttachment = beginAttachment;
    if (completeAttachment != null)
      result.completeAttachment = completeAttachment;
    if (attachmentReady != null) result.attachmentReady = attachmentReady;
    if (acknowledgeAttachment != null)
      result.acknowledgeAttachment = acknowledgeAttachment;
    if (abortAttachment != null) result.abortAttachment = abortAttachment;
    if (confirmMissing != null) result.confirmMissing = confirmMissing;
    if (registerPush != null) result.registerPush = registerPush;
    if (removePush != null) result.removePush = removePush;
    if (resourceUsage != null) result.resourceUsage = resourceUsage;
    return result;
  }

  ChatFrame._();

  factory ChatFrame.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory ChatFrame.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, ChatFrame_Body> _ChatFrame_BodyByTag = {
    1: ChatFrame_Body.ready,
    2: ChatFrame_Body.failure,
    3: ChatFrame_Body.success,
    4: ChatFrame_Body.ping,
    5: ChatFrame_Body.pong,
    10: ChatFrame_Body.publishKeyPackage,
    11: ChatFrame_Body.resolveKeyPackages,
    12: ChatFrame_Body.keyPackageBatch,
    20: ChatFrame_Body.sendMessage,
    21: ChatFrame_Body.syncMessages,
    22: ChatFrame_Body.messageBatch,
    23: ChatFrame_Body.acknowledgeMessages,
    24: ChatFrame_Body.messageAvailable,
    25: ChatFrame_Body.resolveGroup,
    26: ChatFrame_Body.groupBinding,
    27: ChatFrame_Body.submitCommit,
    28: ChatFrame_Body.reportMissing,
    29: ChatFrame_Body.recoverCommit,
    30: ChatFrame_Body.beginAttachment,
    31: ChatFrame_Body.completeAttachment,
    32: ChatFrame_Body.attachmentReady,
    33: ChatFrame_Body.acknowledgeAttachment,
    34: ChatFrame_Body.abortAttachment,
    35: ChatFrame_Body.confirmMissing,
    40: ChatFrame_Body.registerPush,
    41: ChatFrame_Body.removePush,
    0: ChatFrame_Body.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ChatFrame',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..oo(0, [
      1,
      2,
      3,
      4,
      5,
      10,
      11,
      12,
      20,
      21,
      22,
      23,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
      32,
      33,
      34,
      35,
      40,
      41
    ])
    ..aOM<Ready>(1, _omitFieldNames ? '' : 'ready', subBuilder: Ready.create)
    ..aOM<Failure>(2, _omitFieldNames ? '' : 'failure',
        subBuilder: Failure.create)
    ..aOM<Success>(3, _omitFieldNames ? '' : 'success',
        subBuilder: Success.create)
    ..aOM<Ping>(4, _omitFieldNames ? '' : 'ping', subBuilder: Ping.create)
    ..aOM<Pong>(5, _omitFieldNames ? '' : 'pong', subBuilder: Pong.create)
    ..aOM<PublishKeyPackage>(10, _omitFieldNames ? '' : 'publishKeyPackage',
        subBuilder: PublishKeyPackage.create)
    ..aOM<ResolveKeyPackages>(11, _omitFieldNames ? '' : 'resolveKeyPackages',
        subBuilder: ResolveKeyPackages.create)
    ..aOM<KeyPackageBatch>(12, _omitFieldNames ? '' : 'keyPackageBatch',
        subBuilder: KeyPackageBatch.create)
    ..aOM<SendMessage>(20, _omitFieldNames ? '' : 'sendMessage',
        subBuilder: SendMessage.create)
    ..aOM<SyncMessages>(21, _omitFieldNames ? '' : 'syncMessages',
        subBuilder: SyncMessages.create)
    ..aOM<MessageBatch>(22, _omitFieldNames ? '' : 'messageBatch',
        subBuilder: MessageBatch.create)
    ..aOM<AcknowledgeMessages>(23, _omitFieldNames ? '' : 'acknowledgeMessages',
        subBuilder: AcknowledgeMessages.create)
    ..aOM<MessageAvailable>(24, _omitFieldNames ? '' : 'messageAvailable',
        subBuilder: MessageAvailable.create)
    ..aOM<ResolveGroup>(25, _omitFieldNames ? '' : 'resolveGroup',
        subBuilder: ResolveGroup.create)
    ..aOM<GroupBinding>(26, _omitFieldNames ? '' : 'groupBinding',
        subBuilder: GroupBinding.create)
    ..aOM<SubmitCommit>(27, _omitFieldNames ? '' : 'submitCommit',
        subBuilder: SubmitCommit.create)
    ..aOM<GroupBinding>(28, _omitFieldNames ? '' : 'reportMissing',
        subBuilder: GroupBinding.create)
    ..aOM<RecoverCommit>(29, _omitFieldNames ? '' : 'recoverCommit',
        subBuilder: RecoverCommit.create)
    ..aOM<BeginAttachment>(30, _omitFieldNames ? '' : 'beginAttachment',
        subBuilder: BeginAttachment.create)
    ..aOM<CompleteAttachment>(31, _omitFieldNames ? '' : 'completeAttachment',
        subBuilder: CompleteAttachment.create)
    ..aOM<AttachmentReady>(32, _omitFieldNames ? '' : 'attachmentReady',
        subBuilder: AttachmentReady.create)
    ..aOM<AcknowledgeAttachment>(
        33, _omitFieldNames ? '' : 'acknowledgeAttachment',
        subBuilder: AcknowledgeAttachment.create)
    ..aOM<AbortAttachment>(34, _omitFieldNames ? '' : 'abortAttachment',
        subBuilder: AbortAttachment.create)
    ..aOM<GroupBinding>(35, _omitFieldNames ? '' : 'confirmMissing', subBuilder: GroupBinding.create)
    ..aOM<RegisterPush>(40, _omitFieldNames ? '' : 'registerPush',
        subBuilder: RegisterPush.create)
    ..aOM<RemovePush>(41, _omitFieldNames ? '' : 'removePush',
        subBuilder: RemovePush.create)
    ..aOM<ResourceUsage>(50, _omitFieldNames ? '' : 'resourceUsage',
        subBuilder: ResourceUsage.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChatFrame clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChatFrame copyWith(void Function(ChatFrame) updates) =>
      super.copyWith((message) => updates(message as ChatFrame)) as ChatFrame;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static ChatFrame create() => ChatFrame._();
  @$core.override
  ChatFrame createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static ChatFrame getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ChatFrame>(create);
  static ChatFrame? _defaultInstance;

  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  @$pb.TagNumber(5)
  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(20)
  @$pb.TagNumber(21)
  @$pb.TagNumber(22)
  @$pb.TagNumber(23)
  @$pb.TagNumber(24)
  @$pb.TagNumber(25)
  @$pb.TagNumber(26)
  @$pb.TagNumber(27)
  @$pb.TagNumber(30)
  @$pb.TagNumber(31)
  @$pb.TagNumber(32)
  @$pb.TagNumber(33)
  @$pb.TagNumber(34)
  @$pb.TagNumber(40)
  @$pb.TagNumber(41)
  @$pb.TagNumber(28)
  @$pb.TagNumber(29)
  @$pb.TagNumber(35)
  ChatFrame_Body whichBody() => _ChatFrame_BodyByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  @$pb.TagNumber(5)
  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(20)
  @$pb.TagNumber(21)
  @$pb.TagNumber(22)
  @$pb.TagNumber(23)
  @$pb.TagNumber(24)
  @$pb.TagNumber(25)
  @$pb.TagNumber(26)
  @$pb.TagNumber(27)
  @$pb.TagNumber(30)
  @$pb.TagNumber(31)
  @$pb.TagNumber(32)
  @$pb.TagNumber(33)
  @$pb.TagNumber(34)
  @$pb.TagNumber(40)
  @$pb.TagNumber(41)
  void clearBody() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  Ready get ready => $_getN(0);
  @$pb.TagNumber(1)
  set ready(Ready value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasReady() => $_has(0);
  @$pb.TagNumber(1)
  void clearReady() => $_clearField(1);
  @$pb.TagNumber(1)
  Ready ensureReady() => $_ensure(0);

  @$pb.TagNumber(2)
  Failure get failure => $_getN(1);
  @$pb.TagNumber(2)
  set failure(Failure value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasFailure() => $_has(1);
  @$pb.TagNumber(2)
  void clearFailure() => $_clearField(2);
  @$pb.TagNumber(2)
  Failure ensureFailure() => $_ensure(1);

  @$pb.TagNumber(3)
  Success get success => $_getN(2);
  @$pb.TagNumber(3)
  set success(Success value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasSuccess() => $_has(2);
  @$pb.TagNumber(3)
  void clearSuccess() => $_clearField(3);
  @$pb.TagNumber(3)
  Success ensureSuccess() => $_ensure(2);

  @$pb.TagNumber(4)
  Ping get ping => $_getN(3);
  @$pb.TagNumber(4)
  set ping(Ping value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasPing() => $_has(3);
  @$pb.TagNumber(4)
  void clearPing() => $_clearField(4);
  @$pb.TagNumber(4)
  Ping ensurePing() => $_ensure(3);

  @$pb.TagNumber(5)
  Pong get pong => $_getN(4);
  @$pb.TagNumber(5)
  set pong(Pong value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasPong() => $_has(4);
  @$pb.TagNumber(5)
  void clearPong() => $_clearField(5);
  @$pb.TagNumber(5)
  Pong ensurePong() => $_ensure(4);

  @$pb.TagNumber(10)
  PublishKeyPackage get publishKeyPackage => $_getN(5);
  @$pb.TagNumber(10)
  set publishKeyPackage(PublishKeyPackage value) => $_setField(10, value);
  @$pb.TagNumber(10)
  $core.bool hasPublishKeyPackage() => $_has(5);
  @$pb.TagNumber(10)
  void clearPublishKeyPackage() => $_clearField(10);
  @$pb.TagNumber(10)
  PublishKeyPackage ensurePublishKeyPackage() => $_ensure(5);

  @$pb.TagNumber(11)
  ResolveKeyPackages get resolveKeyPackages => $_getN(6);
  @$pb.TagNumber(11)
  set resolveKeyPackages(ResolveKeyPackages value) => $_setField(11, value);
  @$pb.TagNumber(11)
  $core.bool hasResolveKeyPackages() => $_has(6);
  @$pb.TagNumber(11)
  void clearResolveKeyPackages() => $_clearField(11);
  @$pb.TagNumber(11)
  ResolveKeyPackages ensureResolveKeyPackages() => $_ensure(6);

  @$pb.TagNumber(12)
  KeyPackageBatch get keyPackageBatch => $_getN(7);
  @$pb.TagNumber(12)
  set keyPackageBatch(KeyPackageBatch value) => $_setField(12, value);
  @$pb.TagNumber(12)
  $core.bool hasKeyPackageBatch() => $_has(7);
  @$pb.TagNumber(12)
  void clearKeyPackageBatch() => $_clearField(12);
  @$pb.TagNumber(12)
  KeyPackageBatch ensureKeyPackageBatch() => $_ensure(7);

  @$pb.TagNumber(20)
  SendMessage get sendMessage => $_getN(8);
  @$pb.TagNumber(20)
  set sendMessage(SendMessage value) => $_setField(20, value);
  @$pb.TagNumber(20)
  $core.bool hasSendMessage() => $_has(8);
  @$pb.TagNumber(20)
  void clearSendMessage() => $_clearField(20);
  @$pb.TagNumber(20)
  SendMessage ensureSendMessage() => $_ensure(8);

  @$pb.TagNumber(21)
  SyncMessages get syncMessages => $_getN(9);
  @$pb.TagNumber(21)
  set syncMessages(SyncMessages value) => $_setField(21, value);
  @$pb.TagNumber(21)
  $core.bool hasSyncMessages() => $_has(9);
  @$pb.TagNumber(21)
  void clearSyncMessages() => $_clearField(21);
  @$pb.TagNumber(21)
  SyncMessages ensureSyncMessages() => $_ensure(9);

  @$pb.TagNumber(22)
  MessageBatch get messageBatch => $_getN(10);
  @$pb.TagNumber(22)
  set messageBatch(MessageBatch value) => $_setField(22, value);
  @$pb.TagNumber(22)
  $core.bool hasMessageBatch() => $_has(10);
  @$pb.TagNumber(22)
  void clearMessageBatch() => $_clearField(22);
  @$pb.TagNumber(22)
  MessageBatch ensureMessageBatch() => $_ensure(10);

  @$pb.TagNumber(23)
  AcknowledgeMessages get acknowledgeMessages => $_getN(11);
  @$pb.TagNumber(23)
  set acknowledgeMessages(AcknowledgeMessages value) => $_setField(23, value);
  @$pb.TagNumber(23)
  $core.bool hasAcknowledgeMessages() => $_has(11);
  @$pb.TagNumber(23)
  void clearAcknowledgeMessages() => $_clearField(23);
  @$pb.TagNumber(23)
  AcknowledgeMessages ensureAcknowledgeMessages() => $_ensure(11);

  @$pb.TagNumber(24)
  MessageAvailable get messageAvailable => $_getN(12);
  @$pb.TagNumber(24)
  set messageAvailable(MessageAvailable value) => $_setField(24, value);
  @$pb.TagNumber(24)
  $core.bool hasMessageAvailable() => $_has(12);
  @$pb.TagNumber(24)
  void clearMessageAvailable() => $_clearField(24);
  @$pb.TagNumber(24)
  MessageAvailable ensureMessageAvailable() => $_ensure(12);

  @$pb.TagNumber(25)
  ResolveGroup get resolveGroup => $_getN(13);
  @$pb.TagNumber(25)
  set resolveGroup(ResolveGroup value) => $_setField(25, value);
  @$pb.TagNumber(25)
  $core.bool hasResolveGroup() => $_has(13);
  @$pb.TagNumber(25)
  void clearResolveGroup() => $_clearField(25);
  @$pb.TagNumber(25)
  ResolveGroup ensureResolveGroup() => $_ensure(13);

  @$pb.TagNumber(26)
  GroupBinding get groupBinding => $_getN(14);
  @$pb.TagNumber(26)
  set groupBinding(GroupBinding value) => $_setField(26, value);
  @$pb.TagNumber(26)
  $core.bool hasGroupBinding() => $_has(14);
  @$pb.TagNumber(26)
  void clearGroupBinding() => $_clearField(26);
  @$pb.TagNumber(26)
  GroupBinding ensureGroupBinding() => $_ensure(14);

  @$pb.TagNumber(27)
  SubmitCommit get submitCommit => $_getN(15);
  @$pb.TagNumber(27)
  set submitCommit(SubmitCommit value) => $_setField(27, value);
  @$pb.TagNumber(27)
  $core.bool hasSubmitCommit() => $_has(15);
  @$pb.TagNumber(27)
  void clearSubmitCommit() => $_clearField(27);
  @$pb.TagNumber(27)
  SubmitCommit ensureSubmitCommit() => $_ensure(15);

  @$pb.TagNumber(28)
  GroupBinding get reportMissing => $_getN(16);
  @$pb.TagNumber(28)
  set reportMissing(GroupBinding value) => $_setField(28, value);
  @$pb.TagNumber(28)
  $core.bool hasReportMissing() => $_has(16);
  @$pb.TagNumber(28)
  void clearReportMissing() => $_clearField(28);
  @$pb.TagNumber(28)
  GroupBinding ensureReportMissing() => $_ensure(16);

  @$pb.TagNumber(29)
  RecoverCommit get recoverCommit => $_getN(17);
  @$pb.TagNumber(29)
  set recoverCommit(RecoverCommit value) => $_setField(29, value);
  @$pb.TagNumber(29)
  $core.bool hasRecoverCommit() => $_has(17);
  @$pb.TagNumber(29)
  void clearRecoverCommit() => $_clearField(29);
  @$pb.TagNumber(29)
  RecoverCommit ensureRecoverCommit() => $_ensure(17);

  @$pb.TagNumber(30)
  BeginAttachment get beginAttachment => $_getN(18);
  @$pb.TagNumber(30)
  set beginAttachment(BeginAttachment value) => $_setField(30, value);
  @$pb.TagNumber(30)
  $core.bool hasBeginAttachment() => $_has(18);
  @$pb.TagNumber(30)
  void clearBeginAttachment() => $_clearField(30);
  @$pb.TagNumber(30)
  BeginAttachment ensureBeginAttachment() => $_ensure(18);

  @$pb.TagNumber(31)
  CompleteAttachment get completeAttachment => $_getN(19);
  @$pb.TagNumber(31)
  set completeAttachment(CompleteAttachment value) => $_setField(31, value);
  @$pb.TagNumber(31)
  $core.bool hasCompleteAttachment() => $_has(19);
  @$pb.TagNumber(31)
  void clearCompleteAttachment() => $_clearField(31);
  @$pb.TagNumber(31)
  CompleteAttachment ensureCompleteAttachment() => $_ensure(19);

  @$pb.TagNumber(32)
  AttachmentReady get attachmentReady => $_getN(20);
  @$pb.TagNumber(32)
  set attachmentReady(AttachmentReady value) => $_setField(32, value);
  @$pb.TagNumber(32)
  $core.bool hasAttachmentReady() => $_has(20);
  @$pb.TagNumber(32)
  void clearAttachmentReady() => $_clearField(32);
  @$pb.TagNumber(32)
  AttachmentReady ensureAttachmentReady() => $_ensure(20);

  @$pb.TagNumber(33)
  AcknowledgeAttachment get acknowledgeAttachment => $_getN(21);
  @$pb.TagNumber(33)
  set acknowledgeAttachment(AcknowledgeAttachment value) =>
      $_setField(33, value);
  @$pb.TagNumber(33)
  $core.bool hasAcknowledgeAttachment() => $_has(21);
  @$pb.TagNumber(33)
  void clearAcknowledgeAttachment() => $_clearField(33);
  @$pb.TagNumber(33)
  AcknowledgeAttachment ensureAcknowledgeAttachment() => $_ensure(21);

  @$pb.TagNumber(34)
  AbortAttachment get abortAttachment => $_getN(22);
  @$pb.TagNumber(34)
  set abortAttachment(AbortAttachment value) => $_setField(34, value);
  @$pb.TagNumber(34)
  $core.bool hasAbortAttachment() => $_has(22);
  @$pb.TagNumber(34)
  void clearAbortAttachment() => $_clearField(34);
  @$pb.TagNumber(34)
  AbortAttachment ensureAbortAttachment() => $_ensure(22);

  @$pb.TagNumber(35)
  GroupBinding get confirmMissing => $_getN(23);
  @$pb.TagNumber(35)
  set confirmMissing(GroupBinding value) => $_setField(35, value);
  @$pb.TagNumber(35)
  $core.bool hasConfirmMissing() => $_has(23);
  @$pb.TagNumber(35)
  void clearConfirmMissing() => $_clearField(35);
  @$pb.TagNumber(35)
  GroupBinding ensureConfirmMissing() => $_ensure(23);

  @$pb.TagNumber(40)
  RegisterPush get registerPush => $_getN(24);
  @$pb.TagNumber(40)
  set registerPush(RegisterPush value) => $_setField(40, value);
  @$pb.TagNumber(40)
  $core.bool hasRegisterPush() => $_has(24);
  @$pb.TagNumber(40)
  void clearRegisterPush() => $_clearField(40);
  @$pb.TagNumber(40)
  RegisterPush ensureRegisterPush() => $_ensure(24);

  @$pb.TagNumber(41)
  RemovePush get removePush => $_getN(25);
  @$pb.TagNumber(41)
  set removePush(RemovePush value) => $_setField(41, value);
  @$pb.TagNumber(41)
  $core.bool hasRemovePush() => $_has(25);
  @$pb.TagNumber(41)
  void clearRemovePush() => $_clearField(41);
  @$pb.TagNumber(41)
  RemovePush ensureRemovePush() => $_ensure(25);

  /// 仅服务端响应填写；客户端不能用它声明资格或修改用量。 / Only the server responds to fill in; the client cannot use it to declare qualifications or modify the usage.
  @$pb.TagNumber(50)
  ResourceUsage get resourceUsage => $_getN(26);
  @$pb.TagNumber(50)
  set resourceUsage(ResourceUsage value) => $_setField(50, value);
  @$pb.TagNumber(50)
  $core.bool hasResourceUsage() => $_has(26);
  @$pb.TagNumber(50)
  void clearResourceUsage() => $_clearField(50);
  @$pb.TagNumber(50)
  ResourceUsage ensureResourceUsage() => $_ensure(26);
}

class Ready extends $pb.GeneratedMessage {
  factory Ready({
    $fixnum.Int64? serverTimeMillis,
  }) {
    final result = create();
    if (serverTimeMillis != null) result.serverTimeMillis = serverTimeMillis;
    return result;
  }

  Ready._();

  factory Ready.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory Ready.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Ready',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'serverTimeMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Ready clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Ready copyWith(void Function(Ready) updates) =>
      super.copyWith((message) => updates(message as Ready)) as Ready;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static Ready create() => Ready._();
  @$core.override
  Ready createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static Ready getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<Ready>(create);
  static Ready? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get serverTimeMillis => $_getI64(0);
  @$pb.TagNumber(1)
  set serverTimeMillis($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasServerTimeMillis() => $_has(0);
  @$pb.TagNumber(1)
  void clearServerTimeMillis() => $_clearField(1);
}

class Failure extends $pb.GeneratedMessage {
  factory Failure({
    $core.String? code,
    $core.String? message,
  }) {
    final result = create();
    if (code != null) result.code = code;
    if (message != null) result.message = message;
    return result;
  }

  Failure._();

  factory Failure.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory Failure.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Failure',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'code')
    ..aOS(2, _omitFieldNames ? '' : 'message')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Failure clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Failure copyWith(void Function(Failure) updates) =>
      super.copyWith((message) => updates(message as Failure)) as Failure;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static Failure create() => Failure._();
  @$core.override
  Failure createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static Failure getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<Failure>(create);
  static Failure? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get code => $_getSZ(0);
  @$pb.TagNumber(1)
  set code($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasCode() => $_has(0);
  @$pb.TagNumber(1)
  void clearCode() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get message => $_getSZ(1);
  @$pb.TagNumber(2)
  set message($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasMessage() => $_has(1);
  @$pb.TagNumber(2)
  void clearMessage() => $_clearField(2);
}

class Success extends $pb.GeneratedMessage {
  factory Success({
    $core.String? kind,
    $core.Iterable<$core.String>? ids,
  }) {
    final result = create();
    if (kind != null) result.kind = kind;
    if (ids != null) result.ids.addAll(ids);
    return result;
  }

  Success._();

  factory Success.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory Success.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Success',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'kind')
    ..pPS(2, _omitFieldNames ? '' : 'ids')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Success clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Success copyWith(void Function(Success) updates) =>
      super.copyWith((message) => updates(message as Success)) as Success;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static Success create() => Success._();
  @$core.override
  Success createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static Success getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<Success>(create);
  static Success? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get kind => $_getSZ(0);
  @$pb.TagNumber(1)
  set kind($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasKind() => $_has(0);
  @$pb.TagNumber(1)
  void clearKind() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<$core.String> get ids => $_getList(1);
}

class Ping extends $pb.GeneratedMessage {
  factory Ping({
    $fixnum.Int64? sentAtMillis,
  }) {
    final result = create();
    if (sentAtMillis != null) result.sentAtMillis = sentAtMillis;
    return result;
  }

  Ping._();

  factory Ping.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory Ping.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Ping',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'sentAtMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Ping clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Ping copyWith(void Function(Ping) updates) =>
      super.copyWith((message) => updates(message as Ping)) as Ping;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static Ping create() => Ping._();
  @$core.override
  Ping createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static Ping getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<Ping>(create);
  static Ping? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get sentAtMillis => $_getI64(0);
  @$pb.TagNumber(1)
  set sentAtMillis($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSentAtMillis() => $_has(0);
  @$pb.TagNumber(1)
  void clearSentAtMillis() => $_clearField(1);
}

class Pong extends $pb.GeneratedMessage {
  factory Pong({
    $fixnum.Int64? sentAtMillis,
    $fixnum.Int64? serverTimeMillis,
  }) {
    final result = create();
    if (sentAtMillis != null) result.sentAtMillis = sentAtMillis;
    if (serverTimeMillis != null) result.serverTimeMillis = serverTimeMillis;
    return result;
  }

  Pong._();

  factory Pong.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory Pong.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Pong',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'sentAtMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'serverTimeMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Pong clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Pong copyWith(void Function(Pong) updates) =>
      super.copyWith((message) => updates(message as Pong)) as Pong;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static Pong create() => Pong._();
  @$core.override
  Pong createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static Pong getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<Pong>(create);
  static Pong? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get sentAtMillis => $_getI64(0);
  @$pb.TagNumber(1)
  set sentAtMillis($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSentAtMillis() => $_has(0);
  @$pb.TagNumber(1)
  void clearSentAtMillis() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get serverTimeMillis => $_getI64(1);
  @$pb.TagNumber(2)
  set serverTimeMillis($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasServerTimeMillis() => $_has(1);
  @$pb.TagNumber(2)
  void clearServerTimeMillis() => $_clearField(2);
}

class KeyPackage extends $pb.GeneratedMessage {
  factory KeyPackage({
    $core.String? userId,
    $core.String? deviceId,
    $core.String? keyPackageRef,
    $core.List<$core.int>? keyPackage,
    $core.String? cipherSuite,
    $fixnum.Int64? notBefore,
    $fixnum.Int64? notAfter,
    $core.bool? lastResort,
  }) {
    final result = create();
    if (userId != null) result.userId = userId;
    if (deviceId != null) result.deviceId = deviceId;
    if (keyPackageRef != null) result.keyPackageRef = keyPackageRef;
    if (keyPackage != null) result.keyPackage = keyPackage;
    if (cipherSuite != null) result.cipherSuite = cipherSuite;
    if (notBefore != null) result.notBefore = notBefore;
    if (notAfter != null) result.notAfter = notAfter;
    if (lastResort != null) result.lastResort = lastResort;
    return result;
  }

  KeyPackage._();

  factory KeyPackage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory KeyPackage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'KeyPackage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'userId')
    ..aOS(2, _omitFieldNames ? '' : 'deviceId')
    ..aOS(3, _omitFieldNames ? '' : 'keyPackageRef')
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'keyPackage', $pb.PbFieldType.OY)
    ..aOS(5, _omitFieldNames ? '' : 'cipherSuite')
    ..a<$fixnum.Int64>(
        6, _omitFieldNames ? '' : 'notBefore', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        7, _omitFieldNames ? '' : 'notAfter', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOB(8, _omitFieldNames ? '' : 'lastResort')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  KeyPackage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  KeyPackage copyWith(void Function(KeyPackage) updates) =>
      super.copyWith((message) => updates(message as KeyPackage)) as KeyPackage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static KeyPackage create() => KeyPackage._();
  @$core.override
  KeyPackage createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static KeyPackage getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<KeyPackage>(create);
  static KeyPackage? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get userId => $_getSZ(0);
  @$pb.TagNumber(1)
  set userId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasUserId() => $_has(0);
  @$pb.TagNumber(1)
  void clearUserId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get deviceId => $_getSZ(1);
  @$pb.TagNumber(2)
  set deviceId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasDeviceId() => $_has(1);
  @$pb.TagNumber(2)
  void clearDeviceId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get keyPackageRef => $_getSZ(2);
  @$pb.TagNumber(3)
  set keyPackageRef($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasKeyPackageRef() => $_has(2);
  @$pb.TagNumber(3)
  void clearKeyPackageRef() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.List<$core.int> get keyPackage => $_getN(3);
  @$pb.TagNumber(4)
  set keyPackage($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasKeyPackage() => $_has(3);
  @$pb.TagNumber(4)
  void clearKeyPackage() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get cipherSuite => $_getSZ(4);
  @$pb.TagNumber(5)
  set cipherSuite($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasCipherSuite() => $_has(4);
  @$pb.TagNumber(5)
  void clearCipherSuite() => $_clearField(5);

  @$pb.TagNumber(6)
  $fixnum.Int64 get notBefore => $_getI64(5);
  @$pb.TagNumber(6)
  set notBefore($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasNotBefore() => $_has(5);
  @$pb.TagNumber(6)
  void clearNotBefore() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get notAfter => $_getI64(6);
  @$pb.TagNumber(7)
  set notAfter($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasNotAfter() => $_has(6);
  @$pb.TagNumber(7)
  void clearNotAfter() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.bool get lastResort => $_getBF(7);
  @$pb.TagNumber(8)
  set lastResort($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasLastResort() => $_has(7);
  @$pb.TagNumber(8)
  void clearLastResort() => $_clearField(8);
}

class PublishKeyPackage extends $pb.GeneratedMessage {
  factory PublishKeyPackage({
    KeyPackage? keyPackage,
  }) {
    final result = create();
    if (keyPackage != null) result.keyPackage = keyPackage;
    return result;
  }

  PublishKeyPackage._();

  factory PublishKeyPackage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory PublishKeyPackage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'PublishKeyPackage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOM<KeyPackage>(1, _omitFieldNames ? '' : 'keyPackage',
        subBuilder: KeyPackage.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PublishKeyPackage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PublishKeyPackage copyWith(void Function(PublishKeyPackage) updates) =>
      super.copyWith((message) => updates(message as PublishKeyPackage))
          as PublishKeyPackage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static PublishKeyPackage create() => PublishKeyPackage._();
  @$core.override
  PublishKeyPackage createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static PublishKeyPackage getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<PublishKeyPackage>(create);
  static PublishKeyPackage? _defaultInstance;

  @$pb.TagNumber(1)
  KeyPackage get keyPackage => $_getN(0);
  @$pb.TagNumber(1)
  set keyPackage(KeyPackage value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasKeyPackage() => $_has(0);
  @$pb.TagNumber(1)
  void clearKeyPackage() => $_clearField(1);
  @$pb.TagNumber(1)
  KeyPackage ensureKeyPackage() => $_ensure(0);
}

class GroupKeyPage extends $pb.GeneratedMessage {
  GroupKeyPage._();

  static GroupKeyPage create() => GroupKeyPage._();

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
    _omitMessageNames ? '' : 'GroupKeyPage',
    package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
    createEmptyInstance: create,
  )
    ..aOS(1, _omitFieldNames ? '' : 'conversationId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(3, _omitFieldNames ? '' : 'operationId')
    ..aOS(4, _omitFieldNames ? '' : 'rosterSha256')
    ..pPS(5, _omitFieldNames ? '' : 'invitees')
    ..aOS(6, _omitFieldNames ? '' : 'cursor')
    ..aOB(7, _omitFieldNames ? '' : 'invitation')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupKeyPage clone() => deepCopy();

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.override
  GroupKeyPage createEmptyInstance() => create();

  @$pb.TagNumber(1)
  $core.String get conversationId => $_getSZ(0);
  @$pb.TagNumber(1)
  set conversationId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $fixnum.Int64 get epoch => $_getI64(1);
  @$pb.TagNumber(2)
  set epoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(3)
  $core.String get operationId => $_getSZ(2);
  @$pb.TagNumber(3)
  set operationId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(4)
  $core.String get rosterSha256 => $_getSZ(3);
  @$pb.TagNumber(4)
  set rosterSha256($core.String value) => $_setString(3, value);
  @$pb.TagNumber(5)
  $pb.PbList<$core.String> get invitees => $_getList(4);
  @$pb.TagNumber(6)
  $core.String get cursor => $_getSZ(5);
  @$pb.TagNumber(6)
  set cursor($core.String value) => $_setString(5, value);
  @$pb.TagNumber(7)
  $core.bool get invitation => $_getBF(6);
  @$pb.TagNumber(7)
  set invitation($core.bool value) => $_setBool(6, value);
}

class ResolveKeyPackages extends $pb.GeneratedMessage {
  factory ResolveKeyPackages({
    $core.String? userId,
    $core.String? deviceId,
    $core.int? limit,
    GroupKeyPage? group,
  }) {
    final result = create();
    if (userId != null) result.userId = userId;
    if (deviceId != null) result.deviceId = deviceId;
    if (limit != null) result.limit = limit;
    if (group != null) result.group = group;
    return result;
  }

  ResolveKeyPackages._();

  factory ResolveKeyPackages.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory ResolveKeyPackages.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ResolveKeyPackages',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'userId')
    ..aOS(2, _omitFieldNames ? '' : 'deviceId')
    ..aI(3, _omitFieldNames ? '' : 'limit', fieldType: $pb.PbFieldType.OU3)
    ..aOM<GroupKeyPage>(4, _omitFieldNames ? '' : 'group', subBuilder: GroupKeyPage.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ResolveKeyPackages clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ResolveKeyPackages copyWith(void Function(ResolveKeyPackages) updates) =>
      super.copyWith((message) => updates(message as ResolveKeyPackages))
          as ResolveKeyPackages;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static ResolveKeyPackages create() => ResolveKeyPackages._();
  @$core.override
  ResolveKeyPackages createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static ResolveKeyPackages getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ResolveKeyPackages>(create);
  static ResolveKeyPackages? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get userId => $_getSZ(0);
  @$pb.TagNumber(1)
  set userId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasUserId() => $_has(0);
  @$pb.TagNumber(1)
  void clearUserId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get deviceId => $_getSZ(1);
  @$pb.TagNumber(2)
  set deviceId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasDeviceId() => $_has(1);
  @$pb.TagNumber(2)
  void clearDeviceId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get limit => $_getIZ(2);
  @$pb.TagNumber(3)
  set limit($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasLimit() => $_has(2);
  @$pb.TagNumber(3)
  void clearLimit() => $_clearField(3);
  @$pb.TagNumber(4)
  GroupKeyPage get group => $_getN(3);
  @$pb.TagNumber(4)
  set group(GroupKeyPage value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasGroup() => $_has(3);
}

class KeyPackageBatch extends $pb.GeneratedMessage {
  factory KeyPackageBatch({
    $core.Iterable<KeyPackage>? keyPackages,
    $core.String? nextCursor,
    $core.String? operationId,
  }) {
    final result = create();
    if (keyPackages != null) result.keyPackages.addAll(keyPackages);
    if (nextCursor != null) result.nextCursor = nextCursor;
    if (operationId != null) result.operationId = operationId;
    return result;
  }

  KeyPackageBatch._();

  factory KeyPackageBatch.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory KeyPackageBatch.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'KeyPackageBatch',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..pPM<KeyPackage>(1, _omitFieldNames ? '' : 'keyPackages',
        subBuilder: KeyPackage.create)
    ..aOS(2, _omitFieldNames ? '' : 'nextCursor')
    ..aOS(3, _omitFieldNames ? '' : 'operationId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  KeyPackageBatch clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  KeyPackageBatch copyWith(void Function(KeyPackageBatch) updates) =>
      super.copyWith((message) => updates(message as KeyPackageBatch))
          as KeyPackageBatch;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static KeyPackageBatch create() => KeyPackageBatch._();
  @$core.override
  KeyPackageBatch createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static KeyPackageBatch getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<KeyPackageBatch>(create);
  static KeyPackageBatch? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<KeyPackage> get keyPackages => $_getList(0);
  @$pb.TagNumber(2)
  $core.String get nextCursor => $_getSZ(1);
  @$pb.TagNumber(2)
  set nextCursor($core.String value) => $_setString(1, value);
  @$pb.TagNumber(3)
  $core.String get operationId => $_getSZ(2);
  @$pb.TagNumber(3)
  set operationId($core.String value) => $_setString(2, value);

}

class SendMessage extends $pb.GeneratedMessage {
  factory SendMessage({
    EncryptedMessage? message,
  }) {
    final result = create();
    if (message != null) result.message = message;
    return result;
  }

  SendMessage._();

  factory SendMessage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory SendMessage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SendMessage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOM<EncryptedMessage>(1, _omitFieldNames ? '' : 'message',
        subBuilder: EncryptedMessage.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SendMessage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SendMessage copyWith(void Function(SendMessage) updates) =>
      super.copyWith((message) => updates(message as SendMessage))
          as SendMessage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static SendMessage create() => SendMessage._();
  @$core.override
  SendMessage createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static SendMessage getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SendMessage>(create);
  static SendMessage? _defaultInstance;

  @$pb.TagNumber(1)
  EncryptedMessage get message => $_getN(0);
  @$pb.TagNumber(1)
  set message(EncryptedMessage value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasMessage() => $_has(0);
  @$pb.TagNumber(1)
  void clearMessage() => $_clearField(1);
  @$pb.TagNumber(1)
  EncryptedMessage ensureMessage() => $_ensure(0);
}

class SyncMessages extends $pb.GeneratedMessage {
  factory SyncMessages({
    $core.int? limit,
    $core.String? cursor,
  }) {
    final result = create();
    if (limit != null) result.limit = limit;
    if (cursor != null) result.cursor = cursor;
    return result;
  }

  SyncMessages._();

  factory SyncMessages.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory SyncMessages.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SyncMessages',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aI(1, _omitFieldNames ? '' : 'limit', fieldType: $pb.PbFieldType.OU3)
    ..aOS(2, _omitFieldNames ? '' : 'cursor')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SyncMessages clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SyncMessages copyWith(void Function(SyncMessages) updates) =>
      super.copyWith((message) => updates(message as SyncMessages))
          as SyncMessages;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static SyncMessages create() => SyncMessages._();
  @$core.override
  SyncMessages createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static SyncMessages getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SyncMessages>(create);
  static SyncMessages? _defaultInstance;

  @$pb.TagNumber(1)
  $core.int get limit => $_getIZ(0);
  @$pb.TagNumber(1)
  set limit($core.int value) => $_setUnsignedInt32(0, value);
  @$pb.TagNumber(1)
  $core.bool hasLimit() => $_has(0);
  @$pb.TagNumber(1)
  void clearLimit() => $_clearField(1);

  /// 当前设备邮箱中最后实际扫描的位置；客户端只透传服务端返回值。 / The position of the last actual scan in the current device mailbox; the client only transmits the return value of the server.
  @$pb.TagNumber(2)
  $core.String get cursor => $_getSZ(1);
  @$pb.TagNumber(2)
  set cursor($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasCursor() => $_has(1);
  @$pb.TagNumber(2)
  void clearCursor() => $_clearField(2);
}

class MessageBatch extends $pb.GeneratedMessage {
  factory MessageBatch({
    $core.Iterable<EncryptedMessage>? messages,
    $core.String? nextCursor,
  }) {
    final result = create();
    if (messages != null) result.messages.addAll(messages);
    if (nextCursor != null) result.nextCursor = nextCursor;
    return result;
  }

  MessageBatch._();

  factory MessageBatch.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory MessageBatch.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MessageBatch',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..pPM<EncryptedMessage>(1, _omitFieldNames ? '' : 'messages',
        subBuilder: EncryptedMessage.create)
    ..aOS(2, _omitFieldNames ? '' : 'nextCursor')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MessageBatch clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MessageBatch copyWith(void Function(MessageBatch) updates) =>
      super.copyWith((message) => updates(message as MessageBatch))
          as MessageBatch;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static MessageBatch create() => MessageBatch._();
  @$core.override
  MessageBatch createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static MessageBatch getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<MessageBatch>(create);
  static MessageBatch? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<EncryptedMessage> get messages => $_getList(0);

  /// 空值表示本轮到末尾；空消息页仍可能存在下一扫描位置。 / The empty value indicates that this turn is at the end; the empty message page may still have the next scan position.
  @$pb.TagNumber(2)
  $core.String get nextCursor => $_getSZ(1);
  @$pb.TagNumber(2)
  set nextCursor($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasNextCursor() => $_has(1);
  @$pb.TagNumber(2)
  void clearNextCursor() => $_clearField(2);
}

class AcknowledgeMessages extends $pb.GeneratedMessage {
  factory AcknowledgeMessages({
    $core.Iterable<$core.String>? messageIds,
  }) {
    final result = create();
    if (messageIds != null) result.messageIds.addAll(messageIds);
    return result;
  }

  AcknowledgeMessages._();

  factory AcknowledgeMessages.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory AcknowledgeMessages.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AcknowledgeMessages',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..pPS(1, _omitFieldNames ? '' : 'messageIds')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AcknowledgeMessages clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AcknowledgeMessages copyWith(void Function(AcknowledgeMessages) updates) =>
      super.copyWith((message) => updates(message as AcknowledgeMessages))
          as AcknowledgeMessages;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static AcknowledgeMessages create() => AcknowledgeMessages._();
  @$core.override
  AcknowledgeMessages createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static AcknowledgeMessages getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AcknowledgeMessages>(create);
  static AcknowledgeMessages? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<$core.String> get messageIds => $_getList(0);
}

class MessageAvailable extends $pb.GeneratedMessage {
  factory MessageAvailable({
    EncryptedMessage? message,
    $fixnum.Int64? expiresAtMillis,
  }) {
    final result = create();
    if (message != null) result.message = message;
    if (expiresAtMillis != null) result.expiresAtMillis = expiresAtMillis;
    return result;
  }

  MessageAvailable._();

  factory MessageAvailable.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory MessageAvailable.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MessageAvailable',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOM<EncryptedMessage>(4, _omitFieldNames ? '' : 'message',
        subBuilder: EncryptedMessage.create)
    ..a<$fixnum.Int64>(
        5, _omitFieldNames ? '' : 'expiresAtMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MessageAvailable clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MessageAvailable copyWith(void Function(MessageAvailable) updates) =>
      super.copyWith((message) => updates(message as MessageAvailable))
          as MessageAvailable;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static MessageAvailable create() => MessageAvailable._();
  @$core.override
  MessageAvailable createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static MessageAvailable getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<MessageAvailable>(create);
  static MessageAvailable? _defaultInstance;

  @$pb.TagNumber(4)
  EncryptedMessage get message => $_getN(0);
  @$pb.TagNumber(4)
  set message(EncryptedMessage value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasMessage() => $_has(0);
  @$pb.TagNumber(4)
  void clearMessage() => $_clearField(4);
  @$pb.TagNumber(4)
  EncryptedMessage ensureMessage() => $_ensure(0);

  @$pb.TagNumber(5)
  $fixnum.Int64 get expiresAtMillis => $_getI64(1);
  @$pb.TagNumber(5)
  set expiresAtMillis($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(5)
  $core.bool hasExpiresAtMillis() => $_has(1);
  @$pb.TagNumber(5)
  void clearExpiresAtMillis() => $_clearField(5);
}

/// 查询业务会话唯一已接受的 MLS 组。空 group_id 表示尚未建组。 / Query the only accepted MLS group of the business session. Empty group_id means that no group has been established.
class ResolveGroup extends $pb.GeneratedMessage {
  factory ResolveGroup({
    $core.String? conversationId,
    $core.bool? includeKeyPackages,
  }) {
    final result = create();
    if (conversationId != null) result.conversationId = conversationId;
    if (includeKeyPackages != null) result.includeKeyPackages = includeKeyPackages;
    return result;
  }

  ResolveGroup._();

  factory ResolveGroup.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory ResolveGroup.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ResolveGroup',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'conversationId')
    ..aOB(2, _omitFieldNames ? '' : 'includeKeyPackages')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ResolveGroup clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ResolveGroup copyWith(void Function(ResolveGroup) updates) =>
      super.copyWith((message) => updates(message as ResolveGroup))
          as ResolveGroup;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static ResolveGroup create() => ResolveGroup._();
  @$core.override
  ResolveGroup createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static ResolveGroup getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ResolveGroup>(create);
  static ResolveGroup? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get conversationId => $_getSZ(0);
  @$pb.TagNumber(1)
  set conversationId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasConversationId() => $_has(0);
  @$pb.TagNumber(1)
  void clearConversationId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get includeKeyPackages => $_getBF(1);
  @$pb.TagNumber(2)
  set includeKeyPackages($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasIncludeKeyPackages() => $_has(1);
  @$pb.TagNumber(2)
  void clearIncludeKeyPackages() => $_clearField(2);
}

class GroupBinding extends $pb.GeneratedMessage {
  factory GroupBinding({
    $core.String? conversationId,
    $core.List<$core.int>? groupId,
    KeyPackageBatch? keyPackages,
  }) {
    final result = create();
    if (conversationId != null) result.conversationId = conversationId;
    if (groupId != null) result.groupId = groupId;
    if (keyPackages != null) result.keyPackages = keyPackages;
    return result;
  }

  GroupBinding._();

  factory GroupBinding.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory GroupBinding.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupBinding',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'conversationId')
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..aOM<KeyPackageBatch>(3, _omitFieldNames ? '' : 'keyPackages',
        subBuilder: KeyPackageBatch.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupBinding clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupBinding copyWith(void Function(GroupBinding) updates) =>
      super.copyWith((message) => updates(message as GroupBinding))
          as GroupBinding;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static GroupBinding create() => GroupBinding._();
  @$core.override
  GroupBinding createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static GroupBinding getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<GroupBinding>(create);
  static GroupBinding? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get conversationId => $_getSZ(0);
  @$pb.TagNumber(1)
  set conversationId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasConversationId() => $_has(0);
  @$pb.TagNumber(1)
  void clearConversationId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get groupId => $_getN(1);
  @$pb.TagNumber(2)
  set groupId($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasGroupId() => $_has(1);
  @$pb.TagNumber(2)
  void clearGroupId() => $_clearField(2);

  @$pb.TagNumber(3)
  KeyPackageBatch get keyPackages => $_getN(2);
  @$pb.TagNumber(3)
  set keyPackages(KeyPackageBatch value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasKeyPackages() => $_has(2);
  @$pb.TagNumber(3)
  void clearKeyPackages() => $_clearField(3);
  @$pb.TagNumber(3)
  KeyPackageBatch ensureKeyPackages() => $_ensure(2);
}

/// 服务端仅决定投递次序。客户端用 OpenMLS 校验及合并 Commit、Welcome。 / The server only decides the delivery order. The client uses OpenMLS to verify and merge Commit and Welcome.
/// 重试须提交原 operation_id 与完全相同的内容，禁止换密文占用同一 epoch。 / To retry, you must submit exactly the same content as the original operation_id, and it is forbidden to change the ciphertext to occupy the same epoch.
class SubmitCommit extends $pb.GeneratedMessage {
  factory SubmitCommit({
    $core.String? conversationId,
    $core.List<$core.int>? groupId,
    $fixnum.Int64? epoch,
    $core.String? operationId,
    $core.List<$core.int>? commit,
    $core.Iterable<EncryptedMessage>? messages,
    $core.Iterable<$core.String>? removedUserIds,
    $core.List<$core.int>? groupWelcome,
    $core.int? transferSize,
    $core.String? transferSha256,
    $core.bool? prepareTransfer,
  }) {
    final result = create();
    if (conversationId != null) result.conversationId = conversationId;
    if (groupId != null) result.groupId = groupId;
    if (epoch != null) result.epoch = epoch;
    if (operationId != null) result.operationId = operationId;
    if (commit != null) result.commit = commit;
    if (messages != null) result.messages.addAll(messages);
    if (removedUserIds != null) result.removedUserIds.addAll(removedUserIds);
    if (groupWelcome != null) result.groupWelcome = groupWelcome;
    if (transferSize != null) result.transferSize = transferSize;
    if (transferSha256 != null) result.transferSha256 = transferSha256;
    if (prepareTransfer != null) result.prepareTransfer = prepareTransfer;
    return result;
  }

  SubmitCommit._();

  factory SubmitCommit.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory SubmitCommit.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SubmitCommit',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'conversationId')
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(4, _omitFieldNames ? '' : 'operationId')
    ..a<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'commit', $pb.PbFieldType.OY)
    ..pPM<EncryptedMessage>(6, _omitFieldNames ? '' : 'messages',
        subBuilder: EncryptedMessage.create)
    ..pPS(7, _omitFieldNames ? '' : 'removedUserIds')
    ..a<$core.List<$core.int>>(
        8, _omitFieldNames ? '' : 'groupWelcome', $pb.PbFieldType.OY)
    ..a<$core.int>(9, _omitFieldNames ? '' : 'transferSize', $pb.PbFieldType.OU3)
    ..aOS(10, _omitFieldNames ? '' : 'transferSha256')
    ..aOB(11, _omitFieldNames ? '' : 'prepareTransfer')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SubmitCommit clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SubmitCommit copyWith(void Function(SubmitCommit) updates) =>
      super.copyWith((message) => updates(message as SubmitCommit))
          as SubmitCommit;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static SubmitCommit create() => SubmitCommit._();
  @$core.override
  SubmitCommit createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static SubmitCommit getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SubmitCommit>(create);
  static SubmitCommit? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get conversationId => $_getSZ(0);
  @$pb.TagNumber(1)
  set conversationId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasConversationId() => $_has(0);
  @$pb.TagNumber(1)
  void clearConversationId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get groupId => $_getN(1);
  @$pb.TagNumber(2)
  set groupId($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasGroupId() => $_has(1);
  @$pb.TagNumber(2)
  void clearGroupId() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get epoch => $_getI64(2);
  @$pb.TagNumber(3)
  set epoch($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasEpoch() => $_has(2);
  @$pb.TagNumber(3)
  void clearEpoch() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get operationId => $_getSZ(3);
  @$pb.TagNumber(4)
  set operationId($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasOperationId() => $_has(3);
  @$pb.TagNumber(4)
  void clearOperationId() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.List<$core.int> get commit => $_getN(4);
  @$pb.TagNumber(5)
  set commit($core.List<$core.int> value) => $_setBytes(4, value);
  @$pb.TagNumber(5)
  $core.bool hasCommit() => $_has(4);
  @$pb.TagNumber(5)
  void clearCommit() => $_clearField(5);

  @$pb.TagNumber(6)
  $pb.PbList<EncryptedMessage> get messages => $_getList(5);

  @$pb.TagNumber(7)
  $pb.PbList<$core.String> get removedUserIds => $_getList(6);

  @$pb.TagNumber(8)
  $core.List<$core.int> get groupWelcome => $_getN(7);
  @$pb.TagNumber(8)
  set groupWelcome($core.List<$core.int> value) => $_setBytes(7, value);
  @$pb.TagNumber(9)
  $core.int get transferSize => $_getIZ(8);
  @$pb.TagNumber(9)
  set transferSize($core.int value) => $_setUnsignedInt32(8, value);
  @$pb.TagNumber(9)
  $core.bool hasTransferSize() => $_has(8);
  @$pb.TagNumber(9)
  void clearTransferSize() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.String get transferSha256 => $_getSZ(9);
  @$pb.TagNumber(10)
  set transferSha256($core.String value) => $_setString(9, value);
  @$pb.TagNumber(10)
  $core.bool hasTransferSha256() => $_has(9);
  @$pb.TagNumber(10)
  void clearTransferSha256() => $_clearField(10);

  @$pb.TagNumber(11)
  $core.bool get prepareTransfer => $_getBF(10);
  @$pb.TagNumber(11)
  set prepareTransfer($core.bool value) => $_setBool(10, value);
  @$pb.TagNumber(11)
  $core.bool hasPrepareTransfer() => $_has(10);
  @$pb.TagNumber(11)
  void clearPrepareTransfer() => $_clearField(11);

}

class RecoverCommit extends $pb.GeneratedMessage {
  factory RecoverCommit({
    $core.List<$core.int>? previousGroup,
    SubmitCommit? commit,
  }) {
    final result = create();
    if (previousGroup != null) result.previousGroup = previousGroup;
    if (commit != null) result.commit = commit;
    return result;
  }

  RecoverCommit._();

  factory RecoverCommit.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory RecoverCommit.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RecoverCommit',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..a<$core.List<$core.int>>(1, _omitFieldNames ? '' : 'previousGroup', $pb.PbFieldType.OY)
    ..aOM<SubmitCommit>(2, _omitFieldNames ? '' : 'commit', subBuilder: SubmitCommit.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RecoverCommit clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RecoverCommit copyWith(void Function(RecoverCommit) updates) =>
      super.copyWith((message) => updates(message as RecoverCommit))
          as RecoverCommit;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static RecoverCommit create() => RecoverCommit._();
  @$core.override
  RecoverCommit createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static RecoverCommit getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RecoverCommit>(create);
  static RecoverCommit? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get previousGroup => $_getN(0);
  @$pb.TagNumber(1)
  set previousGroup($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPreviousGroup() => $_has(0);
  @$pb.TagNumber(1)
  void clearPreviousGroup() => $_clearField(1);

  @$pb.TagNumber(2)
  SubmitCommit get commit => $_getN(1);
  @$pb.TagNumber(2)
  set commit(SubmitCommit value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasCommit() => $_has(1);
  @$pb.TagNumber(2)
  void clearCommit() => $_clearField(2);
}

class BeginAttachment extends $pb.GeneratedMessage {
  factory BeginAttachment({
    AttachmentMetadata? attachment,
  }) {
    final result = create();
    if (attachment != null) result.attachment = attachment;
    return result;
  }

  BeginAttachment._();

  factory BeginAttachment.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory BeginAttachment.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BeginAttachment',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOM<AttachmentMetadata>(1, _omitFieldNames ? '' : 'attachment',
        subBuilder: AttachmentMetadata.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BeginAttachment clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BeginAttachment copyWith(void Function(BeginAttachment) updates) =>
      super.copyWith((message) => updates(message as BeginAttachment))
          as BeginAttachment;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static BeginAttachment create() => BeginAttachment._();
  @$core.override
  BeginAttachment createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static BeginAttachment getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BeginAttachment>(create);
  static BeginAttachment? _defaultInstance;

  @$pb.TagNumber(1)
  AttachmentMetadata get attachment => $_getN(0);
  @$pb.TagNumber(1)
  set attachment(AttachmentMetadata value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasAttachment() => $_has(0);
  @$pb.TagNumber(1)
  void clearAttachment() => $_clearField(1);
  @$pb.TagNumber(1)
  AttachmentMetadata ensureAttachment() => $_ensure(0);
}

class CompleteAttachment extends $pb.GeneratedMessage {
  factory CompleteAttachment({
    $core.String? attachmentId,
  }) {
    final result = create();
    if (attachmentId != null) result.attachmentId = attachmentId;
    return result;
  }

  CompleteAttachment._();

  factory CompleteAttachment.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory CompleteAttachment.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'CompleteAttachment',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'attachmentId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CompleteAttachment clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CompleteAttachment copyWith(void Function(CompleteAttachment) updates) =>
      super.copyWith((message) => updates(message as CompleteAttachment))
          as CompleteAttachment;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static CompleteAttachment create() => CompleteAttachment._();
  @$core.override
  CompleteAttachment createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static CompleteAttachment getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<CompleteAttachment>(create);
  static CompleteAttachment? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get attachmentId => $_getSZ(0);
  @$pb.TagNumber(1)
  set attachmentId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAttachmentId() => $_has(0);
  @$pb.TagNumber(1)
  void clearAttachmentId() => $_clearField(1);
}

class AttachmentReady extends $pb.GeneratedMessage {
  factory AttachmentReady({
    $core.String? attachmentId,
  }) {
    final result = create();
    if (attachmentId != null) result.attachmentId = attachmentId;
    return result;
  }

  AttachmentReady._();

  factory AttachmentReady.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory AttachmentReady.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachmentReady',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'attachmentId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachmentReady clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachmentReady copyWith(void Function(AttachmentReady) updates) =>
      super.copyWith((message) => updates(message as AttachmentReady))
          as AttachmentReady;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static AttachmentReady create() => AttachmentReady._();
  @$core.override
  AttachmentReady createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static AttachmentReady getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AttachmentReady>(create);
  static AttachmentReady? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get attachmentId => $_getSZ(0);
  @$pb.TagNumber(1)
  set attachmentId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAttachmentId() => $_has(0);
  @$pb.TagNumber(1)
  void clearAttachmentId() => $_clearField(1);
}

class AcknowledgeAttachment extends $pb.GeneratedMessage {
  factory AcknowledgeAttachment({
    $core.String? attachmentId,
    $core.String? ownerCid,
  }) {
    final result = create();
    if (attachmentId != null) result.attachmentId = attachmentId;
    if (ownerCid != null) result.ownerCid = ownerCid;
    return result;
  }

  AcknowledgeAttachment._();

  factory AcknowledgeAttachment.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory AcknowledgeAttachment.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AcknowledgeAttachment',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'attachmentId')
    ..aOS(2, _omitFieldNames ? '' : 'ownerCid')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AcknowledgeAttachment clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AcknowledgeAttachment copyWith(
          void Function(AcknowledgeAttachment) updates) =>
      super.copyWith((message) => updates(message as AcknowledgeAttachment))
          as AcknowledgeAttachment;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static AcknowledgeAttachment create() => AcknowledgeAttachment._();
  @$core.override
  AcknowledgeAttachment createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static AcknowledgeAttachment getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AcknowledgeAttachment>(create);
  static AcknowledgeAttachment? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get attachmentId => $_getSZ(0);
  @$pb.TagNumber(1)
  set attachmentId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAttachmentId() => $_has(0);
  @$pb.TagNumber(1)
  void clearAttachmentId() => $_clearField(1);

  /// 只定位上传者的 CID，收件权限仍由服务端从附件验证。 / Only locate the uploader's CID, and the receiving permission is still verified by the server from the attachment.
  @$pb.TagNumber(2)
  $core.String get ownerCid => $_getSZ(1);
  @$pb.TagNumber(2)
  set ownerCid($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasOwnerCid() => $_has(1);
  @$pb.TagNumber(2)
  void clearOwnerCid() => $_clearField(2);
}

class AbortAttachment extends $pb.GeneratedMessage {
  factory AbortAttachment({
    $core.String? attachmentId,
  }) {
    final result = create();
    if (attachmentId != null) result.attachmentId = attachmentId;
    return result;
  }

  AbortAttachment._();

  factory AbortAttachment.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory AbortAttachment.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AbortAttachment',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'attachmentId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AbortAttachment clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AbortAttachment copyWith(void Function(AbortAttachment) updates) =>
      super.copyWith((message) => updates(message as AbortAttachment))
          as AbortAttachment;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static AbortAttachment create() => AbortAttachment._();
  @$core.override
  AbortAttachment createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static AbortAttachment getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AbortAttachment>(create);
  static AbortAttachment? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get attachmentId => $_getSZ(0);
  @$pb.TagNumber(1)
  set attachmentId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAttachmentId() => $_has(0);
  @$pb.TagNumber(1)
  void clearAttachmentId() => $_clearField(1);
}

class RegisterPush extends $pb.GeneratedMessage {
  factory RegisterPush({
    $core.String? platform,
    $core.String? token,
    $core.String? apnsEnv,
  }) {
    final result = create();
    if (platform != null) result.platform = platform;
    if (token != null) result.token = token;
    if (apnsEnv != null) result.apnsEnv = apnsEnv;
    return result;
  }

  RegisterPush._();

  factory RegisterPush.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory RegisterPush.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RegisterPush',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'platform')
    ..aOS(2, _omitFieldNames ? '' : 'token')
    ..aOS(3, _omitFieldNames ? '' : 'apnsEnv')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RegisterPush clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RegisterPush copyWith(void Function(RegisterPush) updates) =>
      super.copyWith((message) => updates(message as RegisterPush))
          as RegisterPush;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static RegisterPush create() => RegisterPush._();
  @$core.override
  RegisterPush createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static RegisterPush getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RegisterPush>(create);
  static RegisterPush? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get platform => $_getSZ(0);
  @$pb.TagNumber(1)
  set platform($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPlatform() => $_has(0);
  @$pb.TagNumber(1)
  void clearPlatform() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get token => $_getSZ(1);
  @$pb.TagNumber(2)
  set token($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasToken() => $_has(1);
  @$pb.TagNumber(2)
  void clearToken() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get apnsEnv => $_getSZ(2);
  @$pb.TagNumber(3)
  set apnsEnv($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasApnsEnv() => $_has(2);
  @$pb.TagNumber(3)
  void clearApnsEnv() => $_clearField(3);
}

class RemovePush extends $pb.GeneratedMessage {
  factory RemovePush({
    $core.String? platform,
  }) {
    final result = create();
    if (platform != null) result.platform = platform;
    return result;
  }

  RemovePush._();

  factory RemovePush.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory RemovePush.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RemovePush',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'platform')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemovePush clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemovePush copyWith(void Function(RemovePush) updates) =>
      super.copyWith((message) => updates(message as RemovePush)) as RemovePush;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static RemovePush create() => RemovePush._();
  @$core.override
  RemovePush createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static RemovePush getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RemovePush>(create);
  static RemovePush? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get platform => $_getSZ(0);
  @$pb.TagNumber(1)
  set platform($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPlatform() => $_has(0);
  @$pb.TagNumber(1)
  void clearPlatform() => $_clearField(1);
}

/// 一个接收设备的中性路由身份。 / The neutral routing identity of a receiving device.
class Recipient extends $pb.GeneratedMessage {
  factory Recipient({
    $core.String? userId,
    $core.String? deviceId,
  }) {
    final result = create();
    if (userId != null) result.userId = userId;
    if (deviceId != null) result.deviceId = deviceId;
    return result;
  }

  Recipient._();

  factory Recipient.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory Recipient.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Recipient',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'userId')
    ..aOS(2, _omitFieldNames ? '' : 'deviceId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Recipient clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Recipient copyWith(void Function(Recipient) updates) =>
      super.copyWith((message) => updates(message as Recipient)) as Recipient;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static Recipient create() => Recipient._();
  @$core.override
  Recipient createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static Recipient getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<Recipient>(create);
  static Recipient? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get userId => $_getSZ(0);
  @$pb.TagNumber(1)
  set userId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasUserId() => $_has(0);
  @$pb.TagNumber(1)
  void clearUserId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get deviceId => $_getSZ(1);
  @$pb.TagNumber(2)
  set deviceId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasDeviceId() => $_has(1);
  @$pb.TagNumber(2)
  void clearDeviceId() => $_clearField(2);
}

/// OpenMLS 为一个接收设备产生的独立密文。 / OpenMLS is an independent cipatertext generated by a receiving device.
class GroupWireReference extends $pb.GeneratedMessage {
  factory GroupWireReference({
    $core.String? operationId,
    $core.String? kind,
    $core.int? size,
    $core.String? sha256,
  }) {
    final result = create();
    if (operationId != null) result.operationId = operationId;
    if (kind != null) result.kind = kind;
    if (size != null) result.size = size;
    if (sha256 != null) result.sha256 = sha256;
    return result;
  }

  GroupWireReference._();

  factory GroupWireReference.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory GroupWireReference.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupWireReference',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'operationId')
    ..aOS(2, _omitFieldNames ? '' : 'kind')
    ..a<$core.int>(3, _omitFieldNames ? '' : 'size', $pb.PbFieldType.OU3)
    ..aOS(4, _omitFieldNames ? '' : 'sha256')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupWireReference clone() => deepCopy();

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static GroupWireReference create() => GroupWireReference._();
  @$core.override
  GroupWireReference createEmptyInstance() => create();

  @$pb.TagNumber(1)
  $core.String get operationId => $_getSZ(0);
  @$pb.TagNumber(1)
  set operationId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasOperationId() => $_has(0);
  @$pb.TagNumber(1)
  void clearOperationId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get kind => $_getSZ(1);
  @$pb.TagNumber(2)
  set kind($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasKind() => $_has(1);
  @$pb.TagNumber(2)
  void clearKind() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get size => $_getIZ(2);
  @$pb.TagNumber(3)
  set size($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSize() => $_has(2);
  @$pb.TagNumber(3)
  void clearSize() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get sha256 => $_getSZ(3);
  @$pb.TagNumber(4)
  set sha256($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSha256() => $_has(3);
  @$pb.TagNumber(4)
  void clearSha256() => $_clearField(4);

}

class EncryptedDelivery extends $pb.GeneratedMessage {
  factory EncryptedDelivery({
    Recipient? recipient,
    $core.List<$core.int>? openmlsCiphertext,
    GroupWireReference? groupWire,
  }) {
    final result = create();
    if (recipient != null) result.recipient = recipient;
    if (openmlsCiphertext != null) result.openmlsCiphertext = openmlsCiphertext;
    if (groupWire != null) result.groupWire = groupWire;
    return result;
  }

  EncryptedDelivery._();

  factory EncryptedDelivery.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory EncryptedDelivery.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'EncryptedDelivery',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOM<Recipient>(1, _omitFieldNames ? '' : 'recipient',
        subBuilder: Recipient.create)
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'openmlsCiphertext', $pb.PbFieldType.OY)
    ..aOM<GroupWireReference>(3, _omitFieldNames ? '' : 'groupWire',
        subBuilder: GroupWireReference.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EncryptedDelivery clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EncryptedDelivery copyWith(void Function(EncryptedDelivery) updates) =>
      super.copyWith((message) => updates(message as EncryptedDelivery))
          as EncryptedDelivery;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static EncryptedDelivery create() => EncryptedDelivery._();
  @$core.override
  EncryptedDelivery createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static EncryptedDelivery getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<EncryptedDelivery>(create);
  static EncryptedDelivery? _defaultInstance;

  @$pb.TagNumber(1)
  Recipient get recipient => $_getN(0);
  @$pb.TagNumber(1)
  set recipient(Recipient value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasRecipient() => $_has(0);
  @$pb.TagNumber(1)
  void clearRecipient() => $_clearField(1);
  @$pb.TagNumber(1)
  Recipient ensureRecipient() => $_ensure(0);

  @$pb.TagNumber(2)
  $core.List<$core.int> get openmlsCiphertext => $_getN(1);
  @$pb.TagNumber(2)
  set openmlsCiphertext($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasOpenmlsCiphertext() => $_has(1);
  @$pb.TagNumber(2)
  void clearOpenmlsCiphertext() => $_clearField(2);
  @$pb.TagNumber(3)
  GroupWireReference get groupWire => $_getN(2);
  @$pb.TagNumber(3)
  set groupWire(GroupWireReference value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasGroupWire() => $_has(2);
  @$pb.TagNumber(3)
  void clearGroupWire() => $_clearField(3);
  @$pb.TagNumber(3)
  GroupWireReference ensureGroupWire() => $_ensure(2);

}

/// 一条逻辑消息。message_id 是消息全链路唯一编号。 / A logical message. message_id is the unique number of the message full link.
class EncryptedMessage extends $pb.GeneratedMessage {
  factory EncryptedMessage({
    $core.String? messageId,
    $core.String? conversationId,
    $core.String? senderUserId,
    $core.String? senderDeviceId,
    $core.Iterable<EncryptedDelivery>? deliveries,
    $fixnum.Int64? createdAtMillis,
    $core.List<$core.int>? groupId,
    $fixnum.Int64? groupEpoch,
  }) {
    final result = create();
    if (messageId != null) result.messageId = messageId;
    if (conversationId != null) result.conversationId = conversationId;
    if (senderUserId != null) result.senderUserId = senderUserId;
    if (senderDeviceId != null) result.senderDeviceId = senderDeviceId;
    if (deliveries != null) result.deliveries.addAll(deliveries);
    if (createdAtMillis != null) result.createdAtMillis = createdAtMillis;
    if (groupId != null) result.groupId = groupId;
    if (groupEpoch != null) result.groupEpoch = groupEpoch;
    return result;
  }

  EncryptedMessage._();

  factory EncryptedMessage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory EncryptedMessage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'EncryptedMessage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'messageId')
    ..aOS(2, _omitFieldNames ? '' : 'conversationId')
    ..aOS(3, _omitFieldNames ? '' : 'senderUserId')
    ..aOS(4, _omitFieldNames ? '' : 'senderDeviceId')
    ..pPM<EncryptedDelivery>(5, _omitFieldNames ? '' : 'deliveries',
        subBuilder: EncryptedDelivery.create)
    ..a<$fixnum.Int64>(
        6, _omitFieldNames ? '' : 'createdAtMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$core.List<$core.int>>(
        7, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(8, _omitFieldNames ? '' : 'groupEpoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EncryptedMessage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EncryptedMessage copyWith(void Function(EncryptedMessage) updates) =>
      super.copyWith((message) => updates(message as EncryptedMessage))
          as EncryptedMessage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static EncryptedMessage create() => EncryptedMessage._();
  @$core.override
  EncryptedMessage createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static EncryptedMessage getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<EncryptedMessage>(create);
  static EncryptedMessage? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get messageId => $_getSZ(0);
  @$pb.TagNumber(1)
  set messageId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasMessageId() => $_has(0);
  @$pb.TagNumber(1)
  void clearMessageId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get conversationId => $_getSZ(1);
  @$pb.TagNumber(2)
  set conversationId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasConversationId() => $_has(1);
  @$pb.TagNumber(2)
  void clearConversationId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get senderUserId => $_getSZ(2);
  @$pb.TagNumber(3)
  set senderUserId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSenderUserId() => $_has(2);
  @$pb.TagNumber(3)
  void clearSenderUserId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get senderDeviceId => $_getSZ(3);
  @$pb.TagNumber(4)
  set senderDeviceId($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSenderDeviceId() => $_has(3);
  @$pb.TagNumber(4)
  void clearSenderDeviceId() => $_clearField(4);

  @$pb.TagNumber(5)
  $pb.PbList<EncryptedDelivery> get deliveries => $_getList(4);

  @$pb.TagNumber(6)
  $fixnum.Int64 get createdAtMillis => $_getI64(5);
  @$pb.TagNumber(6)
  set createdAtMillis($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasCreatedAtMillis() => $_has(5);
  @$pb.TagNumber(6)
  void clearCreatedAtMillis() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.List<$core.int> get groupId => $_getN(6);
  @$pb.TagNumber(7)
  set groupId($core.List<$core.int> value) => $_setBytes(6, value);
  @$pb.TagNumber(7)
  $core.bool hasGroupId() => $_has(6);
  @$pb.TagNumber(7)
  void clearGroupId() => $_clearField(7);
  @$pb.TagNumber(8)
  $fixnum.Int64 get groupEpoch => $_getI64(7);
  @$pb.TagNumber(8)
  set groupEpoch($fixnum.Int64 value) => $_setInt64(7, value);
  @$pb.TagNumber(8)
  $core.bool hasGroupEpoch() => $_has(7);
  @$pb.TagNumber(8)
  void clearGroupEpoch() => $_clearField(8);

}

/// chat 内部使用的设备路由快照。 / The snapshot of the device routing used inside chat.
class ChatRoute extends $pb.GeneratedMessage {
  factory ChatRoute({
    $core.String? peerUserId,
    $core.String? deviceId,
    $fixnum.Int64? createdAtMillis,
    $fixnum.Int64? expiresAtMillis,
  }) {
    final result = create();
    if (peerUserId != null) result.peerUserId = peerUserId;
    if (deviceId != null) result.deviceId = deviceId;
    if (createdAtMillis != null) result.createdAtMillis = createdAtMillis;
    if (expiresAtMillis != null) result.expiresAtMillis = expiresAtMillis;
    return result;
  }

  ChatRoute._();

  factory ChatRoute.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory ChatRoute.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ChatRoute',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'peerUserId')
    ..aOS(2, _omitFieldNames ? '' : 'deviceId')
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'createdAtMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'expiresAtMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChatRoute clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChatRoute copyWith(void Function(ChatRoute) updates) =>
      super.copyWith((message) => updates(message as ChatRoute)) as ChatRoute;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static ChatRoute create() => ChatRoute._();
  @$core.override
  ChatRoute createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static ChatRoute getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ChatRoute>(create);
  static ChatRoute? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get peerUserId => $_getSZ(0);
  @$pb.TagNumber(1)
  set peerUserId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPeerUserId() => $_has(0);
  @$pb.TagNumber(1)
  void clearPeerUserId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get deviceId => $_getSZ(1);
  @$pb.TagNumber(2)
  set deviceId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasDeviceId() => $_has(1);
  @$pb.TagNumber(2)
  void clearDeviceId() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get createdAtMillis => $_getI64(2);
  @$pb.TagNumber(3)
  set createdAtMillis($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasCreatedAtMillis() => $_has(2);
  @$pb.TagNumber(3)
  void clearCreatedAtMillis() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get expiresAtMillis => $_getI64(3);
  @$pb.TagNumber(4)
  set expiresAtMillis($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasExpiresAtMillis() => $_has(3);
  @$pb.TagNumber(4)
  void clearExpiresAtMillis() => $_clearField(4);
}

/// 一块端到端加密附件的密文字节摘要。 / A summary of the secret text section of the end-to-end encrypted attachment.
class AttachmentChunk extends $pb.GeneratedMessage {
  factory AttachmentChunk({
    $core.int? chunkIndex,
    $fixnum.Int64? cipherByteSize,
    $core.String? cipherSha256,
  }) {
    final result = create();
    if (chunkIndex != null) result.chunkIndex = chunkIndex;
    if (cipherByteSize != null) result.cipherByteSize = cipherByteSize;
    if (cipherSha256 != null) result.cipherSha256 = cipherSha256;
    return result;
  }

  AttachmentChunk._();

  factory AttachmentChunk.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory AttachmentChunk.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachmentChunk',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aI(1, _omitFieldNames ? '' : 'chunkIndex', fieldType: $pb.PbFieldType.OU3)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'cipherByteSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(3, _omitFieldNames ? '' : 'cipherSha256')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachmentChunk clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachmentChunk copyWith(void Function(AttachmentChunk) updates) =>
      super.copyWith((message) => updates(message as AttachmentChunk))
          as AttachmentChunk;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static AttachmentChunk create() => AttachmentChunk._();
  @$core.override
  AttachmentChunk createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static AttachmentChunk getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AttachmentChunk>(create);
  static AttachmentChunk? _defaultInstance;

  @$pb.TagNumber(1)
  $core.int get chunkIndex => $_getIZ(0);
  @$pb.TagNumber(1)
  set chunkIndex($core.int value) => $_setUnsignedInt32(0, value);
  @$pb.TagNumber(1)
  $core.bool hasChunkIndex() => $_has(0);
  @$pb.TagNumber(1)
  void clearChunkIndex() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get cipherByteSize => $_getI64(1);
  @$pb.TagNumber(2)
  set cipherByteSize($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasCipherByteSize() => $_has(1);
  @$pb.TagNumber(2)
  void clearCipherByteSize() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get cipherSha256 => $_getSZ(2);
  @$pb.TagNumber(3)
  set cipherSha256($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasCipherSha256() => $_has(2);
  @$pb.TagNumber(3)
  void clearCipherSha256() => $_clearField(3);
}

/// 附件控制面元数据。服务端永远拿不到内容密钥和明文字节。 / Attachment control surface metadata. The server can never get the content key and plaintext.

class GroupAttachment extends $pb.GeneratedMessage {
  GroupAttachment._();

  static GroupAttachment create() => GroupAttachment._();

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
    _omitMessageNames ? '' : 'GroupAttachment',
    package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
    createEmptyInstance: create,
  )
    ..aOS(1, _omitFieldNames ? '' : 'conversationId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(3, _omitFieldNames ? '' : 'rosterSha256')
    ..aI(4, _omitFieldNames ? '' : 'sidecarSize', fieldType: $pb.PbFieldType.OU3)
    ..aOS(5, _omitFieldNames ? '' : 'sidecarSha256')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupAttachment clone() => deepCopy();

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.override
  GroupAttachment createEmptyInstance() => create();

  @$pb.TagNumber(1)
  $core.String get conversationId => $_getSZ(0);
  @$pb.TagNumber(1)
  set conversationId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $fixnum.Int64 get epoch => $_getI64(1);
  @$pb.TagNumber(2)
  set epoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(3)
  $core.String get rosterSha256 => $_getSZ(2);
  @$pb.TagNumber(3)
  set rosterSha256($core.String value) => $_setString(2, value);
  @$pb.TagNumber(4)
  $core.int get sidecarSize => $_getIZ(3);
  @$pb.TagNumber(4)
  set sidecarSize($core.int value) => $_setUnsignedInt32(3, value);
  @$pb.TagNumber(5)
  $core.String get sidecarSha256 => $_getSZ(4);
  @$pb.TagNumber(5)
  set sidecarSha256($core.String value) => $_setString(4, value);
}

class AttachmentMetadata extends $pb.GeneratedMessage {
  factory AttachmentMetadata({
    $core.String? attachmentId,
    $core.String? senderUserId,
    $core.Iterable<$core.String>? recipientUserIds,
    $core.Iterable<AttachmentChunk>? chunks,
    $fixnum.Int64? cipherByteSize,
    $core.String? cipherSha256,
    $fixnum.Int64? createdAtMillis,
    GroupAttachment? group,
  }) {
    final result = create();
    if (attachmentId != null) result.attachmentId = attachmentId;
    if (senderUserId != null) result.senderUserId = senderUserId;
    if (recipientUserIds != null)
      result.recipientUserIds.addAll(recipientUserIds);
    if (chunks != null) result.chunks.addAll(chunks);
    if (cipherByteSize != null) result.cipherByteSize = cipherByteSize;
    if (cipherSha256 != null) result.cipherSha256 = cipherSha256;
    if (createdAtMillis != null) result.createdAtMillis = createdAtMillis;
    if (group != null) result.group = group;
    return result;
  }

  AttachmentMetadata._();

  factory AttachmentMetadata.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory AttachmentMetadata.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachmentMetadata',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'attachmentId')
    ..aOS(2, _omitFieldNames ? '' : 'senderUserId')
    ..pPS(3, _omitFieldNames ? '' : 'recipientUserIds')
    ..pPM<AttachmentChunk>(4, _omitFieldNames ? '' : 'chunks',
        subBuilder: AttachmentChunk.create)
    ..a<$fixnum.Int64>(
        5, _omitFieldNames ? '' : 'cipherByteSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(6, _omitFieldNames ? '' : 'cipherSha256')
    ..a<$fixnum.Int64>(
        7, _omitFieldNames ? '' : 'createdAtMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOM<GroupAttachment>(8, _omitFieldNames ? '' : 'group', subBuilder: GroupAttachment.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachmentMetadata clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachmentMetadata copyWith(void Function(AttachmentMetadata) updates) =>
      super.copyWith((message) => updates(message as AttachmentMetadata))
          as AttachmentMetadata;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static AttachmentMetadata create() => AttachmentMetadata._();
  @$core.override
  AttachmentMetadata createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static AttachmentMetadata getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AttachmentMetadata>(create);
  static AttachmentMetadata? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get attachmentId => $_getSZ(0);
  @$pb.TagNumber(1)
  set attachmentId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAttachmentId() => $_has(0);
  @$pb.TagNumber(1)
  void clearAttachmentId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get senderUserId => $_getSZ(1);
  @$pb.TagNumber(2)
  set senderUserId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSenderUserId() => $_has(1);
  @$pb.TagNumber(2)
  void clearSenderUserId() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<$core.String> get recipientUserIds => $_getList(2);

  @$pb.TagNumber(4)
  $pb.PbList<AttachmentChunk> get chunks => $_getList(3);

  @$pb.TagNumber(5)
  $fixnum.Int64 get cipherByteSize => $_getI64(4);
  @$pb.TagNumber(5)
  set cipherByteSize($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasCipherByteSize() => $_has(4);
  @$pb.TagNumber(5)
  void clearCipherByteSize() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get cipherSha256 => $_getSZ(5);
  @$pb.TagNumber(6)
  set cipherSha256($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasCipherSha256() => $_has(5);
  @$pb.TagNumber(6)
  void clearCipherSha256() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get createdAtMillis => $_getI64(6);
  @$pb.TagNumber(7)
  set createdAtMillis($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasCreatedAtMillis() => $_has(6);
  @$pb.TagNumber(7)
  void clearCreatedAtMillis() => $_clearField(7);
  @$pb.TagNumber(8)
  GroupAttachment get group => $_getN(7);
  @$pb.TagNumber(8)
  set group(GroupAttachment value) => $_setField(8, value);
  @$pb.TagNumber(8)
  $core.bool hasGroup() => $_has(7);

}

// 封装每设备密文路由及投递记录，复用唯一Protobuf消息。 / Encapsulate the cidtext routing and delivery records of each device, and reuse the unique Protobuf message.

/// 每个传输记录只承载一个接收设备，并使用稳定的设备投递编号。 / Each transmission record only carries one receiving device and uses a stable device delivery number.
/// 同一逻辑消息复用一份OpenMLS密文，分别持久化每台设备的投递事实。 / The same logical message reuses an OpenMLS midtext to perpetuate the delivery facts of each device respectively.
extension EncryptedMessageDeliveryView on EncryptedMessage {
  EncryptedDelivery get onlyDelivery {
    if (deliveries.length != 1 || !deliveries.single.hasRecipient()) {
      throw StateError('encrypted message must contain exactly one delivery');
    }
    return deliveries.single;
  }

  String get recipientUserId => onlyDelivery.recipient.userId;
  String get recipientDeviceId => onlyDelivery.recipient.deviceId;
  List<int> get openmlsCiphertext => onlyDelivery.openmlsCiphertext;
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
