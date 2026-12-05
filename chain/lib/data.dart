// 定义链上展示快照并闭环读取CID身份与钱包绑定。 / Define the snapshot display on the chain and read the CID identity and the wallet binding in a closed loop.

import 'dart:convert';
import 'dart:typed_data';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'subscription.dart';

// 定义带最终块锚点的公民绑定、会员、创作者及独立价格展示快照。 / Define citizen binding, membership, creator and independent price display snapshots with the final block anchor point.

final class ChainCitizenData {
  const ChainCitizenData({
    required this.cidNumber,
    required this.identity,
    required this.platform,
    required this.creatorTiers,
  });
  final String cidNumber;
  final CitizenIdentityChainSnapshot? identity;
  final ChainSubscriptionState? platform;
  final List<ChainCreatorTier>? creatorTiers;
  String identityLevelAt(int millis) {
    final voting = identity?.votingIdentity;
    if (voting == null ||
        !CitizenIdentityChainReader.votingIdentityLayoutIsValid(voting) ||
        voting[8] != 0) {
      return 'visitor';
    }
    final date = DateTime.fromMillisecondsSinceEpoch(
      millis,
      isUtc: true,
    ).add(const Duration(hours: 8));
    final today = date.year * 10000 + date.month * 100 + date.day;
    if (today < CitizenScale.readUnsigned(voting, 0, 4).toInt() ||
        today > CitizenScale.readUnsigned(voting, 4, 4).toInt()) {
      return 'visitor';
    }
    return identity?.candidateIdentity == null ? 'voting' : 'candidate';
  }
}

/// 一个最终区块上的全部关注数据。公开缓存只供展示，服务端独立鉴权。 / All the attention data on a final block. The public cache is only for display, and the server is independently authorized.
final class ChainDataSnapshot {
  ChainDataSnapshot({
    required this.genesisHash,
    required this.accountId,
    required this.block,
    required this.chainNowMs,
    required this.ownCid,
    required Map<String, ChainCitizenData> citizens,
    required Map<String, ChainSubscriptionState?> subscriptions,
    required Map<String, int> prices,
    this.pricesLoaded = false,
    this.runtimeSpecVersion,
    this.runtimeTransactionVersion,
  }) : citizens = Map.unmodifiable(citizens),
       subscriptions = Map.unmodifiable(subscriptions),
       prices = Map.unmodifiable(prices);
  final String genesisHash;
  final String accountId;
  final CitizenBlockRef block;
  final int chainNowMs;
  final String? ownCid;
  final Map<String, ChainCitizenData> citizens;
  final Map<String, ChainSubscriptionState?> subscriptions;
  final Map<String, int> prices;
  final bool pricesLoaded;
  final int? runtimeSpecVersion;
  final int? runtimeTransactionVersion;
  ChainCitizenData? get own => citizens[ownCid];
  String? identityLevel(String cid) =>
      citizens[cid]?.identityLevelAt(chainNowMs);
  bool memberActive(String cid) =>
      citizens[cid]?.identity != null &&
      citizens[cid]?.platform?.isEffectiveAt(chainNowMs) == true;
  String? memberLevel(String cid) =>
      memberActive(cid) ? citizens[cid]?.platform?.plan.memberLevel : null;

  // 最终高度和时间变化本身不引起数据库重写；到期造成的业务变化必须通知。 / The final height and time changes themselves do not cause database rewriting; business changes caused by expiration must be notified.
  String get contentKey => jsonEncode(
    _canonical({
      ...toJson()
        ..remove('block')
        ..remove('chain_now'),
      'identity_levels': {
        for (final cid in citizens.keys) cid: identityLevel(cid),
      },
      'effective': {for (final cid in citizens.keys) cid: memberActive(cid)},
    }),
  );
  Map<String, Object?> toJson() => {
    'schema': 2,
    'genesis': genesisHash,
    'account': accountId,
    'block': {'hash': block.hash, 'number': block.number.toString()},
    'chain_now': chainNowMs,
    'own_cid': ownCid,
    'prices': prices,
    'prices_loaded': pricesLoaded,
    'runtime_spec': runtimeSpecVersion,
    'runtime_transaction': runtimeTransactionVersion,
    'citizens': {
      for (final e in citizens.entries)
        e.key: {
          'identity': _identityJson(e.value.identity),
          'platform': _subscriptionJson(e.value.platform),
          'tiers': e.value.creatorTiers == null
              ? null
              : [
                  for (final t
                      in e.value.creatorTiers ?? const <ChainCreatorTier>[])
                    {
                      'id': t.tierId,
                      'name': t.tierName,
                      'prices': {
                        for (final p in t.pricesFen.entries)
                          p.key: p.value.toString(),
                      },
                    },
                ],
        },
    },
    'subscriptions': {
      for (final e in subscriptions.entries) e.key: _subscriptionJson(e.value),
    },
  };

