part of 'user.dart';

// 读取、验证和缓存CID身份事实及业务门禁。 / Read, verify and cache CID identity facts and business access control.

// 读取并持久展示身份页事实，协调当前CID绑定及身份变更操作。 / Read and permanently display the facts of the identity page, and coordinate the current CID binding and identity change operations.

/// 身份页身份档。 / Identity page identity file.
///
/// 身份钥匙 = **CID 绑定的钱包账户**（经 [FinalizedIdentityResolver] 对当前默认账户 / Identity key = **CID-bound wallet account** (by [FinalizedIdentityResolver] for the current default account
/// 做 finalized 闭环验证）。身份主键是 CID 号， / Do finalized closed-loop verification). The primary key of identity is CID number,
/// 绑定账户切换(换绑)即跟随;链上一人一 CID 一账户一身份,故无多身份冲突。 / Binding account switching (rebinding) is following; one person, one CID, one account and one identity on the chain, so there is no multiple identity conflicts.
enum MyIdTier {
  /// 包括未注册的访客和已绑定 CID 的匿名身份，两者共用黄色徽章。
  visitor,

  /// 钱包与永久 CID 双向绑定闭环完整，且存在 `VotingIdentityByCid`。 / The wallet and the permanent CID two-way binding closed loop are complete, and `VotingIdentityByCid` exists.
  voting,

  /// 在投票公民之上再有 `CandidateIdentityByCid` 对应的竞选身份。 / Above The Voting Citizens, There Is A Campaign Status Corresponding To `CandidateIdentityByCid`.
  candidate,
}

/// 身份展示状态；unknown 表示没有已保存事实，queryFailed 表示本次读取失败。 / Identity display status; unknown means that there is no saved fact, and queryFailed means that this reading failed.
enum MyIdStatus { normal, notYetValid, expired, revoked, unknown, queryFailed }

/// 身份页展示状态；来自本地持久化或本次主动验真，不作为操作授权。 / The display status of the identity page; from local persistence or this active verification, it is not considered as operation authorization.
class MyIdState {
  const MyIdState({
    required this.tier,
    this.status,
    this.votingAccountId,
    this.cidNumber,
    this.realNameIdentity,
    this.residenceDistrict,
    this.passportValidFrom,
    this.passportValidUntil,
    this.familyName,
    this.givenName,
    this.citizenSexLabel,
    this.birthDistrict,
    this.citizenBirthDate,
    this.errorMessage,
    this.accounts = const [],
  });

  final MyIdTier tier;

  /// 公民档护照状态；已知访客为 null，缺快照为 unknown，读取失败为 queryFailed。 / The status of the citizen file passport; the known visitor is null, the missing snapshot is unknown, and the reading failure is queryFailed.
  final MyIdStatus? status;

  /// CID 当前绑定账户的 CC58 展示地址；未注册时为 null。 / CID The CC58 display address of the current binding account; null when not registered.
  final String? votingAccountId;
  final String? cidNumber;
  final bool? realNameIdentity;
  final List<String> accounts;

  /// 预 join 的居住选区「省·市·镇」(service 层查字典拼好,UI 直接展示)。 / Pre-join residential constituency "provinces, cities and towns" (service level check the dictionary and spells well, UI is displayed directly).
  final String? residenceDistrict;

  /// YYYY-MM-DD,来自链上 YYYYMMDD 整数。 / YYYY-MM-DD, from the YYYYMMDD integer on the chain.
  final String? passportValidFrom;
  final String? passportValidUntil;

  // ── 竞选公民专属公开字段 ── / ── Exclusive public field for running for citizens ──
  final String? familyName;
  final String? givenName;

  /// 男/女。 / Male/female.
  final String? citizenSexLabel;
  final String? birthDistrict;

  /// 出生日期 YYYY-MM-DD,来自链上竞选身份 birth_date(YYYYMMDD 整数)。 / Date of birth YYYY-MM-DD, from the on-chain campaign identity birth_date (YYYYMMDD integer).
  final String? citizenBirthDate;

  final String? errorMessage;

  bool get isCitizen => tier == MyIdTier.voting || tier == MyIdTier.candidate;

  /// 匿名身份已绑定 CID，可以在身份页显示 CID 并管理绑定账户。
  bool get isAnonymousRegistered =>
      tier == MyIdTier.visitor && (cidNumber?.trim().isNotEmpty ?? false);

  /// 徽章分色信号:visitor/voting/candidate,与 [IdentityBadgeSnapshotStore] 契约一致。 / Badge color separation signal: visitor/voting/candidate, consistent with [IdentityBadgeSnapshotStore] contract.
  String get cidLevel => switch (tier) {
    MyIdTier.candidate => 'candidate',
    MyIdTier.voting => 'voting',
    MyIdTier.visitor => 'visitor',
  };
}

/// 完整公开同步的成功结果，仅用于当前页面收敛，不授予业务操作权限。 / The successful results of complete public synchronization are only used for the convergence of the current page, and business operation permissions are not granted.
class MyIdSync {
  MyIdSync({
    required this.accountId,
    required this.walletRevision,
    required this.identityRevision,
    required this.state,
  });

  final String accountId;
  final BigInt walletRevision;
  final int identityRevision;
  final MyIdState state;
}

/// 自动换绑仅能修改发起时未被重新排序的目录。
List<String>? reboundWalletOrder(
  List<String> ids,
  String old,
  String target,
  BigInt? original,
  BigInt current,
) {
  if (original != current ||
      ids.isEmpty ||
      ids.first != old ||
      old == target ||
      !ids.contains(target)) {
    return null;
  }
  return [target, ...ids.where((id) => id != target)];
}

extension BindingRecovery on MyIdService {
  Future<void> repairPreviousBinding(
    Future<bool?> Function(String, String) select,
  ) => _repairPreviousChange(select);

  Future<void> observeRegistryChange(
    String genesis,
    String cid,
    List<String> old,
    int slot,
    String target,
    CitizenWalletState before,
  ) async {
    if ((old.length != 1 && old.length != 3) ||
        old.toSet().length != old.length ||
        !old.every(isCitizenAccountId) ||
        slot < 0 ||
        slot >= old.length ||
        old.contains(target)) {
      throw const AccountSecurityException('换绑账户或位置不正确');
    }
    MyIdService._requireBindingWallet(before, target, slot);
    // 注册局仍需收到签名后才能提交，下一最终块开始回查。
    await _stage(genesis, cid, old, slot, target, before);
  }

  Future<void> resumeBindingChanges({bool force = false}) async {
    final network = _registrationNetwork;
    if (network == null || _checkingChanges || (!force && !_pendingChanges)) {
      return;
    }
    _checkingChanges = true;
    try {
      _pendingChanges = false;
      final records = await _bindingReportStore.readAll();
      final prefix = _changeKey(network.genesisHash, '');
      for (final entry in records.entries) {
        if (!entry.key.startsWith(prefix)) continue;
        if (_submittingChanges.contains(entry.value)) {
          _pendingChanges = true;
          continue;
        }
        try {
          await _applyChange(entry.value);
        } on Object {
          _pendingChanges = true;
        }
      }
    } on Object {
      _pendingChanges = true;
    } finally {
      _checkingChanges = false;
    }
  }
}

class MyIdService {
  MyIdService({
    CitizenSdk? wallet,
    CitizenSdk? signing,
    PayloadSigner? payloadSigner,
    required AccountSecurityService accountSecurity,
    required CurrentUserContext currentUserContext,
    required FinalizedIdentityResolver identityResolver,
    required SquareSessionProvider sessionProvider,
    required Future<void> Function(
      IdentityBinding binding, {
      required bool existingOnly,
    })
    onChatBindingChanged,
    CitizenSdk? chain,
    CitizenNetwork? registrationNetwork,
    SystemProtectedRecordStore? bindingReportStore,
    CitizenSdk? transactions,
    AdminDivisionStore? divisionStore,
    IdentityBadgeSnapshotStore? badgeSnapshotStore,
    CitizenIdentityTransaction? identityTransaction,
    CitizenIdentityChainReader? bindingReader,
    DateTime Function()? nowProvider,
    int Function()? cidYearProvider,
    CitizenSdk? history,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
    Future<CitizenFeeSnapshot> Function()? getFeeSnapshot,
    Future<String> Function()? getGenesisHash,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<CitizenAccountBalance> Function(String accountId)? getAccountBalance,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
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
  }) : _walletSdk = wallet,
       _getWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState')),
       _payloadSigner =
           payloadSigner ??
           ((id, payload, action, context) => signCitizenPayload(
             signing: signing ?? wallet!,
             context: context,
             accountId: id,
             payload: payload,
             action: action,
             // 自助换绑二维码交付完整授权；热/冷两端都只在签名端计算原0x11摘要。 / Self-service binding QR code delivery complete authorization; both hot/cold ends only calculate the original 0x11 summary at the signature end.
             transform:
                 action == CitizenQrActions.cidRebind ||
                     action == CitizenQrActions.citizenOccupy
                 ? CitizenSigningTransform.blake2Domain(
                     Uint8List.fromList([
                       ...kGmbSignDomain,
                       action == CitizenQrActions.cidRebind
                           ? kOpSignCidRebind
                           : kOpSignCidOccupy,
                     ]),
                   )
                 : null,
           )),
       _accountSecurity = accountSecurity,
       _currentUserContext = currentUserContext,
       _sessionProvider = sessionProvider,
       _onChatBindingChanged = onChatBindingChanged,
       _divisionStore = divisionStore ?? IsarAdminDivisionStore(),
       _badgeSnapshotStore = badgeSnapshotStore ?? IdentityBadgeSnapshotStore(),
       _identityResolver = identityResolver,
       _chainReader = bindingReader ?? CitizenIdentityChainReader(
         chain: chain,
         getFinalizedHead: getFinalizedHead,
         getRuntimeContext: getRuntimeContext,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
       ),
       _getFeeSnapshot =
           getFeeSnapshot ??
           chain?.getFeeSnapshot ??
           (() => throw StateError('未配置getFeeSnapshot')),
       _getGenesisHash =
           getGenesisHash ??
           chain?.getGenesisHash ??
           (() => throw StateError('未配置getGenesisHash')),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getAccountBalance =
           getAccountBalance ??
           ((id) => chain!.getAccountBalance(id, forceRefresh: true)),
       _nowProvider = nowProvider ?? _beijingNow,
       _cidYearProvider = cidYearProvider ?? _utcYear,
       _history = history,
       _registrationNetwork = registrationNetwork ?? chain?.network,
       _bindingReportStore =
           bindingReportStore ?? SystemProtectedRecordStore.registration {
    _identityTransaction =
        identityTransaction ??
        CitizenIdentityTransaction(
          chain: chain,
          transactions: transactions,
          getFinalizedHead: getFinalizedHead,
          getGenesisHash: getGenesisHash,
          getStorageBatch: getStorageBatch,
          prepareTransaction: prepareTransaction,
          executePreparedTransaction: executePreparedTransaction,
          cancelPreparedTransactionExecution:
              cancelPreparedTransactionExecution,
          consumePreparedTransactionQrResponse:
              consumePreparedTransactionQrResponse,

          checkpoint: (record) async {
            await _registrationCheckpoint?.call(record);
          },
        );
  }

  final CitizenSdk? _walletSdk;
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;
  final Future<Uint8List> Function(
    String accountId,
    Uint8List payload,
    int action,
    BuildContext? context,
  )
  _payloadSigner;
  final AccountSecurityService _accountSecurity;
  final CurrentUserContext _currentUserContext;
  final SquareSessionProvider _sessionProvider;
  final Future<void> Function(
    IdentityBinding binding, {
    required bool existingOnly,
  })
  _onChatBindingChanged;
  final AdminDivisionStore _divisionStore;
  final IdentityBadgeSnapshotStore _badgeSnapshotStore;
  final FinalizedIdentityResolver _identityResolver;
  late final CitizenIdentityTransaction _identityTransaction;
  final CitizenSdk? _history;
  final CitizenNetwork? _registrationNetwork;
  final SystemProtectedRecordStore _bindingReportStore;
  Future<void> Function(Map<String, dynamic>)? _registrationCheckpoint;

  final CitizenIdentityChainReader _chainReader;
  final Future<CitizenFeeSnapshot> Function() _getFeeSnapshot;
  final Future<String> Function() _getGenesisHash;
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenAccountBalance> Function(String accountId)
  _getAccountBalance;

  final DateTime Function() _nowProvider;
  final int Function() _cidYearProvider;

  /// 链上护照有效期窗口按 UTC+8 判定(与 runtime `can_vote` 口径一致), / The validity window of the on-chain passport is determined according to UTC+8 (consistent with the runtime `can_vote` caliber),
  /// 避免本机时区在跨日边界把"今天"算差一天。 / Avoid the time zone of the machine to calculate "today" one day behind in the cross-Japanese border.
  static DateTime _beijingNow() =>
      DateTime.now().toUtc().add(const Duration(hours: 8));

  /// 自助占号的 CID 年份取 **UTC 当前年**(与 CID 生成金标口径一致,不随本机时区漂移)。 / The CID year of the self-occupying number takes **UTC current year** (consistent with the caliber of golden fixtures generated by CID, and does not drift with the local time zone).
  static int _utcYear() => DateTime.now().toUtc().year;

