part of 'membership.dart';

// 管理创作者资格、档位方案、概览及登记关系读取。 / Manage the creator's qualification, file plan, overview and registration relationship reading.

// 发现云端登记订阅关系，连接创作者链状态及统计读取。 / Discover the registration subscription relationship in the cloud, connect the creator chain status and statistical reading.

/// 云端提供登记关系，轻节点提供同一最终块的订阅事实。会员包计算人数和月收入。
class CreatorOverview {
  const CreatorOverview({
    required this.subscriberCount,
    required this.monthlyIncomeFen,
    required this.blockNumber,
    required this.blockHash,
  });
  final int subscriberCount;
  final BigInt monthlyIncomeFen;
  final int blockNumber;
  final String blockHash;
  static final zero = CreatorOverview(
    subscriberCount: 0,
    monthlyIncomeFen: BigInt.zero,
    blockNumber: 0,
    blockHash: '',
  );
  Map<String, dynamic> toJson() => {
    'subscriber_count': subscriberCount,
    'monthly_income_fen': monthlyIncomeFen.toString(),
    'final_block': blockNumber,
    'final_hash': blockHash,
  };
  factory CreatorOverview.fromJson(Map<String, dynamic> value) {
    if (value['subscriber_count'] is! int ||
        value['monthly_income_fen'] is! String ||
        value['final_block'] is! int ||
        value['final_hash'] is! String) {
      throw const FormatException('轻节点统计快照无效');
    }
    return CreatorOverview(
      subscriberCount: value['subscriber_count'] as int,
      monthlyIncomeFen: BigInt.parse(value['monthly_income_fen'] as String),
      blockNumber: value['final_block'] as int,
      blockHash: value['final_hash'] as String,
    );
  }
}

// 定义创作者档位、可选周期及以分计价的链上方案。 / Define the creator's gear, optional cycle and on-chain schemes based on price.

/// 订阅周期；枚举值沿用既有链协议，不使用枚举序号。 / Subscription cycle; enumeration values follow the existing chain protocol, and do not use enumeration serial numbers.
enum BillingPeriod { monthly, quarterly, yearly }

extension BillingPeriodKey on BillingPeriod {
  String get key => name;
  String get label => switch (this) {
    BillingPeriod.monthly => '每月',
    BillingPeriod.quarterly => '每季',
    BillingPeriod.yearly => '每年',
  };
  static BillingPeriod? tryParse(String value) => switch (value) {
    'monthly' => BillingPeriod.monthly,
    'quarterly' => BillingPeriod.quarterly,
    'yearly' => BillingPeriod.yearly,
    _ => null,
  };
}

/// finalized档位；金额单位为分，未开通周期为null，不保存第二份周期价格表。 / Finalized gear; the amount unit is points, the unopened cycle is null, and the price list of the second cycle is not saved.
class CreatorTier {
  const CreatorTier({
    required this.tierId,
    required this.tierName,
    this.monthFen,
    this.quarterFen,
    this.yearFen,
  });
  final String tierId;
  final String tierName;
  final int? monthFen;
  final int? quarterFen;
  final int? yearFen;

  int? priceFenOf(BillingPeriod period) => switch (period) {
    BillingPeriod.monthly => monthFen,
    BillingPeriod.quarterly => quarterFen,
    BillingPeriod.yearly => yearFen,
  };
  bool hasPeriod(BillingPeriod period) => priceFenOf(period) != null;

  CreatorTier copyWith({String? tierName}) => CreatorTier(
    tierId: tierId,
    tierName: tierName ?? this.tierName,
    monthFen: monthFen,
    quarterFen: quarterFen,
    yearFen: yearFen,
  );
  Map<String, Object?> toJson() => {
    'tier_id': tierId,
    'tier_name': tierName,
    'month_fen': monthFen,
    'quarter_fen': quarterFen,
    'year_fen': yearFen,
  };
  factory CreatorTier.fromJson(Map<String, dynamic> json) {
    const fields = {
      'tier_id',
      'tier_name',
      'month_fen',
      'quarter_fen',
      'year_fen',
    };
    final tierId = json['tier_id'];
    final tierName = json['tier_name'];
    final prices = [json['month_fen'], json['quarter_fen'], json['year_fen']];
    if (json.length != fields.length ||
        json.keys.any((key) => !fields.contains(key)) ||
        tierId is! String ||
        tierId.isEmpty ||
        tierName is! String ||
        tierName.isEmpty ||
        !prices.any((price) => price != null) ||
        prices.any(
          (price) =>
              price != null &&
              (price is! int || price <= 0 || price > 9007199254740991),
        )) {
      throw const FormatException('创作者档位字段无效');
    }
    return CreatorTier(
      tierId: tierId,
      tierName: tierName,
      monthFen: json['month_fen'] as int?,
      quarterFen: json['quarter_fen'] as int?,
      yearFen: json['year_fen'] as int?,
    );
  }
}

/// 属主由请求会话、目标路径或本地自然键持有，档位对象不重复保存身份或占位时间。 / The master is held by the request session, the target path or the local natural key, and the gear object does not repeatedly save the identity or occupy the place time.
class CreatorPlan {
  const CreatorPlan({required this.tiers});
  final List<CreatorTier> tiers;
  static const int maxTiers = 10;
  bool get isEmpty => tiers.isEmpty;
  static CreatorPlan empty() => const CreatorPlan(tiers: []);
  Map<String, Object?> toJson() => {
    'tiers': tiers.map((tier) => tier.toJson()).toList(growable: false),
  };

  factory CreatorPlan.fromJson(Map<String, dynamic> json) {
    final rawTiers = json['tiers'];
    if (rawTiers is! List ||
        rawTiers.length > maxTiers ||
        rawTiers.any((item) => item is! Map<String, dynamic>)) {
      throw const FormatException('创作者档位列表无效');
    }
    final tiers = rawTiers
        .cast<Map<String, dynamic>>()
        .map(CreatorTier.fromJson)
        .toList(growable: false);
    if (tiers.map((tier) => tier.tierId).toSet().length != tiers.length) {
      throw const FormatException('创作者档位标识重复');
    }
    return CreatorPlan(tiers: List.unmodifiable(tiers));
  }
}

