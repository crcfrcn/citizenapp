// 协调聊天创建、会话与群详情导航。 / Coordinate chat creation, session and group details navigation.

part of '../chat.dart';

// 协调聊天创建、会话及群详情导航，复核原身份绑定快照。 / Coordinate chat creation, session and group details navigation, and review the original identity binding snapshot.

UserContactService _contactServiceFromContext(BuildContext context) =>
    _contactServiceFromContextOrNull(context) ?? (throw StateError('通讯录依赖不可用'));

UserContactService? _contactServiceFromContextOrNull(BuildContext context) {
  final accountSecurity = context.read<AccountSecurityService?>();
  final currentUserContext = context.read<CurrentUserContext?>();
  final sessionProvider = context.read<SquareSessionProvider?>();
  final runtime = context.read<CitizenSdk?>();
  if (accountSecurity == null ||
      currentUserContext == null ||
      sessionProvider == null ||
      runtime == null) {
    return null;
  }
  return context.read<UserContactService?>() ??
      UserContactService(
        accountSecurity: accountSecurity,
        currentUserContext: currentUserContext,
        sessionProvider: sessionProvider,
      );
}

/// 创建动作只携带原绑定快照；不是新的身份或权限缓存。 / The creation action only carries the original binding snapshot; it is not a new identity or permission cache.
typedef ChatOwner = ({
  String genesisHash,
  String cidNumber,
  String accountId,
  int bindRev,
});
ChatOwner? _chatOwner(CurrentUser? user) {
  final binding = user?.binding;
  return binding == null || binding.accountId != user!.accountId
      ? null
      : (
          genesisHash: binding.genesisHash,
          cidNumber: binding.cidNumber,
          accountId: binding.accountId,
          bindRev: binding.bindRev,
        );
}

({String cidNumber, String accountId}) _chatIdentity(CurrentUser? identity) {
  if (identity == null) return (cidNumber: '', accountId: '');
  if (identity.isRegistered) {
    return (cidNumber: identity.cidNumber, accountId: identity.accountId);
  }
  if (identity.isUnregistered) {
    return (cidNumber: '', accountId: identity.accountId);
  }
  throw const SquareApiException(
    '身份信息暂不可用，请在身份页刷新后重试',
    errorCode: 'identity_local_missing',
    stage: SquareApiStage.identity,
  );
}

Future<({String cidNumber, String accountId})> _resolveChatIdentity(
  CurrentUserContext currentUser,
) async => _chatIdentity(await currentUser.resolve());

Future<({String cidNumber, String accountId})?> _readChatEntryIdentity(
  BuildContext context, {
  ChatOwner? expectedOwner,
}) async {
  try {
    final revision = context.read<AccountSecurityService?>()?.revision;
    final generation = revision?.value;
    final user = await context.read<CurrentUserContext>().resolve();
    if (!context.mounted || revision?.value != generation) return null;
    if (expectedOwner != null && _chatOwner(user) != expectedOwner) return null;
    return _chatIdentity(user);
  } on Exception catch (error) {
    debugPrint(
      '[ChatTrace] direction=ui stage=identity code=${chatDiagnosticCode(error)}',
    );
    return null;
  }
}

/// 打开群聊详情；产品身份解析留在 CitizenApp，完整页面链路由 聊天路由组装。 / Open the group chat details; the product identity analysis is left in CitizenApp, and the full page chain routing chat routing assembly.
Future<void> openGroupChat(
  BuildContext context, {
  required String groupId,
  required String title,
  ChatDeleteConversationCallback? onDeleteConversation,
  ChatOwner? expectedOwner,
}) async {
  final identity = await _readChatEntryIdentity(
    context,
    expectedOwner: expectedOwner,
  );
  if (identity == null) return;
  final accountId = identity.accountId;
  final currentUserId = identity.cidNumber;
  if (!context.mounted) return;
  if (accountId.isEmpty || currentUserId.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            accountId.isEmpty
                ? Language.of(context).uiPleaseAddAWallet
                : Language.of(context).theDefaultAccountHas,
          ),
        ),
      );
    }
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => ChatConversationPage(
        runtime: context.read<ChatRuntime>(),
        sessionProvider: context.read<SquareSessionProvider?>(),

        currentUserId: currentUserId,
        accountId: accountId,
        conversationId: groupId,
        peerUserId: groupId,
        isGroup: true,
        title: title,
        onDeleteConversation: onDeleteConversation,
      ),
    ),
  );
}

Future<void> _loadChatBlocks(
  SquareApiClient? api,
  SquareSessionProvider? sessions,
  String cid,
  String account, {
  bool refresh = false,
}) async {
  if (api == null || sessions == null || cid.isEmpty) return;
  try {
    final session = await sessions.ensureContactSession();
    if (session?.cidNumber == cid && session?.accountId == account) {
      await api.blockedUsers(session!, refresh: refresh);
    }
  } on Object {
    // 本地聊天仍可读取，后续刷新重试；发送权限以服务端为准。 / The local chat can still be read, and the subsequent refresh and try again; the sending permission is subject to the server.
  }
}

/// 打开私聊详情；产品身份与自聊门禁留在 CitizenApp，消息链路由 聊天路由组装。 / Open the details of the private chat; the product identity and self-chat access control remain in CitizenApp, message chain routing chat routing assembly.
Future<void> openDirectChat(
  BuildContext context, {
  required String peerUserId,
  required String title,
  ChatOwner? expectedOwner,
}) async {
  final identity = await _readChatEntryIdentity(
    context,
    expectedOwner: expectedOwner,
  );
  if (identity == null) return;
  final accountId = identity.accountId;
  final currentUserId = identity.cidNumber;
  if (!context.mounted) return;
  if (accountId.isEmpty || currentUserId.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            accountId.isEmpty
                ? Language.of(context).addAWalletAccount
                : Language.of(context).theDefaultAccountHas,
          ),
        ),
      );
    }
    return;
  }
  if (peerUserId.trim() == currentUserId) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiCanTStartA)),
      );
    }
    return;
  }
  final api = context.read<SquareApiClient?>();
  if (!context.mounted) return;
  if (api?.isBlocked(currentUserId, peerUserId) == true) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Language.of(context).uiUnblockThisPersonIn)),
    );
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => ChatConversationPage(
        conversationId: ChatRuntime.directConversationId(
          currentUserId,
          peerUserId,
        ),
        runtime: context.read<ChatRuntime>(),
        sessionProvider: context.read<SquareSessionProvider?>(),

        currentUserId: currentUserId,
        accountId: accountId,
        peerUserId: peerUserId,
        title: title,
      ),
    ),
  );
}