  /// 只读取当前默认账户的持久展示状态，不启动链查询。 / Only read the persistent display status of the current default account, and do not start the chain query.
  ///
  /// 身份主键 = CID 号；展示始终跟随账户顺序第一项。 / Identity primary key = CID number; display always follows the first item in the order of the account.
  /// 不扫描其它账户。完整快照缺失时仅显示已保存的CID，未知状态由主动刷新补齐。 / Don't scan other accounts. When the full snapshot is missing, only the saved CID is displayed, and the unknown status is supplemented by active refresh.
  Future<MyIdState> getState() async {
    final account = (await _getWalletState().result).defaultAccount;
    if (account == null) {
      return const MyIdState(tier: MyIdTier.visitor, errorMessage: '请先创建钱包');
    }
    final saved = await _badgeSnapshotStore.readForAccountId(account.accountId);
    IdentityBinding? binding;
    try {
      final current = await _currentUserContext.resolve();
      if (current?.accountId == account.accountId) binding = current?.binding;
    } on FormatException {
      if (saved?.verified != true) rethrow;
    }
    final snapshot = saved?.identity;
    if (saved?.verified == true &&
        (binding == null || snapshot?.cidNumber == binding.cidNumber)) {
      return _stateForSnapshot(
        account.cc58Address,
        snapshot,
        walletAccounts: binding?.walletAccounts,
        realNameIdentity: binding?.realNameIdentity,
      );
    }
    if (binding == null) {
      return const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.unknown,
        errorMessage: '身份尚未获取，请下拉刷新',
      );
    }
    return _stateForUser(account, binding);
  }

  Future<MyIdState> _stateForUser(
    CitizenWalletStateAccount account,
    IdentityBinding binding,
  ) async {
    final badge = await _badgeSnapshotStore.read(binding.cidNumber);
    final accounts =
        binding.walletAccounts ??
        badge?.identity?.binding?.accounts
            .map(citizenAccountIdFromBytes)
            .toList(growable: false) ??
        const <String>[];
    return MyIdState(
      tier: switch (badge?.cidLevel) {
        'candidate' => MyIdTier.candidate,
        'voting' => MyIdTier.voting,
        _ => MyIdTier.visitor,
      },
      votingAccountId: account.cc58Address,
      cidNumber: binding.cidNumber,
      realNameIdentity: binding.realNameIdentity,
      accounts: accounts.contains(account.accountId) ? accounts : const [],
    );
  }

  final _sync = ValueNotifier<MyIdSync?>(null);

  /// 与启动共用实例；只发布完整同步成功，不把持久快照写入当成成功。 / Share the instance with the startup; only publish the complete synchronization success, and do not take persistent snapshot writing as success.
  ValueListenable<MyIdSync?> get sync => _sync;

  Future<bool> isCurrentSync(MyIdSync result) async {
    final wallet = await _getWalletState().result;
    return identical(_sync.value, result) &&
        wallet.defaultAccount?.accountId == result.accountId &&
        wallet.revision == result.walletRevision &&
        _accountSecurity.revision.value == result.identityRevision;
  }

  final _identityReads = <(String, BigInt, int), Future<MyIdState>>{};

  /// 主动查询走公民服务端，已验证的链上详情只用于本机展示。
  Future<MyIdState> refreshState() => _refreshServiceState(recover: false);

  Future<MyIdState> recoverState() => _refreshServiceState(recover: true);

  Future<MyIdState> _refreshServiceState({required bool recover}) async {
    final wallet = await _getWalletState().result;
    final account = wallet.defaultAccount;
    if (account == null) return getState();
    final binding = await _sessionProvider.readServiceUser(recover: recover);
    if (binding == null) {
      return const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.unknown,
      );
    }
    final saved = await _badgeSnapshotStore.readForAccountId(account.accountId);
    final snapshot = saved?.identity;
    final state = snapshot?.cidNumber == binding.cidNumber && saved!.verified
        ? await _stateForSnapshot(
            account.cc58Address,
            snapshot,
            walletAccounts: binding.walletAccounts,
            realNameIdentity: binding.realNameIdentity,
          )
        : await _stateForUser(account, binding);
    final latest = await _getWalletState().result;
    if (binding.accountId != account.accountId ||
        latest.defaultAccount?.accountId != account.accountId ||
        latest.revision != wallet.revision) {
      throw const AccountSecurityException(
        '当前用户已变化',
        code: 'identityChanged',
      );
    }
    return state;
  }

  /// 显式占号、换绑及「我的」下拉刷新共用最终块核验。仅读取首位账户，不调整钱包顺序。
  Future<MyIdState> refreshFinalizedState() async {
    try {
      final wallet = await _getWalletState().result;
      final account = wallet.defaultAccount;
      if (account == null) {
        return const MyIdState(tier: MyIdTier.visitor, errorMessage: '请先创建钱包');
      }
      final key = (
        account.accountId,
        wallet.revision,
        _accountSecurity.revision.value,
      );
      final existing = _identityReads[key];
      if (existing != null) return await existing;
      final pending = _refreshIdentity(account.accountId, wallet.revision);
      _identityReads[key] = pending;
      try {
        return await pending;
      } finally {
        if (identical(_identityReads[key], pending)) _identityReads.remove(key);
      }
    } on CitizenSdkException catch (error) {
      if (error.code == CitizenSdkErrorCode.notReady ||
          error.code == CitizenSdkErrorCode.unavailable ||
          error.code == CitizenSdkErrorCode.busy) {
        return const MyIdState(
          tier: MyIdTier.visitor,
          status: MyIdStatus.unknown,
        );
      }
      return const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.queryFailed,
        errorMessage: '身份同步失败，请重试',
      );
    } on Object {
      return const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.queryFailed,
        errorMessage: '身份同步失败，请重试',
      );
    }
  }

  Future<MyIdState> _refreshIdentity(
    String accountId,
    BigInt walletRevision,
  ) async {
    final elapsed = Stopwatch()..start();
    try {
      final resolved = await _identityResolver.resolve();
      // 请求排队期间默认账户也可能变化；不能把新账户结果装入旧账户的在途任务。 / The default account may also change during the request queue; the results of the new account cannot be loaded into the on-the-way task of the old account.
      if (resolved == null ||
          resolved.accountId != accountId ||
          (resolved.walletRevision != null &&
              resolved.walletRevision != walletRevision)) {
        throw const AccountSecurityException(
          '当前用户已变化，请重试',
          code: 'identityChanged',
        );
      }
      final state = await _applyIdentityState(resolved);
      AppLog.identitySync(stage: 'sync', elapsed: elapsed.elapsed);
      return state;
    } catch (error) {
      AppLog.identitySync(
        stage: 'sync',
        elapsed: elapsed.elapsed,
        error: error,
      );
      rethrow;
    }
  }

  Future<MyIdState> _applyIdentityState(FinalizedIdentity identity) async {
    await _applyVerifiedIdentity(identity);
    final state = await _stateForSnapshot(
      identity.accountAddress,
      identity.snapshot,
    );
    final wallet = await _getWalletState().result;
    if (wallet.defaultAccount?.accountId != identity.accountId ||
        (identity.walletRevision != null &&
            wallet.revision != identity.walletRevision)) {
      throw const AccountSecurityException(
        '当前用户已变化，请重试',
        code: 'identityChanged',
      );
    }
    if (state.status != MyIdStatus.queryFailed) {
      _sync.value = MyIdSync(
        accountId: identity.accountId,
        walletRevision: wallet.revision,
        identityRevision: _accountSecurity.revision.value,
        state: state,
      );
    }
    return state;
  }

  /// 门禁和业务动作也加入同一完整同步，不能和启动刷新重复保存或广播。 / Access control and business actions are also fully synchronized, and cannot be saved or broadcast repeatedly with startup refresh.
  Future<void> synchronizeIdentity(FinalizedIdentity identity) async {
    final wallet = await _getWalletState().result;
    final key = (
      identity.accountId,
      identity.walletRevision ?? wallet.revision,
      identity.identityRevision ?? _accountSecurity.revision.value,
    );
    final existing = _identityReads[key];
    if (existing != null) {
      await existing;
      return;
    }
    final pending = _applyIdentityState(identity);
    _identityReads[key] = pending;
    try {
      await pending;
    } finally {
      if (identical(_identityReads[key], pending)) _identityReads.remove(key);
    }
  }

  Future<MyIdState> _stateForSnapshot(
    String identityAccountAddress,
    CitizenIdentityChainSnapshot? chainIdentity, {
    List<String>? walletAccounts,
    bool? realNameIdentity,
  }) async {
    if (chainIdentity == null) {
      return const MyIdState(tier: MyIdTier.visitor);
    }
    final accounts =
        chainIdentity.binding?.accounts
            .map(citizenAccountIdFromBytes)
            .toList(growable: false) ??
        walletAccounts ??
        const <String>[];

    if (chainIdentity.isAnonymous) {
      // 匿名身份保留 CID，徽章用 CID 区分居民和公民。
      return MyIdState(
        tier: MyIdTier.visitor,
        votingAccountId: identityAccountAddress,
        cidNumber: chainIdentity.cidNumber,
        realNameIdentity: realNameIdentity,
        accounts: accounts,
      );
    }

    final voting = _decodeVotingIdentity(chainIdentity.votingIdentity!);
    if (voting == null) {
      // 有记录但解不开 = 数据异常,不静默当访客。 / There is a record but it can't be solved = data is abnormal, don't be silent as a visitor.
      return const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.queryFailed,
        errorMessage: '身份数据解析失败',
      );
    }

    final status = _deriveStatus(voting);
    final residence = await _resolveDistrict(
      voting.resProvince,
      voting.resCity,
      voting.resTown,
    );

    final candidateRaw = chainIdentity.candidateIdentity;
    final candidate = candidateRaw == null
        ? null
        : _decodeCandidateIdentity(candidateRaw);
    final tier = candidate != null ? MyIdTier.candidate : MyIdTier.voting;

    final birth = candidate == null
        ? null
        : await _resolveDistrict(
            candidate.birthProvince,
            candidate.birthCity,
            candidate.birthTown,
          );

    return MyIdState(
      tier: tier,
      status: status,
      votingAccountId: identityAccountAddress,
      cidNumber: chainIdentity.cidNumber,
      accounts: accounts,
      residenceDistrict: residence,
      passportValidFrom: _formatDateInt(voting.passportValidFrom),
      passportValidUntil: _formatDateInt(voting.passportValidUntil),
      familyName: candidate?.familyName,
      givenName: candidate?.givenName,
      citizenSexLabel: candidate == null
          ? null
          : (candidate.sex == 1 ? '女' : '男'),
      birthDistrict: birth,
      citizenBirthDate: candidate == null
          ? null
          : _formatDateInt(candidate.birthDate),
    );
  }

  /// 自助占一个匿名 CID,把它绑定到用户所选的钱包账户 [bindAccountId](null = 账户0), / Self-service occupies an anonymous CID and binds it to the wallet account selected by the user [bindAccountId](null = account 0),
  /// 返回占用的 CID 号。 / Return the occupied CID number.
  ///
  /// 身份主键 = CID 号;绑定账户是用户自选的鉴权凭证(可任意 `//n`,私钥泄漏可换绑)。 / Identity primary key = CID number; the binding account is the authentication credentials selected by the user (can be arbitrary `//n`, private key leakage can be changed).
  /// [institution] 取 [kCidInstitutionCitizen](公民)/ [kCidInstitutionResident](居民)。 / [Institution] take [kCidInstitutionCitizen] (citizen)/ [kCidInstitutionResident] (resident).
  /// 年份取 UTC 当前年;CID = f(绑定 account_id, institution, year),撞号由链端 registry / The year takes the current year of UTC; CID = f (binding account_id, institution, year), the crash number is by the chain registry
  /// 兜底吸收。提交经 `self_occupy_cid` 由绑定账户自签自付费(触发一次生物识别);成功后 / as a final safeguard. Submit through self_occupy_cid, signed and paid by the bound account, with one biometric prompt; after success,
  /// 广播身份绑定变化,常驻页重读身份。 / Broadcast identity binding changes, and the resident page re-reads the identity.
  Future<String> registerAnonymousCid({
    required BuildContext? context,
    required String institution,
    String? bindAccountId,
    List<String> backups = const [],
  }) async {
    final state = await _getWalletState().result;
    final resolvedBindAccountId =
        bindAccountId ?? state.defaultAccount?.accountId;
    if (resolvedBindAccountId == null) {
      throw const AccountSecurityException('无钱包账户,请先创建钱包');
    }
    _requireBindingWallets(state, resolvedBindAccountId, backups);
    final cid = generateCitizenCid(
      accountId: resolvedBindAccountId,
      institution: institution,
      year: _cidYearProvider(),
    );
    final registration = await _identityTransaction.registrationContext(
      resolvedBindAccountId,
    );
    _identityTransaction.checkWalletCall(
      registration,
      IdentityWalletCall.register,
      cid,
      backups: backups,
    );
    if (context != null && !context.mounted) {
      throw const AccountSecurityException('签名页已关闭');
    }
    final signatures = await _authorizeBackups(
      cid,
      registration,
      backups,
      context,
    );
    if (context != null && !context.mounted) {
      throw const AccountSecurityException('签名页已关闭');
    }
    _requireBindingWallets(
      await _getWalletState().result,
      resolvedBindAccountId,
      backups,
    );
    if (context != null && !context.mounted) {
      throw const AccountSecurityException('签名页已关闭');
    }
    final transaction = await _identityTransaction.selfOccupyCid(
      cidNumber: cid,
      accountId: resolvedBindAccountId,
      backups: backups,
      signatures: signatures,
      expiresAt: registration.expiresAt,
      externalSigning: (pending) => context == null || !context.mounted
          ? Future<String?>.value()
          : showCitizenSdkQrResponse(
              context,
              request: pending.qrRequest,
              executionId: pending.executionId,
              expiresAt: BigInt.from(
                pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
              ),
            ),
    );
    final finalized = await _requireFinalizedBinding(
      cidNumber: cid,
      accountId: resolvedBindAccountId,
    );
    if (!listEquals(
      finalized.snapshot?.binding?.backups
          .map(citizenAccountIdFromBytes)
          .toList(),
      backups,
    )) {
      throw const AccountSecurityException('链上注册副账户与本次授权不一致');
    }
    final binding = await _bindingForFinalizedIdentity(finalized);
    _registrationFinalized[resolvedBindAccountId] = FinalizedRegistration(
      binding: binding,
      chainId: _registrationChainId(binding),
      blockHash: transaction.blockHash,
      txHash: transaction.txHash,
    );
    // CID注册finalized后只推进公开绑定及同CID数据上下文；MLS首次设备登记 / After CID registration is finalised, only public binding and CID data context are promoted; MLS first device registration
    // 由Worker明确未登记时触发，身份交易收尾不额外请求钱包授权。 / Trigger this only when the Worker explicitly reports no registration; identity-transaction completion does not request additional wallet authorization.
    try {
      await _finishResolvedBinding(finalized);
    } on Object catch (error) {
      // finalized 链身份已经成立，本机公开绑定或数据收敛失败不能反向冒充“注册失败”。 / The finalized chain identity has been established, and the local public binding or data convergence failure cannot be reversed as "registration failure".
      // `_finishFinalizedBinding` 的 finally 已广播新身份；具体本机能力在真实访问时 / The finally of `_finishFinalizedBinding` has broadcast a new identity; the specific local ability is in real access
      // 继续按安全边界自愈或显示自身错误。 / Continue to heal yourself according to the security boundary or show your own errors.
      AppLog.d('CID finalized 后本机绑定收敛待后续自愈: $error');
    }
    return cid;
  }

  /// 所选槽位的旧钱包授权，新钱包签名提交。 / The old wallet in the selected slot authorizes and the new wallet submits.
  Future<void> rebindCidTo({
    required BuildContext? buildContext,
    required String cidNumber,
    required String newAccountId,
    int slot = 0,
    ValueChanged<String>? onProgress,
  }) async {
    onProgress?.call('正在核对链上绑定');
    final before = await _getWalletState().result;
    final selectedAccountId = before.defaultAccount?.accountId;
    final newAccount = _requireBindingWallet(before, newAccountId, slot);
    if (newAccount.accountId == selectedAccountId) {
      throw const AccountSecurityException('目标账户与当前身份账户相同');
    }
    final context = await _identityTransaction
        .fetchSelfRebindAuthorizationContext(cidNumber);
    final currentWallet = await _getWalletState().result;
    if (slot < 0 ||
        slot >= context.accounts.length ||
        selectedAccountId == null ||
        !context.accounts.contains(selectedAccountId) ||
        currentWallet.revision != before.revision ||
        currentWallet.defaultAccount?.accountId != selectedAccountId) {
      throw const AccountSecurityException('CID 当前绑定账户已经变化，请刷新后重试');
    }
    final currentAccountId = context.accounts[slot];
    _requireWalletsAfterRebind(
      currentWallet,
      context.accounts,
      slot,
      newAccountId,
    );
    if (context.accounts.contains(newAccount.accountId)) {
      throw const AccountSecurityException('目标账户与当前身份账户相同');
    }
    _identityTransaction.checkWalletCall(
      context,
      IdentityWalletCall.selfRebind,
      cidNumber,
      slot: slot,
    );
    final source = IdentityBinding(
      genesisHash: '0x${_bytesToHex(context.genesisHash)}',
      chainId: _registrationNetwork?.chainId,
      cidNumber: cidNumber,
      accountId: currentAccountId,
    );
    final target = IdentityBinding(
      genesisHash: source.genesisHash,
      chainId: source.chainId,
      cidNumber: cidNumber,
      accountId: slot == 0 ? newAccount.accountId : selectedAccountId,
    );
    final currentAccountAuthorization =
        CitizenIdentityTransaction.buildRebindAuthorization(
          genesisHash: context.genesisHash,
          cidNumber: cidNumber,
          currentAccountId: currentAccountId,
          newAccountId: newAccount.accountId,
          accounts: context.accounts,
          expiresAt: context.expiresAt!,
          slot: slot,
        );
    if (buildContext != null && !buildContext.mounted) {
      throw const AccountSecurityException('当前页面已经关闭');
    }
    onProgress?.call('等待旧钱包签名');
    final currentAccountSignature = await _payloadSigner(
      currentAccountId,
      currentAccountAuthorization,
      CitizenQrActions.cidRebind,
      buildContext,
    );
    if (buildContext != null && !buildContext.mounted) {
      throw const AccountSecurityException('当前页面已经关闭');
    }
    final signingWallet = await _getWalletState().result;
    _requireWalletsAfterRebind(
      signingWallet,
      context.accounts,
      slot,
      newAccountId,
    );
    if (buildContext != null && !buildContext.mounted) {
      throw const AccountSecurityException('当前页面已经关闭');
    }
    if (signingWallet.revision != before.revision ||
        signingWallet.defaultAccount?.accountId != selectedAccountId) {
      throw const AccountSecurityException('钱包顺序已变化，请重新选择');
    }
    final pending = await _stage(
      target.genesisHash,
      cidNumber,
      context.accounts,
      slot,
      newAccountId,
      before,
    );
    if (pending != null) _submittingChanges.add(pending);
    try {
      await _requireOriginalDirectory(before, pending, target.genesisHash, cidNumber);
      onProgress?.call('等待新钱包签名并提交');
      final transaction = await _identityTransaction.selfRebindCidAccount(
        cidNumber: cidNumber,
        newAccountId: newAccount.accountId,
        currentAccountId: currentAccountId,
        context: context,
        slot: slot,
        currentAccountSignature: currentAccountSignature,
        externalSigning: (pending) =>
            buildContext == null || !buildContext.mounted
            ? Future<String?>.value()
            : _identityQr(buildContext, pending, onProgress: onProgress),
      );
      await _rememberBindingReceipt(target.cidNumber, target.genesisHash, (
        txHash: transaction.txHash,
        blockHash: transaction.blockHash,
        signer: newAccount.accountId,
      ));
      onProgress?.call('交易已确认，正在更新绑定');
      if (pending != null) return await _applyChange(pending);
    } finally {
      if (pending != null) _submittingChanges.remove(pending);
    }
    // 只有只读钱包接口的调用方也必须验证实际默认账户。
    final wallet = await _getWalletState().result;
    if (slot == 0 && wallet.defaultAccount?.accountId != newAccount.accountId) {
      throw const AccountSecurityException('链上已换绑，本机默认账户尚未同步，请勿重复换绑');
    }
    final resolved = await _identityResolver.resolve();
    final identity = resolved?.snapshot;
    final wallets = identity?.binding?.accounts
        .map(citizenAccountIdFromBytes)
        .toList();
    if (identity == null ||
        resolved?.accountId != target.accountId ||
        identity.cidNumber != cidNumber ||
        wallets == null ||
        slot >= wallets.length ||
        wallets[slot] != newAccount.accountId) {
      throw const AccountSecurityException('链上绑定已发生变化，请刷新身份');
    }
    final latest = IdentityBinding(
      genesisHash: target.genesisHash,
      chainId: target.chainId,
      cidNumber: target.cidNumber,
      accountId: target.accountId,
    );
    await _finishFinalizedBinding(latest, identity: identity);
    await _reportPendingBinding(latest);
  }

  Future<List<Uint8List>> _authorizeBackups(
    String cid,
    SelfRebindAuthorizationContext binding,
    List<String> backups,
    BuildContext? context, {
    ValueChanged<String>? onProgress,
  }) async {
    final payload = CitizenIdentityTransaction.buildBindingAuthorization(
      cidNumber: cid,
      binding: binding,
      backups: backups,
    );
    final signatures = <Uint8List>[];
    for (final (index, account) in backups.indexed) {
      if (context != null && !context.mounted) {
        throw const AccountSecurityException('签名页已关闭');
      }
      onProgress?.call('等待账户 ${index + 2} 扫码签名');
      signatures.add(
        await _payloadSigner(
          account,
          payload,
          CitizenQrActions.citizenOccupy,
          context,
        ),
      );
    }
    return signatures;
  }

  Future<void> bindBackupsTo(
    BuildContext context,
    String cid,
    List<String> backups, {
    ValueChanged<String>? onProgress,
  }) async {
    onProgress?.call('正在核对链上绑定');
    final binding = await _identityTransaction
        .fetchSelfRebindAuthorizationContext(cid);
    final wallet = await _getWalletState().result;
    if (binding.backups.isNotEmpty ||
        wallet.defaultAccount?.accountId != binding.currentAccountId) {
      throw const AccountSecurityException('主账户或绑定状态已变化');
    }
    _requireBindingWallets(wallet, binding.currentAccountId, backups);
    _identityTransaction.checkWalletCall(
      binding,
      IdentityWalletCall.bindBackups,
      cid,
      backups: backups,
    );
    if (!context.mounted) return;
    final signatures = await _authorizeBackups(
      cid,
      binding,
      backups,
      context,
      onProgress: onProgress,
    );
    if (!context.mounted) return;
    final signingWallet = await _getWalletState().result;
    if (signingWallet.defaultAccount?.accountId != binding.currentAccountId) {
      throw const AccountSecurityException('主账户已变化，请重新选择');
    }
    _requireBindingWallets(signingWallet, binding.currentAccountId, backups);
    if (!context.mounted) return;
    onProgress?.call('等待主账户签名并提交');
    final receipt = await _identityTransaction.bindBackups(
      cidNumber: cid,
      binding: binding,
      backups: backups,
      signatures: signatures,
      externalSigning: (pending) =>
          _identityQr(context, pending, onProgress: onProgress),
    );
    onProgress?.call('交易已确认，正在更新绑定');
    await _refreshCidBinding(cid, binding.genesisHash, receipt);
  }

  Future<
    ({
      SelfRebindAuthorizationContext binding,
      String submitter,
      Uint8List signature,
    })
  >
  authorizeDualRebind(
    BuildContext context,
    String cid,
    int slot,
    String address,
    String signer, {
    ValueChanged<String>? onProgress,
  }) async {
    onProgress?.call('正在核对链上绑定');
    final binding = await _identityTransaction
        .fetchSelfRebindAuthorizationContext(cid);
    final wallet = await _getWalletState().result;
    if (!binding.accounts.contains(wallet.defaultAccount?.accountId) ||
        binding.accounts.length != 3 ||
        slot < 0 ||
        slot > 2 ||
        binding.accounts.contains(address)) {
      throw const AccountSecurityException('当前绑定或新地址不正确');
    }
    _requireWalletsAfterRebind(wallet, binding.accounts, slot, address);
    final remaining = [...binding.accounts]..removeAt(slot);
    if (!remaining.remove(signer)) {
      throw const AccountSecurityException('必须由另外两个绑定账户签名');
    }
    _identityTransaction.checkWalletCall(
      binding,
      IdentityWalletCall.dualRebind,
      cid,
      slot: slot,
      target: address,
    );
    final payload = CitizenIdentityTransaction.buildRebindAuthorization(
      genesisHash: binding.genesisHash,
      cidNumber: cid,
      currentAccountId: binding.accounts[slot],
      newAccountId: address,
      accounts: binding.accounts,
      expiresAt: binding.expiresAt!,
      slot: slot,
      dual: true,
    );
    if (!context.mounted) throw const AccountSecurityException('签名页已关闭');
    onProgress?.call('等待第一个钱包签名');
    final signature = await _payloadSigner(
      signer,
      payload,
      CitizenQrActions.cidRebind,
      context,
    );
    return (
      binding: binding,
      submitter: remaining.single,
      signature: signature,
    );
  }

  Future<void> submitDualRebind(
    BuildContext context,
    String cid,
    int slot,
    String address,
    ({
      SelfRebindAuthorizationContext binding,
      String submitter,
      Uint8List signature,
    })
    proof, {
    ValueChanged<String>? onProgress,
  }) async {
    onProgress?.call('正在复核链上绑定');
    final current = await _identityTransaction
        .fetchSelfRebindAuthorizationContext(cid);
    if (!listEquals(current.accounts, proof.binding.accounts) ||
        !listEquals(current.genesisHash, proof.binding.genesisHash)) {
      throw const AccountSecurityException('CID 绑定已变化，请重新签名');
    }
    final wallet = await _getWalletState().result;
    if (!current.accounts.contains(wallet.defaultAccount?.accountId)) {
      throw const AccountSecurityException('当前钱包已变化，请重新签名');
    }
    _requireWalletsAfterRebind(wallet, current.accounts, slot, address);
    if (!context.mounted) return;
    final genesis = '0x${_bytesToHex(current.genesisHash)}';
    final pending = await _stage(
      genesis,
      cid,
      current.accounts,
      slot,
      address,
      wallet,
    );
    if (pending != null) _submittingChanges.add(pending);
    try {
      await _requireOriginalDirectory(wallet, pending, genesis, cid);
      onProgress?.call('等待第二个钱包签名并提交');
      final receipt = await _identityTransaction.dualRebind(
        cidNumber: cid,
        binding: proof.binding,
        slot: slot,
        submitter: proof.submitter,
        newAccountId: address,
        otherSignature: proof.signature,
        externalSigning: (pending) =>
            _identityQr(context, pending, onProgress: onProgress),
      );
      onProgress?.call('交易已确认，正在更新绑定');
      if (pending != null) {
        await _rememberBindingReceipt(cid, genesis, receipt);
        return await _applyChange(pending);
      }
      await _refreshCidBinding(cid, current.genesisHash, receipt);
    } finally {
      if (pending != null) _submittingChanges.remove(pending);
    }
  }

  Future<String?> _identityQr(
    BuildContext context,
    CitizenTransactionExternalSigningPending pending, {
    ValueChanged<String>? onProgress,
  }) async {
    if (!context.mounted) return null;
    onProgress?.call('等待交易钱包扫码签名');
    final response = await showCitizenSdkQrResponse(
      context,
      request: pending.qrRequest,
              executionId: pending.executionId,
      expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000),
    );
    if (response != null) onProgress?.call('交易已签名，正在提交并核验最终结果');
    return response;
  }

  Future<void> _refreshCidBinding(
    String cid,
    Uint8List genesisHash,
    AppBindingReceipt receipt,
  ) async {
    final genesis = '0x${_bytesToHex(genesisHash)}';
    await _rememberBindingReceipt(cid, genesis, receipt);
    final wallet = await _getWalletState().result;
    final defaultId = wallet.defaultAccount?.accountId;
    if (defaultId == null) throw const AccountSecurityException('当前用户已变化');
    final binding = await _chainReader.readBindingByCidNumber(cid);
    if (binding == null ||
        !binding.accounts.map(citizenAccountIdFromBytes).contains(defaultId)) {
      throw const AccountSecurityException('当前用户已变化');
    }
    final identity = await _chainReader.readByAccountId(
      defaultId,
      at: binding.block,
    );
    if (identity == null) throw const AccountSecurityException('身份尚未同步');
    final latest = IdentityBinding(
      genesisHash: genesis,
      chainId: _chainIdForGenesis(genesis),
      cidNumber: cid,
      accountId: defaultId,
    );
    await _finishFinalizedBinding(latest, identity: identity);
    await _reportPendingBinding(latest);
  }

  // 旧版本没有保存发起时的目录版本。只处理当前第一钱包的历史 CID，
  // 先确认旧账户已解绑，再由本人决定是否更改现有排序。
  Future<void> _repairPreviousChange(
    Future<bool?> Function(String, String) select,
  ) async {
    final network = _registrationNetwork;
    if (network == null || _walletSdk == null) return;
    final state = await _getWalletState().result;
    final first = state.defaultAccount?.accountId;
    if (first == null) return;
    final known = await _accountSecurity.readIdentityBindingForAccountId(first);
    final saved = await _badgeSnapshotStore.readForAccountId(first);
    final cid = known?.cidNumber ?? saved?.identity?.cidNumber;
    if (cid == null) {
      // SDK 已换首位但本机尚未写入身份时，仅凭该账户的最终绑定恢复。
      final actual = await _chainReader.readByAccountId(first);
      if (actual == null || actual.binding?.accountIdText != first) return;
      final original = await _accountSecurity.readIdentityBindingForCid(
        actual.cidNumber,
      );
      if (original != null &&
          original.accountId != first &&
          (await _getWalletState().result).revision == state.revision) {
        await refreshFinalizedState();
      }
      return;
    }
    if (known != null && known.genesisHash != network.genesisHash) return;
    final key = _changeKey(network.genesisHash, cid);
    if (await _bindingReportStore.read(key) != null) return;
    final head = await _getFinalizedHead();
    final binding = await _chainReader.readBindingByCidNumber(cid, at: head);
    if (binding == null) return;
    final ids = binding.accounts.map(citizenAccountIdFromBytes).toList();
    if (ids.contains(first)) {
      final cached = saved?.identity?.binding?.accounts
          .map(citizenAccountIdFromBytes)
          .toList();
      if (ids.first == first &&
          (!listEquals(known?.walletAccounts, ids) ||
              !listEquals(cached, ids))) {
        await refreshFinalizedState();
      }
      return;
    }
    final target = _findAccount(state, ids.first);
    if (target == null ||
        await _chainReader.readByAccountId(first, at: head) != null) {
      return;
    }
    final latest = await _getWalletState().result;
    if (latest.revision != state.revision ||
        latest.defaultAccount?.accountId != first) {
      return;
    }
    final agreed = await select(cid, target.cc58Address);
    if (agreed == null) return;
    if (await _bindingReportStore.read(key) != null) return;
    final raw = await _stage(
      network.genesisHash,
      cid,
      [first, ...ids.skip(1)],
      0,
      target.accountId,
      state,
      allowReorder: agreed,
    );
    if (raw != null) await _applyChange(raw);
  }

  String _changeKey(String genesis, String cid) =>
      'identity-change:${_chainIdForGenesis(genesis)}:$genesis:$cid';

  // 只记录公开账户及钱包版本。恢复只查最终绑定，不重发交易。
  Future<String?> _stage(
    String genesis,
    String cid,
    List<String> old,
    int slot,
    String target,
    CitizenWalletState before, {
    bool allowReorder = true,
  }) async {
    if (_walletSdk == null) return null;
    final raw = jsonEncode({
      'genesis': genesis,
      'cid': cid,
      'old': old,
      'target': target,
      'slot': slot,
      'revision': before.revision.toString(),
      'first': allowReorder ? before.defaultAccount?.accountId : null,
      'created': DateTime.now().millisecondsSinceEpoch,
    });
    final key = _changeKey(genesis, cid);
    final existing = await _bindingReportStore.read(key);
    if (!await _bindingReportStore.compareAndSet(
      key,
      expected: existing,
      next: raw,
    )) {
      throw const AccountSecurityException('换绑记录已更新，请核对身份');
    }
    _pendingChanges = true;
    return raw;
  }

  // 持久化期间也可能发生手动切换。提交前再次比较，防止 SDK 按新用户的版本冻结目录。
  Future<void> _requireOriginalDirectory(
    CitizenWalletState before,
    String? pending,
    String genesis,
    String cid,
  ) async {
    final now = await _getWalletState().result;
    if (now.revision == before.revision &&
        now.defaultAccount?.accountId == before.defaultAccount?.accountId) {
      return;
    }
    if (pending != null) {
      await _bindingReportStore.compareAndSet(
        _changeKey(genesis, cid),
        expected: pending,
        next: null,
      );
    }
    throw const AccountSecurityException('钱包顺序已变化，请重新选择');
  }

  final _submittingChanges = <String>{};
  bool _pendingChanges = true;
  bool _checkingChanges = false;
  final _applyingChanges = <String, Future<void>>{};

  Future<void> _applyChange(String raw) => _applyingChanges.putIfAbsent(
    raw,
    () => _applyVerifiedChange(raw).whenComplete(() {
      _applyingChanges.remove(raw);
    }),
  );

  Future<void> _applyVerifiedChange(String raw) async {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final cid = data['cid'] as String;
    final genesis = data['genesis'] as String;
    final key = _changeKey(genesis, cid);
    final old = List<String>.from(data['old'] as List);
    final slot = data['slot'] as int;
    final previous = old[slot];
    final expected = [...old]..[slot] = data['target'] as String;
    final target = expected.first;
    final block = await _getFinalizedHead();
    final identity = await _chainReader.readByCidNumber(cid, at: block);
    if (identity == null ||
        !listEquals(
          identity.binding?.accounts.map(citizenAccountIdFromBytes).toList(),
          expected,
        )) {
      if (DateTime.now().millisecondsSinceEpoch - (data['created'] as int) >
          86400000) {
        await _bindingReportStore.compareAndSet(key, expected: raw, next: null);
      }
      throw const AccountSecurityException('尚未核实最新绑定，请勿重复提交');
    }
    final removed = await _chainReader.readByAccountId(previous, at: block);
    Future<void> check() async {
      if (await _bindingReportStore.read(key) != raw) {
        throw const AccountSecurityException('换绑记录已变化');
      }
    }

    await check();
    final state = await _getWalletState().result;
    final ids = state.accounts.map((a) => a.accountId).toList();
    if (!ids.contains(target)) throw const AccountSecurityException('钱包目录已变化');
    final order = reboundWalletOrder(
      ids,
      previous,
      target,
      slot == 0 && data['first'] == previous
          ? BigInt.parse(data['revision'] as String)
          : null,
      state.revision,
    );
    if (order != null) {
      final result = await _walletSdk!
          .reorderAccounts(expectedRevision: state.revision, accountIds: order)
          .result;
      if (result.defaultAccount?.accountId != target) {
        throw const AccountSecurityException('钱包顺序尚未同步');
      }
    }
    await check();
    final revision = _accountSecurity.revision.value;
    bool current() => _accountSecurity.revision.value == revision;
    await _badgeSnapshotStore.writeVerified(
      accountId: previous,
      identity: removed,
      isCurrent: current,
    );
    _sessionProvider.invalidateAccount(previous);
    final latest = await _getWalletState().result;
    final binding = IdentityBinding(
      genesisHash: genesis,
      chainId: _chainIdForGenesis(genesis),
      cidNumber: cid,
      accountId: target,
      walletAccounts: expected,
    );
    if (latest.defaultAccount?.accountId == target) {
      Future<void> guard() async {
        await check();
        final now = await _getWalletState().result;
        if (now.revision != latest.revision ||
            now.defaultAccount?.accountId != target) {
          throw const AccountSecurityException('当前用户已变化');
        }
      }

      await _finishFinalizedBinding(
        binding,
        identity: identity,
        requireCurrent: guard,
      );
      if (current()) {
        _currentUserContext.invalidate();
        _accountSecurity.notifyIdentityBindingChanged();
      }
      await guard();
      // 本机已核实并落盘。设备上报使用独立回执，不重复切换钱包或重写身份。
      await _bindingReportStore.compareAndSet(key, expected: raw, next: null);
      await _reportPendingBinding(binding);
      return;
    } else {
      // 切换用户后只更新原 CID 的公开资料，不激活其聊天或登录会话。
      await check();
      await _accountSecurity.activateIdentityBinding(
        genesisHash: genesis,
        chainId: binding.chainId,
        cidNumber: cid,
        accountId: target,
        finalizedAccounts: expected,
        notify: false,
      );
      await _badgeSnapshotStore.writeVerified(
        accountId: target,
        identity: identity,
        isCurrent: current,
      );
    }
    if (current()) {
      _currentUserContext.invalidate();
      _accountSecurity.notifyIdentityBindingChanged();
    }
    await _bindingReportStore.compareAndSet(key, expected: raw, next: null);
  }

  String _bindingReceiptKey(String cid, String chain, String genesisHash) =>
      jsonEncode(['binding_receipt', cid, chain, genesisHash]);

  Future<void> _rememberBindingReceipt(
    String cid,
    String genesisHash,
    AppBindingReceipt receipt,
  ) async {
    final chain = _chainIdForGenesis(genesisHash);
    if (chain == null) throw const RegistrationException('登记链 ID 缺失');
    final storage = _bindingReportStore;
    final key = _bindingReceiptKey(cid, chain, genesisHash);
    final previous = await storage.read(key);
    final next = jsonEncode({
      'tx_hash': receipt.txHash,
      'block_hash': receipt.blockHash,
      'signer': receipt.signer,
    });
    if (!await storage.compareAndSet(key, expected: previous, next: next) &&
        await storage.read(key) != next) {
      throw const RegistrationException('换绑回执保存失败，请刷新身份后重试');
    }
  }

  Future<void> _reportPendingBinding(IdentityBinding binding) async {
    final chain = _registrationChainId(binding);
    if (chain == null) return;
    final storage = _bindingReportStore;
    final key = _bindingReceiptKey(
      binding.cidNumber,
      chain,
      binding.genesisHash,
    );
    final raw = await storage.read(key);
    if (raw == null) return;
    final decoded = jsonDecode(raw);
    if (decoded case {
      'tx_hash': final String tx,
      'block_hash': final String block,
      'signer': final String signer,
    }) {
      await _accountSecurity.registerMlsDeviceForBinding(
        binding,
        createUser: (
          chainId: chain,
          genesisHash: binding.genesisHash,
          bindingTransaction: (txHash: tx, blockHash: block, signer: signer),
        ),
      );
      await storage.compareAndSet(key, expected: raw, next: null);
      _sessionProvider.invalidateAccount(binding.accountId);
    } else {
      throw const RegistrationException('换绑回执无效');
    }
  }

  /// 注册身份前的自付能力测算:返回门槛与该账户当前余额(均为**分**)。 / Self-payment capacity measurement before registration: return threshold and the current balance of the account (both ** points**).
  ///
  /// 门槛 = 链上 `OnchainMinFee + ExistentialDeposit`,两个数都现取自链上 metadata—— / Threshold = on-chain `OnchainMinFee + ExistentialDeposit`, both numbers are now taken from on-chain metadata--
  /// 交易费常量真源恒在区块链常量库,App 侧不留任何副本。余额走 `forceFresh` 绕开块内 / The transaction fee constant true source is always in the blockchain constant library, and there is no copy left on the App side. The balance goes `forceFresh` to bypass the block
  /// 缓存,否则会拿到充值前的旧值,把刚充完钱的用户又踢回充值页。 / Cache, otherwise you will get the old value before recharging, and kick the users who have just recharged back to the recharge page.
  ///
  /// 链读失败**不吞**:上抛给调用方 fail-closed 处理,绝不静默当成「余额不足」或「充足」。 / Chain reading failure **no swallowing**: throw it to the caller fail-closed processing, never silently regard it as "insufficient balance" or "sufficient".
  Future<({BigInt requiredFen, BigInt balanceFen})>
  fetchRegistrationAffordability(String bindAccountId) async {
    final fees = await _getFeeSnapshot();
    final requiredFen = fees.minimumSelfPayFen;
    final balance = await _getAccountBalance(bindAccountId);
    return (requiredFen: requiredFen, balanceFen: balance.freeFen);
  }

  Future<IdentityBinding> _bindingForFinalizedIdentity(
    FinalizedIdentity resolved,
  ) async {
    final snapshot = resolved.snapshot;
    if (snapshot == null) {
      throw const AccountSecurityException('当前无已注册身份，无法解析MLS设备绑定');
    }
    final genesisHash = await _getGenesisHash();
    if (!RegExp(r'^0x[0-9a-f]{64}$').hasMatch(genesisHash)) {
      throw const AccountSecurityException('创世哈希无效，禁止激活当前身份绑定');
    }
    return IdentityBinding(
      genesisHash: genesisHash,
      chainId: _registrationNetwork?.genesisHash == genesisHash
          ? _registrationNetwork?.chainId
          : null,
      cidNumber: snapshot.cidNumber,
      accountId: resolved.accountId,
    );
  }

  /// 收敛finalized公开绑定；MLS由共用准备入口离线准备，不在身份写回中创建。 / Convergence finalized public binding; MLS is prepared offline by the shared preparation entrance and is not created in the identity writeback.
  Future<void> _finishResolvedBinding(FinalizedIdentity resolved) async {
    await _finishFinalizedBinding(
      await _bindingForFinalizedIdentity(resolved),
      identity: resolved.snapshot,
    );
  }

  /// 同步已核实的默认账户身份，并补齐已换绑原设备的服务端绑定。 / Synchronize the verified default account identity and complete the server binding of the original device that has been changed.
  /// 公民服务门禁复用注册收尾的同一实现，避免缓存缺失被误判为未注册。 / The CitizenServe gate reuses the same implementation as registration completion, preventing a missing cache from being mistaken for an unregistered identity.
  Future<void> _applyVerifiedIdentity(FinalizedIdentity resolved) async {
    await _identityResolver.assertCurrent(resolved);
    if (resolved.snapshot == null) {
      final previous = await _badgeSnapshotStore.readForAccountId(
        resolved.accountId,
      );
      await _identityResolver.assertCurrent(resolved);
      // 持久保存已核实未注册的事实；不删除钱包或同CID业务历史。 / Persistently save the fact that has been verified and not registered; do not delete the wallet or the same CID business history.
      await _badgeSnapshotStore.writeVerified(
        accountId: resolved.accountId,
        identity: null,
        isCurrent: () =>
            resolved.identityRevision == null ||
            _accountSecurity.revision.value == resolved.identityRevision,
      );
      await _identityResolver.assertCurrent(resolved);
      // 同一账户的未注册事实没变，不再广播身份变化、重建注册页背景。 / The unregistered fact of the same account has not changed, and the identity change will no longer be broadcast and the background of the registration page will be rebuilt.
      if (previous?.verified == true && previous?.identity == null) return;
      _currentUserContext.invalidate();
      _sessionProvider.invalidateAccount(resolved.accountId);
      _accountSecurity.notifyIdentityBindingChanged();
      return;
    }
    await _identityResolver.assertCurrent(resolved);
    final binding = await _bindingForFinalizedIdentity(resolved);
    await _identityResolver.assertCurrent(resolved);
    // 同步收尾每个异步边界继续核对原默认账户/钱包代次；本步骤自身会改变绑定代次。 / At every asynchronous boundary during synchronization completion, recheck the original default account and wallet generation; this step itself changes the binding generation.
    Future<void> requireWallet() async {
      final state = await _getWalletState().result;
      if (state.defaultAccount?.accountId != resolved.accountId ||
          (resolved.walletRevision != null &&
              state.revision != resolved.walletRevision)) {
        throw const AccountSecurityException(
          '当前用户已变化，请重试',
          code: 'identityChanged',
        );
      }
    }

    await _finishFinalizedBinding(
      binding,
      identity: resolved.snapshot,
      existingRuntimeOnly: true,
      requireCurrent: requireWallet,
    );
    try {
      await requireWallet();
      await _reportPendingBinding(binding);
    } on Object {
      AppLog.d('identity_binding_report_pending');
    }
  }

  /// finalized只推进公开身份和失效代次；不派生材料，不登记设备或请求钱包授权。 / Finalized only promotes public identity and invalidation; does not derive materials, does not register equipment or request wallet authorization.
  Future<void> _finishFinalizedBinding(
    IdentityBinding current, {
    CitizenIdentityChainSnapshot? identity,
    bool existingRuntimeOnly = false,
    Future<void> Function()? requireCurrent,
  }) async {
    var bindingChanged = false;
    try {
      await requireCurrent?.call();
      // 已有完整身份优先；注册收尾仅在没有同代次完整快照时构造匿名展示。 / Prefer an existing complete identity; registration completion constructs an anonymous display only when no complete snapshot for the same generation exists.
      final saved = await _badgeSnapshotStore.readForAccountId(
        current.accountId,
      );
      await requireCurrent?.call();
      final known = saved?.identity;
      final display =
          identity ??
          (known?.cidNumber == current.cidNumber
              ? known
              : null) ??
          CitizenIdentityChainSnapshot(
            cidNumber: current.cidNumber,
            accountId: Uint8List.fromList([
              for (var i = 2; i < current.accountId.length; i += 2)
                int.parse(current.accountId.substring(i, i + 2), radix: 16),
            ]),
            votingIdentity: null,
          );
      Future<void> publishDisplay() async {
        await requireCurrent?.call();
        final revision = _accountSecurity.revision.value;
        await _badgeSnapshotStore.writeVerified(
          accountId: current.accountId,
          identity: display,
          isCurrent: () => _accountSecurity.revision.value == revision,
        );
        await requireCurrent?.call();
        if (bindingChanged ||
            saved?.verified == true && saved?.identity == null) {
          _currentUserContext.invalidate();
        }
      }

      final previous = await _accountSecurity.readIdentityBindingForCid(
        current.cidNumber,
      );
      await requireCurrent?.call();
      if (previous != null &&
          previous.genesisHash == current.genesisHash &&
          previous.chainId == current.chainId &&
          previous.cidNumber == current.cidNumber &&
          previous.accountId == current.accountId &&
          (identity?.binding == null || listEquals(previous.walletAccounts,
              identity!.binding!.accounts.map(citizenAccountIdFromBytes).toList()))) {
        await publishDisplay();
        return;
      }
      await _accountSecurity.activateIdentityBinding(
        genesisHash: current.genesisHash,
        chainId: current.chainId,
        cidNumber: current.cidNumber,
        accountId: current.accountId,
        finalizedAccounts:
            identity?.binding?.accounts
                .map(citizenAccountIdFromBytes)
                .toList() ??
            const [],
        // 展示写入后由本次完整同步统一广播，避免中途被视为未注册。 / After the display is written, it will be broadcasted completely synchronously to avoid being considered unregistered in the middle.
        notify: false,
      );
      bindingChanged = true;
      await publishDisplay();
      await requireCurrent?.call();
      if (previous != null) {
        _sessionProvider.invalidateAccount(previous.accountId);
      }
      final serviceUser = (await _accountSecurity.readIdentityBindingForCid(
        current.cidNumber,
      ))?.userIdentity;
      if (serviceUser != null) {
        SquareApiClient.activateFinalizedBinding(
          user: serviceUser,
          accountId: current.accountId,
        );
      }
      // 公开同步只通知已经存在的聊天实例，不能为刷新身份创建MLS运行态。 / Public synchronization only notifies the existing chat instance, and cannot create an MLS running state for refreshing the identity.
      await requireCurrent?.call();
      await _onChatBindingChanged(current, existingOnly: existingRuntimeOnly);
      await requireCurrent?.call();
    } finally {
      if (bindingChanged) {
        _currentUserContext.invalidate();
        // 业务绑定和展示均收尾后统一广播；失败也使已变更绑定的旧缓存失效。 / Broadcast once after both the business binding and display are complete; failures also invalidate old caches for bindings that have already changed.
        _accountSecurity.notifyIdentityBindingChanged();
      }
    }
  }

  static String _bytesToHex(List<int> bytes) {
    const alphabet = '0123456789abcdef';
    final output = StringBuffer();
    for (final byte in bytes) {
      output
        ..write(alphabet[(byte >> 4) & 0x0f])
        ..write(alphabet[byte & 0x0f]);
    }
    return output.toString();
  }

  Future<FinalizedIdentity> _requireFinalizedBinding({
    required String cidNumber,
    required String accountId,
  }) async {
    final state = await _getWalletState().result;
    final account = _findAccount(state, accountId);
    if (account == null) throw const AccountSecurityException('所选注册账户已变化');
    final resolved = state.defaultAccount?.accountId == accountId
        ? await _identityResolver.resolve()
        : FinalizedIdentity(
            accountId: accountId,
            accountAddress: account.cc58Address,
            snapshot: await _chainReader.readByAccountId(accountId),
          );
    final snapshot = resolved?.snapshot;
    if (resolved == null ||
        snapshot == null ||
        snapshot.cidNumber != cidNumber ||
        resolved.accountId != accountId) {
      throw const AccountSecurityException('finalized CID 当前绑定与预期不一致');
    }
    return resolved;
  }

  final Map<String, FinalizedRegistration> _registrationFinalized = {};

  /// 锁定钱包代际及默认账户；切换或移除账户后不借其他账户继续签名。 / Pinned wallet intergenerational and default accounts; after switching or removing the account, do not use other accounts to continue to sign.
  Future<Future<void> Function()> registrationGuard(
    String accountId, {
    List<String> backups = const [],
  }) async {
    final initial = await _getWalletState().result;
    if (_findAccount(initial, accountId) == null) {
      throw const AccountSecurityException('注册账户不存在');
    }
    return () async {
      final state = await _getWalletState().result;
      if (state.revision == initial.revision + BigInt.one &&
          state.defaultAccount?.accountId == accountId &&
          initial.defaultAccount?.accountId != accountId) {
        final binding = await _chainReader.readByAccountId(accountId);
        if (binding?.binding?.accountIdText == accountId &&
            listEquals(
              binding?.binding?.backups.map(citizenAccountIdFromBytes).toList(),
              backups,
            )) {
          return;
        }
      }
      if (state.revision != initial.revision ||
          state.defaultAccount?.accountId !=
              initial.defaultAccount?.accountId ||
          _findAccount(state, accountId) == null) {
        throw const AccountSecurityException('注册期间钱包账户已变化');
      }
    };
  }

  Future<String> registrationChainScope() => _getGenesisHash();

  /// 钱包创建或导入完成后，已有链身份直接准备服务端用户。
  Future<void> completeExistingUser(
    CitizenWalletState wallet,
    RegistrationStore store,
    CitizenSdk sdk, {
    FinalizedIdentity? verifiedIdentity,
  }) async {
    final account = wallet.defaultAccount;
    if (account == null) return;
    final verified = verifiedIdentity ?? await _identityResolver.resolve();
    if (verified?.accountId != account.accountId) {
      return;
    }
    final resolved = verified!;
    if (resolved.walletRevision != wallet.revision) return;
    await synchronizeIdentity(resolved);
    if (resolved.snapshot == null) return;
    final registration = await readRegistrationIdentity(account.accountId);
    if (registration == null) return;
    final latest = await _getWalletState().result;
    if (latest.defaultAccount?.accountId != account.accountId ||
        latest.revision != wallet.revision) {
      return;
    }
    await _completeServiceEnrollment(
      registration,
      _sessionProvider,
      store,
      sdk,
    );
  }

  Future<bool> resumeServiceEnrollment(
    CitizenWalletState wallet,
    RegistrationStore store,
    CitizenSdk sdk,
  ) async {
    final account = wallet.defaultAccount;
    final network = _registrationNetwork;
    if (account == null || network == null) return false;
    final result = await store.pendingEnrollment(
      network.genesisHash,
      account.accountId,
    );
    if (result == null || result.chainId != network.chainId) return false;

    Future<void> requireWallet() async {
      final current = await _getWalletState().result;
      if (current.revision != wallet.revision ||
          current.defaultAccount?.accountId != account.accountId) {
        throw const RegistrationException('当前用户已变化，请重试');
      }
    }

    await requireWallet();
    await _finishFinalizedBinding(
      result.binding,
      requireCurrent: requireWallet,
    );
    await _completeServiceEnrollment(result, _sessionProvider, store, sdk);
    return true;
  }

  String? _registrationChainId(IdentityBinding binding) =>
      _chainIdForGenesis(binding.genesisHash);

  String? _chainIdForGenesis(String genesisHash) {
    final network = _registrationNetwork;
    if (network == null) return null;
    if (network.genesisHash != genesisHash) {
      throw const RegistrationException('身份登记结果与 SDK 所连接的链不一致');
    }
    return network.chainId;
  }

  /// 恢复只查询finalized双向绑定；链读失败直接上抛，不伪装未注册。 / Restore only query finalized two-way binding; chain reading failure directly up, no disguise unregistered.
  Future<FinalizedRegistration?> readRegistrationIdentity(
    String accountId, {
    List<String> backups = const [],
  }) async {
    final state = await _getWalletState().result;
    final account = _findAccount(state, accountId);
    if (account == null) throw const AccountSecurityException('注册账户已移除');
    final snapshot = await _chainReader.readByAccountId(accountId);
    if (snapshot == null) return null;
    if (backups.isNotEmpty &&
        (snapshot.binding?.accountIdText != accountId ||
            !listEquals(
              snapshot.binding?.backups.map(citizenAccountIdFromBytes).toList(),
              backups,
            ))) {
      throw const AccountSecurityException('已有 CID 与本次注册的三账户名单不一致');
    }
    final binding = await _bindingForFinalizedIdentity(
      FinalizedIdentity(
        accountId: accountId,
        accountAddress: account.cc58Address,
        snapshot: snapshot,
      ),
    );
    final saved = _registrationFinalized[accountId];
    return FinalizedRegistration(
      binding: binding,
      chainId: _registrationChainId(binding),
      blockHash: saved?.binding.cidNumber == binding.cidNumber
          ? saved!.blockHash
          : (await _getFinalizedHead()).hash,
      txHash: saved?.binding.cidNumber == binding.cidNumber
          ? saved?.txHash
          : null,
    );
  }

  /// 原交易入口内部生成CID、签名和finalized；编排消费真实公开结果。 / Generate CID, signature and finalized inside the original transaction entrance; arrange the real public results of consumption.
  Future<FinalizedRegistration> registerCid({
    required BuildContext? context,
    required String institution,
    required String accountId,
    List<String> backups = const [],
    required Future<void> Function(Map<String, dynamic>) onCheckpoint,
  }) async {
    var executionStarted = false;
    _registrationCheckpoint = (checkpoint) async {
      // executing必须先持久化再进入SDK；一旦进入该阶段，任何未知失败都禁止重发。 / Executing must be persistent before entering the SDK; once entering this stage, any unknown failure is prohibited from re-sending.
      if (checkpoint['state'] == 'executing') executionStarted = true;
      await onCheckpoint(checkpoint);
    };
    try {
      await registerAnonymousCid(
        context: context,
        institution: institution,
        bindAccountId: accountId,
        backups: backups,
      );
      return _registrationFinalized[accountId] ??
          (throw const AccountSecurityException('finalized注册证据未保存'));
    } catch (_) {
      if (!executionStarted) throw const RegistrationBeforeBroadcastException();
      rethrow;
    } finally {
      _registrationCheckpoint = null;
    }
  }

  Future<bool> canRetryRegistration(Map<String, dynamic>? checkpoint) async {
    if (checkpoint == null) return false;
    if ({
      'prepared',
      'cancelled_before_broadcast',
    }.contains(checkpoint['state'])) {
      return true;
    }
    final history = _history;
    if (history == null || checkpoint['execution_id'] is! String) return false;
    var page = await history.syncTransactionHistory();
    final visited = <String>{};
    for (var count = 0; count < 100; count++) {
      final matching = page.records
          .where(
            (item) =>
                item.executionId == checkpoint['execution_id'] &&
                item.sourceAccountId == checkpoint['account_id'] &&
                item.callDataHash == checkpoint['call_data_hash'],
          )
          .toList();
      if (matching.length > 1) return false;
      if (matching.length == 1) {
        return matching.single.status ==
                CitizenTransactionHistoryStatus.poolRejected ||
            matching.single.status ==
                CitizenTransactionHistoryStatus.finalizedFailed;
      }
      final cursor = page.nextBeforeExecutionId;
      if (cursor == null || !visited.add(cursor)) return false;
      page = await history.getTransactionHistory(beforeExecutionId: cursor);
    }
    return false;
  }

  /// 列出可作换绑目标的本地账户(当前身份账户以外的全部账户)。 / List the local accounts that can be used as the target of rebinding (all accounts other than the current identity account).
  Future<List<CitizenWalletStateAccount>> listRebindTargets() async {
    final state = await _getWalletState().result;
    final defaultAccount = state.defaultAccount;
    if (defaultAccount == null) return const <CitizenWalletStateAccount>[];
    // 打开目标列表只读本机账户；实际提交换绑时才执行身份验真。 / Open the target list to read only the local account; the identity verification will only be performed when the actual binding is submitted.
    final currentIdentityAccountId = defaultAccount.accountId;
    return state.accounts
        .where((account) => account.accountId != currentIdentityAccountId)
        .toList(growable: false);
  }

  /// 返回本机目录，由每个绑定槽位筛选所需类型。 / Read the local catalog for filtering by binding slot.
  Future<List<CitizenWalletStateAccount>> listBindableAccounts() async {
    return (await _getWalletState().result).accounts;
  }

  static CitizenWalletStateAccount _requireBindingWallet(
    CitizenWalletState state,
    String accountId,
    int slot,
  ) {
    final account = _findAccount(state, accountId);
    if (account == null || !_canBindWallet(account, slot)) {
      throw AccountSecurityException(
        slot == 0 ? '主账户必须是本机热钱包或已导入的冷钱包' : '副账户必须是已导入的冷钱包',
      );
    }
    return account;
  }

  static bool _canBindWallet(CitizenWalletStateAccount account, int slot) =>
      account.signMode == CitizenWalletSignMode.cold ||
      slot == 0 && account.signMode == CitizenWalletSignMode.hot;

  static void _requireBindingWallets(
    CitizenWalletState state,
    String main,
    List<String> backups,
  ) {
    if (backups.length != 2 || {main, ...backups}.length != 3) {
      throw const AccountSecurityException('主账户和两个副账户必须各不相同');
    }
    _requireBindingWallet(state, main, 0);
    _requireBindingWallet(state, backups[0], 1);
    _requireBindingWallet(state, backups[1], 2);
  }

  static void _requireWalletsAfterRebind(
    CitizenWalletState state,
    List<String> accounts,
    int slot,
    String target,
  ) {
    for (final (index, account) in accounts.indexed) {
      _requireBindingWallet(state, index == slot ? target : account, index);
    }
  }

  static CitizenWalletStateAccount? _findAccount(
    CitizenWalletState state,
    String accountId,
  ) {
    for (final account in state.accounts) {
      if (account.accountId == accountId) return account;
    }
    return null;
  }

  /// 把三段行政区码预 join 成「省·市·镇」展示串;省码空则返回空串。 / Pre-join the three-section administrative code into a "provincial, city and town" display string; if the provincial code is empty, it will return to the empty string.
  ///
  /// [formatAreaPath] 内部字典缺失会回退显 code(绝不崩、绝不空);再包一层 / [formatAreaPath] Missing internal dictionary will replay code (nevent collapse, never empty); wrap another layer
  /// 兜底防字典异常,避免选区展示阻断整卡。 / Guard against dictionary errors so constituency display cannot block the entire card.
  Future<String> _resolveDistrict(
    String province,
    String city,
    String town,
  ) async {
    if (province.isEmpty) return '';
    try {
      return await formatAreaPath(
        _divisionStore,
        provinceName: provinceDisplayNameByCode(province),
        provinceCode: province,
        cityCode: city,
        townCode: town,
      );
    } catch (e) {
      AppLog.d('myid area path resolve failed: $e');
      return [
        provinceDisplayNameByCode(province),
        city,
        town,
      ].where((s) => s.isNotEmpty).join(' · ');
    }
  }

  MyIdStatus _deriveStatus(_VotingIdentity identity) {
    if (identity.citizenStatus == _CitizenStatus.revoked) {
      return MyIdStatus.revoked;
    }
    final today = _dateInt(_nowProvider());
    if (today < identity.passportValidFrom) return MyIdStatus.notYetValid;
    if (today > identity.passportValidUntil) return MyIdStatus.expired;
    return MyIdStatus.normal;
  }

  /// 解码链上 `VotingIdentity<BlockNumber>`,字段序与 / Decoding `VotingIdentity<BlockNumber>` on the decoding chain, field order and
  /// `citizenchain/runtime/other/identity/src/lib.rs` 逐字节一致: / Matches citizenchain/runtime/other/identity/src/lib.rs byte for byte:
  /// passport_valid_from(u32) + passport_valid_until(u32) + citizen_status(u8) + residence_省/市/镇码 / passport_valid_from (u32) + passport_valid_until (u32) + citizen_status (u8) + residence province/city/town codes
  /// + updated_at(u32)。永久 CID 只存在于 storage key，不在值中重复保存。 / + updated_at(u32). Permanent CID only exists in the storage key and is not saved repeatedly in the value.
  _VotingIdentity? _decodeVotingIdentity(Uint8List data) {
    try {
      var offset = 0;
      if (offset + 4 + 4 + 1 > data.length) return null;
      final validFrom = _readU32Le(data, offset);
      offset += 4;
      final validUntil = _readU32Le(data, offset);
      offset += 4;
      if (!_isValidDateInt(validFrom) || !_isValidDateInt(validUntil)) {
        return null;
      }
      final status = switch (data[offset]) {
        0 => _CitizenStatus.normal,
        1 => _CitizenStatus.revoked,
        _ => null,
      };
      if (status == null) return null;
      offset += 1;
      // 居住 3 码允许空(区划码可能只到市;空段绝不能把整条身份误判为不存在)。 / Living 3 yards is allowed to be empty (the zoning code may only reach the city; the empty section must not misjudge the whole identity as non-existent).
      final prov = _readUtf8VecAllowEmpty(data, offset, maxLen: 16);
      offset = prov.nextOffset;
      final city = _readUtf8VecAllowEmpty(data, offset, maxLen: 16);
      offset = city.nextOffset;
      final town = _readUtf8VecAllowEmpty(data, offset, maxLen: 16);
      offset = town.nextOffset;
      // updated_at(BlockNumber=u32):只校验尾部存在,展示不使用。 / updated_at(BlockNumber=u32): Only check the existence of the tail, and the display is not used.
      if (offset + 4 > data.length) return null;
      return _VotingIdentity(
        passportValidFrom: validFrom,
        passportValidUntil: validUntil,
        citizenStatus: status,
        resProvince: prov.value,
        resCity: city.value,
        resTown: town.value,
      );
    } catch (_) {
      return null;
    }
  }

  /// 解码链上 `CandidateIdentity<BlockNumber>`(增量存储,不含 voting 基础字段): / `CandidateIdentity<BlockNumber>` on the decoding chain (incremental storage, excluding voting basic fields):
  /// birth_省/市/镇码 + family_name + given_name + citizen_sex(u8,0男1女) / Birth_provincial/city/town code + family_name + given_name + citizen_sex(u8,0 male 1 female)
  /// + birth_date(u32 YYYYMMDD) + updated_at(u32)。
  _CandidateIdentity? _decodeCandidateIdentity(Uint8List data) {
    try {
      var offset = 0;
      final prov = _readUtf8VecAllowEmpty(data, offset, maxLen: 16);
      offset = prov.nextOffset;
      final city = _readUtf8VecAllowEmpty(data, offset, maxLen: 16);
      offset = city.nextOffset;
      final town = _readUtf8VecAllowEmpty(data, offset, maxLen: 16);
      offset = town.nextOffset;
      final familyName = _readUtf8VecAllowEmpty(data, offset, maxLen: 128);
      offset = familyName.nextOffset;
      final givenName = _readUtf8VecAllowEmpty(data, offset, maxLen: 128);
      offset = givenName.nextOffset;
      if (offset + 1 > data.length) return null;
      final sex = data[offset];
      offset += 1;
      if (sex != 0 && sex != 1) return null;
      // birth_date(u32 YYYYMMDD) + 尾部 updated_at(u32)。 / birth_date(u32 YYYYMMDD) + tail updated_at(u32).
      if (offset + 4 > data.length) return null;
      final birthDate = _readU32Le(data, offset);
      offset += 4;
      if (!_isValidDateInt(birthDate)) return null;
      if (offset + 4 > data.length) return null;
      return _CandidateIdentity(
        birthProvince: prov.value,
        birthCity: city.value,
        birthTown: town.value,
        familyName: familyName.value,
        givenName: givenName.value,
        sex: sex,
        birthDate: birthDate,
      );
    } catch (_) {
      return null;
    }
  }

  /// 读 `BoundedVec<u8>`,允许空(长度 0 返回空串)。区划码/姓名用。 / Read `BoundedVec<u8>`, allow empty (length 0 returns an empty string). Zone code/name.
  static ({String value, int nextOffset}) _readUtf8VecAllowEmpty(
    Uint8List data,
    int offset, {
    required int maxLen,
  }) {
    final (length, lengthSize) = _readCompactU32(data, offset);
    final start = offset + lengthSize;
    final end = start + length;
    if (length < 0 || length > maxLen || end > data.length) {
      throw const FormatException('BoundedVec 长度不合法');
    }
    if (length == 0) return (value: '', nextOffset: start);
    return (
      value: utf8.decode(data.sublist(start, end), allowMalformed: false),
      nextOffset: end,
    );
  }

  static (int, int) _readCompactU32(Uint8List data, int offset) {
    final decoded = CitizenScale.readCompact(data, offset);
    if (decoded.$2 > 4) {
      throw const FormatException('Compact 大整数模式不适用于身份字段长度');
    }
    return decoded;
  }

  static int _readU32Le(Uint8List data, int offset) =>
      CitizenScale.readUnsigned(data, offset, 4).toInt();

  static bool _isValidDateInt(int value) {
    final year = value ~/ 10000;
    final month = (value ~/ 100) % 100;
    final day = value % 100;
    return year >= 1900 &&
        year <= 9999 &&
        month >= 1 &&
        month <= 12 &&
        day >= 1 &&
        day <= 31;
  }

  static int _dateInt(DateTime value) =>
      value.year * 10000 + value.month * 100 + value.day;

  static String _formatDateInt(int value) {
    final year = value ~/ 10000;
    final month = (value ~/ 100) % 100;
    final day = value % 100;
    return '${year.toString().padLeft(4, '0')}-'
        '${month.toString().padLeft(2, '0')}-'
        '${day.toString().padLeft(2, '0')}';
  }
}

