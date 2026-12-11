// 构造链上快照、读取端及内存缓存测试替身。


import 'package:citizen_chain/service.dart';
import 'package:citizen_system/sdk.dart';

// 提供链数据读模型和存储的受控测试输入。 / Provide chain data reading model and stored controlled test input.

const cidA = 'CN220-CTZN2-100000001-2026', cidB = 'CN220-CTZN2-100000002-2026';
String account(int byte) => '0x${byte.toRadixString(16).padLeft(2, '0') * 32}';
String hash(int n) => '0x${n.toRadixString(16).padLeft(64, '0')}';
CitizenBlockRef block(int n) => CitizenBlockRef(
  hash: hash(n),
  number: BigInt.from(n),
  finality: CitizenBlockFinality.finalized,
);
ChainDataSnapshot snapshot(
  CitizenBlockRef b,
  String owner, {
  Set<String> citizens = const {},
  int? now,
  String? cidNumber,
  int bindRev = 1,
  String? genesisHash,
  int runtimeSpecVersion = 1,
  int runtimeTransactionVersion = 4,
}) {
  final cid = cidNumber ?? (owner == account(1) ? cidA : cidB);
  ChainCitizenData person(String key) => ChainCitizenData(
    cidNumber: key,
    identity: CitizenIdentityChainSnapshot(
      cidNumber: key,
      accountId: citizenAccountIdBytes(owner),
      bindRev: bindRev,
      votingIdentity: null,
    ),
  );
  return ChainDataSnapshot(
    genesisHash: genesisHash ?? hash(0),
    accountId: owner,
    block: b,
    chainNowMs: now ?? 1000 + b.number.toInt(),
    ownCid: cid,
    citizens: {
      for (final key in {...citizens, cid}) key: person(key),
    },
    runtimeSpecVersion: runtimeSpecVersion,
    runtimeTransactionVersion: runtimeTransactionVersion,
  );
}

class Reader extends ChainDataReader {
  Reader()
    : super(
        getRuntimeContext: (_) async => throw StateError('unused'),
        getStorageBatch: (_, _) async => throw StateError('unused'),
      );
  final calls = <(String, int)>[];
  Future<ChainDataSnapshot> Function(
    String,
    CitizenBlockRef,
    Set<String>,
    Set<String>,
  )?
  behavior;
  @override
  Future<ChainDataSnapshot> read({
    required String genesisHash,
    required String accountId,
    required CitizenBlockRef block,
    Set<String> citizens = const {},
    ({String cidNumber, CitizenIdentityChainSnapshot? snapshot})? localIdentity,
  }) async {
    calls.add((accountId, block.number.toInt()));
    final data = behavior != null
        ? await behavior!(accountId, block, citizens, const {})
        : snapshot(block, accountId, citizens: citizens, genesisHash: genesisHash);
    return ChainDataSnapshot(
      genesisHash: data.genesisHash,
      accountId: data.accountId,
      block: data.block,
      chainNowMs: data.chainNowMs,
      ownCid: data.ownCid,
      citizens: data.citizens,
      runtimeSpecVersion: data.runtimeSpecVersion,
      runtimeTransactionVersion: data.runtimeTransactionVersion,
    );
  }
}

class Store implements ChainDataStore {
  final writes = <ChainDataSnapshot>[];
  ChainDataSnapshot? cached;
  @override
  Future<ChainDataSnapshot?> read(String genesis, String account) async =>
      cached?.accountId == account && cached?.genesisHash == genesis
      ? cached
      : null;
  @override
  Future<void> write(ChainDataSnapshot value, bool Function() current) async {
    if (current()) {
      writes.add(value);
    }
  }
}

Future<void> flush() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
