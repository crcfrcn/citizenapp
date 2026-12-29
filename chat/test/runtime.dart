// 装配聊天运行时、访问许可和附件测试替身。

import 'package:citizen_system/auth.dart' show ChatDevice;
import 'package:citizen_system/resource.dart' show ResourceUsage;
import 'package:citizen_user/user.dart';

import 'package:citizen_chat/chat.dart';
import 'package:citizen_chat/frame.dart' show AttachmentMetadata;

// 提供传输回归使用的合成聊天资源许可。 / Provide a license for synthetic chat resources used by transmission regression testing.

/// 传输回归的合成资源许可，不参与生产授权。 / Transmit the synthetic resource license of regression testing and do not participate in production authorization.
abstract interface class ChatResourceFixture {
  Future<SquareResourceLease> reserve(
    String action, {
    AttachmentMetadata? attachment,
    int bytes = 0,
  });
}

class ChatAccessFixture extends ChatAccess {
  ChatAccessFixture({
    required super.realtimeUrl,
    required super.accessToken,
    required super.expiresAtMillis,
    this.resources,
  });
  final ChatResourceFixture? resources;

  @override
  Future<SquareResourceLease?> reserveAttachmentSend({
    AttachmentMetadata? attachment,
    int uploadBytes = 0,
  }) async => resources?.reserve(
    attachment == null ? 'attachment_upload' : 'attachment_begin',
    attachment: attachment,
    bytes: uploadBytes,
  );

  @override
  void finishResources(
    SquareResourceLease? lease, {
    ResourceUsage? receipt,
    Map<String, String>? headers,
    bool accepted = true,
    String? errorCode,
  }) => lease?.finish(
    receipt: receipt,
    headers: headers,
    accepted: accepted,
    uncertain:
        !accepted &&
        (errorCode == 'storage_unavailable' || errorCode == 'server_failure'),
  );
}

// 向同一生产聊天运行时注入合成账户、额度和传输测试端口。 / Inject synthetic accounts, quotas and transmission test ports into the same production chat runtime.

/// 收发算法回归的合成额度；实际会员资格继续由 App 的会员回归单独验证。 / The synthetic quota of sending and receiving algorithm regression testing; the actual membership continues to be verified separately by the member regression testing of the App.
class TestChatMediaLimits extends ChatMediaLimits {
  const TestChatMediaLimits({this.maximumBytes = 0x7fffffffffffffff});
  final int maximumBytes;
  @override
  int limitForKind(ChatMessageKind kind) => maximumBytes;
  @override
  bool exceedsForKind(ChatMessageKind kind, int byteSize) =>
      byteSize > maximumBytes;
}

/// 合成回归的依赖替身；生产运行时直接读取 App 服务，不使用此合同。 / Synthetic regression testing's dependent alia; directly read the App service during production runtime, and this contract is not used.
abstract interface class ChatRuntimeFixture {
  ChatPushService get push;
  ChatMediaLimits get mediaLimits;
  Future<bool> canSend(String userId);
  Future<ChatRuntimeAccount?> currentAccount({String? expectedAccountId});
  Future<ChatAccess> requestChatAccess({
    required ChatRuntimeAccount account,
    required ChatDevice identity,
  });
  Future<void> invalidateAccount(String accountId);
}

abstract interface class ChatAttachmentAuthorizationFixture {
  Future<bool> prepareAttachment(
    ChatRuntimeAccount account, {
    required bool allowRefresh,
    String? expectedDeviceId,
  });
}

/// 只在测试中将合成业务事实交给同一真实运行时，收发、队列和围栏仍执行生产代码。 / Only when the synthetic business facts are handed over to the same real operation in the test, the sceiver, queue and fence still execute the production code.
class TestChatRuntime extends ChatRuntime {
  TestChatRuntime({
    ChatRuntimeFixture? host,
    super.store,
    super.preferences,
    super.stateStoreFactory,
    super.cryptoFactory,
    super.documentsDirectoryProvider,
    super.transportFactory,
    super.receiveOnly,
    super.appPushService,
    super.debugUseIndependentUserMutationGate,
  }) : fixture = host;

  final ChatRuntimeFixture? fixture;

  @override
  ChatPushService get push => fixture?.push ?? super.push;

  @override
  ChatMediaLimits get mediaLimits => fixture?.mediaLimits ?? super.mediaLimits;

  @override
  Future<bool> canSend(String userId) => fixture!.canSend(userId);

  @override
  Future<ChatRuntimeAccount?> currentAccount({String? expectedAccountId}) =>
      fixture!.currentAccount(expectedAccountId: expectedAccountId);

  @override
  Future<ChatAccess> requestChatAccess({
    required ChatRuntimeAccount account,
    required ChatDevice identity,
  }) => fixture!.requestChatAccess(account: account, identity: identity);

  @override
  Future<void> invalidateProductAccount(String accountId) =>
      fixture!.invalidateAccount(accountId);

  @override
  Future<bool> prepareAttachment(
    ChatRuntimeAccount account, {
    required bool allowRefresh,
    String? expectedDeviceId,
  }) {
    final source = fixture;
    if (source is ChatAttachmentAuthorizationFixture) {
      return (source as ChatAttachmentAuthorizationFixture).prepareAttachment(
        account,
        allowRefresh: allowRefresh,
        expectedDeviceId: expectedDeviceId,
      );
    }
    return Future.value(true);
  }
}
