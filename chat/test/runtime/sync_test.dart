// 验证真实同步、身份锁、持久确认、前后台及迟到传输回收。 / Verify real synchronization, identity lock, persistent confirmation, front-end and late transmission recovery.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:chat/message/content.dart';
import 'package:chat/message/flow.dart';
import 'package:chat/mls/attachment.dart';
import 'package:chat/mls/native.dart';
import 'package:chat/mls/protocol.dart';
import 'package:chat/mls/store.dart';
import 'package:chat/models.dart';
import 'package:chat/push.dart';
import 'package:chat/runtime.dart';
import 'package:chat/store.dart';
import 'package:chat/transport/attachment.dart';
import 'package:chat/transport/connection.dart';
import 'package:citizen_network/frame.dart'
    show ChatFrame, ChatFrame_Body, GroupBinding, RecoverCommit, SubmitCommit;
import 'package:citizen_network/message.dart';
import 'package:citizen_system/push.dart';
import 'package:citizen_testing/chat/native.dart';
import 'package:citizen_testing/chat/runtime.dart';
import 'package:citizen_testing/database.dart';
import 'package:citizen_wallet/history/store.dart' show WalletTransferReference;
import 'package:fixnum/fixnum.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 验证真实同步、身份锁、持久确认、前后台及迟到传输回收。 / Verify real synchronization, identity lock, persistent confirmation, front-end and late transmission recovery.

const _device =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
// 合成同步夹具也交付现行私聊信封要求的同一16字节MLS组绑定。 / Synthetic synchronization fixtures also delivers the same 16-byte MLS group binding as required by the current private chat envelope.
const _directGroup = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16];
const _account = ChatRuntimeAccount(
  hostIndex: 0,
  bindingScope:
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  userId: 'user-a',
  bindingRevision: 1,
  accountId: 'account-a',
  displayName: 'A',
);

final class _Push extends ChatPushService {
  _Push({this.pendingWake = false});
  bool pendingWake;
  @override
  Stream<ChatPushWake> get wakes => const Stream.empty();
  @override
  Stream<AppPushToken> get tokenChanges => const Stream.empty();
  @override
  Future<AppPushToken> initialize() async => const AppPushToken(
    provider: 'fcm',
    token: 'synthetic-token',
    apnsEnvironment: null,
  );
  @override
  Future<bool> takePendingWake() async {
    final pending = pendingWake;
    pendingWake = false;
    return pending;
  }

  @override
  Future<void> dispose() async {}
}

final class _Host
    implements ChatRuntimeFixture, ChatAttachmentAuthorizationFixture {
  ChatRuntimeAccount account = _account;
  bool pendingWake = false;
  ChatMediaLimits limits = const TestChatMediaLimits();
  final checks = <({bool refresh, String? device})>[];
  Future<bool> Function()? authorizeAttachment;
  Future<bool> Function()? authorizeSend;
  @override
  Future<bool> prepareAttachment(
    ChatRuntimeAccount account, {
    required bool allowRefresh,
    String? expectedDeviceId,
  }) async {
    checks.add((refresh: allowRefresh, device: expectedDeviceId));
    return await authorizeAttachment?.call() ?? true;
  }

  Completer<ChatAccess>? access;
  Future<void> Function(ChatDevice)? authenticate;
  final enteredAccess = Completer<void>();
  @override
  ChatPushService get push => _Push(pendingWake: pendingWake);
  @override
  ChatMediaLimits get mediaLimits => limits;
  @override
  Future<bool> canSend(String userId) async =>
      await authorizeSend?.call() ?? true;
  @override
  Future<ChatRuntimeAccount?> currentAccount({
    String? expectedAccountId,
  }) async => account;
  @override
  Future<ChatAccess> requestChatAccess({
    required ChatRuntimeAccount account,
    required ChatDevice identity,
  }) async {
    await authenticate?.call(identity);
    if (!enteredAccess.isCompleted) {
      enteredAccess.complete();
    }
    return access == null
        ? ChatAccess(
            realtimeUrl: Uri.parse('wss://chat.example.test/api/chat/realtime'),
            accessToken: 'synthetic-token',
            expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
          )
        : access!.future;
  }

  @override
  Future<void> invalidateAccount(String accountId) async {}
}

