// 协调群聊天收发、提交与原成员围栏。 / Coordinate the sending and receiving of group chats, submissions and fences with the original members.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:chat/group/delivery.dart';
import 'package:chat/group/members.dart';
import 'package:chat/message/content.dart';
import 'package:chat/message/flow.dart';
import 'package:chat/mls/protocol.dart';
import 'package:chat/models.dart';
import 'package:chat/store.dart';
import 'package:chat/transport/attachment.dart' show ChatConnectionException;
import 'package:chat/transport/connection.dart';
import 'package:citizen_network/frame.dart' show SubmitCommit;
import 'package:citizen_network/message.dart';
import 'package:crypto/crypto.dart';
import 'package:fixnum/fixnum.dart';

// 协调群加解密、成员扇出、epoch顺序及本地提交和可靠投递。 / Coordinate group addition decryption, member fan out, epoch order and local submission and reliable delivery.

// 私密小群收发编排。串起 MlsGroupCrypto(密码学)、GroupFanout(扇出)、 / Private small group sending and receiving arrangement. String MlsGroupCrypto (cryptography), GroupFanout (fan out),
// GroupEpochOrdering(有序)、ChatFlowStore<TBindingToken>(落库)与 deliverer(投递)。 / GroupEpochOrdering for ordering, ChatFlowStore<TBindingToken> for persistence, and the deliverer for delivery.
// 本层不实现密码学;核心可注入 fake 单测。 / This layer does not realize cryptography; the core can be injected into fake single test.
// 群消息流程由本模块测试固定。 / The group message process is fixed by this module test.

/// 群 ID 形如 `grp:<creator user ID>:<nonce>`。 / The group ID is like `grp:<creator user ID>:<nonce>`.
String creatorUserIdFromGroupId(String groupId) {
  final parts = groupId.split(':');
  return parts.length >= 2 ? parts[1] : '';
}

/// 生成群 ID（创建者 user ID + 随机 nonce）。 / Generate group ID (creator user ID + random nonce).
String newGroupId(String creatorUserId) {
  return 'grp:$creatorUserId:${_nonce()}';
}

/// 登记/清除某成员的待投递群媒体(离线补发按成员;键 attachmentId+成员 user ID)。 / Register/clear a member's pending group media (offline reissue by member; key attachmentId + member user ID).
class ChatGroupFlow<TBindingToken> {
  const ChatGroupFlow({
    required MlsGroupCrypto crypto,
    required ChatFlowStore<TBindingToken> store,
    required EncryptedMessageDeliverer deliverer,
    required Future<void> Function(SubmitCommit) submitCommit,
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String userId,
    required String currentAccountId,
    required String localDeviceId,
    this.deliveryScheduler,
    this.afterIncomingStore,
  }) : _crypto = crypto,
       _store = store,
       _deliverer = deliverer,
       _submitCommit = submitCommit,
       _bindingToken = bindingToken,
       _ownerUserId = ownerUserId,
       _userId = userId,
       _currentAccountId = currentAccountId,
       _localDeviceId = localDeviceId;

  final MlsGroupCrypto _crypto;
  final ChatFlowStore<TBindingToken> _store;
  final EncryptedMessageDeliverer _deliverer;
  final Future<void> Function(SubmitCommit) _submitCommit;
  final TBindingToken _bindingToken;

  final String _ownerUserId;

  /// 本机聊天 user ID 与设备 ID（入站处理判定自身、代提交退群移除的 fanout 发送者）。 / Local chat user ID and device ID (inbound processing determines itself, submits the fanout sender to withdraw from the group and removes).
  final String _userId;
  final String _currentAccountId;
  final String _localDeviceId;
  final EncryptedMessageDeliveryScheduler? deliveryScheduler;

  /// 群消息已经落库后的独立附件任务；不得阻塞群 epoch 与后续消息。 / An independent attachment task after the group message has been persisted; it must not block group epochs or subsequent messages.
  final ChatIncomingContentHandler? afterIncomingStore;