class _VotingIdentity {
  const _VotingIdentity({
    required this.passportValidFrom,
    required this.passportValidUntil,
    required this.citizenStatus,
    required this.resProvince,
    required this.resCity,
    required this.resTown,
  });

  final int passportValidFrom;
  final int passportValidUntil;
  final _CitizenStatus citizenStatus;
  final String resProvince;
  final String resCity;
  final String resTown;
}

class _CandidateIdentity {
  const _CandidateIdentity({
    required this.birthProvince,
    required this.birthCity,
    required this.birthTown,
    required this.familyName,
    required this.givenName,
    required this.sex,
    required this.birthDate,
  });

  final String birthProvince;
  final String birthCity;
  final String birthTown;
  final String familyName;
  final String givenName;
  final int sex;

  /// 出生日期(YYYYMMDD 整数),竞选身份专属。 / Date of birth (YYYYMMDD integer), exclusive to campaign status.
  final int birthDate;
}

enum _CitizenStatus { normal, revoked }

// 基于当前钱包和必要链验真区分CID就绪、未注册及未知状态。 / Distinguish between CID ready, unregistered and unknown status based on the current wallet and the necessary chain verification.

/// 公民服务业务入口的唯一前置结果；此阶段绝不读取或创建 MLS 身份。 / The only front-end result of the citizen service business entrance; never read or create MLS identity at this stage.
enum CidBusinessStatus { ready, unregistered, noWallet, unavailable }

final class CidBusinessDecision {
  const CidBusinessDecision(this.status, {this.cidNumber});

  final CidBusinessStatus status;
  final String? cidNumber;
}

/// 服务功能只消费已保存的用户身份，不查询登记链。
interface class CidBusinessGate {
  CidBusinessGate({
    required CurrentUserContext currentUserContext,
    required this.revision,
  }) : _currentUser = currentUserContext;

  final CurrentUserContext _currentUser;
  final ValueListenable<int> revision;

  Future<CidBusinessDecision> resolve() async {
    final expectedRevision = revision.value;
    try {
      final current = await _currentUser.resolve();
      if (revision.value != expectedRevision) {
        return const CidBusinessDecision(CidBusinessStatus.unavailable);
      }
      if (current == null) {
        return const CidBusinessDecision(CidBusinessStatus.noWallet);
      }
      if (current.isUnregistered) {
        return const CidBusinessDecision(CidBusinessStatus.unregistered);
      }
      final binding = current.binding;
      if (binding != null && binding.accountId == current.accountId) {
        return CidBusinessDecision(
          CidBusinessStatus.ready,
          cidNumber: binding.cidNumber,
        );
      }
    } on Object {
      // 无法恢复本机身份时，页面提示重试或完成明确登记。
    }
    return const CidBusinessDecision(CidBusinessStatus.unavailable);
  }
}

/// 显式办理登记、绑换绑及链上资格操作使用的最终链身份。
class FinalizedIdentity {
  const FinalizedIdentity({
    required this.accountId,
    required this.accountAddress,
    required this.snapshot,
    this.walletRevision,
    this.identityRevision,
  });

  /// 当前默认账户；没有 CID 时仍返回该账户对应的访客状态。 / The current default account; when there is no CID, it still returns the visitor status corresponding to the account.
  final String accountId;
  final String accountAddress;

  /// 本次操作的账户版本；不进入持久展示授权。 / The account version of this operation; do not enter the permanent display authorization.
  final BigInt? walletRevision;
  final int? identityRevision;

  /// 链上身份闭环快照；`null` = 当前默认账户未注册（纯访客）。 / On-chain identity closed-loop snapshot; `null` = the current default account is not registered (pure visitor).
  final CitizenIdentityChainSnapshot? snapshot;

  /// 是否已占到一个 CID(匿名 / 投票 / 竞选任一皆为 true)。 / Whether it has accounted for a CID (anonymous / voting / campaign any is true).
  bool get isRegistered => snapshot != null;
}

class FinalizedIdentityResolver {
  FinalizedIdentityResolver({
    CitizenSdk? wallet,
    CitizenSdk? chain,
    CitizenIdentityChainReader? chainReader,
    ValueListenable<int>? identityRevision,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
  }) : _identityRevision = identityRevision,
       _finalizedChainReader =
           chainReader ??
           CitizenIdentityChainReader(
             chain: chain,
             getFinalizedHead: getFinalizedHead,
             getStorageBatch: getStorageBatch,
             getStorage: getStorage,
           ),
       _finalizedWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState'));
  final CitizenSdkOperation<CitizenWalletState> Function()
  _finalizedWalletState;

  final CitizenIdentityChainReader _finalizedChainReader;
  final ValueListenable<int>? _identityRevision;
  final _finalizedInflight =
      <(String, BigInt, int), Future<FinalizedIdentity?>>{};
  int _generation = 0;
  (String, BigInt, int)? _context;

  /// 解析当前默认账户对应的用户。热、冷账户走同一条公开链读取路径。 / Parse the user corresponding to the current default account. Hot and cold accounts follow the same public chain reading path.
  ///
  /// 链读异常**不吞**(上抛给调用方 fail-closed,绝不静默降级成访客/未注册)。 / Chain reading abnormality ** do not swallow ** (throw to the caller fail-closed, never silently downgrade to visitor/unregistered).
  Future<FinalizedIdentity?> resolve() async {
    final state = await _finalizedWalletState().result;
    final account = state.defaultAccount;
    if (account == null) {
      _context = null;
      _generation++;
      return null;
    }
    final key = (
      account.accountId,
      state.revision,
      _identityRevision?.value ?? 0,
    );
    if (_context != key) {
      _context = key;
      _generation++;
    }
    final existing = _finalizedInflight[key];
    if (existing != null) return existing;
    final future = _resolveFresh(account, key, _generation);
    _finalizedInflight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_finalizedInflight[key], future)) {
        _finalizedInflight.remove(key);
      }
    }
  }

  Future<FinalizedIdentity> _resolveFresh(
    CitizenWalletStateAccount account,
    (String, BigInt, int) key,
    int generation,
  ) async {
    final elapsed = Stopwatch()..start();
    final CitizenIdentityChainSnapshot? snapshot;
    try {
      snapshot = await _finalizedChainReader.readByAccountId(account.accountId);
      AppLog.identitySync(stage: 'read', elapsed: elapsed.elapsed);
    } catch (error) {
      AppLog.identitySync(
        stage: 'read',
        elapsed: elapsed.elapsed,
        error: error,
      );
      rethrow;
    }
    final result = FinalizedIdentity(
      accountId: account.accountId,
      accountAddress: account.cc58Address,
      snapshot: snapshot,
      walletRevision: key.$2,
      identityRevision: key.$3,
    );
    await assertCurrent(result);
    bool isCurrent() =>
        generation == _generation && (_identityRevision?.value ?? 0) == key.$3;
    if (!isCurrent()) throw StateError('身份上下文已变化，请重新操作');
    // 展示快照仅由MyIdService在业务绑定落盘后发布，解析器不提前通知页面。 / Display snapshots are only released by MyIdService after the business binding is settled, and the parser does not notify the page in advance.
    return result;
  }

  /// 仅比较本机版本；后续步骤复用本次验真结果，不再查询链。 / Only compare the local version; the next step is to reuse the verification result, and no more query the chain.
  Future<void> assertCurrent(FinalizedIdentity identity) async {
    final state = await _finalizedWalletState().result;
    if (state.defaultAccount?.accountId != identity.accountId ||
        (identity.walletRevision != null &&
            state.revision != identity.walletRevision) ||
        (identity.identityRevision != null &&
            (_identityRevision?.value ?? 0) != identity.identityRevision)) {
      throw StateError('身份上下文已变化，请重新操作');
    }
  }
}

// 持久保存供展示的身份快照，本地读取不触发联网或操作授权。 / Persistently save the identity snapshot for display, and local reading will not trigger networking or operation authorization.

/// 身份的持久展示快照；完整链数据只供卡片显示，不能用作当前操作的授权结果。 / The persistent display snapshot of the identity; the complete chain data is only for card display and cannot be used as the authorization result of the current operation.
class IdentityBadgeSnapshot {
  const IdentityBadgeSnapshot({
    required this.cidNumber,
    required this.cidLevel,
    required this.updatedAt,
    this.accountId,
    this.identity,
    this.verified = false,
  });

  final String cidNumber;
  final String cidLevel;
  final int updatedAt;
  final String? accountId;
  final CitizenIdentityChainSnapshot? identity;

  /// 已完整读取过身份；true 且 identity 为 null 明确表示已验证未注册。 / The identity has been read completely; true and identity is null clearly indicates that it has been verified and not registered.
  final bool verified;
}

/// 身份页、我的及广场唯一展示存储；读取永远不联网。 / Identity page, my and square are the only display and storage; reading will never be connected to the Internet.
class IdentityBadgeSnapshotStore {
  IdentityBadgeSnapshotStore({DateTime Function()? nowProvider})
    : _badgeNowProvider = nowProvider ?? DateTime.now;

  static const _allowedLevels = {'visitor', 'voting', 'candidate'};
  static final revision = ValueNotifier<int>(0);
  final DateTime Function() _badgeNowProvider;

  Future<IdentityBadgeSnapshot?> read(String cidNumber) async {
    final cid = cidNumber.trim();
    if (cid.isEmpty) return null;
    final row = await UserIsar.instance.read(
      (isar) async => isar
          .collection<user_store.Identity>()
          .filter()
          .cidNumberEqualTo(cid)
          .sortByUpdatedAtDesc()
          .findFirst(),
    );
    return _decode(row);
  }

  Future<IdentityBadgeSnapshot?> readForAccountId(String accountId) async {
    final row = await UserIsar.instance.read(
      (isar) async => isar
          .collection<user_store.Identity>()
          .filter()
          .accountIdEqualTo(accountId)
          .sortByUpdatedAtDesc()
          .findFirst(),
    );
    return _decode(row);
  }

  IdentityBadgeSnapshot? _decode(user_store.Identity? row) {
    if (row == null || row.updatedAt < 0 || row.identityData == null) {
      return null;
    }
    CitizenIdentityChainSnapshot? identity;
    late String cidLevel;
    final raw = row.identityData;
    try {
      final value = jsonDecode(raw!);
      if (row.accountId == null) {
        if (value is! Map<String, dynamic> ||
            value.length != 1 ||
            !_allowedLevels.contains(value['cid_level']) ||
            row.cidNumber.isEmpty) {
          return null;
        }
        cidLevel = value['cid_level'] as String;
      } else {
        final account = row.accountId;
        if (account == null || !isCitizenAccountId(account)) {
          return null;
        }
        if (value == null) {
          if (row.cidNumber.isNotEmpty) return null;
        } else {
          const fields = {'voting_identity', 'candidate_identity'};
          if (value is! Map<String, dynamic> ||
              row.cidNumber.isEmpty ||
              !fields.every(value.containsKey) ||
              value.keys.any(
                (key) => !fields.contains(key) && key != 'binding_accounts',
              )) {
            return null;
          }
          final storedAccounts = value['binding_accounts'];
          CitizenBindingChainSnapshot? binding;
          if (value.containsKey('binding_accounts')) {
            if (storedAccounts is! List ||
                (storedAccounts.length != 1 && storedAccounts.length != 3) ||
                !storedAccounts.every(
                  (item) => item is String && isCitizenAccountId(item),
                ) ||
                storedAccounts.toSet().length != storedAccounts.length ||
                !storedAccounts.contains(account)) {
              return null;
            }
            final members = storedAccounts
                .cast<String>()
                .map(citizenAccountIdBytes)
                .toList();
            binding = CitizenBindingChainSnapshot(
              cidNumber: row.cidNumber,
              accountId: members.first,
              backups: members.skip(1).toList(growable: false),
            );
          }
          Uint8List? bytes(String field) {
            final input = value[field];
            if (input == null) return null;
            if (input is! List ||
                input.any((v) => v is! int || v < 0 || v > 255)) {
              throw const FormatException('身份展示数据损坏');
            }
            return Uint8List.fromList(input.cast<int>());
          }

          final voting = bytes('voting_identity');
          final candidate = bytes('candidate_identity');
          if ((voting != null &&
                  !CitizenIdentityChainReader.votingIdentityLayoutIsValid(
                    voting,
                  )) ||
              (candidate != null &&
                  (voting == null ||
                      !CitizenIdentityChainReader.candidateIdentityLayoutIsValid(
                        candidate,
                      )))) {
            return null;
          }
          identity = CitizenIdentityChainSnapshot(
            cidNumber: row.cidNumber,
            accountId: Uint8List.fromList([
              for (var i = 2; i < account.length; i += 2)
                int.parse(account.substring(i, i + 2), radix: 16),
            ]),
            votingIdentity: voting,
            candidateIdentity: candidate,
            binding: binding,
          );
        }
        cidLevel = identity?.votingIdentity == null
            ? 'visitor'
            : identity?.candidateIdentity == null
            ? 'voting'
            : 'candidate';
      }
      return IdentityBadgeSnapshot(
        cidNumber: row.cidNumber,
        cidLevel: cidLevel,
        updatedAt: row.updatedAt,
        accountId: row.accountId,
        identity: identity,
        verified: row.accountId != null,
      );
    } on FormatException {
      // 缓存损坏只表示未知，读取不得清库、查链或冒充未注册。 / Cache damage only means unknown, and reading is not allowed to clear the library, check the chain or pretend to be unregistered.
      return null;
    }
  }

  /// 徽章生产者写入同一行；已有完整身份不能被局部徽章覆盖。 / The badge producer is written on the same line; the complete identity cannot be covered by the partial badge.
  Future<void> write({
    required String cidNumber,
    required String cidLevel,
  }) async {
    final cid = cidNumber.trim();
    if (cid.isEmpty || !_allowedLevels.contains(cidLevel)) {
      throw ArgumentError('公民号或身份档无效');
    }
    await UserIsar.instance.writeTxn((isar) async {
      final collection = isar.collection<user_store.Identity>();
      final existing = await collection
          .filter()
          .cidNumberEqualTo(cid)
          .findFirst();
      if (existing?.accountId != null) return;
      final row = existing ?? user_store.Identity();
      row
        ..cidNumber = cid
        ..identityData = jsonEncode({'cid_level': cidLevel})
        ..updatedAt = _badgeNowProvider().millisecondsSinceEpoch;
      await collection.put(row);
    });
    revision.value++;
  }

  /// 成功的完整验真是唯一完整快照写入者；无身份也保存账户事实，避免重进后误用旧CID。 / Successful complete verification is the only complete snapshot writer; no identity will also save the account facts to avoid the misuse of the old CID after re-entry.
  Future<void> writeVerified({
    required String accountId,
    required CitizenIdentityChainSnapshot? identity,
    required bool Function() isCurrent,
  }) async {
    if (!isCitizenAccountId(accountId)) {
      throw ArgumentError('account_id 无效');
    }
    if (identity != null &&
        citizenAccountIdFromBytes(identity.accountId) != accountId) {
      throw StateError('身份快照与账户不一致');
    }
    final confirmedBinding = identity?.binding;
    final accounts = confirmedBinding?.accounts
        .map(citizenAccountIdFromBytes)
        .toList();
    if (confirmedBinding != null &&
        (confirmedBinding.cidNumber != identity!.cidNumber ||
            (accounts!.length != 1 && accounts.length != 3) ||
            accounts.toSet().length != accounts.length ||
            !accounts.contains(accountId))) {
      throw StateError('已核实身份的账户名单不一致');
    }
    await UserIsar.instance.writeTxn((isar) async {
      if (!isCurrent()) throw StateError('身份上下文已变化');
      final rows = isar.collection<user_store.Identity>();
      final row =
          await rows.filter().accountIdEqualTo(accountId).findFirst() ??
          user_store.Identity();
      // 同一个CID的旧账户或旧徽章一并收敛；保留旧账户已失去绑定的事实，禁止双重归属。 / The old account or old badge of the same CID converges together; keep the fact that the old account has lost the binding, and prohibit double ownership.
      if (identity != null) {
        final previous = await rows
            .filter()
            .cidNumberEqualTo(identity.cidNumber)
            .findAll();
        for (final old in previous) {
          final alsoBound = accounts?.contains(old.accountId) == true;
          if (old.rowId == row.rowId || alsoBound) continue;
          if (old.accountId == null) {
            await rows.delete(old.rowId);
          } else {
            old
              ..cidNumber = ''
              ..identityData = 'null'
              ..updatedAt = _badgeNowProvider().millisecondsSinceEpoch;
            await rows.put(old);
          }
        }
      }
      row
        ..accountId = accountId
        ..cidNumber = identity?.cidNumber ?? ''
        ..identityData = jsonEncode(
          identity == null
              ? null
              : {
                  'voting_identity': identity.votingIdentity?.toList(),
                  'candidate_identity': identity.candidateIdentity?.toList(),
                  'binding_accounts': ?accounts,
                },
        )
        ..updatedAt = _badgeNowProvider().millisecondsSinceEpoch;
      if (!isCurrent()) throw StateError('身份上下文已变化');
      await rows.put(row);
    });
    revision.value++;
  }

  Future<void> remove(String cidNumber) async {
    final cid = cidNumber.trim();
    if (cid.isEmpty) return;
    await UserIsar.instance.writeTxn((isar) async {
      await isar
          .collection<user_store.Identity>()
          .filter()
          .cidNumberEqualTo(cid)
          .deleteAll();
    });
    revision.value++;
  }
}

// 生成广场本地展示身份，实际发布仍由最终链解析器验真。 / Generate the local display identity of the square, and the actual release is still verified by the final chain parser.

/// 广场身份状态。 / Square identity status.
///
/// 普通展示读取本地绑定及完整验真后保存的快照；该状态不能证明当前发布权限。 / The general display is the snapshot saved after reading the local binding and complete verification; this status cannot prove the current publishing permission.
/// 发布资格由服务端会话和本地权益确认。
class SquareIdentityState {
  const SquareIdentityState({
    required this.accountId,
    this.displayName,
    this.cidNumber,
    this.userIdentity,
    this.walletIndex,
    this.accountAddress,
    this.signMode,
    this.cidLevel,
  });

  final String accountId;
  final String? displayName;
  final String? cidNumber;
  final ServiceUserIdentity? userIdentity;
  final int? walletIndex;
  final String? accountAddress;

  /// 当前身份账户的钱包签名模式；有账户却缺失模式时，所有钱包签名入口必须拒绝。 / The wallet signature mode of the current identity account; when there is an account but the mode is missing, all wallet signature entrances must be rejected.
  final CitizenWalletSignMode? signMode;

  /// 链上身份档（徽章分色）：visitor/voting/candidate。 / On-chain identity file (badge color separation): visitor/voting/candidate.
  final String? cidLevel;

  bool get hasWallet => accountId.isNotEmpty;
  bool get isCertified => cidNumber != null && cidNumber!.isNotEmpty;

  /// 竞选身份（candidate）：发布竞选内容的资格（用户 2026-07-16：发帖分类按身份档）。 / Candidate: Qualification to publish campaign content (user 2026-07-16: posting classification according to identity file).
  bool get isCandidate => cidLevel == 'candidate';

  /// 发帖页展示公开昵称；资料尚未缓存时按 CID（无 CID 才按账户）稳定兜底。 / Show the public nickname on the post editor; while the profile is not cached, use a stable CID-based fallback, or the account only when no CID exists.
  String get resolvedDisplayName => ProfilePresentation.forIdentityKey(
    cidNumber ?? accountId,
  ).resolveDisplayName(publicName: displayName);

  String get accountLabel {
    if (!hasWallet) return '未选择钱包';
    if (accountId.length <= 14) return accountId;
    return '${accountId.substring(0, 7)}...${accountId.substring(accountId.length - 7)}';
  }
}

class SquareIdentityService {
  SquareIdentityService({
    CitizenSdk? wallet,
    required CurrentUserContext currentUserContext,
    this.badgeSnapshotStore,
    this.profileCache,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
  }) : _stateUserContext = currentUserContext,
       _stateWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState'));
  final CitizenSdkOperation<CitizenWalletState> Function() _stateWalletState;

  final IdentityBadgeSnapshotStore? badgeSnapshotStore;
  final CurrentUserContext _stateUserContext;
  final CitizenProfileCache? profileCache;