/// 将轻节点已核验的链上档位转换为页面模型；金额越界直接拒绝。 / Convert the on-chain gear that has been verified by the light node into a page model; the amount is directly rejected if it crosses the boundary.
CreatorPlan creatorPlanFromChain(List<ChainCreatorTier>? tiers) {
  if (tiers == null) {
    throw const FormatException('创作者档位尚未读取');
  }
  int? price(ChainCreatorTier t, String period) {
    final value = t.pricesFen[period];
    if (value == null) {
      return null;
    }
    if (value <= BigInt.zero || value > BigInt.from(9007199254740991)) {
      throw const FormatException('创作者价格越界');
    }
    return value.toInt();
  }

  return CreatorPlan(
    tiers: List.unmodifiable([
      for (final t in tiers)
        CreatorTier(
          tierId: t.tierId,
          tierName: t.tierName ?? t.tierId,
          monthFen: price(t, 'monthly'),
          quarterFen: price(t, 'quarterly'),
          yearFen: price(t, 'yearly'),
        ),
    ]),
  );
}

// 协调创作者资格、档位管理和概览读取，并按最终链事实确认。 / Coordinate the creator's qualification, gear management and overview reading, and confirm according to the final chain facts.

enum CreatorMembershipStatus { unresolved, inactive, active }

/// 页面投影；会员、档位及统计分别就绪，链上事实仍来自统一读模型。 / Page projection; members, gears and statistics are ready respectively, and the facts on the chain still come from the unified reading model.
class CreatorPageData {
  const CreatorPageData({
    this.membershipStatus = CreatorMembershipStatus.unresolved,
    this.memberLevel,
    this.plan,
    this.overview,
  });

  final CreatorMembershipStatus membershipStatus;
  final String? memberLevel;
  final CreatorPlan? plan;
  final CreatorOverview? overview;
}