  /// 建群:创建者为唯一成员(admin),可选带初始邀请。 / Build a group: The creator is the only member (admin), and you can choose to bring the initial invitation.
  Future<ChatGroup> createGroup({
    required String groupId,
    required String name,
    required String userId,
    required String localDeviceId,
    List<MlsKeyPackage> invitees = const [],
  }) async {
    GroupMembership.ensureCanCreate(inviteeCount: invitees.length);
    final createMessageId = '$groupId:create';
    final created = await _crypto.withMessage(
      createMessageId,
      () => _crypto.createGroup(groupId),
    );
    await _store.upsertGroupShell(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      currentAccountId: _currentAccountId,
      groupId: groupId,
      groupName: name,
      creatorUserId: userId,
      epoch: created.epoch,
    );
    await _store.reconcileGroupRoster(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      groupId: groupId,
      members: {userId: GroupMemberRole.admin},
      epoch: created.epoch,
    );
    await _crypto.acknowledgeMessage(createMessageId);
    if (invitees.isNotEmpty) {
      await _addMembersInternal(
        groupId: groupId,
        actorUserId: userId,
        actorDeviceId: localDeviceId,
        creatorUserId: userId,
        invitees: invitees,
      );
    }
    final group = await _store.readGroup(_ownerUserId, groupId);
    return group!;
  }

  /// 加人(仅 admin)。 / Add people (admin only).
  Future<void> addMembers({
    required String groupId,
    required String actorUserId,
    required String actorDeviceId,
    required List<MlsKeyPackage> invitees,
  }) async {
    final group = await _requireGroup(groupId);
    GroupMembership.ensureAdmin(
      adminSet: group.adminSet,
      actorUserId: actorUserId,
    );
    GroupMembership.ensureCanAdd(
      currentCount: group.roster.length,
      addingCount: invitees.length,
    );
    await _addMembersInternal(
      groupId: groupId,
      actorUserId: actorUserId,
      actorDeviceId: actorDeviceId,
      creatorUserId: group.creatorUserId,
      invitees: invitees,
    );
  }

  Future<void> _addMembersInternal({
    required String groupId,
    required String actorUserId,
    required String actorDeviceId,
    required String creatorUserId,
    required List<MlsKeyPackage> invitees,
  }) async {
    final nativeId = '$groupId:add:${(await _requireGroup(groupId)).epoch}';
    final bundle = await _crypto.withMessage(
      nativeId,
      () => _crypto.addMembers(groupId, invitees),
    );
    if (bundle.welcome == null) throw StateError('群邀请缺少 Welcome');
    await _commitMembership(
      nativeId: nativeId,
      bundle: bundle,
      creatorUserId: creatorUserId,
      actorUserId: actorUserId,
      actorDeviceId: actorDeviceId,
    );
  }

  /// 删人（仅 admin，按 user ID）。 / Delete people (only admin, by user ID).
  Future<void> removeMembers({
    required String groupId,
    required String actorUserId,
    required String actorDeviceId,
    required List<String> targetUserIds,
  }) async {
    final group = await _requireGroup(groupId);
    GroupMembership.ensureAdmin(
      adminSet: group.adminSet,
      actorUserId: actorUserId,
    );
    final nativeId = '$groupId:remove:${group.epoch}';
    final receipts = await _crypto.pendingMessageResults(nativeId);
    final members = receipts.isEmpty
        ? (await _crypto.groupState(groupId)).memberIdentities
        : ((receipts.single['request'] as Map)['member_identities'] as List)
              .cast<String>();
    final bundle = await _crypto.withMessage(
      nativeId,
      () => _crypto.removeMembers(
        groupId,
        members
            .where(
              (identity) =>
                  targetUserIds.contains(userIdFromMemberIdentity(identity)),
            )
            .toList(),
      ),
    );
    await _commitMembership(
      nativeId: nativeId,
      bundle: bundle,
      creatorUserId: group.creatorUserId,
      actorUserId: actorUserId,
      actorDeviceId: actorDeviceId,
    );
  }

