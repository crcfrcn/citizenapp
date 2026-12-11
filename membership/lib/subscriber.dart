part of 'membership.dart';

// 核验创作者价格并协调订阅、换档和取消交易。 / Verify the creator's price and coordinate subscription, file change and cancellation of transactions.

// 核对创作者当前档位和价格，协调订阅、换档或取消的单笔交易。 / Check the current gear and price of the creator, and coordinate the single transaction of subscription, gear change or cancellation.

class CreatorSubscribeException implements Exception {
  const CreatorSubscribeException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 订阅者侧编排：在他人主页订阅 / 取消订阅创作者会员。 / Subscriber-side arrangement: subscribe/unsubscribe to creator members on other people's homepages.
///
/// 用户只为订阅、取消和换档签名；首次扣款、真实公历到期时间与后续自动扣款由 / Users only sign for subscription, cancellation and file change; the first deduction, the real Gregorian expiration time and subsequent automatic deduction are
/// runtime 根据共识时间戳完成，CitizenApp 不提交续费或周期确认。 / Runtime is completed according to the consensus time stamp, and CitizenApp does not submit renewal or cycle confirmation.
class CreatorSubscribeService {
  CreatorSubscribeService({
    ChainDataService? chainData,
    CitizenSdk? wallet,
    CitizenSdk? chain,
    CitizenSdk? transactions,
    required MembershipResolver identityResolver,
    required MembershipSessionProvider sessionProvider,
    SubscriptionChain? subscriptionChain,
    CreatorApi? api,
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
  }) : _chainData =
           chainData ?? (chain == null ? null : ChainDataService.forSdk(chain)),
       _subscriptionChain =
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
       _session = sessionProvider,
       _api = api ?? CreatorApiHttp(),
       _getWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState'));
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;

  final ChainDataService? _chainData;
  final SubscriptionChain _subscriptionChain;

  final MembershipResolver _identityResolver;
  final MembershipSessionProvider _session;
  final CreatorApi _api;

  Future<CreatorView> fetchView(
    SquareSession session,
    String creatorCid,
  ) async {
    await _retryRegistrations(session);
    final source = _chainData;
    if (source == null) {
      throw const CreatorApiException('轻节点创作者读取不可用');
    }
    final data = await source.ensureCitizen(creatorCid, creator: true);
    await session.validateCurrent();
    if (data.accountId != session.accountId ||
        data.ownCid != session.cidNumber ||
        data.genesisHash != session.userIdentity.genesisHash) {
      throw const CreatorApiException('当前账户已变化');
    }
    final target = data.citizens[creatorCid]!,
        state = data.subscriptions[creatorCid];
    return CreatorView(
      plan: data.memberActive(creatorCid)
          ? creatorPlanFromChain(target.creatorTiers)
          : null,
      subscription: state == null
          ? null
          : CreatorSubscriptionState(
              tierId: state.plan.tierId!,
              billingPeriod: state.plan.billingPeriod!,
              subState: state.subState,
              paidUntil: state.paidUntil,
            ),
    );
  }

  /// 订阅创作者某档某周期（priceFen=该档该周期价，分）。 / Subscribe to a certain cycle of the creator (priceFen = the price of the file and the cycle, score).
  Future<void> subscribe({
    BuildContext? context,
    required String creatorCid,
    required String tierId,
    required String period,
    required int priceFen,
  }) async {
    final identity = await _requireIdentity();
    if (context != null && !context.mounted) {
      throw const CreatorSubscribeException('签名页已关闭');
    }
    final signer = await _requireSigningAccount(identity, context);
    final cid = identity.snapshot!.cidNumber;
    if (cid == creatorCid) {
      throw const CreatorSubscribeException('不能订阅自己');
    }
    try {
      final result = await _subscriptionChain.subscribeCreator(
        signerPublicKey: citizenAccountIdBytes(signer.accountId),
        creatorCid: creatorCid,
        tierId: tierId,
        billingPeriod: period,
        expectedPriceFen: BigInt.from(priceFen),
        externalSigning: (pending) => _showExternalSigning(context, pending),
      );
      await _register(
        cidNumber: cid,
        creatorCid: creatorCid,
        finalBlock: result.blockNumber,
      );
    } on Exception catch (e) {
      throw CreatorSubscribeException('订阅失败：$e');
    }
  }