class CreatorException implements Exception {
  const CreatorException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 按链上时间计入有效订阅，以整数分按周期折算月收入。
Future<({int subscribers, BigInt monthly, CitizenBlockRef block})>
summarizeCreatorSubscriptions(
  Future<CitizenBlockRef> Function(
    void Function(int chainNowMs, ChainSubscriptionState? state) onSubscription,
  )
  read,
) async {
  var count = 0;
  var monthly = BigInt.zero;
  final block = await read((now, value) {
    if (value == null || !value.isEffectiveAt(now)) {
      return;
    }
    if (value.plan.kind != 'creator') {
      throw const FormatException('统计订阅用途错误');
    }
    final months = switch (value.plan.billingPeriod) {
      'monthly' => 1,
      'quarterly' => 3,
      'yearly' => 12,
      _ => throw const FormatException('统计周期无效'),
    };
    count++;
    monthly += value.priceFen ~/ BigInt.from(months);
  });
  return (subscribers: count, monthly: monthly, block: block);
}

/// 创作者管理编排：当前有效的平台会员可创建档位、读取概览并收取订阅款。 / Creator management arrangement: Currently valid platform members can create files, read overviews and collect subscriptions.
///
/// - 保存档位只签一次 `set_creator_plans` 链上交易；名称与价格均由 finalized 链状态确认。 / - Save the file and sign the `set_creator_plans` on-chain transaction only once; the name and price are confirmed by the finalized chain status.
class CreatorService {
  CreatorService({
    ChainDataService? chainData,
    CitizenSdk? wallet,
    CitizenSdk? chain,
    CitizenSdk? transactions,
    required MembershipResolver identityResolver,
    required MembershipSessionProvider sessionProvider,
    CreatorApi? api,
    SubscriptionChain? subscriptionChain,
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
       _api = api ?? CreatorApiHttp(),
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
       _getWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState'));
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;

  final ChainDataService? _chainData;
  final CreatorApi _api;
  final SubscriptionChain _subscriptionChain;

  final MembershipResolver _identityResolver;
  final MembershipSessionProvider _session;
  final Map<SquareSession, Future<CreatorPageData>> _loads = {};

  /// 主动刷新取得登记CID集合；档位和统计由统一轻节点读模型提供。 / Actively refresh to obtain the registered CID collection; gears and statistics are provided by the unified light node reading model.
  ///
  /// 页面首帧不等待本方法；[expectedCidNumber] 防止旧会话结果写入新身份页面。 / The first frame of the page does not wait for this method; [expectedCidNumber] prevents the old session results from being written to the new identity page.
  Future<CreatorPageData> load({String? expectedCidNumber}) async {
    final resolution = await _session.resolveSession();
    final session = resolution.session;
    if (session == null) {
      throw CreatorException(resolution.message);
    }
    final expected = expectedCidNumber?.trim() ?? '';
    if (expected.isNotEmpty && session.cidNumber != expected) {
      throw const CreatorException('当前会话与创作者身份不一致，请稍后重试');
    }

    final pending = _loads[session];
    if (pending != null) {
      return pending;
    }
    final task = _loadSession(session);
    _loads[session] = task;
    try {
      return await task;
    } on CreatorException {
      rethrow;
    } on Object {
      throw const CreatorException('创作者刷新失败，已保留本地内容');
    } finally {
      if (identical(_loads[session], task)) {
        _loads.remove(session);
      }
    }
  }

  Future<CreatorPageData> _loadSession(SquareSession session) async {
    await session.validateCurrent();
    final source = _chainData;
    if (source == null) {
      throw const CreatorException('轻节点统计尚未就绪');
    }
    final cached = source.snapshot;
    if (cached == null ||
        cached.genesisHash != session.userIdentity.genesisHash ||
        cached.accountId != session.accountId ||
        cached.ownCid != session.cidNumber ||
        cached.own?.identity?.bindRev == null) {
      throw const CreatorException('轻节点身份尚未就绪');
    }
    final data = await source.ensureOwnCreator(
      genesisHash: cached.genesisHash,
      accountId: session.accountId,
      cidNumber: session.cidNumber,
      bindRev: cached.own!.identity!.bindRev,
    );
    if (data.accountId != session.accountId ||
        data.ownCid != session.cidNumber ||
        data.genesisHash != session.userIdentity.genesisHash) {
      throw const CreatorException('统计身份已变化');
    }
    if (!data.memberActive(session.cidNumber)) {
      return CreatorPageData(
        membershipStatus: CreatorMembershipStatus.inactive,
        plan: creatorPlanFromChain(data.own!.creatorTiers),
      );
    }
    final ids = <String>{};
    String? cursor;
    final cursors = <String>{};
    do {
      final page = await _api.fetchSubscribers(session, cursor: cursor);
      await session.validateCurrent();
      ids.addAll(page.cidNumbers);
      cursor = page.nextCursor;
      if (cursor != null && !cursors.add(cursor)) {
        throw const CreatorException('登记分页循环');
      }
    } while (cursor != null);
    final summary = await summarizeCreatorSubscriptions(
      (onSubscription) => source.readCreatorSubscriptions(
        session.cidNumber,
        ids,
        onSubscription: onSubscription,
      ),
    );
    await session.validateCurrent();
    final overview = CreatorOverview(
      subscriberCount: summary.subscribers,
      monthlyIncomeFen: summary.monthly,
      blockNumber: summary.block.number.toInt(),
      blockHash: summary.block.hash,
    );
    await MembershipStorage.saveSummary(
      session.cidNumber,
      overview.toJson(),
      () => session.isUsable,
    );
    return CreatorPageData(
      membershipStatus: CreatorMembershipStatus.active,
      memberLevel: data.memberLevel(session.cidNumber),
      plan: creatorPlanFromChain(data.own!.creatorTiers),
      overview: overview,
    );
  }

  Future<CreatorOverview?> cachedOverview(String cid) async {
    final value = await MembershipStorage.readSummary(cid);
    return value == null ? null : CreatorOverview.fromJson(value);
  }

  /// 覆盖式保存档位：一次链上签名原子写入名称与价格，等待轻节点确认 finalized。 / Replace tiers by atomically writing names and prices with one on-chain signature, then wait for the light client to confirm finalization.
  Future<CreatorPlan> saveTiers(
    List<CreatorTier> tiers, {
    BuildContext? context,
  }) async {
    if (tiers.length > CreatorPlan.maxTiers) {
      throw const CreatorException('最多 ${CreatorPlan.maxTiers} 个会员档');
    }
    final identity = await _requireIdentity();
    if (context != null && !context.mounted) {
      throw const CreatorException('签名页已关闭');
    }
    final signer = await _requireSigningAccount(identity, context);
    try {
      final data = await _chainData?.refresh();
      if (data == null ||
          _chainData!.isStale ||
          data.accountId != identity.accountId ||
          data.ownCid != identity.snapshot!.cidNumber ||
          data.own?.identity?.bindRev != identity.snapshot!.bindRev) {
        throw const CreatorException('轻节点会员状态尚未核验');
      }
      if (!data.memberActive(data.ownCid!)) {
        throw const CreatorException('需要当前有效的平台会员才能设置创作者会员档');
      }
      await _subscriptionChain.setCreatorPlans(
        signerPublicKey: citizenAccountIdBytes(signer.accountId),
        tiers: tiers
            .map(
              (tier) => CreatorTierInput(
                tierId: tier.tierId,
                tierName: tier.tierName,
                pricesFen: BillingPeriod.values
                    .where(tier.hasPeriod)
                    .map(
                      (period) => CreatorPeriodPriceInput(
                        billingPeriod: period.key,
                        priceFen: BigInt.from(tier.priceFenOf(period)!),
                      ),
                    )
                    .toList(growable: false),
              ),
            )
            .toList(growable: false),
        externalSigning: (pending) => _showExternalSigning(context, pending),
      );
      return CreatorPlan(tiers: tiers);
    } on CreatorApiException catch (e) {
      throw CreatorException(e.message);
    } on Exception catch (e) {
      throw CreatorException('保存失败：$e');
    }
  }

  /// 只改现有档位名称：当前 CID 控制账户签名，价格、授权、续费与扣款完全不变。 / Only change the existing file name: the current CID control account signature, and the price, authorization, renewal and deduction are completely unchanged.
  Future<CreatorPlan> updateTierName({
    BuildContext? context,
    required List<CreatorTier> currentTiers,
    required String tierId,
    required String tierName,
  }) async {
    final identity = await _requireIdentity();
    if (context != null && !context.mounted) {
      throw const CreatorException('签名页已关闭');
    }
    final signer = await _requireSigningAccount(identity, context);
    final index = currentTiers.indexWhere((tier) => tier.tierId == tierId);
    if (index < 0) {
      throw const CreatorException('要改名的会员档不存在');
    }
    try {
      await _subscriptionChain.updateCreatorTierName(
        signerPublicKey: citizenAccountIdBytes(signer.accountId),
        tierId: tierId,
        tierName: tierName,
        externalSigning: (pending) => _showExternalSigning(context, pending),
      );
      final localTiers = List<CreatorTier>.from(currentTiers);
      localTiers[index] = localTiers[index].copyWith(tierName: tierName);
      final localPlan = CreatorPlan(tiers: List.unmodifiable(localTiers));
      return localPlan;
    } on Exception catch (e) {
      throw CreatorException('改名失败：$e');
    }
  }

  /// 当前默认账户经 finalized 闭环验证后，才可签名 `set_creator_plans` 链上 / The current default account can only be signed on the `set_creator_plans` chain after finalized closed-loop verification.
  /// 交易的唯一签名者。档位归属永久 CID，账户只记录签名事实。 / The only signatory of the transaction. The file belongs to the permanent CID, and the account only records the signature facts.
  Future<MembershipIdentity> _requireIdentity() async {
    final identity = await _identityResolver.resolve();
    if (identity == null || !identity.isRegistered) {
      throw const CreatorException('请先注册并绑定公民 CID');
    }
    return identity;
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

  Future<CitizenWalletStateAccount> _requireSigningAccount(
    MembershipIdentity identity,
    BuildContext? context,
  ) async {
    final wallet = await _getWalletState().result;
    if (context != null && !context.mounted) {
      throw const CreatorException('签名页已关闭');
    }
    final signer = await MembershipHost.current.signer(
      identity,
      wallet,
      context,
    );
    await _identityResolver.assertCurrent(identity);
    return signer;
  }
}
// 展示创作者管理页、概览、档位卡片及编辑弹窗。 / Display the creator's management page, overview, gear card and editing pop-up window.

// 展示当前创作者会员、档位及统计，并复用按身份隔离的链缓存。 / Display the current creator members, files and statistics, and reuse the chain cache isolated by identity.

/// 「我的 → 创作者」：会员、档位与统计分别就绪，共用按身份隔离的链缓存。 / "My → Creator": Members, files and statistics are ready respectively, and the chain cache isolated by identity is shared.
class CreatorPage extends StatefulWidget {
  const CreatorPage({
    super.key,
    CreatorService? service,
    this.currentUserContext,
  }) : _service = service;

  final CreatorService? _service;
  final MembershipUserContext? currentUserContext;

  @override
  State<CreatorPage> createState() => _CreatorPageState();
}

class _CreatorPageState extends State<CreatorPage> {
  late final CreatorService _service;
  ChainDataService? _chainData;
  ValueListenable<int>? _accountSecurity;
  MembershipUserContext? _currentUser;
  MembershipBinding? _binding;
  bool _dependenciesReady = false;
  CreatorPageData _data = const CreatorPageData();
  bool _businessReady = false;
  bool _unregistered = false;
  bool _refreshing = false;
  String? _error;
  String? _chainError;
  String _cidNumber = '';
  int _loadGeneration = 0;
  int _refreshGeneration = 0;

  bool get _canManage =>
      _businessReady &&
      _matches(_chainData?.snapshot) &&
      _chainData?.isStale == false &&
      _data.membershipStatus == CreatorMembershipStatus.active &&
      _data.plan != null;

  @override
  void initState() {
    super.initState();
    MembershipRevision.instance.listenable.addListener(_onMembershipChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _chainData = context.read<ChainDataService?>();
    _chainData?.addListener(_onChainData);
    _currentUser =
        widget.currentUserContext ?? MembershipHost.current.user(context);
    _accountSecurity = MembershipHost.current.revision(context);
    _accountSecurity?.addListener(_onIdentityChanged);
    _service =
        widget._service ??
        CreatorService(
          chainData: _chainData,
          wallet: context.read<CitizenSdk>(),
          chain: context.read<CitizenSdk>(),
          transactions: context.read<CitizenSdk>(),
          identityResolver: MembershipHost.current.identity(context)!,
          sessionProvider: MembershipHost.current.session(context)!,
        );
    _dependenciesReady = true;
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _chainData?.removeListener(_onChainData);
    _accountSecurity?.removeListener(_onIdentityChanged);
    MembershipRevision.instance.listenable.removeListener(_onMembershipChanged);
    super.dispose();
  }

  void _onIdentityChanged() => unawaited(_bootstrap());

  bool _matches(ChainDataSnapshot? snapshot) {
    final binding = _binding;
    return binding != null &&
        snapshot?.genesisHash == binding.genesisHash &&
        snapshot?.accountId == binding.accountId &&
        snapshot?.ownCid == binding.cidNumber &&
        snapshot?.own?.identity?.bindRev == binding.bindRev;
  }

  void _onChainData() {
    if (!mounted || !_businessReady) return;
    final snapshot = _chainData?.snapshot;
    final matches = _matches(snapshot);
    final ready = matches && _chainData?.isStale == false;
    setState(() {
      _data = CreatorPageData(
        membershipStatus: !ready
            ? CreatorMembershipStatus.unresolved
            : snapshot!.memberActive(_cidNumber)
            ? CreatorMembershipStatus.active
            : CreatorMembershipStatus.inactive,
        memberLevel: ready ? snapshot!.memberLevel(_cidNumber) : null,
        plan: matches && snapshot!.own?.creatorTiers != null
            ? creatorPlanFromChain(snapshot.own!.creatorTiers)
            : null,
        overview: matches ? _data.overview : null,
      );
      if (ready && _data.plan != null) _chainError = null;
      if (_chainData?.error != null) _chainError = '会员状态暂不可用，请重试';
    });
  }

  void _onMembershipChanged() {
    final event = MembershipRevision.instance.listenable.value;
    if (mounted && _businessReady && event?.cidNumber == _cidNumber) {
      // 广播只重读统一缓存；最终区块同步负责推进会员事实。 / The broadcast only re-reads the unified cache; the final block synchronization is responsible for promoting the member facts.
      _onChainData();
    }
  }

  Future<void> _restoreOverview(int generation) async {
    final cid = _cidNumber;
    final binding = _binding;
    final refreshGeneration = _refreshGeneration;
    try {
      final overview = await _service.cachedOverview(cid);
      if (!mounted ||
          generation != _loadGeneration ||
          refreshGeneration != _refreshGeneration ||
          binding != _binding ||
          cid != _cidNumber ||
          overview == null) {
        return;
      }
      setState(
        () => _data = CreatorPageData(
          membershipStatus: _data.membershipStatus,
          memberLevel: _data.memberLevel,
          plan: _data.plan,
          overview: overview,
        ),
      );
    } on Object {
      // 统计缓存故障不影响订阅和档位。 / Statistical cache failure does not affect subscriptions and gears.
    }
  }

  Future<void> _prepareChain(int generation) async {
    final source = _chainData;
    final binding = _binding;
    if (source == null || binding == null) return;
    try {
      await source.ensureOwnCreator(
        genesisHash: binding.genesisHash,
        accountId: binding.accountId,
        cidNumber: binding.cidNumber,
        bindRev: binding.bindRev,
      );
      if (!mounted || generation != _loadGeneration) return;
      _onChainData();
    } on Object {
      if (!mounted || generation != _loadGeneration) return;
      _onChainData();
      setState(() => _chainError = '会员状态暂不可用，请重试');
    }
  }

  Future<void> _bootstrap() async {
    final generation = ++_loadGeneration;
    ++_refreshGeneration;
    setState(() {
      _businessReady = false;
      _unregistered = false;
      _binding = null;
      _data = const CreatorPageData();
      _refreshing = false;
      _error = null;
      _chainError = null;
    });
    try {
      final decision = await MembershipHost.current.resolveCid(context);
      final current = await _currentUser?.resolve();
      if (!mounted || generation != _loadGeneration) return;
      if (decision.unregistered) {
        setState(() => _unregistered = true);
        return;
      }
      final cid = decision.cidNumber?.trim() ?? '';
      final binding = current?.binding;
      if (!decision.ready ||
          cid.isEmpty ||
          (_chainData != null &&
              (binding == null ||
                  binding.cidNumber != cid ||
                  binding.accountId != current?.accountId))) {
        setState(() => _error = '暂时无法核实身份CID号，请重试');
        return;
      }
      setState(() {
        _businessReady = true;
        _cidNumber = cid;
        _binding = binding;
      });
      _onChainData();
      await Future.wait([
        _prepareChain(generation),
        _restoreOverview(generation),
      ]);
    } on Object {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _error = '暂时无法核实身份CID号，请重试');
    }
  }

  Future<void> _refresh() async {
    if (!_businessReady || _refreshing) return;
    final owner = ++_refreshGeneration;
    final generation = _loadGeneration;
    final binding = _binding;
    final cid = _cidNumber;
    setState(() => _refreshing = true);
    try {
      await _prepareChain(generation);
      if (!mounted ||
          generation != _loadGeneration ||
          owner != _refreshGeneration ||
          _data.membershipStatus != CreatorMembershipStatus.active) {
        return;
      }
      final result = await _service.load(expectedCidNumber: cid);
      if (!mounted ||
          owner != _refreshGeneration ||
          generation != _loadGeneration ||
          binding != _binding ||
          !_matches(_chainData?.snapshot)) {
        return;
      }
      _onChainData();
      setState(() {
        _data = CreatorPageData(
          membershipStatus: _data.membershipStatus,
          memberLevel: _data.memberLevel,
          plan: _data.plan,
          overview: result.overview ?? _data.overview,
        );
        _error = null;
      });
    } on Object {
      if (mounted &&
          owner == _refreshGeneration &&
          generation == _loadGeneration) {
        setState(() => _error = '统计暂不可用，请重试');
      }
    } finally {
      if (mounted && owner == _refreshGeneration) {
        setState(() => _refreshing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(Language.of(context).uiCreator930),
      actions: [
        if (_data.membershipStatus == CreatorMembershipStatus.active)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(
              child: MembershipHost.current.badge(
                key: const ValueKey('creator-membership-badge'),
                level: _data.memberLevel,
                tooltip: membershipTierName(_data.memberLevel) ?? '会员',
                cidNumber: _cidNumber,
                cidLevel: _chainData?.snapshot?.identityBadgeLevel(_cidNumber),
              ),
            ),
          )
        else
          TextButton(
            key: const ValueKey('creator-subscribe'),
            style: TextButton.styleFrom(foregroundColor: AppTheme.success),
            onPressed:
                _businessReady &&
                    _data.membershipStatus == CreatorMembershipStatus.inactive
                ? _openMembership
                : null,
            child: Text(Language.of(context).uiSubscribe),
          ),
      ],
    ),
    body: _body(),
  );

  Widget _body() {
    if (_unregistered) {
      return MembershipHost.current.registration(
        description: '注册后即可开通创作者会员。',
        onRegistered: () => unawaited(_bootstrap()),
      );
    }
    if (!_businessReady) {
      if (_error == null) return const SizedBox.expand();
      return Padding(
        padding: const EdgeInsets.all(16),
        child: _inlineError(_error!),
      );
    }
    return _activeView(
      _data.plan ?? CreatorPlan.empty(),
      _data.overview ?? CreatorOverview.zero,
      tiersReady: _data.plan != null,
      overviewResolved: _data.overview != null,
      canManage: _canManage,
    );
  }

  Widget _activeView(
    CreatorPlan plan,
    CreatorOverview overview, {
    required bool tiersReady,
    required bool overviewResolved,
    required bool canManage,
  }) {
    final atMax = plan.tiers.length >= CreatorPlan.maxTiers;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          CreatorOverviewCard(
            overview: overview,
            resolved: overviewResolved,
            membershipActive:
                _data.membershipStatus == CreatorMembershipStatus.active,
          ),
          if (_chainError != null || _error != null) ...[
            SizedBox(height: AppLayout.scaledValue(12)),
            _inlineError(_chainError ?? _error!),
          ],
          SizedBox(height: AppLayout.scaledValue(16)),
          if (plan.tiers.isEmpty)
            _emptyTiers(resolved: tiersReady, canManage: canManage)
          else ...[
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaledValue(2),
              ),
              child: Row(
                children: [
                  Text(
                    Language.of(context).uiMyMemberProfile,
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(14),
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${plan.tiers.length} / ${CreatorPlan.maxTiers}',
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(12),
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            for (final tier in plan.tiers) ...[
              CreatorTierCard(
                tier: tier,
                onEdit: canManage ? () => _openEdit(tier) : null,
              ),
              SizedBox(height: AppLayout.scaledValue(12)),
            ],
            _addTierButton(atMax, enabled: canManage),
          ],
          SizedBox(height: AppLayout.scaledValue(16)),
          _subscribersEntry(
            overview.subscriberCount,
            resolved: overviewResolved,
            enabled: canManage && overviewResolved,
          ),
          SizedBox(height: AppLayout.scaledValue(14)),
          Center(
            child: Text(
              Language.of(context).pricesAreInCitizencoin,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(11),
                color: AppTheme.textTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyTiers({required bool resolved, required bool canManage}) {
    return Container(
      decoration: AppTheme.cardDecoration(),
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(16),
        vertical: AppLayout.scaledValue(24),
      ),
      child: Column(
        children: [
          Container(
            width: AppLayout.scaledValue(52),
            height: AppLayout.scaledValue(52),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppTheme.primary.withAlpha(24),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            ),
            child: Icon(
              Icons.storefront_outlined,
              size: AppLayout.scaledValue(26),
              color: AppTheme.primary,
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(12)),
          Text(
            resolved
                ? Language.of(context).noMembershipTiersYet
                : Language.of(context).membershipTiers,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(15),
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(6)),
          Text(
            resolved
                ? Language.of(context).createYourFirstMembership
                : Language.of(context).createAndManageYour,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              height: 1.5,
              color: AppTheme.textSecondary,
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          FilledButton.icon(
            onPressed: canManage ? () => _openEdit(null) : null,
            icon: Icon(Icons.add, size: AppLayout.scaledValue(19)),
            label: Text(Language.of(context).uiCreateMembershipProfile),
          ),
        ],
      ),
    );
  }

  Widget _addTierButton(bool atMax, {required bool enabled}) {
    return InkWell(
      onTap: !enabled || atMax ? null : () => _openEdit(null),
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      child: Container(
        padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(12)),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          border: Border.all(
            color: !enabled || atMax ? AppTheme.border : AppTheme.primary,
            width: 1.5,
            style: BorderStyle.solid,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.add,
              size: AppLayout.scaledValue(18),
              color: !enabled || atMax
                  ? AppTheme.textTertiary
                  : AppTheme.primary,
            ),
            SizedBox(width: AppLayout.scaledValue(6)),
            Text(
              atMax
                  ? Language.of(
                      context,
                    ).youHaveReachedThe((CreatorPlan.maxTiers).toString())
                  : Language.of(context).addAMembershipTier,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                fontWeight: FontWeight.w600,
                color: !enabled || atMax
                    ? AppTheme.textTertiary
                    : AppTheme.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _subscribersEntry(
    int count, {
    required bool resolved,
    required bool enabled,
  }) {
    return InkWell(
      onTap: enabled
          ? () => ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(Language.of(context).uiSubscriberDetailsWillBe),
              ),
            )
          : null,
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      child: Container(
        decoration: AppTheme.cardDecoration(),
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(14),
          vertical: AppLayout.scaledValue(13),
        ),
        child: Row(
          children: [
            Container(
              width: AppLayout.scaledValue(30),
              height: AppLayout.scaledValue(30),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppTheme.info.withAlpha(24),
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              ),
              child: Icon(
                Icons.group_outlined,
                size: AppLayout.scaledValue(17),
                color: AppTheme.info,
              ),
            ),
            SizedBox(width: AppLayout.scaledValue(10)),
            Expanded(
              child: Text(
                Language.of(context).uiWhoSubscribedToMe,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(14),
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
            Text(
              resolved ? Language.of(context).people((count).toString()) : '--',
              style: TextStyle(
                fontSize: AppLayout.scaledValue(13),
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(width: AppLayout.scaledValue(4)),
            Icon(
              Icons.chevron_right,
              size: AppLayout.scaledValue(20),
              color: AppTheme.textTertiary,
            ),
          ],
        ),
      ),
    );
  }

  Widget _inlineError(String message) {
    return Container(
      decoration: AppTheme.cardDecoration(),
      padding: EdgeInsets.all(AppLayout.scaledValue(14)),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: AppTheme.textTertiary),
          SizedBox(width: AppLayout.scaledValue(10)),
          Expanded(
            child: Text(
              identityCidUiText(message),
              style: TextStyle(
                fontSize: AppLayout.scaledValue(13),
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          OutlinedButton(
            onPressed: _refreshing
                ? null
                : () => _businessReady ? _refresh() : _bootstrap(),
            child: Text(Language.of(context).retry),
          ),
        ],
      ),
    );
  }

  Future<void> _openEdit(CreatorTier? tier) async {
    _onChainData();
    if (!_canManage) return;
    final generation = _loadGeneration;
    final binding = _binding;
    final plan = await showModalBottomSheet<CreatorPlan>(
      context: context,
      isScrollControlled: true,
      builder: (_) => CreatorPlanEditSheet(
        service: _service,
        currentTiers: _data.plan!.tiers,
        editing: tier,
      ),
    );
    if (plan == null ||
        !mounted ||
        generation != _loadGeneration ||
        binding != _binding) {
      return;
    }
    // 保存结果不另造会员或档位真源；由共享最终块缓存推进页面。 / Save the result without creating a separate member or gear source; the page is cached by the shared final block.
    await _prepareChain(generation);
  }

  Future<void> _openMembership() async {
    _onChainData();
    if (!_businessReady ||
        _data.membershipStatus != CreatorMembershipStatus.inactive) {
      return;
    }
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const MembershipPage()));
    if (mounted) _onChainData();
  }
}

// 展示创作者有效订阅人数及预计月收入和估算提示。 / Display the number of valid subscribers of the creator and the expected monthly income and estimated tips.

/// 创作者概览卡：订阅人数 + 预计月收入（金色锚点）+ 预计提示。 / Creator overview card: number of subscribers + expected monthly income (golden anchor) + expected tips.
class CreatorOverviewCard extends StatelessWidget {
  const CreatorOverviewCard({
    super.key,
    required this.overview,
    this.resolved = true,
    this.membershipActive = false,
  });

  final CreatorOverview overview;

  /// false 表示尚未取得本地展示快照；只展示中性结构，不出现等待或同步文案。 / False means that the local display snapshot has not been obtained; only the neutral structure is displayed, and there is no waiting or synchronous copy.
  final bool resolved;
  final bool membershipActive;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
      padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: AppLayout.scaled(context, 26),
                height: AppLayout.scaled(context, 26),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppTheme.primary.withAlpha(24),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                ),
                child: Icon(
                  Icons.storefront_outlined,
                  size: AppLayout.scaled(context, 16),
                  color: AppTheme.primary,
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 8)),
              Text(
                Language.of(context).uiMyCreatorMembership,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 14),
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
              const Spacer(),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 8),
                  vertical: AppLayout.scaled(context, 2),
                ),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withAlpha(24),
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(20),
                  ),
                ),
                child: Text(
                  membershipActive
                      ? Language.of(context).active
                      : Language.of(context).uiCreator930,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 11),
                    color: AppTheme.primary,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          Row(
            children: [
              Expanded(
                child: _stat(
                  '已登记订阅人数',
                  resolved ? overview.subscriberCount.toString() : '--',
                  AppTheme.primary,
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 12)),
              Expanded(
                child: _stat(
                  '预计月收入',
                  resolved
                      ? '${formatFen(overview.monthlyIncomeFen, group: false, trimZeros: true)} 元'
                      : '--',
                  AppTheme.gold,
                ),
              ),
            ],
          ),
          SizedBox(height: AppLayout.scaled(context, 10)),
          Text(
            Language.of(context).uiEstimatedBasedOnFinal,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 11),
              color: AppTheme.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(String label, String value, Color valueColor) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(12),
        vertical: AppLayout.scaledValue(10),
      ),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(12),
              color: AppTheme.textSecondary,
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(2)),
          Text(
            value,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(24),
              fontWeight: FontWeight.w700,
              color: valueColor,
            ),
          ),
        ],
      ),
    );
  }
}