  static ChainDataSnapshot decode(String raw, String genesis, String account) {
    final v = jsonDecode(raw) as Map<String, dynamic>,
        b = v['block'] as Map<String, dynamic>;
    final hash = RegExp(r'^0x[0-9a-f]{64}$');
    if (v['schema'] != 2 ||
        v['genesis'] != genesis ||
        v['account'] != account ||
        !hash.hasMatch(genesis) ||
        !isCitizenAccountId(account) ||
        !hash.hasMatch(b['hash'] as String) ||
        BigInt.parse(b['number'] as String) < BigInt.zero ||
        (v['chain_now'] as int) <= 0) {
      throw const FormatException('轻节点缓存归属或区块锚无效');
    }
    final citizens = <String, ChainCitizenData>{};
    for (final e in (v['citizens'] as Map<String, dynamic>).entries) {
      final value = e.value as Map<String, dynamic>;
      final identity = _identityFrom(value['identity']);
      if (identity != null && identity.cidNumber != e.key) {
        throw const FormatException('CID不一致');
      }
      citizens[e.key] = ChainCitizenData(
        cidNumber: e.key,
        identity: identity,
        platform: _subscriptionFrom(value['platform']),
        creatorTiers: value['tiers'] == null
            ? null
            : List.unmodifiable([
                for (final t in value['tiers'] as List)
                  ChainCreatorTier(
                    tierId: t['id'] as String,
                    tierName: t['name'] as String?,
                    pricesFen: Map.unmodifiable(
                      (t['prices'] as Map<String, dynamic>).map(
                        (k, v) => MapEntry(k, _amount(v)),
                      ),
                    ),
                  ),
              ]),
      );
    }
    final ownCid = v['own_cid'] as String?;
    final ownIdentity = citizens[ownCid]?.identity;
    if (ownCid != null &&
        (ownIdentity == null ||
            citizenAccountIdFromBytes(ownIdentity.accountId) != account)) {
      throw const FormatException('默认账户绑定不一致');
    }
    return ChainDataSnapshot(
      genesisHash: genesis,
      accountId: account,
      block: CitizenBlockRef(
        hash: b['hash'] as String,
        number: BigInt.parse(b['number'] as String),
        finality: CitizenBlockFinality.finalized,
      ),
      chainNowMs: v['chain_now'] as int,
      ownCid: ownCid,
      citizens: citizens,
      subscriptions: (v['subscriptions'] as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, _subscriptionFrom(v)),
      ),
      pricesLoaded: v['prices_loaded'] == true,
      runtimeSpecVersion: v['runtime_spec'] as int?,
      runtimeTransactionVersion: v['runtime_transaction'] as int?,
      prices: (v['prices'] as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, v as int),
      ),
    );
  }
}

/// 独立价格快照保留自己的最终块锚，不冒充后来会员快照中的同块数据。 / The independent price snapshot retains its own final block anchor and does not pretend to be the same block data in the later member snapshot.
final class ChainPriceSnapshot {
  ChainPriceSnapshot({
    required this.genesisHash,
    required this.block,
    required this.runtimeSpecVersion,
    required this.runtimeTransactionVersion,
    required this.checkedAtMillis,
    required Map<String, int> prices,
  }) : prices = Map.unmodifiable(prices);

  final String genesisHash;
  final CitizenBlockRef block;
  final int runtimeSpecVersion;
  final int runtimeTransactionVersion;
  final int checkedAtMillis;
  final Map<String, int> prices;

  Map<String, Object?> toJson() => {
    'schema': 1,
    'genesis': genesisHash,
    'block': {'hash': block.hash, 'number': block.number.toString()},
    'runtime_spec': runtimeSpecVersion,
    'runtime_transaction': runtimeTransactionVersion,
    'checked_at': checkedAtMillis,
    'prices': prices,
  };

