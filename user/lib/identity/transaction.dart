// 构造及执行身份占号和换绑的链上交易。 / Construct and execute the on-chain transactions of identity account and re-binding.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_chain/service.dart' show CitizenIdentityChainReader;
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;

enum IdentityWalletCall {
  register('self_occupy_cid'),
  bindBackups('bind_backups'),
  selfRebind('self_rebind_cid_account_id'),
  dualRebind('dual_rebind_cid_account_id');

  const IdentityWalletCall(this.method);

  final String method;
}

// 读取准确最终绑定上下文，执行匿名CID自助占号及换绑交易。 / Read the accurate final binding context and execute anonymous CID self-service number occupation and rebinding transactions.

/// 匿名 CID 自助换绑在同一 finalized 区块读取出的绑定版本上下文。 / Anonymous CID self-service binding binds the binding version context read by the same finalized block.
class SelfRebindAuthorizationContext {
  const SelfRebindAuthorizationContext({
    required this.genesisHash,
    required this.currentAccountId,
    required this.expectedBindingRevision,
    this.backups = const [],
    this.expiresAt,
    this.runtime,
  });

  final Uint8List genesisHash;
  final String currentAccountId;
  final BigInt expectedBindingRevision;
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
///   (自签即证新账户受控),另附当前账户对创世、当前绑定、绑定修订号的域分离授权签名。 / (Self-signing proves that the new account is controlled), and the domain separation authorization signature of the current account for the creation, current binding and binding revision number is attached.
///
/// SCALE 布局逐字节镜像 citizenchain `runtime/misc/identity/src/lib.rs`; / The SCALE layout exactly mirrors citizenchain runtime/misc/identity/src/lib.rs;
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
       _getBestHead = getBestHead ?? chain?.getBestHead ??
           (() => throw StateError('未配置getBestHead')),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getGenesisHash =
           getGenesisHash ??
           chain?.getGenesisHash ??
           (() => throw StateError('未配置getGenesisHash')),
       _getRuntimeContext = getRuntimeContext ?? chain?.getRuntimeContext ??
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
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef) _getRuntimeContext;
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
    // finalized inclusion 不等于 Dispatch Success；只有目标绑定和首次 revision 均已落链， / Finalized inclusion is not equal to Dispatch Success; only the target binding and the first revision have been linked.
    // 上层才可广播身份变化或继续本地凭证初始化。 / Only the upper layer can broadcast identity changes or continue to initialize local credentials.
    await verifyFinalizedBindingState(
      cidNumber: cidNumber,
      expectedAccountId: accountId,
      expectedBackups: backups,
      expectedBindingRevision: BigInt.one,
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
  /// 先在同一 finalized 区块读取当前绑定账户与`BindingRevisionByCid`， / First, read the current binding account and `BindingRevisionByCid` in the same finalized block,
  /// 并读取 block 0 创世哈希；只有读出的链上账户仍等于 [currentAccountId] 才签名。当前 / And read the block 0 creation hash; only the read-out on-chain account is still equal to [currentAccountId] to sign. Be confronted with
  /// 账户签 `SelfRebindAuthorization`，新账户作为 origin 自签提交。创世、原/新账户与绑定版本 / The account signs `SelfRebindAuthorization`, and the new account is self-signed and submitted as origin. Genesis, original/new account and binding version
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
    if (slot < 0 || slot >= context.accounts.length ||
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
      expectedBindingRevision: context.expectedBindingRevision,
      currentAccountSignature: currentAccountSignature,
    );
    final execution = await _execute(
      accountId: newAccountId,
      callData: callData,
      externalSigning: externalSigning,
    );
    // 交易即使 Dispatch Failed 也会进入 finalized 区块；必须按该精确区块的存储确认 / Even if the transaction is Dispatch Failed, it will enter the finalized block; it must be confirmed according to the storage of the exact block.
    // 新账户与revision+1已生效，MyIdService才能激活当前绑定并同步MLS认证上下文。 / The new account and revision+1 have taken effect, and MyIdService can activate the current binding and synchronize the MLS authentication context.
    final expected = [...context.accounts]..[slot] = newAccountId;
    await verifyFinalizedBindingState(
      cidNumber: cidNumber,
      expectedAccountId: expected.first,
      expectedBackups: expected.skip(1).toList(),
      expectedBindingRevision: context.expectedBindingRevision + BigInt.one,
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
  /// `AccountIdByCid`、`BindingRevisionByCid` 任一缺失或 SCALE / `AccountIdByCid`, `BindingRevisionByCid` any missing or SCALE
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
    final revision = BigInt.from(current.bindRev);
    if (revision <= BigInt.zero || revision >= _u64Max) {
      throw StateError('CID 绑定版本不能签名');
    }
    return SelfRebindAuthorizationContext(
      genesisHash: _decodeHex32(genesisHash, '创世块哈希'),
      currentAccountId: current.accountIdText,
      expectedBindingRevision: revision,
      backups: current.backups.map(citizenAccountIdFromBytes).toList(growable: false),
      expiresAt: _authorizationExpiry(),
      runtime: runtime,
    );
  }

  CitizenIdentityChainReader get _bindingReader => CitizenIdentityChainReader(
    getFinalizedHead: _getFinalizedHead,
    getRuntimeContext: _getRuntimeContext,
    getStorageBatch: _getStorageBatch,
    getStorage: (block, key) async => (await _getStorageBatch(block, [key])).single,
  );

  Future<SelfRebindAuthorizationContext> registrationContext(String main) async {
    final (genesisHash, runtime) = await (
      _getGenesisHash(),
      _getBestHead().then(_getRuntimeContext),
    ).wait;
    return SelfRebindAuthorizationContext(
      genesisHash: _decodeHex32(genesisHash, '创世块哈希'),
      currentAccountId: main,
      expectedBindingRevision: BigInt.zero,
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
    final revision = binding.expectedBindingRevision;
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
        revision,
        binding.expiresAt!,
        [proof, proof],
      ],
      IdentityWalletCall.selfRebind => [
        cidBytes, _slotArgument(slot), revision, proof,
      ],
      IdentityWalletCall.dualRebind => [
        cidBytes, _slotArgument(slot), _accountArgument(target!), revision, proof,
      ],
    };
    try {
      runtime.encodeCall('Identity', call.method, arguments);
    } on CitizenSdkException {
      throw StateError('当前链版本暂不支持此绑定操作，请刷新链状态后重试');
    }
  }

  static BigInt _authorizationExpiry() =>
      BigInt.from(DateTime.now().millisecondsSinceEpoch ~/ 1000 + 300);

  Future<void> bindBackups({
    required String cidNumber,
    required SelfRebindAuthorizationContext binding,
    required List<String> backups,
    required List<Uint8List> signatures,
    required Future<String?> Function(CitizenTransactionExternalSigningPending) externalSigning,
  }) async {
    _validateBackups(backups, signatures, binding.expiresAt);
    if (binding.backups.isNotEmpty || binding.expectedBindingRevision <= BigInt.zero) {
      throw StateError('当前 CID 不可补绑');
    }
    final runtime = await _getRuntimeContext(await _getBestHead());
    final result = await _execute(
      accountId: binding.currentAccountId,
      callData: runtime.encodeCall('Identity', IdentityWalletCall.bindBackups.method, [
        _cidBytes(cidNumber), backups.map(_accountArgument).toList(),
        binding.expectedBindingRevision, binding.expiresAt!, signatures,
      ]),
      externalSigning: externalSigning,
    );
    await verifyFinalizedBindingState(
      cidNumber: cidNumber, expectedAccountId: binding.currentAccountId,
      expectedBackups: backups, expectedBindingRevision: binding.expectedBindingRevision + BigInt.one,
      finalizedBlock: result.completed.execution!.block,
    );
  }

  Future<void> dualRebind({
    required String cidNumber,
    required SelfRebindAuthorizationContext binding,
    required int slot,
    required String submitter,
    required String newAccountId,
    required Uint8List otherSignature,
    required Future<String?> Function(CitizenTransactionExternalSigningPending) externalSigning,
  }) async {
    if (binding.accounts.length != 3 || slot < 0 || slot > 2 ||
        !binding.accounts.contains(submitter) || binding.accounts[slot] == submitter ||
        binding.accounts.contains(newAccountId) || !_validSignature(otherSignature)) {
      throw StateError('双签换绑账户或授权不正确');
    }
    final runtime = await _getRuntimeContext(await _getBestHead());
    final result = await _execute(
      accountId: submitter,
      callData: runtime.encodeCall('Identity', IdentityWalletCall.dualRebind.method, [
        _cidBytes(cidNumber), _slotArgument(slot), _accountArgument(newAccountId),
        binding.expectedBindingRevision, otherSignature,
      ]),
      externalSigning: externalSigning,
    );
    final expected = [...binding.accounts]..[slot] = newAccountId;
    await verifyFinalizedBindingState(
      cidNumber: cidNumber, expectedAccountId: expected.first,
      expectedBackups: expected.skip(1).toList(),
      expectedBindingRevision: binding.expectedBindingRevision + BigInt.one,
      finalizedBlock: result.completed.execution!.block,
    );
  }

  /// 在提交结果给业务层前，核验 inclusion 所在 finalized 区块的精确目标绑定状态。 / Before submitting the results to the business layer, verify the exact target binding status of the finalized block where inclusion is located.
  ///
  /// 该检查不依赖 extrinsic 事件解码；Dispatch Failed、目标账户错误、revision 未推进或 / The check does not rely on extrinsic event decoding; Dispatch Failed, target account error, revision not advanced or
  /// 存储缺失都统一 fail-closed，禁止上层把“已进 finalized 区块”误当业务成功。 / All missing storages are fail-closed, and it is forbidden for the upper layer to mistake "finalized block" for business success.
  @visibleForTesting
  Future<void> verifyFinalizedBindingState({
    required String cidNumber,
    required String expectedAccountId,
    List<String> expectedBackups = const [],
    required BigInt expectedBindingRevision,
    required CitizenBlockRef finalizedBlock,
  }) async {
    if (expectedBindingRevision <= BigInt.zero || expectedBindingRevision > _u64Max) {
      throw ArgumentError('目标绑定 revision 必须是合法的非零 u64');
    }
    final actual = await _bindingReader.readBindingByCidNumber(cidNumber, at: finalizedBlock);
    if (actual == null || actual.accountIdText != expectedAccountId ||
        BigInt.from(actual.bindRev) != expectedBindingRevision ||
        !listEquals(actual.backups.map(citizenAccountIdFromBytes).toList(), expectedBackups)) {
      throw StateError('交易已确认，但 CID 账户、反向索引或绑定版本未匹配');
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
        return externalSigning(pending);
      },
      consumeResponse: _consumePreparedTransactionQrResponse,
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
      throw StateError('交易失败：${completed.poolRejectionReason ?? '身份交易未成功执行'}');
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
      _cidBytes(cidNumber), backups.map(_accountArgument).toList(),
      expiresAt!, signatures,
    ]);
  }

  static void _validateBackups(List<String> backups, List<Uint8List> signatures, BigInt? expiresAt) {
    if (backups.length != 2 || backups.toSet().length != 2 ||
        signatures.length != 2 || signatures.any((signature) => !_validSignature(signature)) ||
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
      ...binding.genesisHash, ..._encodedCid(cidNumber),
      ..._accountArgument(binding.currentAccountId),
      for (final backup in backups) ..._accountArgument(backup),
      ..._u64LittleEndian(binding.expectedBindingRevision),
      ..._u64LittleEndian(binding.expiresAt!),
    ]);
  }

  @visibleForTesting
  static Uint8List buildSelfRebindCidAccountCall({
    required CitizenRuntimeContext runtime,
    required String cidNumber,
    required BigInt expectedBindingRevision,
    required Uint8List currentAccountSignature,
    int slot = 0,
  }) {
    if (!_validSignature(currentAccountSignature)) {
      throw ArgumentError('当前账户签名格式不正确');
    }
    if (expectedBindingRevision.isNegative ||
        expectedBindingRevision > _u64Max) {
      throw ArgumentError('u64 字段超出范围');
    }
    return runtime.encodeCall('Identity', IdentityWalletCall.selfRebind.method, [
      _cidBytes(cidNumber),
      _slotArgument(slot),
      expectedBindingRevision,
      currentAccountSignature,
    ]);
  }

  /// 当前账户在自助换绑时必须完整审阅的授权载荷。 / The authorization load that must be fully reviewed when the current account is self-serviced.
  ///
  /// `payload = SCALE(SelfRebindAuthorization)`，字段顺序固定为： / `payload = SCALE(SelfRebindAuthorization)`, the field order is fixed as:
  /// `genesis_hash(H256 raw32) ++ cid(BoundedVec) ++ current_account_id(AccountId32)`
  /// `++ new(AccountId32) ++ expected_revision(u64 LE)`；
  /// 签名端使用blake2Domain(GMB ++ [0x11])，不能把摘要冒充二维码审阅载荷。 / The signature end uses blake2Domain(GMB ++ [0x11]), and the summary cannot be used as a QR code review load.
  /// 逐字节对齐链端 `SelfRebindAuthorization::encode()` 与 `verify_rebind_signature`。 / Align the chain end `SelfRebindAuthorization::encode()` and `verify_rebind_signature` by byte.
  static Uint8List buildRebindAuthorization({
    required Uint8List genesisHash,
    required String cidNumber,
    required String currentAccountId,
    required String newAccountId,
    required BigInt expectedBindingRevision,
    int slot = 0,
    bool dual = false,
  }) {
    if (genesisHash.length != 32) {
      throw ArgumentError('genesis_hash 必须为 32 字节');
    }
    return Uint8List.fromList([
      dual ? 2 : 1,
      ...genesisHash,
      ..._encodedCid(cidNumber),
      slot,
      ..._accountArgument(currentAccountId),
      ..._accountArgument(newAccountId),
      ..._u64LittleEndian(expectedBindingRevision),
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
      '0x${value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';

  static Uint8List _decodeHex32(String value, String fieldName) {
    if (!RegExp(r'^0x[0-9a-f]{64}$').hasMatch(value)) {
      throw FormatException('$fieldName 必须为小写 0x + 64 位十六进制');
    }
    return Uint8List.fromList(<int>[
      for (var index = 2; index < value.length; index += 2)
        int.parse(value.substring(index, index + 2), radix: 16),
    ]);
  }


  static Uint8List _u64LittleEndian(BigInt value) => CitizenScale.unsigned(value, 8);

}