// 展示创作者单个档位、各周期开关和价格及编辑入口。 / Display the creator's single gear, each cycle switch and price and editing entrance.

/// 单个会员档卡：档名 + 月/季/年价格 pill（未开启周期灰显「未设」）+ 编辑入口。 / Single member file card: file name + monthly/quarterly/annual price pill (unopened cycle gray display "not set") + editing entrance.
class CreatorTierCard extends StatelessWidget {
  const CreatorTierCard({super.key, required this.tier, required this.onEdit});

  final CreatorTier tier;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: AppTheme.cardDecoration(),
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 14),
        vertical: AppLayout.scaled(context, 13),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tier.tierName.isEmpty
                      ? Language.of(context).unnamedTier
                      : tier.tierName,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 15),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              InkWell(
                onTap: onEdit,
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                child: Padding(
                  padding: EdgeInsets.all(AppLayout.scaledValue(4)),
                  child: Icon(
                    Icons.edit_outlined,
                    size: AppLayout.scaled(context, 18),
                    color: onEdit == null
                        ? AppTheme.textTertiary
                        : AppTheme.primary,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: AppLayout.scaled(context, 10)),
          Wrap(
            spacing: AppLayout.scaled(context, 8),
            runSpacing: AppLayout.scaled(context, 8),
            children: BillingPeriod.values.map(_pricePill).toList(),
          ),
        ],
      ),
    );
  }

  Widget _pricePill(BillingPeriod period) {
    final fen = tier.priceFenOf(period);
    final has = fen != null;
    final short = switch (period) {
      BillingPeriod.monthly => '月',
      BillingPeriod.quarterly => '季',
      BillingPeriod.yearly => '年',
    };
    final label = has
        ? '$short ${formatFen(BigInt.from(fen), group: false, trimZeros: true)} 元'
        : '$short 未设';
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(10),
        vertical: AppLayout.scaledValue(4),
      ),
      decoration: BoxDecoration(
        color: has ? AppTheme.primary.withAlpha(20) : AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppLayout.scaledValue(12),
          color: has ? AppTheme.primary : AppTheme.textTertiary,
        ),
      ),
    );
  }
}

