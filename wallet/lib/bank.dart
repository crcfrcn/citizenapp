// 管理清算行目录、绑定与设置，并通过 SDK 执行清算业务链上调用。

import 'dart:async';
import 'dart:convert';

import 'package:citizen_citizen/data.dart'
    show deriveInstitutionFeeAccountId, deriveInstitutionMainAccountId;
import 'package:citizen_citizen/institution.dart'
    show Institution, InstitutionRepository;
import 'package:citizen_system/format.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 从最终链状态读取清算行资格及安全WSS节点目录。 / Read the liquidation line qualification and security WSS node directory from the final chain status.

/// 清算行节点链上声明。 / Declaration on the node chain of the liquidation line.
///
/// 该结构直接解码 finalized 链状态 / The structure directly decodes the finalized chain state.
/// `Offchain::ClearingBankNodes[cid_number]`。
class ClearingBankNodeEndpoint {
  const ClearingBankNodeEndpoint({
    required this.cidNumber,
    required this.peerId,
    required this.rpcDomain,
    required this.rpcPort,
    required this.registeredAt,
    required this.registeredBy,
  });

  final String cidNumber;
  final String peerId;
  final String rpcDomain;
  final int rpcPort;
  final int registeredAt;
  final String registeredBy;

  /// 所有端点统一使用WSS，不按本机或局域网主机名降级。 / All endpoints use WSS uniformly and do not downgrade according to the local or LAN host name.
  String get wssUrl => 'wss://$rpcDomain:$rpcPort';

  bool sameTarget(ClearingBankNodeEndpoint other) =>
      cidNumber == other.cidNumber &&
      peerId == other.peerId &&
      rpcDomain == other.rpcDomain &&
      rpcPort == other.rpcPort;
}

/// 节点来自已验证区块。名称只供展示，不参与路由或授权。 / The node comes from the verified block. The name is for display only, and does not participate in routing or authorization.
typedef ClearingBankBinding = ({
  ClearingBankNodeEndpoint endpoint,
  String title,
});

/// 链上清算行声明与 finalized 机构快照的组合结果。 / The combination result of the on-chain clearing line statement and the finalized institutional snapshot.
class ClearingBankCandidate {
  const ClearingBankCandidate({
    required this.network,
    required this.cidNumber,
    required this.fullName,
    required this.shortName,
    required this.areaPath,
    required this.endpoint,
  });

  final String cidNumber;
  final CitizenNetwork network;
  final String fullName;
  final String? shortName;
  final String areaPath;
  final ClearingBankNodeEndpoint endpoint;

  String get displayTitle {
    final shortLabel = shortName?.trim() ?? '';
    if (shortLabel.isNotEmpty) return shortLabel;
    final fullLabel = fullName.trim();
    return fullLabel.isEmpty ? cidNumber : fullLabel;
  }

  /// 机构账户由链统一派生规则确定。 / Institutional accounts are determined by chain unified derived rules.
  String get mainAccountId => citizenAccountIdFromBytes(
    deriveInstitutionMainAccountId(network, cidNumber),
  );

  String get feeAccountId => citizenAccountIdFromBytes(
    deriveInstitutionFeeAccountId(network, cidNumber),
  );
}