  /// 广场与编辑页只读取本地身份；发布使用已登记的服务会话。 / The square and editor read local identity only; actual publication invokes the shared verification entry point through the action service.
  Future<SquareIdentityState> loadCurrent() async {
    final defaultAccount = (await _stateWalletState().result).defaultAccount;
    if (defaultAccount == null) return const SquareIdentityState(accountId: '');
    final current = await _stateUserContext.resolve();
    final identityAccountId = defaultAccount.accountId;
    final identityCc58 = defaultAccount.cc58Address;
    final snapshotStore = badgeSnapshotStore ?? IdentityBadgeSnapshotStore();
    final saved = await snapshotStore.readForAccountId(identityAccountId);
    String? cidNumber = saved?.verified == true
        ? saved!.identity?.cidNumber
        : current?.accountId == identityAccountId
        ? current?.cidNumber
        : null;
    if (cidNumber != null && cidNumber.isEmpty) cidNumber = null;
    final badge = saved?.verified == true
        ? saved
        : cidNumber == null
        ? null
        : await snapshotStore.read(cidNumber);
    final cidLevel = badge?.cidLevel ?? 'visitor';

    String? displayName;
    final profileCid = cidNumber?.trim() ?? '';
    if (profileCid.isNotEmpty) {
      final profile = await (profileCache ?? const CitizenProfileCache()).read(
        profileCid,
      );
      final cachedName = profile?.displayName.trim() ?? '';
      if (cachedName.isNotEmpty) {
        displayName = cachedName;
      }
    }

    return SquareIdentityState(
      accountId: identityAccountId,
      displayName: displayName,
      cidNumber: cidNumber,
      userIdentity: current?.accountId == identityAccountId &&
              current?.binding?.userIdentity?.cidNumber == cidNumber
          ? current?.binding?.userIdentity
          : null,
      walletIndex: defaultAccount.walletIndex,
      accountAddress: identityCc58,
      signMode: defaultAccount.signMode,
      cidLevel: cidLevel,
    );
  }
}

// 整合CID生成、人验、自助注册及注册界面。 / Integrate CID generation, person verification, self-service registration and registration interface.

// 按链原语的人主体协议生成公民或居民CID号码。 / Generate a citizen or resident CID number according to the human subject agreement of the chain original language.

/// 人主体机构码:公民。 / The main institutional code of the person: citizen.
const String kCidInstitutionCitizen = 'CTZN';

/// 人主体机构码:居民。 / Person's main institution code: resident.
const String kCidInstitutionResident = 'NATP';

/// 校验位字母表(对齐 number.rs `CHECKSUM_ALPHABET`)。 / Check bit alphabet (align number.rs `CHECKSUM_ALPHABET`).
const String _checksumAlphabet = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';

/// 人主体号段容量:12 位十进制 = 1e12/年。 / Human body number segment capacity: 12-digit decimal = 1e12/year.
final BigInt _numberModulus = BigInt.from(1000000000000);

/// R5 高 3 位 / N9 低 9 位分界:1e9。 / R5 high 3 bits / N9 low 9 bits boundary: 1e9.
final BigInt _highLowSplit = BigInt.from(1000000000);

/// 生成公民 / 居民「人主体」CID 号(链上自助占号首选候选号)。 / Generate the CID number of citizen/resident "human subject" (the preferred candidate number for self-occupying on the chain).
///
/// [accountId] 必须为小写 `0x` + 64 位十六进制的账户文本(与链端 `public_key` / [accountId] must be a lowercase `0x` + 64-digit hexadecimal account text (and the chain end `public_key`
/// 输入逐字节一致,原样进 hash,不做大小写归一)。[institution] 取 `CTZN`(公民) / Input is consistent by byte, enter hash as it is, and do not do uppercase and lowercase). [ Institution] Take `CTZN` (citizen)
/// 或 `NATP`(居民)。[year] 为 4 位公历年份 YYYY。 / Or `NATP` (resident). [ Year] is a 4-digit Gregorian year YYYY.
String generateCitizenCid({
  required String accountId,
  required String institution,
  required int year,
}) {
  if (institution != kCidInstitutionCitizen &&
      institution != kCidInstitutionResident) {
    throw ArgumentError.value(
      institution,
      'institution',
      '人主体 CID 仅支持 CTZN(公民)/ NATP(居民)',
    );
  }
  if (year < 1000 || year > 9999) {
    throw ArgumentError.value(year, 'year', 'year 必须为 4 位公历年份 YYYY');
  }
  final yearText = year.toString();

  final input = '$accountId|$institution|$yearText';
  final digest = CitizenScale.blake2b256(utf8.encode(input));

  // 前 8 字节小端 → 无符号 u64。用 BigInt 承载,避免 Dart 有符号 int 在高位溢出。 / The first 8-byte small end → unsigned u64. Use BigInt to support to avoid Dart's symbolic int overflowing in the high position.
  final n = CitizenScale.readUnsigned(digest, 0, 8);
  final number = n % _numberModulus;
  final high3 = (number ~/ _highLowSplit).toInt(); // 0..=999
  final low9 = (number % _highLowSplit).toInt();

  final r5 = 'CN${high3.toString().padLeft(3, '0')}';
  final n9 = low9.toString().padLeft(9, '0');

  final payload = '$r5$institution$n9$yearText';
  final m1 = _checksumCharM1(payload);

  return '$r5-$institution$m1-$n9-$yearText';
}

/// 4 字符布局盈利码(Profit)的 M1 校验位 —— 对齐 number.rs / 4-character layout M1 check bit of Profit code - align number.rs
/// `checksum_char_m1(payload, profit = true)`:`'0' + (acc % 10)`。
String _checksumCharM1(String payload) {
  final acc = _checksumAcc(payload);
  final zero = '0'.codeUnitAt(0);
  return String.fromCharCode(zero + (acc % 10));
}

/// 校验和累加器 —— 对齐 number.rs `checksum_acc`: / Checksum Accumulator - Align number.rs `checksum_acc`:
/// `Σ (idx+1) * alphabetIndex(ch)`,字母表外字符按索引 0 计。 / `Σ (idx+1) * alphabetIndex(ch)`, extra-alphabet characters are counted by index 0.
int _checksumAcc(String payload) {
  var total = 0;
  for (var idx = 0; idx < payload.length; idx++) {
    final pos = _checksumAlphabet.indexOf(payload[idx]);
    total += (idx + 1) * (pos < 0 ? 0 : pos);
  }
  return total;
}

// 协调统一人验、原链注册和最终结果报告及既有身份恢复。 / Coordinate and unify human inspection, original chain registration and final result report and existing identity recovery.

/// 全App唯一注册编排：默认人验通过后执行原链交易和最终性，再报告公开绑定。 / The unique registration arrangement of the whole App: execute the original chain transaction and finality after the default verification is passed, and then report the public binding.
/// 注册报告不授予设备或会话；账户切换和未知交易结果仍失败关闭。 / The registration report is not granted to the device or session; account switching and unknown transaction results still fail to close.
Future<bool> startCidRegistrationFlow(
  BuildContext context, {
  MyIdService? myIdService,
  ValueChanged<bool>? onSubmitting,
  Future<void> Function(BuildContext, String)? openTopup,
}) => _startCidRegistration(
  context,
  myIdService: myIdService,
  onSubmitting: onSubmitting,
  openTopup: openTopup,
);

final _registrationNavigators = <NavigatorState>{};

Future<bool> _startCidRegistration(
  BuildContext context, {
  MyIdService? myIdService,
  ValueChanged<bool>? onSubmitting,
  Future<void> Function(BuildContext, String)? openTopup,
}) async {
  if (!context.mounted) return false;
  final navigator = Navigator.of(context, rootNavigator: true);
  if (!_registrationNavigators.add(navigator)) return false;
  try {
    final revision = context.read<AccountSecurityService?>()?.revision;
    final service =
        myIdService ??
        context.read<MyIdService?>() ??
        _registrationService(context);
    final resolver = context.read<FinalizedIdentityResolver>();
    final sdk = context.read<CitizenSdk?>();
    final store = context.read<RegistrationCoordinator>().store;
    final current = await context.read<CurrentUserContext?>()?.resolve();
    final network = sdk?.network;
    if (!context.mounted) return false;
    if (sdk != null && network != null && current != null) {
      final pending = await store.pendingEnrollment(
        network.genesisHash,
        current.accountId,
      );
      if (pending != null) {
        final wallet = await sdk.getWalletState().result;
        if (await service.resumeServiceEnrollment(wallet, store, sdk)) {
          return true;
        }
      }
    }
    if (!context.mounted) return false;

    final verified = await resolver.resolve();
    if (verified == null || !context.mounted) return false;
    if (verified.isRegistered) {
      if (sdk != null) {
        final wallet = await sdk.getWalletState().result;
        await service.completeExistingUser(
          wallet,
          store,
          sdk,
          verifiedIdentity: verified,
        );
      } else {
        await service.synchronizeIdentity(verified);
      }
      if (!context.mounted) return false;
      return await ensureCidRegisteredOrPrompt(context);
    }
    await service.synchronizeIdentity(verified);
    if (!context.mounted) return false;
    return await _showCidRegistration(
      context,
      service: service,
      visitor: FinalizedIdentity(
        accountId: verified.accountId,
        accountAddress: verified.accountAddress,
        snapshot: null,
        walletRevision: verified.walletRevision,
        identityRevision: revision?.value,
      ),
      assertVisitorCurrent: verified.walletRevision == null
          ? null
          : resolver.assertCurrent,
      onSubmitting: onSubmitting,
      openTopup: openTopup,
    );
  } on Object catch (error) {
    if (context.mounted) {
      _showSnack(context, _describeError(error), isError: true);
    }
    return false;
  } finally {
    _registrationNavigators.remove(navigator);
  }
}

MyIdService _registrationService(BuildContext context) {
  final sdk = context.read<CitizenSdk>();
  return MyIdService(
    wallet: sdk,
    signing: sdk,
    chain: sdk,
    transactions: sdk,
    history: sdk,
    accountSecurity: context.read<AccountSecurityService>(),
    currentUserContext: context.read<CurrentUserContext>(),
    identityResolver: context.read<FinalizedIdentityResolver>(),
    sessionProvider: context.read<SquareSessionProvider>(),
    onChatBindingChanged: (binding, {required existingOnly}) =>
        UserNavigation.convergeChatBinding(
          context,
          binding,
          existingOnly: existingOnly,
        ),
  );
}

/// Routes the registration-enabled entry points without starting their protected action for a visitor.
Future<bool> allowCidActionOrOpenRegistration(
  BuildContext context, {
  CurrentUserContext? currentUserContext,
  VoidCallback? onRegistered,
}) async {
  try {
    final revision = context.read<AccountSecurityService?>()?.revision;
    final expectedRevision = revision?.value;
    final users = currentUserContext ?? context.read<CurrentUserContext?>();
    final current = await users?.resolve();
    if (!context.mounted) return false;
    if (revision?.value != expectedRevision) {
      _showSnack(context, '当前用户已变化，请重试', isError: true);
      return false;
    }
    if (current != null && current.binding?.accountId == current.accountId) {
      return true;
    }

    final visitor = current?.isUnregistered == true ? current : null;
    if (visitor == null) {
      final decision = await context.read<CidBusinessGate?>()?.resolve();
      if (!context.mounted) return false;
      switch (decision?.status) {
        case CidBusinessStatus.ready:
          return true;
        case CidBusinessStatus.unregistered:
          break;
        case CidBusinessStatus.noWallet:
          _showSnack(context, Language.of(context).uiPleaseAddAWallet);
          return false;
        case CidBusinessStatus.unavailable:
        case null:
          _showSnack(context, '暂时无法验证身份，请稍后重试', isError: true);
          return false;
      }
    }
    final registered = await _startCidRegistration(context);
    if (registered && context.mounted) onRegistered?.call();
  } on Object {
    if (context.mounted) {
      _showSnack(context, '暂时无法验证身份，请稍后重试', isError: true);
    }
  }
  return false;
}

Future<bool> _showCidRegistration(
  BuildContext context, {
  required MyIdService service,
  required FinalizedIdentity visitor,
  Future<void> Function(FinalizedIdentity)? assertVisitorCurrent,
  ValueChanged<bool>? onSubmitting,
  Future<void> Function(BuildContext, String)? openTopup,
}) async {
  final registered = await showRegisterIdentitySheet(
    context,
    loadAccounts: () async {
      final accounts = await service.listBindableAccounts();
      if (accounts.firstOrNull?.accountId != visitor.accountId) {
        throw const AccountSecurityException('当前用户已变化，请重新打开注册弹窗');
      }
      return accounts;
    },
    openTopup: openTopup,
    onSubmit: (sheetContext, choice) async {
      onSubmitting?.call(true);
      try {
        await assertVisitorCurrent?.call(visitor);
        final guard = await service.registrationGuard(
          choice.bindAccountId,
          backups: choice.backups,
        );
        await assertVisitorCurrent?.call(visitor);
        if (!sheetContext.mounted || !context.mounted) {
          return const RegistrationSubmitOutcome.failure('注册弹窗已关闭');
        }
        final coordinator = context.read<RegistrationCoordinator>();
        final registration = RegistrationContext(
          accountId: choice.bindAccountId,
          orgCode: choice.institution,
          chainScope: await service.registrationChainScope(),
          backups: choice.backups,
        );
        await guard();
        final result = await coordinator.run(
          context: registration,
          requireCurrent: guard,
          showVerification: () async {
            if (!sheetContext.mounted) return null;
            return Navigator.of(sheetContext).push<RegistrationVerification>(
              MaterialPageRoute(builder: (_) => const RegistrationPage()),
            );
          },
          requireAffordable: () =>
              _requireAffordable(service, choice.bindAccountId),
          readFinalized: () => service.readRegistrationIdentity(
            choice.bindAccountId,
            backups: choice.backups,
          ),
          registerCid: (saveCheckpoint) => service.registerCid(
            context: sheetContext,
            onCheckpoint: saveCheckpoint,
            institution: choice.institution,
            accountId: choice.bindAccountId,
            backups: choice.backups,
          ),
          canRetryChain: service.canRetryRegistration,
        );
        if (!sheetContext.mounted || !context.mounted) {
          return const RegistrationSubmitOutcome.failure('注册弹窗已关闭');
        }
        final sessions = context.read<SquareSessionProvider>();
        final sdk = context.read<CitizenSdk>();
        await _completeServiceEnrollment(
          result,
          sessions,
          coordinator.store,
          sdk,
        );
        return RegistrationSubmitOutcome.success(
          '身份CID号 已注册:${formatIdentityCidText(result.binding.cidNumber)}',
        );
      } on Object catch (error) {
        final insufficient =
            error is RegistrationException &&
            error.code == 'insufficient_balance';
        return RegistrationSubmitOutcome.failure(
          _describeError(error),
          recharge: insufficient,
        );
      } finally {
        onSubmitting?.call(false);
      }
    },
  );
  if (registered == true && context.mounted) {
    _showSnack(context, '身份CID号 已注册');
  }
  return registered == true;
}

/// 动作级统一拦截:动作(发布/私信/加好友/订阅/看资料…)要求已注册 CID 时, / Action-level unified interception: Action (publish/private message/add friends/subscribe/see information...) requires CID to be registered,
/// 在动作入口调用本函数。 / Call this function at the entrance of the action.
///
/// - 已注册 → 返回 true,动作继续; / - Registered → Return to true, the action continues;
Future<void> _completeServiceEnrollment(
  FinalizedRegistration result,
  SquareSessionProvider sessions,
  RegistrationStore store,
  CitizenSdk sdk,
) async {
  final registration = result.userRegistrationChain;
  await store.rememberPendingEnrollment(result);
  final session = await sessions.registerCurrentDevice(
    expectedAccountId: result.binding.accountId,
    createUser: registration,
  );
  if (session == null ||
      session.userIdentity !=
          ServiceUserIdentity(
            cidNumber: result.binding.cidNumber,
            chainId: registration.chainId,
            genesisHash: registration.genesisHash,
          )) {
    throw const RegistrationException('公民 App 用户登记尚未完成');
  }
  await session.validateCurrent();
  await store.finishPendingEnrollment(result);
  await store.issueUserCode(
    IdentityBinding(
      genesisHash: registration.genesisHash,
      chainId: registration.chainId,
      cidNumber: result.binding.cidNumber,
      accountId: result.binding.accountId,
    ),
    session,
    sdk,
  );
}

/// 为日常服务操作准备现有用户会话。
Future<bool> ensureCidRegisteredOrPrompt(BuildContext context) async {
  final provider = context.read<SquareSessionProvider>();
  final resolution = await resolveCitizenSessionForAction(
    context,
    provider: provider,
  );
  if (!context.mounted) return false;
  if (resolution.status == SquareSessionStatus.ready &&
      resolution.session != null) {
    return true;
  }
  if (resolution.status != SquareSessionStatus.identityUnbound &&
      resolution.status != SquareSessionStatus.noWallet) {
    _showSnack(context, resolution.message, isError: true);
  }
  return false;
}

/// 真人验证后、链交易前的余额闸；只报告已确认的余额不足。 / After real-life verification, the balance gate before the chain transaction; only report the confirmed balance is insufficient.
///
/// 门槛 = 链上 `OnchainMinFee + ExistentialDeposit`,两个数都现取自链上 metadata / Threshold = `OnchainMinFee + ExistentialDeposit` on the chain, both numbers are now taken from the metadata on the chain
/// (交易费常量真源恒在区块链常量库,App 侧不留副本)。返回 true 表示可以继续提交。 / (The transaction fee constant is always in the blockchain constant library, and there is no copy on the App side). Returning true means that you can continue to submit.
///
/// 三个分支都必须 fail-closed 到「不产生误导」: / All three branches must fail-closed to "not mislead":
/// - 读失败 → 只提示重试。既不跳充值(会误导余额充足的用户去充钱),也不硬提交 / If reading fails, offer only a retry. Do not redirect to top-up, which could mislead users who already have sufficient funds, or force submission
///   (链上会以「交易无效」之类的含糊原因回绝,用户看不出真因)。 / (The chain will be refused for ambiguous reasons such as "invalid transaction", and users cannot see the real reason).
/// - 余额不足 → 抛准确状态，由仍挂载的注册身份页进入所选钱包链上充值；返回不自动续跑。 / - Insufficient balance → throw the accurate status, enter the selected wallet chain to recharge from the registration identity page that is still mounted; return without automatic renewal.
/// - 余额充足 → 放行提交。 / - Sufficient balance → release submission.
Future<void> _requireAffordable(
  MyIdService service,
  String bindAccountId,
) async {
  final ({BigInt requiredFen, BigInt balanceFen}) affordability;
  try {
    affordability = await service.fetchRegistrationAffordability(bindAccountId);
  } on Object {
    throw const RegistrationException(
      '余额读取失败，请检查链连接后重试',
      code: 'balance_unavailable',
    );
  }
  final requiredFen = affordability.requiredFen;
  if (affordability.balanceFen >= requiredFen) return;
  throw RegistrationException(
    '注册失败：钱包余额不足，至少需要 ${formatFen(requiredFen, group: false)} 元',
    code: 'insufficient_balance',
  );
}

/// 分 → 元展示串(两位小数)。 / Score → Meta display string (two decimal places).

String _describeError(Object error) {
  if (error is RegistrationException) return error.message;
  if (error is AccountSecurityException) return error.message;
  if (error is CitizenSdkException) {
    // 原生错误正文可能含内部细节；只按 SDK 公开错误码给出可操作的具体原因。 / The native error body may contain internal details; only give the specific reason for the operation according to the SDK public error code.
    return switch (error.code) {
      CitizenSdkErrorCode.authenticationCancelled ||
      CitizenSdkErrorCode.cancelled => '钱包签名授权已取消，注册未提交',
      CitizenSdkErrorCode.authenticationRequired => '钱包签名需要重新验证身份',
      CitizenSdkErrorCode.keyInvalidated => '钱包签名密钥已失效，请先恢复钱包',
      CitizenSdkErrorCode.permissionDenied => '钱包签名权限被拒绝，请检查设备授权',
      CitizenSdkErrorCode.network => '链网络连接失败，请检查网络后重试',
      CitizenSdkErrorCode.timeout => '链请求超时，请稍后重试',
      CitizenSdkErrorCode.unavailable => '链服务暂时不可用，请稍后重试',
      CitizenSdkErrorCode.storage => '本机安全存储失败，请检查设备存储状态',
      CitizenSdkErrorCode.integrity => '链上回执或身份校验未通过，请核实当前账户',
      CitizenSdkErrorCode.notFound => '所选钱包账户或链上登记不存在，请核对账户',
      CitizenSdkErrorCode.conflict => '注册状态冲突，请核对当前身份CID号状态',
      CitizenSdkErrorCode.notReady ||
      CitizenSdkErrorCode.invalidState => '钱包或链状态尚未就绪，请稍后重试',
      CitizenSdkErrorCode.busy ||
      CitizenSdkErrorCode.queueFull => '钱包正在处理其他请求，请稍后重试',
      CitizenSdkErrorCode.invalidArgument ||
      CitizenSdkErrorCode.decode => '注册数据校验失败，请核对所选账户',
      CitizenSdkErrorCode.unsupported => '当前钱包不支持本次注册操作',
      CitizenSdkErrorCode.invalidHandle ||
      CitizenSdkErrorCode.internal ||
      CitizenSdkErrorCode.panic => '钱包或链内部故障，请稍后重试',
    };
  }
  if (error is TimeoutException) return '注册验证服务响应超时，请稍后重试';
  if (error is SocketException) return '注册验证服务连接失败，请检查网络后重试';
  if (error is FormatException) return '注册服务响应格式不完整，请稍后重试';
  return '注册暂时无法完成，请检查网络和身份状态后重试';
}

void _showSnack(BuildContext context, String message, {bool isError = false}) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(identityCidUiText(message)),
      backgroundColor: isError ? AppTheme.danger : null,
    ),
  );
}

// 采集公民或居民类型和绑定账户，展示注册提交状态。 / Collect the type of citizen or resident and bind the account, and display the registration and submission status.

/// 「注册身份」的选择结果:身份类型 + 绑定的钱包账户。 / Selection result of "registration identity": identity type + bound wallet account.
class RegisterChoice {
  const RegisterChoice({
    required this.institution,
    required this.bindAccountId,
    this.backups = const [],
  });

  /// [kCidInstitutionCitizen](公民)/ [kCidInstitutionResident](居民)。 / [kCidInstitutionCitizen] (Citizen)/ [kCidInstitutionResident] (Resident).
  final String institution;

  /// CID 绑定的钱包账户 account_id(鉴权凭证,可任意 `//n`;私钥泄漏可换绑)。 / The wallet account account_id bound by CID (the authentication certificate can be arbitrary `//n`; private key leakage can be changed).
  final String bindAccountId;
  final List<String> backups;
}

/// 提交结果只携带安全的页面状态；余额不足的充值目标始终取本页所选账户。 / The submission result only carries the secure page status; the recharge target with insufficient balance will always take the account selected on this page.
final class RegistrationSubmitOutcome {
  const RegistrationSubmitOutcome.success(this.message)
    : registered = true,
      recharge = false;
  const RegistrationSubmitOutcome.failure(this.message, {this.recharge = false})
    : registered = false;

  final bool registered;
  final bool recharge;
  final String message;
}

/// 注册身份面板在真人验证、链交易和失败后保持挂载；正常流程只在成功或主动取消时关闭。 / The registration identity panel remains mounted after real-life verification, chain transactions and failure; the normal process is only closed when it is successful or actively canceled.
/// 外层 WalletGate 在钱包被清空时仍可主动清栈回初始化页。 / The outer WalletGate can still actively clear the stack back to the initialization page when the wallet is emptied.
/// 钱包目录可在弹窗出现后加载；充值仍使用面板选中的主账户。
Future<bool?> showRegisterIdentitySheet(
  BuildContext context, {
  List<CitizenWalletStateAccount> accounts = const [],
  Future<List<CitizenWalletStateAccount>> Function()? loadAccounts,
  required Future<RegistrationSubmitOutcome> Function(
    BuildContext sheetContext,
    RegisterChoice choice,
  )
  onSubmit,
  Future<void> Function(BuildContext, String)? openTopup,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => RegisterIdentitySheet(
      accounts: accounts,
      loadAccounts: loadAccounts,
      onSubmit: onSubmit,
      openTopup: openTopup,
    ),
  );
}

class RegisterIdentitySheet extends StatefulWidget {
  const RegisterIdentitySheet({
    super.key,
    this.accounts = const [],
    this.loadAccounts,
    required this.onSubmit,
    this.openTopup,
  });

  final List<CitizenWalletStateAccount> accounts;
  final Future<List<CitizenWalletStateAccount>> Function()? loadAccounts;
  final Future<RegistrationSubmitOutcome> Function(
    BuildContext sheetContext,
    RegisterChoice choice,
  )
  onSubmit;
  final Future<void> Function(BuildContext, String)? openTopup;

  @override
  State<RegisterIdentitySheet> createState() => _RegisterIdentitySheetState();
}

class _RegisterIdentitySheetState extends State<RegisterIdentitySheet> {
  bool _submitted = false;
  String? _error;
  bool _needsTopup = false;
  String _institution = kCidInstitutionCitizen;
  List<CitizenWalletStateAccount> _mainAccounts = const [];
  List<CitizenWalletStateAccount> _coldAccounts = const [];
  String _bindAccountId = '';
  bool _loadingAccounts = false;
  String? _accountsError;
  final List<String?> _backups = [null, null];

  int get _availableColdAccounts => _coldAccounts
      .where((account) => account.accountId != _bindAccountId)
      .length;

  bool get _ready =>
      _bindAccountId.isNotEmpty &&
      _backups.every((account) => account != null) &&
      {_bindAccountId, ..._backups}.length == 3;

  @override
  void initState() {
    super.initState();
    final loadAccounts = widget.loadAccounts;
    if (loadAccounts == null) {
      _setAccounts(widget.accounts);
    } else {
      _loadingAccounts = true;
      unawaited(_loadAccounts(loadAccounts));
    }
  }

  Future<void> _loadAccounts(
    Future<List<CitizenWalletStateAccount>> Function() loadAccounts,
  ) async {
    try {
      final accounts = await loadAccounts();
      if (!mounted) return;
      setState(() {
        _setAccounts(accounts);
        _loadingAccounts = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingAccounts = false;
        _accountsError = _describeError(error);
      });
    }
  }

  void _setAccounts(List<CitizenWalletStateAccount> accounts) {
    final sortedAccounts = [...accounts]
      ..sort(
        (a, b) => (a.accountIndex ?? 0x7fffffff).compareTo(
          b.accountIndex ?? 0x7fffffff,
        ),
      );
    _mainAccounts = sortedAccounts
        .where((account) => MyIdService._canBindWallet(account, 0))
        .toList(growable: false);
    _coldAccounts = sortedAccounts
        .where((account) => MyIdService._canBindWallet(account, 1))
        .toList(growable: false);
    final main =
        _mainAccounts.where((account) => account.isDefault).firstOrNull ??
        _mainAccounts.firstOrNull;
    _bindAccountId = main?.accountId ?? '';
  }