  static ChainPriceSnapshot decode(String raw, String genesis) {
    final v = jsonDecode(raw) as Map<String, dynamic>;
    final b = v['block'] as Map<String, dynamic>;
    final hash = RegExp(r'^0x[0-9a-f]{64}$');
    final prices = Map<String, int>.from(v['prices'] as Map);
    if (v['schema'] != 1 ||
        v['genesis'] != genesis ||
        !hash.hasMatch(genesis) ||
        !hash.hasMatch(b['hash'] as String) ||
        BigInt.parse(b['number'] as String) < BigInt.zero ||
        (v['runtime_spec'] as int) < 0 ||
        (v['runtime_transaction'] as int) < 0 ||
        (v['checked_at'] as int) <= 0 ||
        prices.entries.any(
          (e) =>
              !const ['freedom', 'democracy', 'spark'].contains(e.key) ||
              e.value <= 0 ||
              e.value > 9007199254740991,
        )) {
      throw const FormatException('价格缓存无效');
    }
    return ChainPriceSnapshot(
      genesisHash: genesis,
      block: CitizenBlockRef(
        hash: b['hash'] as String,
        number: BigInt.parse(b['number'] as String),
        finality: CitizenBlockFinality.finalized,
      ),
      runtimeSpecVersion: v['runtime_spec'] as int,
      runtimeTransactionVersion: v['runtime_transaction'] as int,
      checkedAtMillis: v['checked_at'] as int,
      prices: prices,
    );
  }
}

Map<String, Object?>? _identityJson(CitizenIdentityChainSnapshot? v) =>
    v == null
    ? null
    : {
        'cid': v.cidNumber,
        'account': base64Encode(v.accountId),
        'rev': v.bindRev,
        'voting': v.votingIdentity == null
            ? null
            : base64Encode(v.votingIdentity!),
        'candidate': v.candidateIdentity == null
            ? null
            : base64Encode(v.candidateIdentity!),
      };
CitizenIdentityChainSnapshot? _identityFrom(dynamic v) {
  if (v == null) {
    return null;
  }
  final a = base64Decode(v['account'] as String), rev = v['rev'] as int;
  if (a.length != 32 || rev <= 0) {
    throw const FormatException('绑定无效');
  }
  return CitizenIdentityChainSnapshot(
    cidNumber: v['cid'] as String,
    accountId: a,
    bindRev: rev,
    votingIdentity: v['voting'] == null
        ? null
        : base64Decode(v['voting'] as String),
    candidateIdentity: v['candidate'] == null
        ? null
        : base64Decode(v['candidate'] as String),
  );
}

Map<String, Object?>? _subscriptionJson(ChainSubscriptionState? s) => s == null
    ? null
    : {
        'kind': s.plan.kind,
        'level': s.plan.memberLevel,
        'tier': s.plan.tierId,
        'period': s.plan.billingPeriod,
        'started': s.startedAt,
        'charge': s.chargeAt,
        'charge_fen': s.chargeFen.toString(),
        'paid': s.paidUntil,
        'state': s.subState,
        'price': s.priceFen.toString(),
        'reason': s.suspendReason,
      };
ChainSubscriptionState? _subscriptionFrom(dynamic s) {
  if (s == null) {
    return null;
  }
  if (![
        'active',
        'cancelled',
        'terminated',
        'suspended',
        'issuerPaused',
      ].contains(s['state']) ||
      (s['paid'] as int) <= (s['charge'] as int)) {
    throw const FormatException('订阅无效');
  }
  return ChainSubscriptionState(
    plan: s['kind'] == 'platform'
        ? ChainSubscriptionPlan.platform(s['level'] as String)
        : ChainSubscriptionPlan.creator(
            s['tier'] as String,
            s['period'] as String,
          ),
    startedAt: s['started'] as int,
    chargeAt: s['charge'] as int,
    chargeFen: _amount(s['charge_fen']),
    paidUntil: s['paid'] as int,
    subState: s['state'] as String,
    priceFen: _amount(s['price']),
    suspendReason: s['reason'] as String?,
  );
}

BigInt _amount(dynamic v) {
  final n = BigInt.parse(v as String);
  if (n < BigInt.zero || n.bitLength > 128) {
    throw const FormatException('金额无效');
  }
  return n;
}

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  if (value is List) {
    return value.map(_canonical).toList();
  }
  return value;
}