// 编辑档位名称和月季年价格，确认后一次覆盖提交方案。 / Edit the file name and the monthly and annual price, and submit the plan once after confirmation.

/// 编辑/新增会员档底部弹窗。 / Edit/add a pop-up window at the bottom of the member file.
///
/// 档名（元展示）+ 月/季/年三周期（开关 + 元价输入，可只开部分）。保存=覆盖式写全部档位， / File name (yuan display) + monthly/season/annual three cycles (switch + yuan price input, only part can be opened). Save = overwrite all gears,
/// 经 [CreatorService.saveTiers] 一次签名原子写入链上名称和价格。 / CreatorService.saveTiers writes on-chain names and prices atomically with a single signature.
class CreatorPlanEditSheet extends StatefulWidget {
  const CreatorPlanEditSheet({
    super.key,
    required this.service,
    required this.currentTiers,
    this.editing,
  });

  final CreatorService service;

  /// 当前全部档位（覆盖式保存需要）。 / All current gears (overlay saving needs).
  final List<CreatorTier> currentTiers;

  /// 正在编辑的档位；null = 新增。 / Gear being edited; null = added.
  final CreatorTier? editing;

  @override
  State<CreatorPlanEditSheet> createState() => _CreatorPlanEditSheetState();
}

class _CreatorPlanEditSheetState extends State<CreatorPlanEditSheet> {
  late final TextEditingController _tierNameController;
  final Map<BillingPeriod, TextEditingController> _priceControllers = {};
  final Map<BillingPeriod, bool> _enabled = {};
  bool _saving = false;