  Future<void> _commitMembership({
    required String nativeId,
    required GroupCommitBundle bundle,
    required String creatorUserId,
    required String actorUserId,
    required String actorDeviceId,
  }) async {
    final groupId = bundle.groupId;
    final operationId = sha256.convert(utf8.encode(nativeId)).toString();
    final commit = bundle.commit.wireBytes;
    try {
      await _submitCommit(
        SubmitCommit(
          conversationId: groupId,
          groupId: utf8.encode(groupId),
          epoch: Int64(bundle.epoch),
          operationId: operationId,
          commit: commit,
          messages: mlsCommitMessages(
            operationId: operationId,
            conversationId: groupId,
            groupId: const [],
            senderUserId: actorUserId,
            senderDeviceId: actorDeviceId,
            createdAtMillis: bundle.createdAtMillis,
            commit: commit,
            priorMembers: bundle.priorMemberIdentities,
            welcome: bundle.welcome?.wireBytes,
            invitees: bundle.welcomeMemberIdentities,
          ),
        ),
      );
    } on ChatConnectionException catch (error) {
      if (error.code == 'commit_conflict') {
        await _crypto.settlePendingCommit(nativeId, accepted: false);
      }
      rethrow;
    }
    await _crypto.settlePendingCommit(nativeId, accepted: true);
    await _reconcileFromChain(groupId, creatorUserId);
    await _crypto.acknowledgeMessage(nativeId);
  }

  /// 退群:先发退群请求(群 admin 收到后自动 removeMembers 重钥,保证后向保密), / Withdraw from the group: send a request to leave the group first (after the group admin receives it, it will automatically removeMembers re-key to ensure confidentiality),
  /// 再本机即刻标记已退、停止参与。发送失败不阻断本机退出。 / Then this machine will immediately mark it as withdrawn and stop participating. Sending failure does not prevent the local machine from exiting.
  Future<void> leaveGroup(String groupId) async {
    final group = await _store.readGroup(_ownerUserId, groupId);
    if (group != null && !group.leftLocally) {
      try {
        await sendGroupControl(groupId, const GroupControl.leaveRequest());
      } catch (_) {
        // 控制消息发送失败(离线等)不阻断本机退出;后向保密待 admin 后续收敛。 / Control the failure of sending messages (offline, etc.) does not block the exit of the local machine; the back is confidential and waits for the admin to converge.
      }
    }
    await _store.markGroupLeft(
      _ownerUserId,
      groupId,
      bindingToken: _bindingToken,
    );
  }

  /// 改群名(仅 admin):本机改 + 广播 rename 让全员同步(补 Welcome 不带名的缺口)。 / Change the group name (admin only): change the local machine + broadcast rename so that all members can be synchronized (make up for the gap of Welcome without name).
  Future<void> renameGroup(String groupId, String name) async {
    final group = await _requireGroup(groupId);
    GroupMembership.ensureAdmin(adminSet: group.adminSet, actorUserId: _userId);
    await _store.renameGroup(
      _ownerUserId,
      groupId,
      name,
      bindingToken: _bindingToken,
    );
    await sendGroupControl(groupId, GroupControl.rename(name));
  }

  /// 广播群控制消息(改名/退群请求):走 E2E application 扇出,**不落聊天消息行**。 / Broadcast group control message (name change/group withdrawal request): go to E2E application fan out, **not drop chat message line**.
  Future<void> sendGroupControl(String groupId, GroupControl control) async {
    final group = await _requireGroup(groupId);
    if (control.op == GroupControlOp.rename) {
      GroupMembership.ensureAdmin(
        adminSet: group.adminSet,
        actorUserId: _userId,
      );
    }
    final recipients =
        membersFromMemberIdentities(
              (await _crypto.groupState(groupId)).memberIdentities,
            )
            .where(
              (member) =>
                  member.userId != _userId || member.deviceId != _localDeviceId,
            )
            .toList(growable: false);
    if (recipients.isEmpty) {
      return;
    }
    final nativeMessageId = '$groupId:control:${_nonce()}';
    final wire = await _crypto.withMessage(
      nativeMessageId,
      () => _crypto.groupCreateMessage(
        groupId,
        utf8.encode(GroupControlCodec.encode(control)),
      ),
    );
    final committedRecipients =
        membersFromMemberIdentities(
              await _crypto.messageMemberIdentities(groupId, nativeMessageId),
            )
            .where(
              (member) =>
                  member.userId != _userId || member.deviceId != _localDeviceId,
            )
            .toList(growable: false);
    final persisted = await _crypto.pendingMessageResults(nativeMessageId);
    final created = persisted
        .where(
          (entry) => (entry['result'] as Map)['application_wire_hex'] is String,
        )
        .firstOrNull;
    await _fanoutControl(
      wire: wire,
      recipients: committedRecipients,
      senderUserId: _userId,
      senderDeviceId: _localDeviceId,
      groupId: groupId,
      nowMillis: created == null
          ? DateTime.now().millisecondsSinceEpoch
          : ((created['result'] as Map)['created_at_millis'] as num).toInt(),
    );
    await _crypto.acknowledgeMessage(nativeMessageId);
  }