  /// 取消对某创作者的订阅（撤销按月扣款授权）。 / Cancel the subscription of a creator (revoke the monthly deduction authorization).
  Future<void> cancel({
    BuildContext? context,
    required String creatorCid,
  }) async {
    final identity = await _requireIdentity();
    if (context != null && !context.mounted) {
      throw const CreatorSubscribeException('签名页已关闭');
    }
    final signer = await _requireSigningAccount(identity, context);
    try {
      await _subscriptionChain.cancelCreator(
        signerPublicKey: citizenAccountIdBytes(signer.accountId),
        creatorCid: creatorCid,
        externalSigning: (pending) => _showExternalSigning(context, pending),
      );
    } on Exception catch (e) {
      throw CreatorSubscribeException('取消失败：$e');
    }
  }

  /// 更换创作者档位或周期；同一换档业务只提交这一笔账户签名交易。 / Change the creator's gear or cycle; only submit this account signature transaction for the same gear change business.
  Future<void> changePlan({
    BuildContext? context,
    required String creatorCid,
    required String tierId,
    required String period,
    required int priceFen,
  }) async {
    final identity = await _requireIdentity();
    if (context != null && !context.mounted) {
      throw const CreatorSubscribeException('签名页已关闭');
    }
    final signer = await _requireSigningAccount(identity, context);
    final cid = identity.snapshot!.cidNumber;
    if (cid == creatorCid) {
      throw const CreatorSubscribeException('不能订阅自己');
    }
    try {
      await _subscriptionChain.changeCreatorPlan(
        signerPublicKey: citizenAccountIdBytes(signer.accountId),
        creatorCid: creatorCid,
        tierId: tierId,
        billingPeriod: period,
        expectedPriceFen: BigInt.from(priceFen),
        externalSigning: (pending) => _showExternalSigning(context, pending),
      );
    } on Exception catch (e) {
      throw CreatorSubscribeException('更换订阅失败：$e');
    }
  }