  bool get _isNew => widget.editing == null;

  @override
  void initState() {
    super.initState();
    final editing = widget.editing;
    _tierNameController = TextEditingController(text: editing?.tierName ?? '');
    for (final period in BillingPeriod.values) {
      final fen = editing?.priceFenOf(period);
      _enabled[period] = fen != null;
      _priceControllers[period] = TextEditingController(
        text: fen != null
            ? formatFen(BigInt.from(fen), group: false, trimZeros: true)
            : '',
      );
    }
  }

  @override
  void dispose() {
    _tierNameController.dispose();
    for (final controller in _priceControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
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
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(4),
                    ),
                  ),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 14)),
              Text(
                _isNew
                    ? Language.of(context).addAMembershipTier
                    : Language.of(context).editMembershipTier,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 16),
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 14)),
              Text(
                Language.of(context).uiMemberFileName,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 12),
                  color: AppTheme.textSecondary,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 6)),
              TextField(
                controller: _tierNameController,
                maxLength: 20,
                decoration: InputDecoration(
                  hintText: Language.of(context).uiLikeAHardcoreFan,
                  counterText: '',
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 14)),
              Row(
                children: [
                  Text(
                    Language.of(context).uiSubscriptionPeriodAndPrice,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  Text(
                    Language.of(context).uiOnlyPartOfThe,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ],
              ),
              SizedBox(height: AppLayout.scaled(context, 8)),
              for (final period in BillingPeriod.values) _periodRow(period),
              SizedBox(height: AppLayout.scaled(context, 18)),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? SizedBox(
                        width: AppLayout.scaled(context, 20),
                        height: AppLayout.scaled(context, 20),
                        child: const CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(MaterialLocalizations.of(context).saveButtonLabel),
              ),
              if (!_isNew) ...[
                SizedBox(height: AppLayout.scaled(context, 6)),
                Center(
                  child: TextButton(
                    onPressed: _saving ? null : _confirmDelete,
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.danger,
                    ),
                    child: Text(Language.of(context).uiDeleteThisFile),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _periodRow(BillingPeriod period) {
    final enabled = _enabled[period] ?? false;
    return Padding(
      padding: EdgeInsets.only(bottom: AppLayout.scaledValue(10)),
      child: Row(
        children: [
          Switch(
            value: enabled,
            onChanged: _saving
                ? null
                : (value) => setState(() => _enabled[period] = value),
          ),
          SizedBox(width: AppLayout.scaledValue(4)),
          SizedBox(
            width: AppLayout.scaledValue(34),
            child: Text(
              period.label,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(8)),
          Expanded(
            child: TextField(
              controller: _priceControllers[period],
              enabled: enabled && !_saving,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              decoration: InputDecoration(
                suffixText: Language.of(context).uiYuan547,
                hintText: '0.00',
                isDense: true,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final tierName = _tierNameController.text;
    if (tierName.isEmpty) {
      _toast('请填写会员档名');
      return;
    }
    if (tierName.trim() != tierName) {
      _toast('会员档名首尾不能含空白');
      return;
    }
    if (tierName.runes.length > 20 || utf8.encode(tierName).length > 80) {
      _toast('会员档名最多 20 个字符且最多 80 个 UTF-8 字节');
      return;
    }
    if (tierName.runes.any(
      (value) => value <= 0x1f || (value >= 0x7f && value <= 0x9f),
    )) {
      _toast('会员档名不能含控制字符');
      return;
    }
    final prices = <BillingPeriod, int>{};
    for (final period in BillingPeriod.values) {
      if (_enabled[period] != true) continue;
      final fen = parseFen(
        _priceControllers[period]!.text.trim().replaceFirst(
          RegExp(r'^[¥￥]'),
          '',
        ),
      );
      if (fen == null || fen <= BigInt.zero || !fen.isValidInt) {
        _toast('${period.label}价格无效');
        return;
      }
      prices[period] = fen.toInt();
    }
    if (prices.isEmpty) {
      _toast('至少开启一个周期并填写价格');
      return;
    }

    final tier = CreatorTier(
      tierId: widget.editing?.tierId ?? _newTierId(),
      tierName: tierName,
      monthFen: prices[BillingPeriod.monthly],
      quarterFen: prices[BillingPeriod.quarterly],
      yearFen: prices[BillingPeriod.yearly],
    );
    final editing = widget.editing;
    if (editing != null &&
        editing.tierName != tierName &&
        BillingPeriod.values.every(
          (period) => editing.priceFenOf(period) == prices[period],
        )) {
      await _commitTierName(tier);
      return;
    }
    await _commit(_mergeTiers(tier));
  }

  /// 只有名称变化时走独立链上改名，不重写价格或改变订阅授权。 / Only when the name changes, the name is changed on the independent chain, and the price is not rewritten or the subscription authorization is changed.
  Future<void> _commitTierName(CreatorTier tier) async {
    setState(() => _saving = true);
    try {
      final plan = await widget.service.updateTierName(
        context: context,
        currentTiers: widget.currentTiers,
        tierId: tier.tierId,
        tierName: tier.tierName,
      );
      if (!mounted) return;
      Navigator.of(context).pop(plan);
    } on CreatorException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast(e.message);
    }
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiDeleteThisFile),
        content: Text(Language.of(dialogContext).uiUsersWhoHaveSubscribed),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: Text(
              MaterialLocalizations.of(dialogContext).deleteButtonTooltip,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final remaining = widget.currentTiers
        .where((t) => t.tierId != widget.editing!.tierId)
        .toList();
    await _commit(remaining);
  }

  /// 覆盖式保存全部档位（一次账户签名）。成功回传最新计划并关闭。 / Overwrite and save all gears (one account signature). Successfully send back the latest plan and close it.
  Future<void> _commit(List<CreatorTier> tiers) async {
    setState(() => _saving = true);
    try {
      final plan = await widget.service.saveTiers(tiers, context: context);
      if (!mounted) return;
      Navigator.of(context).pop(plan);
    } on CreatorException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast(e.message);
    }
  }

  List<CreatorTier> _mergeTiers(CreatorTier tier) {
    final tiers = List<CreatorTier>.from(widget.currentTiers);
    final index = tiers.indexWhere((t) => t.tierId == tier.tierId);
    if (index >= 0) {
      tiers[index] = tier;
    } else {
      tiers.add(tier);
    }
    return tiers;
  }

  String _newTierId() => 't_${DateTime.now().microsecondsSinceEpoch}';

  void _toast(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}
