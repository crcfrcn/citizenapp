// 验证身份交易构造、准备及最终结果处理。 / Verify the structure, preparation and final result processing of identity transactions.

import 'dart:typed_data';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_sdk/test/fixture.dart';
import 'package:citizen_testing/sdk.dart';
import 'package:citizen_user/identity/transaction.dart' show CitizenIdentityTransaction;
import 'package:flutter_test/flutter_test.dart';

// 验证自助占号和换绑SCALE布局、完整授权域及版本绑定。 / Verify the self-service account and rebind SCALE layout, complete authorization domain and version binding.

CitizenIdentityTransaction _transaction(TestChainReads chain) => (() {
  final reads0 = TestTransactionCalls();
  return CitizenIdentityTransaction(
    getFinalizedHead: chain.getFinalizedHead,
    getRuntimeContext: CitizenSdkTestFixture.runtimeContext,
    getGenesisHash: chain.getGenesisHash,
    getStorageBatch: chain.getStorageBatch,
    prepareTransaction: reads0.prepareTransaction,
    executePreparedTransaction: reads0.executePreparedTransaction,
    cancelPreparedTransactionExecution:
        reads0.cancelPreparedTransactionExecution,
    consumePreparedTransactionQrResponse:
        reads0.consumePreparedTransactionQrResponse,
  );
})();