// 读取并闭环核对CID登记、双向钱包绑定及链上身份快照。 / Read and check CID registration, two-way wallet binding and on-chain identity snapshot in a closed loop.

/// 由永久 CID 定位的链上公民身份快照。 / A snapshot of on-chain citizenship positioned by permanent CID.
///
/// CID 与钱包的双向绑定、CID 登记状态均已在读取阶段闭环校验;调用方不得再把 / The two-way binding of CID and the wallet and the registration status of CID have been checked in the closed loop in the reading stage; the caller shall no longer
/// 裸钱包或单向映射当作已注册 CID。 / Bare wallet or one-way mapping is regarded as a registered CID.
///
/// [votingIdentity] 为 `null` 表示**匿名已注册**:账户自助占了一个 CID 并双向绑定 / [votingIdentity] for `null` means **anonymous registered**: account self-service occupies a CID and binds in both directions
/// (`CidRegistry` Active),但链上无 `VotingIdentityByCid`(未经注册局线下升级)。 / (`CidRegistry` Active), but there is no `VotingIdentityByCid` on the chain (without offline upgrade of the registry).
/// 匿名态只暴露 `cid_number`,不得据此当投票/竞选公民。非空即投票身份已闭环校验。 / The anonymous state only exposes `cid_number`, and cannot be used as voting/running for citizens. The non-empty voting identity has been checked in a closed loop.
class CitizenIdentityChainSnapshot {
  const CitizenIdentityChainSnapshot({
    required this.cidNumber,
    required this.accountId,
    required this.bindRev,
    required this.votingIdentity,
    this.candidateIdentity,
    this.binding,
  });

  /// 已注册且绑定闭环的匿名 CID(无投票身份)。 / An anonymous CID (no voting identity) that has been registered and bound a closed loop.
  bool get isAnonymous => votingIdentity == null;

  final String cidNumber;
  final Uint8List accountId;

  /// CID 单调绑定版本；初绑为 1，每次换绑或撤销递增。 / CID monotonous binding version; the initial binding is 1, and each time you change or cancel the binding, it will increase.
  final int bindRev;
  final Uint8List? votingIdentity;
  final Uint8List? candidateIdentity;
  final CitizenBindingChainSnapshot? binding;
}

/// 某 CID 在同一 finalized 区块上的有效钱包绑定。 / A CID is a valid wallet binding on the same finalized block.
///
/// 该快照只表达“CID 当前由哪个钱包授权”，不把钱包提升为身份主键。 / This snapshot only expresses "which wallet is currently authorized by CID" and does not upgrade the wallet to the identity key.
class CitizenBindingChainSnapshot {
  const CitizenBindingChainSnapshot({
    this.block,
    required this.cidNumber,
    required this.accountId,
    required this.bindRev,
    this.backups = const [],
  });

  final String cidNumber;
  final Uint8List accountId;
  final int bindRev;
  final List<Uint8List> backups;
  List<Uint8List> get accounts => [accountId, ...backups];

  final CitizenBlockRef? block;

  String get accountIdText => citizenAccountIdFromBytes(accountId);
}

