// 原升级业务服务。 / Original upgrade business service.

import 'dart:convert';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/foundation.dart';
import 'package:citizen_citizen/proposal/data.dart'
    show ProposalMeta, RuntimeUpgradeProposalInfo;
import 'package:citizen_citizen/proposal/service.dart'
    show ProposalQueryService;
import 'package:citizen_citizen/institution/codec.dart'
    show InstitutionRoleStorageCodec;

// 读取运行时升级提案摘要，协调已有详情页联合投票。 / Read the summary of the runtime upgrade proposal and coordinate the joint voting on the existing details page.

/// 协议升级提案链上交互服务。 / Protocol upgrade proposal on-chain interactive service.
///
/// 负责协议升级提案详情查询，并保留现有详情页投票提交能力。 / Responsible for the detailed inquiry of the agreement escalation proposal, and retain the ability to vote and submit on the existing details page.
class RuntimeUpgradeService {
  final CitizenNetwork? _network;
  CitizenNetwork get network => _network ?? (throw StateError("未提供所属网络"));
  RuntimeUpgradeService({
    CitizenSdk? chain,
    CitizenNetwork? network,
    CitizenSdk? transactions,
    CitizenCallBuilder? buildCall,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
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
       _buildCall =
           buildCall ??
           transactions?.buildCall ??
           chain?.buildCall ??
           ((pallet, method, fields) => throw StateError('未配置buildCall')),
       _proposalQuery = ProposalQueryService(
         chain: chain,
         getSystemEvents: getSystemEvents,
         getRuntimeContext: getRuntimeContext,
         getStorageRuntimeContext: getStorageRuntimeContext,
         getFinalizedHead: getFinalizedHead,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
       ),
       _getStorageRuntimeContext =
           getStorageRuntimeContext ??
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((block) => throw StateError('未配置getRuntimeContext')),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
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
  final CitizenCallBuilder _buildCall;
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getStorageRuntimeContext;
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

  final ProposalQueryService _proposalQuery;

  // ──── 常量 ──── / ──── Constant ────

  /// runtime-upgrade 写入 VotingEngine::ProposalData 的业务前缀。 / Runtime-upgrade writes the business prefix of VotingEngine::ProposalData.
  static const _moduleTag = [0x72, 0x74, 0x2d, 0x75, 0x70, 0x67]; // rt-upg

  // ──── Extrinsic 提交 ──── / ──── Extrinsic Submission ────

  /// 提交机构岗位有效选民的联合投票。 / Submit the joint vote of valid voters in the position of the institution.
  ///
  /// 联合投票必须等待 finalized，并核对同一交易的完整 runtime 投票事件。 / The joint vote must wait for finalized and check the complete runtime voting event of the same transaction.
  /// tx_hash 只代表交易提交，不能代表投票已经生效。 / tx_hash only represents the transaction submission, and cannot represent that the vote has taken effect.
  Future<({String txHash, int usedNonce, String blockHash})> submitJointVote({
    required BigInt proposalId,
    required String actorCidNumber,
    required String voterRoleCode,
    required bool approve,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    if (signerPublicKey.length != 32) throw ArgumentError('签名公钥必须为32字节');
    final callData = await _buildJointVoteCall(
      proposalId: proposalId,
      actorCidNumber: actorCidNumber,
      voterRoleCode: voterRoleCode,
      approve: approve,
    );
    final result = await _executeFinalized(
      callData: callData,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
    );
    await _confirmRuntimeJointVote(
      proposalId: proposalId,
      actorCidNumber: actorCidNumber,
      voterRoleCode: voterRoleCode,
      approve: approve,
      signerPublicKey: signerPublicKey,
      execution: result.execution,
    );
    return (
      txHash: result.txHash,
      usedNonce: result.usedNonce,
      blockHash: result.execution.block.hash,
    );
  }

  // ──── 链上查询 ──── / ──── On-chain query ────

  /// 查询协议升级提案详情。返回 null 表示不存在。 / Check the details of the agreement upgrade proposal. Returning null means that it does not exist.
  ///
  /// ProposalData 是 `BoundedVec<u8>`，SCALE 编码为 Compact 长度前缀 + 原始字节。 / ProposalData is `BoundedVec<u8>`, and SCALE is encoded as Compact length prefix + original byte.
  /// 原始字节布局： / Original byte layout:
  ///   actor_cid_number: CidNumber + proposer: AccountId32(32)
  ///   + reason: `Vec<u8>`(Compact len + bytes)
  ///   + code_hash: [u8;32] + expected_pow_params_hash: [u8;32]
  ///   + PowDifficultyParams 固定字段。真实状态只读取 VotingEngine::Proposals.status。 / plus the fixed fields of PowDifficultyParams. Read the actual status only from VotingEngine::Proposals.status.
  Future<RuntimeUpgradeProposalInfo?> fetchRuntimeUpgradeProposal(
    BigInt proposalId,
  ) async {
    final raw = await _readStorage('VotingEngine', 'ProposalData', [
      proposalId,
    ]);
    if (raw == null || raw.isEmpty) return null;
    return decodeRuntimeUpgradeStorageValue(proposalId, raw);
  }

  /// 解码 `ProposalData` 的原始 storage value（带 Compact 长度前缀）。 / Decode the original storage value of `ProposalData` (with Compact length prefix).
  ///
  /// 分页列表会批量读取 ProposalData，随后在内存里按提案类型解码； / The paging list will read ProposalData in batches, and then decode it in memory by proposal type;
  /// 这里提供公共入口，避免不同页面各自复制一套 runtime 提案解码逻辑。 / A public entrance is provided here to avoid different pages copying a set of runtime proposal decoding logic.
  RuntimeUpgradeProposalInfo? decodeRuntimeUpgradeStorageValue(
    BigInt proposalId,
    Uint8List raw,
  ) {
    try {
      int offset = 0;
      final (vecLen, lenBytes) = _decodeCompact(raw, offset);
      offset += lenBytes;
      if (offset + vecLen != raw.length) return null;
      final data = raw.sublist(offset, offset + vecLen);
      return _decodeRuntimeUpgradeAction(proposalId, data);
    } catch (_) {
      return null;
    }
  }

  /// 查询联合投票计数（JointTallies）。 / Check the count of joint voting (JointTallies).
  ///
  /// 存储值为VoteCountU32，包含yes和no两个u32字段，共8字节。 / Value: VoteCountU32 { yes: u32, no: u32 } = 8 bytes。
  Future<({int yes, int no})> fetchJointTally(BigInt proposalId) async {
    final data = await _readStorage('JointVote', 'JointTallies', [proposalId]);
    if (data == null || data.length != 8) return (yes: 0, no: 0);
    // VoteCountU32按小端序编码yes和no两个u32字段，各4字节。 / VoteCountU32: { yes: u32, no: u32 } — 4+4 bytes little-endian
    final yes = _decodeU32(data, 0);
    final no = _decodeU32(data, 4);
    return (yes: yes, no: no);
  }

  /// 查询联合投票中某机构的投票记录。 / Check the voting records of an institution in the joint voting.
  ///
  /// 双 map：blake2_128_concat(u64_le) + blake2_128_concat(CidNumber)。 / Double map: blake2_128_concat(u64_le) + blake2_128_concat(CidNumber).
  /// Value: `Option<bool>` — null=未投票，true=赞成，false=反对。 / Value: `Option<bool>` — null=no vote, true=yes, false=no.
  Future<bool?> fetchJointVoteByInstitution(
    BigInt proposalId,
    String actorCidNumber,
  ) async {
    final data = await _readStorage('JointVote', 'JointVotesByInstitution', [
      proposalId,
      _cidBytes(actorCidNumber),
    ]);
    return _decodeBoolVote(data);
  }

  /// 查询某机构在联合投票阶段的岗位选民票数统计。 / Check the statistics of the voter votes of a certain institution in the joint voting stage.
  Future<({int yes, int no})> fetchJointInstitutionTally(
    BigInt proposalId,
    String actorCidNumber,
  ) async {
    final data = await _readStorage('JointVote', 'JointInstitutionTallies', [
      proposalId,
      _cidBytes(actorCidNumber),
    ]);
    if (data == null || data.length != 8) return (yes: 0, no: 0);
    return (yes: _decodeU32(data, 0), no: _decodeU32(data, 4));
  }

  /// 查询某岗位快照选民在某机构联合投票中的投票记录。 / Query the voting record of a post snapshot voter in a joint vote of an institution.
  Future<bool?> fetchJointTicketVote(
    BigInt proposalId,
    String actorCidNumber,
    String voterRoleCode,
    String personCid, {
    CitizenBlockRef? block,
  }) async {
    final runtime = await _finalizedRuntime(block);
    final key = _jointTicketVoteKey(
      runtime,
      proposalId,
      actorCidNumber,
      voterRoleCode,
      personCid,
    );
    if (key == null) return null;
    final data = await _getStorage(runtime.block, key);
    return _decodeBoolVote(data);
  }

  /// 批量查询联合投票岗位选民记录。 / Check the voter records of joint voting positions in bulk.
  ///
  /// 协议升级详情页必须批量读取稳定 storage `JointVotesByTicket`，不能逐个 / The protocol upgrade details page must read the stable storage `JointVotesByTicket` in batches, and cannot be read one by one.
  /// 岗位选民发起 RPC；storage 旧名不构成管理员授权语义。 / The voters of the position initiate RPC; the old name of storage does not constitute the semantics of administrator authorization.
  Future<Map<String, bool?>> fetchJointTicketVotesBatch(
    BigInt proposalId,
    String actorCidNumber,
    String voterRoleCode,
    Iterable<String> personCids,
  ) async {
    if (personCids.isEmpty) return const {};
    final runtime = await _finalizedRuntime();
    final keyByPersonCid = <String, String>{};
    for (final personCid in personCids) {
      final normalizedPersonCid = _requirePersonCid(personCid);
      final key = _jointTicketVoteKey(
        runtime,
        proposalId,
        actorCidNumber,
        voterRoleCode,
        normalizedPersonCid,
      );
      if (key == null) continue;
      keyByPersonCid[normalizedPersonCid] = _hexEncode(key);
    }
    if (keyByPersonCid.isEmpty) return const {};
    final values = await _fetchStorageBatchChunked(
      runtime.block,
      keyByPersonCid.values,
    );
    return {
      for (final entry in keyByPersonCid.entries)
        entry.key: _decodeBoolVote(values[entry.value]),
    };
  }

  /// 跨提案批量查询联合投票：输入 `{proposal_id: (机构 CID, [account_id])}`， / Cross-proposal bulk query joint voting: enter `{proposal_id: (institution CID, [account_id])}`,
  /// 一次链查返回 `{proposal_id: {account_id: vote?}}`。 / A chain check returns `{proposal_id: {account_id: vote?}} `.
  ///
  /// (批量读取与快照):与内部投票同理,广场上多个联合投票提案合并成单次 / (Batch reading and snapshot): As with internal voting, multiple joint voting proposals in the square are merged into a single
  /// 分块读取,避免每提案一次 RPC。 / Read in blocks to avoid RPC once per proposal.
  Future<Map<BigInt, Map<String, bool?>>> fetchJointTicketVotesForProposals(
    Map<
      BigInt,
      ({String actorCidNumber, String voterRoleCode, List<String> personCids})
    >
    byProposal,
  ) async {
    if (byProposal.values.every((item) => item.personCids.isEmpty)) {
      return const {};
    }
    final runtime = await _finalizedRuntime();
    final keyToCoord = <String, ({BigInt pid, String personCid})>{};
    for (final entry in byProposal.entries) {
      for (final personCid in entry.value.personCids) {
        final normalizedPersonCid = _requirePersonCid(personCid);
        final key = _jointTicketVoteKey(
          runtime,
          entry.key,
          entry.value.actorCidNumber,
          entry.value.voterRoleCode,
          normalizedPersonCid,
        );
        if (key == null) continue;
        keyToCoord[_hexEncode(key)] = (
          pid: entry.key,
          personCid: normalizedPersonCid,
        );
      }
    }
    if (keyToCoord.isEmpty) return const {};
    final values = await _fetchStorageBatchChunked(
      runtime.block,
      keyToCoord.keys,
    );
    final result = <BigInt, Map<String, bool?>>{};
    keyToCoord.forEach((key, coord) {
      (result[coord.pid] ??= <String, bool?>{})[coord.personCid] =
          _decodeBoolVote(values[key]);
    });
    return result;
  }

  Uint8List? _jointTicketVoteKey(
    CitizenRuntimeContext runtime,
    BigInt proposalId,
    String actorCidNumber,
    String voterRoleCode,
    String personCid,
  ) {
    _requirePersonCid(personCid);
    return runtime.storageKey('JointVote', 'JointVotesByTicket', [
      proposalId,
      [
        [_cidBytes(actorCidNumber), _roleBytes(voterRoleCode)],
        _cidBytes(personCid),
      ],
    ]);
  }

  static String _requirePersonCid(String cid) {
    if (!InstitutionRoleStorageCodec.isPersonCid(cid)) {
      throw const FormatException('联合投票票据必须使用人员CID');
    }
    return cid;
  }

  bool? _decodeBoolVote(Uint8List? data) {
    if (data == null) return null;
    if (data.length != 1 || (data[0] != 0 && data[0] != 1)) {
      throw const FormatException('JointVote 投票记录必须是严格的 SCALE bool');
    }
    return data[0] == 1;
  }

  /// 查询联合公投计数（ReferendumTallies）。 / Query the count of the joint referendum (ReferendumTallies).
  ///
  /// 存储值为VoteCountU64，包含yes和no两个u64字段，共16字节。 / Value: VoteCountU64 { yes: u64, no: u64 } = 16 bytes。
  Future<({int yes, int no})> fetchReferendumTally(BigInt proposalId) async {
    final data = await _readStorage('JointVote', 'ReferendumTallies', [
      proposalId,
    ]);
    if (data == null || data.length != 16) return (yes: 0, no: 0);
    // VoteCountU64按小端序编码yes和no两个u64字段，各8字节。 / VoteCountU64: { yes: u64, no: u64 } — 8+8 bytes little-endian
    final yes = _decodeU64(data.sublist(0, 8));
    final no = _decodeU64(data.sublist(8, 16));
    return (yes: yes, no: no);
  }

  /// 查询提案完整元数据（status + institution bytes）。 / Query the complete metadata of the proposal (status + institution bytes).
  /// 返回 null 表示提案不存在。 / Returning null means that the proposal does not exist.
  Future<ProposalMeta?> fetchProposalMeta(BigInt proposalId) async {
    return _proposalQuery.fetchProposalMeta(proposalId);
  }

  /// 查询 NextProposalId（投票引擎全局递增 ID）。 / Query NextProposalId (voting engine global incremental ID).
  Future<BigInt> fetchNextProposalId() {
    return _proposalQuery.fetchNextProposalId();
  }

  // ──── 内部：解码 ──── / ──── Internal: Decoding ────

  /// 解码协议升级提案摘要 SCALE 数据。 / Decode the summary SCALE data of the protocol upgrade proposal.
  RuntimeUpgradeProposalInfo? _decodeRuntimeUpgradeAction(
    BigInt proposalId,
    Uint8List data,
  ) {
    try {
      if (!_startsWith(data, _moduleTag)) return null;
      var offset = _moduleTag.length;

      final actorCid = _decodeCidNumber(data, offset);
      final actorCidNumber = actorCid.$1;
      offset = actorCid.$2;

      // 提案人字段proposer：32字节AccountId32。 / proposer: AccountId32 (32 bytes)
      if (offset + 32 > data.length) return null;
      final proposerBytes = data.sublist(offset, offset + 32);
      offset += 32;

      // 原因字段reason：Vec<u8>，编码为Compact长度前缀加字节。 / reason: Vec<u8> (Compact length + bytes)
      final (reasonLen, reasonLenSize) = _decodeCompact(data, offset);
      offset += reasonLenSize;
      if (offset + reasonLen > data.length) return null;
      final reasonBytes = data.sublist(offset, offset + reasonLen);
      final reason = utf8.decode(reasonBytes, allowMalformed: false);
      offset += reasonLen;

      // code_hash: [u8; 32]
      if (offset + 32 > data.length) return null;
      final codeHashBytes = data.sublist(offset, offset + 32);
      offset += 32;

      if (offset + 32 + 34 > data.length) return null;
      final expectedPowParamsHashBytes = data.sublist(offset, offset + 32);
      offset += 32;
      final paramsVersion = _decodeU32(data, offset);
      offset += 4;
      final algorithmVersion = data[offset] | (data[offset + 1] << 8);
      offset += 2;
      final targetBlockTimeMs = _decodeU64(data.sublist(offset, offset + 8));
      offset += 8;
      final adjustmentInterval = _decodeU32(data, offset);
      offset += 4;
      final maxAdjustUpFactor = _decodeU64(data.sublist(offset, offset + 8));
      offset += 8;
      final maxAdjustDownDivisor = _decodeU64(data.sublist(offset, offset + 8));
      offset += 8;

      // 协议升级摘要不保存业务状态，避免与投票引擎终态脱节。 / The protocol upgrade summary does not save the business status to avoid disconnecting from the final state of the voting engine.
      if (offset != data.length) return null;

      final proposerCc58 = citizenCc58FromAccountIdBytes(
        network,
        proposerBytes,
      );
      final codeHashHex = _hexEncode(Uint8List.fromList(codeHashBytes));

      return RuntimeUpgradeProposalInfo(
        proposalId: proposalId,
        actorCidNumber: actorCidNumber,
        proposer: proposerCc58,
        reason: reason,
        codeHashHex: codeHashHex,
        expectedPowParamsHashHex: _hexEncode(
          Uint8List.fromList(expectedPowParamsHashBytes),
        ),
        paramsVersion: paramsVersion,
        algorithmVersion: algorithmVersion,
        targetBlockTimeMs: targetBlockTimeMs,
        adjustmentInterval: adjustmentInterval,
        maxAdjustUpFactor: maxAdjustUpFactor,
        maxAdjustDownDivisor: maxAdjustDownDivisor,
      );
    } catch (_) {
      return null;
    }
  }

  bool _startsWith(Uint8List data, List<int> prefix) {
    if (data.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) return false;
    }
    return true;
  }

  // ──── 内部：extrinsic 编码 ──── / ──── Internal: extrinsic coding ────

  Future<Uint8List> _buildJointVoteCall({
    required BigInt proposalId,
    required String actorCidNumber,
    required String voterRoleCode,
    required bool approve,
  }) {
    if (proposalId.isNegative) throw ArgumentError('proposal_id不得为负');
    return _buildCall('JointVote', 'cast_role_vote', [
      proposalId,
      _cidBytes(actorCidNumber),
      _roleBytes(voterRoleCode),
      approve,
    ]);
  }

  /// 签名、提交并等待交易最终执行成功。 / Sign, submit and wait for the transaction to be executed successfully.
  ///
  /// 返回交易哈希、runtime nonce 和最终执行块哈希。 / Return transaction hash, runtime nonce and final execution block hash.
  Future<({String txHash, int usedNonce, CitizenExecution execution})>
  _executeFinalized({
    required Uint8List callData,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final prepared = await _prepareTransaction(signerPublicKey, callData);
    final started = await _executePreparedTransaction(prepared.preparationId);
    final completed = await completeCitizenTransaction(
      started,
      requestResponse: externalSigning,
      consumeResponse: _consumePreparedTransactionQrResponse,
      cancelExecution: _cancelPreparedTransactionExecution,
    );
    if (completed == null) throw StateError('联合投票签名已取消');
    if (completed.resolution != CitizenTransactionResolution.finalizedSuccess ||
        completed.execution == null ||
        completed.execution!.status != CitizenExecutionStatus.success ||
        completed.execution!.block.finality != CitizenBlockFinality.finalized) {
      throw StateError(completed.poolRejectionReason ?? '联合投票交易执行失败');
    }
    return (
      txHash: '0x${_hexEncode(completed.transactionHash)}',
      usedNonce: prepared.nonce.toInt(),
      execution: completed.execution!,
    );
  }

  /// who 为当前签名账户；换绑后不能据此猜测历史票据的 canonical storage 键。 / Who is the current signature account; after changing the binding, the canonical storage key of the historical bill cannot be guessed from this.
  Future<void> _confirmRuntimeJointVote({
    required BigInt proposalId,
    required String actorCidNumber,
    required String voterRoleCode,
    required bool approve,
    required Uint8List signerPublicKey,
    required CitizenExecution execution,
  }) async {
    final events = await _proposalQuery.fetchExecutionEvents(execution);
    final matches = events
        .where(
          (event) =>
              event.pallet == 'JointVote' &&
              event.name == 'JointInstitutionTicketVoteCast',
        )
        .toList();
    if (matches.length != 1) throw StateError('执行块缺少唯一的本次联合投票事件');
    final event = matches.single;
    final fields = event.fields as Map<String, Object?>;
    if (event.fieldUnsigned('proposal_id') != proposalId ||
        fields['approve'] != approve ||
        _hexEncode(event.fieldBytes('who')) != _hexEncode(signerPublicKey) ||
        utf8.decode(event.fieldBytes('cid_number')) != actorCidNumber ||
        utf8.decode(event.fieldBytes('voter_role_code')) != voterRoleCode) {
      throw StateError('联合投票事件与本次提案、机构、签署人、岗位或方向不一致');
    }
  }

  Future<CitizenRuntimeContext> _finalizedRuntime([
    CitizenBlockRef? block,
  ]) async {
    final finalized = block ?? await _getFinalizedHead();
    if (finalized.finality != CitizenBlockFinality.finalized) {
      throw StateError('联合投票查询需要finalized块');
    }
    return _getStorageRuntimeContext(finalized);
  }

  Future<Uint8List?> _readStorage(
    String pallet,
    String storage,
    List<Object> keys,
  ) async {
    final runtime = await _finalizedRuntime();
    return _getStorage(
      runtime.block,
      runtime.storageKey(pallet, storage, keys),
    );
  }

  Future<Map<String, Uint8List?>> _fetchStorageBatchChunked(
    CitizenBlockRef finalized,
    Iterable<String> keyHexes, {
    int chunkSize = 100,
  }) async {
    final keys = keyHexes.toSet().toList(growable: false);
    if (keys.isEmpty) return const <String, Uint8List?>{};
    final result = <String, Uint8List?>{};
    for (var offset = 0; offset < keys.length; offset += chunkSize) {
      final end = (offset + chunkSize).clamp(0, keys.length);
      final chunk = keys.sublist(offset, end);
      final values = await _getStorageBatch(
        finalized,
        chunk
            .map((key) => Uint8List.fromList(_hexDecode(key)))
            .toList(growable: false),
      );
      for (var index = 0; index < chunk.length; index++) {
        result[chunk[index]] = values[index];
      }
    }
    return result;
  }

  int _decodeU64(Uint8List data) =>
      CitizenScale.readUnsigned(data, 0, 8).toInt();

  int _decodeU32(Uint8List data, int offset) =>
      CitizenScale.readUnsigned(data, offset, 4).toInt();

  (String, int) _decodeCidNumber(Uint8List data, int offset) {
    final (length, lengthSize) = _decodeCompact(data, offset);
    final start = offset + lengthSize;
    final end = start + length;
    if (length == 0 || length > 32 || end > data.length) {
      throw const FormatException('CidNumber SCALE 编码无效');
    }
    return (utf8.decode(data.sublist(start, end), allowMalformed: false), end);
  }

  Uint8List _cidBytes(String cidNumber) {
    final cidBytes = utf8.encode(cidNumber.trim());
    if (cidBytes.isEmpty || cidBytes.length > 32) {
      throw ArgumentError('机构 CID 的 UTF-8 长度必须为 1..32 字节');
    }
    return Uint8List.fromList(cidBytes);
  }

  Uint8List _roleBytes(String voterRoleCode) {
    final roleBytes = utf8.encode(voterRoleCode.trim());
    if (roleBytes.isEmpty || roleBytes.length > 64) {
      throw ArgumentError('岗位码的 UTF-8 长度必须为 1..64 字节');
    }
    return Uint8List.fromList(roleBytes);
  }

  (int, int) _decodeCompact(Uint8List data, int offset) =>
      CitizenScale.readCompact(data, offset);

  static String _hexEncode(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static List<int> _hexDecode(String hex) {
    final clean = _normalizeHex(hex);
    final out = <int>[];
    for (var i = 0; i + 1 < clean.length; i += 2) {
      out.add(int.parse(clean.substring(i, i + 2), radix: 16));
    }
    return out;
  }

  static String _normalizeHex(String hex) {
    final clean = hex.startsWith('0x') ? hex.substring(2) : hex;
    return clean.toLowerCase();
  }
}