  Future<CitizenWalletStateAccount> _requireSigningAccount(
    MembershipIdentity identity,
    BuildContext? context,
  ) async {
    final wallet = await _getWalletState().result;
    if (context != null && !context.mounted) {
      throw const CreatorSubscribeException('签名页已关闭');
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

  /// 当前默认账户经 finalized 闭环验证后，才可成为创作者订阅交易签名者。 / The current default account can only become the creator's subscription transaction signer after finalized closed-loop verification.
  /// 登记目标归属永久 CID，账户只记录当时的签名与付款事实；自订阅拦截也按 / The registration target belongs to permanent CID, and the account only records the signature and payment facts at that time; self-subscription interception is also according to
  /// 不可换绑的 CID 比对。 / Non-replaceable CID comparison.
  Future<MembershipIdentity> _requireIdentity() async {
    final identity = await _identityResolver.resolve();
    if (identity == null || !identity.isRegistered) {
      throw const CreatorSubscribeException('请先注册并绑定公民 CID');
    }
    return identity;
  }

  final Set<String> _registered = {};
  Future<void> _register({
    required String cidNumber,
    required String creatorCid,
    required int finalBlock,
  }) async {
    final key = '$cidNumber:$creatorCid';
    if (_registered.contains(key)) {
      return;
    }
    await MembershipStorage.pendCreator(cidNumber, creatorCid, finalBlock);
    try {
      final s = await _session.ensureSession();
      if (s != null && s.cidNumber == cidNumber) {
        await _retryRegistrations(s);
      }
    } on Exception {
      /* 已上链，仅待下一次真实会话重试登记。 / It has been on the chain, just waiting for the next real session to retry to register. */
    }
  }

  final Map<SquareSession, Future<void>> _registrations = {};
  Future<void> _retryRegistrations(SquareSession session) {
    final pending = _registrations[session];
    if (pending != null) {
      return pending;
    }
    late final Future<void> work;
    work = _sendRegistrations(session).whenComplete(() {
      if (identical(_registrations[session], work)) {
        _registrations.remove(session);
      }
    });
    return _registrations[session] = work;
  }

  Future<void> _sendRegistrations(SquareSession s) async {
    try {
      await s.validateCurrent();
      final pending = await MembershipStorage.pendingCreators(s.cidNumber);
      for (final item in pending.entries) {
        await _api.registerSubscription(
          session: s,
          creatorCid: item.key,
          finalBlock: item.value,
        );
        await s.validateCurrent();
        await MembershipStorage.finishCreator(s.cidNumber, item.key);
        _registered.add('${s.cidNumber}:${item.key}');
      }
    } on Exception {
      /* 已上链动作不因云端不可用而重签；仅保留必要登记目标。 / The on-chain action will not be re-signed because the cloud is not available; only the necessary registration targets are retained. */
    }
  }
}
// 展示他人主页的创作者订阅交互。 / Creators who show other people's homepages subscribe to interaction.

// 在他人主页展示创作者订阅、取消和换档交互。 / Show the creator's subscription, cancellation and file change interaction on other people's homepages.

/// 广场他人主页的创作者订阅入口（订阅者侧）。 / The creator's subscription entrance (subscriber side) of the homepage of others in the square.
///
/// 有档才显示；订阅、取消、更换分别只提交一笔账户签名交易。档位、价格和当前订阅展示 / It is only displayed if there is a file; subscription, cancellation and replacement only submit one account signature transaction respectively. Gear, price and current subscription display
/// 统一由 citizen_chain 的最终块读模型提供。 / Unifiedly provided by the final block reading model of citizen_chain.
class CreatorSubscribeButton extends StatefulWidget {
  const CreatorSubscribeButton({
    super.key,
    required this.creatorCid,
    this.enabled = true,
    CreatorSubscribeService? service,
    MembershipSessionProvider? sessionProvider,
  }) : _service = service,
       _sessionProvider = sessionProvider;

  final String creatorCid;

  /// false=置灰不可点（以他人视角看自己时，订阅自己无意义）。 / False = put the gray without pointing (when looking at yourself from the perspective of others, it is meaningless to subscribe to yourself).
  final bool enabled;
  final CreatorSubscribeService? _service;
  final MembershipSessionProvider? _sessionProvider;

  @override
  State<CreatorSubscribeButton> createState() => _CreatorSubscribeButtonState();
}

class _CreatorSubscribeButtonState extends State<CreatorSubscribeButton> {
  ChainDataService? _chainData;
  VoidCallback? _unwatch;
  CreatorSubscribeService? _service;
  MembershipSessionProvider? _session;
  bool _dependenciesReady = false;

  bool _loading = true;
  bool _busy = false;
  CreatorPlan? _plan;
  CreatorSubscriptionState? _subscription;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) {
      return;
    }
    _chainData = context.read<ChainDataService?>();
    _unwatch = _chainData?.watchCreator(widget.creatorCid);
    _chainData?.addListener(_onChainData);
    final injectedService = widget._service;
    final injectedSession = widget._sessionProvider;
    if (injectedService != null && injectedSession != null) {
      _service = injectedService;
      _session = injectedSession;
      _dependenciesReady = true;
      _load();
      return;
    }
    final session =
        widget._sessionProvider ?? MembershipHost.current.session(context);
    final sdk = context.read<CitizenSdk?>();
    final identityResolver = MembershipHost.current.identity(context);
    _session = session;
    if (session == null ||
        (injectedService == null &&
            (sdk == null || identityResolver == null))) {
      // 独立 Widget/预览没有完整产品依赖时只隐藏远端订阅入口；正式 App 根始终 / Independent Widget/Preview only hides the remote subscription entrance when there is no complete product dependency; the official App root is always
      // 提供三项依赖，钱包、链和交易仍只来自同一个 CitizenSDK 实例。 / Three dependencies are provided. Wallet, chain and transaction still only come from the same CitizenSDK instance.
      _loading = false;
      _dependenciesReady = true;
      return;
    }
    final resolvedSdk = sdk!;
    final resolvedIdentity = identityResolver!;
    _service =
        injectedService ??
        CreatorSubscribeService(
          wallet: resolvedSdk,
          chain: resolvedSdk,
          transactions: resolvedSdk,
          identityResolver: resolvedIdentity,
          sessionProvider: session,
        );
    _dependenciesReady = true;
    _load();
  }