/// `Identity` 永久 CID 存储的统一读取器。 / A shared reader for permanent CID storage in the on-chain Identity module.
class CitizenIdentityChainReader {
  CitizenIdentityChainReader({
    CitizenSdk? chain,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
  }) : _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getRuntimeContext =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((_) => throw StateError('未配置getRuntimeContext')),
       _getStorageBatch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((CitizenBlockRef block, List<Uint8List> keys) =>
               throw StateError('未配置getStorageBatch')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage'));
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getRuntimeContext;
  final Future<List<Uint8List?>> Function(
    CitizenBlockRef block,
    List<Uint8List> keys,
  )
  _getStorageBatch;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;

  /// 按需解析一个CID的当前绑定；注册/换绑核验和CID转账复用同一准确块闭环。 / Analyze the current binding of a CID on demand; registration/rebinding verification and CID transfer reuse the same accurate block closed loop.
  Future<CitizenBindingChainSnapshot?> readBindingByCidNumber(
    String cidNumber, {
    CitizenBlockRef? at,
    CitizenRuntimeContext? runtime,
  }) async {
    final cid = _normalizeCidNumber(cidNumber);
    final block = at ?? runtime?.block ?? await _getFinalizedHead();
    final context = runtime ?? await _getRuntimeContext(block);
    if (block.finality != CitizenBlockFinality.finalized ||
        context.block.hash != block.hash ||
        context.block.number != block.number) {
      throw StateError('CID 绑定读取需要同一最终区块的 Runtime');
    }
    final key = (scale: encodeBoundedBytes(utf8.encode(cid)));
    final rows = await _getStorageBatch(block, [
      context.storageKey('Identity', 'AccountIdByCid', [key]),
      context.storageKey('Identity', 'CidRegistry', [key]),
      context.storageKey('Identity', 'BindingRevisionByCid', [key]),
      _backupAccountsKey(key.scale),
    ]);
    final account = rows[0], revision = _decodeU64(rows[2]);
    if (account == null ||
        account.length != 32 ||
        !cidRecordIsActive(rows[1]) ||
        revision <= 0) {
      return null;
    }
    final backups = _decodeBackups(account, rows[3]);
    final reverse = await _getStorageBatch(block, [
      for (final member in [account, ...backups])
        context.storageKey('Identity', 'CidByAccountId', [member]),
    ]);
    if (reverse.length != backups.length + 1 ||
        reverse.any((value) => decodeCidNumber(value) != cid)) {
      return null;
    }
    return CitizenBindingChainSnapshot(
      cidNumber: cid,
      accountId: account,
      bindRev: revision,
      block: block,
      backups: backups,
    );
  }

  /// 按规范账户 ID 读取身份闭环,区分**纯访客 / 匿名已注册 / 投票 / 竞选**。 / Read the identity closed loop according to the standard account ID to distinguish between **pure visitors / anonymous registered / voting / campaign **.
  ///
  /// 顺序固定为:`CidByAccountId` → `CidRegistry` Active → `AccountIdByCid` / The order is fixed as: `CidByAccountId` → `CidRegistry` Active → `AccountIdByCid`
  /// 反向一致(**绑定闭环**)→ `VotingIdentityByCid`;竞选再读 `CandidateIdentityByCid`。 / Reverse consistency (**binding closed loop**) → `VotingIdentityByCid`; Read `CandidateIdentityByCid` again for election.
  /// - `CidByAccountId` 无、或绑定不闭环(反向错配 / 非 Active)→ 返回 `null` / - `CidByAccountId` No, or binding closed loop (reverse mismatch / non-Active) → return `null`
  ///   (**纯访客**,可自助占号)。 / (**Pure visitors**, can be self-serviced).
  /// - 绑定闭环但无 `VotingIdentityByCid`(或其布局损坏)→ 返回 `isAnonymous` 快照 / - Binding closed loop but no `VotingIdentityByCid` (or its layout is damaged) → return `isAnonymous` snapshot
  ///   (**匿名已注册**,只带 `cid_number`)。布局损坏归匿名是 fail-closed 的**安全降级** / (**Anonymous has been registered**, only with `cid_number`). Layout damage attributed to anonymity is a fail-closed **safe downgrade**
  ///   (降到匿名而非误升成投票公民)。 / (Degraded to anonymous instead of being mistakenly promoted to voting citizens).
  /// - 绑定闭环 + 合法 `VotingIdentityByCid` → **投票**;再有合法 candidate → **竞选**。 / - Binding closed loop + legal `VotingIdentityByCid` → **Vote**; then there is a legal candidate → **election**.
  Future<CitizenIdentityChainSnapshot?> readByAccountId(
    String accountIdText, {
    CitizenBlockRef? at,
  }) async {
    final accountId = citizenAccountIdBytes(accountIdText);

    // 同一次身份判断必须锚定同一个 finalized 区块，避免 CID 映射与身份值跨块混读。 / The same identity judgment must be anchored to the same finalized block to avoid mixed reading of CID mapping and identity value across blocks.
    final finalized = at ?? await _getFinalizedHead();
    final context = await _getRuntimeContext(finalized);

    final cidByAccountIdKey = context.storageKey(
      'Identity',
      'CidByAccountId',
      [accountId],
    );
    final cidRaw = await _getStorage(finalized, cidByAccountIdKey);
    final cidNumber = decodeCidNumber(cidRaw);
    if (cidNumber == null) return null;

    final cidScale = (scale: encodeBoundedBytes(utf8.encode(cidNumber)));
    final accountIdByCidKey = context.storageKey(
      'Identity',
      'AccountIdByCid',
      [cidScale],
    );
    final cidRegistryKey = context.storageKey(
      'Identity',
      'CidRegistry',
      [cidScale],
    );
    final votingKey = context.storageKey(
      'Identity',
      'VotingIdentityByCid',
      [cidScale],
    );
    final candidateKey = context.storageKey(
      'Identity',
      'CandidateIdentityByCid',
      [cidScale],
    );
    final bindingRevisionKey = context.storageKey(
      'Identity',
      'BindingRevisionByCid',
      [cidScale],
    );
    final keys = <Uint8List>[
      accountIdByCidKey,
      cidRegistryKey,
      votingKey,
      candidateKey,
      bindingRevisionKey,
      _backupAccountsKey(cidScale.scale),
    ];
    final rows = await _getStorageBatch(finalized, keys);
    final boundAccountId = rows[0];
    final cidRecord = rows[1];
    final votingIdentity = rows[2];
    final candidateIdentity = rows[3];
    final bindRev = _decodeU64(rows[4]);
    // 绑定闭环:AccountIdByCid 反向一致 + CidRegistry Active。不闭环(反查为空/错配/ / Binding closed loop: AccountIdByCid reverse consistency + CidRegistry Active. No closed loop (reverse check is empty/mismatch/
    // 非 Active)= 该账户没有有效 CID → 纯访客兜底(可重新占号,链上残留绑定占号时再拒)。 / a non-Active status means this account has no valid CID, so use the guest fallback. It may claim a CID again; residual on-chain bindings are rejected during claiming.
    if (boundAccountId == null ||
        boundAccountId.length != accountId.length ||
        !cidRecordIsActive(cidRecord) ||
        bindRev <= 0) {
      return null;
    }
    final backups = _decodeBackups(boundAccountId, rows[5]);
    final accounts = [boundAccountId, ...backups];
    if (!accounts.any((member) => _sameBytes(member, accountId))) return null;
    final others = accounts.where((member) => !_sameBytes(member, accountId));
    if (others.isNotEmpty) {
      final reverse = await _getStorageBatch(finalized, [
        for (final member in others)
          context.storageKey('Identity', 'CidByAccountId', [member]),
      ]);
      if (reverse.length != others.length ||
          reverse.any((value) => decodeCidNumber(value) != cidNumber)) {
        return null;
      }
    }
    final binding = CitizenBindingChainSnapshot(
      cidNumber: cidNumber, accountId: boundAccountId, bindRev: bindRev,
      block: finalized, backups: backups,
    );

    // CID 闭环成立。VotingIdentity 键不存在或布局损坏 → 匿名已注册(安全降级,只暴露 CID)。 / CID closed loop is established. VotingIdentity key does not exist or the layout is damaged → Anonymous has been registered (secure downgrade, only CID is exposed).
    if (votingIdentity == null ||
        !votingIdentityLayoutIsValid(votingIdentity)) {
      return CitizenIdentityChainSnapshot(
        cidNumber: cidNumber,
        accountId: accountId,
        bindRev: bindRev,
        votingIdentity: null,
        candidateIdentity: null,
        binding: binding,
      );
    }

    // 合法投票身份;竞选身份布局非法时降级为纯投票(不误升竞选)。 / Legal voting status; downgraded to pure voting when the layout of campaign status is illegal (no mistakenly promoted to the election).
    return CitizenIdentityChainSnapshot(
      cidNumber: cidNumber,
      accountId: accountId,
      bindRev: bindRev,
      votingIdentity: votingIdentity,
      binding: binding,
      candidateIdentity:
          candidateIdentity != null &&
              candidateIdentityLayoutIsValid(candidateIdentity)
          ? candidateIdentity
          : null,
    );
  }

  Future<CitizenIdentityChainSnapshot?> readByCidNumber(
    String cid, {
    CitizenBlockRef? at,
  }) async {
    final block = at ?? await _getFinalizedHead();
    final binding = await readBindingByCidNumber(cid, at: block);
    if (binding == null) return null;
    final identity = await readByAccountId(binding.accountIdText, at: block);
    if (identity?.cidNumber != cid) return null;
    return identity;
  }

  // 查询固定的 Blake2_128Concat 存储键；旧区块没有副账户存储时返回空值。 / Query the fixed storage key; older blocks without backup storage return null.
  static Uint8List _backupAccountsKey(Uint8List cidScale) => Uint8List.fromList([
    ...CitizenScale.storagePrefix('Identity', 'BackupAccountsByCid'),
    ...CitizenScale.blake2b128(cidScale),
    ...cidScale,
  ]);

  static List<Uint8List> _decodeBackups(Uint8List main, Uint8List? raw) {
    if (raw == null) return const [];
    if (raw.length != 64) throw const FormatException('CID 副账户编码无效');
    final first = Uint8List.sublistView(raw, 0, 32);
    final second = Uint8List.sublistView(raw, 32);
    if (_sameBytes(main, first) || _sameBytes(main, second) ||
        _sameBytes(first, second)) {
      throw const FormatException('CID 绑定账户重复');
    }
    return [first, second];
  }

  static Uint8List encodeBoundedBytes(List<int> value) {
    if (value.isEmpty || value.length > 32) {
      throw const FormatException('CID 长度不合法');
    }
    return Uint8List.fromList([
      ...CitizenScale.compact(value.length),
      ...value,
    ]);
  }

  static String _normalizeCidNumber(String cidNumber) {
    final normalized = cidNumber.trim();
    final bytes = utf8.encode(normalized);
    if (bytes.isEmpty || bytes.length > 32) {
      throw const FormatException('CID 长度不合法');
    }
    return normalized;
  }

  static String? decodeCidNumber(Uint8List? data) {
    if (data == null) return null;
    try {
      final value = _readBoundedBytes(data, 0, 32);
      if (value.nextOffset != data.length) return null;
      final cid = utf8.decode(value.bytes, allowMalformed: false).trim();
      return cid.isEmpty ? null : cid;
    } catch (_) {
      return null;
    }
  }

  static int _decodeU64(Uint8List? data) {
    if (data == null || data.length != 8) return 0;
    return CitizenScale.readUnsigned(data, 0, 8).toSigned(64).toInt();
  }

  /// 解码 `CidRecord` 到 status 字段；只接受 `Active = 0`。 / Decode `CidRecord` to the status field; only `Active = 0` is accepted.
  ///
  /// 严格区分「解析成功但没有有效登记」与「读不准」,绝不把后者压成未注册: / Strictly distinguish between "successful analysis but no valid registration" and "inaccurate reading", and never suppress the latter as unregistered:
  /// - 记录不存在、状态为 `Revoked`、状态与 `revoked_at` 自相矛盾 → `false` / - The record does not exist, the status is `Revoked`, and the status contradicts `revoked_at` → `false`
  ///   (结论可信:该 CID 确实没有有效登记)。 / (The conclusion is credible: the CID is indeed not registered effectively).
  /// - SCALE 布局无法解析(截断 / 长度非法 / 尾随字节)→ 抛 [FormatException], / - SCALE layout cannot be parsed (truncated / illegal length / tailing byte) → throw [FormatException],
  ///   交调用方按链读失败处理(门禁落 queryFailed 让用户重试)。吞成 `false` 会让 / The caller is processed according to the chain read failure (gate control drop queryFailed and let the user try again). Swallowing into `false` will make
  ///   解析器与链端结构不同步时全体用户静默变访客。 / When the parser is not synchronized with the chain structure, all users silently turn into visitors.
  ///
  /// `residence_province_code` / `residence_city_code` 恒为空:创世 / `residence_province_code` / `residence_city_code` Hengweikong: Genesis
  /// `initial_cid_bindings`、`self_occupy_cid` 与注册局占号都写 / `initial_cid_bindings`, `self_occupy_cid` and the registry account are all written
  /// `AreaCodeBound::default()`,换绑只 clone 旧值。故必须 `allowEmpty: true`。 / `AreaCodeBound::default()`, change the binding only clone old value. Therefore, it must be `allowEmpty: true`.
  static bool cidRecordIsActive(Uint8List? data) {
    if (data == null) return false;
    var offset = _readBoundedBytes(data, 0, 32).nextOffset;
    offset += 32; // 身份承诺值 / commitment
    if (offset > data.length) {
      throw const FormatException('CidRecord commitment 越界');
    }
    offset = _readBoundedBytes(data, offset, 16, allowEmpty: true).nextOffset;
    offset = _readBoundedBytes(data, offset, 16, allowEmpty: true).nextOffset;
    // status(1) + registered_at(4) + revoked_at 标记(1) 必须齐全。 / Status(1) + registered_at(4) + revoked_at tag (1) must be complete.
    if (offset + 1 + 4 + 1 > data.length) {
      throw const FormatException('CidRecord 尾部截断');
    }
    if (data[offset] != 0) return false; // CidRecordStatus::Revoked
    offset += 1 + 4;
    switch (data[offset]) {
      case 0: // 无撤销块号：revoked_at = None / revoked_at = None
        if (offset + 1 != data.length) {
          throw const FormatException('CidRecord 尾随字节非法');
        }
        return true;
      case 1: // 存在撤销块号：revoked_at = Some(BlockNumber) / revoked_at = Some(BlockNumber)
        if (offset + 1 + 4 != data.length) {
          throw const FormatException('CidRecord 尾随字节非法');
        }
        // Active 却带撤销块号:自相矛盾,fail-closed 判非 Active。 / Active but with revocation block number: self-contradictory, fail-closed is judged as not Active.
        return false;
      default:
        throw const FormatException('CidRecord revoked_at 标记非法');
    }
  }

  /// 校验 `VotingIdentity<BlockNumber>` 的最终 SCALE 布局，不接受截断或尾随字节。 / Check the final SCALE layout of `VotingIdentity<BlockNumber>`, and do not accept truncated or tailing bytes.
  static bool votingIdentityLayoutIsValid(Uint8List data) {
    try {
      if (data.length < 9) return false;
      final validFrom = _readU32Le(data, 0);
      final validUntil = _readU32Le(data, 4);
      if (!_isValidDateInt(validFrom) || !_isValidDateInt(validUntil)) {
        return false;
      }
      if (data[8] != 0 && data[8] != 1) return false;
      var offset = 9;
      offset = _readBoundedBytes(data, offset, 16, allowEmpty: true).nextOffset;
      offset = _readBoundedBytes(data, offset, 16, allowEmpty: true).nextOffset;
      offset = _readBoundedBytes(data, offset, 16, allowEmpty: true).nextOffset;
      return offset + 4 == data.length;
    } catch (_) {
      return false;
    }
  }

  /// 校验 `CandidateIdentity<BlockNumber>` 的最终 SCALE 布局。 / Check the final SCALE layout of `CandidateIdentity<BlockNumber>`.
  static bool candidateIdentityLayoutIsValid(Uint8List data) {
    try {
      var offset = 0;
      for (var index = 0; index < 3; index++) {
        offset = _readBoundedBytes(
          data,
          offset,
          16,
          allowEmpty: true,
        ).nextOffset;
      }
      final familyName = _readBoundedBytes(data, offset, 128);
      offset = familyName.nextOffset;
      final givenName = _readBoundedBytes(data, offset, 128);
      offset = givenName.nextOffset;
      if (offset + 1 + 4 + 4 != data.length) return false;
      if (data[offset] != 0 && data[offset] != 1) return false;
      final birthDate = _readU32Le(data, offset + 1);
      return _isValidDateInt(birthDate);
    } catch (_) {
      return false;
    }
  }

  static ({Uint8List bytes, int nextOffset}) _readBoundedBytes(
    Uint8List data,
    int offset,
    int maxLength, {
    bool allowEmpty = false,
  }) {
    final (length, width) = CitizenScale.readCompact(data, offset);
    if (width != 1) {
      throw const FormatException('当前身份键只允许短 Compact 长度');
    }
    final start = offset + width;
    final end = start + length;
    if ((!allowEmpty && length == 0) ||
        length > maxLength ||
        end > data.length) {
      throw const FormatException('BoundedVec 长度不合法');
    }
    return (bytes: Uint8List.sublistView(data, start, end), nextOffset: end);
  }

  static int _readU32Le(Uint8List data, int offset) =>
      CitizenScale.readUnsigned(data, offset, 4).toInt();

  static bool _isValidDateInt(int value) {
    final year = value ~/ 10000;
    final month = (value % 10000) ~/ 100;
    final day = value % 100;
    if (year < 1900 || month < 1 || month > 12 || day < 1 || day > 31) {
      return false;
    }
    final date = DateTime.utc(year, month, day);
    return date.year == year && date.month == month && date.day == day;
  }

  static bool _sameBytes(Uint8List left, Uint8List right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }
}
