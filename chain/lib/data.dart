// 定义同一最终块的展示模型、缓存编码与内容比较。

import 'dart:convert';
import 'package:citizen_system/sdk.dart';

import 'identity.dart';

// 定义带最终块锚点的公民身份快照。

final class ChainCitizenData {
  const ChainCitizenData({required this.cidNumber, required this.identity});
  final String cidNumber;
  final CitizenIdentityChainSnapshot? identity;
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
    this.runtimeSpecVersion,
    this.runtimeTransactionVersion,
  }) : citizens = Map.unmodifiable(citizens);
  final String genesisHash;
  final String accountId;
  final CitizenBlockRef block;
  final int chainNowMs;
  final String? ownCid;
  final Map<String, ChainCitizenData> citizens;
  final int? runtimeSpecVersion;
  final int? runtimeTransactionVersion;
  ChainCitizenData? get own => citizens[ownCid];
  String? identityLevel(String cid) =>
      citizens[cid]?.identityLevelAt(chainNowMs);

  /// 徽章展示已登记的身份类型，资格仍使用 identityLevel。
  String? identityBadgeLevel(String cid) {
    final identity = citizens[cid]?.identity;
    final voting = identity?.votingIdentity;
    if (voting == null ||
        !CitizenIdentityChainReader.votingIdentityLayoutIsValid(voting)) {
      return null;
    }
    final candidate = identity?.candidateIdentity;
    return candidate != null &&
            CitizenIdentityChainReader.candidateIdentityLayoutIsValid(candidate)
        ? 'candidate'
        : 'voting';
  }

  // 最终高度和时间变化本身不引起数据库重写；到期造成的业务变化必须通知。 / The final height and time changes themselves do not cause database rewriting; business changes caused by expiration must be notified.
  String get contentKey => jsonEncode(
    _canonical({
      ...toJson()
        ..remove('block')
        ..remove('chain_now'),
      'identity_levels': {
        for (final cid in citizens.keys) cid: identityLevel(cid),
      },
    }),
  );
  Map<String, Object?> toJson() => {
    'schema': 2,
    'genesis': genesisHash,
    'account': accountId,
    'block': {'hash': block.hash, 'number': block.number.toString()},
    'chain_now': chainNowMs,
    'own_cid': ownCid,
    'runtime_spec': runtimeSpecVersion,
    'runtime_transaction': runtimeTransactionVersion,
    'citizens': {
      for (final e in citizens.entries)
        e.key: {'identity': _identityJson(e.value.identity)},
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
      citizens[e.key] = ChainCitizenData(cidNumber: e.key, identity: identity);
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
      runtimeSpecVersion: v['runtime_spec'] as int?,
      runtimeTransactionVersion: v['runtime_transaction'] as int?,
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