  void _onChainData() {
    final data = _chainData?.snapshot;
    if (!mounted ||
        data == null ||
        !data.citizens.containsKey(widget.creatorCid)) {
      return;
    }
    final target = data.citizens[widget.creatorCid]!,
        sub = data.subscriptions[widget.creatorCid];
    setState(() {
      _plan = data.memberActive(widget.creatorCid)
          ? creatorPlanFromChain(target.creatorTiers)
          : null;
      _subscription = sub == null
          ? null
          : CreatorSubscriptionState(
              tierId: sub.plan.tierId!,
              billingPeriod: sub.plan.billingPeriod!,
              subState: sub.subState,
              paidUntil: sub.paidUntil,
            );
      _loading = false;
    });
  }

  @override
  void dispose() {
    _unwatch?.call();
    _chainData?.removeListener(_onChainData);
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final sessionProvider = _session;
    final service = _service;
    if (sessionProvider == null || service == null) {
      if (mounted) {
        setState(() => _loading = false);
      }
      return;
    }
    try {
      final session = await sessionProvider.ensureSession();
      if (session == null) {
        if (mounted) {
          setState(() => _loading = false);
        }
        return;
      }
      final view = await service.fetchView(session, widget.creatorCid);
      if (!mounted) {
        return;
      }
      setState(() {
        _plan = view.plan;
        _subscription = view.subscription;
        _loading = false;
      });
    } on Exception {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 服务端只有在创作者平台会员有效时才返回档位；无档或读取失败一律隐藏。 / The server will only return to the gear when the member of the creator platform is valid; if there is no file or reading failure, it will be hidden.
    if (_loading || _plan == null || _plan!.tiers.isEmpty) {
      return const SizedBox.shrink();
    }
    final actionable =
        widget.enabled &&
        !_busy &&
        (_chainData == null || !_chainData!.isStale);
    final subscribed = _subscription?.subState == 'active';
    // 顶部操作栏只保留一个紧凑入口，并固定在通知图标左侧。是否已订阅只决定 / The top operation bar retains only one compact entrance and is fixed on the left side of the notification icon. Whether you have subscribed or not depends on
    // 点击后的操作面板，不能在主页头部展开成两个按钮或增加纵向高度。 / The operation panel after clicking cannot be expanded into two buttons or increase the vertical height at the head of the home page.
    return SizedBox(
      height: AppLayout.scaled(context, 34),
      child: OutlinedButton(
        onPressed: actionable
            ? (subscribed ? _openSubscribedActions : _openPicker)
            : null,
        style: OutlinedButton.styleFrom(
          minimumSize: Size(0, AppLayout.scaled(context, 34)),
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 12),
          ),
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Text(Language.of(context).uiSubscribe, maxLines: 1),
      ),
    );
  }

