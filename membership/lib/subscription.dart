part of 'membership.dart';

/// 平台会员订阅编排：在「我的 → 会员」页订阅 / 取消平台会员（自由/民主/薪火）。 / Platform member subscription arrangement: subscribe / cancel platform membership on the "My → Member" page (freedom/democracy/fire).
///
/// 用户签名订阅、取消和换档；首次扣款、真实公历到期时间与后续自动扣款由 runtime / User signature subscription, cancellation and file change; the first deduction, the real Gregorian calendar expiration time and subsequent automatic deduction are by runtime
/// 根据共识时间戳完成。CitizenApp 不提交续费或周期确认。 / Complete according to the consensus time stamp. CitizenApp does not submit renewal or cycle confirmation.
class SubscriptionService {
  SubscriptionService({
    ChainDataService? chainData,
    CitizenSdk? wallet,
    CitizenSdk? chain,
    CitizenSdk? transactions,
    required MembershipResolver identityResolver,
    SubscriptionChain? subscriptionChain,
    MembershipClient? api,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<CitizenPreparedTransaction> Function(
      Uint8List sourceAccountId,
      Uint8List callData,
    )?
    prepareTransaction,
    Future<CitizenTransactionExecution> Function(String preparationId)?
    executePreparedTransaction,
    Future<void> Function(String executionId)?
    cancelPreparedTransactionExecution,
    Future<CitizenTransactionExecutionCompleted> Function(
      String executionId,
      String response,
    )?
    consumePreparedTransactionQrResponse,
  }) : _subscriptionChain =
           subscriptionChain ??
           SubscriptionChain(
             chain: chain,
             transactions: transactions,
             getFinalizedHead: getFinalizedHead,
             getStorageBatch: getStorageBatch,
             getStorage: getStorage,
             prepareTransaction: prepareTransaction,
             executePreparedTransaction: executePreparedTransaction,
             cancelPreparedTransactionExecution:
                 cancelPreparedTransactionExecution,
             consumePreparedTransactionQrResponse:
                 consumePreparedTransactionQrResponse,
           ),
       _identityResolver = identityResolver,
       _suppliedClient = api,
       _getWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState')) {
    if (chainData != null) {
      MembershipAccess._chainSource = chainData;
    }
  }
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;

  final SubscriptionChain _subscriptionChain;

  final MembershipResolver _identityResolver;
  final MembershipClient? _suppliedClient;
  late final MembershipClient _api =
      _suppliedClient ?? MembershipHost.current.client();

  Future<void> requireSquareAccess(SquareSession session) =>
      MembershipAccess.requireSquareSession(session);

  Future<SquareResourceAuthorization> authorizeResources(
    SquareSession session, {
    bool forceRefresh = false,
  }) => MembershipAccess._authorizeSession(
    session,
    client: _api,
    forceRefresh: forceRefresh,
  );

  /// 订阅平台会员某档（level=freedom/democracy/spark）。 / Subscribe to a certain file of platform members (level=freedom/democracy/spark).
  Future<void> subscribe(
    String level,
    int expectedPriceFen, {
    BuildContext? context,
    MembershipBinding? expectedBinding,
  }) async {
    final identity = await _requireIdentity(expectedBinding: expectedBinding);
    if (context != null && !context.mounted) {
      throw const SubscriptionException('签名页已关闭');
    }
    final signer = await _requireSigningAccount(identity, context);
    final cidNumber = identity.snapshot!.cidNumber;
    try {
      await _subscriptionChain.subscribePlatform(
        signerPublicKey: citizenAccountIdBytes(signer.accountId),
        level: level,
        expectedPriceFen: BigInt.from(expectedPriceFen),
        externalSigning: (pending) => _showExternalSigning(context, pending),
      );
      MembershipRevision.instance.notifyChanged(cidNumber);
      MembershipAccess.invalidateBusinessMembership(cidNumber);
    } on Exception catch (e) {
      throw SubscriptionException('订阅失败：$e');
    }
  }

  /// 取消平台会员（撤销按月扣款授权）。 / Cancel the platform membership (revoke the monthly deduction authorization).
  Future<void> cancel({
    BuildContext? context,
    MembershipBinding? expectedBinding,
  }) async {
    final identity = await _requireIdentity(expectedBinding: expectedBinding);
    if (context != null && !context.mounted) {
      throw const SubscriptionException('签名页已关闭');
    }
    final signer = await _requireSigningAccount(identity, context);
    final cidNumber = identity.snapshot!.cidNumber;
    try {
      await _subscriptionChain.cancelPlatform(
        signerPublicKey: citizenAccountIdBytes(signer.accountId),
        externalSigning: (pending) => _showExternalSigning(context, pending),
      );
      MembershipRevision.instance.notifyChanged(cidNumber);
      MembershipAccess.invalidateBusinessMembership(cidNumber);
    } on Exception catch (e) {
      throw SubscriptionException('取消失败：$e');
    }
  }

  /// 更换平台会员档。当前已付周期内仅登记待切换档位，具体生效时间由 runtime 决定。 / Change the platform membership file. Only the gear to be switched is registered in the current paid cycle, and the specific effective time is determined by runtime.
  Future<void> changePlan(
    String level,
    int expectedPriceFen, {
    BuildContext? context,
    MembershipBinding? expectedBinding,
  }) async {
    final identity = await _requireIdentity(expectedBinding: expectedBinding);
    if (context != null && !context.mounted) {
      throw const SubscriptionException('签名页已关闭');
    }
    final signer = await _requireSigningAccount(identity, context);
    final cidNumber = identity.snapshot!.cidNumber;
    try {
      await _subscriptionChain.changePlatformPlan(
        signerPublicKey: citizenAccountIdBytes(signer.accountId),
        level: level,
        expectedPriceFen: BigInt.from(expectedPriceFen),
        externalSigning: (pending) => _showExternalSigning(context, pending),
      );
      MembershipRevision.instance.notifyChanged(cidNumber);
      MembershipAccess.invalidateBusinessMembership(cidNumber);
    } on Exception catch (e) {
      throw SubscriptionException('更换订阅失败：$e');
    }
  }

  Future<CitizenWalletStateAccount> _requireSigningAccount(
    MembershipIdentity identity,
    BuildContext? context,
  ) async {
    final wallet = await _getWalletState().result;
    if (context != null && !context.mounted) {
      throw const SubscriptionException('签名页已关闭');
    }
    final signer = await MembershipHost.current.signer(
      identity,
      wallet,
      context,
    );
    await _identityResolver.assertCurrent(identity);
    return signer;
  }

  Future<String?> _showExternalSigning(
    BuildContext? context,
    CitizenTransactionExternalSigningPending pending,
  ) {
    if (context == null || !context.mounted) {
      return Future<String?>.value();
    }
    return showCitizenSdkQrResponse(
      context,
      request: pending.qrRequest,
      expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000),
    );
  }

  /// 当前默认账户经 finalized 闭环验证后，才可成为链上订阅交易签名者。 / The current default account can only become an on-chain subscription transaction signer after finalized closed-loop verification.
  Future<MembershipIdentity> _requireIdentity({
    MembershipBinding? expectedBinding,
  }) async {
    final identity = await _identityResolver.resolve();
    if (identity == null || !identity.isRegistered) {
      throw const SubscriptionException('请先注册并绑定公民 CID');
    }
    if (expectedBinding != null &&
        (identity.accountId != expectedBinding.accountId ||
            identity.snapshot?.cidNumber != expectedBinding.cidNumber ||
            identity.snapshot?.bindRev != expectedBinding.bindRev)) {
      throw const SubscriptionException('当前会员身份已变化，请重试');
    }
    return identity;
  }
}
