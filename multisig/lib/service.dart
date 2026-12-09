// 多签转账读取、编解码和操作服务。 / Multi-sign transfer reading, coding, decoding and operation services.

import 'dart:convert';

import 'package:citizen_citizen/data.dart'
    show kReservedNameFee, kReservedNameMain;
import 'package:citizen_system/sdk.dart';
import 'package:flutter/foundation.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_citizen/institution.dart'
    as institution_models
    show CloseProposalInfo;
import 'package:citizen_citizen/institution.dart'
    show
        BusinessActionId,
        InstitutionChainService,
        InstitutionCodeLabel,
        InstitutionIdentity,
        InstitutionInfo,
        OrgType,
        findInstitutionByCidNumber;

import 'package:citizen_citizen/proposal.dart'
    show
        EligibleVoterTicket,
        InternalVoteQueryService,
        MultisigTransferProposalDetailKeys,
        ProposalCache,
        ProposalDisplayMeta,
        ProposalMeta,
        ProposalQueryService,
        ProposalWithDetail,
        RuntimeUpgradeProposalInfo,
        SafetyFundProposalInfo,
        SweepProposalInfo,
        TransferProposalInfo;
import 'package:citizen_citizen/runtime.dart' show RuntimeUpgradeService;

import 'package:citizen_multisig/data.dart' show MultisigTransferCache;

enum InstitutionPaymentKind { transfer, safetyFund, sweep }

typedef InstitutionPaymentCheck = ({
  InstitutionIdentity identity,
  InstitutionPaymentKind kind,
  String role,
  String signer,
  String fundingAccount,
  String? expectedFeeAccount,
  BigInt amount,
  String remark,
});

// 按实际岗位准备并执行多签转账，查询和核对链上业务事件。 / Prepare and execute multi-signature transfers according to the actual position, and query and check on-chain business events.

/// 固定治理机构资金业务的默认岗位码；普通机构必须由任职人明确填写动态岗位码。 / The default job code of the capital business of fixed governance institutions; ordinary institutions must clearly fill in the dynamic job code by the incumbent.
String defaultInstitutionProposerRoleCode(InstitutionInfo institution) {
  switch (institution.orgType) {
    case OrgType.nrc:
    case OrgType.prc:
      return 'COMMITTEE_MEMBER';
    case OrgType.prb:
      return 'DIRECTOR';
    default:
      return '';
  }
}

/// 机构转账提案链上交互服务。 / Interactive service on the institutional transfer proposal chain.
///
/// 负责 extrinsic 编码/提交 和 storage 查询。 / Responsible for extrinsic coding/submission and storage query.
class MultisigTransferService {
  final CitizenNetwork? _network;
  CitizenNetwork get network => _network ?? (throw StateError("未提供所属网络"));

  /// 业务所属包提供过滤，通用列表不解码另一业务的私有载荷。 / The package to which the business belongs provides filtering, and the general list does not decode the private load of another service.
  final bool Function(BigInt proposalId, Uint8List raw)? skipBusinessData;

