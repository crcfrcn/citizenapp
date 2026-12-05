// 读取、验证和缓存CID身份事实及业务门禁。 / Read, verify and cache CID identity facts and business access control.

import 'package:citizen_system/security/access.dart';
import 'package:citizen_user/identity/registration.dart'
    show
        FinalizedRegistration,
        RegistrationBeforeBroadcastException,
        generateCitizenCid;
import 'package:citizen_sdk/citizen_sdk.dart';

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart'
    show BuildContext, ListTile, Navigator, SimpleDialog, Text, showDialog;
import 'package:citizen_system/log.dart';
import 'package:citizen_user/api.dart' show SquareApiClient;
import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_citizen/public/store.dart'
    show AdminDivisionStore, IsarAdminDivisionStore;
import 'package:citizen_citizen/public/data.dart'
    show formatAreaPath, provinceDisplayNameByCode;

import 'package:citizen_user/identity/transaction.dart'
    show CitizenIdentityTransaction, IdentityWalletCall, SelfRebindAuthorizationContext;
import 'package:citizen_chain/service.dart';
import 'package:citizen_scanner/sign.dart';
import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:citizen_user/context.dart'
    show CurrentUser, CurrentUserContext, IdentityBinding;
import 'package:citizen_storage/user.dart' as user_store show Identity;
import 'package:isar_community/isar.dart';
import 'package:citizen_storage/user.dart';
import 'package:citizen_user/profile/data.dart'
    show CitizenProfileCache, ProfilePresentation;

// 读取并持久展示身份页事实，协调当前CID绑定及身份变更操作。 / Read and permanently display the facts of the identity page, and coordinate the current CID binding and identity change operations.

/// 身份页身份档。 / Identity page identity file.
///
/// 身份钥匙 = **CID 绑定的钱包账户**（经 [FinalizedIdentityResolver] 对当前默认账户 / Identity key = **CID-bound wallet account** (by [FinalizedIdentityResolver] for the current default account
/// 做 finalized 闭环验证）。身份主键是 CID 号， / Do finalized closed-loop verification). The primary key of identity is CID number,
/// 绑定账户切换(换绑)即跟随;链上一人一 CID 一账户一身份,故无多身份冲突。 / Binding account switching (rebinding) is following; one person, one CID, one account and one identity on the chain, so there is no multiple identity conflicts.
enum MyIdTier {
  /// 访客(默认匿名)。含两子态,均用同一张访客卡、同一枚访客徽章: / Visitor (anonymous by default). Including two sub-states, both use the same visitor card and the same visitor badge:
  /// - **纯访客**:账户从未占号(`cid_number` 为空)。 / - **Pure visitor**: The account has never been accounted (`cid_number` is empty).
  /// - **匿名已注册**:账户自助占了一个 CID 并双向绑定,但链上无 `VotingIdentityByCid` / - **Anonymous Registered**: The account self-service occupies a CID and is bound in both directions, but there is no `VotingIdentityByCid` on the chain.
  ///   (`cid_number` 非空,见 [MyIdState.isAnonymousRegistered])。仅在第 1 卡展示该 CID 号, / (`cid_number` is not empty, see [MyIdState.isAnonymousRegistered]). The CID number is only displayed on the first card,
  ///   不升级徽章色/卡片(投票/竞选身份只能经注册局线下升级)。 / Do not upgrade the badge color/card (voting/running status can only be upgraded offline by the registry).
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