/// CitizenApp 清算行目录服务。 / CitizenApp clearing line directory service.
///
/// 搜索、端点和用户绑定状态全部来自 finalized 链状态；机构目录只补充名称与行政区 / The search, endpoint and user binding status all come from the finalized chain status; the institutional directory only supplements the name and administrative region.
/// 展示，不参与清算行资格判断。关键操作每次重新读链，不保留长 TTL 权限缓存。 / Display, do not participate in the qualification judgment of the liquidation bank. The key operation rereads the chain every time, and does not keep the long TTL permission cache.
class ClearingBankDirectory {
  final CitizenNetwork? _network;
  CitizenNetwork get network => _network ?? (throw StateError("未提供所属网络"));
  ClearingBankDirectory({
    CitizenSdk? chain,
    CitizenNetwork? network,
    InstitutionRepository? institutionRepository,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<Uint8List>> Function(
      CitizenBlockRef block,
      Uint8List prefix, {
      Uint8List? startKey,
      int limit,
    })?
    getStorageKeysPaged,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
  }) : _network = network ?? chain?.network,
       _repository = institutionRepository,
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getRuntimeContext =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((_) => throw StateError('未配置getRuntimeContext')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage')),
       _getStorageKeysPaged =
           getStorageKeysPaged ??
           chain?.getStorageKeysPaged ??
           ((
             CitizenBlockRef block,
             Uint8List prefix, {
             Uint8List? startKey,
             int limit = 1000,
           }) => throw StateError('未配置getStorageKeysPaged')),
       _getStorageBatch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((CitizenBlockRef block, List<Uint8List> keys) =>
               throw StateError('未配置getStorageBatch'));
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getRuntimeContext;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;
  final Future<List<Uint8List>> Function(
    CitizenBlockRef block,
    Uint8List prefix, {
    Uint8List? startKey,
    int limit,
  })
  _getStorageKeysPaged;
  final Future<List<Uint8List?>> Function(
    CitizenBlockRef block,
    List<Uint8List> keys,
  )
  _getStorageBatch;

  InstitutionRepository? _repository;
  InstitutionRepository get _institutionRepository =>
      _repository ??= InstitutionRepository(network: network);

  static const int _pageSize = 256;
  static const int _batchSize = 100;

  Future<List<ClearingBankCandidate>> search(String query) async {
    await _institutionRepository.directory.ensureSynced();
    final endpoints = await _fetchAllEndpoints();
    final keyword = query.trim().toLowerCase();
    final candidates = <ClearingBankCandidate>[];

    for (final endpoint in endpoints) {
      final institution = await _institutionRepository.getByCid(
        endpoint.cidNumber,
      );
      final candidate = await _candidate(endpoint, institution);
      if (keyword.isEmpty ||
          candidate.cidNumber.toLowerCase().contains(keyword) ||
          candidate.fullName.toLowerCase().contains(keyword) ||
          (candidate.shortName?.toLowerCase().contains(keyword) ?? false)) {
        candidates.add(candidate);
      }
    }

    candidates.sort((a, b) => a.cidNumber.compareTo(b.cidNumber));
    return candidates.take(20).toList(growable: false);
  }

  Future<ClearingBankCandidate> _candidate(
    ClearingBankNodeEndpoint endpoint,
    Institution? institution,
  ) async {
    var areaPath = '';
    if (institution != null) {
      try {
        areaPath = await _institutionRepository.institutionAreaPath(
          institution,
        );
      } on Exception {
        areaPath = '';
      }
    }
    return ClearingBankCandidate(
      network: network,
      cidNumber: endpoint.cidNumber,
      fullName: institution?.fullName ?? endpoint.cidNumber,
      shortName: institution?.shortName,
      areaPath: areaPath,
      endpoint: endpoint,
    );
  }

  /// 精确读取付款方所选收款行的链上节点声明。 / Accurately read the on-chain node declaration of the recipient bank selected by the payer.
  Future<ClearingBankNodeEndpoint?> fetchEndpoint(String cidNumber) async {
    final finalized = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(finalized);
    return _readEndpoint(finalized, runtime, cidNumber);
  }

  Future<ClearingBankNodeEndpoint?> _readEndpoint(
    CitizenBlockRef finalized,
    CitizenRuntimeContext runtime,
    String cidNumber,
  ) async {
    final key = runtime.storageKey('Offchain', 'ClearingBankNodes', [
      Uint8List.fromList(utf8.encode(cidNumber)),
    ]);
    final raw = await _getStorage(finalized, key);
    if (raw == null || raw.isEmpty) return null;
    return _decodeEndpoint(cidNumber, raw);
  }

  /// 查询 finalized `UserBank[user]`，仅当链上无绑定时返回 null。 / Query finalized `UserBank[user]`, and return null only when there is no binding on the chain.
  Future<String?> fetchUserBankCid(String accountId) async {
    final account = citizenAccountIdBytes(accountId);
    final finalized = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(finalized);
    return _readUserBankCid(finalized, runtime, account);
  }

  /// 同块核对绑定和节点。无绑定返回 null，节点缺失或损坏按读取失败处理。 / Check the binding and node in the same block. Unbound returns null, and the node is missing or damaged and treated as reading failure.
  Future<ClearingBankBinding?> fetchUserBank(String accountId) async {
    final account = citizenAccountIdBytes(accountId);
    final finalized = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(finalized);
    final cid = await _readUserBankCid(finalized, runtime, account);
    if (cid == null) return null;
    final endpoint = await _readEndpoint(finalized, runtime, cid);
    if (endpoint == null) throw StateError('当前清算行节点不可用');
    final cached = await ClearingBankPrefs.loadSnapshot(
      accountId,
    ).onError((_, _) => null);
    final title = cached != null && cached.cidNumber == cid
        ? cached.displayTitle
        : cid;
    return (endpoint: endpoint, title: title);
  }

  Future<String?> _readUserBankCid(
    CitizenBlockRef finalized,
    CitizenRuntimeContext runtime,
    Uint8List account,
  ) async {
    final key = runtime.storageKey('Offchain', 'UserBank', [account]);
    final raw = await _getStorage(finalized, key);
    if (raw == null) return null;
    final (cid, next) = _readUtf8Vec(raw, 0, maxLength: 32);
    if (cid == null || next != raw.length) {
      throw const FormatException('链上清算行机构 CID 数据无效');
    }
    return cid;
  }

  Future<List<ClearingBankNodeEndpoint>> _fetchAllEndpoints() async {
    final finalized = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(finalized);
    final prefix = runtime.storageKey('Offchain', 'ClearingBankNodes');
    final keys = <Uint8List>[];
    Uint8List? startKey;
    while (true) {
      final page = await _getStorageKeysPaged(
        finalized,
        prefix,
        startKey: startKey,
        limit: _pageSize,
      );
      if (page.isEmpty) break;
      keys.addAll(page);
      if (page.length < _pageSize) break;
      startKey = page.last;
    }

    final values = <Uint8List?>[];
    for (var offset = 0; offset < keys.length; offset += _batchSize) {
      final end = (offset + _batchSize).clamp(0, keys.length);
      values.addAll(
        await _getStorageBatch(finalized, keys.sublist(offset, end)),
      );
    }
    final out = <ClearingBankNodeEndpoint>[];
    for (var index = 0; index < keys.length; index++) {
      final key = keys[index];
      final cidNumber = _decodeBlake2MapStringKey(key);
      final raw = values[index];
      if (cidNumber == null || raw == null) continue;
      final endpoint = _decodeEndpoint(cidNumber, raw);
      if (endpoint != null) out.add(endpoint);
    }
    return out;
  }

  ClearingBankNodeEndpoint? _decodeEndpoint(String cidNumber, Uint8List raw) {
    var offset = 0;
    final (peerId, peerNext) = _readUtf8Vec(raw, offset, maxLength: 64);
    if (peerId == null) return null;
    offset = peerNext;
    final (domain, domainNext) = _readUtf8Vec(raw, offset, maxLength: 128);
    if (domain == null) return null;
    offset = domainNext;
    if (offset + 2 + 4 + 32 != raw.length) return null;
    final port = CitizenScale.readUnsigned(raw, offset, 2).toInt();
    offset += 2;
    final registeredAt = CitizenScale.readUnsigned(raw, offset, 4).toInt();
    offset += 4;
    final registeredBy = citizenCc58FromAccountIdBytes(
      network,
      raw.sublist(offset, offset + 32),
    );
    return ClearingBankNodeEndpoint(
      cidNumber: cidNumber,
      peerId: peerId,
      rpcDomain: domain,
      rpcPort: port,
      registeredAt: registeredAt,
      registeredBy: registeredBy,
    );
  }

  static String? _decodeBlake2MapStringKey(Uint8List bytes) {
    const valueOffset = 32 + 16;
    if (bytes.length <= valueOffset) return null;
    final (value, next) = _readUtf8Vec(bytes, valueOffset, maxLength: 32);
    return next == bytes.length ? value : null;
  }

  static (String?, int) _readUtf8Vec(
    Uint8List bytes,
    int offset, {
    required int maxLength,
  }) {
    final (len, lenSize) = _decodeCompactU32(bytes, offset);
    if (lenSize == 0 || len <= 0 || len > maxLength) return (null, offset);
    offset += lenSize;
    if (offset + len > bytes.length) return (null, offset);
    try {
      return (utf8.decode(bytes.sublist(offset, offset + len)), offset + len);
    } on FormatException {
      return (null, offset);
    }
  }

  static (int, int) _decodeCompactU32(Uint8List bytes, int offset) {
    try {
      final decoded = CitizenScale.readCompact(bytes, offset);
      return decoded.$2 <= 4 ? decoded : (0, 0);
    } on FormatException {
      return (0, 0);
    }
  }
}

// 按账户保存清算行展示快照，实际绑定和操作仍由链上核验。 / The snapshot of the clearing line is displayed according to the account, and the actual binding and operation are still verified on the chain.

/// 当前钱包绑定清算行的本地快照。 / The local snapshot of the current wallet binding clearing line.
///
///
/// - 链上权威仍然是 `UserBank[user]` 与 `ClearingBankNodes[cid_number]`。 / - The on-chain authority is still `UserBank[user]` and `ClearingBankNodes[cid_number]`.
/// - 本地快照只供展示。当前绑定和操作端点均须查链。 / - Local snapshots are for display only. The current binding and operation endpoints must check the chain.
class ClearingBankBindingSnapshot {
  const ClearingBankBindingSnapshot({
    required this.cidNumber,
    required this.fullName,
    required this.shortName,
    required this.mainAccountId,
    required this.feeAccountId,
    required this.peerId,
    required this.rpcDomain,
    required this.rpcPort,
    required this.boundAtMs,
    required this.lastVerifiedAtMs,
  });

