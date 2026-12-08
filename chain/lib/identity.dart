// 闭环核对 CID 登记、双向钱包绑定和链上身份。

import 'dart:convert';
import 'dart:typed_data';

import 'package:citizen_system/sdk.dart';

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
    final rows = await _getStorageBatch(block, context.cidBindingKeys(cid));
    final binding = context.decodeCidBinding(rows);
    if (binding == null) return null;
    final account = binding.account;
    final backups = binding.backups;
    final reverse = await _getStorageBatch(block, [
      for (final member in [account, ...backups])
        context.storageKey('Identity', 'CidByAccountId', [member]),
    ]);
    if (!context.verifyCidBinding(cid, backups.length + 1, reverse)) {
      return null;
    }
    return CitizenBindingChainSnapshot(
      cidNumber: cid,
      accountId: account,
      bindRev: binding.revision,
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

    final cidByAccountIdKey = context.storageKey('Identity', 'CidByAccountId', [
      accountId,
    ]);
    final cidRaw = await _getStorage(finalized, cidByAccountIdKey);
    final cidNumber = decodeCidNumber(cidRaw);
    if (cidNumber == null) return null;

    final cidScale = (scale: encodeBoundedBytes(utf8.encode(cidNumber)));
    final accountIdByCidKey = context.storageKey('Identity', 'AccountIdByCid', [
      cidScale,
    ]);
    final cidRegistryKey = context.storageKey('Identity', 'CidRegistry', [
      cidScale,
    ]);
    final votingKey = context.storageKey('Identity', 'VotingIdentityByCid', [
      cidScale,
    ]);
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
      cidNumber: cidNumber,
      accountId: boundAccountId,
      bindRev: bindRev,
      block: finalized,
      backups: backups,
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
  static Uint8List _backupAccountsKey(Uint8List cidScale) =>
      Uint8List.fromList([
        ...CitizenScale.storagePrefix('Identity', 'BackupAccountsByCid'),
        ...CitizenScale.blake2b128(cidScale),
        ...cidScale,
      ]);

  static List<Uint8List> _decodeBackups(Uint8List main, Uint8List? raw) {
    if (raw == null) return const [];
    if (raw.length != 64) throw const FormatException('CID 副账户编码无效');
    final first = Uint8List.sublistView(raw, 0, 32);
    final second = Uint8List.sublistView(raw, 32);
    if (_sameBytes(main, first) ||
        _sameBytes(main, second) ||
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