  /// 访客卡的「已占匿名 CID」子态:访客档 + 已绑定 CID 号(无投票身份)。 / The "Anonymous CID" substate of the visitor card: visitor file + bound CID number (no voting status).
  /// UI 据此在第 1 卡展示 CID 号、把右上按钮从「注册」切成「更换」。 / UI displays the CID number on the 1st card and cuts the upper right button from "registration" to "replacement".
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
    CitizenSdk? transactions,
    AdminDivisionStore? divisionStore,
    IdentityBadgeSnapshotStore? badgeSnapshotStore,
    CitizenIdentityTransaction? identityTransaction,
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
  }) : _getWalletState =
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
             transform: action == CitizenQrActions.cidRebind ||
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
       _chainReader = CitizenIdentityChainReader(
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
       _history = history {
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
    if (saved?.verified == true) {
      return _stateForSnapshot(account.cc58Address, saved!.identity);
    }
    // 既有本地绑定本身已持久保存CID；缺少完整卡片时仍能显示公民号，绝不自动联网。 / The existing local binding itself has permanently saved CID; the citizen number can still be displayed when the complete card is missing, and it will never be automatically connected to the network.
    final current = await _currentUserContext.resolve();
    final cid = current?.accountId == account.accountId
        ? current?.cidNumber
        : null;
    if (cid == null || cid.isEmpty) {
      return const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.unknown,
        errorMessage: '身份尚未获取，请下拉刷新',
      );
    }
    final badge = await _badgeSnapshotStore.read(cid);
    // 同一绑定版本的已核实名单可以供当前成员展示。 / A verified roster for the same binding revision can be shown to the current member.
    final binding = badge?.identity?.binding;
    final accounts =
        binding?.accounts.map(citizenAccountIdFromBytes).toList(growable: false) ??
        const <String>[];
    return MyIdState(
      tier: switch (badge?.cidLevel) {
        'candidate' => MyIdTier.candidate,
        'voting' => MyIdTier.voting,
        _ => MyIdTier.visitor,
      },
      votingAccountId: account.cc58Address,
      cidNumber: cid,
      accounts:
          binding?.bindRev == current?.bindRev &&
              accounts.contains(account.accountId)
          ? accounts
          : const [],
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

  /// 启动、账户变更和身份页共用一次公开同步；不登记设备或请求钱包签名。 / Start, account change and identity page share a public synchronization; do not register the device or request a wallet signature.
  Future<MyIdState> refreshState() async {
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
    CitizenIdentityChainSnapshot? chainIdentity,
  ) async {
    if (chainIdentity == null) {
      return const MyIdState(tier: MyIdTier.visitor);
    }
    final accounts = chainIdentity.binding?.accounts
            .map(citizenAccountIdFromBytes).toList(growable: false) ??
        const <String>[];

    if (chainIdentity.isAnonymous) {
      // 匿名已注册:访客卡 + 展示 CID;徽章仍访客色(决策:不新增卡/色)。 / Anonymously registered: visitor card + display CID; badge still visitor color (decision: no new card/color).
      return MyIdState(
        tier: MyIdTier.visitor,
        votingAccountId: identityAccountAddress,
        cidNumber: chainIdentity.cidNumber,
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
    final resolvedBindAccountId = bindAccountId ?? state.defaultAccount?.accountId;
    if (resolvedBindAccountId == null) {
      throw const AccountSecurityException('无钱包账户,请先创建钱包');
    }
    _requireBindingWallets(state, resolvedBindAccountId, backups);
    final cid = generateCitizenCid(
      accountId: resolvedBindAccountId,
      institution: institution,
      year: _cidYearProvider(),
    );
    final registration = await _identityTransaction.registrationContext(resolvedBindAccountId);
    _identityTransaction.checkWalletCall(
      registration, IdentityWalletCall.register, cid, backups: backups,
    );
    if (context != null && !context.mounted) {
      throw const AccountSecurityException('签名页已关闭');
    }
    final signatures = await _authorizeBackups(cid, registration, backups, context);
    if (context != null && !context.mounted) {
      throw const AccountSecurityException('签名页已关闭');
    }
    _requireBindingWallets(
      await _getWalletState().result, resolvedBindAccountId, backups,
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
              expiresAt: BigInt.from(
                pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
              ),
            ),
    );
    final finalized = await _requireFinalizedBinding(
      cidNumber: cid,
      accountId: resolvedBindAccountId,
    );
    if (!listEquals(finalized.snapshot?.binding?.backups.map(citizenAccountIdFromBytes).toList(), backups)) {
      throw const AccountSecurityException('链上注册副账户与本次授权不一致');
    }
    _registrationFinalized[resolvedBindAccountId] = FinalizedRegistration(
      binding: await _bindingForFinalizedIdentity(finalized),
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
    if (slot < 0 || slot >= context.accounts.length ||
        selectedAccountId == null ||
        !context.accounts.contains(selectedAccountId) ||
        currentWallet.revision != before.revision ||
        currentWallet.defaultAccount?.accountId != selectedAccountId) {
      throw const AccountSecurityException('CID 当前绑定账户已经变化，请刷新后重试');
    }
    final currentAccountId = context.accounts[slot];
    _requireWalletsAfterRebind(
      currentWallet, context.accounts, slot, newAccountId,
    );
    if (context.accounts.contains(newAccount.accountId)) {
      throw const AccountSecurityException('目标账户与当前身份账户相同');
    }
    _identityTransaction.checkWalletCall(
      context, IdentityWalletCall.selfRebind, cidNumber, slot: slot,
    );
    final source = IdentityBinding(
      genesisHash: '0x${_bytesToHex(context.genesisHash)}',
      cidNumber: cidNumber,
      bindRev: context.expectedBindingRevision.toInt(),
      accountId: currentAccountId,
    );
    final target = IdentityBinding(
      genesisHash: source.genesisHash,
      cidNumber: cidNumber,
      bindRev: source.bindRev + 1,
      accountId: slot == 0 ? newAccount.accountId : selectedAccountId,
    );
    final currentAccountAuthorization =
        CitizenIdentityTransaction.buildRebindAuthorization(
          genesisHash: context.genesisHash,
          cidNumber: cidNumber,
          currentAccountId: currentAccountId,
          newAccountId: newAccount.accountId,
          expectedBindingRevision: context.expectedBindingRevision,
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
      signingWallet, context.accounts, slot, newAccountId,
    );
    if (buildContext != null && !buildContext.mounted) {
      throw const AccountSecurityException('当前页面已经关闭');
    }
    onProgress?.call('等待新钱包签名并提交');
    await _identityTransaction.selfRebindCidAccount(
      cidNumber: cidNumber,
      newAccountId: newAccount.accountId,
      currentAccountId: currentAccountId,
      context: context,
      slot: slot,
      currentAccountSignature: currentAccountSignature,
      externalSigning: (pending) =>
          buildContext == null || !buildContext.mounted
          ? Future<String?>.value()
          : _identityQr(
              buildContext,
              pending,
              onProgress: onProgress,
            ),
    );
    onProgress?.call('交易已确认，正在更新绑定');
    // SDK 已用同次换绑证明提交默认目录；展示不能先于该真实提交接管。 / The SDK has submitted the default directory with the same binding certificate; the display cannot be taken over before the real submission.
    final wallet = await _getWalletState().result;
    if (slot == 0 && wallet.defaultAccount?.accountId != newAccount.accountId) {
      throw const AccountSecurityException('链上已换绑，本机默认账户尚未同步，请勿重复换绑');
    }
    final identity = await _chainReader.readByAccountId(target.accountId);
    await _finishFinalizedBinding(target, identity: identity);
    await _accountSecurity.synchronizeMlsBinding(target);
  }

  Future<List<Uint8List>> _authorizeBackups(
    String cid, SelfRebindAuthorizationContext binding, List<String> backups,
    BuildContext? context, {
    ValueChanged<String>? onProgress,
  }) async {
    final payload = CitizenIdentityTransaction.buildBindingAuthorization(
      cidNumber: cid, binding: binding, backups: backups,
    );
    final signatures = <Uint8List>[];
    for (final (index, account) in backups.indexed) {
      if (context != null && !context.mounted) {
        throw const AccountSecurityException('签名页已关闭');
      }
      onProgress?.call('等待账户 ${index + 2} 扫码签名');
      signatures.add(await _payloadSigner(account, payload, CitizenQrActions.citizenOccupy, context));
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
    final binding = await _identityTransaction.fetchSelfRebindAuthorizationContext(cid);
    final wallet = await _getWalletState().result;
    if (binding.backups.isNotEmpty ||
        wallet.defaultAccount?.accountId != binding.currentAccountId) {
      throw const AccountSecurityException('主账户或绑定状态已变化');
    }
    _requireBindingWallets(wallet, binding.currentAccountId, backups);
    _identityTransaction.checkWalletCall(
      binding, IdentityWalletCall.bindBackups, cid, backups: backups,
    );
    if (!context.mounted) return;
    final signatures = await _authorizeBackups(
      cid, binding, backups, context, onProgress: onProgress,
    );
    if (!context.mounted) return;
    final signingWallet = await _getWalletState().result;
    if (signingWallet.defaultAccount?.accountId != binding.currentAccountId) {
      throw const AccountSecurityException('主账户已变化，请重新选择');
    }
    _requireBindingWallets(signingWallet, binding.currentAccountId, backups);
    if (!context.mounted) return;
    onProgress?.call('等待主账户签名并提交');
    await _identityTransaction.bindBackups(
      cidNumber: cid, binding: binding, backups: backups, signatures: signatures,
      externalSigning: (pending) =>
          _identityQr(context, pending, onProgress: onProgress),
    );
    onProgress?.call('交易已确认，正在更新绑定');
    await _refreshCidBinding(cid, binding.genesisHash);
  }

  Future<({SelfRebindAuthorizationContext binding, String submitter, Uint8List signature})>
  authorizeDualRebind(
    BuildContext context, String cid, int slot, String address, String signer, {
    ValueChanged<String>? onProgress,
  }) async {
    onProgress?.call('正在核对链上绑定');
    final binding = await _identityTransaction.fetchSelfRebindAuthorizationContext(cid);
    final wallet = await _getWalletState().result;
    if (!binding.accounts.contains(wallet.defaultAccount?.accountId) || binding.accounts.length != 3 ||
        slot < 0 || slot > 2 || binding.accounts.contains(address)) {
      throw const AccountSecurityException('当前绑定或新地址不正确');
    }
    _requireWalletsAfterRebind(wallet, binding.accounts, slot, address);
    final remaining = [...binding.accounts]..removeAt(slot);
    if (!remaining.remove(signer)) {
      throw const AccountSecurityException('必须由另外两个绑定账户签名');
    }
    _identityTransaction.checkWalletCall(
      binding, IdentityWalletCall.dualRebind, cid, slot: slot, target: address,
    );
    final payload = CitizenIdentityTransaction.buildRebindAuthorization(
      genesisHash: binding.genesisHash, cidNumber: cid,
      currentAccountId: binding.accounts[slot], newAccountId: address,
      expectedBindingRevision: binding.expectedBindingRevision, slot: slot, dual: true,
    );
    if (!context.mounted) throw const AccountSecurityException('签名页已关闭');
    onProgress?.call('等待第一个钱包签名');
    final signature = await _payloadSigner(signer, payload, CitizenQrActions.cidRebind, context);
    return (binding: binding, submitter: remaining.single, signature: signature);
  }

  Future<void> submitDualRebind(
    BuildContext context, String cid, int slot, String address,
    ({SelfRebindAuthorizationContext binding, String submitter, Uint8List signature}) proof, {
    ValueChanged<String>? onProgress,
  }) async {
    onProgress?.call('正在复核链上绑定');
    final current = await _identityTransaction.fetchSelfRebindAuthorizationContext(cid);
    if (current.expectedBindingRevision != proof.binding.expectedBindingRevision ||
        !listEquals(current.accounts, proof.binding.accounts)) {
      throw const AccountSecurityException('CID 绑定已变化，请重新签名');
    }
    final wallet = await _getWalletState().result;
    if (!current.accounts.contains(wallet.defaultAccount?.accountId)) {
      throw const AccountSecurityException('当前钱包已变化，请重新签名');
    }
    _requireWalletsAfterRebind(wallet, current.accounts, slot, address);
    if (!context.mounted) return;
    onProgress?.call('等待第二个钱包签名并提交');
    await _identityTransaction.dualRebind(
      cidNumber: cid, binding: proof.binding, slot: slot, submitter: proof.submitter,
      newAccountId: address, otherSignature: proof.signature,
      externalSigning: (pending) =>
          _identityQr(context, pending, onProgress: onProgress),
    );
    onProgress?.call('交易已确认，正在更新绑定');
    await _refreshCidBinding(cid, current.genesisHash);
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
      expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000),
    );
    if (response != null) onProgress?.call('正在提交交易，等待链上确认');
    return response;
  }

  Future<void> _refreshCidBinding(String cid, Uint8List genesisHash) async {
    final wallet = await _getWalletState().result;
    final binding = await _chainReader.readBindingByCidNumber(cid);
    final defaultId = wallet.defaultAccount?.accountId;
    if (binding == null || defaultId == null ||
        !binding.accounts.map(citizenAccountIdFromBytes).contains(defaultId)) {
      return;
    }
    final identity = await _chainReader.readByAccountId(defaultId, at: binding.block);
    if (identity == null) return;
    await _finishFinalizedBinding(
      IdentityBinding(
        genesisHash: '0x${_bytesToHex(genesisHash)}',
        cidNumber: cid, bindRev: identity.bindRev, accountId: defaultId,
      ),
      identity: identity,
    );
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
      cidNumber: snapshot.cidNumber,
      bindRev: snapshot.bindRev,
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
    // 已换绑的历史漏同步及失败请求沿用同一收尾；完成记录防止重复签署。 / Historical missed synchronization after rebinding and failed requests use the same completion path; completion records prevent duplicate signatures.
    if (binding.bindRev > 1) {
      await requireWallet();
      await _accountSecurity.synchronizeMlsBinding(binding);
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
          (known?.cidNumber == current.cidNumber &&
                  known?.bindRev == current.bindRev
              ? known
              : null) ??
          CitizenIdentityChainSnapshot(
            cidNumber: current.cidNumber,
            accountId: Uint8List.fromList([
              for (var i = 2; i < current.accountId.length; i += 2)
                int.parse(current.accountId.substring(i, i + 2), radix: 16),
            ]),
            bindRev: current.bindRev,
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
          previous.cidNumber == current.cidNumber &&
          previous.accountId == current.accountId &&
          previous.bindRev == current.bindRev) {
        await publishDisplay();
        return;
      }
      await _accountSecurity.activateIdentityBinding(
        genesisHash: current.genesisHash,
        cidNumber: current.cidNumber,
        bindRev: current.bindRev,
        accountId: current.accountId,
        finalizedAccounts:
            identity?.binding?.accounts.map(citizenAccountIdFromBytes).toList() ??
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
      SquareApiClient.activateFinalizedBinding(
        cidNumber: current.cidNumber,
        bindRev: current.bindRev,
        accountId: current.accountId,
      );
      // 公开同步只通知已经存在的聊天实例，不能为刷新身份创建MLS运行态。 / Public synchronization only notifies the existing chat instance, and cannot create an MLS running state for refreshing the identity.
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
  Future<Future<void> Function()> registrationGuard(String accountId, {List<String> backups = const []}) async {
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
            listEquals(binding?.binding?.backups.map(citizenAccountIdFromBytes).toList(), backups)) {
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

  /// 恢复只查询finalized双向绑定；链读失败直接上抛，不伪装未注册。 / Restore only query finalized two-way binding; chain reading failure directly up, no disguise unregistered.
  Future<FinalizedRegistration?> readRegistrationIdentity(
    String accountId, {List<String> backups = const []}
  ) async {
    final state = await _getWalletState().result;
    final account = _findAccount(state, accountId);
    if (account == null) throw const AccountSecurityException('注册账户已移除');
    final snapshot = await _chainReader.readByAccountId(accountId);
    if (snapshot == null) return null;
    if (backups.isNotEmpty &&
        (snapshot.binding?.accountIdText != accountId ||
            !listEquals(snapshot.binding?.backups.map(citizenAccountIdFromBytes).toList(), backups))) {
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
    final mode = slot == 0
        ? CitizenWalletSignMode.hot
        : CitizenWalletSignMode.cold;
    if (account == null || account.signMode != mode) {
      throw AccountSecurityException(
        slot == 0 ? '主账户必须是本机热钱包' : '副账户必须是已导入的冷钱包',
      );
    }
    return account;
  }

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
  /// `citizenchain/runtime/misc/identity/src/lib.rs` 逐字节一致: / Matches citizenchain/runtime/misc/identity/src/lib.rs byte for byte:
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

/// 先用当前钱包身份判断公民号。只有本机身份未知时才核对链事实并同步公开绑定。 / First, judge the citizen number by the current wallet identity. Only when the identity of the local machine is unknown will the chain facts be checked and the binding will be open synchronously.
/// 链故障、账户切换和同步失败均为未知状态，不能冒充未注册。 / Chain failure, account switching and synchronization failure are all unknown states, and cannot be pretended to be unregistered.
interface class CidBusinessGate {
  CidBusinessGate({
    required CurrentUserContext currentUserContext,
    required FinalizedIdentityResolver identityResolver,
    required Future<void> Function(FinalizedIdentity) synchronizeIdentity,
    required this.revision,
  }) : _currentUser = currentUserContext,
       _resolver = identityResolver,
       _synchronize = synchronizeIdentity;

  final CurrentUserContext _currentUser;
  final FinalizedIdentityResolver _resolver;
  final Future<void> Function(FinalizedIdentity) _synchronize;
  final ValueListenable<int> revision;
  final Map<(String, int), Future<CidBusinessDecision>> _inflight = {};

  Future<CidBusinessDecision> resolve() async {
    late final Future<CidBusinessDecision> pending;
    try {
      final current = await _currentUser.resolve();
      if (current == null) {
        return const CidBusinessDecision(CidBusinessStatus.noWallet);
      }
      final key = (current.accountId, revision.value);
      final existing = _inflight[key];
      if (existing != null) {
        pending = existing;
      } else {
        late final Future<CidBusinessDecision> task;
        task = _resolve(current, key.$2).whenComplete(() {
          if (identical(_inflight[key], task)) {
            _inflight.remove(key);
          }
        });
        _inflight[key] = task;
        pending = task;
      }
    } on Object {
      return const CidBusinessDecision(CidBusinessStatus.unavailable);
    }
    // 在 try 外交付原 Future，保留去重任务既有的异步异常传播范围。 / Deliver the original Future outside the try, and keep the existing asynchronous abnormal propagation range of the de-heavy task.
    return pending;
  }

  Future<CidBusinessDecision> _resolve(
    CurrentUser current,
    int expectedRevision,
  ) async {
    try {
      if (current.isUnregistered) {
        return const CidBusinessDecision(CidBusinessStatus.unregistered);
      }
      final local = current.binding;
      if (local != null && local.accountId == current.accountId) {
        return CidBusinessDecision(
          CidBusinessStatus.ready,
          cidNumber: local.cidNumber,
        );
      }

      final verified = await _resolver.resolve();
      if (verified == null) {
        return const CidBusinessDecision(CidBusinessStatus.noWallet);
      }
      // 链读取期间默认账户可能变化；未注册结论也必须绑定仍然有效的账户。 / The default account may change during chain reading; unregistered conclusions must also bind accounts that are still valid.
      final latest = await _currentUser.resolve();
      if (verified.accountId != current.accountId ||
          latest?.accountId != current.accountId) {
        return const CidBusinessDecision(CidBusinessStatus.unavailable);
      }
      final restoredBinding = latest?.binding;
      if (restoredBinding != null &&
          restoredBinding.accountId == current.accountId &&
          restoredBinding.cidNumber == verified.snapshot?.cidNumber &&
          restoredBinding.bindRev == verified.snapshot?.bindRev) {
        return CidBusinessDecision(
          CidBusinessStatus.ready,
          cidNumber: restoredBinding.cidNumber,
        );
      }
      if (revision.value != expectedRevision || restoredBinding != null) {
        return const CidBusinessDecision(CidBusinessStatus.unavailable);
      }
      final snapshot = verified.snapshot;
      if (snapshot == null) {
        await _synchronize(verified);
        _currentUser.invalidate();
        return const CidBusinessDecision(CidBusinessStatus.unregistered);
      }

      // 只同步已验证的公开绑定；原有单源负责通知会话和聊天身份变更。 / Only synchronize verified public bindings; the original single source is responsible for notifying session and chat identity changes.
      await _synchronize(verified);
      _currentUser.invalidate();
      final restored = await _currentUser.resolve();
      final binding = restored?.binding;
      if (restored?.accountId != verified.accountId ||
          binding?.cidNumber != snapshot.cidNumber ||
          binding?.bindRev != snapshot.bindRev ||
          binding?.accountId != verified.accountId) {
        return const CidBusinessDecision(CidBusinessStatus.unavailable);
      }
      return CidBusinessDecision(
        CidBusinessStatus.ready,
        cidNumber: binding!.cidNumber,
      );
    } on CitizenSdkException {
      // 原生完整性及链读取错误不能被本地缓存掩盖。 / Native integrity and chain reading errors cannot be covered up by local cache.
      return const CidBusinessDecision(CidBusinessStatus.unavailable);
    } on FormatException {
      return const CidBusinessDecision(CidBusinessStatus.unavailable);
    } on Object {
      // 另一公开同步完成可能使在途验真过期；仅接纳当前同账户的已保存绑定。 / Another public synchronization completion may cause the authenticity on the way to expire; only the saved binding of the current account is accepted.
      try {
        final latest = await _currentUser.resolve();
        final binding = latest?.binding;
        if (latest?.accountId == current.accountId &&
            binding?.accountId == current.accountId) {
          return CidBusinessDecision(
            CidBusinessStatus.ready,
            cidNumber: binding!.cidNumber,
          );
        }
      } on Object {
        /* 本机状态不确定时继续拒绝。 / Continue to refuse when the status of the machine is uncertain. */
      }
      return const CidBusinessDecision(CidBusinessStatus.unavailable);
    }
  }
}

// 在最终块闭环校验CID和当前账户，供动权动钱路径使用。 / Check CID and the current account in the closed loop of the final block, and use it for the power to move money path.

/// 动权/动钱路径的 finalized 身份解析结果。 / The result of the finalized identity analysis of the power/money path.
///
/// 普通业务由 `CidBusinessGate` 在本机绑定缺失时用本结果区分未注册与待恢复； / Ordinary business is distinguished by `CidBusinessGate` with this result when the binding is missing from unregistered and to be restored;
/// 页面后续仍消费 `CurrentUserContext` 的已恢复绑定与公民服务会话。 / The page will continue to consume the restored binding and citizen service session of `CurrentUserContext`.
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

/// 当前用户单源：设备账户级顺序第一项就是唯一默认账户，默认账户绑定的 CID 就是 / Current user single source: the first item of the device account-level order is the only default account, and the CID bound by the default account is
/// 当前用户。默认账户没有 CID 时直接返回访客，禁止遍历其它账户偷换用户。 / Current user. When the default account does not have CID, it will return to the visitor directly, and it is forbidden to traverse other accounts to steal users.
///
/// 非链功能唯一身份主键 = CID 号；当前绑定 `account_id` 只承担控制与签名授权， / The unique identity primary key of the non-chain function = CID number; the current binding `account_id` only undertakes control and signature authorization,
/// 钱包账户只是与该 CID 绑定的鉴权凭证;鉴权授权取决于 CID 当前绑定了哪个账户。 / The wallet account is only the authentication certificate bound to the CID; the authentication authorization depends on which account the CID is currently bound to.
/// 私钥泄漏可换绑到新账户而 CID(及其通讯录/公文/文章/视频/粉丝)永不丢失。 / Private key leakage can be tied to a new account and CID (and its address book/official document/article/video/fan) will never be lost.
Future<CitizenWalletStateAccount> selectCidSigner(
  FinalizedIdentity identity,
  CitizenWalletState wallet,
  BuildContext? context,
) async {
  final binding = identity.snapshot?.binding;
  final permitted = binding?.accounts.map(citizenAccountIdFromBytes).toSet() ??
      {identity.accountId};
  final available = wallet.accounts.where((account) => permitted.contains(account.accountId)).toList();
  if (available.isEmpty) throw const AccountSecurityException('没有可签名的当前绑定账户');
  if (available.length == 1) return available.single;
  if (context == null) {
    for (final account in available) {
      if (account.accountId == identity.accountId) return account;
    }
    throw const AccountSecurityException('请选择签名账户');
  }
  if (!context.mounted) throw const AccountSecurityException('签名页已关闭');
  final selected = await showDialog<CitizenWalletStateAccount>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('选择签名账户'),
      children: [
        for (final account in available)
          ListTile(
            title: Text(account.cc58Address),
            onTap: () => Navigator.of(context).pop(account),
          ),
      ],
    ),
  );
  if (selected == null) {
    throw const AccountSecurityException('已取消选择签名账户', code: 'authenticationCancelled');
  }
  return selected;
}

class FinalizedIdentityResolver {
  FinalizedIdentityResolver({
    ChainDataService? chainData,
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
  }) : _chainData = chainData,
       _identityRevision = identityRevision,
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
  final ChainDataService? _chainData;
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
      // 仅复用已经核实且属于当前账户的共享快照；缺失时只读身份闭环， / Only reuse the shared snapshots that have been verified and belong to the current account; read-only identity closed loop when missing,
      // 不等待会员、价格和其他CID的整批任务，仍保留原finalized完整性校验。 / Do not wait for the whole batch of tasks of membership, price and other CID, and still keep the original finalized integrity check.
      final data = _chainData?.snapshot;
      snapshot =
          data != null &&
              !_chainData!.isStale &&
              data.accountId == account.accountId
          ? data.own?.identity
          : await _finalizedChainReader.readByAccountId(account.accountId);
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
          const fields = {'bind_rev', 'voting_identity', 'candidate_identity'};
          if (value is! Map<String, dynamic> ||
              row.cidNumber.isEmpty ||
              !fields.every(value.containsKey) ||
              value.keys.any((key) => !fields.contains(key) && key != 'binding_accounts')) {
            return null;
          }
          final version = value['bind_rev'];
          if (version is! int || version <= 0) return null;
          final storedAccounts = value['binding_accounts'];
          CitizenBindingChainSnapshot? binding;
          if (value.containsKey('binding_accounts')) {
            if (storedAccounts is! List ||
                (storedAccounts.length != 1 && storedAccounts.length != 3) ||
                !storedAccounts.every((item) => item is String && isCitizenAccountId(item)) ||
                storedAccounts.toSet().length != storedAccounts.length ||
                !storedAccounts.contains(account)) {
              return null;
            }
            final members = storedAccounts.cast<String>().map(citizenAccountIdBytes).toList();
            binding = CitizenBindingChainSnapshot(
              cidNumber: row.cidNumber,
              accountId: members.first,
              bindRev: version,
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
            bindRev: version,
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
    final accounts = confirmedBinding?.accounts.map(citizenAccountIdFromBytes).toList();
    if (confirmedBinding != null &&
        (confirmedBinding.cidNumber != identity!.cidNumber ||
            confirmedBinding.bindRev != identity.bindRev ||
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
          final known = _decode(old)?.identity;
          final knownAccounts = known?.binding?.accounts.map(citizenAccountIdFromBytes).toList();
          final sameRevision = known?.bindRev == identity.bindRev;
          final alsoBound = sameRevision &&
              accounts?.contains(old.accountId) == true &&
              (knownAccounts == null || listEquals(knownAccounts, accounts));
          if (known != null &&
              (known.bindRev > identity.bindRev ||
                  (sameRevision && old.accountId != accountId && !alsoBound) ||
                  (sameRevision && knownAccounts != null && accounts != null &&
                      !listEquals(knownAccounts, accounts)))) {
            throw StateError('身份绑定版本禁止回退或改写');
          }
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
                  'bind_rev': identity.bindRev,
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
/// 实际发布必须由统一解析器完成链上双向绑定及身份有效性验真。 / The actual release must be completed by the unified parser to complete the two-way binding on the chain and identity validity verification.
class SquareIdentityState {
  const SquareIdentityState({
    required this.accountId,
    this.displayName,
    this.cidNumber,
    this.walletIndex,
    this.accountAddress,
    this.signMode,
    this.cidLevel,
  });

  final String accountId;
  final String? displayName;
  final String? cidNumber;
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
  String get resolvedDisplayName =>
      ProfilePresentation.forIdentityKey(cidNumber ?? accountId)
          .resolveDisplayName(publicName: displayName);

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

  /// 广场与编辑页只读取本地身份；实际发布在动作服务调用统一验真入口。 / The square and editor read local identity only; actual publication invokes the shared verification entry point through the action service.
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
      walletIndex: defaultAccount.walletIndex,
      accountAddress: identityCc58,
      signMode: defaultAccount.signMode,
      cidLevel: cidLevel,
    );
  }
}