  final String cidNumber;
  final String fullName;
  final String shortName;
  final String mainAccountId;
  final String feeAccountId;
  final String peerId;
  final String rpcDomain;
  final int rpcPort;
  final int boundAtMs;
  final int lastVerifiedAtMs;

  /// 本机、局域网与公网端点统一使用WSS，不按主机名降级。 / The local machine, local area network and public network endpoints use WSS uniformly, and do not downgrade according to the host name.
  String get wssUrl => 'wss://$rpcDomain:$rpcPort';

  String get displayTitle {
    final cidShort = shortName.trim();
    if (cidShort.isNotEmpty) return cidShort;
    final cidFull = fullName.trim();
    return cidFull.isEmpty ? cidNumber : cidFull;
  }

  Map<String, dynamic> toJson() => {
    'cid_number': cidNumber,
    'full_name': fullName,
    'short_name': shortName,
    'main_account_id': mainAccountId,
    'fee_account_id': feeAccountId,
    'peer_id': peerId,
    'rpc_domain': rpcDomain,
    'rpc_port': rpcPort,
    'bound_at_ms': boundAtMs,
    'last_verified_at_ms': lastVerifiedAtMs,
  };

  factory ClearingBankBindingSnapshot.fromJson(Map<String, dynamic> json) {
    return ClearingBankBindingSnapshot(
      cidNumber: (json['cid_number'] as String?) ?? '',
      fullName: (json['full_name'] as String?) ?? '',
      shortName: (json['short_name'] as String?) ?? '',
      mainAccountId: (json['main_account_id'] as String?) ?? '',
      feeAccountId: (json['fee_account_id'] as String?) ?? '',
      peerId: (json['peer_id'] as String?) ?? '',
      rpcDomain: (json['rpc_domain'] as String?) ?? '',
      rpcPort: (json['rpc_port'] as num?)?.toInt() ?? 0,
      boundAtMs: (json['bound_at_ms'] as num?)?.toInt() ?? 0,
      lastVerifiedAtMs: (json['last_verified_at_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 扫码支付 Step 3:**用户绑定清算行本地快照缓存**。 / Scan the code to pay Step 3: **User binds the local snapshot cache of the clearing line**.
///
/// - 链上 `Offchain::UserBank[user]` 保存清算行机构 CID。 / - On-chain `Offchain::UserBank[user]` saves the clearing bank CID.
/// - 本地快照补充名称、派生账户和节点端点，绑定和切换以 finalized 链状态为准。 / - Local snapshot supplementary name, derived account and node endpoint, binding and switching are subject to the finalized chain status.
/// - 缓存按 `account_id` 隔离(单钱包多账户下,每个账户独立绑定清算行,互不干扰)。 / - The cache is isolated according to `account_id` (under multiple accounts in a single wallet, each account is independently bound to the clearing line and does not interfere with each other).
class ClearingBankPrefs {
  ClearingBankPrefs._();

  static const String _keyPrefix = 'clearing_bank_binding_';

  @visibleForTesting
  static Future<bool> Function(SharedPreferences prefs, String key)?
  debugRemoveForTest;

  @visibleForTesting
  static Future<bool> Function(
    SharedPreferences prefs,
    String key,
    String value,
  )?
  debugSetForTest;

  /// 写入完整绑定快照。[accountId] 为该绑定账户的链账户主键(0x+64hex)。 / Write to the complete binding snapshot. [ accountId] is the main key of the chain account of the binding account (0x+64hex).
  static Future<void> saveSnapshot(
    String accountId,
    ClearingBankBindingSnapshot snapshot,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_keyPrefix$accountId';
    final value = jsonEncode(snapshot.toJson());
    final set = debugSetForTest;
    final saved = await (set == null
        ? prefs.setString(key, value)
        : set(prefs, key, value));
    if (!saved) throw StateError('清算行缓存写入未提交');
  }

  /// 读取完整绑定快照。[accountId] 为该账户的链账户主键(0x+64hex)。 / Read the full binding snapshot. [ accountId] is the main key of the chain account (0x+64hex) of the account.
  static Future<ClearingBankBindingSnapshot?> loadSnapshot(
    String accountId,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_keyPrefix$accountId');
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final snapshot = ClearingBankBindingSnapshot.fromJson(json);
      if (snapshot.cidNumber.isEmpty ||
          snapshot.mainAccountId.isEmpty ||
          snapshot.feeAccountId.isEmpty ||
          snapshot.rpcDomain.isEmpty ||
          snapshot.rpcPort <= 0) {
        return null;
      }
      return snapshot;
    } catch (_) {
      return null;
    }
  }

  /// 清除本地快照，链上绑定状态独立存储。 / Clear the local snapshot and store the binding status on the chain independently.
  static Future<void> clear(String accountId) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_keyPrefix$accountId';
    if (!prefs.containsKey(key)) return;
    final remove = debugRemoveForTest;
    final removed = await (remove == null
        ? prefs.remove(key)
        : remove(prefs, key));
    if (!removed) {
      throw StateError('清算行缓存删除未提交');
    }
    // remove 返回 true 也不代表当前事实已不存在；并发写入或异常后端 / Even remove returning true does not prove that the current record is absent; concurrent writes or a faulty backend
    // 可在回读前重建该键。只要值仍存在就必须抛错，上层 pending 不得 ack。 / The key can be rebuilt before reading back. As long as the value still exists, the error must be thrown, and the upper layer pending must not be ack.
    if (prefs.containsKey(key)) {
      throw StateError('清算行缓存删除后回读仍存在');
    }
  }
}

// 按Runtime metadata构造清算绑定、存取款及切换调用并交SDK执行。 / According to Runtime metadata to construct settlement binding, deposit and withdrawal and switch calls and submit to SDK for execution.

/// 扫码支付清算体系中清算行(L2)业务的链上 RuntimeCall 与执行入口。 / Scan the code to pay the on-chain RuntimeCall and execution entrance of the clearing bank (L2) business in the clearing system.
///
/// - 绑定和切换使用机构 CID，由 Runtime metadata 决定调用编码。 / - Binding and switching use the agency CID, and the call coding is determined by the Runtime metadata.
/// - CitizenApp 负责选择清算调用和参数；nonce、era、tip、sr25519、 / - CitizenApp is responsible for selecting liquidation calls and parameters; nonce, era, tip, sr25519,
///   extrinsic 和 finalized execution 全部由 CitizenSDK 负责。 / CitizenSDK is responsible for extrinsic and finalized execution.
/// - 所有金额参数以**分**为单位的整数进入 SCALE 编码,与链上 `u128` 对齐。 / - All amount parameters enter the SCALE code with integers in **points** and align with `u128` on the chain.
class OnchainClearingBankChain {
  OnchainClearingBankChain({
    CitizenSdk? transactions,
    CitizenCallBuilder? buildCall,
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
  }) : _buildCall =
           buildCall ??
           transactions?.buildCall ??
           ((_, _, _) => throw StateError('未配置 RuntimeCall 编码')),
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

  /// `bind_clearing_bank(bank_cid)` 绑定清算行，绑定即开户，无预存。 / `bind_clearing_bank(bank_cid)` Binding the clearing bank, binding means opening an account, no pre-deposit.
  ///
  /// [signerPublicKey]     L3 用户公钥(32 字节) / [signerPublicKey] L3 user public key (32 bytes)
  /// [bankCid] 目标清算行的机构 CID。 / [bankCid] The institution of the target clearing bank CID.
  /// [externalSigning]  冷账户展示 SDK QR_V1 后返回的扫描原文 / [externalSigning] The scanned original text returned after the cold account display SDK QR_V1
  Future<({String txHash, int usedNonce})> bindClearingBank({
    required Uint8List signerPublicKey,
    required String bankCid,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final callData = await _buildBankCidCall('bind_clearing_bank', bankCid);
    return _executeFinalized(
      signerPublicKey: signerPublicKey,
      callData: callData,
      externalSigning: externalSigning,
    );
  }

  /// `deposit(amount)`:L3 自持账户 → 清算行主账户充值。 / `deposit(amount)`: L3 self-held account → clearing bank main account recharge.
  ///
  /// [amountFen] 充值金额(分,u128 范围内的正整数)。 / [amountFen] Recharge amount (points, positive integers within the range of u128).
  Future<({String txHash, int usedNonce})> deposit({
    required Uint8List signerPublicKey,
    required BigInt amountFen,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final callData = await _buildAmountOnlyCall('deposit', amountFen);
    return _executeFinalized(
      signerPublicKey: signerPublicKey,
      callData: callData,
      externalSigning: externalSigning,
    );
  }

  /// `withdraw(amount)`:清算行主账户 → L3 自持账户提现。 / `withdraw(amount)`: Clearing bank main account → L3 self-held account withdrawal.
  Future<({String txHash, int usedNonce})> withdraw({
    required Uint8List signerPublicKey,
    required BigInt amountFen,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final callData = await _buildAmountOnlyCall('withdraw', amountFen);
    return _executeFinalized(
      signerPublicKey: signerPublicKey,
      callData: callData,
      externalSigning: externalSigning,
    );
  }

  /// `switch_bank(new_bank_cid)` 切换清算行，旧清算行余额必须为 0。 / `switch_bank(new_bank_cid)` Switch the clearing bank, and the balance of the old clearing bank must be 0.
  Future<({String txHash, int usedNonce})> switchBank({
    required Uint8List signerPublicKey,
    required String bankCid,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final callData = await _buildBankCidCall('switch_bank', bankCid);
    return _executeFinalized(
      signerPublicKey: signerPublicKey,
      callData: callData,
      externalSigning: externalSigning,
    );
  }

  // ──────────── 内部：业务 RuntimeCall 编码 ──────────── / ──────────── Internal: Business RuntimeCall Coding ────────────

  Future<Uint8List> _buildBankCidCall(String method, String bankCid) {
    final bytes = Uint8List.fromList(utf8.encode(bankCid));
    if (bytes.isEmpty || bytes.length > 32) {
      throw ArgumentError('清算行机构 CID 必须为 1 到 32 个 UTF-8 字节');
    }
    return _buildCall('Offchain', method, [bytes]);
  }

  /// 链端金额字段是 u128，由同一 Runtime metadata 决定实际字节。 / The amount field of the chain is u128, and the actual byte is determined by the same Runtime metadata.
  Future<Uint8List> _buildAmountOnlyCall(String method, BigInt amountFen) {
    if (amountFen <= BigInt.zero || amountFen.bitLength > 128) {
      throw ArgumentError('amount 必须为正 u128 分');
    }
    return _buildCall('Offchain', method, [amountFen]);
  }

  /// 把 App 业务 callData 直接交给 CitizenSDK；nonce、era、签名、 / Hand over the App service callData directly to CitizenSDK; nonce, era, signature,
  /// extrinsic、提交、观察与 finalized Runtime 终态均不在本类实现。 / Extrinsic, submission, observation and finalized Runtime are not implemented in this class.
  Future<({String txHash, int usedNonce})> _executeFinalized({
    required Uint8List signerPublicKey,
    required Uint8List callData,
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
    if (completed == null) throw StateError('清算行链上交易签名已取消');
    if (completed.resolution != CitizenTransactionResolution.finalizedSuccess) {
      throw StateError(completed.poolRejectionReason ?? '清算行链上交易执行失败');
    }
    return (
      txHash: '0x${_hex(completed.transactionHash)}',
      usedNonce: prepared.nonce.toInt(),
    );
  }

  // ──────────── 通用工具 ──────────── / ────────── General Tools ──────────

  static String _hex(List<int> bytes) =>
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

// 展示并确认按机构CID绑定或切换清算行。 / Display and confirm the binding or switching of the liquidation line according to the CID of the institution.

/// 绑定**清算行**(L2)确认页。 / Bind **clearing line**(L2) confirmation page.
///
/// 设置页选择 finalized 目录中的机构，确认后以身份CID号 绑定或切换。 / On the setting page, select the institution in the finalized directory, and bind or switch with the identity CID number after confirmation.
/// 绑定即开户，无预存和业务开户费，签名者支付链上交易费。 / Binding means opening an account. There is no pre-deposit and business account opening fee, and the signatory pays the on-chain transaction fee.
class BindClearingBankPage extends StatefulWidget {
  const BindClearingBankPage({
    super.key,
    required this.accountId,
    required this.bank,
    this.switchMode = false,
    this.chain,
    this.readFees,
  });

  /// L3 用户链账户主键(0x+64hex):按账户签名、构造 signerPublicKey、绑定缓存键。 / L3 User chain account primary key (0x+64hex): sign by account, construct signerPublicKey, bind cache key.
  final String accountId;

  final ClearingBankCandidate bank;
  final bool switchMode;
  final OnchainClearingBankChain? chain;
  final Future<CitizenFeeSnapshot> Function()? readFees;

  @override
  State<BindClearingBankPage> createState() => _BindClearingBankPageState();
}

class _BindClearingBankPageState extends State<BindClearingBankPage> {
  bool _submitting = false;
  BigInt? _feeFen;

  @override
  Widget build(BuildContext context) {
    final b = widget.bank;
    final title = b.displayTitle.isEmpty ? '(未设置全称)' : b.displayTitle;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.switchMode
              ? Language.of(context).reviewSwitchClearingBank
              : Language.of(context).reviewLinkClearingBank,
        ),
      ),
      body: ListView(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        children: [
          ListTile(
            title: Text(Language.of(context).uiClearingBank),
            subtitle: Text(title),
          ),
          ListTile(
            title: Text(Language.of(context).uiLocation),
            subtitle: Text(b.areaPath.isEmpty ? '-' : b.areaPath),
          ),
          ListTile(
            title: Text(Language.of(context).uiIdentityCidNumber1016),
            subtitle: IdentityCidSelectableText(b.cidNumber),
          ),
          ListTile(
            title: Text(Language.of(context).uiMasterAccount),
            subtitle: SelectableText('0x${b.mainAccountId}'),
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          Card(
            child: Padding(
              padding: EdgeInsets.all(AppLayout.scaledValue(12)),
              child: Text(
                Language.of(context).walletNotesLinkingOpensAn(
                  (_feeFen == null
                          ? '· 提交前读取链上手续费'
                          : '· 预估链上手续费：${formatFen(_feeFen!)} 元')
                      .toString(),
                ),
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 13),
                  color: Colors.grey,
                ),
              ),
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 24)),
          FilledButton(
            onPressed: _submitting ? null : _confirmBind,
            child: _submitting
                ? SizedBox(
                    width: AppLayout.scaled(context, 20),
                    height: AppLayout.scaled(context, 20),
                    child: const CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    widget.switchMode
                        ? Language.of(context).confirmSwitch
                        : Language.of(context).confirmLinking,
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmBind() async {
    if (_submitting) return;
    final bank = widget.bank;

    setState(() {
      _submitting = true;
      _feeFen = null;
    });
    try {
      final publicKeyBytes = citizenAccountIdBytes(widget.accountId);

      final fees =
          await (widget.readFees?.call() ??
              context.read<CitizenSdk>().getFeeSnapshot());
      if (!mounted) return;
      setState(() => _feeFen = fees.feeFen);
      final chain =
          widget.chain ??
          OnchainClearingBankChain(transactions: context.read<CitizenSdk>());
      final result = widget.switchMode
          ? await chain.switchBank(
              signerPublicKey: publicKeyBytes,
              bankCid: bank.cidNumber,
              externalSigning: (pending) => showCitizenSdkQrResponse(
                context,
                request: pending.qrRequest,
                expiresAt: BigInt.from(
                  pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
                ),
              ),
            )
          : await chain.bindClearingBank(
              signerPublicKey: publicKeyBytes,
              bankCid: bank.cidNumber,
              externalSigning: (pending) => showCitizenSdkQrResponse(
                context,
                request: pending.qrRequest,
                expiresAt: BigInt.from(
                  pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
                ),
              ),
            );

      // 最终成功与本地展示缓存分别报告。返回后设置页仍重新读链。 / The final success is reported separately from the local display cache. After returning, the setting page is still read again.
      var cacheFailed = false;
      try {
        final endpoint = bank.endpoint;
        final now = DateTime.now().millisecondsSinceEpoch;
        await ClearingBankPrefs.saveSnapshot(
          widget.accountId,
          ClearingBankBindingSnapshot(
            cidNumber: bank.cidNumber,
            fullName: bank.fullName,
            shortName: bank.shortName ?? '',
            mainAccountId: bank.mainAccountId.substring(2),
            feeAccountId: bank.feeAccountId.substring(2),
            peerId: endpoint.peerId,
            rpcDomain: endpoint.rpcDomain,
            rpcPort: endpoint.rpcPort,
            boundAtMs: now,
            lastVerifiedAtMs: now,
          ),
        );
      } catch (_) {
        cacheFailed = true;
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiConfirmedTransaction(
              (widget.switchMode ? '切换' : '绑定').toString(),
              (_short(result.txHash)).toString(),
              (cacheFailed ? '（本地缓存未更新）' : '').toString(),
            ),
          ),
        ),
      );
      Navigator.pop(context, true);
    } on AccountSecurityException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiFailed(
              (widget.switchMode ? '切换' : '绑定').toString(),
              (e).toString(),
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  static String _short(String h) {
    if (h.length <= 14) return h;
    return '${h.substring(0, 8)}…${h.substring(h.length - 4)}';
  }
}

// 查询已绑定清算行及最终目录，提供搜索、绑定和切换界面。 / Query the bound clearing line and the final directory, and provide search, binding and switching interfaces.

/// 清算行绑定与切换页面。账户详情菜单当前只显示暂未上线提示。
///
/// - finalized `ClearingBankNodes` 是清算行目录和资格的唯一来源，机构链快照只补名称。 / - finalized `ClearingBankNodes` is the only source of clearing bank catalogs and qualifications, and the snapshot of the institutional chain only supplements the name.
/// - 页面只缓存绑定快照,不把本地缓存当作权威状态;绑定、切换和支付仍以链上校验为准。 / - The page only caches the binding snapshot, and does not regard the local cache as the authoritative state; binding, switching and payment are still subject to on-chain verification.
/// - 一律按 `account_id` 键控,单钱包多账户下每个账户独立绑定清算行。 / - All are controlled by `account_id`, and each account under multiple accounts in a single wallet binds the clearing line independently.
class ClearingBankSettingsPage extends StatefulWidget {
  const ClearingBankSettingsPage({
    super.key,
    required this.accountId,
    this.directory,
  });

  /// 该账户链账户主键(0x+64hex):绑定缓存键、按账户签名。 / The primary key of the account chain (0x+64hex): bind the cache key and sign by account.
  final String accountId;

  final ClearingBankDirectory? directory;

  @override
  State<ClearingBankSettingsPage> createState() =>
      _ClearingBankSettingsPageState();
}

class _ClearingBankSettingsPageState extends State<ClearingBankSettingsPage> {
  final TextEditingController _searchCtrl = TextEditingController();

  late final ClearingBankDirectory _directory;
  bool _dependenciesReady = false;

  String? _currentCid;
  ClearingBankBindingSnapshot? _current;
  List<ClearingBankCandidate> _items = const [];
  bool _loadingCurrent = false;
  int _bindingRead = 0;
  bool _searching = false;
  String? _bindingError;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.directory != null) {
      _directory = widget.directory!;
      _dependenciesReady = true;
      unawaited(_loadCurrent());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _directory = ClearingBankDirectory(chain: context.read<CitizenSdk>());
    _dependenciesReady = true;
    unawaited(_loadCurrent());
  }

  @override
  void didUpdateWidget(covariant ClearingBankSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountId == widget.accountId) return;
    _currentCid = null;
    _current = null;
    _loadingCurrent = false;
    unawaited(_loadCurrent());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCurrent() async {
    if (_loadingCurrent) return;
    final accountId = widget.accountId;
    final read = ++_bindingRead;
    bool isCurrent() => mounted && read == _bindingRead;
    setState(() {
      _loadingCurrent = true;
      _bindingError = null;
    });
    try {
      final cid = await _directory.fetchUserBankCid(accountId);
      if (!isCurrent()) return;
      final snapshot = cid == null
          ? null
          : await ClearingBankPrefs.loadSnapshot(
              accountId,
            ).onError((_, _) => null);
      if (!isCurrent()) return;
      setState(() {
        _currentCid = cid;
        _current = snapshot?.cidNumber == cid ? snapshot : null;
      });
    } catch (e) {
      if (isCurrent()) setState(() => _bindingError = '读取当前绑定失败：$e');
    } finally {
      if (isCurrent()) setState(() => _loadingCurrent = false);
    }
  }

  Future<void> _search() async {
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final items = await _directory.search(_searchCtrl.text.trim());
      if (!mounted) return;
      setState(() => _items = items);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '搜索失败:$e');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _openBind(ClearingBankCandidate item) async {
    if (_loadingCurrent) return;
    final accountId = widget.accountId;
    final reload = _loadCurrent();
    final read = _bindingRead;
    await reload;
    if (!mounted ||
        read != _bindingRead ||
        widget.accountId != accountId ||
        _bindingError != null ||
        _currentCid == item.cidNumber) {
      return;
    }
    final isSwitch = _currentCid != null;
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => BindClearingBankPage(
          accountId: accountId,
          bank: item,
          switchMode: isSwitch,
        ),
      ),
    );
    if (mounted && widget.accountId == accountId && changed == true) {
      await _loadCurrent();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiSetUpClearingBank),
        centerTitle: true,
      ),
      body: RefreshIndicator(
        onRefresh: _loadCurrent,
        child: ListView(
          padding: EdgeInsets.all(AppLayout.scaled(context, 12)),
          children: [
            _currentCard(),
            SizedBox(height: AppLayout.scaled(context, 12)),
            _searchBox(),
            if (_error != null) ...[
              SizedBox(height: AppLayout.scaled(context, 12)),
              Text(_error!, style: const TextStyle(color: Colors.red)),
            ],
            SizedBox(height: AppLayout.scaled(context, 12)),
            if (_searching)
              const Center(child: CircularProgressIndicator())
            else if (_items.isEmpty)
              Padding(
                padding: EdgeInsets.only(top: AppLayout.scaled(context, 48)),
                child: Center(
                  child: Text(
                    Language.of(context).uiNoResultYet,
                    style: TextStyle(color: AppTheme.textTertiary),
                  ),
                ),
              )
            else
              ..._items.map(_candidateTile),
          ],
        ),
      ),
    );
  }

  Widget _currentCard() {
    if (_loadingCurrent) {
      return ListTile(
        leading: CircularProgressIndicator(),
        title: Text(Language.of(context).uiReadingCurrentBinding),
      );
    }
    final error = _bindingError;
    if (error != null) {
      return ListTile(
        title: Text(error),
        trailing: TextButton(
          onPressed: _loadCurrent,
          child: Text(Language.of(context).retry),
        ),
      );
    }
    final cid = _currentCid;
    if (cid == null) {
      return ListTile(
        leading: Icon(Icons.account_balance_outlined),
        title: Text(Language.of(context).uiClearingBankNotYet),
        subtitle: Text(Language.of(context).uiSearchForInstitutionsThat),
      );
    }
    final current = _current;
    return ListTile(
      leading: const Icon(Icons.account_balance),
      title: Text(
        current?.displayTitle ?? Language.of(context).currentClearingBank,
      ),
      subtitle: Text(formatIdentityCidText(cid)),
      trailing: current == null
          ? null
          : TextButton(
              onPressed: () async {
                final accountId = widget.accountId;
                await ClearingBankPrefs.clear(accountId);
                if (mounted && widget.accountId == accountId) {
                  await _loadCurrent();
                }
              },
              child: Text(Language.of(context).uiClearCache),
            ),
    );
  }

  Widget _searchBox() {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _searchCtrl,
            decoration: InputDecoration(
              hintText: Language.of(context).uiSearchClearingBank,
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(
                  Radius.circular(AppLayout.scaledValue(8)),
                ),
              ),
            ),
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
          ),
        ),
        SizedBox(width: AppLayout.scaledValue(8)),
        IconButton.filled(
          onPressed: _searching ? null : _search,
          icon: const Icon(Icons.search),
          tooltip: '搜索',
        ),
      ],
    );
  }

  Widget _candidateTile(ClearingBankCandidate item) {
    final endpoint = item.endpoint;
    final title = item.displayTitle.isEmpty ? '(未设置全称)' : item.displayTitle;
    final isCurrent = _currentCid == item.cidNumber;
    final ready = !_loadingCurrent && _bindingError == null;
    final buttonText = !ready
        ? '待核对'
        : isCurrent
        ? '已绑定'
        : (_currentCid == null ? '绑定' : '切换');

    return ListTile(
      leading: const Icon(Icons.verified_outlined, color: Colors.green),
      title: Text(title),
      subtitle: Text(
        '${formatIdentityCidText(item.cidNumber)}\n${endpoint.wssUrl}',
      ),
      isThreeLine: true,
      trailing: FilledButton(
        onPressed: ready && !isCurrent ? () => _openBind(item) : null,
        child: Text(buttonText),
      ),
    );
  }
}