final class _Crypto implements MlsGroupCrypto {
  int processed = 0;
  Object? processFailure;
  @override
  Future<GroupState> groupState(String groupId) async => GroupState(
    groupId: groupId,
    epoch: 0,
    memberIdentities: ['user-a:$_device', 'user-b:device-b'],
  );
  @override
  Future<MlsKeyPackage> createKeyPackage(
    ChatDevice identity, {
    bool lastResort = true,
  }) async => MlsKeyPackage(
    userId: identity.userId,
    deviceId: identity.deviceId,
    keyPackageRef: 'synthetic-ref',
    keyPackageBytes: [1],
    cipherSuite: 'synthetic',
    notBeforeMillis: 1,
    notAfterMillis: 4102444800000,
    lastResort: true,
  );
  @override
  Future<GroupInbound> groupProcess(MlsWireMessage wire) async {
    processed++;
    if (wire.wireBytes.first == 255) {
      throw processFailure ?? StateError('synthetic decrypt failure');
    }
    return GroupInbound(
      groupId: wire.conversationId,
      kind: GroupInboundKind.application,
      status: GroupProcessStatus.applied,
      messageEpoch: 0,
      groupEpoch: 0,
      selfRemoved: false,
      plaintext: wire.wireBytes,
      senderMemberIdentity: 'user-b:device-b',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected crypto operation');
}

final class _Message implements ChatMailboxMessage {
  _Message.frame(this.message);

  _Message(int index, {bool poison = false})
    : message = EncryptedMessage(
        messageId: 'message-$index',
        senderUserId: 'user-b',
        senderDeviceId: 'device-b',
        conversationId: ChatRuntime.directConversationId('user-a', 'user-b'),
        groupId: _directGroup,
        deliveries: [
          EncryptedDelivery(
            recipient: Recipient(userId: 'user-a', deviceId: _device),
            openmlsCiphertext: poison
                ? [255]
                : utf8.encode(
                    ChatPayloadCodec.encode(ChatContent.text('text-$index')),
                  ),
          ),
        ],
        createdAtMillis: Int64(index + 1),
      );
  final EncryptedMessage message;
  @override
  String get messageId => message.messageId;
  @override
  String get senderUserId => message.senderUserId;
  @override
  String get recipientUserId => message.recipientUserId;
  @override
  String get recipientDeviceId => message.recipientDeviceId;
  @override
  String get conversationId => message.conversationId;
  @override
  List<int> get messageBytes => message.writeToBuffer();
  @override
  int get createdAtMillis => message.createdAtMillis.toInt();
}

final class _Transport
    implements ChatServiceTransport, ChatGroupRecoveryTransport {
  _Transport(this.provider, this.store, {this.directGroup = const []});
  List<int> directGroup;
  final ChatAccessProvider provider;
  final ChatStore store;
  final messages = <ChatMailboxMessage>[];
  final acknowledged = <List<String>>[];
  final handshakeIds = <String>{};
  final published = <MlsKeyPackage>[];
  final _commits = <String, SubmitCommit>{};
  final submittedCommits = <SubmitCommit>[];
  bool loseCommitReply = false;
  bool recoveryReady = false;
  int missingReports = 0;
  final recoveredCommits = <SubmitCommit>[];
  @override
  Future<bool> reportMissing(
    String conversationId,
    List<int> groupId, {
    required bool prompt,
  }) async {
    missingReports++;
    expect(groupId, directGroup);
    return recoveryReady;
  }

  @override
  Future<void> recoverGroup(
    List<int> previousGroup,
    SubmitCommit commit,
  ) async {
    expect(previousGroup, directGroup);
    expect(recoveryReady, isTrue);
    recoveredCommits.add(commit.deepCopy());
    await submitCommit(commit);
  }

  @override
  Future<List<int>> resolveGroup(String conversationId) async =>
      _commits[conversationId]?.groupId ?? directGroup;
  @override
  Future<void> submitCommit(SubmitCommit commit) async {
    final previous = _commits[commit.conversationId];
    if (previous != null && previous != commit) {
      throw const ChatConnectionException('commit_conflict');
    }
    _commits[commit.conversationId] = commit.deepCopy();
    submittedCommits.add(commit.deepCopy());
    if (loseCommitReply) {
      loseCommitReply = false;
      throw const ChatConnectionException('realtime_command_timeout');
    }
  }

  Future<void> Function()? onPublish;
  Future<void> Function()? onRealtimeConnect;
  int realtimeConnects = 0;
  Future<void> Function()? beforeResolve, beforeSend;
  ChatDeliveryResult Function(String messageId)? deliveryResult;
  Completer<List<ChatMailboxMessage>>? fetch;
  Completer<void>? emptyMailbox;
  Completer<void>? enteredFetch;
  Future<void> Function()? beforeMailboxAck;
  Future<void> Function(ChatServiceEvent)? onEvent;
  int fetches = 0,
      activeFetches = 0,
      maximumActive = 0,
      pageSize = 100,
      closes = 0;
  @override
  String? lastRealtimeDiagnosticCode;
  @override
  Future<void> connect() async {
    await provider();
  }

  @override
  Future<void> dispose() async {
    closes++;
  }

  @override
  Future<void> publishKeyPackage(MlsKeyPackage keyPackage) async {
    await onPublish?.call();
    published.add(keyPackage);
  }

  @override
  Future<void> registerPushEndpoint({
    required String pushProvider,
    required String pushToken,
    required String? apnsEnvironment,
    required int expiresAtMillis,
  }) async {}
  @override
  Future<({List<ChatMailboxMessage> messages, String? nextCursor})>
  fetchMailbox({String? cursor}) async {
    fetches++;
    activeFetches++;
    if (activeFetches > maximumActive) {
      maximumActive = activeFetches;
    }
    if (enteredFetch != null && !enteredFetch!.isCompleted) {
      enteredFetch!.complete();
    }
    try {
      String key(ChatMailboxMessage m) =>
          '${m.createdAtMillis.toString().padLeft(16, '0')}/${m.messageId}';
      final available =
          messages
              .where((m) => cursor == null || key(m).compareTo(cursor) > 0)
              .toList()
            ..sort((a, b) => key(a).compareTo(key(b)));
      final result = fetch == null
          ? available.take(pageSize).toList()
          : await fetch!.future;
      final next =
          fetch == null && result.isNotEmpty && available.length > result.length
          ? key(result.last)
          : null;
      if (next == null && emptyMailbox != null && !emptyMailbox!.isCompleted) {
        emptyMailbox!.complete();
      }
      return (messages: result, nextCursor: next);
    } finally {
      activeFetches--;
    }
  }

  @override
  Future<void> acknowledgeMailbox(List<String> ids) async {
    final stored = await store.readMessages(
      ownerUserId: 'user-a',
      currentAccountId: 'account-a',
      conversationId: ChatRuntime.directConversationId('user-a', 'user-b'),
    );
    // 真实 Isar 查询证明 ACK 时已经落库，不以字符串合同替代。 / Use real Isar queries to prove persistence has completed at ACK time; string-based contract checks are not a substitute.
    expect(
      {
        ...stored.map((message) => message.messageId),
        ...handshakeIds,
      }.containsAll(ids),
      isTrue,
    );
    expect(ids.length, lessThanOrEqualTo(100));
    await beforeMailboxAck?.call();
    acknowledged.add(List.of(ids));
    messages.removeWhere((message) => ids.contains(message.messageId));
  }

  @override
  Future<Future<void> Function()> connectRealtime({
    required Future<void> Function(ChatServiceEvent event) onEvent,
    Future<void> Function()? onDisconnected,
  }) async {
    realtimeConnects++;
    await onRealtimeConnect?.call();
    this.onEvent = onEvent;
    return () async {
      this.onEvent = null;
    };
  }

  int uploads = 0, downloads = 0, resolutions = 0;
  List<MlsKeyPackage> remotePackages = [];
  Future<void> Function()? onUpload, onDownload;
  @override
  Future<void> uploadEncryptedAttachment({
    required String attachmentId,
    required List<String> recipientUserIds,
    required File cipherFile,
    required int cipherByteSize,
    required String cipherSha256,
    required int createdAtMillis,
  }) async {
    uploads++;
    await onUpload?.call();
    throw StateError('synthetic paused upload');
  }

  @override
  Future<void> downloadEncryptedAttachment({
    required String ownerCid,
    required String attachmentId,
    required File target,
    required int expectedByteSize,
    required String expectedSha256,
  }) async {
    downloads++;
    await onDownload?.call();
    throw StateError('synthetic paused download');
  }

  @override
  Future<List<MlsKeyPackage>> resolveKeyPackages(String userId) async {
    await beforeResolve?.call();
    resolutions++;
    return userId == 'user-a' ? published : remotePackages;
  }

  @override
  Future<ChatDeliveryResult> sendEncryptedMessage({
    required String messageId,
    required List<int> messageBytes,
    required String recipientUserId,
    required String recipientDeviceId,
  }) async {
    await beforeSend?.call();
    return deliveryResult?.call(messageId) ??
        ChatDeliveryResult(
          messageId: messageId,
          state: ChatMessageDeliveryState.sent,
        );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected transport operation');
}

final class _Fixture {
  _Fixture(this.root, this.host, this.crypto, this.store);
  final Directory root;
  final _Host host;
  final _Crypto crypto;
  final ChatStore store;
  late _Transport transport;
  int transportCreates = 0;
  late final ChatRuntime runtime = TestChatRuntime(
    host: host,
    store: store,
    documentsDirectoryProvider: () async => root,
    stateStoreFactory: (user) async => MlsStateStore(
      root,
      ownerUserId: user,
      debugCallJson: (input) => {
        'user_id': user,
        'device_id': _device,
        'public_key': '0x$_device',
      },
    ),
    cryptoFactory: (_, _) => crypto,
    transportFactory: ({required identity, required accessProvider}) {
      transportCreates++;
      return transport = _Transport(
        accessProvider,
        store,
        directGroup: _directGroup,
      );
    },
  );
  static Future<_Fixture> create() async {
    final temporary = await Directory.systemTemp.createTemp(
      'chat-runtime-sync-',
    );
    final fixture = _Fixture(
      Directory(await temporary.resolveSymbolicLinks()),
      _Host(),
      _Crypto(),
      ChatStore(),
    );
    addTearDown(() async {
      await fixture.runtime.close();
      await fixture.root.delete(recursive: true);
    });
    return fixture;
  }
}

// 仅延迟真实Rust MLS已生成的附件帧；不替代任何密码学、受众或存储检查。 / Only delay the attachment frames generated by the real Rust MLS; do not replace any cryptography, audience or storage checks.
class _SlowNative extends MlsCrypto {
  _SlowNative({required super.identity, required super.stateStore});
  Completer<void>? release;
  final encrypted = Completer<void>();
  String? attachmentGroup;
  @override
  Future<MlsWireMessage> groupCreateMessage(
    String groupId,
    List<int> plaintext,
  ) async {
    final result = await super.groupCreateMessage(groupId, plaintext);
    if (groupId.startsWith('attachment:') && release != null) {
      attachmentGroup = groupId;
      if (!encrypted.isCompleted) {
        encrypted.complete();
      }
      await release!.future;
    }
    return result;
  }
}

const _conversation = 'dm:user-a:user-b';
ChatContent _media({bool incoming = false}) {
  final sender = incoming ? 'user-b:${'b' * 64}' : 'user-a:$_device';
  return ChatContent.media(
    kind: ChatMessageKind.file,
    attachmentId: 'attachment-a',
    fileName: 'source.bin',
    mime: 'application/octet-stream',
    byteSize: 1,
    attachmentChatEpoch: 1,
    attachmentGroupId: MlsAttachment.groupId(sender, 'attachment-a'),
    attachmentWelcome: 'AQ',
    attachmentMemberIdentities: ['user-a:$_device', 'user-b:${'b' * 64}'],
    senderIdentity: sender,
    attachmentChunkCount: 1,
    plainSha256: 'a' * 64,
    cipherByteSize: 2,
    cipherSha256: 'b' * 64,
  );
}

ChatBinding get _binding => ChatBinding(
  userId: _account.userId,
  accountId: _account.accountId,
  bindingRevision: _account.bindingRevision,
  bindingScope: _account.bindingScope,
);
Future<ChatBindingFenceToken> _seedMedia(
  _Fixture fixture, {
  bool group = false,
  bool text = false,
}) async {
  await fixture.runtime.ensureReady(_account.accountId);
  final token = await fixture.store.captureBindingFenceToken(_binding),
      conversation = group ? 'grp:test' : _conversation;
  await fixture.store.savePendingOutgoingMessage(
    bindingToken: token,
    ownerUserId: _account.userId,
    currentAccountId: _account.accountId,
    localMessageId: 'pending:attachment-a',
    conversationId: conversation,
    recipientUserId: group ? conversation : 'user-b',
    messageKind: ChatMessageKind.file,
    payload: ChatPayloadCodec.encode(_media()),
    createdAtMillis: DateTime.now().millisecondsSinceEpoch,
  );
  if (text) {
    await fixture.store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      localMessageId: 'pending:text',
      conversationId: _conversation,
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text('ordinary text')),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch + 1,
    );
  }
  return token;
}

class _ZeroLimit implements ChatMediaLimits {
  const _ZeroLimit();
  @override
  int limitForKind(ChatMessageKind kind) => 0;
  @override
  int limitForMime(String type) => 0;
  @override
  bool exceedsForKind(ChatMessageKind kind, int bytes) => bytes > 0;
}

void main() {
  test('缺组报告、设备确认和原组替换分别使用独立协议字段', () {
    final binding = GroupBinding(
      conversationId: _conversation,
      groupId: _directGroup,
    );
    final report = ChatFrame.fromBuffer(
      ChatFrame(reportMissing: binding).writeToBuffer(),
    );
    expect(report.whichBody(), ChatFrame_Body.reportMissing);
    expect(report.reportMissing, binding);
    final confirm = ChatFrame.fromBuffer(
      ChatFrame(confirmMissing: binding).writeToBuffer(),
    );
    expect(confirm.whichBody(), ChatFrame_Body.confirmMissing);
    expect(confirm.confirmMissing, binding);
    final candidate = SubmitCommit(
      conversationId: _conversation,
      operationId: 'recovery',
      groupId: _directGroup.reversed.toList(),
    );
    final recovery = ChatFrame.fromBuffer(
      ChatFrame(
        recoverCommit: RecoverCommit(
          previousGroup: _directGroup,
          commit: candidate,
        ),
      ).writeToBuffer(),
    );
    expect(recovery.whichBody(), ChatFrame_Body.recoverCommit);
    expect(recovery.recoverCommit.previousGroup, _directGroup);
    expect(recovery.recoverCommit.commit, candidate);
  });
  test('离线冷启动直接读取完整本地媒体缓存，不请求许可或创建transport', () async {
    final f = await _Fixture.create();
    await f.store.activateBindingFence(_binding);
    final cache = File(
      '${f.root.path}/chat/by_user/757365722d61/attachments/dm_user-a_user-b/attachment-a/source.bin',
    );
    await cache.parent.create(recursive: true);
    await cache.writeAsBytes([1], flush: true);
    final paths = await f.runtime.resolveCachedMediaPaths(
      conversationId: _conversation,
      contents: [_media()],
    );
    expect(paths['attachment-a'], cache.path);
    expect(f.transportCreates, 0);
    expect(f.host.enteredAccess.isCompleted, false);
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedChatIsar();
  test('聊天初始化及发布续期可回调同一实例的真实MLS身份与认证证明', () async {
    final temporary = await Directory.systemTemp.createTemp('context-auth-');
    final root = Directory(await temporary.resolveSymbolicLinks());
    final state = await Directory('${root.path}/mls').create();
    final host = _Host()
      ..account = ChatRuntimeAccount(
        hostIndex: 0,
        bindingScope: _account.bindingScope,
        userId: _account.userId,
        bindingRevision: 1,
        accountId: '0x${'b' * 64}',
        displayName: 'A',
      );
    final store = ChatStore();
    late _Transport transport;
    final runtime = TestChatRuntime(
      host: host,
      store: store,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (user) async =>
          MlsStateStore(state, ownerUserId: user),
      transportFactory: ({required identity, required accessProvider}) =>
          transport = _Transport(accessProvider, store)
            ..onPublish = () async {
              await accessProvider();
            },
    );
    addTearDown(() async {
      await runtime.close();
      await root.delete(recursive: true);
    });
    final proofs = <MlsAuthenticationProof>[];
    host.authenticate = (identity) async {
      final local = await runtime.readLocalMlsIdentity();
      expect(local.deviceId, identity.deviceId);
      final proof = await runtime.createMlsAuthenticationProof(
        createAuthenticationRequest(),
      );
      expect(proof.toJson()['public_key'], local.publicKey);
      expect(proof.toJson()['device_id'], identity.deviceId);
      proofs.add(proof);
    };
    await Future.wait([
      runtime.ensureReady(host.account.accountId),
      runtime.ensureReady(host.account.accountId),
    ]);
    expect(proofs, hasLength(2));
    expect(transport.published, hasLength(1));
    expect(
      transport.published.single.deviceId,
      proofs.first.toJson()['device_id'],
    );
    expect(
      await MlsStateStore(
        state,
        ownerUserId: _account.userId,
      ).pendingResults(null),
      isEmpty,
    );
    final before = await runtime.readLocalMlsIdentity();
    await runtime.invalidateAccount(host.account.accountId);
    await runtime.ensureReady(host.account.accountId);
    final after = await runtime.readLocalMlsIdentity();
    expect(after.deviceId, before.deviceId);
    expect(proofs, hasLength(3));
    final peerState = MlsStateStore(
      await Directory('${root.path}/peer').create(),
      ownerUserId: 'user-b',
    );
    final peer = await peerState.prepareIdentity();
    transport.remotePackages = [
      await MlsCrypto(
        identity: peer,
        stateStore: peerState,
      ).createKeyPackage(peer),
    ];
    var commandProofs = 0;
    Future<void> authenticateCommand() async {
      final identity = await runtime.readLocalMlsIdentity();
      final proof = await runtime.createMlsAuthenticationProof(
        createAuthenticationRequest(),
      );
      expect(proof.toJson()['device_id'], identity.deviceId);
      commandProofs++;
    }

    transport.beforeResolve = authenticateCommand;
    transport.beforeSend = authenticateCommand;
    final token = await store.captureBindingFenceToken(
      ChatBinding(
        userId: host.account.userId,
        accountId: host.account.accountId,
        bindingRevision: host.account.bindingRevision,
        bindingScope: host.account.bindingScope,
      ),
    );
    await store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: host.account.userId,
      currentAccountId: host.account.accountId,
      localMessageId: 'pending:authentication-retry',
      conversationId: _conversation,
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(
        ChatContent.text('retry after reconnect'),
      ),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    transport.loseCommitReply = true;
    await expectLater(
      runtime.retryOutgoing(recipientUserId: 'user-b'),
      throwsA(isA<ChatConnectionException>()),
    );
    expect(transport.submittedCommits, hasLength(1));
    final original = transport.submittedCommits.single;
    expect(
      await runtime.retryOutgoing(recipientUserId: 'user-b'),
      greaterThan(0),
    );
    expect(transport.submittedCommits, [original, original]);
    expect(commandProofs, greaterThanOrEqualTo(2));
    expect(
      await store.readPendingOutgoingMessages(
        bindingToken: token,
        ownerUserId: host.account.userId,
        currentAccountId: host.account.accountId,
      ),
      isEmpty,
    );
  });
  test('许可网络等待不占用MLS身份文件锁，失败后可用原设备重试', () async {
    final fixture = await _Fixture.create();
    fixture.host.access = Completer<ChatAccess>();
    final rejected = expectLater(
      fixture.runtime.ensureReady(_account.accountId),
      throwsStateError,
    );
    await fixture.host.enteredAccess.future;
    final identity = await fixture.runtime.readLocalMlsIdentity().timeout(
      const Duration(seconds: 2),
    );
    expect(identity.deviceId, _device);
    fixture.host.access!.completeError(
      StateError('synthetic connection failure'),
    );
    await rejected;
    expect(fixture.transport.closes, 1);
    expect(fixture.transport.published, isEmpty);
    fixture.host.access = null;
    await fixture.runtime.ensureReady(_account.accountId);
    expect(fixture.transport.published.single.deviceId, identity.deviceId);
  });
  for (final stage in ['access', 'publication']) {
    for (final changed in [
      'account',
      'user',
      'domain',
      'host',
      'generation',
      'fence',
      'close',
    ]) {
      test('$stage等待期间$changed变化，旧上下文失败并回收传输', () async {
        final fixture = await _Fixture.create();
        fixture.host.access = Completer<ChatAccess>();
        final rejected = expectLater(
          fixture.runtime.ensureReady(_account.accountId),
          throwsStateError,
        );
        await fixture.host.enteredAccess.future;
        final releasePublication = Completer<void>();
        final enteredPublication = Completer<void>();
        fixture.transport.onPublish = () async {
          enteredPublication.complete();
          await releasePublication.future;
        };
        final access = ChatAccess(
          realtimeUrl: Uri.parse('wss://chat.example.test/api/chat/realtime'),
          accessToken: 'synthetic-token',
          expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
        );
        if (stage == 'publication') {
          fixture.host.access!.complete(access);
          await enteredPublication.future;
        }
        Future<void>? stopping;
        if (changed == 'close') {
          stopping = fixture.runtime.close();
        } else if (changed == 'generation') {
          stopping = fixture.runtime.invalidateAccount(_account.accountId);
        } else if (changed == 'fence') {
          await fixture.store.convergeFinalizedBinding(
            ChatBinding(
              userId: _account.userId,
              accountId: _account.accountId,
              bindingRevision: 2,
              bindingScope: _account.bindingScope,
            ),
          );
        } else {
          fixture.host.account = ChatRuntimeAccount(
            hostIndex: changed == 'host' ? 1 : _account.hostIndex,
            bindingScope: changed == 'domain' ? 'other' : _account.bindingScope,
            userId: changed == 'user' ? 'user-b' : _account.userId,
            bindingRevision: _account.bindingRevision,
            accountId: changed == 'account' ? 'account-b' : _account.accountId,
            displayName: 'A',
          );
        }
        if (stage == 'access') {
          fixture.host.access!.complete(access);
        }
        releasePublication.complete();
        await rejected;
        if (stopping != null) {
          await stopping;
        }
        expect(fixture.transport.closes, 1);
        if (stage == 'access') {
          expect(fixture.transport.published, isEmpty);
        }
      });
    }
  }
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('已签转账先显示待发卡片，实际投递仍等发送授权', () async {
    final f = await _Fixture.create();
    final authorization = Completer<bool>();
    addTearDown(() {
      if (!authorization.isCompleted) authorization.complete(false);
    });
    f.host.authorizeSend = () => authorization.future;
    final payer = '0x${'bb' * 32}';
    f.host.account = ChatRuntimeAccount(
      hostIndex: _account.hostIndex,
      bindingScope: _account.bindingScope,
      userId: _account.userId,
      bindingRevision: _account.bindingRevision,
      accountId: payer,
      displayName: _account.displayName,
    );
    final transfer = WalletTransferReference(
      genesisHash: _account.bindingScope,
      txHash: '0x${'cc' * 32}',
      payerAccount: payer,
      recipientAccount: '0x${'dd' * 32}',
      amountFen: BigInt.from(100),
    );
    await f.runtime
        .sendTransfer(
          senderUserId: _account.userId,
          peerUserId: 'user-b',
          conversationId: _conversation,
          transfer: transfer,
        )
        .timeout(const Duration(seconds: 2));
    final saved = (await f.store.readMessages(
      ownerUserId: _account.userId,
      currentAccountId: payer,
      conversationId: _conversation,
    )).single;
    expect(saved.messageKind, ChatMessageKind.transfer);
    expect(saved.deliveryState, ChatMessageDeliveryState.queued);
    expect(ChatPayloadCodec.decode(saved.plaintext!).transfer, transfer);
    expect(authorization.isCompleted, isFalse);
    authorization.complete(false);
  });
  for (final group in [false, true]) {
    test('运行时${group ? '群聊' : '单聊'}发送先等待授权，拒绝不处理/落盘/上传', () async {
      final f = await _Fixture.create(), gate = Completer<bool>();
      f.host.authorizeAttachment = () => gate.future;
      const draft = ChatMediaDraft(
        kind: ChatMessageKind.file,
        fileName: 'source.bin',
        contentType: 'application/octet-stream',
        sourcePath: '/not-read',
        byteSize: 1,
      );
      final pending = group
          ? f.runtime.sendGroupAttachment(groupId: 'grp:test', media: draft)
          : f.runtime.sendMedia(
              peerUserId: 'user-b',
              conversationId: _conversation,
              media: draft,
            );
      final denied = expectLater(pending, throwsA(isA<StateError>()));
      await Future<void>.delayed(Duration.zero);
      expect(f.host.checks.map((c) => c.refresh), [true]);
      expect(f.transportCreates, 0);
      gate.complete(false);
      await denied;
      expect(f.transportCreates, 0);
    });
    test('运行时${group ? '群聊' : '单聊'}授权返回后仍执行原大小限制', () async {
      final f = await _Fixture.create();
      f.host.authorizeAttachment = () async {
        f.host.limits = const _ZeroLimit();
        return true;
      };
      const draft = ChatMediaDraft(
        kind: ChatMessageKind.file,
        fileName: 'source.bin',
        contentType: 'application/octet-stream',
        sourcePath: '/not-read',
        byteSize: 1,
      );
      await expectLater(
        group
            ? f.runtime.sendGroupAttachment(groupId: 'grp:test', media: draft)
            : f.runtime.sendMedia(
                peerUserId: 'user-b',
                conversationId: _conversation,
                media: draft,
              ),
        throwsA(isA<ChatMediaTooLargeException>()),
      );
      expect(f.transportCreates, 0);
    });
    test('自动${group ? '群聊' : '单聊'}附件无有效缓存保持队列，禁止主动刷新及上传', () async {
      final f = await _Fixture.create(),
          token = await _seedMedia(f, group: group, text: !group);
      f.host.authorizeAttachment = () async => false;
      await expectLater(f.runtime.retryOutgoing(), throwsA(isA<Exception>()));
      expect(f.transport.uploads, 0);
      expect(f.host.checks, isNotEmpty);
      expect(
        f.host.checks.every((c) => !c.refresh && c.device == _device),
        isTrue,
      );
      final pending = await f.store.readPendingOutgoingMessages(
        bindingToken: token,
        ownerUserId: _account.userId,
        currentAccountId: _account.accountId,
      );
      expect(
        pending.any((p) => p.localMessageId == 'pending:attachment-a'),
        isTrue,
      );
      if (!group) {
        expect(
          f.transport.resolutions,
          greaterThan(0),
          reason: '未知附件不阻止后续普通文字走原流程',
        );
      }
    });
  }
  test('授权等待期间账户revision变化，旧结果不继续加密', () async {
    final f = await _Fixture.create(), gate = Completer<bool>();
    f.host.authorizeAttachment = () => gate.future;
    final pending = f.runtime.sendMedia(
      peerUserId: 'user-b',
      conversationId: _conversation,
      media: const ChatMediaDraft(
        kind: ChatMessageKind.file,
        fileName: 'x',
        contentType: 'application/octet-stream',
        sourcePath: '/not-read',
        byteSize: 1,
      ),
    );
    final rejected = expectLater(pending, throwsA(isA<StateError>()));
    await Future<void>.delayed(Duration.zero);
    f.host.account = const ChatRuntimeAccount(
      hostIndex: 0,
      bindingScope: 'changed',
      userId: 'user-a',
      bindingRevision: 2,
      accountId: 'account-a',
      displayName: 'A',
    );
    gate.complete(true);
    await rejected;
    expect(f.transportCreates, 0);
  });
  test('主动下载等待授权且核对设备，拒绝时无对象读取', () async {
    final f = await _Fixture.create();
    f.host.authorizeAttachment = () async => false;
    await expectLater(
      f.runtime.downloadAttachment(
        conversationId: _conversation,
        controlPlaintext: ChatPayloadCodec.encode(_media()),
      ),
      throwsA(isA<StateError>()),
    );
    expect(f.host.checks.single.refresh, isTrue);
    expect(f.host.checks.single.device, _device);
    expect(f.transport.downloads, 0);
  });
  test('页面自动补取缺缓存不刷新不下载', () async {
    final f = await _Fixture.create();
    await f.store.activateBindingFence(_binding);
    final checked = Completer<void>();
    f.host.authorizeAttachment = () async {
      if (!checked.isCompleted) {
        checked.complete();
      }
      return false;
    };
    await f.runtime.resolveCachedMediaPaths(
      conversationId: _conversation,
      contents: [_media()],
    );
    await checked.future.timeout(const Duration(seconds: 5));
    await f.runtime.close();
    expect(f.host.checks, isNotEmpty);
    expect(f.host.checks.every((c) => !c.refresh), isTrue);
    expect(f.transport.downloads, 0);
  });
  test('自动补取有缓存才下载，失效后停止原重试且不刷新', () async {
    final f = await _Fixture.create();
    var allowed = true;
    f.host.authorizeAttachment = () async => allowed;
    await f.runtime.ensureReady(_account.accountId);
    final token = await f.store.captureBindingFenceToken(_binding);
    final content = _media(incoming: true);
    final incoming =
        const MlsWireMessage(
          wireBytes: [1, 2],
          conversationId: _conversation,
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'incoming-attachment',
          senderUserId: 'user-b',
          senderDeviceId: 'b' * 64,
          recipientUserId: _account.userId,
          recipientDeviceId: _device,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        );
    await f.store.saveIncomingMessage(
      bindingToken: token,
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      message: incoming,
      messageBytes: incoming.writeToBuffer(),
      messageKind: content.kind,
      plaintext: ChatPayloadCodec.encode(content),
    );
    final entered = Completer<void>();
    f.transport.onDownload = () async {
      allowed = false;
      if (!entered.isCompleted) {
        entered.complete();
      }
    };
    await f.runtime.resolveCachedMediaPaths(
      conversationId: _conversation,
      contents: [content],
    );
    await entered.future.timeout(const Duration(seconds: 5));
    await f.runtime.close();
    expect(f.transport.downloads, 1);
    expect(f.host.checks.every((c) => !c.refresh), isTrue);
  });
  test('普通文字持久入口不调用附件授权', () async {
    final f = await _Fixture.create();
    f.host.authorizeAttachment = () async => throw StateError('must not ask');
    await f.runtime.sendText(
      peerUserId: 'user-b',
      conversationId: _conversation,
      text: 'ordinary',
    );
    expect(f.host.checks, isEmpty);
  });
  test('绑定缺组时保留待发，按服务端新绑定应用 Welcome 后发送', () async {
    final temporary = await Directory.systemTemp.createTemp('chat-rejoin-');
    final root = Directory(await temporary.resolveSymbolicLinks());
    final selfStore = MlsStateStore(
      await Directory('${root.path}/self').create(),
      ownerUserId: _account.userId,
    );
    final peerStore = MlsStateStore(
      await Directory('${root.path}/peer').create(),
      ownerUserId: 'user-b',
    );
    final self = await selfStore.prepareIdentity();
    final peer = await peerStore.prepareIdentity();
    final crypto = MlsCrypto(identity: self, stateStore: selfStore);
    final peerCrypto = MlsCrypto(identity: peer, stateStore: peerStore);
    final package = await crypto.createKeyPackage(self);
    final peerPackage = await peerCrypto.createKeyPackage(peer);
    const operation = 'recoverable-welcome';
    final initial = await peerCrypto.withMessage(operation, () async {
      final group = await peerCrypto.createGroup('');
      return (
        id: group.groupId,
        commit: await peerCrypto.addMembers(group.groupId, [package]),
      );
    });
    final now = DateTime.now().millisecondsSinceEpoch;
    final group = mlsGroupIdBytes(initial.id);
    final welcome = mlsCommitMessages(
      operationId: operation,
      conversationId: _conversation,
      groupId: group,
      senderUserId: peer.userId,
      senderDeviceId: peer.deviceId,
      createdAtMillis: now,
      commit: initial.commit.commit.wireBytes,
      priorMembers: initial.commit.priorMemberIdentities,
      welcome: initial.commit.welcome!.wireBytes,
      invitees: initial.commit.welcomeMemberIdentities,
    ).single;
    final store = ChatStore();
    late _Transport transport;
    final runtime = TestChatRuntime(
      host: _Host(),
      store: store,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (_) async => selfStore,
      transportFactory: ({required identity, required accessProvider}) =>
          transport = _Transport(accessProvider, store)
            ..emptyMailbox = Completer<void>()
            ..remotePackages = [peerPackage],
    );
    addTearDown(() async {
      await runtime.close();
      await root.delete(recursive: true);
    });
    await runtime.ensureReady(_account.accountId);
    final stop = await runtime.startRealtimeSync(onNotice: () async {});
    expect(stop, isNotNull);
    addTearDown(stop!);
    await transport.emptyMailbox!.future;
    final incoming = _Message.frame(welcome);
    await transport.onEvent!(ChatMessageAvailableEvent(message: incoming));
    expect(transport.acknowledged, isEmpty);
    await expectLater(
      crypto.groupState(initial.id),
      throwsA(isA<MlsException>()),
    );
    final previousGroup = List<int>.of(group)..[0] ^= 1;
    transport.directGroup = previousGroup;
    await transport.onEvent!(
      ChatGroupRecoveryEvent(_conversation, previousGroup),
    );
    expect(transport.missingReports, 1);
    expect(transport.recoveredCommits, isEmpty);
    final token = await store.captureBindingFenceToken(_binding);
    const pendingId = 'pending:recoverable-welcome';
    await store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      localMessageId: pendingId,
      conversationId: _conversation,
      recipientUserId: peer.userId,
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text('keep pending')),
      createdAtMillis: now,
    );
    Future<List<ChatPendingOutgoingMessage>> pending() =>
        store.readPendingOutgoingMessages(
          bindingToken: token,
          ownerUserId: _account.userId,
          currentAccountId: _account.accountId,
        );
    var sends = 0;
    transport.beforeSend = () async => sends++;
    await expectLater(
      runtime.retryOutgoing(),
      throwsA(isA<ChatConnectionException>()),
    );
    expect((await pending()).single.localMessageId, pendingId);
    expect(transport.submittedCommits, isEmpty);
    expect(sends, 0);

    transport
      ..directGroup = group
      ..messages.add(incoming)
      ..handshakeIds.add(welcome.messageId)
      ..beforeMailboxAck = () async {
        expect((await crypto.groupState(initial.id)).groupId, initial.id);
      };
    expect(await runtime.retryOutgoing(), 1);
    expect(transport.acknowledged, [
      [welcome.messageId],
    ]);
    expect(transport.submittedCommits, isEmpty);
    expect(await pending(), isEmpty);
    expect(sends, 1);
  });
  test('双端确认缺组后重建原私聊，恢复回执迟到仍只发一条', () async {
    final temporary = await Directory.systemTemp.createTemp('chat-recovery-');
    final root = Directory(await temporary.resolveSymbolicLinks());
    final senderStore = MlsStateStore(
      await Directory('${root.path}/self').create(),
      ownerUserId: _account.userId,
    );
    final peerStore = MlsStateStore(
      await Directory('${root.path}/peer').create(),
      ownerUserId: 'user-b',
    );
    final peer = await peerStore.prepareIdentity();
    final peerCrypto = MlsCrypto(identity: peer, stateStore: peerStore);
    final key = await peerCrypto.createKeyPackage(peer);
    final store = ChatStore();
    late _Transport transport;
    final runtime = TestChatRuntime(
      host: _Host(),
      store: store,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (_) async => senderStore,
      transportFactory: ({required identity, required accessProvider}) =>
          transport = _Transport(
            accessProvider,
            store,
            directGroup: _directGroup,
          )..remotePackages = [key],
    );
    addTearDown(() async {
      await runtime.close();
      await root.delete(recursive: true);
    });
    await runtime.ensureReady(_account.accountId);
    final token = await store.captureBindingFenceToken(_binding);
    await store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      conversationId: _conversation,
      recipientUserId: peer.userId,
      localMessageId: 'pending:group-recovery',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text('after recovery')),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    var sends = 0;
    transport.beforeSend = () async => sends++;
    await expectLater(
      runtime.retryOutgoing(),
      throwsA(isA<ChatConnectionException>()),
    );
    expect(transport.missingReports, 1);
    expect(transport.recoveredCommits, isEmpty);
    expect(sends, 0);

    transport
      ..recoveryReady = true
      ..loseCommitReply = true;
    await expectLater(
      runtime.retryOutgoing(),
      throwsA(isA<ChatConnectionException>()),
    );
    final commit = transport.recoveredCommits.single;
    expect(commit.conversationId, _conversation);
    expect(commit.groupId, isNot(_directGroup));
    expect(
      commit.messages.single.deliveries.single.recipient.deviceId,
      peer.deviceId,
    );
    expect(sends, 0);
    expect(await runtime.retryOutgoing(), 1);
    expect(transport.recoveredCommits, hasLength(1));
    expect(sends, 1);

    final identity = await senderStore.prepareIdentity();
    final oldFrame = EncryptedMessage(
      messageId: 'old-group-not-delivered',
      conversationId: _conversation,
      groupId: _directGroup,
      senderUserId: _account.userId,
      senderDeviceId: identity.deviceId,
      createdAtMillis: Int64(DateTime.now().millisecondsSinceEpoch),
      deliveries: [
        EncryptedDelivery(
          recipient: Recipient(userId: peer.userId, deviceId: peer.deviceId),
          openmlsCiphertext: [1, 2, 3],
        ),
      ],
    );
    await store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      recipientUserId: peer.userId,
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      message: oldFrame,
      messageBytes: oldFrame.writeToBuffer(),
      plaintext: ChatPayloadCodec.encode(ChatContent.text('old queued text')),
    );
    final attempts = <String>[];
    transport.deliveryResult = (messageId) {
      attempts.add(messageId);
      return messageId == oldFrame.messageId
          ? ChatDeliveryResult(
              messageId: messageId,
              state: ChatMessageDeliveryState.queued,
              errorMessage: 'group_superseded',
            )
          : ChatDeliveryResult(
              messageId: messageId,
              state: ChatMessageDeliveryState.sent,
            );
    };
    expect(await runtime.retryOutgoing(), 1);
    expect(attempts, [oldFrame.messageId, isNot(oldFrame.messageId)]);
    expect(
      await store.readMessages(
        ownerUserId: _account.userId,
        currentAccountId: _account.accountId,
        conversationId: _conversation,
      ),
      hasLength(2),
    );
    expect(await runtime.retryOutgoing(), 0);
  });
  test('真实MLS长处理后再次授权，拒绝不落待发记录且清理未提交密文', () async {
    final temp = await Directory.systemTemp.createTemp('runtime-auth-real-'),
        root = Directory(await temp.resolveSymbolicLinks());
    final host = _Host(), store = ChatStore();
    late _Transport transport;
    late _SlowNative slow;
    final peerStore = MlsStateStore(
      await Directory('${root.path}/peer').create(),
      ownerUserId: 'user-b',
    );
    final peerIdentity = await peerStore.prepareIdentity();
    final peerPackage = await MlsCrypto(
      identity: peerIdentity,
      stateStore: peerStore,
    ).createKeyPackage(peerIdentity, lastResort: true);
    final selfStore = MlsStateStore(
      await Directory('${root.path}/self').create(),
      ownerUserId: 'user-a',
    );
    final selfIdentity = await selfStore.prepareIdentity();
    final runtime = TestChatRuntime(
      host: host,
      store: store,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (_) async => selfStore,
      cryptoFactory: (identity, state) =>
          slow = _SlowNative(identity: identity, stateStore: state),
      transportFactory: ({required identity, required accessProvider}) =>
          transport = _Transport(accessProvider, store)
            ..remotePackages = [peerPackage],
    );
    addTearDown(() async {
      await runtime.close();
      await root.delete(recursive: true);
    });
    await runtime.ensureReady(_account.accountId);
    slow.release = Completer<void>();
    final file = await File('${root.path}/source.bin').writeAsBytes([1, 2, 3]);
    host.authorizeAttachment = () async => host.checks.length == 1;
    final rejected = expectLater(
      runtime.sendMedia(
        peerUserId: 'user-b',
        conversationId: _conversation,
        media: ChatMediaDraft(
          kind: ChatMessageKind.file,
          fileName: 'source.bin',
          contentType: 'application/octet-stream',
          sourcePath: file.path,
          byteSize: 3,
        ),
      ),
      throwsA(isA<StateError>()),
    );
    await slow.encrypted.future.timeout(const Duration(seconds: 10));
    expect(host.checks.length, 1);
    final attachmentId = slow.attachmentGroup!.substring(
      'attachment:user-a:${selfIdentity.deviceId}:'.length,
    );
    expect(RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(attachmentId), isTrue);
    slow.release!.complete();
    await rejected;
    expect(host.checks.map((c) => c.refresh), [true, true]);
    expect(transport.uploads, 0);
    final token = await store.captureBindingFenceToken(_binding);
    expect(
      await store.readPendingOutgoingMessages(
        bindingToken: token,
        ownerUserId: 'user-a',
        currentAccountId: 'account-a',
      ),
      isEmpty,
    );
    expect(
      root
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.cipher')),
      isEmpty,
    );
  });
  test('在线原密文直接验密落库，旧 ACK 等待不阻塞新消息', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady(_account.accountId);
    fixture.transport.enteredFetch = Completer<void>();
    final stop = await fixture.runtime.startRealtimeSync(onNotice: () async {});
    await fixture.transport.enteredFetch!.future.timeout(
      const Duration(seconds: 2),
    );
    final enteredAck = Completer<void>();
    final releaseAck = Completer<void>();
    final bothAcked = Completer<void>();
    fixture.transport.beforeMailboxAck = () async {
      if (!enteredAck.isCompleted) {
        enteredAck.complete();
        await releaseAck.future;
      } else {
        bothAcked.complete();
      }
    };
    final before = fixture.transport.fetches;
    final first = ChatMessageAvailableEvent(message: _Message(1));
    final second = ChatMessageAvailableEvent(message: _Message(2));
    try {
      await fixture.transport.onEvent!(first);
      await enteredAck.future.timeout(const Duration(seconds: 2));
      await fixture.transport.onEvent!(second).timeout(
        const Duration(seconds: 2),
      );
      await fixture.transport.onEvent!(second);
      expect(fixture.transport.fetches, before);
      expect(fixture.crypto.processed, 2);
      expect(fixture.transport.acknowledged, isEmpty);
    } finally {
      releaseAck.complete();
    }
    await bothAcked.future.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(Duration.zero);
    expect(fixture.transport.acknowledged.expand((batch) => batch).toSet(), {
      first.message.messageId,
      second.message.messageId,
    });
    await stop!();
  });

  test('停止最后实时订阅后，旧补拉不落库不ACK；重连重发同一KeyPackage', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady(_account.accountId);
    fixture.transport.fetch = Completer<List<ChatMailboxMessage>>();
    fixture.transport.enteredFetch = Completer<void>();
    final stop = await fixture.runtime.startRealtimeSync(onNotice: () async {});
    expect(stop, isNotNull);
    final original = fixture.transport.published.first.keyPackageRef;
    await fixture.transport.enteredFetch!.future;
    final stopping = stop!();
    fixture.transport.fetch!.complete([_Message(1)]);
    await stopping;
    expect(fixture.crypto.processed, 0);
    expect(fixture.transport.acknowledged, isEmpty);
    fixture.transport.fetch = null;
    fixture.transport.enteredFetch = null;
    final stopAgain = await fixture.runtime.startRealtimeSync(
      onNotice: () async {},
    );
    expect(
      fixture.transport.published.map((key) => key.keyPackageRef),
      everyElement(original),
    );
    expect(fixture.transport.published.length, greaterThanOrEqualTo(2));
    await stopAgain!();
  });

  test('坏密文前缀不ACK但游标继续交付第101条且无多余空页', () async {
    final f = await _Fixture.create();
    await f.runtime.ensureReady(_account.accountId);
    f.transport.messages.addAll(
      List.generate(100, (i) => _Message(i, poison: true)),
    );
    f.transport.messages.add(_Message(100));
    await f.runtime.handleWake();
    expect(f.transport.acknowledged.expand((x) => x), ['message-100']);
    expect(f.transport.messages, hasLength(100));
    expect(f.transport.fetches, 2);
    final rows = await f.store.readMessages(
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      conversationId: _conversation,
    );
    expect(rows.single.messageId, 'message-100');
  });

  test('仅过期出站在有效本地围栏内终结且不请求授权', () async {
    final f = await _Fixture.create();
    await f.store.activateBindingFence(_binding);
    final token = await f.store.captureBindingFenceToken(_binding);
    final m = _Message(2).message
      ..senderUserId = _account.userId
      ..senderDeviceId = _device;
    m.deliveries.single.recipient.userId = 'user-b';
    await f.store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      message: m,
      messageBytes: m.writeToBuffer(),
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: ChatPayloadCodec.encode(ChatContent.text('expired')),
    );
    expect(await f.runtime.retryOutgoing(), 0);
    expect(f.transportCreates, 0);
    expect(await f.store.outboundQueueCount(_account.userId), 0);
    final rows = await f.store.readMessages(
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      conversationId: _conversation,
    );
    expect(rows.single.deliveryState, ChatMessageDeliveryState.failed);
  });

  test('待处理唤醒只走一次初始补拉，出站不等待自身建连', () async {
    final f = await _Fixture.create();
    f.host.pendingWake = true;
    await f.runtime.ensureReady(_account.accountId);
    final token = await f.store.captureBindingFenceToken(_binding);
    final m = _Message(3).message
      ..senderUserId = _account.userId
      ..senderDeviceId = _device
      ..createdAtMillis = Int64(DateTime.now().millisecondsSinceEpoch);
    m.deliveries.single.recipient.userId = 'user-b';
    await f.store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      message: m,
      messageBytes: m.writeToBuffer(),
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: ChatPayloadCodec.encode(ChatContent.text('pending wake')),
    );
    var ready = false, sends = 0;
    f.transport.beforeSend = () async {
      sends++;
    };
    final stop = await f.runtime
        .startRealtimeSync(
          onNotice: () async {},
          onConnectionChanged: (value) async {
            ready = value;
          },
        )
        .timeout(const Duration(seconds: 2));
    await f.runtime.retryOutgoing().timeout(const Duration(seconds: 2));
    expect(ready, isTrue);
    expect(sends, 1);
    expect(f.transport.fetches, 1);
    expect(await f.store.outboundQueueCount(_account.userId), 0);
    await stop!();
  });

  test('账户补发第一会话转换失败仍处理第二会话并报告未完成', () async {
    final f = await _Fixture.create();
    await f.runtime.ensureReady(_account.accountId);
    final token = await f.store.captureBindingFenceToken(_binding);
    for (var i = 0; i < 2; i++) {
      await f.store.savePendingOutgoingMessage(
        bindingToken: token,
        ownerUserId: _account.userId,
        currentAccountId: _account.accountId,
        localMessageId: 'pending:conversation$i',
        conversationId: ChatRuntime.directConversationId(
          _account.userId,
          i == 0 ? 'user-b' : 'user-c',
        ),
        recipientUserId: i == 0 ? 'user-b' : 'user-c',
        messageKind: ChatMessageKind.text,
        payload: ChatPayloadCodec.encode(ChatContent.text('text$i')),
        createdAtMillis: DateTime.now().millisecondsSinceEpoch + i,
      );
    }
    await expectLater(f.runtime.retryOutgoing(), throwsA(isA<Exception>()));
    expect(f.transport.resolutions, 2);
  });

  test('换页和新增待发共同遵守账户连接退避', () async {
    final f = await _Fixture.create();
    final token = await _seedMedia(f);
    final diagnostics = <String>[];
    final previousPrint = debugPrint;
    debugPrint = (String? text, {int? wrapWidth}) {
      if (text != null) {
        diagnostics.add(text);
      }
    };
    addTearDown(() {
      debugPrint = previousPrint;
    });
    f.transport.onRealtimeConnect = () async => throw const MlsException(
      MlsErrorCode.stateInvalid,
      'synthetic-private-detail',
    );
    final stops = <Future<void> Function()>[];
    for (var i = 0; i < 3; i++) {
      stops.add((await f.runtime.startRealtimeSync(onNotice: () async {}))!);
    }
    await f.store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _account.userId,
      currentAccountId: _account.accountId,
      localMessageId: 'pending:during-backoff',
      conversationId: _conversation,
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(
        ChatContent.text('queued while offline'),
      ),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    await expectLater(f.runtime.retryOutgoing(), throwsA(isA<Exception>()));
    expect(f.transport.realtimeConnects, 1);
    expect(diagnostics.where((row) => row.contains('direction=connection')), [
      '[ChatTrace] direction=connection stage=socket code=state_invalid',
    ]);
    expect(diagnostics.join(), isNot(contains('synthetic-private-detail')));
    for (final stop in stops) {
      await stop();
    }
  });

  for (final mode in ['exception', 'failure', 'commit_required']) {
    test('密文投递 $mode 区分可重试失败和确定淘汰的握手', () async {
      final f = await _Fixture.create();
      await f.runtime.ensureReady(_account.accountId);
      var notices = 0;
      final stop = await f.runtime.startRealtimeSync(
        onNotice: () async {
          notices++;
        },
      );
      await f.runtime
          .retryOutgoing(); // 排空建连后的空队列唤醒，再写本轮测试消息。 / Wake up the empty queue after emptying the connection, and then write the test message for this round.
      final token = await f.store.captureBindingFenceToken(_binding);
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < 3; i++) {
        final peer = i < 2 ? 'user-b' : 'user-c';
        final m = _Message(i).message
          ..senderUserId = _account.userId
          ..senderDeviceId = _device
          ..conversationId = ChatRuntime.directConversationId(
            _account.userId,
            peer,
          )
          ..createdAtMillis = Int64(now + i);
        m.deliveries.single.recipient.userId = peer;
        await f.store.saveOutgoingMessage(
          bindingToken: token,
          ownerUserId: _account.userId,
          currentAccountId: _account.accountId,
          message: m,
          messageBytes: m.writeToBuffer(),
          recipientUserId: peer,
          messageKind: ChatMessageKind.text,
          deliveryState: ChatMessageDeliveryState.queued,
          plaintext: ChatPayloadCodec.encode(ChatContent.text('queued$i')),
        );
      }
      var sends = 0;
      f.transport.beforeSend = () async {
        if (sends++ == 0 && mode == 'exception') {
          throw StateError('synthetic transport failure');
        }
      };
      if (mode != 'exception') {
        f.transport.deliveryResult = (id) => ChatDeliveryResult(
          messageId: id,
          state: sends == 1
              ? ChatMessageDeliveryState.failed
              : ChatMessageDeliveryState.sent,
          errorMessage: sends == 1
              ? (mode == 'failure' ? 'storage_unavailable' : mode)
              : null,
        );
      }
      if (mode == 'commit_required') {
        expect(await f.runtime.retryOutgoing(), 2);
        expect(sends, 3);
        expect(await f.store.outboundQueueCount(_account.userId), 0);
      } else {
        await expectLater(
          f.runtime.retryOutgoing(),
          throwsA(
            isA<ChatConnectionException>().having(
              (error) => error.code,
              '实际固定码',
              mode == 'exception' ? 'operation_failed' : 'storage_unavailable',
            ),
          ),
        );
        expect(sends, 2);
        expect(await f.store.outboundQueueCount(_account.userId), 2);
      }
      expect(notices, 1);
      await stop!();
    });
  }

  test('超过100条及字节裁剪短批持续补拉，ACK 前真实落库', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady('account-a');
    fixture.transport.messages.addAll(List.generate(205, (i) => _Message(i)));
    fixture.transport.pageSize =
        37; // 模拟控制帧预算裁剪，不得按少于100提前退出。 / The simulation control frame budget is cut, and it is not allowed to exit in advance for less than 100.
    fixture.transport.emptyMailbox = Completer<void>();
    await fixture.runtime.handleWake();
    // 真实落库在并发测试中可能达到15秒批次预算；等待自动续拉实际读到空批。 / Real persistence in concurrent tests may consume the 15-second batch budget; wait until automatic catch-up actually reads an empty batch.
    await fixture.transport.emptyMailbox!.future.timeout(
      const Duration(seconds: 30),
    );
    expect(fixture.transport.messages, isEmpty);
    expect(fixture.transport.acknowledged.expand((ids) => ids), hasLength(205));
    expect(fixture.transport.fetches, 6);
    expect(fixture.crypto.processed, 205);
  });

  for (final native in [false, true]) {
    test('收件失败保留固定原因并按同一原因去重 native=$native', () async {
      final f = await _Fixture.create();
      await f.runtime.ensureReady(_account.accountId);
      final diagnostics = <String>[];
      final previousPrint = debugPrint;
      debugPrint = (String? text, {int? wrapWidth}) {
        if (text != null) diagnostics.add(text);
      };
      addTearDown(() {
        debugPrint = previousPrint;
      });
      f.crypto.processFailure = native
          ? MlsException.fromTechnicalMessage(
              'CHAT_MLS_WELCOME_CONFLICT',
              operation: MlsOperation.groupProcess,
            )
          : StateError('synthetic-private-detail');
      f.transport.messages.addAll([
        _Message(1, poison: true),
        _Message(2, poison: true),
      ]);
      await f.runtime.handleWake();
      await f.runtime.close();
      expect(f.transport.acknowledged, isEmpty);
      expect(f.transport.messages, hasLength(2));
      expect(diagnostics.where((row) => row.contains('direction=inbound')), [
        '[ChatTrace] direction=inbound stage=${native ? 'group_process' : 'message'} code=${native ? 'welcome_conflict' : 'operation_failed'}',
      ]);
      expect(diagnostics.join(), isNot(contains('synthetic-private-detail')));
      expect(diagnostics.join(), isNot(contains('CHAT_MLS_WELCOME_CONFLICT')));
    });
  }

  test('并发 wake 共用一次补拉链，毒化密文无进展后停止', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady('account-a');
    fixture.transport.messages.add(_Message(1, poison: true));
    await Future.wait([
      fixture.runtime.handleWake(),
      fixture.runtime.handleWake(),
      fixture.runtime.handleWake(),
    ]);
    expect(fixture.transport.maximumActive, 1);
    expect(fixture.transport.fetches, 1);
    expect(fixture.transport.acknowledged, isEmpty);
    expect(
      fixture.transport.lastRealtimeDiagnosticCode,
      'chat_mailbox_no_progress',
    );
    await fixture.runtime
        .close(); // 取消有界补拉 Timer，停止后不再访问邮箱。 / Cancel the timer with a boundary, and no longer access the mailbox after stopping.
  });

  for (final terminal in ['binding', 'clear', 'close']) {
    test('补拉等待期间$terminal发生，晚到密文不落库不ACK', () async {
      final fixture = await _Fixture.create();
      await fixture.runtime.ensureReady('account-a');
      fixture.transport.fetch = Completer<List<ChatMailboxMessage>>();
      fixture.transport.enteredFetch = Completer<void>();
      final rejected = expectLater(
        fixture.runtime.handleWake(),
        throwsStateError,
      );
      await fixture.transport.enteredFetch!.future;
      Future<void>? closing;
      if (terminal == 'binding') {
        fixture.host.account = const ChatRuntimeAccount(
          hostIndex: 0,
          bindingScope:
              '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          userId: 'user-a',
          bindingRevision: 2,
          accountId: 'account-a',
          displayName: 'A',
        );
      } else if (terminal == 'clear') {
        await fixture.runtime.clearAllForUserId(
          userId: 'user-a',
          accountId: 'account-a',
        );
      } else {
        closing = fixture.runtime.close();
      }
      fixture.transport.fetch!.complete([_Message(1)]);
      await rejected;
      if (closing != null) {
        await closing;
      }
      expect(fixture.transport.acknowledged, isEmpty);
      expect(fixture.crypto.processed, 0);
    });
  }

  test('许可请求返回前换绑，不能交付旧许可，失败 transport 被回收', () async {
    final fixture = await _Fixture.create();
    fixture.host.access = Completer<ChatAccess>();
    final rejected = expectLater(
      fixture.runtime.ensureReady('account-a'),
      throwsStateError,
    );
    await fixture.host.enteredAccess.future;
    fixture.host.account = const ChatRuntimeAccount(
      hostIndex: 0,
      bindingScope:
          '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      userId: 'user-a',
      bindingRevision: 2,
      accountId: 'account-a',
      displayName: 'A',
    );
    fixture.host.access!.complete(
      ChatAccess(
        realtimeUrl: Uri.parse('wss://chat.example.test/api/chat/realtime'),
        accessToken: 'synthetic-token',
        expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
      ),
    );
    await rejected;
    expect(fixture.transport.closes, 1);
    expect(fixture.transport.published, isEmpty);
  });
}