  /// 已订阅时把“更换会员档 / 取消订阅”收进二级操作面板，主页只显示单一订阅入口。 / When subscribed, "Change membership file / unsubscribe" is entered into the secondary operation panel, and only a single subscription entrance is displayed on the homepage.
  Future<void> _openSubscribedActions() async {
    final action = await showModalBottomSheet<_SubscribedAction>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.swap_horiz),
              title: Text(Language.of(sheetContext).uiChangeMembershipTier),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_SubscribedAction.changePlan),
            ),
            ListTile(
              leading: const Icon(
                Icons.cancel_outlined,
                color: AppTheme.danger,
              ),
              title: Text(
                Language.of(sheetContext).uiUnsubscribe,
                style: TextStyle(color: AppTheme.danger),
              ),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_SubscribedAction.cancel),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case _SubscribedAction.changePlan:
        await _openPicker();
      case _SubscribedAction.cancel:
        await _cancel();
    }
  }

  Future<void> _openPicker() async {
    // 未注册 CID:先于选档返回所属页的统一注册引导，不由动作直接弹面板； / Unregistered CID: Return to the unified registration guidance of the page to which the file is selected before selecting the file, and directly pop the panel without action;
    // 占号成功后订阅由用户重新发起。取消订阅无需此门(未注册者不可能有订阅)。 / After the account is successfully occupied, the subscription will be re-initiated by the user. This door is not required to unsubscribe (unregistered people can't have a subscription).
    if (!await MembershipHost.current.ensureRegistered(context)) {
      return;
    }
    if (!mounted) {
      return;
    }
    final selection = await showModalBottomSheet<_TierPeriodSelection>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _TierPeriodPicker(plan: _plan!),
    );
    if (selection == null || !mounted) {
      return;
    }
    final current = _subscription;
    final samePlan =
        current?.tierId == selection.tierId &&
        current?.billingPeriod == selection.period.key;
    final shouldChange =
        (current?.subState == 'active' || current?.subState == 'cancelled') &&
        !samePlan;
    final service = _service;
    if (service == null) {
      return;
    }
    await _run(
      () => shouldChange
          ? service.changePlan(
              context: context,
              creatorCid: widget.creatorCid,
              tierId: selection.tierId,
              period: selection.period.key,
              priceFen: selection.priceFen,
            )
          : service.subscribe(
              context: context,
              creatorCid: widget.creatorCid,
              tierId: selection.tierId,
              period: selection.period.key,
              priceFen: selection.priceFen,
            ),
    );
  }

  Future<void> _cancel() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiUnsubscribe),
        content: Text(Language.of(dialogContext).cancelThisSubscriptionThe),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(Language.of(dialogContext).uiThinkAgain),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: Text(Language.of(dialogContext).uiUnsubscribe),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final service = _service;
    if (service == null) {
      return;
    }
    await _run(
      () => service.cancel(context: context, creatorCid: widget.creatorCid),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) {
        return;
      }
      await _load();
    } on CreatorSubscribeException catch (e) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }
}

class _TierPeriodSelection {
  const _TierPeriodSelection(this.tierId, this.period, this.priceFen);
  final String tierId;
  final BillingPeriod period;
  final int priceFen;
}

enum _SubscribedAction { changePlan, cancel }

/// 选档 + 周期底部弹窗：列出每档可用的月/季/年选项，点选即返回。 / File selection + cycle bottom pop-up window: list the monthly/season/year options available for each file, and click to return.
class _TierPeriodPicker extends StatelessWidget {
  const _TierPeriodPicker({required this.plan});

  final CreatorPlan plan;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: AppLayout.scaled(context, 38),
                height: AppLayout.scaled(context, 4),
                decoration: BoxDecoration(
                  color: AppTheme.border,
                  borderRadius: BorderRadius.circular(AppLayout.scaledValue(4)),
                ),
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 14)),
            Text(
              Language.of(context).uiSelectMembershipProfileAnd,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 16),
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 4)),
            Text(
              Language.of(context).uiAfterSubscribingTheBlockchain,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12),
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 14)),
            for (final tier in plan.tiers) _tierBlock(context, tier),
          ],
        ),
      ),
    );
  }

  Widget _tierBlock(BuildContext context, CreatorTier tier) {
    final periods = BillingPeriod.values
        .where((period) => tier.hasPeriod(period))
        .toList();
    return Padding(
      padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tier.tierName.isEmpty
                ? Language.of(context).unnamedTier
                : tier.tierName,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 15),
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 8)),
          Wrap(
            spacing: AppLayout.scaled(context, 8),
            runSpacing: AppLayout.scaled(context, 8),
            children: periods.map((period) {
              final fen = tier.priceFenOf(period)!;
              return OutlinedButton(
                onPressed: () => Navigator.of(
                  context,
                ).pop(_TierPeriodSelection(tier.tierId, period, fen)),
                style: OutlinedButton.styleFrom(
                  minimumSize: Size(0, AppLayout.scaled(context, 40)),
                  padding: EdgeInsets.symmetric(
                    horizontal: AppLayout.scaled(context, 14),
                  ),
                ),
                child: Text(
                  Language.of(context).uiYuan958(
                    (period.label).toString(),
                    (formatFen(
                      BigInt.from(fen),
                      group: false,
                      trimZeros: true,
                    )).toString(),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}