CitizenBlockRef _finalized(String hash, [int number = 88]) => CitizenBlockRef(
  hash: hash,
  number: BigInt.from(number),
  finality: CitizenBlockFinality.finalized,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestCitizenSdkHarness();
  late CitizenRuntimeContext runtime;
  setUpAll(() async {
    runtime = await CitizenSdkTestFixture.runtimeContext(
      _finalized('0x${'01' * 32}'),
    );
  });

  // 采用链端 CTZN 金标号做样本(26 字节 ASCII)。 / Use the chain-end CTZN golden fixtures number as a sample (26-byte ASCII).
  const cid = 'CN951-CTZN1-539598435-2026';
  final cidBytes = Uint8List.fromList(cid.codeUnits);
  // 26 < 64 ⇒ 单字节 SCALE compact = len << 2 = 104。 / 26 < 64 ⇒ Single byte SCALE compact = len << 2 = 104.
  const compactCid = 26 << 2; // 0x68

  group('self_occupy_cid call data', () {
    final backupOne = Uint8List.fromList(List<int>.filled(32, 0x33));
    final backupTwo = Uint8List.fromList(List<int>.filled(32, 0x44));
    final backups = ['0x${'33' * 32}', '0x${'44' * 32}'];
    final sigOne = Uint8List.fromList(List<int>.filled(64, 0xAB));
    final sigTwo = Uint8List.fromList(List<int>.filled(64, 0xCD));
    final signatures = [sigOne, sigTwo];
    final expires = BigInt.from(0x01020304);

    test('主账户一次提交两个副账户地址、期限和签名', () async {
      final call = CitizenIdentityTransaction.buildSelfOccupyCidCall(
        cid,
        runtime: runtime,
        backups: backups,
        signatures: signatures,
        expiresAt: expires,
      );
      expect(call, <int>[
        10, 5, compactCid, ...cidBytes,
        ...backupOne, ...backupTwo,
        4, 3, 2, 1, 0, 0, 0, 0,
        1, 1, ...sigOne,
        1, 1, ...sigTwo,
      ]);
    });

    test('空 / 超 32 字节 cid 被拒', () async {
      expect(
        () => CitizenIdentityTransaction.buildSelfOccupyCidCall(
          '',
          runtime: runtime,
          backups: backups,
          signatures: signatures,
          expiresAt: expires,
        ),
        throwsArgumentError,
      );
      expect(
        () => CitizenIdentityTransaction.buildSelfOccupyCidCall(
          'X' * 33,
          runtime: runtime,
          backups: backups,
          signatures: signatures,
          expiresAt: expires,
        ),
        throwsArgumentError,
      );
    });
  });

  group('self_rebind_cid_account_id call data', () {
    final sig = Uint8List(64)..fillRange(0, 64, 0xAB);
    final revision = BigInt.from(0x01020304);

    test('布局 [10,9,cid,slot,revision:u64LE,sig]', () async {
      final call = CitizenIdentityTransaction.buildSelfRebindCidAccountCall(
        runtime: runtime,
        cidNumber: cid,
        expectedBindingRevision: revision,
        slot: 2,
        currentAccountSignature: sig,
      );
      expect(call.sublist(0, 2), <int>[10, 9]);
      expect(call[2], compactCid);
      expect(call.sublist(3, 3 + 26), cidBytes);
      expect(call[3 + 26], 2);
      const revisionStart = 4 + 26;
      expect(call.sublist(revisionStart, revisionStart + 8), <int>[
        0x04,
        0x03,
        0x02,
        0x01,
        0,
        0,
        0,
        0,
      ]);
      const sigStart = revisionStart + 8;
      expect(call.sublist(sigStart, sigStart + 2), <int>[0x01, 0x01]);
      expect(call.sublist(sigStart + 2), sig);
      expect(call.length, sigStart + 2 + 64);
    });

    test('非 64 字节签名或越界 u64 被拒', () async {
      expect(
        () => CitizenIdentityTransaction.buildSelfRebindCidAccountCall(
          runtime: runtime,
          cidNumber: cid,
          expectedBindingRevision: revision,

          currentAccountSignature: Uint8List(63),
        ),
        throwsArgumentError,
      );
      expect(
        () => CitizenIdentityTransaction.buildSelfRebindCidAccountCall(
          runtime: runtime,
          cidNumber: cid,
          expectedBindingRevision: BigInt.one << 64,

          currentAccountSignature: sig,
        ),
        throwsArgumentError,
      );
    });
  });

  group('rebind 完整授权与原摘要', () {
    final genesisHash = Uint8List.fromList(List<int>.filled(32, 0x22));
    const currentAccount =
        '0x3333333333333333333333333333333333333333333333333333333333333333';
    const newAccount =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    final currentAccountBytes = Uint8List.fromList(List<int>.filled(32, 0x33));
    final newAccountBytes = Uint8List.fromList(List<int>.filled(32, 0x11));
    final revision = BigInt.from(0x01020304);

    test('op=0x11 且字段逐字节对齐 CidRebindAuthorization SCALE', () async {
      final authorization = CitizenIdentityTransaction.buildRebindAuthorization(
        genesisHash: genesisHash,
        cidNumber: cid,
        currentAccountId: currentAccount,
        newAccountId: newAccount,
        expectedBindingRevision: revision,
      );
      expect(kOpSignCidRebind, 0x11);
      expect(authorization.length, 133);

      final payload = <int>[
        1,
        ...genesisHash,
        compactCid,
        ...cidBytes,
        0,
        ...currentAccountBytes,
        ...newAccountBytes,
        0x04,
        0x03,
        0x02,
        0x01,
        0,
        0,
        0,
        0,
      ];
      final expected = (await CitizenSdk.encodePayload(
        CitizenSigningPayload.message(
          opTag: kOpSignCidRebind,
          scalePayload: Uint8List.fromList(payload),
        ),
      ));
      expect(authorization, payload);
      final digest = await CitizenSdk.encodePayload(
        CitizenSigningPayload.message(
          opTag: kOpSignCidRebind,
          scalePayload: authorization,
        ),
      );
      expect(digest, expected);
      expect(
        digest.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(),
        '4b6fc09ba6ff144008ed1e729f9488cbc8f1c33791f53a8bdbd8645bcf13d77d',
      );
    });

    test('创世/当前账户/revision 任一变化均改变完整授权', () async {
      Uint8List authorization({
        Uint8List? genesis,
        String? old,
        BigInt? revisionValue,
      }) => CitizenIdentityTransaction.buildRebindAuthorization(
        genesisHash: genesis ?? genesisHash,
        cidNumber: cid,
        currentAccountId: old ?? currentAccount,
        newAccountId: newAccount,
        expectedBindingRevision: revisionValue ?? revision,
      );

      final baseline = authorization();
      expect(authorization(genesis: Uint8List(32)..[0] = 1), isNot(baseline));
      expect(authorization(old: '0x${'44' * 32}'), isNot(baseline));
      expect(
        authorization(revisionValue: revision + BigInt.one),
        isNot(baseline),
      );
    });

    test('非法 newAccountId 文本被拒', () {
      // 完整授权在交付签名端前同步拒绝非法账户。 / Full authorization rejects illegal accounts synchronously before delivering the signature terminal.
      expect(
        () => CitizenIdentityTransaction.buildRebindAuthorization(
          genesisHash: genesisHash,
          cidNumber: cid,
          currentAccountId: currentAccount,
          newAccountId: 'not-hex',
          expectedBindingRevision: revision,
        ),
        throwsArgumentError,
      );
    });
  });

  test('换绑上下文同块读取当前账户与revision，不读取区块时间', () async {
    final rpc = _RebindContextChain();
    final context = await _transaction(
      rpc,
    ).fetchSelfRebindAuthorizationContext(cid);

    expect(context.genesisHash, Uint8List.fromList(List<int>.filled(32, 0x22)));
    expect(context.currentAccountId, '0x${'33' * 32}');
    expect(context.expectedBindingRevision, BigInt.from(7));
    expect(rpc.readBlockHashes, List<String>.filled(5, '0x${'55' * 32}'));
    expect(rpc.storageKeys.toSet().length, 5);
    expect(rpc.batchCalls, 2);
  });

  test('revision=u64::MAX 在生成签名前 fail-closed', () async {
    final rpc = _RebindContextChain(revision: (BigInt.one << 64) - BigInt.one);
    await expectLater(
      _transaction(rpc).fetchSelfRebindAuthorizationContext(cid),
      throwsA(isA<StateError>()),
    );
  });

  group('finalized 目标绑定后置核验', () {
    const newAccount =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    const blockHash =
        '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

    test('账户与 revision 精确命中才通过', () async {
      final rpc = _FinalizedBindingChain(accountByte: 0x11, revision: 8);
      await expectLater(
        _transaction(rpc).verifyFinalizedBindingState(
          cidNumber: cid,
          expectedAccountId: newAccount,
          expectedBindingRevision: BigInt.from(8),
          finalizedBlock: _finalized(blockHash),
        ),
        completes,
      );
      expect(rpc.readBlockHashes, List<String>.filled(5, blockHash));
      expect(rpc.batchCalls, 2);
    });

    test('extrinsic 已 finalized 但绑定仍是此前账户/此前 revision 时拒绝', () async {
      final rpc = _FinalizedBindingChain(accountByte: 0x33, revision: 7);
      await expectLater(
        _transaction(rpc).verifyFinalizedBindingState(
          cidNumber: cid,
          expectedAccountId: newAccount,
          expectedBindingRevision: BigInt.from(8),
          finalizedBlock: _finalized(blockHash),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('目标账户已变但 revision 没有精确推进时拒绝', () async {
      final rpc = _FinalizedBindingChain(accountByte: 0x11, revision: 7);
      await expectLater(
        _transaction(rpc).verifyFinalizedBindingState(
          cidNumber: cid,
          expectedAccountId: newAccount,
          expectedBindingRevision: BigInt.from(8),
          finalizedBlock: _finalized(blockHash),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('首次占号核对主账户、两个副账户和 revision=1', () async {
      final rpc = _FinalizedBindingChain(
        accountByte: 0x11,
        revision: 1,
        backupBytes: [0x33, 0x44],
      );
      await expectLater(
        _transaction(rpc).verifyFinalizedBindingState(
          cidNumber: cid,
          expectedAccountId: newAccount,
          expectedBackups: ['0x${'33' * 32}', '0x${'44' * 32}'],
          expectedBindingRevision: BigInt.one,
          finalizedBlock: _finalized(blockHash),
        ),
        completes,
      );
    });
  });
}

const _fixtureCid = 'CN951-CTZN1-539598435-2026';

Uint8List _activeCidRecord() => Uint8List.fromList([
  4, 0x41, // 单字节注册局代号。 / One-byte registrar code.
  ...List<int>.filled(32, 0),
  0, 0, // 空地区码。 / Empty area codes.
  0, 1, 0, 0, 0, 0, // Active，登记块 1，无撤销。 / Active, block 1, no revocation.
]);

Uint8List _reverseCid() => Uint8List.fromList([
  _fixtureCid.length << 2,
  ..._fixtureCid.codeUnits,
]);

class _RebindContextChain extends TestChainReads {
  _RebindContextChain({BigInt? revision})
    : revision = revision ?? BigInt.from(7);

  final BigInt revision;
  int _readIndex = 0;
  final List<String> readBlockHashes = <String>[];
  final List<String> storageKeys = <String>[];
  int batchCalls = 0;

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) async {
    batchCalls++;
    return Future.wait(keys.map((key) => getStorage(block, key)));
  }

  @override
  Future<CitizenBlockRef> getFinalizedHead() async =>
      _finalized('0x${'55' * 32}');

  @override
  Future<String> getGenesisHash() async => '0x${'22' * 32}';

  @override
  Future<Uint8List?> getStorage(
    CitizenBlockRef block,
    Uint8List storageKey,
  ) async {
    storageKeys.add(_hex(storageKey));
    readBlockHashes.add(block.hash);
    return switch (_readIndex++) {
      0 => Uint8List.fromList(List<int>.filled(32, 0x33)),
      1 => _activeCidRecord(),
      2 => _u64(revision),
      3 => null,
      4 => _reverseCid(),
      _ => throw StateError('unexpected storage read'),
    };
  }

  static Uint8List _u64(BigInt value) {
    final result = Uint8List(8);
    var remaining = value;
    for (var index = 0; index < result.length; index++) {
      result[index] = (remaining & BigInt.from(0xff)).toInt();
      remaining >>= 8;
    }
    return result;
  }

  static String _hex(List<int> bytes) =>
      '0x${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
}

class _FinalizedBindingChain extends TestChainReads {
  _FinalizedBindingChain({
    required this.accountByte,
    required this.revision,
    this.backupBytes = const [],
  });

  final int accountByte;
  final int revision;
  final List<int> backupBytes;
  int _readIndex = 0;
  final List<String> readBlockHashes = <String>[];
  int batchCalls = 0;

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) async {
    batchCalls++;
    return Future.wait(keys.map((key) => getStorage(block, key)));
  }

  @override
  Future<Uint8List?> getStorage(
    CitizenBlockRef block,
    Uint8List storageKey,
  ) async {
    readBlockHashes.add(block.hash);
    return switch (_readIndex++) {
      0 => Uint8List.fromList(List<int>.filled(32, accountByte)),
      1 => _activeCidRecord(),
      2 => _RebindContextChain._u64(BigInt.from(revision)),
      3 => backupBytes.isEmpty
          ? null
          : Uint8List.fromList([
              for (final byte in backupBytes) ...List<int>.filled(32, byte),
            ]),
      final index when index < 5 + backupBytes.length => _reverseCid(),
      _ => throw StateError('unexpected storage read: $storageKey'),
    };
  }
}