  Future<void> _submit() async {
    if (_submitted || !_ready) return;
    setState(() {
      _submitted = true;
      _error = null;
    });
    final choice = RegisterChoice(
      institution: _institution,
      bindAccountId: _bindAccountId,
      backups: _backups.whereType<String>().toList(growable: false),
    );
    try {
      final outcome = await widget.onSubmit(context, choice);
      if (!mounted) return;
      if (outcome.registered) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() => _error = outcome.message);
      setState(() => _needsTopup = outcome.recharge);
    } on Object {
      if (mounted) setState(() => _error = '注册暂时无法完成，请重试');
    } finally {
      if (mounted) setState(() => _submitted = false);
    }
  }

  Future<void> _openTopup(String token) async {
    if (_submitted) return;
    final id = _bindAccountId;
    if (widget.openTopup != null) {
      await widget.openTopup!(context, id);
    } else {
      await showTopup(context, accountId: id, token: token);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final accountGroupGap = AppLayout.scaled(context, AppLayout.spaceLg);
    return PopScope(
      // 人验和链交易期间不允许系统返回关闭面板；空闲时可主动取消。 / During the verification and chain transaction, the system is not allowed to return to close the panel; it can be actively canceled when it is idle.
      canPop: !_submitted,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + bottomInset),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: AppLayout.scaled(context, 36),
                    height: AppLayout.scaled(context, 4),
                    margin: EdgeInsets.only(
                      bottom: AppLayout.scaled(context, 2),
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.textTertiary,
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(2),
                      ),
                    ),
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          top: AppLayout.scaled(context, 16),
                        ),
                        child: Text(
                          Language.of(context).uiRegisterIdentity,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 17),
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        alignment: Alignment.center,
                        // Keep the total padding so the title row keeps its height.
                        padding: EdgeInsets.only(
                          top: AppLayout.scaled(context, 10),
                          bottom: AppLayout.scaled(context, 6),
                        ),
                        minimumSize: const Size(
                          AppLayout.minimumTapTarget,
                          AppLayout.minimumTapTarget,
                        ),
                      ),
                      onPressed: _submitted
                          ? null
                          : () => Navigator.of(context).pop(false),
                      child: Text(
                        MaterialLocalizations.of(context).cancelButtonLabel,
                      ),
                    ),
                  ],
                ),
                SizedBox(height: AppLayout.scaled(context, 2)),
                Text(
                  Language.of(context).uiTheIdentityCidNumber,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 12),
                    height: 1.5,
                    color: AppTheme.textSecondary,
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 16)),
                const _SectionLabel('身份类型'),
                SizedBox(height: AppLayout.scaled(context, 8)),
                _TypeOption(
                  label: '公民',
                  code: kCidInstitutionCitizen,
                  desc: '可后续到注册局线下升级为投票 / 竞选公民。',
                  selected: _institution == kCidInstitutionCitizen,
                  onTap: () =>
                      setState(() => _institution = kCidInstitutionCitizen),
                ),
                SizedBox(height: AppLayout.scaled(context, 10)),
                _TypeOption(
                  label: '居民',
                  code: kCidInstitutionResident,
                  desc: '永久匿名身份,不可升级为投票 / 竞选公民。',
                  selected: _institution == kCidInstitutionResident,
                  onTap: () =>
                      setState(() => _institution = kCidInstitutionResident),
                ),
                SizedBox(height: accountGroupGap),
                if (_loadingAccounts)
                  const LinearProgressIndicator()
                else if (_accountsError case final error?)
                  Text(error, style: const TextStyle(color: AppTheme.danger))
                else ...[
                  _RegisterAccountDropdown(
                    key: const ValueKey('register-main-account'),
                    title: '主账户（热钱包或冷钱包）',
                    accounts: _mainAccounts,
                    selectedId: _bindAccountId,
                    onSelected: _submitted
                        ? null
                        : (value) => setState(() {
                            _bindAccountId = value;
                            for (var slot = 0; slot < _backups.length; slot++) {
                              if (_backups[slot] == value) {
                                _backups[slot] = null;
                              }
                            }
                          }),
                  ),
                  for (var slot = 0; slot < _backups.length; slot++) ...[
                    SizedBox(height: accountGroupGap),
                    _RegisterAccountDropdown(
                      key: ValueKey('register-backup-$slot-$_bindAccountId'),
                      title: '副账户（冷钱包）',
                      accounts: [
                        for (final account in _coldAccounts)
                          if (account.accountId != _bindAccountId &&
                              account.accountId != _backups[1 - slot])
                            account,
                      ],
                      selectedId: _backups[slot],
                      onSelected: _submitted
                          ? null
                          : (value) => setState(() => _backups[slot] = value),
                    ),
                  ],
                  if (_mainAccounts.isEmpty || _availableColdAccounts < 2) ...[
                    SizedBox(height: AppLayout.scaled(context, 8)),
                    if (_mainAccounts.isEmpty) const Text('请先创建热钱包或导入冷钱包账户'),
                    if (_availableColdAccounts < 2)
                      const Text('请为副账户准备两个不同于主账户的冷钱包'),
                  ],
                ],
                SizedBox(height: accountGroupGap * 2),
                if (_error != null) ...[
                  Text(
                    identityCidUiText(_error!),
                    style: const TextStyle(color: AppTheme.danger),
                  ),
                  if (_needsTopup)
                    Row(
                      children: [
                        TextButton(
                          onPressed: _submitted
                              ? null
                              : () => _openTopup('USDT'),
                          child: Text(Language.of(context).topUpUsdt),
                        ),
                        TextButton(
                          onPressed: _submitted
                              ? null
                              : () => _openTopup('USDC'),
                          child: Text(Language.of(context).topUpUsdc),
                        ),
                      ],
                    ),
                  SizedBox(height: AppLayout.scaled(context, 12)),
                ],
                SizedBox(
                  width: double.infinity,
                  height: AppLayout.scaled(context, 46),
                  child: FilledButton(
                    onPressed: _submitted || !_ready ? null : _submit,
                    child: Text(
                      _submitted
                          ? Language.of(context).registering
                          : Language.of(context).confirmRegistration,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: AppLayout.scaled(context, 12),
        color: AppTheme.textTertiary,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

/// 身份类型选项卡:选中态描边加粗、附机构码与说明。 / Identity type tab: select the state stroke in bold, with the agency code and description.
class _TypeOption extends StatelessWidget {
  const _TypeOption({
    required this.label,
    required this.code,
    required this.desc,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String code;
  final String desc;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppTheme.primary : AppTheme.border;
    final radius = BorderRadius.circular(
      AppLayout.scaled(context, AppTheme.radiusMd),
    );
    return InkWell(
      borderRadius: radius,
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.all(AppLayout.scaled(context, 14)),
        decoration: BoxDecoration(
          color: selected
              ? Color.alphaBlend(
                  AppTheme.primary.withAlpha(10),
                  AppTheme.surfaceCard,
                )
              : AppTheme.surfaceCard,
          borderRadius: radius,
          border: Border.all(color: color, width: selected ? 2 : 1),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              color: selected ? AppTheme.primary : AppTheme.textTertiary,
              size: AppLayout.scaled(context, 20),
            ),
            SizedBox(width: AppLayout.scaled(context, 12)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 15),
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      SizedBox(width: AppLayout.scaled(context, 8)),
                      Text(
                        code,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 12),
                          fontFamily: 'monospace',
                          color: AppTheme.textTertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: AppLayout.scaled(context, 3)),
                  Text(
                    desc,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      height: 1.4,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RegisterAccountDropdown extends StatefulWidget {
  const _RegisterAccountDropdown({
    super.key,
    required this.title,
    required this.accounts,
    required this.selectedId,
    required this.onSelected,
  });

  final String title;
  final List<CitizenWalletStateAccount> accounts;
  final String? selectedId;
  final ValueChanged<String>? onSelected;

  @override
  State<_RegisterAccountDropdown> createState() =>
      _RegisterAccountDropdownState();
}

class _RegisterAccountDropdownState extends State<_RegisterAccountDropdown> {
  bool _expanded = false;

  Future<void> _openAccounts(
    BuildContext fieldContext, {
    required double inset,
  }) async {
    final field = fieldContext.findRenderObject()! as RenderBox;
    final overlayContext = Navigator.of(fieldContext).overlay!.context;
    final overlay = overlayContext.findRenderObject()! as RenderBox;
    final fieldRect =
        field.localToGlobal(Offset.zero, ancestor: overlay) & field.size;
    final safeArea = MediaQuery.paddingOf(overlayContext);
    final preferredHeight = widget.accounts.length * kMinInteractiveDimension;
    // Leave space for the menu shadow and keep the field visible on either side.
    final gap = AppLayout.scaled(fieldContext, AppLayout.spaceSm);
    final above = fieldRect.top - safeArea.top - 2 * gap;
    final below =
        overlay.size.height - fieldRect.bottom - safeArea.bottom - 2 * gap;
    final openBelow = below >= preferredHeight || below >= above;
    final availableHeight = openBelow ? below : above;
    if (availableHeight <= 0) return;
    final menuHeight = preferredHeight.clamp(0.0, availableHeight);
    final top = openBelow
        ? fieldRect.bottom + gap
        : fieldRect.top - gap - menuHeight;

    setState(() => _expanded = true);
    final accountId = await showMenu<String>(
      context: fieldContext,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(fieldRect.left, top, fieldRect.width, 0),
        Offset.zero & overlay.size,
      ),
      constraints: BoxConstraints(
        minWidth: fieldRect.width,
        maxWidth: fieldRect.width,
        maxHeight: menuHeight,
      ),
      initialValue: widget.selectedId,
      menuPadding: EdgeInsets.zero,
      items: [
        for (final account in widget.accounts)
          PopupMenuItem(
            key: ValueKey('register-account-option-${account.accountId}'),
            value: account.accountId,
            padding: EdgeInsets.symmetric(horizontal: inset),
            child: _RegisterAccountLine(account: account),
          ),
      ],
    );
    if (!mounted) return;
    setState(() => _expanded = false);
    if (accountId != null) widget.onSelected?.call(accountId);
  }

  @override
  Widget build(BuildContext context) {
    final inset = AppLayout.scaled(context, AppLayout.spaceMd);
    final outline = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppLayout.scaled(context, 10)),
      borderSide: const BorderSide(color: AppTheme.border),
      gapPadding: 0,
    );
    final selected = widget.accounts
        .where((account) => account.accountId == widget.selectedId)
        .firstOrNull;
    final enabled = widget.onSelected != null && widget.accounts.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionLabel(widget.title),
        SizedBox(height: AppLayout.scaled(context, AppLayout.spaceSm)),
        Builder(
          builder: (context) => Semantics(
            label: widget.title,
            button: true,
            enabled: enabled,
            expanded: _expanded,
            child: InkWell(
              borderRadius: outline.borderRadius,
              onTap: enabled && !_expanded
                  ? () => _openAccounts(context, inset: inset)
                  : null,
              child: InputDecorator(
                isFocused: _expanded,
                decoration: InputDecoration(
                  enabled: enabled,
                  border: outline,
                  enabledBorder: outline,
                  focusedBorder: outline.copyWith(
                    borderSide: const BorderSide(
                      color: AppTheme.primary,
                      width: 1.5,
                    ),
                  ),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: inset,
                    vertical: inset,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: selected == null
                          ? const Text(
                              '请选择账户',
                              style: TextStyle(color: AppTheme.textTertiary),
                            )
                          : _RegisterAccountLine(account: selected),
                    ),
                    SizedBox(width: inset),
                    RotatedBox(
                      quarterTurns: _expanded ? 1 : 0,
                      child: Icon(
                        Icons.chevron_right,
                        size: AppLayout.scaled(context, AppLayout.iconStandard),
                        color: enabled
                            ? AppTheme.textSecondary
                            : AppTheme.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _RegisterAccountLine extends StatelessWidget {
  const _RegisterAccountLine({required this.account});

  final CitizenWalletStateAccount account;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Row(
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.42),
          child: Text(
            account.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: AppLayout.scaled(context, 14),
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        SizedBox(width: AppLayout.scaled(context, 6)),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _IdentityBindingAddress(
              address: account.cc58Address.isEmpty
                  ? account.accountId
                  : account.cc58Address,
              style: _identityRowValueStyle.copyWith(
                fontSize: AppLayout.scaledValue(14),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

// 提交默认Cloudflare人验并只消费当次核验结果。 / Submit the default Cloudflare verification and only consume the current verification results.

/// 默认Cloudflare核验；只确认当次通过，不创建任务、签发凭据或持久化令牌。 / Default Cloudflare verification; only confirm the pass at the time, do not create tasks, issue credentials or persist tokens.
class RegistrationApi {
  RegistrationApi({http.Client? client})
    : _http = HttpsOnlyClient(client ?? http.Client());
  final http.Client _http;
  Future<void> verify(
    RegistrationContext context,
    RegistrationVerification verification,
  ) async {
    try {
      final response = await _http
          .post(
            Uri.parse('${context.baseUrl}/user/registration/verify'),
            headers: {'content-type': 'application/json; charset=utf-8'},
            body: jsonEncode(verification.toJson()),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw RegistrationException(
          response.statusCode == 403 ? '真人验证未通过，请重试' : '真人验证服务暂不可用，请重试',
          code: 'registration_http_${response.statusCode}',
        );
      }
      if (response.bodyBytes.length > 4096) {
        throw const FormatException('真人验证响应超限');
      }
      final value = jsonDecode(utf8.decode(response.bodyBytes));
      if (value is! Map<String, dynamic> ||
          value.length != 1 ||
          value['is_ok'] != true) {
        throw const RegistrationException(
          '真人验证未通过',
          code: 'verification_failed',
        );
      }
    } on SocketException {
      throw const RegistrationException(
        '真人验证网络连接失败',
        code: 'network_unavailable',
      );
    } on TimeoutException {
      throw const RegistrationException(
        '真人验证请求超时',
        code: 'network_unavailable',
      );
    } on http.ClientException {
      throw const RegistrationException(
        '真人验证网络请求失败',
        code: 'network_unavailable',
      );
    }
  }

  static Uri pageUri() =>
      Uri.parse('${CitizenServeApiConfig.baseUrl}/user/registration/page');
  void close() => _http.close();
}

// 在人验通过后执行原注册交易并持久确认最终链结果。 / After the human inspection is passed, execute the original registered transaction and confirm the final chain result permanently.

/// 一次默认人验后执行原链注册，以持久化的链上最终结果收尾。 / After one default human-verification flow, perform the existing on-chain registration and complete using the persisted finalized on-chain result.
class RegistrationCoordinator {
  RegistrationCoordinator({RegistrationApi? api, RegistrationStore? store})
    : api = api ?? RegistrationApi(),
      store = store ?? RegistrationStore();
  final RegistrationApi api;
  final RegistrationStore store;
  Future<FinalizedRegistration>? _flight;
  String? _context;
  bool get isRegistering => _flight != null;
  Future<FinalizedRegistration> run({
    required RegistrationContext context,
    required Future<void> Function() requireCurrent,
    required Future<RegistrationVerification?> Function() showVerification,
    required Future<void> Function() requireAffordable,
    required Future<FinalizedRegistration?> Function() readFinalized,
    required Future<FinalizedRegistration> Function(
      Future<void> Function(Map<String, dynamic>),
    )
    registerCid,
    Future<bool> Function(Map<String, dynamic>?)? canRetryChain,
  }) {
    if (_flight != null) {
      if (_context == context.recordKey) return _flight!;
      throw const RegistrationException('另一个账户正在注册，请完成后再切换');
    }
    _context = context.recordKey;
    late final Future<FinalizedRegistration> task;
    task =
        _run(
          context,
          requireCurrent,
          showVerification,
          requireAffordable,
          readFinalized,
          registerCid,
          canRetryChain,
        ).whenComplete(() {
          if (identical(_flight, task)) {
            _flight = null;
            _context = null;
          }
        });
    _flight = task;
    return task;
  }

  Future<FinalizedRegistration> _run(
    RegistrationContext context,
    Future<void> Function() guard,
    Future<RegistrationVerification?> Function() showPage,
    Future<void> Function() affordable,
    Future<FinalizedRegistration?> Function() readChain,
    Future<FinalizedRegistration> Function(
      Future<void> Function(Map<String, dynamic>),
    )
    register,
    Future<bool> Function(Map<String, dynamic>?)? canRetry,
  ) async {
    await guard();
    var finalized = await readChain();
    await guard();
    var record = await store.read(context);
    await guard();
    if (finalized == null) {
      if (record?.finalized != null) {
        throw const RegistrationException(
          '已确认的链绑定发生变化，请核实账户',
          code: 'identityChanged',
        );
      }
      final checkpoint = record?.checkpoint;
      if (checkpoint != null &&
          !{
            'prepared',
            'cancelled_before_broadcast',
          }.contains(checkpoint['state']) &&
          !(await canRetry?.call(checkpoint) ?? false)) {
        throw const RegistrationException(
          '链交易结果尚未确认，不会重复签名注册',
          code: 'chain_pending',
        );
      }
      final verification = await showPage();
      await guard();
      if (verification == null) {
        throw const RegistrationException(
          '真人验证已取消',
          code: 'verification_cancelled',
        );
      }
      await api.verify(context, verification);
      await guard();
      await affordable();
      await guard();
      finalized = await readChain();
      await guard();
      if (finalized == null) {
        finalized = await register((checkpoint) async {
          await guard();
          final next = RegistrationRecord(
            context: context,
            checkpoint: Map.unmodifiable(checkpoint),
          );
          await store.save(record, next);
          record = next;
          await guard();
        });
        await guard();
      }
    }
    final binding = finalized.binding;
    binding.validate();
    if (binding.accountId != context.accountId ||
        binding.genesisHash != context.chainScope) {
      throw const RegistrationException(
        '链注册结果与所选账户或链不一致',
        code: 'identityChanged',
      );
    }
    final saved = record?.finalized;
    if (saved != null &&
        (saved.binding.cidNumber != binding.cidNumber ||
            saved.binding.accountId != binding.accountId ||
            saved.binding.genesisHash != binding.genesisHash ||
            saved.chainId != null && saved.chainId != finalized.chainId)) {
      throw const RegistrationException('已确认的链绑定发生变化', code: 'identityChanged');
    }
    if (saved == null || saved.chainId == null && finalized.chainId != null) {
      final next = (record ?? RegistrationRecord(context: context)).next(
        finalized: finalized,
        serviceEnrollmentPending: true,
      );
      await store.save(record, next);
      await guard();
      return finalized;
    }
    return saved;
  }
}

// 定义注册选择、瞬时人验、广播阶段和最终链记录模型。 / Define the registration selection, instantaneous verification, broadcast stage and final chain recording model.

class RegistrationException implements Exception {
  const RegistrationException(
    this.message, {
    this.code = 'registration_unavailable',
  });
  final String message, code;
  @override
  String toString() => message;
}

/// 原SDK执行尚未开始，不能用此异常处理未知广播。 / The original SDK execution has not started yet, and this exception cannot be used to process unknown broadcasts.
class RegistrationBeforeBroadcastException extends RegistrationException {
  const RegistrationBeforeBroadcastException()
    : super('注册交易尚未开始，可主动重试', code: 'before_broadcast');
}

void registrationFields(Map<String, dynamic> value, Set<String> fields) {
  if (value.length != fields.length || !value.keys.every(fields.contains)) {
    throw const FormatException('注册数据字段无效');
  }
}

String registrationText(Map<String, dynamic> value, String name) {
  final text = value[name];
  if (text is! String || text.isEmpty || text.length > 8192) {
    throw const FormatException('注册数据无效');
  }
  return text;
}

/// 当前选择账户及链；自然键只定位本机交易，不生成登记摘要或服务端任务。 / Currently select the account and chain; the natural key only locates local transactions and does not generate registration summaries or server-side tasks.
class RegistrationContext {
  RegistrationContext({
    required this.accountId,
    required this.orgCode,
    required this.chainScope,
    this.backups = const [],
    String? baseUrl,
  }) : baseUrl = CitizenServeApiConfig.normalize(
         baseUrl ?? CitizenServeApiConfig.baseUrl,
       ) {
    if (!isCitizenAccountId(accountId) ||
        !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(chainScope) ||
        !{'CTZN', 'NATP'}.contains(orgCode)) {
      throw const FormatException('注册账户或链无效');
    }
  }
  final String accountId, orgCode, chainScope, baseUrl;
  final List<String> backups;
  String get recordKey => jsonEncode([chainScope, accountId]);
  Map<String, Object> toRecord() => {
    'base_url': baseUrl,
    'chain_scope': chainScope,
    'account_id': accountId,
    'org_code': orgCode,
    'backups': backups,
  };
  factory RegistrationContext.fromRecord(Map<String, dynamic> value) {
    registrationFields(value, {
      'base_url',
      'chain_scope',
      'account_id',
      'org_code',
      'backups',
    });
    return RegistrationContext(
      baseUrl: registrationText(value, 'base_url'),
      chainScope: registrationText(value, 'chain_scope'),
      accountId: registrationText(value, 'account_id'),
      orgCode: registrationText(value, 'org_code'),
      backups: (value['backups'] as List<dynamic>).cast<String>(),
    );
  }
}

/// Cloudflare本次挑战的瞬时结果；只供Siteverify，不进入任何存储或链结果报告。 / The instantaneous results of Cloudflare's challenge; only for Siteverify, without entering any storage or chain result report.
class RegistrationVerification {
  RegistrationVerification({required this.checkId, required this.token}) {
    if (!RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ).hasMatch(checkId) ||
        token.isEmpty ||
        token.length > 2048 ||
        token.trim() != token) {
      throw const FormatException('真人验证结果无效');
    }
  }
  final String checkId, token;
  Map<String, Object> toJson() => {
    'check_id': checkId,
    'turnstile_token': token,
  };
}

/// 原SDK已确认的链结果；区块事实保留在本机，报告只发送绑定中的公民号和账户。 / The chain results confirmed by the original SDK; the block facts are kept on this machine, and the report only sends the citizen number and account in the binding.
class FinalizedRegistration {
  const FinalizedRegistration({
    required this.binding,
    required this.blockHash,
    this.txHash,
    this.chainId,
  });
  final IdentityBinding binding;
  final String blockHash;
  final String? txHash;
  final String? chainId;
  UserRegistrationChain get userRegistrationChain {
    final chain = chainId;
    if (chain == null) throw const RegistrationException('登记链 ID 缺失');
    return (
      chainId: chain,
      genesisHash: binding.genesisHash,
      bindingTransaction: null,
    );
  }

  Map<String, Object?> toJson() => {
    'binding': binding.toJson(),
    'chain_id': ?chainId,
    'block_hash': blockHash,
    'tx_hash': txHash,
  };
  factory FinalizedRegistration.fromJson(Map<String, dynamic> value) {
    registrationFields(value, {
      'binding',
      'block_hash',
      'tx_hash',
      if (value.containsKey('chain_id')) 'chain_id',
    });
    final block = registrationText(value, 'block_hash'), tx = value['tx_hash'];
    final chainId = value['chain_id'];
    if (chainId != null && (chainId is! String || chainId.isEmpty)) {
      throw const FormatException('链注册结果的链 ID 无效');
    }
    if (!RegExp(r'^0x[0-9a-f]{64}$').hasMatch(block) ||
        (tx != null &&
            (tx is! String || !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(tx))) ||
        value['binding'] is! Map<String, dynamic>) {
      throw const FormatException('链注册结果无效');
    }
    final binding = IdentityBinding.fromJson(jsonEncode(value['binding']));
    if (binding == null) throw const FormatException('链绑定无效');
    binding.validate();
    return FinalizedRegistration(
      binding: binding,
      blockHash: block,
      txHash: tx as String?,
      chainId: chainId as String?,
    );
  }
}

/// 保存链交易检查点、最终结果和待提交的服务端建档意图。
class RegistrationRecord {
  const RegistrationRecord({
    required this.context,
    this.checkpoint,
    this.finalized,
    this.serviceEnrollmentPending = false,
  });
  final RegistrationContext context;
  final Map<String, dynamic>? checkpoint;
  final FinalizedRegistration? finalized;
  final bool serviceEnrollmentPending;
  RegistrationRecord next({
    Map<String, dynamic>? checkpoint,
    FinalizedRegistration? finalized,
    bool? serviceEnrollmentPending,
  }) => RegistrationRecord(
    context: context,
    checkpoint: checkpoint ?? this.checkpoint,
    finalized: finalized ?? this.finalized,
    serviceEnrollmentPending:
        serviceEnrollmentPending ?? this.serviceEnrollmentPending,
  );
  String encode() => jsonEncode({
    'context': context.toRecord(),
    'checkpoint': checkpoint,
    'finalized': finalized?.toJson(),
    if (serviceEnrollmentPending) 'service_enrollment_pending': true,
  });
  factory RegistrationRecord.decode(String text) {
    final raw = jsonDecode(text);
    if (raw is! Map<String, dynamic>) throw const FormatException('链注册记录无效');
    registrationFields(raw, {
      'context',
      'checkpoint',
      'finalized',
      if (raw.containsKey('service_enrollment_pending'))
        'service_enrollment_pending',
    });
    final pending = raw['service_enrollment_pending'] == true;
    if (raw.containsKey('service_enrollment_pending') && !pending) {
      throw const FormatException('服务端建档检查点无效');
    }
    if (raw['context'] is! Map<String, dynamic>) {
      throw const FormatException('链注册属主无效');
    }
    final context = RegistrationContext.fromRecord(
      raw['context'] as Map<String, dynamic>,
    );
    if (raw['finalized'] != null && raw['finalized'] is! Map<String, dynamic>) {
      throw const FormatException('链注册结果结构无效');
    }
    final finalized = raw['finalized'] == null
        ? null
        : FinalizedRegistration.fromJson(
            raw['finalized'] as Map<String, dynamic>,
          );
    if (pending && finalized == null) {
      throw const FormatException('建档检查点缺少最终链结果');
    }
    if (finalized != null &&
        (finalized.binding.accountId != context.accountId ||
            finalized.binding.genesisHash != context.chainScope)) {
      throw const FormatException('链注册结果属主不一致');
    }
    final checkpoint = raw['checkpoint'];
    if (checkpoint != null) {
      const fields = {
        'preparation_id',
        'account_id',
        'call_data_hash',
        'state',
        'execution_id',
        'tx_hash',
      };
      if (checkpoint is! Map<String, dynamic> ||
          !checkpoint.keys.every(fields.contains) ||
          checkpoint.values.any((v) => v is! String || v.length > 200) ||
          checkpoint['account_id'] != context.accountId ||
          checkpoint['call_data_hash'] is! String ||
          !RegExp(
            r'^0x[0-9a-f]{64}$',
          ).hasMatch(checkpoint['call_data_hash'] as String) ||
          !{
            'prepared',
            'executing',
            'awaiting_qr',
            'cancelled_before_broadcast',
            'finalizedSuccess',
            'finalizedFailed',
            'poolRejected',
          }.contains(checkpoint['state'])) {
        throw const FormatException('SDK链交易检查点无效');
      }
    }
    return RegistrationRecord(
      context: context,
      checkpoint: checkpoint as Map<String, dynamic>?,
      finalized: finalized,
      serviceEnrollmentPending: pending,
    );
  }
}

// 承载默认Cloudflare核验页面并交付本次瞬时令牌。 / Carry the default Cloudflare verification page and deliver this instantaneous token.

/// 默认Cloudflare页面只交付本次瞬时令牌，服务端Siteverify通过前不允许注册。 / The default Cloudflare page only delivers this instantaneous token, and the server Siteverify is not allowed to register before it is approved.
class RegistrationPage extends StatefulWidget {
  const RegistrationPage({super.key});
  static RegistrationVerification? verificationFromMessage(String message) {
    if (message.length > 4096) return null;
    try {
      final raw = jsonDecode(message);
      if (raw is! Map<String, dynamic> ||
          raw.length != 2 ||
          !raw.keys.every({'check_id', 'token'}.contains) ||
          raw['check_id'] is! String ||
          raw['token'] is! String) {
        return null;
      }
      return RegistrationVerification(
        checkId: raw['check_id'] as String,
        token: raw['token'] as String,
      );
    } on Object {
      return null;
    }
  }

  @override
  State<RegistrationPage> createState() => _RegistrationPageState();
}

class _RegistrationPageState extends State<RegistrationPage> {
  late final WebViewController controller;
  bool returned = false;
  String? error;
  @override
  void initState() {
    super.initState();
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'Turnstile',
        onMessageReceived: (message) {
          final token = RegistrationPage.verificationFromMessage(
            message.message,
          );
          if (token != null && mounted && !returned) {
            returned = true;
            Navigator.of(context).pop(token);
          }
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) =>
              !request.isMainFrame ||
                  request.url == RegistrationApi.pageUri().toString()
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
          onWebResourceError: (event) {
            if (event.isForMainFrame == true && mounted) {
              setState(() => error = '验证页面加载失败，请返回后重试');
            }
          },
        ),
      );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        controller.loadRequest(RegistrationApi.pageUri()).catchError((
          Object _,
        ) {
          if (mounted && !returned) setState(() => error = '验证页面加载失败，请返回后重试');
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(Language.of(context).securityCheckForRegistration),
    ),
    body: SafeArea(
      child: error == null
          ? WebViewWidget(controller: controller)
          : Center(child: Text(error!)),
    ),
  );
}

// 通过受保护原子通道保存真实注册交易事实。 / Save the actual registration transaction facts through the protected atomic channel.

/// 保存注册检查点及公民 App 注册完成后生成的用户码。
class RegistrationStore {
  RegistrationStore({SystemProtectedRecordStore? records})
    : _records = records ?? SystemProtectedRecordStore.registration;
  final SystemProtectedRecordStore _records;

  static String _enrollmentKey(String genesisHash, String accountId) =>
      jsonEncode(['pending_enrollment', genesisHash, accountId]);

  Future<FinalizedRegistration?> pendingEnrollment(
    String genesisHash,
    String accountId,
  ) async {
    final raw = await _records.read(_enrollmentKey(genesisHash, accountId));
    final FinalizedRegistration? result;
    if (raw != null) {
      result = FinalizedRegistration.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } else {
      final chainRecord = await _records.read(
        jsonEncode([genesisHash, accountId]),
      );
      if (chainRecord == null) return null;
      final saved = RegistrationRecord.decode(chainRecord);
      if (!saved.serviceEnrollmentPending) return null;
      result = saved.finalized;
    }
    if (result == null) return null;
    if (result.binding.genesisHash != genesisHash ||
        result.binding.accountId != accountId) {
      throw const FormatException('服务端建档检查点归属不一致');
    }
    return result;
  }

  Future<void> rememberPendingEnrollment(FinalizedRegistration result) async {
    final binding = result.binding;
    final pending = await pendingEnrollment(
      binding.genesisHash,
      binding.accountId,
    );
    if (pending != null) {
      if (pending.binding.cidNumber != binding.cidNumber ||
          pending.chainId != result.chainId) {
        throw const RegistrationException('已有建档检查点的用户身份不同');
      }
      return;
    }
    final key = _enrollmentKey(binding.genesisHash, binding.accountId);
    if (await _records.read(key) == null &&
        !await _records.compareAndSet(
          key,
          expected: null,
          next: jsonEncode(result.toJson()),
        ) &&
        await _records.read(key) == null) {
      throw StateError('服务端建档检查点未保存');
    }
    final saved = await pendingEnrollment(
      binding.genesisHash,
      binding.accountId,
    );
    if (saved?.binding.cidNumber != binding.cidNumber ||
        saved?.chainId != result.chainId) {
      throw const RegistrationException('已有建档检查点的用户身份不同');
    }
  }

  Future<void> finishPendingEnrollment(FinalizedRegistration result) async {
    final binding = result.binding;
    final chainKey = jsonEncode([binding.genesisHash, binding.accountId]);
    final oldChainRecord = await _records.read(chainKey);
    if (oldChainRecord != null) {
      final record = RegistrationRecord.decode(oldChainRecord);
      if (record.serviceEnrollmentPending &&
          record.finalized?.binding.cidNumber == binding.cidNumber &&
          record.finalized?.chainId == result.chainId) {
        final next = record.next(serviceEnrollmentPending: false).encode();
        if (!await _records.compareAndSet(
              chainKey,
              expected: oldChainRecord,
              next: next,
            ) &&
            await _records.read(chainKey) != next) {
          throw StateError('服务端建档检查点未清理');
        }
      }
    }
    final key = _enrollmentKey(binding.genesisHash, binding.accountId);
    final expected = await _records.read(key);
    if (expected == null) return;
    final saved = FinalizedRegistration.fromJson(
      jsonDecode(expected) as Map<String, dynamic>,
    );
    if (saved.binding.cidNumber == binding.cidNumber &&
        saved.binding.accountId == binding.accountId &&
        saved.binding.genesisHash == binding.genesisHash &&
        saved.chainId == result.chainId) {
      if (!await _records.compareAndSet(key, expected: expected, next: null) &&
          await _records.read(key) == expected) {
        throw StateError('服务端建档检查点未清理');
      }
    }
  }

  static String _userCodeKey(IdentityBinding binding) =>
      jsonEncode(['user_code', binding.genesisHash, binding.cidNumber]);

  Future<String?> readUserCode(IdentityBinding binding) =>
      _records.read(_userCodeKey(binding));

  /// 展示入口只读本机用户码，核对完整身份后交付 SDK 文档。
  Future<CitizenQrDocument?> resolveUserCode(
    IdentityBinding binding,
    CitizenSdk sdk,
  ) async {
    final user = binding.userIdentity;
    if (user == null || !user.isValid) return null;
    try {
      final saved = await readUserCode(binding);
      if (saved == null) return null;
      final document = (await sdk.parseForPurpose(
        saved,
        CitizenQrScanPurpose.contact,
      )).document;
      if (document.kind != CitizenQrKind.userContact ||
          document.cidNumber != user.cidNumber ||
          document.chainId != user.chainId ||
          document.genesisHash != user.genesisHash) {
        return null;
      }
      return document;
    } on Object {
      AppLog.d('user_code_unavailable');
      return null;
    }
  }

  /// 会话确认即可补码，待登记的交易检查点独立收尾。
  Future<void> resumeUserCode(
    IdentityBinding binding,
    SquareSession session,
    CitizenSdk sdk,
  ) async {
    final user = binding.userIdentity;
    if (user == null ||
        !user.isValid ||
        !session.isUsable ||
        session.userIdentity != user ||
        session.accountId != binding.accountId) {
      return;
    }
    try {
      final pending = await pendingEnrollment(
        binding.genesisHash,
        binding.accountId,
      );
      if (pending?.chainId == user.chainId &&
          pending?.binding.cidNumber == user.cidNumber) {
        await session.validateCurrent();
        await finishPendingEnrollment(pending!);
      }
    } finally {
      await issueUserCode(binding, session, sdk);
    }
  }

  Future<String> issueUserCode(
    IdentityBinding binding,
    SquareSession session,
    CitizenSdk sdk,
  ) async {
    final user = binding.userIdentity;
    if (user == null ||
        !user.isValid ||
        !session.isUsable ||
        session.userIdentity != user ||
        session.accountId != binding.accountId) {
      throw const RegistrationException('当前用户与用户码身份不一致');
    }
    await session.validateCurrent();
    final key = _userCodeKey(binding);
    final saved = await _records.read(key);
    if (saved != null) return saved;
    final document = await sdk.encodeDocument(
      CitizenQrContent.userContact(
        cidNumber: user.cidNumber,
        chainId: user.chainId,
        genesisHash: user.genesisHash,
      ),
    );
    await session.validateCurrent();
    if (!session.isUsable) {
      throw const RegistrationException('当前公民会话不可用');
    }
    if (!await _records.compareAndSet(
          key,
          expected: null,
          next: document.canonicalText,
        ) &&
        await _records.read(key) != document.canonicalText) {
      throw StateError('用户码保存失败');
    }
    return document.canonicalText;
  }

  Future<RegistrationRecord?> read(RegistrationContext context) async {
    final raw = await _records.read(context.recordKey);
    if (raw == null) return null;
    final record = RegistrationRecord.decode(raw);
    if (record.context.recordKey != context.recordKey) {
      throw StateError('链交易记录归属不一致');
    }
    return record;
  }

  Future<void> save(
    RegistrationRecord? previous,
    RegistrationRecord next,
  ) async {
    if (previous != null &&
        previous.context.recordKey != next.context.recordKey) {
      throw StateError('链交易记录不可换属主');
    }
    final value = next.encode();
    RegistrationRecord.decode(value);
    if (!await _records.compareAndSet(
          next.context.recordKey,
          expected: previous?.encode(),
          next: value,
        ) ||
        await _records.read(next.context.recordKey) != value) {
      throw StateError('链交易检查点未保存');
    }
  }
}

// 展示本人身份卡和钱包换绑交互。 / Show the interaction between your identity card and wallet.

// 展示访客、投票和竞选三档身份卡及当前身份操作。 / Display the three identity cards and current identity operations of visitors, voting and campaigning.

/// 当前身份、账户绑定及身份资料，支持下拉刷新。
class MyIdPage extends StatefulWidget {
  const MyIdPage({super.key, this.myIdService, this.openRegistrationTopup});

  final MyIdService? myIdService;

  /// 仅测试注入；正式流程始终打开所选账户的充值弹窗。 / Only test injection; the formal process always opens the recharge pop-up window of the selected account.
  final Future<void> Function(BuildContext, String)? openRegistrationTopup;

  @override
  State<MyIdPage> createState() => _MyIdPageState();
}

class _MyIdPageState extends State<MyIdPage> {
  MyIdService? _myIdService;
  AccountSecurityService? _accountSecurity;
  MyIdState _state = const MyIdState(tier: MyIdTier.visitor);
  final _subscriptionService = SubscriptionService();
  ({ServiceUserIdentity user, String accountId, SquareMembershipState state})?
      _membership;
  int _membershipGeneration = 0;
  bool _loading = true;
  bool _submitting = false;
  String? _bindingProgress;
  VoidCallback? _updateBindingPage;
  int _loadGeneration = 0;

  bool get _isQueryFailed => _state.status == MyIdStatus.queryFailed;
  bool get _hasCid => _state.cidNumber?.trim().isNotEmpty ?? false;
  bool get _showsIdentity =>
      !_isQueryFailed && _state.status != MyIdStatus.unknown;

  /// 纯访客从右上角注册，已注册账户在绑定行旁操作。 / Visitors register at the top right; registered wallets have actions beside their rows.
  bool get _canRegister =>
      _showsIdentity &&
      _state.tier == MyIdTier.visitor &&
      !_state.isAnonymousRegistered;

  @override
  void initState() {
    super.initState();
    IdentityBadgeSnapshotStore.revision.addListener(_onSnapshotChanged);
    if (widget.myIdService != null) {
      _myIdService = widget.myIdService;
      _myIdService!.sync.addListener(_onSyncChanged);
      _openIdentity();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_accountSecurity == null) {
      _accountSecurity = context.read<AccountSecurityService?>();
      _accountSecurity?.revision.addListener(_onIdentityChanged);
    }
    if (_myIdService != null) return;
    final sdk = context.read<CitizenSdk>();
    final accountSecurity =
        _accountSecurity ?? context.read<AccountSecurityService>();
    _myIdService =
        context.read<MyIdService?>() ??
        MyIdService(
          wallet: sdk,
          signing: sdk,
          chain: sdk,
          transactions: sdk,
          accountSecurity: accountSecurity,
          currentUserContext: context.read<CurrentUserContext>(),
          identityResolver: context.read<FinalizedIdentityResolver>(),
          sessionProvider: context.read<SquareSessionProvider>(),
          onChatBindingChanged: (binding, {required existingOnly}) =>
              UserNavigation.convergeChatBinding(
                context,
                binding,
                existingOnly: existingOnly,
              ),
        );
    _myIdService!.sync.addListener(_onSyncChanged);
    _openIdentity();
  }

  @override
  void dispose() {
    IdentityBadgeSnapshotStore.revision.removeListener(_onSnapshotChanged);
    _accountSecurity?.revision.removeListener(_onIdentityChanged);
    _myIdService?.sync.removeListener(_onSyncChanged);
    super.dispose();
  }

  void _onSnapshotChanged() {
    if (_myIdService != null && !_refreshing && !_submitting) {
      _loadState();
    }
  }

  MyIdSync? _pendingSync;

  void _onSyncChanged() {
    if (_submitting) return;
    final result = _myIdService!.sync.value;
    if (result == null) return;
    if (_refreshing) {
      _pendingSync = result;
    } else {
      _applySync(result);
    }
  }

  Future<void> _applySync(MyIdSync result) async {
    final generation = _loadGeneration;
    try {
      if (!await _myIdService!.isCurrentSync(result) ||
          !mounted ||
          generation != _loadGeneration) {
        return;
      }
      ++_loadGeneration;
      await _showState(result.state, loading: false);
    } on Object {
      // 本机上下文暂不可读不能把旧失败改为成功。 / The context of this machine is temporarily unreadable and cannot change the old failure to success.
    }
  }

  bool _refreshing = false;
  bool _identityChanged = false;

  Future<void> _openIdentity() async {
    await _loadState();
    if (!mounted || widget.myIdService != null) return;
    final service = _myIdService!;
    await service.resumeBindingChanges(force: true);
    if (!mounted || _submitting) return;
    try {
      await service.repairPreviousBinding((cid, address) async {
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return null;
        return await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('主账户已换绑'),
            content: Text('当前钱包已不再绑定 $cid。是否将已确认的新主账户移到钱包首位？\n$address'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('保留顺序'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('切换至新主账户'),
              ),
            ],
          ),
        );
      });
    } on Object {
      AppLog.d('identity_previous_binding_check_pending');
    }
  }

  void _onIdentityChanged() {
    _membershipGeneration++;
    if (_membership != null) setState(() => _membership = null);
    if (_submitting) return;
    if (_refreshing) {
      _identityChanged = true;
    } else {
      _loadState();
    }
  }

  Future<void> _refreshState({bool recover = false}) async {
    if (_refreshing || _submitting) return;
    _refreshing = true;
    final generation = ++_loadGeneration;
    final currentUser = context.read<CurrentUserContext?>();
    Future<String?> displayAccount() async {
      try {
        return (await currentUser?.resolve())?.accountId;
      } on FormatException {
        // 本机记录格式错误不能阻断用户主动发起的服务端恢复。
        return null;
      }
    }
    setState(() {
      _loading = true;
    });
    try {
      final account = await displayAccount();
      if (!mounted || generation != _loadGeneration) return;
      final result = await (recover
          ? _myIdService!.recoverState()
          : _myIdService!.refreshState());
      if (!mounted || generation != _loadGeneration) return;
      if (currentUser != null && await displayAccount() != account) {
        await _loadState();
        return;
      }
      if (!mounted || generation != _loadGeneration) return;
      if (result.status != MyIdStatus.queryFailed &&
          result.status != MyIdStatus.unknown) {
        await _showState(result);
      }
    } catch (error) {
      // 只记录固定错误码，保留当前展示。
      AppLog.failure(
        stage: recover ? 'registration' : 'identity',
        operation: recover && error is CitizenSdkException ? error.method : null,
        statusCode: error is SquareApiException ? error.statusCode : null,
        code: switch (error) {
          SquareApiException() => error.errorCode ?? 'service_response',
          CitizenSdkException() => 'sdk_${error.code.name}',
          AccountSecurityException() => error.code,
          MlsAuthenticationException() => error.code,
          FormatException() => 'format',
          StateError() => 'state',
          _ => 'unavailable',
        },
      );
    } finally {
      _refreshing = false;
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
      if (_identityChanged && mounted) {
        _identityChanged = false;
        await _loadState();
      }
      final pending = _pendingSync;
      _pendingSync = null;
      if (pending != null && mounted) await _applySync(pending);
    }
  }

  Future<void> _loadState() async {
    final generation = ++_loadGeneration;
    if (mounted) setState(() => _loading = true);
    MyIdState nextState;
    try {
      nextState = await _myIdService!.getState();
    } on Object {
      // 本地展示读取失败时保留错误状态，不能把未知误认成访客。 / The local display retains the error state when the reading fails, and the unknown cannot be mistaken for a visitor.
      nextState = const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.queryFailed,
        errorMessage: '本地身份读取失败',
      );
    }
    if (!mounted || generation != _loadGeneration) return;
    await _showState(nextState, loading: false);
  }

  Future<void> _showState(MyIdState state, {bool? loading}) {
    setState(() {
      _state = state;
      if (loading != null) _loading = loading;
      if (!_showsIdentity || _membership?.user.cidNumber != _state.cidNumber) {
        _membership = null;
      }
    });
    _updateBindingPage?.call();
    return _readMembership();
  }

  Future<void> _readMembership() async {
    final generation = ++_membershipGeneration;
    final cid = _showsIdentity ? _state.cidNumber?.trim() : null;
    final users = context.read<CurrentUserContext?>();
    if (cid == null || cid.isEmpty || users == null) return;
    bool current() => mounted && generation == _membershipGeneration;
    try {
      final owner = await users.resolve();
      if (!current()) return;
      final user = owner?.binding?.userIdentity;
      final accountId = owner?.accountId;
      if (_membership case final previous?) {
        if (previous.user != user || previous.accountId != accountId) {
          setState(() => _membership = null);
        }
      }
      if (user == null ||
          !user.isValid ||
          user.cidNumber != cid ||
          accountId == null ||
          owner?.binding?.accountId != accountId) {
        return;
      }
      final display = await _subscriptionService.readDisplay(user, accountId);
      if (!current() || display == null) return;
      setState(() {
        _membership = (user: user, accountId: accountId, state: display);
      });
    } on Object {
      // 展示快照不可读时保留当前身份图案，不补发会员请求。
    }
  }

  /// 右上角注册入口。 / Registration from the top right of the page.
  Future<void> _onPrimaryAction() async {
    if (_submitting || _loading) return;
    await _onRegister();
  }

  /// 注册走全 App 唯一共享流程(弹窗、余额闸、占号提交、缓存失效、成败提示全在 / Register for the only sharing process of the whole App (pop-up window, balance gate, number submission, cache invalidation, success or failure prompts are all in
  /// [startCidRegistrationFlow] 单源);本页只驱动提交阶段转圈与成功后回刷。 / [startCidRegistrationFlow] Single source); This page only drives the rotation of the submission stage and the flashback after success.
  ///
  /// [_submitting] 只跟随提交阶段(onSubmitting 回调),与旧实现一致:面板打开 / [_Submitting] Only follow the submission stage (onSubmitting callback), consistent with the old implementation: open the panel
  /// 期间不转圈;选择阶段的重入由模态面板天然阻挡。 / Do not turn around during the period; the re-entry of the selection stage is naturally blocked by the modal panel.
  Future<void> _onRegister() async {
    final registered = await startCidRegistrationFlow(
      context,
      myIdService: _myIdService,
      openTopup: widget.openRegistrationTopup,
      onSubmitting: (submitting) {
        if (mounted) setState(() => _submitting = submitting);
      },
    );
    if (registered && mounted) await _loadState();
  }

  Future<void> _onRebind(int slot) async {
    final cid = _state.cidNumber;
    if (cid == null || cid.trim().isEmpty || _submitting || _loading) return;
    final method = await showDialog<bool>(
      context: context,
      builder: (context) {
        const buttonHeight = 32.0;
        final inset = AppLayout.scaled(context, 24);
        final methodButtonStyle = TextButton.styleFrom(
          minimumSize: const Size(AppLayout.minimumTapTarget, buttonHeight),
          fixedSize: const Size.fromHeight(buttonHeight),
          foregroundColor: AppTheme.textOnPrimary,
          backgroundColor: Color.lerp(
            AppTheme.primary,
            AppTheme.textPrimary,
            0.18,
          ),
          disabledForegroundColor: AppTheme.textOnPrimary,
          disabledBackgroundColor: AppTheme.textSecondary,
          side: const BorderSide(color: AppTheme.primary),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppLayout.scaled(context, 7)),
          ),
        );
        return AlertDialog(
          scrollable: true,
          titlePadding: EdgeInsets.symmetric(horizontal: inset),
          title: Padding(
            padding: EdgeInsets.symmetric(
              vertical: AppLayout.scaled(context, 12),
            ),
            child: const Text('选择更换方式', textAlign: TextAlign.center),
          ),
          contentPadding: EdgeInsets.zero,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Divider(height: 1, thickness: 1),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  AppLayout.scaled(context, 16),
                  inset,
                  AppLayout.scaled(context, 20),
                ),
                child: const Text('自签更换：旧钱包与新钱包签名。\n双签更换：另外两个绑定钱包共同签名。'),
              ),
            ],
          ),
          actionsPadding: EdgeInsets.only(bottom: AppLayout.scaled(context, 6)),
          actions: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Flexible(
                  child: TextButton(
                    style: methodButtonStyle,
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('自签更换'),
                  ),
                ),
                Flexible(
                  child: TextButton(
                    style: methodButtonStyle,
                    onPressed: _state.accounts.length == 3
                        ? () => Navigator.pop(context, true)
                        : null,
                    child: const Text('双签更换'),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
    if (!mounted || method == null) return;
    if (method) {
      final message = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (_) => _DualRebindPage(
            service: _myIdService!,
            cid: cid,
            slot: slot,
            accounts: _state.accounts,
            network: context.read<CitizenNetwork>(),
          ),
        ),
      );
      if (!mounted || message == null) return;
      await _refreshState();
      if (mounted) _showSnack(message);
      return;
    }
    final targets = await _myIdService!.listRebindTargets();
    if (!mounted) return;
    final newAccountId = await showRebindAccountSheet(
      context,
      targets: targets
          .where(
            (account) =>
                MyIdService._canBindWallet(account, slot) &&
                !_state.accounts.contains(account.accountId),
          )
          .toList(growable: false),
    );
    if (newAccountId == null || !mounted) return;
    await _runSubmit((onProgress) async {
      await _myIdService!.rebindCidTo(
        buildContext: context,
        cidNumber: cid,
        newAccountId: newAccountId,
        slot: slot,
        onProgress: onProgress,
      );
      return '换绑完成';
    });
  }

  Future<void> _onBindBackups() async {
    final cid = _state.cidNumber;
    if (cid == null || _state.accounts.length != 1 || _submitting || _loading) {
      return;
    }
    final main = _state.accounts.single;
    final targets = (await _myIdService!.listBindableAccounts())
        .where(
          (account) =>
              MyIdService._canBindWallet(account, 1) &&
              account.accountId != main,
        )
        .toList(growable: false);
    if (!mounted) return;
    if (targets.length < 2) {
      _showSnack('请先导入两个不同的冷钱包账户', isError: true);
      return;
    }
    final first = await showRebindAccountSheet(
      context,
      targets: targets,
      title: '选择副账户 2',
    );
    if (!mounted || first == null) return;
    final second = await showRebindAccountSheet(
      context,
      targets: targets.where((account) => account.accountId != first).toList(),
      title: '选择副账户 3',
    );
    if (!mounted || second == null) return;
    await _runSubmit((onProgress) async {
      await _myIdService!.bindBackupsTo(context, cid, [
        first,
        second,
      ], onProgress: onProgress);
      return '绑定完成';
    });
  }

  Future<void> _openAccountBindings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => StatefulBuilder(
          builder: (context, update) {
            _updateBindingPage = () => update(() {});
            return Scaffold(
              appBar: AppBar(
                title: Text(Language.of(context).identityAccountBinding),
                centerTitle: true,
              ),
              body: ListView(
                padding: EdgeInsets.all(AppLayout.scaledValue(16)),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: AppLayout.scaled(context, 560),
                      ),
                      child: _buildAccountBindings(context),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    _updateBindingPage = null;
  }

  Widget _buildBindingEntry(BuildContext context) {
    return _IdentityCard(
      radius: AppTheme.radiusMd,
      child: InkWell(
        key: const ValueKey('identity-account-bindings'),
        onTap: _openAccountBindings,
        child: _IdentitySettingsRow(
          verticalPadding: 12,
          leading: const _IdentityIconTile(
            color: AppTheme.primary,
            icon: Icons.link_rounded,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  Language.of(context).identityAccountBinding,
                  style: _identityRowTitleStyle,
                ),
              ),
              _identityRowChevron(color: AppTheme.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAccountBindings(BuildContext context) {
    final language = Language.of(context);
    final accounts = _showsIdentity && _hasCid
        ? _state.accounts
        : const <String>[];
    final network = this.context.read<CitizenNetwork?>();
    final canAct = !_loading && !_submitting;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var slot = 0; slot < 3; slot++) ...[
          if (slot > 0) SizedBox(height: AppLayout.scaledValue(12)),
          _IdentityCard(
            radius: AppTheme.radiusMd,
            child: _buildBindingRow(
              slot: slot,
              label: slot == 0
                  ? language.uiMasterAccount
                  : language.identityBackupAccount,
              address: slot < accounts.length
                  ? network == null
                        ? accounts[slot]
                        : citizenCc58FromAccountId(network, accounts[slot])
                  : null,
              canAct: canAct,
              canBind: slot > 0 && accounts.length == 1,
            ),
          ),
        ],
        if (_showsIdentity && _bindingProgress != null)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(16),
              vertical: AppLayout.scaledValue(8),
            ),
            child: _BindingProgress(_bindingProgress!),
          ),
      ],
    );
  }

  Widget _buildBindingRow({
    required int slot,
    required String label,
    required String? address,
    required bool canAct,
    required bool canBind,
  }) {
    final language = Language.of(context);
    final row = _IdentitySettingsRow(
      key: ValueKey('identity-account-slot-$slot'),
      leading: _IdentityIconTile(
        color: AppTheme.primary,
        icon: slot == 0 ? Icons.verified_user_outlined : Icons.shield_outlined,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          // 名称跟随左侧图标，地址区占满剩余宽度，箭头贴右。
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth * 0.33,
              ),
              child: Text(label, style: _identityRowTitleStyle),
            ),
            if (address != null) ...[
              const SizedBox(width: AppLayout.spaceSm),
              Expanded(
                child: _IdentityBindingAddress(
                  address: address,
                  style: _identityRowSubtitleStyle,
                  separator: '......',
                  maxPrefixLength: 8,
                ),
              ),
              const SizedBox(width: AppLayout.spaceMd),
              _identityRowChevron(startInset: 0),
            ] else if (canBind) ...[
              const Spacer(),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * 0.4,
                ),
                child: TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, AppLayout.minimumTapTarget),
                    padding: EdgeInsets.zero,
                    alignment: AlignmentDirectional.centerEnd,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: canAct ? _onBindBackups : null,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: Text(language.identityBindAction)),
                      _identityRowChevron(),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    if (address == null) return row;
    return Semantics(
      button: true,
      enabled: canAct,
      hint: language.identityReplaceAction,
      child: InkWell(onTap: canAct ? () => _onRebind(slot) : null, child: row),
    );
  }

  /// 统一提交外壳：动作与本地身份回刷均完成后才报告成功;不吞异常。 / Unified submission of the shell: the action and the local identity flashback are completed before the success is reported; do not swallow the abnormality.
  Future<void> _runSubmit(
    Future<String> Function(ValueChanged<String> onProgress) action,
  ) async {
    setState(() {
      _submitting = true;
      _bindingProgress = '正在核对链上绑定';
    });
    _updateBindingPage?.call();
    try {
      final message = await action((progress) {
        if (!mounted) return;
        setState(() => _bindingProgress = progress);
        _updateBindingPage?.call();
      });
      if (!mounted) return;
      final cid = _state.cidNumber;
      final updated = await _myIdService!.refreshFinalizedState();
      if (!mounted) return;
      await _showState(updated);
      if (!mounted) return;
      if (_state.status == MyIdStatus.queryFailed || _state.cidNumber != cid) {
        throw const AccountSecurityException('链上已换绑，身份显示尚未同步，请勿重复换绑');
      }
      _showSnack(message);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(_describeError(error), isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
          _bindingProgress = null;
        });
        _updateBindingPage?.call();
      }
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(identityCidUiText(message)),
        backgroundColor: isError ? AppTheme.danger : null,
      ),
    );
  }

  String _describeError(Object error) {
    if (error is AccountSecurityException) return error.message;
    final text = error.toString();
    const prefix = 'Exception: ';
    return text.startsWith(prefix) ? text.substring(prefix.length) : text;
  }

  Widget _buildIdentitySummary(BuildContext context) {
    final language = Language.of(context);
    final isVisitor =
        _showsIdentity && _state.tier == MyIdTier.visitor && !_hasCid;
    final cid = _showsIdentity ? _state.cidNumber?.trim() : null;
    final subtitle = cid == null || cid.isEmpty
        ? (isVisitor ? language.identityVisitor : null)
        : formatIdentityCidText(cid);
    final membership = _membership?.state;
    final badge = cid != null && cid.isNotEmpty
        ? identityBadgeStyle(
            cidNumber: cid,
            cidLevel: _state.cidLevel,
            memberLevel: membership?.memberLevel,
            membergateActive: membership?.displayActive == true,
          )
        : null;
    return _IdentityCard(
      radius: AppTheme.radiusMd,
      child: InkWell(
        key: const ValueKey('identity-overview'),
        onTap: () => Navigator.of(context).push<void>(
          MaterialPageRoute(builder: (_) => const _IdentityIntroductionPage()),
        ),
        child: _IdentitySettingsRow(
          verticalPadding: 12,
          leading: switch (badge) {
            final IdentityBadgeStyle style => _IdentityIconTile(
              color: style.color,
              badge: IdentityBadge(
                style: style,
                size: AppLayout.scaledValue(_IdentityIconTile.glyphSize),
                tooltip: identityBadgeLabel(style),
              ),
            ),
            null => const _IdentityIconTile(
              color: AppTheme.textSecondary,
              icon: Icons.person_outline_rounded,
            ),
          },
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      language.localeName == 'zh'
                          ? '用户身份'
                          : language.uiIdentity,
                      style: _identityRowTitleStyle,
                    ),
                    SizedBox(height: AppLayout.scaledValue(2)),
                    Visibility(
                      visible: subtitle != null,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: Text(
                        subtitle ?? ' ',
                        textAlign: TextAlign.start,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _identityRowSubtitleStyle,
                      ),
                    ),
                  ],
                ),
              ),
              if (_showsIdentity &&
                  (!_hasCid ||
                      _state.isCitizen ||
                      _state.realNameIdentity != null)) ...[
                SizedBox(width: AppLayout.scaledValue(8)),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: AppLayout.scaledValue(96),
                  ),
                  child: _IdentityTag(
                    kind: badge?.kind ?? IdentityBadgeKind.anonymousCitizen,
                    realName: _state.isCitizen ? null : _state.realNameIdentity,
                  ),
                ),
              ],
              _identityRowChevron(color: AppTheme.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiIdentity),
        centerTitle: true,
        actions: [
          if (_canRegister)
            _submitting
                ? Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 18),
                    ),
                    child: Center(
                      child: SizedBox(
                        width: AppLayout.scaled(context, 18),
                        height: AppLayout.scaled(context, 18),
                        child: const CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : Padding(
                    padding: EdgeInsets.only(
                      right: AppLayout.scaled(context, 4),
                    ),
                    child: TextButton(
                      onPressed: _loading ? null : _onPrimaryAction,
                      child: const Text('注册'),
                    ),
                  ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _refreshState(recover: true),
        child: ListView(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 16),
            vertical: AppLayout.scaled(context, 12),
          ),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (_loading)
              LinearProgressIndicator(minHeight: AppLayout.scaled(context, 2))
            else
              SizedBox(height: AppLayout.scaled(context, 2)),
            SizedBox(height: AppLayout.scaled(context, 14)),
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: AppLayout.scaled(context, 560),
                ),
                child: Column(
                  children: [
                    _buildIdentitySummary(context),
                    SizedBox(height: AppLayout.scaledValue(20)),
                    _buildBindingEntry(context),
                    SizedBox(height: AppLayout.scaledValue(16)),
                    for (final field in _identityDetails(context))
                      Padding(
                        padding: EdgeInsets.only(
                          bottom: AppLayout.scaledValue(6),
                        ),
                        child: field,
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _identityDetails(BuildContext context) {
    final language = Language.of(context);
    final showVoting = _showsIdentity && _state.isCitizen;
    final showCandidate = _showsIdentity && _state.tier == MyIdTier.candidate;
    final fields = [
      (
        'residence',
        Icons.location_on_outlined,
        language.identityResidenceDistrict,
        showVoting ? _displayValue(_state.residenceDistrict) : null,
        AppTheme.identityVoting,
      ),
      (
        'status',
        Icons.fact_check_outlined,
        language.reviewIdentityStatus,
        showVoting ? _statusText(_state.status) : null,
        AppTheme.identityVoting,
      ),
      (
        'validity',
        Icons.event_available_outlined,
        language.identityValidity,
        showVoting ? _validityText() : null,
        AppTheme.identityVoting,
      ),
      (
        'name',
        Icons.person_outline_rounded,
        language.identityCitizenName,
        showCandidate
            ? _displayValue(
                '${_state.familyName ?? ''}${_state.givenName ?? ''}',
              )
            : null,
        AppTheme.identityCandidate,
      ),
      (
        'sex',
        Icons.wc_outlined,
        language.identitySex,
        showCandidate ? _displayValue(_state.citizenSexLabel) : null,
        AppTheme.identityCandidate,
      ),
      (
        'birth-date',
        Icons.calendar_today_outlined,
        language.reviewDateOfBirth,
        showCandidate ? (_formatDate(_state.citizenBirthDate) ?? '—') : null,
        AppTheme.identityCandidate,
      ),
      (
        'birth-place',
        Icons.place_outlined,
        language.reviewPlaceOfBirth,
        showCandidate ? _displayValue(_state.birthDistrict) : null,
        AppTheme.identityCandidate,
      ),
    ];
    return [
      for (final (key, icon, title, value, color) in fields)
        _IdentityCard(
          radius: AppTheme.radiusMd,
          child: _IdentitySettingsRow(
            verticalPadding: 12,
            key: ValueKey('identity-detail-$key'),
            leading: _IdentityIconTile(
              color: color,
              outline: color,
              icon: icon,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(child: Text(title, style: _identityRowTitleStyle)),
                if (value != null) ...[
                  SizedBox(width: AppLayout.scaledValue(8)),
                  Expanded(
                    flex: 2,
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                        end: AppLayout.scaledValue(
                          _identityChevronGlyphEndInset,
                        ),
                      ),
                      child: key == 'validity'
                          ? SizedBox(
                              height: AppLayout.scaledValue(
                                _IdentityIconTile.size,
                              ),
                              child: FittedBox(
                                alignment: AlignmentDirectional.centerEnd,
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  value,
                                  textAlign: TextAlign.end,
                                  style: _identityRowValueStyle.copyWith(
                                    height: 1.15,
                                  ),
                                ),
                              ),
                            )
                          : Text(
                              value,
                              textAlign: TextAlign.end,
                              style: _identityRowValueStyle,
                            ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
    ];
  }

  String _validityText() {
    final from = _formatDate(_state.passportValidFrom);
    final until = _formatDate(_state.passportValidUntil);
    if (from == null || until == null) return '—';
    return '$from 至\n$until 止';
  }

  static String _displayValue(String? input) {
    final value = input?.trim() ?? '';
    return value.isEmpty ? '—' : value;
  }

  static String _statusText(MyIdStatus? status) => switch (status) {
    MyIdStatus.normal => '正常',
    MyIdStatus.notYetValid => '未生效',
    MyIdStatus.expired => '已过期',
    MyIdStatus.revoked => '已吊销',
    _ => '—',
  };

  static String? _formatDate(String? raw) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return null;
    final parts = value.split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    return '${year.toString().padLeft(4, '0')}年'
        '${month.toString().padLeft(2, '0')}月'
        '${day.toString().padLeft(2, '0')}日';
  }
}

TextStyle get _identityRowTitleStyle => TextStyle(
  fontSize: AppLayout.scaledValue(15),
  fontWeight: FontWeight.w500,
  color: AppTheme.textPrimary,
);

TextStyle get _identityRowValueStyle => TextStyle(
  fontSize: AppLayout.scaledValue(13),
  color: AppTheme.textSecondary,
);

TextStyle get _identityRowSubtitleStyle => TextStyle(
  fontSize: AppLayout.scaledValue(12),
  color: AppTheme.textTertiary,
);

// The bundled MaterialIcons glyph ends at x=15.984375 in a 24px icon box.
const double _identityChevronGlyphEndInset = 8.015625;

Widget _identityRowChevron({Color? color, double startInset = 4}) => Padding(
  padding: EdgeInsetsDirectional.only(start: AppLayout.scaledValue(startInset)),
  child: Icon(
    Icons.chevron_right,
    size: AppLayout.scaledValue(AppLayout.iconStandard),
    color: color,
  ),
);

class _IdentityBindingAddress extends StatelessWidget {
  const _IdentityBindingAddress({
    required this.address,
    required this.style,
    this.separator = '…',
    this.maxPrefixLength,
  });

  final String address;
  final TextStyle style;
  final String separator;
  final int? maxPrefixLength;

  @override
  Widget build(BuildContext context) {
    final textStyle = DefaultTextStyle.of(context).style.merge(style);
    return LayoutBuilder(
      builder: (context, constraints) => FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          _fitAddress(context, textStyle, constraints.maxWidth),
          semanticsLabel: address,
          textDirection: TextDirection.ltr,
          softWrap: false,
          maxLines: 1,
          overflow: TextOverflow.visible,
          style: textStyle,
        ),
      ),
    );
  }

  String _fitAddress(BuildContext context, TextStyle style, double width) {
    if (address.length <= 2) return address;
    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    bool fits(String value) {
      painter.text = TextSpan(text: value, style: style);
      painter.layout();
      return painter.width <= width;
    }

    try {
      if (fits(address)) return address;
      var start = 2;
      var end = address.length - 1;
      // Even the narrowest row keeps both ends; the fitted box protects the
      // final glyph if the platform lays out text wider than measured.
      var result = '${address[0]}$separator${address[address.length - 1]}';
      while (start <= end) {
        final count = (start + end) ~/ 2;
        final leading = min(count ~/ 2, maxPrefixLength ?? count);
        final trailing = count - leading;
        final shortened =
            '${address.substring(0, leading)}$separator'
            '${address.substring(address.length - trailing)}';
        if (fits(shortened)) {
          result = shortened;
          start = count + 1;
        } else {
          end = count - 1;
        }
      }
      return result;
    } finally {
      painter.dispose();
    }
  }
}

class _IdentityCard extends StatelessWidget {
  const _IdentityCard({required this.child, this.radius = AppTheme.radiusLg});

  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) => Material(
    color: AppTheme.surfaceCard,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(radius)),
      side: const BorderSide(color: AppTheme.border),
    ),
    child: child,
  );
}

class _IdentityIconTile extends StatelessWidget {
  static const double size = 36;
  static const double glyphSize = 20;

  const _IdentityIconTile({
    required this.color,
    this.outline,
    this.icon,
    this.badge,
  }) : assert((icon == null) != (badge == null));

  final Color color;
  final Color? outline;
  final IconData? icon;
  final Widget? badge;

  @override
  Widget build(BuildContext context) => Container(
    width: AppLayout.scaledValue(size),
    height: AppLayout.scaledValue(size),
    decoration: BoxDecoration(
      color: outline == null ? color.withAlpha(20) : AppTheme.surfaceCard,
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
      border: switch ((outline, badge)) {
        (final Color outline, _) => Border.all(color: outline.withAlpha(128)),
        (null, final Widget _) => Border.all(color: color.withAlpha(64)),
        _ => null,
      },
    ),
    alignment: Alignment.center,
    child:
        badge ?? Icon(icon, size: AppLayout.scaledValue(glyphSize), color: color),
  );
}

class _IdentitySettingsRow extends StatelessWidget {
  const _IdentitySettingsRow({
    super.key,
    required this.leading,
    required this.child,
    this.verticalPadding = 8,
  });

  final Widget leading;
  final Widget child;
  final double verticalPadding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: AppLayout.scaledValue(16),
      vertical: AppLayout.scaledValue(verticalPadding),
    ),
    child: Row(
      children: [
        leading,
        SizedBox(width: AppLayout.scaledValue(14)),
        Expanded(child: child),
      ],
    ),
  );
}

class _IdentityIntroductionPage extends StatelessWidget {
  const _IdentityIntroductionPage();

  @override
  Widget build(BuildContext context) {
    final language = Language.of(context);
    final identities = [
      (
        language.identityResident,
        IdentityBadgeKind.anonymousResident,
        language.identityResidentDescription,
        true,
      ),
      (
        language.citizenTab,
        IdentityBadgeKind.anonymousCitizen,
        language.identityCitizenDescription,
        true,
      ),
      (
        language.citizenTab,
        IdentityBadgeKind.votingCitizen,
        language.identityVotingCitizenDescription,
        false,
      ),
      (
        language.citizenTab,
        IdentityBadgeKind.candidateCitizen,
        language.identityCandidateCitizenDescription,
        false,
      ),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(language.identityIntroduction),
        centerTitle: true,
      ),
      body: ListView(
        padding: EdgeInsets.all(AppLayout.scaledValue(16)),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: AppLayout.scaledValue(560)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (role, kind, description, hasRealName) in identities)
                    Padding(
                      padding: EdgeInsets.only(
                        bottom: AppLayout.scaledValue(12),
                      ),
                      child: _IdentityCard(
                        child: _IdentitySettingsRow(
                          verticalPadding: 20,
                          leading: _IdentityIconTile(
                            color: AppTheme.identityBadgeWithoutMembership,
                            badge: IdentityBadge(
                              style: IdentityBadgeStyle(
                                color: AppTheme.identityBadgeWithoutMembership,
                                kind: kind,
                              ),
                              size: AppLayout.scaledValue(24),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: AppLayout.scaledValue(8),
                                runSpacing: AppLayout.scaledValue(4),
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(role, style: _identityRowTitleStyle),
                                  if (hasRealName)
                                    Wrap(
                                      spacing: AppLayout.scaledValue(8),
                                      runSpacing: AppLayout.scaledValue(4),
                                      children: [
                                        _IdentityTag(kind: kind, realName: false),
                                        _IdentityTag(kind: kind, realName: true),
                                      ],
                                    )
                                  else
                                    _IdentityTag(kind: kind),
                                ],
                              ),
                              SizedBox(height: AppLayout.scaledValue(4)),
                              Text(
                                description,
                                style: _identityRowValueStyle.copyWith(
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 身份胶囊复用徽章内芯。已确认的匿名状态使用灰色。
class _IdentityTag extends StatelessWidget {
  const _IdentityTag({required this.kind, this.realName});

  final IdentityBadgeKind kind;
  final bool? realName;

  @override
  Widget build(BuildContext context) {
    final language = Language.of(context);
    final color = realName == false ? AppTheme.textSecondary : AppTheme.primary;
    final iconSlot = AppLayout.scaled(context, 12);
    final label = realName == true
        ? language.identityRealName
        : switch (kind) {
            IdentityBadgeKind.anonymousResident ||
            IdentityBadgeKind.anonymousCitizen => language.identityAnonymous,
            IdentityBadgeKind.votingCitizen => language.identityVoting,
            IdentityBadgeKind.candidateCitizen => language.uiCampaign,
          };
    return Container(
      key: ValueKey('identity-tag-${kind.name}${realName == true ? '-real-name' : ''}'),
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, AppLayout.spaceSm),
        vertical: AppLayout.scaled(context, 3),
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(999)),
        border: Border.all(color: color.withAlpha(64)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: iconSlot,
            child: Center(
              child: _IdentityGlyph(
                kind: kind,
                size: kind == IdentityBadgeKind.anonymousCitizen
                    ? AppLayout.scaled(context, 10)
                    : iconSlot,
                color: color,
              ),
            ),
          ),
          SizedBox(width: AppLayout.scaled(context, 3)),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 11),
                height: 1.2,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// 从已过滤的本机其他账户中选择CID换绑目标。 / Select the CID replacement target from the other local accounts that have been filtered.

/// 弹出“更换身份CID号绑定的账户”底部面板：从本地其他账户中挑选新的签名账户。 / Pop up the bottom panel of "Change the account bound by the identity CID number": choose a new signed account from other local accounts.
///
/// 返回选定账户的 `accountId`;取消 / 无可选账户返回 `null`。授权与提交由调用方 / Return the `accountId` of the selected account; cancel / return `null` without optional account. Authorization and submission are made by the caller
/// ([MyIdService.rebindCidTo])承接;目标账户已由调用方过滤掉当前身份账户。 / ([MyIdService.rebindCidTo]) Undertake; The target account has been filtered out of the current identity account by the caller.
class _DualRebindPage extends StatefulWidget {
  const _DualRebindPage({
    required this.service,
    required this.cid,
    required this.slot,
    required this.accounts,
    required this.network,
  });

  final MyIdService service;
  final String cid;
  final int slot;
  final List<String> accounts;
  final CitizenNetwork network;

  @override
  State<_DualRebindPage> createState() => _DualRebindPageState();
}

class _DualRebindPageState extends State<_DualRebindPage> {
  final _address = TextEditingController();
  ({
    SelfRebindAuthorizationContext binding,
    String submitter,
    Uint8List signature,
  })?
  _proof;
  String? _error;
  String? _progress;
  bool _busy = false;
  bool _submitting = false;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _changed() => setState(() {
    _proof = null;
    _error = null;
  });

  Future<void> _sign(String signer) async {
    if (_busy) return;
    final String target;
    try {
      target = citizenAccountIdFromBytes(
        citizenAccountIdBytesFromCc58(widget.network, _address.text.trim()),
      );
      if (widget.accounts.contains(target)) {
        throw const FormatException('新地址不能是当前绑定账户');
      }
    } on FormatException catch (error) {
      setState(() => _error = error.message);
      return;
    }
    final pending = _proof;
    setState(() {
      _busy = true;
      _error = null;
      _progress = '正在核对链上绑定';
    });
    if (pending == null) {
      try {
        final proof = await widget.service.authorizeDualRebind(
          context,
          widget.cid,
          widget.slot,
          target,
          signer,
          onProgress: _showProgress,
        );
        if (mounted) setState(() => _proof = proof);
      } on Object catch (error) {
        if (mounted) {
          setState(() {
            _error = error is AccountSecurityException
                ? error.message
                : error.toString();
          });
        }
      } finally {
        if (mounted) {
          setState(() {
            _busy = false;
            _progress = null;
          });
        }
      }
      return;
    }
    if (signer != pending.submitter) {
      setState(() {
        _busy = false;
        _progress = null;
      });
      return;
    }
    setState(() => _submitting = true);
    var result = '换绑完成';
    try {
      await widget.service.submitDualRebind(
        context,
        widget.cid,
        widget.slot,
        target,
        pending,
        onProgress: _showProgress,
      );
    } on Object catch (error) {
      result = error.toString().contains('交易失败')
          ? '换绑失败'
          : '换绑未确认：${error.toString()}';
    }
    if (!mounted) return;
    setState(() => _submitting = false);
    Navigator.of(context).pop(result);
  }

  void _showProgress(String progress) {
    if (mounted) setState(() => _progress = progress);
  }

  @override
  Widget build(BuildContext context) {
    final retained = [...widget.accounts]..removeAt(widget.slot);
    return PopScope(
      canPop: !_submitting,
      child: Scaffold(
        appBar: AppBar(title: const Text('双签更换')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('新地址'),
            TextField(
              controller: _address,
              enabled: !_busy,
              onChanged: (_) => _changed(),
              decoration: InputDecoration(
                errorText: _error,
                suffixIcon: _busy
                    ? null
                    : AddressScanButton(
                        onAddressScanned: (value) {
                          _address.text = value;
                          _changed();
                        },
                      ),
              ),
            ),
            if (_progress != null) _BindingProgress(_progress!),
            for (final account in retained)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(citizenCc58FromAccountId(widget.network, account)),
                trailing: TextButton(
                  onPressed:
                      _busy || (_proof != null && _proof!.submitter != account)
                      ? null
                      : () => _sign(account),
                  child: Text(
                    _proof != null && _proof!.submitter != account
                        ? '已签名'
                        : '签名',
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BindingProgress extends StatelessWidget {
  const _BindingProgress(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          const SizedBox.square(
            dimension: 15,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(message)),
        ],
      ),
    ),
  );
}

Future<String?> showRebindAccountSheet(
  BuildContext context, {
  required List<CitizenWalletStateAccount> targets,
  String? title,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (_) => RebindAccountSheet(targets: targets, title: title),
  );
}

class RebindAccountSheet extends StatelessWidget {
  const RebindAccountSheet({super.key, required this.targets, this.title});

  final List<CitizenWalletStateAccount> targets;
  final String? title;

  static String _rebindShortAddress(String value) {
    if (value.length <= 18) return value;
    return '${value.substring(0, 8)}…${value.substring(value.length - 8)}';
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: AppLayout.scaled(context, 36),
                height: AppLayout.scaled(context, 4),
                margin: EdgeInsets.only(bottom: AppLayout.scaled(context, 16)),
                decoration: BoxDecoration(
                  color: AppTheme.textTertiary,
                  borderRadius: BorderRadius.circular(AppLayout.scaledValue(2)),
                ),
              ),
            ),
            Text(
              title ?? Language.of(context).uiChangeTheAccountBound,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 17),
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 6)),
            Text(
              Language.of(context).changeTheSigningAccount,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12),
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            if (targets.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                decoration: AppTheme.bannerDecoration(AppTheme.warning),
                child: Text(
                  Language.of(context).uiThereIsCurrentlyNo,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 12),
                    height: 1.5,
                    color: AppTheme.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else
              ...targets.map(
                (account) => Padding(
                  padding: EdgeInsets.only(
                    bottom: AppLayout.scaled(context, 10),
                  ),
                  child: _AccountOption(
                    account: account,
                    shortAddress: _rebindShortAddress(account.cc58Address),
                    onTap: () => Navigator.of(context).pop(account.accountId),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 单个可换绑账户行:账户名 + 序号 + 短地址,点击即选中并回传。 / A single rebindable account line: account name + serial number + short address, click to select and send back.
class _AccountOption extends StatelessWidget {
  const _AccountOption({
    required this.account,
    required this.shortAddress,
    required this.onTap,
  });

  final CitizenWalletStateAccount account;
  final String shortAddress;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.all(AppLayout.scaled(context, 14)),
        decoration: BoxDecoration(
          color: AppTheme.surfaceCard,
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          border: Border.all(color: AppTheme.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          account.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 15),
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ),
                      SizedBox(width: AppLayout.scaled(context, 8)),
                      Text(
                        '#${account.accountIndex}',
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 12),
                          color: AppTheme.textTertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: AppLayout.scaled(context, 3)),
                  Text(
                    shortAddress,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      fontFamily: 'monospace',
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right,
              color: AppTheme.textTertiary,
              size: AppLayout.scaled(context, 20),
            ),
          ],
        ),
      ),
    );
  }
}

// 展示身份徽章及未注册引导。 / Display identity badges and unregistered guidance.

/// 身份决定徽章内芯；会员档位只决定扇贝底色。
enum IdentityBadgeKind {
  anonymousResident,
  anonymousCitizen,
  votingCitizen,
  candidateCitizen,
}

class IdentityBadgeStyle {
  const IdentityBadgeStyle({required this.color, this.kind, this.memberLevel});

  final Color color;

  /// 套餐和档位图例只画扇贝，因此没有身份内芯。
  final IdentityBadgeKind? kind;
  final String? memberLevel;
}

final _badgeCidPattern = RegExp(
  r'^[A-Z0-9]{5}-(CTZN|NATP)[A-Z0-9]?-[0-9]{9}-([0-9]{4,10})$',
);

String? _badgeCidInstitution(String? cidNumber) {
  final match = _badgeCidPattern.firstMatch(cidNumber?.trim() ?? '');
  if (match == null) return null;
  final yearText = match.group(2)!;
  final year = int.parse(yearText);
  if (year > 0xffffffff || year.toString().padLeft(4, '0') != yearText) {
    return null;
  }
  return match.group(1);
}

/// 会员必须是已知档位且已生效，身份内芯在会员变化时保持不变。
IdentityBadgeStyle? identityBadgeStyle({
  String? cidNumber,
  required String? cidLevel,
  required String? memberLevel,
  required bool membergateActive,
  bool membershipKnown = true,
}) {
  final institution = _badgeCidInstitution(cidNumber);
  final kind = institution == kCidInstitutionResident
      ? IdentityBadgeKind.anonymousResident
      : switch (cidLevel) {
          'candidate' => IdentityBadgeKind.candidateCitizen,
          'voting' => IdentityBadgeKind.votingCitizen,
          _ when institution == kCidInstitutionCitizen =>
            IdentityBadgeKind.anonymousCitizen,
          _ => null,
        };
  if (kind == null) return null;

  final memberColor = membergateActive
      ? membershipTierColor(memberLevel)
      : null;
  return IdentityBadgeStyle(
    kind: kind,
    color: memberColor ?? (membershipKnown ? AppTheme.identityBadgeWithoutMembership : AppTheme.textTertiary),
    memberLevel: memberColor == null ? null : memberLevel,
  );
}

String identityBadgeLabel(IdentityBadgeStyle style) {
  final identity = switch (style.kind) {
    IdentityBadgeKind.anonymousResident => '匿名居民',
    IdentityBadgeKind.anonymousCitizen => '匿名公民',
    IdentityBadgeKind.votingCitizen => '投票公民',
    IdentityBadgeKind.candidateCitizen => '竞选公民',
    null => null,
  };
  final membership = membershipTierName(style.memberLevel);
  return [identity, membership].nonNulls.join(' · ');
}

/// 全 App 共用的扇贝徽章。纯色档位图例省略内芯。
class IdentityBadge extends StatelessWidget {
  const IdentityBadge({
    super.key,
    required this.style,
    this.size = 24,
    this.tooltip = '',
  });

  final IdentityBadgeStyle style;
  final double size;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final kind = style.kind;
    final fraction = switch (kind) {
      IdentityBadgeKind.anonymousCitizen => 0.34,
      IdentityBadgeKind.anonymousResident ||
      IdentityBadgeKind.votingCitizen => 0.60,
      IdentityBadgeKind.candidateCitizen => 0.64,
      null => 0.0,
    };
    final badge = SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _RosetteBadgePainter(color: style.color),
        child: kind == null
            ? null
            : Center(
                child: _IdentityGlyph(
                  kind: kind,
                  size: size * fraction,
                  color: Colors.white,
                ),
              ),
      ),
    );
    return tooltip.isEmpty ? badge : Tooltip(message: tooltip, child: badge);
  }
}

class _IdentityGlyph extends StatelessWidget {
  const _IdentityGlyph({
    required this.kind,
    required this.size,
    required this.color,
  });

  final IdentityBadgeKind kind;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final asset = switch (kind) {
      IdentityBadgeKind.anonymousResident => 'person-private.svg',
      IdentityBadgeKind.votingCitizen => 'voteinfo.svg',
      IdentityBadgeKind.candidateCitizen => 'star.svg',
      IdentityBadgeKind.anonymousCitizen => null,
    };
    if (asset == null) {
      return CustomPaint(
        size: Size.square(size),
        painter: _IdentityPersonPainter(color),
      );
    }
    return SvgPicture.asset(
      'packages/citizen_assets/icons/$asset',
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
      excludeFromSemantics: true,
    );
  }
}

class _RosetteBadgePainter extends CustomPainter {
  _RosetteBadgePainter({required this.color});

  final Color color;

  // 8 个花瓣圆心（24 网格坐标），围绕中心圆构成扇贝勋章。 / The center of 8 petals (24 grid coordinates) forms the scallop medal around the central circle.
  static const List<Offset> _bumps = [
    Offset(18, 12),
    Offset(16.24, 16.24),
    Offset(12, 18),
    Offset(7.76, 16.24),
    Offset(6, 12),
    Offset(7.76, 7.76),
    Offset(12, 6),
    Offset(16.24, 7.76),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24.0;
    Offset p(double x, double y) => Offset(x * scale, y * scale);
    final center = p(12, 12);

    final fill = Paint()
      ..color = color
      ..isAntiAlias = true;
    for (final bump in _bumps) {
      canvas.drawCircle(p(bump.dx, bump.dy), 4.3 * scale, fill);
    }
    canvas.drawCircle(center, 7.6 * scale, fill);
  }

  @override
  bool shouldRepaint(covariant _RosetteBadgePainter old) => old.color != color;
}

class _IdentityPersonPainter extends CustomPainter {
  _IdentityPersonPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // 保留原徽章小人的轮廓，按内芯的 9 点画框缩放。
    canvas.save();
    canvas.scale(size.width / 9);
    canvas.translate(-7.5, -7.4);
    final fill = Paint()..color = color;
    canvas.drawCircle(const Offset(12, 9.7), 2.3, fill);
    final shoulders = Path()
      ..moveTo(7.7, 16.4)
      ..cubicTo(7.7, 14.0, 9.6, 12.7, 12, 12.7)
      ..cubicTo(14.4, 12.7, 16.3, 14.0, 16.3, 16.4)
      ..close();
    canvas.drawPath(shoulders, fill);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _IdentityPersonPainter old) =>
      old.color != color;
}

// 统一呈现明确未注册状态的引导及公民服务入口门禁。 / Uniformly present the guidance of unregistered status and citizen service entrance access control.

/// 「尚未注册」统一引导 —— 全 App 唯一的未注册页面态组件。 / "Not Registered" Unified Guide - The Only Unregistered Page State Component In The Whole App.
///
/// 「已有钱包、未注册 CID」是合法用户状态,需要 CID 的页面(广场、聊天、创作者…) / "Have a wallet, unregistered CID" is the legal user status, which requires CID pages (square, chat, creator...)
/// 在主体区显示本组件,而不是把 fail-closed 的正确拦截包装成报错文案。 / Display this component in the main area, instead of packaging the correct interception of fail-closed into error copy.
/// 点「注册」**就地**弹出统一注册面板([startCidRegistrationFlow],与身份页 / Click "Register" ** on the spot ** to pop up the unified registration panel ([startCidRegistrationFlow], and the identity page
/// 右上角「注册」同一条链路),不跳转身份页。 / "Register" the same link in the upper right corner), do not jump to the identity page.
///
/// [description] 由调用方传一句该页专属说明(如「注册后即可使用聊天与通讯录。」); / [Description] The caller sends an exclusive description of this page (such as "You can use chat and address book after registration");
/// [onRegistered] 在占号提交成功后回调,调用方借此就地回刷(占号不改钱包列表, / [onRegistered] Call back after the account is successfully submitted, and the caller uses this to brush back on the site (the account does not change the wallet list,
/// 不改变账户目录时仍需靠 finalized 身份 revision 或本回调驱动刷新。 / If you don't change the account directory, you still need to rely on finalized identity revision or this callback drive to refresh.
class IdentityRegisterGuide extends StatefulWidget {
  const IdentityRegisterGuide({
    super.key,
    required this.description,
    this.onRegistered,
  });

  final String description;
  final VoidCallback? onRegistered;

  @override
  State<IdentityRegisterGuide> createState() => _IdentityRegisterGuideState();
}

class _IdentityRegisterGuideState extends State<IdentityRegisterGuide> {
  bool _registering = false;

  Future<void> _onRegister() async {
    if (_registering) return;
    // 身份同步广播会重建引导；弹窗必须归属仍挂载的页面，而不是临时按钮。 / Identity synchronization broadcast will rebuild the boot; the pop-up window must belong to the page that is still mounted, not the temporary button.
    final pageContext = Scaffold.maybeOf(context)?.context ?? context;
    setState(() => _registering = true);
    try {
      final registered = await startCidRegistrationFlow(pageContext);
      if (registered) widget.onRegistered?.call();
    } finally {
      if (mounted) setState(() => _registering = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 32, 32, 80),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: AppLayout.scaled(context, 84),
              height: AppLayout.scaled(context, 84),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.10),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: SvgPicture.asset(
                'packages/citizen_assets/icons/file-user.svg',
                width: AppLayout.scaled(context, 40),
                height: AppLayout.scaled(context, 40),
                colorFilter: const ColorFilter.mode(
                  AppTheme.primary,
                  BlendMode.srcIn,
                ),
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 18)),
            Text(
              Language.of(context).uiNotRegisteredYet,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 17),
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 10)),
            Text(
              widget.description,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 13),
                height: 1.6,
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 22)),
            SizedBox(
              height: AppLayout.scaled(context, 44),
              child: FilledButton(
                onPressed: _registering ? null : _onRegister,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: AppLayout.scaled(context, 22),
                  ),
                  child: Text(Language.of(context).uiRegister),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 社交详情与编辑直达入口的统一门禁；未确认身份CID号前不挂载业务子页面。 / Unified access control for social details and editing directly to the entrance; do not mount the business subpage before the identity CID number is confirmed.
/// 外层 WalletGate 已处理无钱包，这里只处理公民服务业务身份。 / The outer layer WalletGate has been processed without a wallet, and it only handles citizen service business status.
class CitizenServiceGate extends StatefulWidget {
  const CitizenServiceGate({
    super.key,
    required this.title,
    required this.description,
    this.child,
    this.builder,
    this.fallbackFloatingActionButton,
  }) : assert((child == null) != (builder == null));

  final String title;
  final String description;
  final Widget? child;

  /// 未就绪/未注册壳的固定展示入口；不提前挂载业务child或建立会话。 / Fixed display entrance of unready/unregistered shell; do not mount business child or establish a session in advance.
  final Widget? fallbackFloatingActionButton;
  final Widget Function(String cidNumber)? builder;

  @override
  State<CitizenServiceGate> createState() => _CitizenServiceGateState();
}

class _CitizenServiceGateState extends State<CitizenServiceGate> {
  CidBusinessGate? _gate;
  CidBusinessDecision? _decision;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final gate = context.read<CidBusinessGate>();
    if (identical(_gate, gate)) return;
    _gate?.revision.removeListener(_onRevision);
    _gate = gate;
    gate.revision.addListener(_onRevision);
    _resolve(initial: true);
  }

  @override
  void dispose() {
    _generation++;
    _gate?.revision.removeListener(_onRevision);
    super.dispose();
  }

  void _onRevision() => _resolve();

  void _resolve({bool initial = false}) {
    final gate = _gate;
    if (gate == null) return;
    final generation = ++_generation;
    if (initial) {
      _decision = null;
    } else {
      setState(() => _decision = null);
    }
    gate.resolve().then((decision) {
      if (mounted && generation == _generation) {
        setState(() => _decision = decision);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final decision = _decision;
    if (decision?.status == CidBusinessStatus.ready) {
      return widget.builder?.call(decision!.cidNumber!) ?? widget.child!;
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      floatingActionButton: widget.fallbackFloatingActionButton,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      floatingActionButtonAnimator: FloatingActionButtonAnimator.noAnimation,
      body: switch (decision?.status) {
        CidBusinessStatus.unregistered => IdentityRegisterGuide(
          description: widget.description,
          onRegistered: _onRevision,
        ),
        CidBusinessStatus.unavailable => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(Language.of(context).uiUnableToVerifyIdentity),
              TextButton(
                onPressed: _onRevision,
                child: Text(Language.of(context).retry),
              ),
            ],
          ),
        ),
        CidBusinessStatus.noWallet => Center(
          child: Text(Language.of(context).uiTheWalletStatusHas),
        ),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

// 审阅身份授权载荷并核验、准备签名响应。 / Review the identity authorization payload and verify and prepare the signature response.

// 完整解码公民身份授权，核对请求、载荷和本机账户后准备签名。 / Completely decode the citizenship authorization, check the request, payload and local account and prepare to sign.

class CitizenIdentitySignException implements Exception {
  const CitizenIdentitySignException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 公民身份签名的已校验待签态；三个扫码入口共用，避免页面各自实现协议。 / The status of the citizen identity signature has been verified and is pending; the three scanning entrances are shared to avoid the implementation of the agreement on the page.
class CitizenIdentitySignPrep {
  const CitizenIdentitySignPrep({
    required this.request,
    required this.actionLabel,
    required this.decoded,
    required this.account,
  });

  final CitizenQrDocument request;
  final String actionLabel;
  final VotingIdentityConsentPayload decoded;
  final CitizenWalletStateAccount account;
}

/// 公民签名统一服务：完整解码、请求/载荷/本机钱包三方公钥一致后才允许签名。 / Unified service of citizen signature: Signature is only allowed after the complete decoding, request/load/naket of the local wallet is consistent with the three public key.
class CitizenIdentitySignService {
  CitizenIdentitySignService({required CitizenSdk qr, CitizenNetwork? network})
    : _qr = qr,
      _network = network ?? qr.network;
  final CitizenNetwork? _network;
  final CitizenSdk _qr;

  Future<CitizenIdentitySignPrep> prepare(
    CitizenQrDocument request,
    CitizenSdk? wallet, {
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
    CitizenWalletStateAccount? requiredAccount,
  }) async {
    final payload = request.reviewPayload;
    final signer = request.signerAccountId;
    if (request.kind != CitizenQrKind.signRequest ||
        request.action != CitizenQrActions.citizenIdentity ||
        payload == null ||
        signer == null) {
      throw const CitizenIdentitySignException('该二维码不是公民签名确认请求');
    }
    final actionLabel = GeneratedQrActionRegistry.actionLabelForCode(request.action!)!;
    final decoded = VotingIdentityConsentPayload.decode(
      _network ?? (throw StateError("未提供所属网络")),
      payload,
    );
    if (decoded == null) {
      throw const CitizenIdentitySignException('签名内容无法完整中文展示，已拒绝签名');
    }
    if (decoded.accountId != signer) {
      throw const CitizenIdentitySignException('身份载荷钱包与签名请求不一致');
    }
    final account =
        requiredAccount ??
        _findAccount(
          await (getWalletState ?? wallet!.getWalletState)().result,
          signer,
        );
    if (account == null || account.accountId != signer) {
      throw const CitizenIdentitySignException('此签名请求的账户不在本机');
    }
    return CitizenIdentitySignPrep(
      request: request,
      actionLabel: actionLabel,
      decoded: decoded,
      account: account,
    );
  }

  Future<String> sign(
    CitizenIdentitySignPrep prep,
    CitizenSdk? signing,
    BuildContext? context, {
    PayloadSigner? payloadSigner,
  }) async {
    final bytes = await CitizenSdk.encodePayload(
      CitizenSigningPayload.message(
        opTag: kOpSignCitizenIdentity,
        scalePayload: prep.request.reviewPayload!,
      ),
    );
    if (context != null && !context.mounted) {
      throw const CitizenIdentitySignException('当前签名页面已经关闭');
    }
    final signature =
        await (payloadSigner ??
            ((id, payload, action, ctx) => signCitizenPayload(
              signing: signing!,
              context: ctx,
              accountId: id,
              payload: payload,
              action: action,
            )))(prep.account.accountId, bytes, prep.request.action!, context);
    return (await _qr.encodeDocument(
      CitizenQrContent.signResponse(
        requestId: prep.request.requestId!,
        expiresAt: BigInt.from(prep.request.expiresAt!),
        signerAccountId: prep.account.accountId,
        signature: signature,
      ),
    )).canonicalText;
  }

  static CitizenWalletStateAccount? _findAccount(
    CitizenWalletState state,
    String accountId,
  ) {
    for (final account in state.accounts) {
      if (account.accountId == accountId) {
        return account;
      }
    }
    return null;
  }
}

// 核验注册局占号或换绑授权模板，按用户选择的账户准备回签。 / Verify the account of the registry or change the binding authorization template, and prepare to sign back according to the account selected by the user.

class CitizenOccupySignException implements Exception {
  const CitizenOccupySignException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 注册局代办占号/换绑的已校验待签态。请求 b.u 留空,绑定账户由用户自选。 / The registration bureau handles the verification and pending signature of the account number/re-tying on behalf of the bureau. Request b.u to leave blank, and the binding account is selected by the user.
class CitizenOccupySignPrep {
  const CitizenOccupySignPrep({
    required this.request,
    required this.actionLabel,
    required this.cidNumber,
    required this.isOccupy,
    required this.genesisHash,
    required this.currentAccountId,
    required this.expiresAt,
    required this.account,
    required this.materializedPayload,
    this.currentAccount,
  });

  final CitizenQrDocument request;
  final String actionLabel;
  final String cidNumber;
  final bool isOccupy;
  final String genesisHash;

  /// 换绑授权模板中的当前绑定账户；首次占号时为空。 / Change the current binding account in the authorization template; it is empty when the number is occupied for the first time.
  final String? currentAccountId;
  final BigInt expiresAt;
  final CitizenWalletStateAccount account;

  /// 当前账户仅在本机存在可签名私钥时取得，不建立任何服务端恢复通道。 / The current account is only obtained when there is a signable private key on the machine, and no server-side recovery channel is established.
  final CitizenWalletStateAccount? currentAccount;

  /// 二维码携带的完整 SCALE 授权字节。
  final Uint8List materializedPayload;
}

/// 注册局占号和换绑签名。核对授权原文中指定的钱包名单以及内外层截止时间。
class CitizenOccupySignService {
  CitizenOccupySignService({required CitizenSdk qr}) : _occupyQr = qr;
  final CitizenSdk _occupyQr;

  /// [selectedAccount] = 用户自选或账户卡扫码入口锁定的绑定账户(占即绑一账户)。 / [selectedAccount] = the binding account of the user's choice or pinned at the account card scanning entrance (one account is tied).
  Future<CitizenOccupySignPrep> prepare(
    CitizenQrDocument request,
    CitizenWalletStateAccount selectedAccount, [
    CitizenSdk? wallet,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
  ]) async {
    final action = request.action;
    final payload = request.reviewPayload;
    if (request.kind != CitizenQrKind.signRequest ||
        action == null ||
        !CitizenQrActions.isSelfAccountDomainAction(action) ||
        payload == null) {
      throw const CitizenOccupySignException('该二维码不是注册局占号/换绑请求');
    }
    final actionLabel = GeneratedQrActionRegistry.actionLabelForCode(action)!;
    final authorization = await _occupyQr.prepareAccountAuthorization(
      action: action,
      payload: payload,
      accountId: selectedAccount.accountId,
    );
    switch (authorization.reason) {
      case CitizenQrAuthorizationReason.invalidTemplate:
        throw const CitizenOccupySignException('签名内容无法完整中文展示，已拒绝签名');
      case CitizenQrAuthorizationReason.invalidAccountId:
        throw const CitizenOccupySignException('所选账户 account_id 格式错误');
      case CitizenQrAuthorizationReason.sameAccount:
        throw const CitizenOccupySignException('换绑新账户不得与当前绑定账户相同');
      case CitizenQrAuthorizationReason.valid:
        break;
    }
    final outerExpiresAt = request.expiresAt;
    if (outerExpiresAt == null ||
        BigInt.from(outerExpiresAt) != authorization.expiresAt) {
      throw const CitizenOccupySignException('二维码过期时间与授权载荷不一致，已拒绝签名');
    }
    final materializedPayload = authorization.materializedPayload!;
    // 只有当前账户私钥在本机可用时才附加旧账户签名；缺失时不伪造、不回退。 / Only the current account private key will be attached to the old account signature when it is available locally; if it is missing, it will not be forged or returned.
    final currentAccount =
        authorization.currentAccountId == null ||
            (wallet == null && getWalletState == null)
        ? null
        : _occupyFindAccount(
            await (getWalletState ?? wallet!.getWalletState)().result,
            authorization.currentAccountId!,
          );
    return CitizenOccupySignPrep(
      request: request,
      actionLabel: actionLabel,
      cidNumber: authorization.cidNumber!,
      isOccupy: action == CitizenQrActions.citizenOccupy,
      genesisHash: authorization.genesisHash!,
      currentAccountId: authorization.currentAccountId,
      expiresAt: authorization.expiresAt!,
      account: selectedAccount,
      currentAccount: currentAccount,
      materializedPayload: materializedPayload,
    );
  }

  Future<String> sign(
    CitizenOccupySignPrep prep,
    CitizenSdk? signing,
    BuildContext? context, {
    PayloadSigner? payloadSigner,
  }) async {
    final bytes = await CitizenSdk.encodePayload(
      CitizenSigningPayload.message(
        opTag: prep.isOccupy ? kOpSignCidOccupy : kOpSignCidAdminRebind,
        scalePayload: prep.materializedPayload,
      ),
    );
    if (context != null && !context.mounted) {
      throw const CitizenOccupySignException('当前签名页面已经关闭');
    }
    final signature =
        await (payloadSigner ??
            ((id, payload, action, ctx) => signCitizenPayload(
              signing: signing!,
              context: ctx,
              accountId: id,
              payload: payload,
              action: action,
            )))(prep.account.accountId, bytes, prep.request.action!, context);
    Uint8List? currentAccountSignature;
    final currentAccount = prep.currentAccount;
    if (!prep.isOccupy && currentAccount != null) {
      if (context != null && !context.mounted) {
        throw const CitizenOccupySignException('当前签名页面已经关闭');
      }
      // 同一次换绑扫码内，当前账户和新账户共同绑定同一份 materialized payload。 / In the same binding scan, the current account and the new account are bound to the same materialized payload.
      final currentAccountDigest = await CitizenSdk.encodePayload(
        CitizenSigningPayload.message(
          opTag: kOpSignCidRebind,
          scalePayload: prep.materializedPayload,
        ),
      );
      if (context != null && !context.mounted) {
        throw const CitizenOccupySignException('当前签名页面已经关闭');
      }
      currentAccountSignature =
          await (payloadSigner ??
              ((id, payload, action, ctx) => signCitizenPayload(
                signing: signing!,
                context: ctx,
                accountId: id,
                payload: payload,
                action: action,
              )))(
            currentAccount.accountId,
            currentAccountDigest,
            kOpSignCidRebind,
            context,
          );
    }
    return (await _occupyQr.encodeDocument(
      CitizenQrContent.signResponse(
        requestId: prep.request.requestId!,
        expiresAt: BigInt.from(prep.request.expiresAt!),
        signerAccountId: prep.account.accountId,
        signature: signature,
        currentAccountId: currentAccountSignature == null
            ? null
            : currentAccount?.accountId,
        currentAccountSignature: currentAccountSignature,
      ),
    )).canonicalText;
  }

  static CitizenWalletStateAccount? _occupyFindAccount(
    CitizenWalletState state,
    String accountId,
  ) {
    for (final account in state.accounts) {
      if (account.accountId == accountId) return account;
    }
    return null;
  }
}

// 身份业务读取授权和防重放参数，页面直接消费共享协议审阅清单。

enum CitizenIdentityConsentLevel { voting, candidate }

class VotingIdentityConsentPayload {
  const VotingIdentityConsentPayload({
    required this.cidLevel,
    required this.cidNumber,
    required this.accountId,
    required this.accountAddress,
    required this.validFrom,
    required this.validUntil,
    required this.statusNormal,
    required this.provinceCode,
    required this.cityCode,
    required this.townCode,
    this.birthProvinceCode,
    this.birthCityCode,
    this.birthTownCode,
    this.familyName,
    this.givenName,
    this.citizenSexLabel,
    this.birthDate,
    this.genesisHashHex,
    this.expectedIdentityVersion,
    this.authorizationExpiresAt,
  });

  /// 附加授权字段；只有整段授权字节解码成功才会带上。 / Additional authorization field; only the whole authorization byte decoding is successful.
  VotingIdentityConsentPayload withAuthorization({
    required String genesisHashHex,
    required int expectedIdentityVersion,
    required int authorizationExpiresAt,
  }) {
    return VotingIdentityConsentPayload(
      cidLevel: cidLevel,
      cidNumber: cidNumber,
      accountId: accountId,
      accountAddress: accountAddress,
      validFrom: validFrom,
      validUntil: validUntil,
      statusNormal: statusNormal,
      provinceCode: provinceCode,
      cityCode: cityCode,
      townCode: townCode,
      birthProvinceCode: birthProvinceCode,
      birthCityCode: birthCityCode,
      birthTownCode: birthTownCode,
      familyName: familyName,
      givenName: givenName,
      citizenSexLabel: citizenSexLabel,
      birthDate: birthDate,
      genesisHashHex: genesisHashHex,
      expectedIdentityVersion: expectedIdentityVersion,
      authorizationExpiresAt: authorizationExpiresAt,
    );
  }

  /// 0x 小写 hex 创世哈希;锁定本次授权只对该链有效。 / 0x small hex creation hash; pinned This authorization is only valid for the chain.
  final String? genesisHashHex;

  /// 授权声明的身份版本;须等于链上当前值。 / The identity version of the authorization statement must be equal to the current value on the chain.
  final int? expectedIdentityVersion;

  /// 授权失效时间(Unix 秒)。 / Authorization expiration time (Unix seconds).
  final int? authorizationExpiresAt;

  final CitizenIdentityConsentLevel cidLevel;
  final String cidNumber;

  /// 0x 小写 hex,32 字节公民钱包公钥。 / 0x small hex, 32 bytes CitizenWallet public key.
  final String accountId;

  /// CC58(prefix 走 citizenCc58Prefix 单源)展示地址。 / CC58 (prefix go citizenCc58Prefix single source) display address.
  final String accountAddress;

  /// YYYYMMDD 整数。 / YYYYMMDD integer.
  final int validFrom;
  final int validUntil;

  /// true表示正常，false表示已撤销。 / true=NORMAL,false=REVOKED。
  final bool statusNormal;

  final String provinceCode;
  final String cityCode;
  final String townCode;
  final String? birthProvinceCode;
  final String? birthCityCode;
  final String? birthTownCode;
  final String? familyName;
  final String? givenName;
  final String? citizenSexLabel;

  /// 出生日期(YYYYMMDD 整数),仅竞选身份携带。 / Date of birth (YYYYMMDD integer), only carried as a campaign.
  final int? birthDate;

  bool get isCandidate => cidLevel == CitizenIdentityConsentLevel.candidate;

  /// 解码完整授权字节,必须恰好消费完全部字节。 / To decode the complete authorized byte, it must consume the entire byte.
  ///
  /// 任何字段越界、长度非法、日期非法、状态未知都返回 null, / Any field that crosses the boundary, the length is illegal, the date is illegal, and the status is unknown will return null.
  /// 由调用方按"无法独立验证"拒签。 / The caller rejects the visa by pressing "Unable to verify independently".
  static VotingIdentityConsentPayload? decode(
    CitizenNetwork network,
    Uint8List bytes,
  ) {
    const genesisHashLen = 32;
    const trailerLen = 16; // 版本号8字节加到期时间8字节。 / version(8) + expires_at(8)
    if (bytes.length <= genesisHashLen + trailerLen) return null;

    final inner = Uint8List.sublistView(
      bytes,
      genesisHashLen,
      bytes.length - trailerLen,
    );
    final decoded =
        _decodeCandidate(network, inner) ?? _decodeVotingRoot(network, inner);
    if (decoded == null) return null;

    return decoded.withAuthorization(
      genesisHashHex: _bytesToLowerHex(
        Uint8List.sublistView(bytes, 0, genesisHashLen),
      ),
      expectedIdentityVersion: _readU64Le(bytes, bytes.length - trailerLen),
      authorizationExpiresAt: _readU64Le(bytes, bytes.length - 8),
    );
  }

  static VotingIdentityConsentPayload? _decodeVotingRoot(
    CitizenNetwork network,
    Uint8List bytes,
  ) {
    final decoded = _readVotingIdentityPayload(network, bytes, 0);
    if (decoded == null || decoded.next != bytes.length) return null;
    return decoded.payload;
  }

  static VotingIdentityConsentPayload? _decodeCandidate(
    CitizenNetwork network,
    Uint8List bytes,
  ) {
    final voting = _readVotingIdentityPayload(network, bytes, 0);
    if (voting == null) return null;
    var offset = voting.next;

    final (birthProvinceCode, afterBirthProvince) = _readUtf8Vec(
      bytes,
      offset,
      maxLen: 16,
    );
    if (birthProvinceCode == null) return null;
    offset = afterBirthProvince;
    final (birthCityCode, afterBirthCity) = _readUtf8Vec(
      bytes,
      offset,
      maxLen: 16,
    );
    if (birthCityCode == null) return null;
    offset = afterBirthCity;
    final (birthTownCode, afterBirthTown) = _readUtf8Vec(
      bytes,
      offset,
      maxLen: 16,
    );
    if (birthTownCode == null) return null;
    offset = afterBirthTown;
    final (familyName, afterFamilyName) = _readUtf8Vec(
      bytes,
      offset,
      maxLen: 128,
    );
    if (familyName == null) return null;
    offset = afterFamilyName;
    final (givenName, afterGivenName) = _readUtf8Vec(
      bytes,
      offset,
      maxLen: 128,
    );
    if (givenName == null) return null;
    offset = afterGivenName;
    if (offset >= bytes.length) return null;
    final sex = bytes[offset];
    offset += 1;
    final sexLabel = switch (sex) {
      0 => '男',
      1 => '女',
      _ => null,
    };
    if (sexLabel == null) return null;

    // birth_date: u32 YYYYMMDD(LE),CandidateIdentityPayload 末字段。 / birth_date: u32 YYYYMMDD(LE), CandidateIdentityPayload last field.
    if (offset + 4 > bytes.length) return null;
    final birthDate = _readU32Le(bytes, offset);
    offset += 4;
    if (!_isValidDateInt(birthDate) || offset != bytes.length) return null;

    final base = voting.payload;
    return VotingIdentityConsentPayload(
      cidLevel: CitizenIdentityConsentLevel.candidate,
      cidNumber: base.cidNumber,
      accountId: base.accountId,
      accountAddress: base.accountAddress,
      validFrom: base.validFrom,
      validUntil: base.validUntil,
      statusNormal: base.statusNormal,
      provinceCode: base.provinceCode,
      cityCode: base.cityCode,
      townCode: base.townCode,
      birthProvinceCode: birthProvinceCode,
      birthCityCode: birthCityCode,
      birthTownCode: birthTownCode,
      familyName: familyName,
      givenName: givenName,
      citizenSexLabel: sexLabel,
      birthDate: birthDate,
    );
  }

  static ({VotingIdentityConsentPayload payload, int next})?
  _readVotingIdentityPayload(
    CitizenNetwork network,
    Uint8List bytes,
    int offset,
  ) {
    final (cidNumber, afterCid) = _readUtf8Vec(bytes, offset, maxLen: 32);
    if (cidNumber == null) return null;
    offset = afterCid;
    // 投票载荷不含年龄:account_id(32) + valid_from(4) + valid_until(4) + status(1)。 / The voting load does not include age: account_id(32) + valid_from(4) + valid_until(4) + status(1).
    if (offset + 32 + 4 + 4 + 1 > bytes.length) return null;

    final walletBytes = bytes.sublist(offset, offset + 32);
    offset += 32;

    final validFrom = _readU32Le(bytes, offset);
    offset += 4;
    final validUntil = _readU32Le(bytes, offset);
    offset += 4;
    if (!_isValidDateInt(validFrom) || !_isValidDateInt(validUntil)) {
      return null;
    }
    if (validUntil < validFrom) return null;

    final status = bytes[offset];
    offset += 1;
    if (status > 1) return null;

    final (provinceCode, afterProvince) = _readUtf8Vec(
      bytes,
      offset,
      maxLen: 16,
    );
    if (provinceCode == null) return null;
    offset = afterProvince;
    final (cityCode, afterCity) = _readUtf8Vec(bytes, offset, maxLen: 16);
    if (cityCode == null) return null;
    offset = afterCity;
    final (townCode, afterTown) = _readUtf8Vec(bytes, offset, maxLen: 16);
    if (townCode == null) return null;
    offset = afterTown;

    return (
      payload: VotingIdentityConsentPayload(
        cidLevel: CitizenIdentityConsentLevel.voting,
        cidNumber: cidNumber,
        accountId: citizenAccountIdFromBytes(walletBytes),
        accountAddress: citizenCc58FromAccountIdBytes(network, walletBytes),
        validFrom: validFrom,
        validUntil: validUntil,
        statusNormal: status == 0,
        provinceCode: provinceCode,
        cityCode: cityCode,
        townCode: townCode,
      ),
      next: offset,
    );
  }

  static (String?, int) _readUtf8Vec(
    Uint8List bytes,
    int offset, {
    required int maxLen,
  }) {
    if (offset >= bytes.length) return (null, offset);
    final (len, lenSize) = _decodeCompactU32(bytes, offset);
    if (lenSize == 0) return (null, offset);
    offset += lenSize;
    if (len <= 0 || len > maxLen || offset + len > bytes.length) {
      return (null, offset);
    }
    final text = utf8.decode(
      bytes.sublist(offset, offset + len),
      allowMalformed: false,
    );
    if (text.trim().isEmpty) return (null, offset);
    return (text, offset + len);
  }

  /// 解码 SCALE `Compact<u32>`,返回 (值, 消耗字节数);big-int 模式不会出现在 / Decode SCALE `Compact<u32>`, return (value, number of bytes consumed); big-int mode will not appear in
  /// 本载荷的长度前缀里,按非法处理。 / In the length prefix of this load, it is handled illegally.
  static (int, int) _decodeCompactU32(Uint8List bytes, int offset) {
    try {
      final decoded = CitizenScale.readCompact(bytes, offset);
      return decoded.$2 <= 4 ? decoded : (0, 0);
    } on FormatException {
      return (0, 0);
    }
  }

  static int _readU64Le(Uint8List bytes, int offset) =>
      CitizenScale.readUnsigned(bytes, offset, 8).toSigned(64).toInt();

  static int _readU32Le(Uint8List bytes, int offset) =>
      CitizenScale.readUnsigned(bytes, offset, 4).toInt();

  static bool _isValidDateInt(int value) {
    final year = value ~/ 10000;
    final month = (value ~/ 100) % 100;
    final day = value % 100;
    return year >= 1900 &&
        year <= 9999 &&
        month >= 1 &&
        month <= 12 &&
        day >= 1 &&
        day <= 31;
  }

  static String _bytesToLowerHex(Uint8List bytes) {
    return '0x${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }
}

// 构造及执行身份占号和换绑的链上交易。 / Construct and execute the on-chain transactions of identity account and re-binding.

enum IdentityWalletCall {
  register('self_occupy_cid'),
  bindBackups('bind_backups'),
  selfRebind('self_rebind_cid_account_id'),
  dualRebind('dual_rebind_cid_account_id');

  const IdentityWalletCall(this.method);

  final String method;
}

// 读取准确最终绑定上下文，执行匿名CID自助占号及换绑交易。 / Read the accurate final binding context and execute anonymous CID self-service number occupation and rebinding transactions.

class SelfRebindAuthorizationContext {
  const SelfRebindAuthorizationContext({
    required this.genesisHash,
    required this.currentAccountId,
    this.addBackups = false,
    this.backups = const [],
    this.expiresAt,
    this.runtime,
  });

  final Uint8List genesisHash;
  final String currentAccountId;
  final bool addBackups;
  final List<String> backups;
  final BigInt? expiresAt;
  final CitizenRuntimeContext? runtime;
  List<String> get accounts => [currentAccountId, ...backups];
}

/// Identity(pallet 10)匿名 CID 自助占号／换绑的业务 RuntimeCall 与执行入口。 / Identity(pallet 10) Anonymous CID self-service accounting/rebinding business RuntimeCall and execution entrance.
///
/// 两条 call 均由用户本人钱包自签、自付最低链上费(immortal、tip 0),不经注册局: / Both calls are self-signed by the user's own wallet and paid the minimum on-chain fee (immortal, tip 0), without the registration bureau:
/// - `self_occupy_cid`(call 5):一笔自签占一个 CN 前缀匿名 CID + 占即绑本账户。 / - `self_occupy_cid`(call 5): A self-signing account for a CN prefix anonymous CID + account is tied to this account.
///   account_id 由 origin 派生,commitment 链上算,client 只送 cid_number。 / account_id is derived from origin, commitment is calculated on the chain, and client only sends cid_number.
/// - `self_rebind_cid_account_id`(call 9):把 CID 换绑到新账户。origin = 新账户 / - `self_rebind_cid_account_id`(call 9): Rebind CID to a new account. Origin = new account
///
/// SCALE 布局逐字节镜像 citizenchain `runtime/other/identity/src/lib.rs`; / The SCALE layout exactly mirrors citizenchain runtime/other/identity/src/lib.rs;
/// CID 编码为 `CidNumberBound = BoundedVec<u8, ConstU32<32>>`,签名编码为 / CID code is `CidNumberBound = BoundedVec<u8, ConstU32<32>>`, and the signature code is
/// `SignatureOf = BoundedVec<u8>`(compact(len) ++ bytes)。
class CitizenIdentityTransaction {
  CitizenIdentityTransaction({
    CitizenSdk? chain,
    CitizenSdk? transactions,
    Future<void> Function(Map<String, dynamic>)? checkpoint,
    Future<CitizenBlockRef> Function()? getBestHead,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<String> Function()? getGenesisHash,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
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
  }) : _checkpoint = checkpoint,
       _getBestHead =
           getBestHead ??
           chain?.getBestHead ??
           (() => throw StateError('未配置getBestHead')),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getGenesisHash =
           getGenesisHash ??
           chain?.getGenesisHash ??
           (() => throw StateError('未配置getGenesisHash')),
       _getRuntimeContext =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((_) => throw StateError('未配置getRuntimeContext')),
       _getStorageBatch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((CitizenBlockRef block, List<Uint8List> keys) =>
               throw StateError('未配置getStorageBatch')),
       _prepareTransaction =
           prepareTransaction ??
           transactions?.prepareTransaction ??
           ((Uint8List sourceAccountId, Uint8List callData) =>
               throw StateError('未配置prepareTransaction')),
       _executePreparedTransaction =
           executePreparedTransaction ??
           transactions?.executePreparedTransaction ??
           ((String preparationId) =>
               throw StateError('未配置executePreparedTransaction')),
       _cancelPreparedTransactionExecution =
           cancelPreparedTransactionExecution ??
           transactions?.cancelPreparedTransactionExecution ??
           ((String executionId) =>
               throw StateError('未配置cancelPreparedTransactionExecution')),
       _consumePreparedTransactionQrResponse =
           consumePreparedTransactionQrResponse ??
           transactions?.consumePreparedTransactionQrResponse ??
           ((String executionId, String response) =>
               throw StateError('未配置consumePreparedTransactionQrResponse'));
  final Future<CitizenBlockRef> Function() _getBestHead;
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getRuntimeContext;
  final Future<String> Function() _getGenesisHash;
  final Future<List<Uint8List?>> Function(
    CitizenBlockRef block,
    List<Uint8List> keys,
  )
  _getStorageBatch;
  final Future<CitizenPreparedTransaction> Function(
    Uint8List sourceAccountId,
    Uint8List callData,
  )
  _prepareTransaction;
  final Future<CitizenTransactionExecution> Function(String preparationId)
  _executePreparedTransaction;
  final Future<void> Function(String executionId)
  _cancelPreparedTransactionExecution;
  final Future<CitizenTransactionExecutionCompleted> Function(
    String executionId,
    String response,
  )
  _consumePreparedTransactionQrResponse;

  final Future<void> Function(Map<String, dynamic>)? _checkpoint;

  /// CidNumberBound是最多容纳32个u8的有界向量。 / CidNumberBound = `BoundedVec<u8, ConstU32<32>>`。
  static const int _cidMaxBytes = 32;

  /// sr25519 签名固定长度。 / Sr25519 Signature fixed length.
  static bool _validSignature(Uint8List value) =>
      value.length == 64 || value.length == 5261;

  static final BigInt _u64Max = (BigInt.one << 64) - BigInt.one;

  // ──── 公开方法 ──── / ──── Disclosure method ────

  /// 提交 `self_occupy_cid`:本人自签占一个匿名 CID 并绑本账户。 / Submit `self_occupy_cid`: I self-sign an anonymous CID and bind this account.
  ///
  /// [cidNumber] 由 [generateCitizenCid] 生成的首选候选号(CTZN/NATP)。 / [cidNumber] The preferred candidate number (CTZN/NATP) generated by [generateCitizenCid].
  /// [accountId] 占号并绑定的账户(= origin = 签名者,小写 `0x` + 64 hex);其私钥经 / [accountId] Account occupied and bound (= origin = signer, lowercase `0x` + 64 hex); its private key through
  /// `signForAccountId` 按 account_id 精确取用(**不走** interim 账户0 入口,占任意本地账户皆准)。 / `signForAccountId` is accurately accessed according to account_id (**do not go** interim account 0 entrance, occupy any local account).
  /// [externalSigning] 只负责向用户展示 SDK 已生成的 QR_V1 请求并返回扫码原文。 / [externalSigning] is only responsible for showing the QR_V1 request generated by SDK to the user and returning the original text of the code scanning.
  Future<({String txHash, int usedNonce, String blockHash})> selfOccupyCid({
    required String cidNumber,
    required String accountId,
    List<String> backups = const [],
    List<Uint8List> signatures = const [],
    BigInt? expiresAt,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final callData = buildSelfOccupyCidCall(
      cidNumber,
      runtime: await _getRuntimeContext(await _getBestHead()),
      backups: backups,
      signatures: signatures,
      expiresAt: expiresAt,
    );
    final execution = await _execute(
      accountId: accountId,
      callData: callData,
      externalSigning: externalSigning,
    );
    // 上层才可广播身份变化或继续本地凭证初始化。 / Only the upper layer can broadcast identity changes or continue to initialize local credentials.
    await verifyFinalizedBindingState(
      cidNumber: cidNumber,
      expectedAccountId: accountId,
      expectedBackups: backups,
      finalizedBlock: execution.completed.execution!.block,
    );
    return (
      txHash: _hex(execution.completed.transactionHash),
      usedNonce: execution.nonce.toInt(),
      blockHash: execution.completed.execution!.block.hash,
    );
  }

  /// 提交 `self_rebind_cid_account_id`:匿名 CID 换绑到新账户。 / Submit `self_rebind_cid_account_id`: Anonymous CID to be tied to a new account.
  ///
  /// 并读取 block 0 创世哈希；只有读出的链上账户仍等于 [currentAccountId] 才签名。当前 / And read the block 0 creation hash; only the read-out on-chain account is still equal to [currentAccountId] to sign. Be confronted with
  /// 共同阻断此前授权在后续 A→B→A 或跨链场景重放。 / Jointly block the previous authorization to replay in subsequent A→B→A or cross-chain scenarios.
  Future<({String txHash, int usedNonce, String blockHash})>
  selfRebindCidAccount({
    required String cidNumber,
    required String newAccountId,
    required String currentAccountId,
    required SelfRebindAuthorizationContext context,
    required Uint8List currentAccountSignature,
    int slot = 0,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    if (slot < 0 ||
        slot >= context.accounts.length ||
        context.accounts[slot] != currentAccountId) {
      throw StateError('CID 当前绑定账户已经变化，请刷新身份后重试');
    }
    if (!_validSignature(currentAccountSignature)) {
      throw StateError('当前账户换绑授权签名格式不正确');
    }
    final callData = buildSelfRebindCidAccountCall(
      runtime: await _getRuntimeContext(await _getBestHead()),
      cidNumber: cidNumber,
      slot: slot,
      expiresAt: context.expiresAt!,
      currentAccountSignature: currentAccountSignature,
    );
    final execution = await _execute(
      accountId: newAccountId,
      callData: callData,
      externalSigning: externalSigning,
    );
    // 交易即使 Dispatch Failed 也会进入 finalized 区块；必须按该精确区块的存储确认 / Even if the transaction is Dispatch Failed, it will enter the finalized block; it must be confirmed according to the storage of the exact block.
    final expected = [...context.accounts]..[slot] = newAccountId;
    await verifyFinalizedBindingState(
      cidNumber: cidNumber,
      expectedAccountId: expected.first,
      expectedBackups: expected.skip(1).toList(),
      finalizedBlock: execution.completed.execution!.block,
    );
    return (
      txHash: _hex(execution.completed.transactionHash),
      usedNonce: execution.nonce.toInt(),
      blockHash: execution.completed.execution!.block.hash,
    );
  }

  /// 在一个 finalized 锚点读取自助换绑授权所需真值。 / Read the true value required for self-service binding authorization at a finalized anchor point.
  ///
  /// 非法都 fail-closed；禁止回退本地缓存、设备时间或调用方传入修订号。 / Illegally fail-closed; it is forbidden to return the local cache, device time or the revision number passed by the caller.
  Future<SelfRebindAuthorizationContext> fetchSelfRebindAuthorizationContext(
    String cidNumber,
  ) async {
    final finalized = await _getFinalizedHead();
    final (runtime, genesisHash) = await (
      _getRuntimeContext(finalized),
      _getGenesisHash(),
    ).wait;
    final current = await _bindingReader.readBindingByCidNumber(
      cidNumber,
      at: finalized,
      runtime: runtime,
    );
    if (current == null) throw StateError('CID 当前没有有效绑定账户');
    return SelfRebindAuthorizationContext(
      genesisHash: _decodeHex32(genesisHash, '创世块哈希'),
      currentAccountId: current.accountIdText,
      addBackups: true,
      backups: current.backups
          .map(citizenAccountIdFromBytes)
          .toList(growable: false),
      expiresAt: _authorizationExpiry(),
      runtime: runtime,
    );
  }

  CitizenIdentityChainReader get _bindingReader => CitizenIdentityChainReader(
    getFinalizedHead: _getFinalizedHead,
    getRuntimeContext: _getRuntimeContext,
    getStorageBatch: _getStorageBatch,
    getStorage: (block, key) async =>
        (await _getStorageBatch(block, [key])).single,
  );

  Future<SelfRebindAuthorizationContext> registrationContext(
    String main,
  ) async {
    final (genesisHash, runtime) = await (
      _getGenesisHash(),
      _getBestHead().then(_getRuntimeContext),
    ).wait;
    return SelfRebindAuthorizationContext(
      genesisHash: _decodeHex32(genesisHash, '创世块哈希'),
      currentAccountId: main,
      expiresAt: _authorizationExpiry(),
      runtime: runtime,
    );
  }

  /// 在弹出签名之前用链端 metadata 核对调用布局。占位签名仅用于本地编码检查。 / Check the call against chain metadata before requesting signatures. Placeholder signatures are only used for local encoding.
  void checkWalletCall(
    SelfRebindAuthorizationContext binding,
    IdentityWalletCall call,
    String cid, {
    List<String> backups = const [],
    int slot = 0,
    String? target,
  }) {
    final runtime = binding.runtime;
    if (runtime == null) return;
    final cidBytes = _cidBytes(cid);
    final proof = Uint8List(64);
    final arguments = switch (call) {
      IdentityWalletCall.register => [
        cidBytes,
        backups.map(_accountArgument).toList(),
        binding.expiresAt!,
        [proof, proof],
      ],
      IdentityWalletCall.bindBackups => [
        cidBytes,
        backups.map(_accountArgument).toList(),
        binding.expiresAt!,
        [proof, proof],
      ],
      IdentityWalletCall.selfRebind => [
        cidBytes,
        _slotArgument(slot),
        binding.expiresAt!,
        proof,
      ],
      IdentityWalletCall.dualRebind => [
        cidBytes,
        _slotArgument(slot),
        _accountArgument(target!),
        binding.expiresAt!,
        proof,
      ],
    };
    try {
      runtime.encodeCall('Identity', call.method, arguments);
    } on CitizenSdkException {
      throw StateError('当前链版本暂不支持此绑定操作，请刷新链状态后重试');
    }
  }

  static BigInt _authorizationExpiry() =>
      BigInt.from(
        DateTime.now().millisecondsSinceEpoch ~/ 1000 +
            maxQrRequestLifetimeSeconds,
      );

  Future<AppBindingReceipt> bindBackups({
    required String cidNumber,
    required SelfRebindAuthorizationContext binding,
    required List<String> backups,
    required List<Uint8List> signatures,
    required Future<String?> Function(CitizenTransactionExternalSigningPending)
    externalSigning,
  }) async {
    _validateBackups(backups, signatures, binding.expiresAt);
    if (binding.backups.isNotEmpty || !binding.addBackups) {
      throw StateError('当前 CID 不可补绑');
    }
    final runtime = await _getRuntimeContext(await _getBestHead());
    final result = await _execute(
      accountId: binding.currentAccountId,
      callData: runtime
          .encodeCall('Identity', IdentityWalletCall.bindBackups.method, [
            _cidBytes(cidNumber),
            backups.map(_accountArgument).toList(),
            binding.expiresAt!,
            signatures,
          ]),
      externalSigning: externalSigning,
    );
    await verifyFinalizedBindingState(
      cidNumber: cidNumber,
      expectedAccountId: binding.currentAccountId,
      expectedBackups: backups,
      finalizedBlock: result.completed.execution!.block,
    );
    return (
      txHash: _hex(result.completed.transactionHash),
      blockHash: result.completed.execution!.block.hash,
      signer: binding.currentAccountId,
    );
  }

  Future<AppBindingReceipt> dualRebind({
    required String cidNumber,
    required SelfRebindAuthorizationContext binding,
    required int slot,
    required String submitter,
    required String newAccountId,
    required Uint8List otherSignature,
    required Future<String?> Function(CitizenTransactionExternalSigningPending)
    externalSigning,
  }) async {
    if (binding.accounts.length != 3 ||
        slot < 0 ||
        slot > 2 ||
        !binding.accounts.contains(submitter) ||
        binding.accounts[slot] == submitter ||
        binding.accounts.contains(newAccountId) ||
        !_validSignature(otherSignature)) {
      throw StateError('双签换绑账户或授权不正确');
    }
    final runtime = await _getRuntimeContext(await _getBestHead());
    final result = await _execute(
      accountId: submitter,
      callData: runtime
          .encodeCall('Identity', IdentityWalletCall.dualRebind.method, [
            _cidBytes(cidNumber),
            _slotArgument(slot),
            _accountArgument(newAccountId),
            binding.expiresAt!,
            otherSignature,
          ]),
      externalSigning: externalSigning,
    );
    final expected = [...binding.accounts]..[slot] = newAccountId;
    await verifyFinalizedBindingState(
      cidNumber: cidNumber,
      expectedAccountId: expected.first,
      expectedBackups: expected.skip(1).toList(),
      finalizedBlock: result.completed.execution!.block,
    );
    return (
      txHash: _hex(result.completed.transactionHash),
      blockHash: result.completed.execution!.block.hash,
      signer: submitter,
    );
  }

  /// 在提交结果给业务层前，核验 inclusion 所在 finalized 区块的精确目标绑定状态。 / Before submitting the results to the business layer, verify the exact target binding status of the finalized block where inclusion is located.
  ///
  /// 存储缺失都统一 fail-closed，禁止上层把“已进 finalized 区块”误当业务成功。 / All missing storages are fail-closed, and it is forbidden for the upper layer to mistake "finalized block" for business success.
  @visibleForTesting
  Future<void> verifyFinalizedBindingState({
    required String cidNumber,
    required String expectedAccountId,
    List<String> expectedBackups = const [],
    required CitizenBlockRef finalizedBlock,
  }) async {
    final actual = await _bindingReader.readBindingByCidNumber(
      cidNumber,
      at: finalizedBlock,
    );
    if (actual == null ||
        actual.accountIdText != expectedAccountId ||
        !listEquals(
          actual.backups.map(citizenAccountIdFromBytes).toList(),
          expectedBackups,
        )) {
      throw StateError('交易已确认，但 CID 账户名单或反向索引未匹配');
    }
  }

  Future<({BigInt nonce, CitizenTransactionExecutionCompleted completed})>
  _execute({
    required String accountId,
    required Uint8List callData,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final transactionTimer = Stopwatch()..start();
    final prepared = await _prepareTransaction(
      _accountArgument(accountId),
      callData,
    );
    final record = <String, dynamic>{
      'preparation_id': prepared.preparationId,
      'account_id': citizenAccountIdFromBytes(prepared.sourceAccountId),
      'call_data_hash': _hex(prepared.callDataHash),
      'state': 'prepared',
    };
    await _checkpoint?.call(record);
    await _checkpoint?.call({...record, 'state': 'executing'});
    final CitizenTransactionExecution started;
    try {
      started = await _executePreparedTransaction(prepared.preparationId);
    } on CitizenSdkException catch (error) {
      if (error.code == CitizenSdkErrorCode.authenticationCancelled &&
          error.stage == CitizenSdkFailureStage.authentication) {
        await _checkpoint?.call({
          ...record,
          'state': 'cancelled_before_broadcast',
        });
      }
      rethrow;
    }
    Map<String, dynamic> executionRecord(CitizenTransactionExecution value) =>
        <String, dynamic>{
          ...record,
          'execution_id': value.executionId,
          'state': value is CitizenTransactionExecutionCompleted
              ? value.resolution.name
              : 'awaiting_qr',
          if (value is CitizenTransactionExecutionCompleted)
            'tx_hash': _hex(value.transactionHash),
        };
    final progress = executionRecord(started);
    if (started is CitizenTransactionExecutionCompleted) {
      await _checkpoint?.call(progress);
    }
    final completed = await completeCitizenTransaction(
      started,
      requestResponse: (pending) async {
        await _checkpoint?.call(progress);
        try {
          return await externalSigning(pending);
        } catch (error) {
          await AppLog.transactionFailure(executionId: pending.executionId,
            stage: 'response_preflight', code: 'signature_response_failed', elapsedMs: transactionTimer.elapsedMilliseconds,
            sdkCode: error is CitizenSdkException ? error.code.name : null,
            sdkStage: error is CitizenSdkException ? error.stage.name : null);
          rethrow;
        }
      },
      consumeResponse: (executionId, response) async {
        try {
          return await _consumePreparedTransactionQrResponse(executionId, response);
        } catch (error) {
          if (error is CitizenSdkException &&
              error.code == CitizenSdkErrorCode.network &&
              error.message.endsWith('transaction_receipt_pending:finalized_ancestry')) {
            await _checkpoint?.call({...progress, 'state': 'executing'});
            await AppLog.transactionFailure(executionId: executionId,
              stage: 'receipt_verification', code: 'finalized_ancestry_pending',
              elapsedMs: transactionTimer.elapsedMilliseconds);
            throw CitizenTransactionReceiptPending(executionId);
          }
          await AppLog.transactionFailure(executionId: executionId,
            stage: 'session_consume', code: 'signature_consume_failed', elapsedMs: transactionTimer.elapsedMilliseconds,
            sdkCode: error is CitizenSdkException ? error.code.name : null,
            sdkStage: error is CitizenSdkException ? error.stage.name : null);
          rethrow;
        }
      },
      cancelExecution: _cancelPreparedTransactionExecution,
    );
    if (completed == null) {
      await _checkpoint?.call({
        ...progress,
        'state': 'cancelled_before_broadcast',
      });
      throw StateError('身份交易签名已取消');
    }
    if (started is CitizenTransactionExternalSigningPending) {
      await _checkpoint?.call(executionRecord(completed));
    }
    if (completed.resolution != CitizenTransactionResolution.finalizedSuccess ||
        completed.execution == null) {
      final code = completed.poolRejectionReason ?? 'execution_failed';
      await AppLog.transactionFailure(
        executionId: completed.executionId,
        stage: completed.poolRejectionReason == null ? 'execution' : 'validation',
        code: code,
        elapsedMs: transactionTimer.elapsedMilliseconds,
        preparedBlock: prepared.bestBlock.number.toInt(),
        specVersion: prepared.runtimeSpecNumber,
        transactionVersion: prepared.transactionFormatNumber,
        nonce: prepared.nonce.toString(),
      );
      throw CitizenTransactionRejected(code);
    }
    return (nonce: prepared.nonce, completed: completed);
  }

  // ──── 内部：extrinsic 编码 ──── / ──── Internal: extrinsic coding ────

  /// self_occupy_cid的调用数据为模块10、调用5，后接CID的有界字节向量。 / `self_occupy_cid` call data:`[10][5][BoundedVec<u8>(cid)]`。
  @visibleForTesting
  static Uint8List buildSelfOccupyCidCall(
    String cidNumber, {
    required CitizenRuntimeContext runtime,
    List<String> backups = const [],
    List<Uint8List> signatures = const [],
    BigInt? expiresAt,
  }) {
    _validateBackups(backups, signatures, expiresAt);
    return runtime.encodeCall('Identity', IdentityWalletCall.register.method, [
      _cidBytes(cidNumber),
      backups.map(_accountArgument).toList(),
      expiresAt!,
      signatures,
    ]);
  }

  static void _validateBackups(
    List<String> backups,
    List<Uint8List> signatures,
    BigInt? expiresAt,
  ) {
    if (backups.length != 2 ||
        backups.toSet().length != 2 ||
        signatures.length != 2 ||
        signatures.any((signature) => !_validSignature(signature)) ||
        expiresAt == null) {
      throw ArgumentError('必须提供两个不同副账户及其有效授权');
    }
  }

  static ({String variant, List<Object> fields}) _slotArgument(int slot) =>
      (variant: ['Main', 'First', 'Second'][slot], fields: const []);

  static Uint8List buildBindingAuthorization({
    required String cidNumber,
    required SelfRebindAuthorizationContext binding,
    required List<String> backups,
  }) {
    if (backups.length != 2 ||
        {binding.currentAccountId, ...backups}.length != 3 ||
        binding.expiresAt == null) {
      throw ArgumentError('主账户及两副账户必须各不相同');
    }
    return Uint8List.fromList([
      ...binding.genesisHash,
      ..._encodedCid(cidNumber),
      ..._accountArgument(binding.currentAccountId),
      for (final backup in backups) ..._accountArgument(backup),
      binding.addBackups ? 1 : 0,
      ..._u64LittleEndian(binding.expiresAt!),
    ]);
  }

  @visibleForTesting
  static Uint8List buildSelfRebindCidAccountCall({
    required CitizenRuntimeContext runtime,
    required String cidNumber,
    required BigInt expiresAt,
    required Uint8List currentAccountSignature,
    int slot = 0,
  }) {
    if (!_validSignature(currentAccountSignature) || slot < 0 || slot > 2 ||
        expiresAt <= BigInt.zero || expiresAt > _u64Max) {
      throw ArgumentError('换绑位置、截止时间或签名无效');
    }
    return runtime.encodeCall('Identity', IdentityWalletCall.selfRebind.method, [
      _cidBytes(cidNumber), _slotArgument(slot), expiresAt, currentAccountSignature,
    ]);
  }

  /// 签入本链、目标位置、当前名单、目标钱包和截止时间。
  static Uint8List buildRebindAuthorization({
    required Uint8List genesisHash,
    required String cidNumber,
    required String currentAccountId,
    required String newAccountId,
    required List<String> accounts,
    required BigInt expiresAt,
    int slot = 0,
    bool dual = false,
  }) {
    if (genesisHash.length != 32 ||
        (accounts.length != 1 && accounts.length != 3) ||
        (dual && accounts.length != 3) ||
        slot < 0 || slot >= accounts.length ||
        accounts[slot] != currentAccountId ||
        accounts.toSet().length != accounts.length ||
        accounts.contains(newAccountId) ||
        expiresAt <= BigInt.zero || expiresAt > _u64Max) {
      throw ArgumentError('换绑授权的账户、位置或截止时间无效');
    }
    return Uint8List.fromList([
      dual ? 2 : 1,
      ...genesisHash,
      ..._encodedCid(cidNumber),
      slot,
      ..._accountArgument(currentAccountId),
      ..._accountArgument(newAccountId),
      for (var index = 0; index < 3; index++)
        if (index < accounts.length) ...[1, ..._accountArgument(accounts[index])] else 0,
      ..._u64LittleEndian(expiresAt),
    ]);
  }

  static Uint8List _accountArgument(String accountId) {
    try {
      return citizenAccountIdBytes(accountId);
    } on FormatException catch (error) {
      throw ArgumentError(error.message);
    }
  }

  static Uint8List _cidBytes(String cidNumber) {
    final bytes = Uint8List.fromList(utf8.encode(cidNumber));
    if (bytes.isEmpty || bytes.length > _cidMaxBytes) {
      throw ArgumentError(
        'cid_number 的 UTF-8 长度必须为 1..$_cidMaxBytes 字节,当前 ${bytes.length}',
      );
    }
    return bytes;
  }

  static Uint8List _encodedCid(String cidNumber) {
    final bytes = _cidBytes(cidNumber);
    return Uint8List.fromList([
      ...CitizenScale.compact(bytes.length),
      ...bytes,
    ]);
  }

  static String _hex(Uint8List value) =>
      '0x${value.map((value) => value.toRadixString(16).padLeft(2, '0')).join()}';

  static Uint8List _decodeHex32(String value, String fieldName) {
    if (!RegExp(r'^0x[0-9a-f]{64}$').hasMatch(value)) {
      throw FormatException('$fieldName 必须为小写 0x + 64 位十六进制');
    }
    return Uint8List.fromList(<int>[
      for (var index = 2; index < value.length; index += 2)
        int.parse(value.substring(index, index + 2), radix: 16),
    ]);
  }

  static Uint8List _u64LittleEndian(BigInt value) =>
      CitizenScale.unsigned(value, 8);
}