  MultisigTransferService({
    CitizenSdk? chain,
    CitizenNetwork? network,
    this.skipBusinessData,
    CitizenSdk? transactions,
    Future<void> Function(InstitutionPaymentCheck)? verifyInstitutionPayment,
    CitizenCallBuilder? buildCall,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<List<Uint8List>> Function(
      CitizenBlockRef block,
      Uint8List prefix, {
      Uint8List? startKey,
      int limit,
    })?
    getStorageKeysPaged,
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
    Future<Uint8List?> Function(CitizenBlockRef block)? getSystemEvents,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef block)?
    getRuntimeContext,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)?
    getStorageRuntimeContext,
  }) : _network = network ?? chain?.network,
       _chain = chain,
       _verifyInstitutionPayment = verifyInstitutionPayment,
       _releasePreparation = transactions?.cancelPreparedTransaction,
       _buildCall =
           buildCall ??
           transactions?.buildCall ??
           chain?.buildCall ??
           ((pallet, method, fields) => throw StateError('未配置buildCall')),
       _getStorageRuntimeContext =
           getStorageRuntimeContext ??
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((block) => throw StateError('未配置getRuntimeContext')),
       _internalVoteQuery = InternalVoteQueryService(
         chain: chain,
         getRuntimeContext: getStorageRuntimeContext ?? getRuntimeContext,
         getFinalizedHead: getFinalizedHead,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
       ),
       _proposalQuery = ProposalQueryService(
         chain: chain,
         getSystemEvents: getSystemEvents,
         getRuntimeContext: getRuntimeContext,
         getStorageRuntimeContext: getStorageRuntimeContext,
         getFinalizedHead: getFinalizedHead,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
       ),
       _runtimeService = RuntimeUpgradeService(
         chain: chain,
         transactions: transactions,
         getFinalizedHead: getFinalizedHead,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
         getSystemEvents: getSystemEvents,
         getRuntimeContext: getRuntimeContext,
         getStorageRuntimeContext: getStorageRuntimeContext,
         prepareTransaction: prepareTransaction,
         executePreparedTransaction: executePreparedTransaction,
         cancelPreparedTransactionExecution: cancelPreparedTransactionExecution,
         consumePreparedTransactionQrResponse:
             consumePreparedTransactionQrResponse,
       ),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getStorageKeysPaged =
           getStorageKeysPaged ??
           chain?.getStorageKeysPaged ??
           ((
             CitizenBlockRef block,
             Uint8List prefix, {
             Uint8List? startKey,
             int limit = 1000,
           }) => throw StateError('未配置getStorageKeysPaged')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage')),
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
  final CitizenSdk? _chain;
  final Future<void> Function(InstitutionPaymentCheck)?
  _verifyInstitutionPayment;
  final Future<void> Function(String)? _releasePreparation;
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getStorageRuntimeContext;
  final CitizenCallBuilder _buildCall;
  final Future<List<Uint8List>> Function(
    CitizenBlockRef block,
    Uint8List prefix, {
    Uint8List? startKey,
    int limit,
  })
  _getStorageKeysPaged;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;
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

  final RuntimeUpgradeService _runtimeService;

  final InternalVoteQueryService _internalVoteQuery;
  final ProposalQueryService _proposalQuery;

  // ──── 常量 ──── / ──── Constant ────

  /// Multisig模块索引；运行时pallet_index为17。 / Multisig pallet index（runtime pallet_index=17）。
  ///
  /// 本 pallet 只保留 propose_X(0/1/2)；机构岗位选民/个人多签管理员投票一律走 / This pallet only retains propose_X(0/1/2); voters/individuals who sign more than administrators to vote will all leave.
  /// 与 runtime `multisig::MODULE_TAG` 唯一对齐的提案数据标签。 / The proposal data tag uniquely aligned with runtime `multisig::MODULE_TAG`.
  static const _moduleTag = 'multisig';

  // ──── Extrinsic 提交 ──── / ──── Extrinsic Submission ────

  /// 提交 propose_transfer extrinsic。 / Submit propose_transfer extrinsic.
  ///
  /// 返回真实创建出的 proposal_id、交易哈希、nonce 和入块哈希。 / Return the real created proposal_id, transaction hash, nonce and block hash.
  Future<({String txHash, int usedNonce, BigInt proposalId, String blockHash})>
  submitProposeTransfer({
    required InstitutionInfo institution,
    required String? proposerRoleCode,
    required String beneficiaryAddress,
    required BigInt amountFen,
    required String remark,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) => submitAccountTransfer(
    fundingAccountId: institution.mainAccountId,
    actorCidNumber: institution.cidNumber,
    orgCode: InstitutionIdentity.fromInstitution(institution).orgCode,
    proposerRoleCode: proposerRoleCode,
    beneficiaryAddress: beneficiaryAddress,
    amountFen: amountFen,
    remark: remark,
    signerPublicKey: signerPublicKey,
    externalSigning: externalSigning,
    expectedFeeAccountId: institution.accounts.feeAccountId,
  );

  Future<({String txHash, int usedNonce, BigInt proposalId, String blockHash})>
  submitAccountTransfer({
    required String fundingAccountId,
    required String? actorCidNumber,
    required String orgCode,
    required String? proposerRoleCode,
    required String beneficiaryAddress,
    required BigInt amountFen,
    required String remark,
    String? expectedFeeAccountId,
    bool Function()? isDraftCurrent,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final normalizedRoleCode = actorCidNumber == null
        ? null
        : _requireProposerRoleCode(proposerRoleCode);
    final beneficiaryPublicKey = _cc58AddressToAccountId(
      beneficiaryAddress,
      '收款地址',
    );
    // InstitutionInfo.mainAccountId 是 App 内部 AccountId hex， / InstitutionInfo.mainAccountId is the App's internal AccountId hex,
    // 不能按 CC58/Base58 解码，否则 hex 中的 0 会被当成非法 Base58 字符。 / It cannot be decoded according to CC58/Base58, otherwise the 0 in hex will be regarded as an illegal Base58 character.
    final fromPublicKey = _parseAccountId(fundingAccountId, '转出主账户');
    final recheck = actorCidNumber == null
        ? null
        : _institutionPaymentRecheck((
            identity: InstitutionIdentity(
              cidNumber: actorCidNumber,
              orgCode: orgCode,
              kind: InstitutionCodeLabel.isUnincorporated(orgCode)
                  ? null
                  : InstitutionCodeLabel.entityKind(orgCode),
            ),
            kind: InstitutionPaymentKind.transfer,
            role: normalizedRoleCode!,
            signer: citizenAccountIdFromBytes(signerPublicKey),
            fundingAccount: fundingAccountId,
            expectedFeeAccount: expectedFeeAccountId,
            amount: amountFen,
            remark: remark,
          ));
    if (recheck != null) await recheck();
    final callData = await _buildProposeTransferCall(
      actorCidNumber: actorCidNumber,
      proposerRoleCode: normalizedRoleCode,
      fundingAccountId: fundingAccountId,
      beneficiaryAddress: beneficiaryAddress,
      amountFen: amountFen,
      remark: remark,
    );
    final submitResult = await _executeFinalized(
      callData: callData,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
      recheck: recheck,
      isDraftCurrent: isDraftCurrent,
    );
    final proposalId = await _confirmTransferProposedEvent(
      execution: submitResult.execution,
      orgCode: orgCode,
      actorCidNumber: actorCidNumber,
      proposerPublicKey: signerPublicKey,
      fromPublicKey: fromPublicKey,
      beneficiaryPublicKey: beneficiaryPublicKey,
      amountFen: amountFen,
      remark: remark,
    );
    return (
      txHash: submitResult.txHash,
      usedNonce: submitResult.usedNonce,
      proposalId: proposalId,
      blockHash: submitResult.execution.block.hash,
    );
  }

  /// 提交 propose_safety_fund_transfer extrinsic（安全基金转账提案）。 / Submit proposal_safety_fund_transfer extrinsic (safety fund transfer proposal).
  ///
  /// 提案创建类交易必须等真正入块并核对事件后才算业务成功 / Proposal creation transactions must wait for the real block and check the event before the business is successful.
  /// （与 submitProposeTransfer 同标准），返回事件中的 proposal_id / (Same as submitProposeTransfer), return the proposal_id in the event
  /// 供后续投票跟踪；submit-only 给不出 proposal_id，也无法区分 / For follow-up voting tracking; submit-only can't give proposal_id, and can't distinguish
  /// "已接受"与"已上链"。 / "Accepted" and "on-chained".
  Future<({String txHash, int usedNonce, BigInt proposalId, String blockHash})>
  submitProposeSafetyFund({
    required InstitutionInfo institution,
    required String proposerRoleCode,
    required String beneficiaryAddress,
    required BigInt amountFen,
    required String remark,
    required Uint8List signerPublicKey,
    bool Function()? isDraftCurrent,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final actorCidNumber = institution.cidNumber;
    final safetyFundAccountId =
        institution.accounts.safetyFundAccountId ??
        (throw StateError('国家储委会缺少安全基金账户'));
    final safetyFundAccountIdBytes = Uint8List.fromList(
      citizenAccountIdBytes(safetyFundAccountId),
    );
    final beneficiaryPublicKey = _cc58AddressToAccountId(
      beneficiaryAddress,
      '收款地址',
    );
    final role = _requireProposerRoleCode(proposerRoleCode);
    final recheck = _institutionPaymentRecheck((
      identity: InstitutionIdentity.fromInstitution(institution),
      kind: InstitutionPaymentKind.safetyFund,
      role: role,
      signer: citizenAccountIdFromBytes(signerPublicKey),
      fundingAccount: safetyFundAccountId,
      expectedFeeAccount: institution.accounts.feeAccountId,
      amount: amountFen,
      remark: remark,
    ));
    await recheck();
    final callData = await _buildProposeSafetyFundCall(
      actorCidNumber: actorCidNumber,
      proposerRoleCode: role,
      institutionAccountId: safetyFundAccountId,
      beneficiaryAddress: beneficiaryAddress,
      amountFen: amountFen,
      remark: remark,
    );
    final submitResult = await _executeFinalized(
      callData: callData,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
      recheck: recheck,
      isDraftCurrent: isDraftCurrent,
    );
    final proposalId = await _confirmProposalEvent(
      execution: submitResult.execution,
      eventLabel: 'SafetyFundTransferProposed',
      matches: (event) =>
          utf8.decode(event.fieldBytes('actor_cid_number')) == actorCidNumber &&
          listEquals(
            event.fieldBytes('institution_account_id'),
            safetyFundAccountIdBytes,
          ) &&
          listEquals(
            event.fieldBytes('proposer_account_id'),
            signerPublicKey,
          ) &&
          listEquals(
            event.fieldBytes('beneficiary_account_id'),
            beneficiaryPublicKey,
          ) &&
          event.fieldUnsigned('amount') == amountFen &&
          utf8.decode(event.fieldBytes('remark')) == remark,
    );
    return (
      txHash: submitResult.txHash,
      usedNonce: submitResult.usedNonce,
      proposalId: proposalId,
      blockHash: submitResult.execution.block.hash,
    );
  }

  /// 提交 propose_sweep_to_main extrinsic（手续费划转提案）。 / Submit proposal_sweep_to_main extrinsic (handling fee transfer proposal).
  ///
  /// 同 submitProposeSafetyFund，提案类必须入块+核对事件。 / With submitProposeSafetyFund, the proposal class must be blocked + check events.
  Future<({String txHash, int usedNonce, BigInt proposalId, String blockHash})>
  submitProposeSweep({
    required InstitutionInfo institution,
    required String proposerRoleCode,
    required BigInt amountFen,
    required Uint8List signerPublicKey,
    bool Function()? isDraftCurrent,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final feeAccountId = institution.accounts.feeAccountId;
    final institutionAccountId = Uint8List.fromList(
      citizenAccountIdBytes(feeAccountId),
    );
    final toPublicKey = _parseAccountId(institution.mainAccountId, '机构主账户');
    final role = _requireProposerRoleCode(proposerRoleCode);
    final recheck = _institutionPaymentRecheck((
      identity: InstitutionIdentity.fromInstitution(institution),
      kind: InstitutionPaymentKind.sweep,
      role: role,
      signer: citizenAccountIdFromBytes(signerPublicKey),
      fundingAccount: feeAccountId,
      expectedFeeAccount: feeAccountId,
      amount: amountFen,
      remark: '',
    ), sweepDestination: institution.mainAccountId);
    await recheck();
    final callData = await _buildProposeSweepCall(
      actorCidNumber: institution.cidNumber,
      proposerRoleCode: role,
      institutionAccountId: feeAccountId,
      amountFen: amountFen,
    );
    final submitResult = await _executeFinalized(
      callData: callData,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
      recheck: recheck,
      isDraftCurrent: isDraftCurrent,
    );
    final proposalId = await _confirmProposalEvent(
      execution: submitResult.execution,
      eventLabel: 'SweepToMainProposed',
      matches: (event) =>
          utf8.decode(event.fieldBytes('actor_cid_number')) ==
              institution.cidNumber &&
          listEquals(
            event.fieldBytes('institution_account_id'),
            institutionAccountId,
          ) &&
          listEquals(
            event.fieldBytes('proposer_account_id'),
            signerPublicKey,
          ) &&
          listEquals(event.fieldBytes('main_account'), toPublicKey) &&
          event.fieldUnsigned('amount') == amountFen,
    );
    return (
      txHash: submitResult.txHash,
      usedNonce: submitResult.usedNonce,
      proposalId: proposalId,
      blockHash: submitResult.execution.block.hash,
    );
  }

  // ──── 链上查询 ──── / ──── On-chain query ────

  // ──── 双层 ID 与反向索引 ──── / ──── Double-layer ID and reverse index ────

  /// 查询提案展示号:`ProposalDisplayId[proposal_id] = ProposalDisplayMeta { year, seq_in_year }`。 / Query the proposal display number: `ProposalDisplayId[proposal_id] = ProposalDisplayMeta { year, seq_in_year }`.
  ///
  /// 返回 null 表示链上不存在该展示号(理论上不应该发生 — 创建提案时 / Returning null means that the display number does not exist on the chain (in theory, it should not happen - when creating a proposal
  /// 同事务一定写入)。 / must be written in the same transaction).
  Future<ProposalDisplayMeta?> fetchProposalDisplayId(BigInt proposalId) async {
    final data = await _fetchStorage('VotingEngine', 'ProposalDisplayId', [
      proposalId,
    ]);
    if (data == null || data.length != 12) return null;
    // SCALE编码为小端u32年份加小端u64年内序号，共12字节。 / SCALE: u32 LE (year) + u64 LE (seq_in_year) = 12 bytes
    return ProposalDisplayMeta(
      year: CitizenScale.readUnsigned(data, 0, 4).toInt(),
      seqInYear: CitizenScale.readUnsigned(data, 4, 8),
    );
  }

  /// 批量查询展示号(列表页一次性 batch fetch,避免 N 次 RPC)。 / Batch query display number (one-time batch fetch on the list page to avoid N times RPC).
  Future<Map<BigInt, ProposalDisplayMeta>> fetchProposalDisplayIdBatch(
    List<BigInt> proposalIds, {
    CitizenRuntimeContext? atRuntime,
  }) async {
    if (proposalIds.isEmpty) return const {};
    final runtime = atRuntime ?? await _finalizedRuntime();
    final keyHexList = proposalIds
        .map(
          (id) =>
              '0x${_hexEncode(runtime.storageKey('VotingEngine', 'ProposalDisplayId', [id]))}',
        )
        .toList();
    final batchResult = await _fetchStorageBatch(runtime.block, keyHexList);
    final result = <BigInt, ProposalDisplayMeta>{};
    for (var i = 0; i < proposalIds.length; i++) {
      final data = batchResult[keyHexList[i]];
      if (data == null || data.length != 12) continue;
      result[proposalIds[i]] = ProposalDisplayMeta(
        year: CitizenScale.readUnsigned(data, 0, 4).toInt(),
        seqInYear: CitizenScale.readUnsigned(data, 4, 8),
      );
    }
    return result;
  }

  // 提案查询统一走按年取 + 客户端过滤:code 过滤(filterGovernanceIds)、 / Proposal query is unified by year + client filtering: code filtering (filterGovernanceIds),
  // CID 过滤(filterInstitutionVisible)。链端归属真源是 Proposal.subject_cid_numbers, / CID filter (filterInstitutionVisible). The true source of the chain end is Proposal.subject_cid_numbers,
  // `ProposalsByYear` 是全量短 key 入口,列表页只从已解码 CID 集合筛选。 / `ProposalsByYear` is a full short key entry, and the list page is only filtered from the decoded CID collection.

  /// 按当前 metadata 生成按年索引前缀，并从完整键尾部读取提案编号。 / Generate year-based index prefixes according to the current metadata, and read the proposal number from the tail of the complete key.
  Future<List<BigInt>> _fetchProposalIdsByYear(
    CitizenRuntimeContext runtime,
    int year,
  ) async {
    final prefix = runtime.storageKey('VotingEngine', 'ProposalsByYear', [
      year,
    ]);
    final keys = await _getStorageKeysPaged(runtime.block, prefix);
    if (keys.isEmpty) return const [];

    // 每条 key 末 16 字节 = proposal_id u128 LE(twox64_concat 的 raw 部分) / 16 bytes at the end of each key = proposal_id u128 LE(raw part of twox64_concat)
    final ids = <BigInt>[];
    for (final keyBytes in keys) {
      if (keyBytes.length < 16) continue;
      final tail = keyBytes.sublist(keyBytes.length - 16);
      ids.add(CitizenScale.readUnsigned(tail, 0, 16));
    }
    return ids;
  }

  /// 查询主体活跃提案；机构按 CID，个人多签按 AccountId。 / Query the main body's active proposal; institutions follow CID, and individuals sign according to AccountId.
  Future<List<BigInt>> fetchActiveProposalIds(InstitutionInfo institution) {
    return _proposalQuery.fetchActiveProposalIds(institution);
  }

  /// 查询投票计数。 / Check the vote count.
  Future<({int yes, int no})> fetchVoteTally(BigInt proposalId) {
    return _proposalQuery.fetchVoteTally(proposalId);
  }

  /// 查询内部投票阈值快照。 / Query the snapshot of the internal voting threshold.
  ///
  /// 个人多签创建提案的创建阈值是提案级快照， / The creation threshold of the individual multi-signing proposal is the proposal-level snapshot.
  /// 不能使用 InstitutionInfo.internalThreshold 的多签默认值。 / The multi-sign default value of InstitutionInfo.internalThreshold cannot be used.
  Future<int?> fetchInternalThresholdSnapshot(BigInt proposalId) {
    return _proposalQuery.fetchInternalThresholdSnapshot(proposalId);
  }

  /// 查询提案创建时锁定的实际投票账户快照。 / Query the snapshot of the actual voting account pinned when the proposal was created.
  ///
  /// 机构按岗位有效任职快照，个人多签按管理员快照；详情页展示和 / The effective position snapshot of the institution by position, and the individual's multi-sign snapshot according to the administrator; the details page display and
  /// 可投钱包筛选必须使用同一份创建时快照。 / The same snapshot at the time of creation must be used for the casting wallet screening.
  Future<List<EligibleVoterTicket>> fetchEligibleVoterTickets(
    BigInt proposalId,
    InstitutionInfo institution, {
    bool includeRoleNames = false,
  }) {
    return _proposalQuery.fetchEligibleVoterTickets(
      proposalId,
      institution,
      includeRoleNames: includeRoleNames,
    );
  }

  /// 查询提案状态。返回 status（0=voting, 1=passed, 2=rejected），null 表示不存在。 / Check the status of the proposal. Return status (0=voting, 1=passed, 2=rejected), null means that it does not exist.
  Future<int?> fetchProposalStatus(BigInt proposalId) {
    return _proposalQuery.fetchProposalStatus(proposalId);
  }

  /// 查询提案完整元数据（actor CID + execution account + subject CIDs）。 / Query the complete metadata of the proposal (actor CID + execution account + subject CIDs).
  /// 返回 null 表示提案不存在。 / Returning null means that the proposal does not exist.
  Future<ProposalMeta?> fetchProposalMeta(BigInt proposalId) async {
    final decoded = await _proposalQuery.fetchProposalMeta(proposalId);
    if (decoded == null) return null;

    // 双层 ID：同时查 ProposalDisplayId 反查表（失败不阻塞，fallback null）。 / Double-layer ID: check the ProposalDisplayId reverse check table at the same time (failure does not block, fallback null).
    ProposalDisplayMeta? displayMeta;
    try {
      displayMeta = await fetchProposalDisplayId(proposalId);
    } catch (e) {
      // 展示号缺失不阻断主流程，但必须留痕，否则 RPC 故障会伪装成"无展示号"。 / The missing display number does not block the main process, but it must leave a trace, otherwise the RPC failure will be disguised as "no display number".
      AppLog.d('[Multisig] fetchProposalDisplayId($proposalId) 失败: $e');
    }

    return ProposalMeta(
      proposalId: proposalId,
      kind: decoded.kind,
      stage: decoded.stage,
      status: decoded.status,
      internalCode: decoded.internalCode,
      actorCidNumber: decoded.actorCidNumber,
      executionAccountId: decoded.executionAccountId,
      subjectCidNumbers: decoded.subjectCidNumbers,
      displayMeta: displayMeta,
    );
  }

  // ──── 分页 + 缓存 + 批量查询 ──── / ──── Paging + Cache + Batch Query ────

  /// 给定一组 proposal_id,batch 查 meta + 业务详情 + 展示号, / Given a set of proposal_id, batch check meta + business details + display number,
  /// 返回 `ProposalWithDetail` 列表(顺序按 ids 入参,不重排)。 / Return the `ProposalWithDetail` list (in order by ids, no reordering).
  ///
  /// 双层 ID 模式下,客户端先通过反向索引拿 ID 列表,再调本方法取详情。 / In the double-layer ID mode, the client first takes the ID list through the reverse index, and then adjusts the method to get the details.
  /// 多签管理提案(ACTION_CREATE_PERSONAL / ACTION_CLOSE)按既有规则过滤掉。 / Multi-sign management proposal (ACTION_CREATE_PERSONAL / ACTION_CLOSE) is filtered according to the existing rules.
  Future<List<ProposalWithDetail>> fetchProposalsByIds(List<BigInt> ids) async {
    if (ids.isEmpty) return const [];
    return _fetchProposalsForIds(ids);
  }

  /// 后台事件同步固定在该事件所属的最终区块，绕过展示缓存。 / The background event synchronization is fixed in the final block to which the event belongs, bypassing the display cache.
  Future<List<ProposalWithDetail>> fetchProposalsAt(
    CitizenBlockRef block,
    List<BigInt> ids, {
    void Function(BigInt)? onDetailFailure,
  }) async {
    return _fetchProposalsForIds(
      ids,
      useCache: false,
      onDetailFailure: onDetailFailure,
      runtime: await _getStorageRuntimeContext(block),
    );
  }

  /// 分页查询提案:从 [startId] 往前(含 startId)加载 [count] 个。 / Paging query proposal: load [count] from [startId] to the front (including startId).
  ///
  /// 优先读缓存,未命中的用 [fetchStorageBatch] 批量查询。 / Read the cache first, and use [fetchStorageBatch] to query in batches if it is not hit.
  /// 返回结果按 ID 倒序。 / Return the results in reverse order of ID.
  Future<List<ProposalWithDetail>> fetchProposalPage(
    BigInt startId,
    int count,
  ) async {
    // 把范围转成显式 ids 列表,然后委派给 _fetchProposalsForIds。 / Convert the scope into an explicit ids list, and then delegate it to _fetchProposalsForIds.
    final ids = <BigInt>[
      for (
        var id = startId;
        id > startId - BigInt.from(count) && !id.isNegative;
        id -= BigInt.one
      )
        id,
    ];
    return _fetchProposalsForIds(ids);
  }

  /// 给定 [ids] 一组提案 ID,batch 拉 meta + 业务详情 + 展示号, / Given [ids] a set of proposal ID, batch pull meta + business details + display number,
  /// 返回 `ProposalWithDetail` 列表,**顺序与入参一致**。 / Return the `ProposalWithDetail` list, **the order is consistent with the input**.
  /// 多签管理类提案(ACTION_CREATE_PERSONAL / ACTION_CLOSE)在装配阶段过滤掉。 / Multi-sign management proposal (ACTION_CREATE_PERSONAL / ACTION_CLOSE) is filtered out in the assembly stage.
  Future<List<ProposalWithDetail>> _fetchProposalsForIds(
    List<BigInt> ids, {
    CitizenRuntimeContext? runtime,
    bool useCache = true,
    void Function(BigInt)? onDetailFailure,
  }) async {
    final results = <ProposalWithDetail>[];
    final uncachedMetaKeys = <String>[];
    final uncachedMetaIds = <BigInt>[];
    final cachedMetas = <BigInt, ProposalMeta>{};
    final runtimeUpgradeService = _runtimeService;

    for (final id in ids) {
      final cached = useCache ? ProposalCache.getMeta(id) : null;
      if (cached != null) {
        cachedMetas[id] = cached;
      } else {
        final context = runtime ??= await _finalizedRuntime();
        final keyBytes = context.storageKey('VotingEngine', 'Proposals', [id]);
        uncachedMetaKeys.add('0x${_hexEncode(keyBytes)}');
        uncachedMetaIds.add(id);
      }
    }

    // 批量查询未命中的 meta / Batch query of unhit meta
    if (uncachedMetaKeys.isNotEmpty) {
      final batchResult = await _fetchStorageBatch(
        runtime!.block,
        uncachedMetaKeys,
      );
      for (var i = 0; i < uncachedMetaIds.length; i++) {
        final id = uncachedMetaIds[i];
        final data = batchResult[uncachedMetaKeys[i]];
        if (data != null) {
          final meta = _decodeProposalMeta(id, data);
          if (meta != null) {
            cachedMetas[id] = meta;
            if (useCache) ProposalCache.putMeta(id, meta);
          }
        }
      }
      // 双层 ID：为这一批 meta 同步批量读取 ProposalDisplayId 并回填。 / Double-layer ID: Read ProposalDisplayId synchronously For This Batch Of Meta And Fill It Back.
      final displayMap = await fetchProposalDisplayIdBatch(
        uncachedMetaIds,
        atRuntime: runtime,
      );
      for (final id in uncachedMetaIds) {
        final meta = cachedMetas[id];
        final dm = displayMap[id];
        if (meta != null && dm != null) {
          final patched = ProposalMeta(
            proposalId: meta.proposalId,
            kind: meta.kind,
            stage: meta.stage,
            status: meta.status,
            internalCode: meta.internalCode,
            actorCidNumber: meta.actorCidNumber,
            executionAccountId: meta.executionAccountId,
            subjectCidNumbers: meta.subjectCidNumbers,
            displayMeta: dm,
          );
          cachedMetas[id] = patched;
          if (useCache) ProposalCache.putMeta(id, patched);
        }
      }
    }

    // 对有 meta 的提案，批量查询 ProposalData（先查缓存）。 / For proposals with meta, query ProposalData in batches (check the cache first).
    // 联合投票提案不能再走“统一按转账解码”的旧逻辑， / The joint voting proposal can no longer follow the old logic of "unified transfer decoding".
    // 否则 runtime 升级这类提案会被漏掉或误判类型。 / Otherwise, such proposals for runtime upgrade will be missed or misjudged.
    final uncachedDetailKeys = <String>[];
    final uncachedDetailIds = <BigInt>[];
    final cachedTransferDetails = <BigInt, TransferProposalInfo>{};
    final cachedRuntimeUpgradeDetails = <BigInt, RuntimeUpgradeProposalInfo>{};
    final institutionCloseIds = <BigInt>{};
    final rawDetails = <BigInt, Uint8List>{};
    final businessSkipIds = <BigInt>{};

    for (final entry in cachedMetas.entries) {
      final meta = entry.value;
      if (useCache && meta.kind == 1) {
        final cachedDetail = ProposalCache.getRuntimeUpgradeDetail(entry.key);
        if (cachedDetail != null) {
          cachedRuntimeUpgradeDetails[entry.key] = cachedDetail;
          continue;
        }
      } else if (useCache) {
        // 内部投票提案：先查转账缓存，再查管理缓存 / Internal voting proposal: check the transfer cache first, and then check the management cache
        final cachedTransfer = MultisigTransferCache.getTransferDetail(
          entry.key,
        );
        if (cachedTransfer != null) {
          cachedTransferDetails[entry.key] = cachedTransfer;
          continue;
        }
      }
      final context = runtime ??= await _finalizedRuntime();
      final keyBytes = context.storageKey('VotingEngine', 'ProposalData', [
        entry.key,
      ]);
      uncachedDetailKeys.add('0x${_hexEncode(keyBytes)}');
      uncachedDetailIds.add(entry.key);
    }

    if (uncachedDetailKeys.isNotEmpty) {
      final manageService = InstitutionChainService();
      final block = runtime!.block;
      late final Map<String, Uint8List?> batchResult;
      try {
        batchResult = await _fetchStorageBatch(block, uncachedDetailKeys);
      } on Object {
        if (onDetailFailure == null) rethrow;
        batchResult = {};
        // 只在批读失败时定位单条；已成功的正文继续落盘。 / Only locate the single bar when the batch fails; the successful text will continue to fall.
        for (var i = 0; i < uncachedDetailKeys.length; i++) {
          final key = uncachedDetailKeys[i];
          try {
            batchResult[key] = await _getStorage(block, _hexDecode(key));
          } on Object {
            onDetailFailure(uncachedDetailIds[i]);
          }
        }
      }
      for (var i = 0; i < uncachedDetailIds.length; i++) {
        final id = uncachedDetailIds[i];
        final meta = cachedMetas[id];
        final raw = batchResult[uncachedDetailKeys[i]];
        if (meta == null || raw == null || raw.isEmpty) {
          continue;
        }
        rawDetails[id] = raw;
        if (meta.kind == 1) {
          final runtimeDetail = runtimeUpgradeService
              .decodeRuntimeUpgradeStorageValue(id, raw);
          if (runtimeDetail != null) {
            cachedRuntimeUpgradeDetails[id] = runtimeDetail;
            if (useCache) {
              ProposalCache.putRuntimeUpgradeDetail(id, runtimeDetail);
            }
          }
          continue;
        }

        if (skipBusinessData?.call(id, raw) == true) {
          businessSkipIds.add(id);
          continue;
        }
        final orgManageDetail = manageService.decodeManageProposalData(id, raw);
        if (orgManageDetail is institution_models.CloseProposalInfo) {
          // 机构关闭与个人多签关闭是两种不同协议主体； / Institutional closure and individual multi-signature closure are two different agreement subjects;
          // 只在当前查询中标记跳过，不得转换或写入个人多签缓存。 / Only mark skip in the current query, and do not convert or write to the personal multi-sign cache.
          institutionCloseIds.add(id);
          continue;
        }

        final transferDetail = _decodeProposalData(id, raw);
        if (transferDetail != null) {
          cachedTransferDetails[id] = transferDetail;
          if (useCache) {
            MultisigTransferCache.putTransferDetail(id, transferDetail);
          }
        }
      }
    }

    // 组装结果(跳过多签管理提案,这些在多签账户详情页单独展示) / Assembly results (skip the multi-sign management proposal, which are displayed separately on the multi-sign account details page)
    for (final id in ids) {
      final meta = cachedMetas[id];
      if (meta == null) continue;
      // 多签管理提案不在治理列表中显示 / The multi-sign management proposal is not displayed in the governance list.
      if (businessSkipIds.contains(id) || institutionCloseIds.contains(id)) {
        continue;
      }
      final transferDetail = cachedTransferDetails[id];
      final runtimeUpgradeDetail = cachedRuntimeUpgradeDetails[id];
      // 如果都没匹配到，尝试安全基金 / 手续费划转提案。 / If it doesn't match, try the safety fund / handling fee transfer proposal.
      SafetyFundProposalInfo? safetyFundDetail;
      SweepProposalInfo? sweepDetail;
      if (transferDetail == null &&
          runtimeUpgradeDetail == null &&
          meta.kind == 0) {
        try {
          safetyFundDetail = await fetchSafetyFundAction(
            id,
            atRuntime: runtime,
          );
        } catch (e) {
          // 查询失败必须留痕，否则与"确实不是安全基金提案"无法区分。 / If the query fails, you must leave a trace, otherwise it cannot be distinguished from "it is indeed not a safety fund proposal".
          onDetailFailure?.call(id);
          AppLog.d('[Multisig] fetchSafetyFundAction($id) 失败: $e');
        }
        if (safetyFundDetail == null) {
          try {
            sweepDetail = await fetchSweepAction(id, atRuntime: runtime);
          } catch (e) {
            onDetailFailure?.call(id);
            AppLog.d('[Multisig] fetchSweepAction($id) 失败: $e');
          }
        }
      }
      // 联合提案且不是 runtime 升级，尝试检测决议发行/销毁 / The joint proposal is not a runtime upgrade. Try to detect the issuance/destruction of the resolution.
      String? resIssuanceSummary;
      String? resDestroySummary;
      if (meta.kind == 1 && runtimeUpgradeDetail == null) {
        try {
          final raw =
              rawDetails[id] ??
              (useCache
                  ? await _fetchStorage('VotingEngine', 'ProposalData', [
                      id,
                    ], atRuntime: runtime)
                  : null);
          if (raw != null) {
            final tag = _detectJointProposalTag(raw);
            if (tag == 'res-iss') {
              resIssuanceSummary = '决议发行提案';
            } else if (tag == 'res-dst') {
              resDestroySummary = '决议销毁提案';
            }
          }
        } catch (e) {
          AppLog.d('[Multisig] 联合提案类型检测($id) 失败: $e');
        }
      }
      results.add(
        ProposalWithDetail(
          meta: meta,
          runtimeUpgradeDetail: runtimeUpgradeDetail,
          businessDetails: {
            if (transferDetail != null)
              MultisigTransferProposalDetailKeys.transfer: transferDetail
                  .copyWithStatus(meta.status),
            MultisigTransferProposalDetailKeys.safetyFund: ?safetyFundDetail,
            MultisigTransferProposalDetailKeys.sweep: ?sweepDetail,
          },
          resolutionIssuanceSummary: resIssuanceSummary,
          resolutionDestroySummary: resDestroySummary,
        ),
      );
    }

    return results;
  }

  /// 批量读取与快照 统一提案查询:按年取当前年全部提案一次。 / Batch reading and snapshot unified proposal query: take all proposals of the current year by year once.
  ///
  /// `ProposalsByYear[year]` 是短 key 索引,轻节点可正常前缀扫描; / `ProposalsByYear[year]` is a short key index, and the light node can be scanned normally;
  /// 链端对每个提案无条件写入该索引、终态清理时移除,所以按年取得到的就是 / The chain end unconditionally writes to the index for each proposal and removes it when the final state is cleaned up, so what is obtained by year is
  /// "全部存活提案"。公民-提案 / 机构详情 / 个人多签统一从这一份结果客户端按 / "All survival proposals". Citizen-Proposal / Institutional Details / Individual Multi-signing Unified from this result client press
  /// 已解码 `subject_cid_numbers` 过滤,替代旧的账户归属过滤。 / The `subject_cid_numbers` filter has been decoded to replace the old account attribution filter.
  /// 长前缀扫描,并让多页面共用一次查询(见 ProposalFeedCache,降全节点负载)。 / Long prefix scanning, and allowing multiple pages to share a query (see ProposalFeedCache, reducing the full node load).
  Future<List<ProposalWithDetail>> fetchCurrentYearProposals({
    CitizenBlockRef? at,
    void Function(BigInt)? onDetailFailure,
  }) async {
    // 仅标记原读取失败边界，不记年份/索引内容，不把失败改成空列表。 / Only mark the original reading failure boundary, do not record the year/index content, and do not change the failure to an empty list.
    var stage = 'proposal_year';
    try {
      final runtime = at == null
          ? await _finalizedRuntime()
          : await _getStorageRuntimeContext(at);
      final currentYear = await _resolveCurrentYear(runtime);
      if (currentYear == null) return const [];
      stage = 'proposal_index';
      final ids = await _fetchProposalIdsByYear(runtime, currentYear);
      stage = 'proposal_details';
      return await _fetchProposalsForIds(
        ids,
        runtime: runtime,
        useCache: at == null,
        onDetailFailure: onDetailFailure,
      );
    } on Object catch (error) {
      AppLog.proposalFailure(stage: stage, error: error);
      rethrow;
    }
  }

  /// 从当前年提案全集过滤出指定机构页可见的提案(纯客户端,不联网): / Filter out the proposals visible on the page of the designated institution from the current annual proposal (pure client, non-networked):
  /// 本机构关联提案(`subject_cid_numbers` 包含机构 CID)。 / The agency's related proposal (`subject_cid_numbers` contains the institution CID).
  List<ProposalWithDetail> filterInstitutionVisible(
    List<ProposalWithDetail> all,
    InstitutionInfo institution,
  ) {
    final cidNumber = institution.cidNumber;
    final visible = all.where((p) {
      return p.meta.subjectCidNumbers.contains(cidNumber);
    }).toList();
    visible.sort((a, b) => b.meta.proposalId.compareTo(a.meta.proposalId));
    return visible;
  }

  /// 从当前年提案全集过滤出指定治理类型(机构码)的提案 id(广场用,纯客户端)。 / Filter out the proposal id (square use, pure client) of the specified governance type (institutional code) from the current annual proposal collection.
  List<BigInt> filterGovernanceIds(
    List<ProposalWithDetail> all,
    Set<String> codes,
  ) {
    final ids = all
        .where(
          (p) =>
              p.meta.internalCode != null &&
              codes.contains(p.meta.internalCode),
        )
        .map((p) => p.meta.proposalId)
        .toList();
    ids.sort((a, b) => b.compareTo(a));
    return ids;
  }

  /// 公民 tab「提案」统一流:默认公共机构码 ∪ 当前钱包订阅机构 CID。 / Citizen tab "Proposal" unified flow: default public institution code ∪ current wallet subscription institution CID.
  ///
  /// 默认范围按机构码命中(如 NRC/NLG/PRS),订阅范围必须按机构 / The default range is according to the institution code (such as NRC/NLG/PRS), and the subscription range must be according to the institution.
  /// CID 精确命中,不能按机构码放大,否则会把同类所有省/市机构全部塞进用户提案流。 / CID hits accurately and cannot be enlarged according to the institution code, otherwise all provincial/municipal institutions of the same kind will be stuffed into the user proposal stream.
  List<BigInt> filterCitizenProposalFeedIds(
    List<ProposalWithDetail> all, {
    required Set<String> defaultCodes,
    required Set<String> subscribedInstitutionCidNumbers,
  }) {
    final normalizedDefaultCodes = defaultCodes
        .map((code) => code.toUpperCase())
        .toSet();
    final normalizedSubscribedCidNumbers = subscribedInstitutionCidNumbers
        .map((cid) => cid.trim())
        .where((cid) => cid.isNotEmpty)
        .toSet();
    final ids = all
        .where((p) {
          final code = p.meta.internalCode?.toUpperCase();
          if (code != null && normalizedDefaultCodes.contains(code)) {
            return true;
          }
          return p.meta.subjectCidNumbers.any(
            normalizedSubscribedCidNumbers.contains,
          );
        })
        .map((p) => p.meta.proposalId)
        .toSet()
        .toList();
    ids.sort((a, b) => b.compareTo(a));
    return ids;
  }

  /// 查询对指定机构用户可见的提案事件(批量读取与快照:按年取 + 客户端过滤)。 / Query the proposal events visible to the users of the designated institution (batch reading and snapshot: annual + client filtering).
  Future<List<ProposalWithDetail>> fetchInstitutionVisibleProposals(
    InstitutionInfo institution,
  ) async {
    final all = await fetchCurrentYearProposals();
    return filterInstitutionVisible(all, institution);
  }

  /// 从 `CurrentProposalYear` 拿当前提案分配年份(用于反向索引按年迭代)。 / Take the current proposal from `CurrentProposalYear` to allocate the year (for reverse indexing by year iteration).
  Future<int?> _resolveCurrentYear(CitizenRuntimeContext runtime) async {
    final key = runtime.storageKey('VotingEngine', 'CurrentProposalYear');
    final data = await _getStorage(runtime.block, key);
    if (data == null) return null;
    if (data.length != 4) throw const FormatException('提案年份长度无效');
    return CitizenScale.readUnsigned(data, 0, 4).toInt();
  }

  /// 查询指定机构的所有转账提案（包括已完成的），按 ID 倒序。 / Query all transfer proposals (including completed ones) of the designated institution in reverse order by ID.
  Future<List<TransferProposalInfo>> fetchAllInstitutionProposals(
    InstitutionInfo institution,
  ) async {
    final visibleProposals = await fetchInstitutionVisibleProposals(
      institution,
    );
    final proposals = <TransferProposalInfo>[];

    for (final proposal in visibleProposals) {
      final detailObject =
          proposal.businessDetails[MultisigTransferProposalDetailKeys.transfer];
      if (detailObject is! TransferProposalInfo) {
        continue;
      }
      if (detailObject.actorCidNumber == institution.cidNumber) {
        proposals.add(detailObject.copyWithStatus(proposal.meta.status));
      }
    }

    proposals.sort((a, b) => b.proposalId.compareTo(a.proposalId));
    return proposals;
  }

  /// 从原始 SCALE 字节解码 ProposalMeta（与 fetchProposalMeta 相同逻辑）。 / Decode ProposalMeta from the original SCALE byte (the same logic as fetchProposalMeta).
  ProposalMeta? _decodeProposalMeta(BigInt proposalId, Uint8List data) {
    return ProposalQueryService.decodeProposalMeta(proposalId, data);
  }

  /// 读取原始 ProposalData 存储字节。 / Read the original ProposalData storage byte.
  Future<Uint8List?> fetchProposalDataRaw(BigInt proposalId) async {
    return _proposalQuery.fetchProposalData(proposalId);
  }

  /// 检测联合提案 ProposalData 的 MODULE_TAG 前缀。 / Detect the MODULE_TAG prefix of the joint proposal ProposalData.
  /// 返回 'rt-upg'、'res-iss'、'res-dst' 或 null。 / Return 'rt-upg', 'res-iss', 'res-dst' or null.
  static String? _detectJointProposalTag(Uint8List raw) {
    if (raw.length < 2) return null;
    // 有界字节向量BoundedVec<u8>：Compact编码的长度后接字节。 / BoundedVec<u8>：Compact<len> + bytes
    final int offset;
    try {
      final (_, width) = CitizenScale.readCompact(raw, 0);
      if (width > 4) return null;
      offset = width;
    } on FormatException {
      return null;
    }
    if (offset + 7 > raw.length) return null;
    final tag = String.fromCharCodes(raw.sublist(offset, offset + 7));
    if (tag == 'res-iss') return 'res-iss';
    if (tag == 'res-dst') return 'res-dst';
    if (offset + 6 <= raw.length) {
      final tag6 = String.fromCharCodes(raw.sublist(offset, offset + 6));
      if (tag6 == 'rt-upg') return 'rt-upg';
    }
    return null;
  }

  /// 测试入口：暴露批量解码路径（_decodeProposalData），用链上真实 / Test entrance: expose the batch decoding path (_decodeProposalData), use the real on the chain
  /// payload 字节做布局回归，防止"守卫长度与链端布局漂移"导致提案静默消失。 / Payload byte does layout regression testing to prevent "guard length and chain-end layout drift" from causing the proposal to disappear silently.
  @visibleForTesting
  TransferProposalInfo? debugDecodeProposalData(
    BigInt proposalId,
    Uint8List raw,
  ) {
    return _decodeProposalData(proposalId, raw);
  }

  /// 测试入口：锁定 VotingEngine::Proposal 当前完整 SCALE 布局。 / Test entrance: pinned VotingEngine::Proposal current complete SCALE layout.
  @visibleForTesting
  ProposalMeta? debugDecodeProposalMeta(BigInt proposalId, Uint8List raw) {
    return _decodeProposalMeta(proposalId, raw);
  }

  /// 从原始 SCALE 字节解码 ProposalData（`BoundedVec<u8>` → TransferAction）。 / Decode ProposalData (`BoundedVec<u8>` → TransferAction) from the original SCALE byte.
  TransferProposalInfo? _decodeProposalData(BigInt proposalId, Uint8List raw) {
    try {
      int offset = 0;
      final (vecLen, lenBytes) = _decodeCompact(raw, offset);
      offset += lenBytes;
      // storage value 必须恰好是一段完整 BoundedVec，拒绝截断或尾随脏字节。 / The storage value must be a complete BoundedVec, refusing to truncate or tailing dirty bytes.
      if (offset + vecLen != raw.length) return null;
      final data = raw.sublist(offset, offset + vecLen);
      // 跳过 MODULE_TAG 前缀。 / Skip the MODULE_TAG prefix.
      final tag = _moduleTag.codeUnits;
      // 个人多签最小长度 = tag + actor Option(1) + funding account(32) / The minimum length of personal multiple signatures = tag + actor Option(1) + funding account(32)
      // + beneficiary(32) + amount(16) + empty remark Compact(1) + proposer(32)。
      // 机构转账还必须在 actor Option 后携带 CID 的 Compact 长度和正文。 / Institutional transfer must also carry the Compact length and body of CID after actor Option.
      if (data.length < tag.length + 1 + 32 + 32 + 16 + 1 + 32) {
        return null;
      }
      for (var i = 0; i < tag.length; i++) {
        if (data[i] != tag[i]) return null;
      }
      return _decodeTransferAction(proposalId, data.sublist(tag.length));
    } catch (e) {
      // SCALE 解码失败必须留痕：runtime 升级布局变更时提案会"凭空消失"， / SCALE decoding failure must leave a trace: when the runtime upgrade layout changes, the proposal will "disappear out of thin air",
      // 没有日志就无从排查。 / There is no to troubleshoot without the log.
      AppLog.d('[Multisig] 提案 $proposalId ProposalData 解码失败: $e');
      return null;
    }
  }

  /// 查询某快照选民对提案的投票记录。null=未投票，true=赞成，false=反对。 / Query the voting record of a snapshot voter on the proposal. Null = no vote, true = yes, false = no.
  Future<bool?> fetchAdminVote(BigInt proposalId, String publicKey) async {
    return _internalVoteQuery.fetchAdminVote(proposalId, publicKey);
  }

  /// 批量查询某提案下多名快照选民的投票记录。 / Batch query the voting records of multiple snapshot voters under a proposal.
  ///
  /// 转账/多签管理详情页展示全部合格选民投票时走批量读取， / The transfer/multi-sign management details page shows that all qualified voters vote and read in bulk.
  /// 避免逐个产生 storage RPC。 / Avoid generating storage RPCs one by one.
  Future<Map<String, bool?>> fetchAdminVotesBatch(
    BigInt proposalId,
    Iterable<String> publicKeysHex,
  ) {
    return _internalVoteQuery.fetchAdminVotesBatch(proposalId, publicKeysHex);
  }

  Future<Map<String, bool?>> fetchTicketVotesBatch(
    BigInt proposalId,
    Iterable<EligibleVoterTicket> tickets,
  ) {
    return _internalVoteQuery.fetchTicketVotesBatch(proposalId, tickets);
  }

  /// 查询 NextProposalId（投票引擎全局递增 ID）。 / Query NextProposalId (voting engine global incremental ID).
  Future<BigInt> fetchNextProposalId() {
    return _proposalQuery.fetchNextProposalId();
  }

  /// 查询单个转账提案详情。返回 null 表示不存在。 / Check the details of a single transfer proposal. Returning null means that it does not exist.
  ///
  /// ProposalData 是 `BoundedVec<u8>`，SCALE 编码为 Compact 长度前缀 + 原始字节。 / ProposalData is `BoundedVec<u8>`, and SCALE is encoded as Compact length prefix + original byte.
  /// 原始字节为 TransferAction SCALE 布局： / The original byte is the Layout of TransferAction SCALE:
  ///   `actor_cid_number:Option<CidNumber> + funding_account_id:AccountId32`
  ///   + beneficiary: AccountId32(32) + amount: u128(16)
  ///   + `remark: Vec<u8>`(Compact len + bytes) + proposer: AccountId32(32)
  Future<TransferProposalInfo?> fetchProposalAction(BigInt proposalId) async {
    final raw = await _fetchStorage('VotingEngine', 'ProposalData', [
      proposalId,
    ]);
    if (raw == null || raw.isEmpty) return null;
    // 单笔与批量读取统一消费同一严格解码入口，禁止标签或布局双轨漂移。 / Single stroke and batch reading unified consumption have the same strict decoding entrance, and label or layout double-track drift is prohibited.
    return _decodeProposalData(proposalId, raw);
  }

  /// 解码 TransferAction SCALE 数据。 / Decode the TransferAction SCALE data.
  TransferProposalInfo? _decodeTransferAction(
    BigInt proposalId,
    Uint8List data,
  ) {
    try {
      var offset = 0;
      if (data.isEmpty) return null;

      String? actorCidNumber;
      final actorOption = data[offset++];
      if (actorOption == 1) {
        final actorCid = _readCidNumber(data, offset);
        if (actorCid == null) return null;
        actorCidNumber = actorCid.$1;
        offset = actorCid.$2;
      } else if (actorOption != 0) {
        return null;
      }

      // funding_account_id: AccountId32
      if (offset + 32 > data.length) return null;
      final fundingAccountId = data.sublist(offset, offset + 32);
      offset += 32;

      // 受益人字段beneficiary：32字节AccountId32。 / beneficiary: AccountId32 (32 bytes)
      if (offset + 32 > data.length) return null;
      final beneficiaryBytes = data.sublist(offset, offset + 32);
      offset += 32;

      // 金额字段amount：小端u128，共16字节。 / amount: u128 little-endian (16 bytes)
      if (offset + 16 > data.length) return null;
      final amountBig = CitizenScale.readUnsigned(data, offset, 16);
      offset += 16;

      // 备注字段remark：Vec<u8>，编码为Compact长度前缀加字节。 / remark: Vec<u8> (Compact length + bytes)
      final (remarkLen, remarkLenSize) = _decodeCompact(data, offset);
      offset += remarkLenSize;
      // remark 后必须只剩固定 32 字节 proposer，拒绝截断和尾随字段。 / After remark, there must be only a fixed 32-byte proposer left, rejecting truncation and tailing fields.
      if (offset + remarkLen + 32 != data.length) return null;
      final remarkBytes = data.sublist(offset, offset + remarkLen);
      final remark = utf8.decode(remarkBytes, allowMalformed: true);
      offset += remarkLen;

      // 提案人字段proposer：32字节AccountId32。 / proposer: AccountId32 (32 bytes)
      final proposerBytes = data.sublist(offset, offset + 32);

      final beneficiaryCc58 = citizenCc58FromAccountIdBytes(
        network,
        beneficiaryBytes,
      );
      final proposerCc58 = citizenCc58FromAccountIdBytes(
        network,
        proposerBytes,
      );

      return TransferProposalInfo(
        proposalId: proposalId,
        actorCidNumber: actorCidNumber,
        fundingAccountId: Uint8List.fromList(fundingAccountId),
        beneficiary: beneficiaryCc58,
        amountFen: amountBig,
        remark: remark,
        proposer: proposerCc58,
      );
    } catch (e) {
      // 字段级解码失败同样要留痕，与上层"提案不存在"区分开。 / Field-level decoding failure should also leave a mark to distinguish it from the upper-level "proposal does not exist".
      AppLog.d('[Multisig] 提案 $proposalId TransferAction 解码失败: $e');
      return null;
    }
  }

  /// 解码 SCALE `Compact<u32>`，返回 (value, bytesConsumed)。 / Decode SCALE `Compact<u32>` and return (value, bytesConsumed).
  (int, int) _decodeCompact(Uint8List data, int offset) =>
      CitizenScale.readCompact(data, offset);

  (String, int)? _readCidNumber(Uint8List data, int offset) {
    if (offset >= data.length) return null;
    final (length, compactSize) = _decodeCompact(data, offset);
    final start = offset + compactSize;
    final end = start + length;
    if (length <= 0 || length > 32 || end > data.length) return null;
    try {
      return (
        utf8.decode(data.sublist(start, end), allowMalformed: false),
        end,
      );
    } catch (_) {
      return null;
    }
  }

  // ──── 内部：extrinsic 编码 ──── / ──── Internal: extrinsic coding ────

  /// 构造 propose_transfer call data。 / Construct propose_transfer call data.
  ///
  /// 格式：`[0x11][0x00][actor_cid_number:Option<CidNumber>]` / Format: `[0x11][0x00][actor_cid_number:Option<CidNumber>]`
  /// `[proposer_role_code:Option<RoleCode>][funding_account_id:AccountId32]`
  /// `[beneficiary:AccountId32][amount:u128][remark:Vec<u8>]`。
  Future<Uint8List> _buildProposeTransferCall({
    required String? actorCidNumber,
    required String? proposerRoleCode,
    required String fundingAccountId,
    required String beneficiaryAddress,
    required BigInt amountFen,
    required String remark,
  }) {
    if (actorCidNumber == null && proposerRoleCode != null) {
      throw StateError('个人多签不得携带机构岗位码');
    }
    return _buildCall('Multisig', 'propose_transfer', [
      _optionalBytes(actorCidNumber == null ? null : _cidBytes(actorCidNumber)),
      _optionalBytes(
        actorCidNumber == null ? null : _roleBytes(proposerRoleCode),
      ),
      citizenAccountIdBytes(fundingAccountId),
      _cc58AddressToAccountId(beneficiaryAddress, '收款地址'),
      _amount(amountFen),
      Uint8List.fromList(utf8.encode(remark)),
    ]);
  }

  Future<Uint8List> _buildProposeSweepCall({
    required String actorCidNumber,
    required String proposerRoleCode,
    required String institutionAccountId,
    required BigInt amountFen,
  }) => _buildCall('Multisig', 'propose_sweep_to_main', [
    _cidBytes(actorCidNumber),
    _roleBytes(proposerRoleCode),
    citizenAccountIdBytes(institutionAccountId),
    _amount(amountFen),
  ]);

  Future<Uint8List> _buildProposeSafetyFundCall({
    required String actorCidNumber,
    required String proposerRoleCode,
    required String institutionAccountId,
    required String beneficiaryAddress,
    required BigInt amountFen,
    required String remark,
  }) => _buildCall('Multisig', 'propose_safety_fund_transfer', [
    _cidBytes(actorCidNumber),
    _roleBytes(proposerRoleCode),
    citizenAccountIdBytes(institutionAccountId),
    _cc58AddressToAccountId(beneficiaryAddress, '收款地址'),
    _amount(amountFen),
    Uint8List.fromList(utf8.encode(remark)),
  ]);

  CitizenScaleVariant _optionalBytes(Uint8List? bytes) => bytes == null
      ? (variant: 'None', fields: const [])
      : (variant: 'Some', fields: [bytes]);

  /// 从链上 SafetyFundProposalActions 存储查询安全基金转账提案详情。 / Query the details of the safety fund transfer proposal from the safetyFundProposalActions store on the chain.
  Future<SafetyFundProposalInfo?> fetchSafetyFundAction(
    BigInt proposalId, {
    CitizenRuntimeContext? atRuntime,
  }) async {
    final raw = await _fetchStorage('Multisig', 'SafetyFundProposalActions', [
      proposalId,
    ], atRuntime: atRuntime);
    // SafetyFundAction: actor CID + institution_account_id + beneficiary + amount + remark + proposer。
    if (raw == null || raw.length < 1 + 32 + 32 + 16 + 1 + 32) {
      return null;
    }
    try {
      var offset = 0;
      final actorCid = _readCidNumber(raw, offset);
      if (actorCid == null) return null;
      offset = actorCid.$2;
      final institutionAccountId = Uint8List.fromList(
        raw.sublist(offset, offset + 32),
      );
      offset += 32;
      final beneficiaryBytes = raw.sublist(offset, offset + 32);
      offset += 32;
      final amountBig = CitizenScale.readUnsigned(raw, offset, 16);
      offset += 16;
      final (remarkLen, remarkLenSize) = _decodeCompact(raw, offset);
      offset += remarkLenSize;
      if (offset + remarkLen + 32 != raw.length) return null;
      final remark = utf8.decode(
        raw.sublist(offset, offset + remarkLen),
        allowMalformed: true,
      );
      offset += remarkLen;
      final proposerBytes = raw.sublist(offset, offset + 32);
      return SafetyFundProposalInfo(
        proposalId: proposalId,
        actorCidNumber: actorCid.$1,
        institutionAccountId: institutionAccountId,
        beneficiary: citizenCc58FromAccountIdBytes(network, beneficiaryBytes),
        amountFen: amountBig,
        remark: remark,
        proposer: citizenCc58FromAccountIdBytes(network, proposerBytes),
      );
    } catch (e) {
      // SCALE 解码失败必须留痕，与"确实不是安全基金提案"区分开。 / SCALE decoding failure must be marked to distinguish it from "it is indeed not a safety fund proposal".
      AppLog.d('[Multisig] 提案 $proposalId SafetyFundAction 解码失败: $e');
      return null;
    }
  }

  /// 从链上 SweepProposalActions 存储查询手续费划转提案详情。 / Transfer the details of the proposal from the SweepProposalActions storage query fee on the chain.
  Future<SweepProposalInfo?> fetchSweepAction(
    BigInt proposalId, {
    CitizenRuntimeContext? atRuntime,
  }) async {
    final raw = await _fetchStorage('Multisig', 'SweepProposalActions', [
      proposalId,
    ], atRuntime: atRuntime);
    // SweepAction: actor CID + institution_account_id + amount + proposer。
    if (raw == null || raw.length < 1 + 32 + 16 + 32) return null;
    try {
      final actorCid = _readCidNumber(raw, 0);
      if (actorCid == null) return null;
      final institutionOffset = actorCid.$2;
      if (institutionOffset + 32 + 16 + 32 != raw.length) return null;
      final institutionAccountId = Uint8List.fromList(
        raw.sublist(institutionOffset, institutionOffset + 32),
      );
      final amountBig = CitizenScale.readUnsigned(
        raw,
        institutionOffset + 32,
        16,
      );
      final proposerOffset = institutionOffset + 32 + 16;
      final proposerBytes = Uint8List.fromList(
        raw.sublist(proposerOffset, proposerOffset + 32),
      );
      return SweepProposalInfo(
        proposalId: proposalId,
        actorCidNumber: actorCid.$1,
        institutionAccountId: institutionAccountId,
        amountFen: amountBig,
        proposer: citizenCc58FromAccountIdBytes(network, proposerBytes),
      );
    } catch (e) {
      // SCALE 解码失败必须留痕，与"确实不是手续费划转提案"区分开。 / SCALE decoding failure must leave a trace to distinguish it from "it is indeed not a handling fee transfer proposal".
      AppLog.d('[Multisig] 提案 $proposalId SweepAction 解码失败: $e');
      return null;
    }
  }

  Future<CitizenRuntimeContext> _finalizedRuntime() async =>
      _getStorageRuntimeContext(await _getFinalizedHead());

  Future<Uint8List?> _fetchStorage(
    String pallet,
    String storage,
    List<Object> keys, {
    CitizenRuntimeContext? atRuntime,
  }) async {
    final runtime = atRuntime ?? await _finalizedRuntime();
    return _getStorage(
      runtime.block,
      runtime.storageKey(pallet, storage, keys),
    );
  }

  Future<Map<String, Uint8List?>> _fetchStorageBatch(
    CitizenBlockRef finalized,
    List<String> keyHexes,
  ) async {
    if (keyHexes.isEmpty) return const <String, Uint8List?>{};
    final values = await _getStorageBatch(
      finalized,
      keyHexes.map(_hexDecode).toList(growable: false),
    );
    return <String, Uint8List?>{
      for (var index = 0; index < keyHexes.length; index++)
        keyHexes[index]: values[index],
    };
  }

  Future<void> Function() _institutionPaymentRecheck(
    InstitutionPaymentCheck check, {
    String? sweepDestination,
  }) {
    final injected = _verifyInstitutionPayment;
    if (injected != null) return () => injected(check);
    final sdk = _chain;
    if (sdk == null) throw StateError('机构提案需要轻节点核验');
    CitizenBlockRef? verified;
    (BigInt, BigInt, BigInt)? reviewedFees;

    return () async {
      for (var attempt = 0; attempt < 2; attempt++) {
        final block = await sdk.getFinalizedHead();
        if (verified?.hash == block.hash && verified?.number == block.number)
          return;
        final runtime = await sdk.getRuntimeContext(block);
        if (runtime.block.hash != block.hash ||
            runtime.block.number != block.number ||
            runtime.block.finality != CitizenBlockFinality.finalized) {
          throw StateError('提案核验需要同一最终块');
        }
        final identity = await InstitutionChainService(chain: sdk)
            .requireProposalPermission(
              identity: check.identity,
              runtime: runtime,
              accountId: check.signer,
              roleCode: check.role,
              action: BusinessActionId(
                moduleTag: _moduleTag,
                actionCode: check.kind.index,
              ),
            );
        final feeAccount = await _verifyFundingAccounts(
          runtime,
          identity,
          check,
          sweepDestination,
        );
        final fee = await sdk.getFeeSnapshot(amountFen: check.amount);
        final transferFee =
            fee.feeFen + (check.remark.isEmpty ? BigInt.zero : fee.FLAT_FEE);
        final feePolicy = (
          fee.minimumSelfPayFen,
          fee.existentialDepositFen,
          transferFee,
        );
        if (reviewedFees != null && reviewedFees != feePolicy) {
          throw StateError('提案费用已变化，请重新确认');
        }

        final ids = {check.fundingAccount, feeAccount}.toList();
        final subject = ProposalQueryService.institutionCidSubjectKey(
          identity.cidNumber,
        );
        final keys = [
          runtime.storageKey('VotingEngine', 'ActiveProposalsBySubject', [
            (scale: subject),
          ]),
          for (final id in ids)
            runtime.storageKey('System', 'Account', [
              citizenAccountIdBytes(id),
            ]),
        ];
        final rows = await sdk.getStorageBatch(block, keys);
        if (rows.length != keys.length) throw StateError('提案预检数据不完整');
        final active = rows.first == null
            ? const <BigInt>[]
            : ProposalQueryService.decodeActiveProposalIds(rows.first!);
        if (active == null ||
            active.length >=
                ProposalQueryService.maxActiveProposalsPerSubject) {
          throw StateError('该机构的活跃提案已达上限或无法核验');
        }
        final balances = {
          for (var index = 0; index < ids.length; index++)
            ids[index]: _provedFreeBalance(runtime, rows[index + 1]),
        };
        if (check.amount <= BigInt.zero) throw StateError('提案金额必须大于零');
        final requiredFee =
            fee.minimumSelfPayFen +
            transferFee +
            (check.fundingAccount == feeAccount ? check.amount : BigInt.zero);
        if (balances[feeAccount]! < requiredFee) {
          throw StateError('机构费用账户余额不足');
        }
        if (check.fundingAccount != feeAccount &&
            balances[check.fundingAccount]! <
                check.amount + fee.existentialDepositFen) {
          throw StateError('机构资金账户余额不足');
        }
        final latest = await sdk.getFinalizedHead();
        if (latest.hash != block.hash || latest.number != block.number)
          continue;
        verified = block;
        reviewedFees ??= feePolicy;
        return;
      }
      throw StateError('最终块已更新，请重新确认提案');
    };
  }

  Future<String> _verifyFundingAccounts(
    CitizenRuntimeContext runtime,
    InstitutionIdentity identity,
    InstitutionPaymentCheck check,
    String? sweepDestination,
  ) async {
    final cid = Uint8List.fromList(utf8.encode(identity.cidNumber));
    Future<String> lookup(String name) async {
      final raw = await _getStorage(
        runtime.block,
        runtime.storageKey(identity.pallet, 'InstitutionAccounts', [
          cid,
          Uint8List.fromList(utf8.encode(name)),
        ]),
      );
      if (raw == null || raw.length < 32) throw StateError('机构账户已不存在');
      runtime.decodeStorage(identity.pallet, 'InstitutionAccounts', raw);
      return citizenAccountIdFromBytes(raw.sublist(0, 32));
    }

    Future<String> registeredName(String id) async {
      final pallets = [
        identity.pallet,
        identity.kind == 0 ? 'PrivateEntity' : 'PublicEntity',
      ];
      final values = await _getStorageBatch(runtime.block, [
        for (final pallet in pallets)
          runtime.storageKey(pallet, 'AccountRegisteredCid', [
            citizenAccountIdBytes(id),
          ]),
      ]);
      if (values.length != 2 || values[0] == null || values[1] != null) {
        throw StateError('机构账户登记不存在或冲突');
      }
      final raw = values[0]!;
      final (cidSize, cidOffset) = CitizenScale.readCompact(raw, 0);
      final cidEnd = cidOffset + cidSize;
      if (cidEnd >= raw.length ||
          utf8.decode(raw.sublist(cidOffset, cidEnd)) != identity.cidNumber) {
        throw StateError('转出账户不属于该机构');
      }
      final (nameSize, nameOffset) = CitizenScale.readCompact(raw, cidEnd);
      if (nameSize == 0 || nameOffset + nameSize != raw.length) {
        throw StateError('机构账户登记格式无效');
      }
      return utf8.decode(raw.sublist(nameOffset));
    }

    final feeAccount = await lookup(kReservedNameFee);
    if ((check.expectedFeeAccount != null &&
            check.expectedFeeAccount != feeAccount) ||
        await registeredName(feeAccount) != kReservedNameFee) {
      throw StateError('机构费用账户已变化，请重新确认');
    }
    switch (check.kind) {
      case InstitutionPaymentKind.transfer:
        if (await lookup(await registeredName(check.fundingAccount)) !=
            check.fundingAccount) {
          throw StateError('机构转出账户已变化，请重新确认');
        }
      case InstitutionPaymentKind.safetyFund:
        final fixed = findInstitutionByCidNumber(identity.cidNumber);
        if (identity.orgCode != 'NRC' ||
            fixed?.accounts.safetyFundAccountId != check.fundingAccount) {
          throw StateError('安全基金账户与机构不一致');
        }
      case InstitutionPaymentKind.sweep:
        if (sweepDestination == null ||
            check.fundingAccount != feeAccount ||
            sweepDestination == feeAccount ||
            await lookup(kReservedNameMain) != sweepDestination ||
            await registeredName(sweepDestination) != kReservedNameMain) {
          throw StateError('划转账户已变化，请重新确认');
        }
    }
    return feeAccount;
  }

  static BigInt _provedFreeBalance(
    CitizenRuntimeContext runtime,
    Uint8List? raw,
  ) {
    if (raw == null) return BigInt.zero;
    final parsed = runtime.decodeStorage('System', 'Account', raw);
    final data = parsed is Map ? parsed['data'] : null;
    final free = data is Map ? BigInt.tryParse(data['free'].toString()) : null;
    if (free == null || free.isNegative) throw StateError('账户余额证明无法解码');
    return free;
  }

  Future<({String txHash, int usedNonce, CitizenExecution execution})>
  _executeFinalized({
    required Uint8List callData,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
    Future<void> Function()? recheck,
    bool Function()? isDraftCurrent,
  }) async {
    if (signerPublicKey.length != 32) throw ArgumentError('签名公钥必须为32字节');
    void requireCurrentDraft() {
      if (isDraftCurrent?.call() == false) throw StateError('提案内容或钱包已变化，请重新确认');
    }

    requireCurrentDraft();
    final prepared = await _prepareTransaction(signerPublicKey, callData);
    if (recheck != null || isDraftCurrent != null) {
      try {
        if (recheck != null) await recheck();
        requireCurrentDraft();
      } catch (_) {
        try {
          await _releasePreparation?.call(prepared.preparationId);
        } on Object {
          // 保留预检错误，准备资源回收失败不允许继续签名。
        }
        rethrow;
      }
    }
    final started = await _executePreparedTransaction(prepared.preparationId);
    final completed = await completeCitizenTransaction(
      started,
      requestResponse: externalSigning,
      consumeResponse: (executionId, response) async {
        if (recheck != null) await recheck();
        requireCurrentDraft();
        return _consumePreparedTransactionQrResponse(executionId, response);
      },
      cancelExecution: _cancelPreparedTransactionExecution,
    );
    if (completed == null) throw StateError('多签提案交易签名已取消');
    if (completed.resolution != CitizenTransactionResolution.finalizedSuccess ||
        completed.execution == null ||
        completed.execution!.status != CitizenExecutionStatus.success ||
        completed.execution!.block.finality != CitizenBlockFinality.finalized) {
      throw StateError(completed.poolRejectionReason ?? '多签提案交易执行失败');
    }
    return (
      txHash: '0x${_hexEncode(completed.transactionHash)}',
      usedNonce: prepared.nonce.toInt(),
      execution: completed.execution!,
    );
  }

  Future<BigInt> _confirmTransferProposedEvent({
    required CitizenExecution execution,
    required String orgCode,
    required String? actorCidNumber,
    required Uint8List proposerPublicKey,
    required Uint8List fromPublicKey,
    required Uint8List beneficiaryPublicKey,
    required BigInt amountFen,
    required String remark,
  }) {
    return _confirmProposalEvent(
      execution: execution,
      eventLabel: 'TransferProposed',
      matches: (event) {
        final fields = event.fields as Map<String, Object?>;
        return InstitutionCodeLabel.codeToString(
                  event.fieldBytes('institution_code'),
                ) ==
                orgCode &&
            ProposalQueryService.eventOptionalText(
              fields['actor_cid_number'],
              actorCidNumber,
            ) &&
            listEquals(
              event.fieldBytes('proposer_account_id'),
              proposerPublicKey,
            ) &&
            listEquals(event.fieldBytes('funding_account_id'), fromPublicKey) &&
            listEquals(
              event.fieldBytes('beneficiary_account_id'),
              beneficiaryPublicKey,
            ) &&
            event.fieldUnsigned('amount') == amountFen &&
            utf8.decode(event.fieldBytes('remark')) == remark;
      },
    );
  }

  /// 以真实metadata逐条解码完整事件，只承认当前SDK执行索引所属的唯一事件。 / Decode complete events one by one with real metadata, and only recognize the only event to which the current SDK execution index belongs.
  Future<BigInt> _confirmProposalEvent({
    required CitizenExecution execution,
    required String eventLabel,
    required bool Function(CitizenSystemEvent) matches,
  }) async {
    final events = await _proposalQuery.fetchExecutionEvents(execution);
    final found = events
        .where(
          (event) => event.pallet == 'Multisig' && event.name == eventLabel,
        )
        .toList();
    if (found.length != 1 || !matches(found.single)) {
      throw StateError('执行块缺少唯一且业务字段匹配的MultisigTransfer.$eventLabel事件');
    }
    final id = found.single.fieldUnsigned('proposal_id');
    if (id.isNegative || id.bitLength > 128) {
      throw const FormatException('提案事件ID无效');
    }
    return id;
  }

  Uint8List _cidBytes(String cidNumber) {
    final bytes = utf8.encode(cidNumber);
    if (bytes.isEmpty || bytes.length > 32) {
      throw ArgumentError('actor_cid_number 必须为 1..32 字节');
    }
    return Uint8List.fromList(bytes);
  }

  String _requireProposerRoleCode(String? proposerRoleCode) {
    final value = proposerRoleCode?.trim() ?? '';
    final bytes = utf8.encode(value);
    if (bytes.isEmpty || bytes.length > 64) {
      throw ArgumentError('proposer_role_code 必须为 1..64 字节');
    }
    return value;
  }

  Uint8List _roleBytes(String? value) =>
      Uint8List.fromList(utf8.encode(_requireProposerRoleCode(value)));

  BigInt _amount(BigInt value) {
    if (value.isNegative || value.bitLength > 128) {
      throw const FormatException('金额超出范围');
    }
    return value;
  }

  static String _hexEncode(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Uint8List _hexDecode(String hex) {
    final h = hex.startsWith('0x') ? hex.substring(2) : hex;
    final result = Uint8List(h.length ~/ 2);
    for (var i = 0; i < result.length; i++) {
      result[i] = int.parse(h.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return result;
  }

  Uint8List _parseAccountId(String accountId, String fieldName) {
    try {
      return citizenAccountIdBytes(accountId);
    } on FormatException {
      throw FormatException('$fieldName必须是规范 AccountId');
    }
  }

  Uint8List _cc58AddressToAccountId(String address, String fieldName) {
    try {
      return citizenAccountIdBytesFromCc58(network, address);
    } catch (_) {
      throw FormatException('$fieldName必须是CC58地址');
    }
  }
}