  /// 群发文本:单次加密 → 扇 N 条设备消息 → 1 条逻辑消息 + N 出站队列。 / Group text: single encryption → fan N device messages → 1 logical message + N outbound queues.
  Future<List<ChatDeliveryResult>> sendGroupText({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String text,
  }) {
    return _sendGroupUserMessage(
      groupId: groupId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text(text)),
    );
  }

  /// 群发内置贴纸(零字节,收端本地渲染;复用群发用户消息编排)。 / Built-in stickers for group sending (zero bytes, local rendering at the receiving end; reuse group sending user message arrangement).
  Future<List<ChatDeliveryResult>> sendGroupSticker({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String packId,
    required String stickerId,
  }) {
    return _sendGroupUserMessage(
      groupId: groupId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      messageKind: ChatMessageKind.sticker,
      payload: ChatPayloadCodec.encode(
        ChatContent.sticker(packId: packId, stickerId: stickerId),
      ),
    );
  }

  /// 返回某个云端加密对象的当前群收件人。 / Returns the current group recipients for one encrypted cloud object.
  Future<List<String>> recipientUserIds({
    required String groupId,
    required String senderUserId,
  }) async {
    final group = await _store.readGroup(_ownerUserId, groupId);
    if (group == null || group.leftLocally) {
      throw StateError('群聊不存在或已退出');
    }
    return group.memberUserIds
        .where((userId) => userId != senderUserId)
        .toList(growable: false);
  }

  /// 文件独立MLS组上传后只投递普通聊天MLS控制描述；不携带应用密钥。 / After the file is uploaded to the independent MLS group, only the ordinary chat MLS control description is delivered; the application key is not carried.
  Future<List<ChatDeliveryResult>> sendGroupAttachmentControl({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required ChatContent content,
    ChatMediaLocalCommitNotifier? onApplicationStored,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) {
    if (!content.isMedia) {
      throw ArgumentError.value(content.kind, 'content', '必须是媒体消息');
    }
    return _sendGroupUserMessage(
      groupId: groupId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      messageKind: content.kind,
      payload: ChatPayloadCodec.encode(content),
      onApplicationStored: onApplicationStored,
      pendingLocalMessageId: pendingLocalMessageId,
      createdAtMillis: createdAtMillis,
    );
  }

  /// 群发用户消息(文本/贴纸)共用编排:单次加密 → 扇 N → 1 逻辑消息 + N 出站队列。 / Group user messages (text/stickers) shared arrangement: single encryption → fan N → 1 logical message + N outbound queue.
  Future<List<ChatDeliveryResult>> _sendGroupUserMessage({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required ChatMessageKind messageKind,
    required String payload,
    ChatMediaLocalCommitNotifier? onApplicationStored,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) async {
    final group = await _requireGroup(groupId);
    if (group.leftLocally) {
      throw StateError('已退出该群，无法发送');
    }
    final nowMillis = createdAtMillis ?? DateTime.now().millisecondsSinceEpoch;
    final nativeMessageId = pendingLocalMessageId ?? '$groupId:$nowMillis';
    final wire = await _crypto.withMessage(
      nativeMessageId,
      () => _crypto.groupCreateMessage(groupId, utf8.encode(payload)),
    );
    final recipients =
        membersFromMemberIdentities(
              await _crypto.messageMemberIdentities(groupId, nativeMessageId),
            )
            .where(
              (member) =>
                  member.userId != senderUserId ||
                  member.deviceId != senderDeviceId,
            )
            .toList(growable: false);
    if (pendingLocalMessageId != null &&
        !pendingLocalMessageId.startsWith('pending:')) {
      throw StateError('Chat 群待发送消息编号不合法');
    }
    final messages = GroupMessageFanout.fanOut(
      wire: wire,
      recipients: recipients,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      createdAtMillis: nowMillis,
    );
    // 群逻辑行直接由本次 OpenMLS 密文的既有字段确定，不再生成另一套消息编号。 / The group logic line is directly determined by the existing fields of the OpenMLS ciric text, and no other set of message numbers is generated.
    final logicalMessageId = MessageId.derive(
      conversationId: groupId,
      senderUserId: senderUserId,
      recipientUserId: senderUserId,
      createdAtMillis: nowMillis,
      encryptedMessage: wire.wireBytes,
    );
    await _store.saveOutgoingGroupMessage(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      currentAccountId: _currentAccountId,
      groupId: groupId,
      senderUserId: senderUserId,
      logicalMessageId: logicalMessageId,
      messageKind: messageKind,
      payload: payload,
      createdAtMillis: nowMillis,
      messages: messages,
      pendingLocalMessageId: pendingLocalMessageId,
    );
    await _crypto.acknowledgeMessage(nativeMessageId);
    await onApplicationStored?.call();
    Future<List<ChatDeliveryResult>> deliverQueued() async {
      final results = <ChatDeliveryResult>[];
      for (final message in messages) {
        final result = await _deliverer(
          message,
          message.writeToBuffer(),
          message.recipientUserId,
          message.recipientDeviceId,
        );
        await _store.markOutgoingDelivery(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          messageId: message.messageId,
          state: result.state,
          errorMessage: result.errorMessage,
        );
        results.add(result);
      }
      // 逻辑消息态:任一投出即 sent,否则维持 queued。 / Logical message state: any throw is sent, otherwise it is maintained queued.
      final anySent = results.any(
        (result) => result.state == ChatMessageDeliveryState.sent,
      );
      await _store.markOutgoingDelivery(
        bindingToken: _bindingToken,
        ownerUserId: _ownerUserId,
        messageId: logicalMessageId,
        state: anySent
            ? ChatMessageDeliveryState.sent
            : ChatMessageDeliveryState.queued,
      );
      return results;
    }

    final scheduler = deliveryScheduler;
    if (scheduler != null) {
      scheduler(groupId, () async {
        await deliverQueued();
      });
      return const <ChatDeliveryResult>[];
    }
    return deliverQueued();
  }

  /// 处理入站群 message:经 epoch 有序处理后落地。 / Process the inbound group message: land after epoch is processed in an orderly manner.
  ///
  /// 入群前或跨 epoch 的消息只有在精确收据已落库后才确认。 / A message from before joining or from another epoch may be acknowledged only after its exact receipt has been persisted.
  Future<List<EncryptedMessage>> processIncomingGroupMessage(
    List<int> messageBytes, {
    bool replayPending = true,
  }) async {
    final message = EncryptedMessage.fromBuffer(messageBytes);
    validateChatEnvelope(message);
    if (!message.conversationId.startsWith('grp:')) {
      throw const FormatException('群流程只接受群聊信封');
    }
    final wire = mlsWireMessageFromEncryptedMessage(message);
    final acceptedMessages = <EncryptedMessage>[];
    final messageIds = <String, String>{wire.wireHex: message.messageId};
    final processed = <String>{message.messageId};
    try {
      await GroupEpochOrdering.processOrdered(
        wire: wire,
        message: message,
        process: (current) => _crypto.withMessage(
          messageIds[current.wireHex]!,
          () => _crypto.groupProcess(current),
        ),
        bufferPut: (groupId, messageEpoch, bufferedMessage) =>
            _store.bufferGroupCommit(
              bindingToken: _bindingToken,
              ownerUserId: _ownerUserId,
              groupId: groupId,
              messageEpoch: messageEpoch,
              message: bufferedMessage,
              messageBytes: bufferedMessage.writeToBuffer(),
            ),
        bufferTake: (groupId, messageEpoch) async {
          final next = await _store.readGroupPendingCommit(
            _ownerUserId,
            groupId,
            messageEpoch,
            bindingToken: _bindingToken,
            processed: processed,
          );
          if (next != null) processed.add(next.messageId);
          return next;
        },
        wireFromMessage: (buffered) {
          final current = mlsWireMessageFromEncryptedMessage(buffered);
          messageIds[current.wireHex] = buffered.messageId;
          return current;
        },
        onProcessed: (processedMessage, result) async {
          if (result.groupId != processedMessage.conversationId) {
            throw const FormatException('MLS实际组与群聊信封不一致');
          }
          if (result.status == GroupProcessStatus.applied) {
            await _applyInbound(
              processedMessage,
              processedMessage.writeToBuffer(),
              result,
            );
            await _crypto.acknowledgeMessage(processedMessage.messageId);
          } else if (result.status != GroupProcessStatus.stale ||
              !result.committed) {
            return;
          }
          await _store.acknowledgePendingInbound(
            bindingToken: _bindingToken,
            ownerUserId: _ownerUserId,
            messageIds: [processedMessage.messageId],
          );
          acceptedMessages.add(processedMessage);
          if (replayPending &&
              result.isApplied &&
              !result.selfRemoved &&
              (result.kind == GroupInboundKind.welcome ||
                  result.kind == GroupInboundKind.commit)) {
            acceptedMessages.addAll(
              await _store.replayPendingInbound(
                bindingToken: _bindingToken,
                ownerUserId: _ownerUserId,
                after: processedMessage,
                process: (bytes) =>
                    processIncomingGroupMessage(bytes, replayPending: false),
              ),
            );
          }
        },
      );
      return List<EncryptedMessage>.unmodifiable(acceptedMessages);
    } catch (error) {
      if (_needsWelcomeFirst(error)) {
        await _store.savePendingInbound(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          message: message,
          messageBytes: messageBytes,
        );
        return const <EncryptedMessage>[];
      }
      rethrow;
    }
  }

  Future<void> _applyInbound(
    EncryptedMessage message,
    List<int> messageBytes,
    GroupInbound result,
  ) async {
    if (!result.isApplied) {
      return; // out_of_order 已缓冲;stale 丢弃。 / out_of_order has been buffered; stale discarded.
    }
    // 所有业务载荷和控制均绑定OpenMLS实际发送设备，不能信任外层自报身份。 / All business loads and controls are bound to the actual sending device of OpenMLS, and the external self-reporting identity cannot be trusted.
    if (result.senderMemberIdentity !=
        '${message.senderUserId}:${message.senderDeviceId}') {
      throw StateError('群消息实际MLS发送者不一致');
    }
    final creator = creatorUserIdFromGroupId(result.groupId);
    switch (result.kind) {
      case GroupInboundKind.welcome:
        await _store.upsertGroupShell(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          currentAccountId: _currentAccountId,
          groupId: result.groupId,
          groupName: '群聊',
          creatorUserId: creator,
          epoch: result.groupEpoch,
        );
        await _reconcileRosterFrom(result, creator);
      case GroupInboundKind.commit:
        if (result.selfRemoved) {
          await _store.markGroupLeft(
            _ownerUserId,
            result.groupId,
            bindingToken: _bindingToken,
          );
          return;
        }
        await _reconcileRosterFrom(result, creator);
      case GroupInboundKind.application:
        final plaintext = utf8.decode(result.plaintext ?? const []);
        // 群控制消息先判别:是控制则处理、绝不当聊天消息显示;否则落普通消息。 / Group control messages should be identified first: if it is controlled, it will be processed, and the chat message should never be displayed; otherwise, it will be an ordinary message.
        final control = GroupControlCodec.tryDecode(plaintext);
        if (control != null) {
          await _handleGroupControl(message, control);
          return;
        }
        final content = ChatPayloadCodec.decode(plaintext);
        if (content.kind == ChatMessageKind.transfer) {
          throw const FormatException('链上转账卡片仅用于私聊');
        }
        if (content.isMedia &&
            (result.senderMemberIdentity !=
                    '${message.senderUserId}:${message.senderDeviceId}' ||
                content.senderIdentity != result.senderMemberIdentity)) {
          throw StateError('群附件控制实际MLS发送者不一致');
        }
        await _store.saveIncomingGroupMessage(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          currentAccountId: _currentAccountId,
          message: message,
          messageBytes: messageBytes,
          messageKind: content.kind,
          plaintext: plaintext,
        );
        final postStore = afterIncomingStore?.call(message, content);
        if (postStore != null) {
          // 群附件失败只影响该附件；控制消息已落库，后续群 epoch 必须继续推进。 / A group attachment failure affects only that attachment. The control message is already persisted, so subsequent group epochs must continue advancing.
          unawaited(postStore.catchError((Object _) {}));
        }
      case GroupInboundKind.unknown:
        throw StateError('OpenMLS 未生成可接受的群消息');
    }
  }

  Future<void> _handleGroupControl(
    EncryptedMessage message,
    GroupControl control,
  ) async {
    final groupId = message.conversationId;
    switch (control.op) {
      case GroupControlOp.rename:
        final group = await _requireGroup(groupId);
        GroupMembership.ensureAdmin(
          adminSet: group.adminSet,
          actorUserId: message.senderUserId,
        );
        await _store.renameGroup(
          _ownerUserId,
          groupId,
          control.groupName ?? '',
          bindingToken: _bindingToken,
        );
      case GroupControlOp.leaveRequest:
        final group = await _store.readGroup(_ownerUserId, groupId);
        if (group == null || group.leftLocally) {
          return;
        }
        // 仅本机是 admin 时代提交移除退群者;其余成员忽略,靠 admin 的 Commit 收敛。 / Only the local machine submits the removal of the group in the admin era; the rest of the members ignore it and rely on the admin's Commit to converge.
        if (group.adminSet.contains(_userId)) {
          await removeMembers(
            groupId: groupId,
            actorUserId: _userId,
            actorDeviceId: _localDeviceId,
            targetUserIds: [message.senderUserId],
          );
        }
    }
  }

  Future<void> _reconcileFromChain(String groupId, String creatorUserId) async {
    final state = await _crypto.groupState(groupId);
    await _store.reconcileGroupRoster(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      groupId: groupId,
      members: _rolesFor(state.memberIdentities, creatorUserId),
      epoch: state.epoch,
    );
  }

  Future<void> _reconcileRosterFrom(
    GroupInbound result,
    String creatorUserId,
  ) async {
    final identities = result.memberIdentities ?? const [];
    await _store.reconcileGroupRoster(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      groupId: result.groupId,
      members: _rolesFor(identities, creatorUserId),
      epoch: result.groupEpoch,
    );
  }

  Map<String, GroupMemberRole> _rolesFor(
    Iterable<String> identities,
    String creatorUserId,
  ) {
    final userIds = userIdsFromMemberIdentities(identities);
    return {
      for (final userId in userIds)
        userId: userId == creatorUserId
            ? GroupMemberRole.admin
            : GroupMemberRole.member,
    };
  }

  Future<void> _fanoutControl({
    required MlsWireMessage wire,
    required List<MlsMemberIdentity> recipients,
    required String senderUserId,
    required String senderDeviceId,
    required String groupId,
    required int nowMillis,
  }) async {
    final messages = GroupMessageFanout.fanOut(
      wire: wire,
      recipients: recipients,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      createdAtMillis: nowMillis,
    );
    for (final message in messages) {
      final bytes = message.writeToBuffer();
      final recipientUserId = message.recipientUserId;
      await _store.queueOutgoingMessage(
        bindingToken: _bindingToken,
        ownerUserId: _ownerUserId,
        message: message,
        messageBytes: bytes,
        recipientUserId: recipientUserId,
      );
    }
    // 先持久化全部收件人；网络失败不能丢掉尚未轮到的设备。 / Persistent all recipients first; if the network fails, you can't lose the device that hasn't been turned yet.
    Future<void> deliver() async {
      for (final message in messages) {
        final result = await _deliverer(
          message,
          message.writeToBuffer(),
          message.recipientUserId,
          message.recipientDeviceId,
        );
        await _store.markOutgoingDelivery(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          messageId: message.messageId,
          state: result.state,
          errorMessage: result.errorMessage,
        );
      }
    }

    final scheduler = deliveryScheduler;
    if (scheduler == null) {
      await deliver();
    } else {
      scheduler(groupId, deliver);
    }
  }

  Future<ChatGroup> _requireGroup(String groupId) async {
    final group = await _store.readGroup(_ownerUserId, groupId);
    if (group == null) {
      throw StateError('群不存在: $groupId');
    }
    return group;
  }
}

bool _needsWelcomeFirst(Object error) {
  return error is MlsException && error.code == MlsErrorCode.groupMissing;
}

String _nonce() {
  final random = Random.secure();
  final bytes = List<int>.generate(8, (_) => random.nextInt(256));
  return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}
