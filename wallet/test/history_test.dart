// 验证流水存储、去重、刷新、页面展示及充值到账。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:citizen_storage/user.dart' hide Group;
import 'package:citizen_storage/user.dart'
    as wallet_store
    show Entry, WalletCursor;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_topup/data.dart';
import 'package:citizen_topup/store.dart';
import 'package:citizen_wallet/history.dart'
    show
        LocalTxAccountChangeSubscription,
        LocalTxRecordDetailPage,
        LocalTxRecordTile,
        LocalTxStore,
        TransactionHistoryPage,
        TxAutoRefreshMixin,
        WalletTransactionHistoryService;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  group('流水存储', _testHistoryStore);
  group('流水同步', _testHistoryService);
  group('流水页面', _testHistoryPages);
}

// 验证流水账户可见性、事件方向和SDK执行关联及状态投影。 / Verify the visibility of the flow account, the direction of the event and the SDK execution association and the state projection.

void _testHistoryStore() {
  useIsolatedIsar();

  const fromAccountId =
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const fromAddress = 'from-wallet';
  const toAddress = 'to-wallet';

  CitizenTransactionHistoryRecord execution({
    String txHash = '0xabc',
    String executionId = 'execution-1',
    String? callHash,
    CitizenTransactionHistoryStatus status =
        CitizenTransactionHistoryStatus.pending,
    String? blockHash,
    int? blockNumber,
    int? extrinsicIndex,
    String? failReason,
  }) {
    final inBlock = status == CitizenTransactionHistoryStatus.inBlock;
    final block = blockHash == null
        ? null
        : CitizenBlockRef(
            hash: blockHash,
            number: BigInt.from(blockNumber ?? 0),
            finality: inBlock
                ? CitizenBlockFinality.best
                : CitizenBlockFinality.finalized,
          );
    return CitizenTransactionHistoryRecord(
      executionId: executionId,
      sourceAccountId: fromAccountId,
      callDataHash: callHash ?? '0x${'11' * 32}',
      transactionHash: txHash,
      status: status,
      block: block,
      execution: block == null || extrinsicIndex == null
          ? null
          : CitizenExecution(
              status: status == CitizenTransactionHistoryStatus.finalizedFailed
                  ? CitizenExecutionStatus.failed
                  : CitizenExecutionStatus.success,
              block: block,
              extrinsicIndex: extrinsicIndex,
              dispatchVariant: null,
              palletIndex: null,
              errorIndex: null,
            ),
      replacementHash: null,
      createdAtMillis: BigInt.one,
      updatedAtMillis: BigInt.from(2),
      poolRejectionReason: failReason,
    );
  }

  test('收付款地址取真实双方，净余额因费用为负也不改变收款方向', () {
    final owner = citizenCc58FromAccountId(testCitizenNetwork, fromAccountId);
    final peer = citizenCc58FromAccountId(testCitizenNetwork, '0x${'bb' * 32}');
    final incoming = wallet_store.Entry()
      ..accountId = fromAccountId
      ..fromAddress = peer
      ..toAddress = owner
      ..amountDelta = '-1';
    expect(incoming.peerAddress(testCitizenNetwork), peer);
    incoming
      ..fromAddress = owner
      ..toAddress = peer;
    expect(incoming.peerAddress(testCitizenNetwork), peer);
  });

  // 只使用合成账户和金额，覆盖接入前后的同表数据及账户隔离。 / Only use synthetic accounts and amounts, covering the same table data and account isolation before and after access.
  wallet_store.Entry historicalRow(
    String source,
    int timestamp, {
    String? accountId,
  }) {
    final owner = accountId ?? fromAccountId;
    return wallet_store.Entry()
      ..accountId = owner
      ..blockHash = '0x11'
      ..eventIndex = timestamp
      ..entryKind = 'transfer'
      ..amountDelta = '100'
      ..entrySource = source
      ..entryState = LocalTxStore.statusFinalized
      ..createdAt = timestamp;
  }

  test('既有收款按账户可见，分页、单条查询与总数使用同一范围', () async {
    final rows = [
      historicalRow('chain_event', 1),
      historicalRow('resync', 2),
      historicalRow('sdk_finalized_event', 3),
      historicalRow('local_submit', 4),
    ];
    for (final row in rows) {
      await LocalTxStore.upsert(row);
    }
    const other =
        '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    await LocalTxStore.upsert(
      historicalRow('chain_event', 5, accountId: other),
    );
    expect(await LocalTxStore.countByAccountId(fromAccountId), 4);
    expect(await LocalTxStore.countByAccountId(other), 1);
    expect(
      (await LocalTxStore.queryByAccountId(
        fromAccountId,
        offset: 1,
        limit: 2,
      )).map((row) => row.entrySource),
      ['sdk_finalized_event', 'resync'],
    );
    expect(
      await LocalTxStore.queryByAccountId(fromAccountId, offset: 4),
      isEmpty,
    );
    for (final row in rows) {
      expect((await LocalTxStore.readEntry(row.rowId))?.rowId, row.rowId);
    }
    expect(await LocalTxStore.readEntry(-1), isNull);
  });

  test('恢复旧记录可见性不会授予其 SDK 状态更新权限', () async {
    for (final source in [
      'chain_event',
      'sdk_finalized_event',
      'local_submit',
    ]) {
      final row = historicalRow(source, 1)
        ..txHash = '0xabc'
        ..entryState = LocalTxStore.statusPending
        ..executionId = source == 'local_submit' ? '' : 'execution-1'
        ..callHash = source == 'local_submit' ? '' : '0x${'11' * 32}';
      await LocalTxStore.upsert(row);
      await LocalTxStore.applyExecution(
        execution(
          status: CitizenTransactionHistoryStatus.finalizedSuccess,
          txHash: '0xabc',
          executionId: row.executionId!,
          callHash: row.callHash!,
        ),
      );
      expect(
        (await LocalTxStore.readEntry(row.rowId))?.entryState,
        LocalTxStore.statusPending,
      );
    }
  });

  Future<void> insert({String txHash = '0xabc'}) => LocalTxStore.applyExecution(
    execution(txHash: txHash),
    amountFen: BigInt.from(100),
    fromAddress: fromAddress,
    toAddress: toAddress,
    txNote: '备注',
  );

  test('App 业务字段与 SDK execution/hash 关联后只保留一条记录', () async {
    await insert();

    final records = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(records, hasLength(1));
    final record = records.single;
    expect(record.executionId, 'execution-1');
    expect(record.callHash, '0x${'11' * 32}');
    expect(record.txHash, '0xabc');
    expect(record.transferAmount, '100');
    expect(record.feeAmount, isNull);
    expect(record.amountDelta, '0');
    expect(record.txNote, '备注');
    expect(record.entryState, LocalTxStore.statusPending);
  });

  test('inBlock 和 finalized 只投影 SDK 事实，原主键不变', () async {
    await insert();
    final before = (await LocalTxStore.queryByAccountId(
      fromAccountId,
    )).single.rowId;

    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.inBlock,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        blockHash: '0x${'22' * 32}',
      ),
    );
    expect(
      (await LocalTxStore.queryByAccountId(fromAccountId)).single.entryState,
      LocalTxStore.statusInBlock,
    );

    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.finalizedSuccess,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        blockHash: '0x${'22' * 32}',
        blockNumber: 9,
        extrinsicIndex: 2,
      ),
    );
    final after = (await LocalTxStore.queryByAccountId(fromAccountId)).single;
    expect(after.rowId, before);
    expect(after.entryState, LocalTxStore.statusFinalized);
    expect(after.blockNumber, 9);
    expect(after.extrinsicIndex, 2);
  });

  test('SDK 交易池拒绝只更新失败展示，不丢失业务字段', () async {
    await insert(txHash: '0xdef');
    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.poolRejected,
        txHash: '0xdef',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        failReason: 'pool rejected',
      ),
    );

    final record = (await LocalTxStore.queryByAccountId(fromAccountId)).single;
    expect(record.entryState, LocalTxStore.statusFailed);
    expect(record.failReason, 'pool rejected');
    expect(record.executionId, 'execution-1');
    expect(record.transferAmount, '100');
  });

  test('拒绝 executionId 或 callDataHash 不匹配的 SDK 状态投影', () async {
    await insert();

    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.finalizedSuccess,
        txHash: '0xabc',
        executionId: 'other-execution',
        callHash: '0x${'11' * 32}',
      ),
    );
    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.poolRejected,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'22' * 32}',
        failReason: 'must-not-apply',
      ),
    );

    final record = (await LocalTxStore.queryByAccountId(fromAccountId)).single;
    expect(record.entryState, LocalTxStore.statusPending);
    expect(record.failReason, isNull);
  });

  test('finalized 业务事件合并后保留原主键 且不覆盖 SDK 状态', () async {
    await insert();
    final rowId = (await LocalTxStore.queryByAccountId(
      fromAccountId,
    )).single.rowId;

    await LocalTxStore.upsertBlockTransferEvent(
      accountId: fromAccountId,
      entryState: LocalTxStore.statusFinalized,
      amountDelta: '-110',
      transferAmount: '100',
      feeAmount: '10',
      fromAddress: fromAddress,
      toAddress: toAddress,
      blockNumber: 10,
      blockHash: '0x${'33' * 32}',
      eventIndex: 4,
      extrinsicIndex: 2,
      txHash: '0xabc',
    );

    final records = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(records, hasLength(1));
    expect(records.single.rowId, rowId);
    expect(records.single.executionId, 'execution-1');
    expect(records.single.entryState, LocalTxStore.statusPending);

    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.finalizedSuccess,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        blockHash: '0x${'33' * 32}',
        blockNumber: 10,
        extrinsicIndex: 2,
      ),
    );
    expect(
      (await LocalTxStore.queryByAccountId(fromAccountId)).single.entryState,
      LocalTxStore.statusFinalized,
    );
  });

  Future<void> event({String hash = '0xabc', int index = 4}) =>
      LocalTxStore.upsertBlockTransferEvent(
        accountId: fromAccountId,
        entryState: LocalTxStore.statusFinalized,
        txHash: hash,
        amountDelta: '-110',
        transferAmount: '100',
        feeAmount: '10',
        fromAddress: fromAddress,
        toAddress: toAddress,
        blockNumber: 10,
        blockHash: '0x33',
        eventIndex: index,
        extrinsicIndex: 2,
      );

  test('不同哈希的同金额转账保留两条，重放同一事件不重复', () async {
    await insert();
    await event(hash: '0xdef');
    await event(hash: '0xdef');
    final rows = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(rows, hasLength(2));
    expect(rows.map((row) => row.txHash).toSet(), {'0xabc', '0xdef'});
  });

  test('事件先到再本机提交保留已验证费用，预估不能覆盖真实费用', () async {
    await event();
    await insert();
    await event();
    final rows = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(rows, hasLength(1));
    expect(rows.single.txHash, '0xabc');
    expect(rows.single.amountDelta, '-110');
    expect(rows.single.feeAmount, '10');
    expect(rows.single.entryState, LocalTxStore.statusPending);
  });

  test('同一 extrinsic 的第二个独立事件不能覆盖已关联事件', () async {
    await insert();
    await event(index: 4);
    await event(index: 5);
    await event(index: 5);
    final rows = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(rows, hasLength(2));
    expect(rows.map((row) => row.eventIndex).toSet(), {4, 5});
  });

  CitizenWalletStateAccount historyAccount([String id = fromAccountId]) =>
      CitizenWalletStateAccount(
        signMode: CitizenWalletSignMode.cold,
        walletIndex: 0,
        accountIndex: null,
        accountId: id,
        cc58Address: 'synthetic',
        name: '',
        createdAtMillis: BigInt.one,
        isDefault: true,
      );

  CitizenBlockRef historyBlock(int height, {String? hash}) => CitizenBlockRef(
    number: BigInt.from(height),
    hash: hash ?? '0x${'33' * 32}',
    finality: CitizenBlockFinality.finalized,
  );

  Future<void> commit(
    CitizenBlockRef block,
    List<wallet_store.Entry> rows, {
    List<CitizenWalletStateAccount>? accounts,
    bool Function()? active,
  }) => LocalTxStore.commitHistoryBlock(
    block: block,
    genesisHash: '0x00',
    accounts: accounts ?? [historyAccount()],
    records: rows,
    active: active,
  );

  test('奖励事件重复读取幂等，账户和事件序号分别隔离', () async {
    final other = '0x${'bb' * 32}';
    final block = historyBlock(110);
    final accounts = [historyAccount(), historyAccount(other)];
    wallet_store.Entry reward(int index, [String? account]) =>
        historicalRow('sdk_finalized_event', index, accountId: account)
          ..entryKind = 'reward'
          ..blockNumber = 110
          ..blockHash = block.hash;
    final rows = [reward(1), reward(2), reward(1, other)];
    await commit(block, rows, accounts: accounts);
    final ids = (await LocalTxStore.queryByAccountId(
      fromAccountId,
    )).map((r) => r.rowId).toSet();
    await commit(block, [
      reward(1),
      reward(2),
      reward(1, other),
    ], accounts: accounts);
    expect(
      (await LocalTxStore.queryByAccountId(
        fromAccountId,
      )).map((r) => r.rowId).toSet(),
      ids,
    );
    expect(await LocalTxStore.countByAccountId(fromAccountId), 2);
    expect(await LocalTxStore.countByAccountId(other), 1);
  });

  test('单块允许跳高，旧结果不倒退，同高冲突被拒绝', () async {
    await commit(historyBlock(100), []);
    final head = historyBlock(110, hash: '0x${'44' * 32}');
    await commit(head, []);
    await commit(historyBlock(100), []);
    final marker = (await LocalTxStore.historyCursor(fromAccountId))!;
    expect(marker.cursorBlock, 110);
    expect(marker.blockHash, head.hash);
    await expectLater(commit(historyBlock(110), []), throwsStateError);
  });

  test('老标记未含块哈希时，首次读取当前块且不清流水', () async {
    final block = historyBlock(110);
    await UserIsar.instance.writeTxn((isar) async {
      await isar.collection<wallet_store.WalletCursor>().put(
        wallet_store.WalletCursor()
          ..accountId = fromAccountId
          ..createdAt = 1
          ..genesisHash = '0x00'
          ..cursorBlock = 110,
      );
    });
    await LocalTxStore.upsert(historicalRow('sdk_finalized_event', 1));
    final unread = await LocalTxStore.unreadHistoryAccounts(
      block: block,
      genesisHash: '0x00',
      accounts: [historyAccount()],
    );
    expect(unread, hasLength(1));
    await commit(block, []);
    expect(
      (await LocalTxStore.historyCursor(fromAccountId))!.blockHash,
      block.hash,
    );
    expect(await LocalTxStore.countByAccountId(fromAccountId), 1);
  });

  test('块内第二条越界记录使流水和标记一起回滚', () async {
    final block = historyBlock(110);
    final valid = historicalRow('sdk_finalized_event', 10000)
      ..blockNumber = 110
      ..blockHash = block.hash;
    final invalid = historicalRow('sdk_finalized_event', 10001)
      ..blockNumber = 111
      ..blockHash = block.hash;
    await expectLater(commit(block, [valid, invalid]), throwsStateError);
    expect(await LocalTxStore.countByAccountId(fromAccountId), 0);
    expect(await LocalTxStore.historyCursor(fromAccountId), isNull);
  });

  test('账户离开以后收到的结果不写入', () async {
    await commit(historyBlock(110), [], active: () => false);
    expect(await LocalTxStore.historyCursor(fromAccountId), isNull);
  });

  test('失败交易的收费事实原子合并，但不代替 SDK 推进执行状态', () async {
    await insert();
    final fee = wallet_store.Entry()
      ..accountId = fromAccountId
      ..txHash = '0xabc'
      ..entryKind = 'fee'
      ..entrySource = 'sdk_finalized_event'
      ..entryState = LocalTxStore.statusFinalized
      ..amountDelta = '-10'
      ..feeAmount = '10'
      ..blockNumber = 10
      ..blockHash = '0x${'33' * 32}'
      ..eventIndex = 4
      ..extrinsicIndex = 2
      ..failReason = '链上执行失败'
      ..createdAt = 1000;
    await commit(historyBlock(10), [fee]);
    final record = (await LocalTxStore.queryByAccountId(fromAccountId)).single;
    expect(record.txHash, '0xabc');
    expect(record.amountDelta, '-10');
    expect(record.feeAmount, '10');
    expect(record.entryState, LocalTxStore.statusPending);
    expect((await LocalTxStore.historyCursor(fromAccountId))!.cursorBlock, 10);
    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.finalizedFailed,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        blockHash: '0x${'33' * 32}',
        blockNumber: 10,
        extrinsicIndex: 2,
      ),
    );
    expect(
      (await LocalTxStore.queryByAccountId(fromAccountId)).single.entryState,
      LocalTxStore.statusFailed,
    );
  });
}

void _testHistoryService() {
  group('wallet_transaction_history_service_test', suite32);
  group('tx_auto_refresh_test', suite33);
}

// 验证奖励和费用投影、断点补扫及真实执行状态交付。 / Verify reward and cost projection, breakpoint replenishment and real execution status delivery.

const _accountId =
    '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

CitizenOnchainTransferPreview _submissionPreview() =>
    CitizenOnchainTransferPreview(
      transferId: 'submission-proof',
      genesisHash: testCitizenNetwork.genesisHash,
      payerAccountId: _accountId,
      payerAddress: 'payer',
      recipientAccountId: '0x${'bb' * 32}',
      recipientAddress: 'recipient',
      amountFen: BigInt.from(100),
      feeFen: BigInt.zero,
      balanceFen: BigInt.from(100),
      existentialDepositFen: BigInt.zero,
      remark: '',
      callDataHash: '0x${'22' * 32}',
    );

CitizenTransactionHistoryRecord _submissionRecord(
  CitizenTransactionHistoryStatus status, {
  String executionId = 'submission-proof',
  String account = _accountId,
  String? callHash,
}) {
  final finalized =
      status == CitizenTransactionHistoryStatus.finalizedSuccess ||
      status == CitizenTransactionHistoryStatus.finalizedFailed;
  final block = CitizenBlockRef(
    hash: '0x${'11' * 32}',
    number: BigInt.one,
    finality: finalized
        ? CitizenBlockFinality.finalized
        : CitizenBlockFinality.best,
  );
  return CitizenTransactionHistoryRecord(
    executionId: executionId,
    sourceAccountId: account,
    callDataHash: callHash ?? '0x${'22' * 32}',
    transactionHash: '0x${'33' * 32}',
    status: status,
    block: block,
    execution: finalized
        ? CitizenExecution(
            status: status == CitizenTransactionHistoryStatus.finalizedSuccess
                ? CitizenExecutionStatus.success
                : CitizenExecutionStatus.failed,
            block: block,
            extrinsicIndex: 0,
            dispatchVariant: null,
            palletIndex: null,
            errorIndex: null,
          )
        : null,
    replacementHash: null,
    createdAtMillis: BigInt.one,
    updatedAtMillis: BigInt.two,
    poolRejectionReason: status == CitizenTransactionHistoryStatus.poolRejected
        ? 'invalid'
        : null,
  );
}

({WalletTransactionHistoryService service, TestOnchainTransfers sdk})
_submissionHistory({
  required Stream<CitizenTransactionHistoryRecord> Function(
    CitizenOnchainTransferPreview,
  )
  watch,
  required Future<CitizenTransactionHistoryRecord?> Function(
    CitizenOnchainTransferPreview,
  )
  read,
}) => (
  sdk: TestOnchainTransfers(watch: watch, read: read),
  service: WalletTransactionHistoryService(
    network: testCitizenNetwork,
    events: const Stream.empty(),
    getFinalizedHead: () async => _HistoryChain().block(1),
    getWalletState: () => testCitizenOperation(
      () async => CitizenWalletState(
        initializationState: CitizenWalletInitializationState.empty,
        cleanupPending: false,
        revision: BigInt.zero,
        hotProfile: null,
        accounts: const [],
      ),
    ),
  ),
);

void suite32() {
  useIsolatedIsar();

  CitizenSystemEvent reward(
    int block, {
    String? recipient,
    String amount = '999900',
    int index = 9,
  }) => CitizenSystemEvent(
    eventIndex: index,
    extrinsicIndex: null,
    pallet: 'FullnodeIssue',
    name: 'FullnodeIssuanceIssued',
    fields: {
      'block': '$block',
      'reward_account_id': List<String>.filled(32, recipient ?? '170'),
      'miner_account_id': List<String>.filled(32, '187'),
      'amount': amount,
    },
  );

  test('只读触发时的最终块，奖励保留真值与事件身份', () async {
    final chain = _HistoryChain()..height = 4;
    chain.encodedEvents[3] = [reward(3)];
    chain.encodedEvents[4] = [reward(4)];
    chain.encodedEvents[5] = [reward(5, recipient: '187')];
    chain.encodedEvents[6] = [reward(6, amount: '9007199254740993')];
    final service = _service(chain, _HistoryWallet(createdAt: 5000));
    await service.start();
    await service.sync();
    chain.height = 6;
    await service.sync();
    await service.stop();
    expect(chain.eventBlocks, [4, 6]);
    final rows = await LocalTxStore.queryByAccountId(_accountId);
    expect(rows.map((r) => r.blockNumber), [6, 4]);
    expect(
      rows.every(
        (r) =>
            r.entryKind == 'reward' &&
            r.txHash == null &&
            r.extrinsicIndex == null &&
            r.feeAmount == null,
      ),
      isTrue,
    );
    expect(rows.first.amountDelta, '9007199254740993');
  });

  test('错误奖励金额高度或阶段拒绝且不推进该块', () async {
    for (final bad in [
      reward(999),
      reward(4, amount: '0'),
      CitizenSystemEvent(
        eventIndex: 9,
        extrinsicIndex: 0,
        pallet: 'FullnodeIssue',
        name: 'FullnodeIssuanceIssued',
        fields: reward(4).fields,
      ),
    ]) {
      await LocalTxStore.clearAllWalletLocalHistory();
      final chain = _HistoryChain()..height = 4;
      chain.encodedEvents[4] = [bad];
      final service = _service(chain, _HistoryWallet(createdAt: 4000));
      await service.start();
      await expectLater(service.sync(), throwsFormatException);
      await service.stop();
      expect(await LocalTxStore.historyCursor(_accountId), isNull);
      expect(await LocalTxStore.countByAccountId(_accountId), 0);
    }
  });

  test('执行网络异常但既有回读确认成功，通知页面且不增加查询或重试', () async {
    var reads = 0, watches = 0, executions = 0;
    final (:service, :sdk) = _submissionHistory(
      watch: (p) {
        watches++;
        expect(p.transferId, 'submission-proof');
        return const Stream.empty();
      },
      read: (p) async {
        reads++;
        return _submissionRecord(
          CitizenTransactionHistoryStatus.finalizedSuccess,
        );
      },
    );
    await service.start();
    await service.sync();
    final reported = <CitizenTransactionHistoryRecord>[];
    const failure = CitizenSdkException(
      code: CitizenSdkErrorCode.network,
      message: 'observation failed',
    );
    await expectLater(
      service.trackTransfer<void>(
        sdk: sdk,
        transfer: _submissionPreview(),
        onRecord: reported.add,
        execute: () async {
          executions++;
          throw failure;
        },
      ),
      throwsA(same(failure)),
    );
    expect(
      reported.single.status,
      CitizenTransactionHistoryStatus.finalizedSuccess,
    );
    expect((reads, watches, executions), (1, 1, 1));
    expect(
      (await LocalTxStore.queryByAccountId(_accountId)).single.entryState,
      LocalTxStore.statusFinalized,
    );
    await service.stop();
  });

  test('已签待确认时立即通知转账卡，钱包投影和最终结果仍可等待', () async {
    final pending = _submissionRecord(CitizenTransactionHistoryStatus.pending);
    final finalized = _submissionRecord(
      CitizenTransactionHistoryStatus.finalizedSuccess,
    );
    final signed = Completer<CitizenTransactionHistoryRecord>();
    final releaseProjection = Completer<void>();
    final projectionBlocked = Completer<void>();
    final executeFinished = Completer<void>();
    var notifications = 0;
    final (:service, :sdk) = _submissionHistory(
      watch: (_) => Stream.value(pending),
      read: (_) async => finalized,
    );
    await service.start();
    addTearDown(service.stop);
    await service.sync();
    final held = UserIsar.instance.writeTxn((_) async {
      projectionBlocked.complete();
      await releaseProjection.future;
    });
    await projectionBlocked.future;
    final execution = service.trackTransfer<void>(
      sdk: sdk,
      transfer: _submissionPreview(),
      onSigned: (record) async {
        notifications++;
        signed.complete(record);
      },
      execute: () => executeFinished.future,
    );
    try {
      final first = await signed.future.timeout(const Duration(seconds: 2));
      expect(first.transactionHash, pending.transactionHash);
      expect(first.status, CitizenTransactionHistoryStatus.pending);
    } finally {
      releaseProjection.complete();
      await held;
      executeFinished.complete();
      await execution;
    }
    expect(notifications, 1);
    expect(
      (await LocalTxStore.queryByAccountId(_accountId)).single.entryState,
      LocalTxStore.statusFinalized,
    );

    final (service: cancelled, sdk: cancelledSdk) = _submissionHistory(
      watch: (_) => const Stream.empty(),
      read: (_) async => null,
    );
    await cancelled.start();
    addTearDown(cancelled.stop);
    expect(
      await cancelled.trackTransfer<String?>(
        sdk: cancelledSdk,
        transfer: _submissionPreview(),
        onSigned: (_) async {
          notifications++;
        },
        execute: () async => null,
      ),
      isNull,
    );
    expect(notifications, 1);
  });

  test('SDK 已签通知触发单笔读取，无定时分页', () async {
    final events = StreamController<CitizenSdkEvent>();
    addTearDown(events.close);
    final pending = _submissionRecord(CitizenTransactionHistoryStatus.pending);
    var reads = 0;
    final record = watchCitizenTransferRecord(
      events: events.stream,
      readRecord: () async {
        reads++;
        return pending;
      },
    ).first;
    await Future<void>.delayed(Duration.zero);
    expect(reads, 0);
    events.add(const CitizenSdkHistoryChanged(sequence: 1));
    expect(await record.timeout(const Duration(seconds: 2)), same(pending));
    expect(reads, 1);
  });

  for (final mismatch in ['execution', 'account', 'call']) {
    test('不能把另一笔交易的成功记录交付页面：$mismatch', () async {
      final wrong = _submissionRecord(
        CitizenTransactionHistoryStatus.finalizedSuccess,
        executionId: mismatch == 'execution'
            ? 'another-execution'
            : 'submission-proof',
        account: mismatch == 'account' ? '0x${'bb' * 32}' : _accountId,
        callHash: mismatch == 'call' ? '0x${'44' * 32}' : null,
      );
      final (:service, :sdk) = _submissionHistory(
        watch: (_) => Stream.value(wrong),
        read: (_) async => wrong,
      );
      await service.start();
      await service.sync();
      final reported = <CitizenTransactionHistoryRecord>[];
      await service.trackTransfer<String>(
        sdk: sdk,
        transfer: _submissionPreview(),
        onRecord: reported.add,
        execute: () async => 'completed',
      );
      expect(reported, isEmpty);
      expect(await LocalTxStore.queryByAccountId(_accountId), isEmpty);
      await service.stop();
    });
  }

  test('订阅已成功后迟到的待确认回读不降级页面或本地记录', () async {
    final observed = Completer<void>();
    final reported = <CitizenTransactionHistoryRecord>[];
    final (:service, :sdk) = _submissionHistory(
      watch: (_) => Stream.value(
        _submissionRecord(CitizenTransactionHistoryStatus.finalizedSuccess),
      ),
      read: (_) async =>
          _submissionRecord(CitizenTransactionHistoryStatus.pending),
    );
    await service.start();
    await service.sync();
    final result = await service.trackTransfer<String>(
      sdk: sdk,
      transfer: _submissionPreview(),
      onRecord: (r) {
        reported.add(r);
        if (!observed.isCompleted) observed.complete();
      },
      execute: () async {
        await observed.future;
        return 'ok';
      },
    );
    expect(result, 'ok');
    expect(reported.map((r) => r.status), [
      CitizenTransactionHistoryStatus.finalizedSuccess,
    ]);
    expect(
      (await LocalTxStore.queryByAccountId(_accountId)).single.entryState,
      LocalTxStore.statusFinalized,
    );
    await service.stop();
  });

  test('记录观察者异常不覆盖原交易结果，回读仍只执行一次', () async {
    var reads = 0;
    final (:service, :sdk) = _submissionHistory(
      watch: (_) => const Stream.empty(),
      read: (_) async {
        reads++;
        return _submissionRecord(
          CitizenTransactionHistoryStatus.finalizedSuccess,
        );
      },
    );
    await service.start();
    await service.sync();
    final result = await service.trackTransfer<String>(
      sdk: sdk,
      transfer: _submissionPreview(),
      onRecord: (_) => throw StateError('observer failed'),
      execute: () async => 'ok',
    );
    expect(result, 'ok');
    expect(reads, 1);
    await service.stop();
  });

  test('结束回读异常不覆盖已知的执行结果或签名取消', () async {
    var reads = 0;
    final (:service, :sdk) = _submissionHistory(
      watch: (_) => const Stream.empty(),
      read: (_) async {
        reads++;
        throw StateError('history unavailable');
      },
    );
    await service.start();
    await service.sync();
    expect(
      await service.trackTransfer<String?>(
        sdk: sdk,
        transfer: _submissionPreview(),
        execute: () async => null,
      ),
      isNull,
    );
    expect(reads, 1);
    await service.stop();
  });

  test('真实费用按付款账户附一次，多笔本金与接收方分别投影', () async {
    final chain = _HistoryChain()..height = 1;
    chain.encodedEvents[1] = _eventFacts(
      twice: true,
      feeAmount: BigInt.from(10),
    );
    final service = _service(chain, _HistoryWallet(createdAt: 1000));
    await service.start();
    await service.sync();
    final records = await LocalTxStore.queryByAccountId(_accountId);
    expect(records, hasLength(2));
    expect(records.map((r) => r.amountDelta).toSet(), {'-110', '-100'});
    expect(records.where((r) => r.feeAmount != null).single.feeAmount, '10');
    await service.sync();
    expect(await LocalTxStore.countByAccountId(_accountId), 2);
    await service.stop();
  });

  test('充值按指定最终块核对到账，排除不同交易和失败执行', () async {
    final chain = _HistoryChain()..height = 20;
    final block = chain.block(7);
    final hash = (await chain.getBlockBody(block)).transactionHashAt(0);
    chain.encodedEvents[7] = _eventFacts(incoming: true);
    final service = _service(chain, _HistoryWallet(createdAt: 1000));
    final incoming = await service.readIncomingTransfer(_accountId, hash, 7);
    expect(incoming?.blockNumber, 7);
    expect(incoming?.blockHash, block.hash);
    expect(incoming?.txHash, hash);
    expect(incoming?.amountDelta, '100');
    expect(chain.eventBlocks, [7]);
    expect(
      await service.readIncomingTransfer(_accountId, '0x${'00' * 32}', 7),
      isNull,
    );
    chain.encodedEvents[7] = _eventFacts(incoming: true, failed: true);
    expect(await service.readIncomingTransfer(_accountId, hash, 7), isNull);
    chain.wrongBodyAnchor = true;
    chain.encodedEvents[7] = _eventFacts(incoming: true);
    await expectLater(
      service.readIncomingTransfer(_accountId, hash, 7),
      throwsStateError,
    );
  });

  test('失败执行保留每条真实收费，额外费用按事件身份入账', () async {
    final chain = _HistoryChain()..height = 1;
    chain.encodedEvents[1] = _eventFacts(
      failed: true,
      feeAmount: BigInt.from(10),
      duplicateFee: true,
    );
    final service = _service(chain, _HistoryWallet(createdAt: 1000));
    await service.start();
    await service.sync();
    final rows = await LocalTxStore.queryByAccountId(_accountId);
    expect(rows, hasLength(2));
    expect(rows.map((row) => row.entryKind), everyElement('fee'));
    expect(rows.map((row) => row.amountDelta), everyElement('-10'));
    expect(rows.map((row) => row.failReason), everyElement('链上执行失败'));
    expect(rows.map((row) => row.eventIndex).toSet(), {2, 3});
    await service.sync();
    expect(await LocalTxStore.countByAccountId(_accountId), 2);
    await service.stop();
  });

  test('零费用使进度停在原块，修正后重试', () async {
    final chain = _HistoryChain()..height = 1;
    chain.encodedEvents[1] = _eventFacts(feeAmount: BigInt.zero);
    final service = _service(chain, _HistoryWallet(createdAt: 1000));
    await service.start();
    await expectLater(service.sync(), throwsFormatException);
    expect(await LocalTxStore.historyCursor(_accountId), isNull);
    expect(await LocalTxStore.countByAccountId(_accountId), 0);
    chain.encodedEvents[1] = _eventFacts(feeAmount: BigInt.from(10));
    await service.sync();
    expect((await LocalTxStore.historyCursor(_accountId))!.cursorBlock, 1);
    expect(
      (await LocalTxStore.queryByAccountId(_accountId)).single.feeAmount,
      '10',
    );
    await service.stop();
  });

  test('完整遍历 SDK history 分页并只投影 SDK execution 终态', () async {
    await _insert(txHash: '0x01', executionId: 'execution-newer');
    await _insert(txHash: '0x02', executionId: 'execution-older');
    final events = StreamController<CitizenSdkEvent>();
    final service = (() {
      final reads0 = _PagedHistory();
      final reads1 = _HistoryChain()..height = 8;
      final reads2 = _HistoryWallet(createdAt: 1000);
      return WalletTransactionHistoryService(
        network: testCitizenNetwork,
        getTransactionHistory: reads0.getTransactionHistory,
        getGenesisHash: reads1.getGenesisHash,
        getFinalizedHead: reads1.getFinalizedHead,
        getStorage: reads1.getStorage,
        getFinalizedEvents: reads1.getFinalizedEvents,
        getBlockBody: reads1.getBlockBody,
        getWalletState: reads2.getWalletState,
        events: events.stream,
      );
    })();

    await service.start();
    await service.sync();

    final records = await LocalTxStore.queryByAccountId(_accountId);
    final byHash = {for (final record in records) record.txHash: record};
    expect(byHash['0x01']?.entryState, LocalTxStore.statusInBlock);
    expect(byHash['0x01']?.blockHash, '0x${'11' * 32}');
    expect(byHash['0x02']?.entryState, LocalTxStore.statusFinalized);
    expect(byHash['0x02']?.blockNumber, 8);
    expect(byHash['0x02']?.extrinsicIndex, 3);

    await service.stop();
    await events.close();
  });
  test('链头跳跃和重新启动只读取目标最终块，已有同块流水去重', () async {
    final chain = _HistoryChain()..height = 100;
    final wallet = _HistoryWallet(createdAt: 1000);
    final service = _service(chain, wallet);
    await service.start();
    await service.sync();
    chain.height = 110;
    await service.sync();
    await service.stop();
    expect(chain.eventBlocks, [100, 110]);
    final resumed = _service(chain, wallet);
    await resumed.start();
    await resumed.sync();
    expect(chain.eventBlocks, [100, 110]);
    expect((await LocalTxStore.historyCursor(_accountId))!.cursorBlock, 110);
    await resumed.stop();
  });

  test('十次头读取失败后停止，重新操作重置尝试次数', () async {
    final delays = <int>[];
    var reads = 0, notices = 0;
    final chain = _HistoryChain()..height = 110;
    final service = _service(
      chain,
      _HistoryWallet(createdAt: 1000),
      retryBase: const Duration(seconds: 1),
      head: () async {
        reads++;
        if (reads <= 10) throw StateError('轻节点未就绪');
        return chain.block(110);
      },
    );
    await service.start();
    await runZoned(
      () async {
        final failure = expectLater(service.sync(), throwsStateError);
        service.requestSync(onFailure: () => notices++);
        service.requestSync(onFailure: () => notices++);
        await failure;
        await Future<void>.delayed(Duration.zero);
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, delay, call) {
          if (delay != Duration.zero) delays.add(delay.inSeconds);
          return parent.createTimer(zone, Duration.zero, call);
        },
      ),
    );
    expect(reads, 10);
    expect(notices, 1);
    expect(delays, [1, 2, 4, 8, 16, 32, 64, 128, 256]);
    expect(chain.eventBlocks, isEmpty);
    await service.sync();
    expect(reads, 11);
    expect(chain.eventBlocks, [110]);
    await service.stop();
  });

  test('最终块订阅仅唤醒等待读取的一次请求', () async {
    final events = StreamController<CitizenSdkEvent>(sync: true);
    final attempted = Completer<void>();
    var reads = 0;
    final chain = _HistoryChain();
    final service = _service(
      chain,
      _HistoryWallet(createdAt: 1000),
      events: events.stream,
      retryBase: const Duration(days: 1),
      head: () async {
        reads++;
        attempted.complete();
        throw StateError('等待最终块');
      },
    );
    await service.start();
    events.add(
      CitizenSdkFinalizedBlockChanged(sequence: 1, finalized: chain.block(100)),
    );
    await Future<void>.delayed(Duration.zero);
    expect(reads, 0);
    final request = service.sync();
    await attempted.future;
    await Future<void>.delayed(Duration.zero);
    events.add(
      CitizenSdkFinalizedBlockChanged(sequence: 2, finalized: chain.block(110)),
    );
    events.add(
      CitizenSdkFinalizedBlockChanged(sequence: 3, finalized: chain.block(110)),
    );
    await request;
    expect(reads, 1);
    expect(chain.eventBlocks, [110]);
    await service.stop();
    await events.close();
  });

  test('并发刷新共用读取任务；停止后迟到事件不写库', () async {
    final chain = _HistoryChain()
      ..height = 1
      ..eventBarrier = Completer<List<CitizenSystemEvent>>();
    final service = _service(chain, _HistoryWallet(createdAt: 1000));
    await service.start();
    final first = service.sync();
    final second = service.sync();
    expect(identical(first, second), isTrue);
    await chain.eventEntered.future;
    final stopping = service.stop();
    chain.eventBarrier!.complete(const []);
    await stopping;
    expect(chain.eventBlocks, [1]);
    expect(await LocalTxStore.historyCursor(_accountId), isNull);
  });

  test('退后台使在途块失效，返回前台后继续同一进度', () async {
    final chain = _HistoryChain()
      ..height = 1
      ..eventBarrier = Completer<List<CitizenSystemEvent>>();
    final service = _service(chain, _HistoryWallet(createdAt: 1000));
    await service.start();
    final waiting = service.sync();
    await chain.eventEntered.future;
    service.setForeground(false);
    chain.eventBarrier!.complete(const []);
    await waiting;
    expect(await LocalTxStore.historyCursor(_accountId), isNull);
    chain.eventBarrier = null;
    service.setForeground(true);
    await service.sync();
    expect((await LocalTxStore.historyCursor(_accountId))!.cursorBlock, 1);
    await service.stop();
  });

  test('已验证收款写入账户历史；重放不重复，错误执行不入账', () async {
    final chain = _HistoryChain()..height = 1;
    chain.encodedEvents[1] = _eventFacts(incoming: true);
    chain.encodedEvents[2] = _eventFacts(incoming: true, failed: true);
    final service = _service(chain, _HistoryWallet(createdAt: 1000));
    await service.start();
    await service.sync();
    final rows = await LocalTxStore.queryByAccountId(_accountId);
    expect(rows, hasLength(1));
    expect(rows.single.amountDelta, '100');
    expect(rows.single.entrySource, 'sdk_finalized_event');
    expect(rows.single.txNote, '合成备注');
    expect(rows.single.blockNumber, 1);
    chain.height = 2;
    await service.sync();
    expect(await LocalTxStore.countByAccountId(_accountId), 1);
    expect((await LocalTxStore.historyCursor(_accountId))!.cursorBlock, 2);
    await service.stop();
  });

  test('缺少 System 执行结果及正文锚点不符均不写记录或推进', () async {
    final chain = _HistoryChain()..height = 1;
    chain.encodedEvents[1] = _eventFacts(incoming: true, omitOutcome: true);
    final service = _service(chain, _HistoryWallet(createdAt: 1000));
    await service.start();
    await expectLater(service.sync(), throwsFormatException);
    expect(await LocalTxStore.historyCursor(_accountId), isNull);
    chain.encodedEvents[1] = _eventFacts(incoming: true);
    chain.wrongBodyAnchor = true;
    await expectLater(service.sync(), throwsStateError);
    expect(await LocalTxStore.countByAccountId(_accountId), 0);
    expect(await LocalTxStore.historyCursor(_accountId), isNull);
    chain.wrongBodyAnchor = false;
    await service.sync();
    expect(await LocalTxStore.countByAccountId(_accountId), 1);
    await service.stop();
  });
}

Future<void> _insert({required String txHash, required String executionId}) {
  return LocalTxStore.applyExecution(
    CitizenTransactionHistoryRecord(
      executionId: executionId,
      sourceAccountId: _accountId,
      callDataHash: '0x${'22' * 32}',
      transactionHash: txHash,
      status: CitizenTransactionHistoryStatus.pending,
      block: null,
      execution: null,
      replacementHash: null,
      createdAtMillis: BigInt.one,
      updatedAtMillis: BigInt.one,
      poolRejectionReason: null,
    ),
    amountFen: BigInt.from(100),
    fromAddress: 'sender',
    toAddress: 'recipient',
  );
}

final class _PagedHistory extends TestHistoryReads {
  @override
  Future<CitizenTransactionHistoryPage> getTransactionHistory({
    String? beforeExecutionId,
    int limit = 100,
  }) async {
    expect(limit, 100);
    if (beforeExecutionId == null) {
      return CitizenTransactionHistoryPage(
        revision: BigInt.one,
        records: [_record('execution-newer', '0x01', inBlock: true)],
        nextBeforeExecutionId: 'execution-newer',
      );
    }
    expect(beforeExecutionId, 'execution-newer');
    return CitizenTransactionHistoryPage(
      revision: BigInt.one,
      records: [_record('execution-older', '0x02', inBlock: false)],
      nextBeforeExecutionId: null,
    );
  }

  CitizenTransactionHistoryRecord _record(
    String executionId,
    String txHash, {
    required bool inBlock,
  }) {
    final block = CitizenBlockRef(
      hash: inBlock ? '0x${'11' * 32}' : '0x${'33' * 32}',
      number: BigInt.from(inBlock ? 7 : 8),
      finality: inBlock
          ? CitizenBlockFinality.best
          : CitizenBlockFinality.finalized,
    );
    return CitizenTransactionHistoryRecord(
      executionId: executionId,
      sourceAccountId: _accountId,
      callDataHash: '0x${'22' * 32}',
      transactionHash: txHash,
      status: inBlock
          ? CitizenTransactionHistoryStatus.inBlock
          : CitizenTransactionHistoryStatus.finalizedSuccess,
      block: block,
      execution: inBlock
          ? null
          : CitizenExecution(
              status: CitizenExecutionStatus.success,
              block: block,
              extrinsicIndex: 3,
              dispatchVariant: null,
              palletIndex: null,
              errorIndex: null,
            ),
      replacementHash: null,
      createdAtMillis: BigInt.one,
      updatedAtMillis: BigInt.from(2),
      poolRejectionReason: null,
    );
  }
}

WalletTransactionHistoryService _service(
  _HistoryChain chain,
  _HistoryWallet wallet, {
  Stream<CitizenSdkEvent> events = const Stream.empty(),
  Duration retryBase = Duration.zero,
  Future<CitizenBlockRef> Function()? head,
}) => WalletTransactionHistoryService(
  network: testCitizenNetwork,
  getGenesisHash: chain.getGenesisHash,
  getFinalizedBlockAt: chain.getFinalizedBlockAt,
  getFinalizedHead: head ?? chain.getFinalizedHead,
  getStorage: chain.getStorage,
  getFinalizedEvents: chain.getFinalizedEvents,
  getBlockBody: chain.getBlockBody,
  getWalletState: wallet.getWalletState,
  events: events,
  retryBase: retryBase,
);

final class _HistoryWallet extends TestWalletReads {
  _HistoryWallet({this.createdAt});
  final int? createdAt;
  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(
        () => CitizenWalletState(
          revision: BigInt.one,
          hotProfile: null,
          cleanupPending: false,
          initializationState: createdAt == null
              ? CitizenWalletInitializationState.empty
              : CitizenWalletInitializationState.ready,
          accounts: [
            if (createdAt != null)
              CitizenWalletStateAccount(
                signMode: CitizenWalletSignMode.cold,
                walletIndex: 0,
                accountIndex: null,
                accountId: _accountId,
                cc58Address: 'synthetic-wallet',
                name: '测试钱包',
                createdAtMillis: BigInt.from(createdAt!),
                isDefault: true,
              ),
          ],
        ),
      );
}

final class _HistoryChain extends TestChainReads {
  int height = 10;
  final encodedEvents = <int, List<CitizenSystemEvent>>{};
  bool wrongBodyAnchor = false;
  int? failEventsAt;
  bool missingTimestamp = false;
  final eventBlocks = <int>[];
  final storageBlocks = <int>[];
  final eventEntered = Completer<void>();
  Completer<List<CitizenSystemEvent>>? eventBarrier;
  CitizenBlockRef block(int height) => CitizenBlockRef(
    hash: '0x${height.toRadixString(16).padLeft(64, '0')}',
    number: BigInt.from(height),
    finality: CitizenBlockFinality.finalized,
  );
  @override
  Future<String> getGenesisHash() async => '0x${'00' * 32}';
  @override
  Future<CitizenBlockRef> getFinalizedHead() async => block(height);
  @override
  Future<CitizenBlockRef> getFinalizedBlockAt(BigInt number) async =>
      block(number.toInt());
  @override
  Future<Uint8List?> getStorage(CitizenBlockRef block, Uint8List key) async {
    storageBlocks.add(block.number.toInt());
    if (missingTimestamp) return null;
    return (ByteData(8)
          ..setUint64(0, block.number.toInt() * 1000, Endian.little))
        .buffer
        .asUint8List();
  }

  Future<List<CitizenSystemEvent>> getFinalizedEvents(
    CitizenBlockRef block,
  ) async {
    final number = block.number.toInt();
    eventBlocks.add(number);
    if (!eventEntered.isCompleted) eventEntered.complete();
    if (number == failEventsAt) throw StateError('合成区块暂时不可读');
    return eventBarrier == null
        ? encodedEvents[number] ?? const []
        : await eventBarrier!.future;
  }

  @override
  Future<CitizenBlockBody> getBlockBody(CitizenBlockRef ref) async =>
      CitizenBlockBody(
        block: wrongBodyAnchor ? block(999) : ref,
        extrinsics: [
          Uint8List.fromList([4, 0]),
        ],
      );
}

/// 以 SDK 公开事件字段构造确定性输入，原生编解码金标归 SDK。 / Construct determinism input with the SDK public event field, and native coding and decoding golden fixtures belong to SDK.
List<CitizenSystemEvent> _eventFacts({
  bool incoming = false,
  bool failed = false,
  bool twice = false,
  bool omitOutcome = false,
  bool duplicateFee = false,
  BigInt? feeAmount,
}) {
  final from = List<String>.filled(32, incoming ? '187' : '170');
  final to = List<String>.filled(32, incoming ? '170' : '187');
  final events = <CitizenSystemEvent>[];
  void add(String pallet, String name, Object? fields) {
    events.add(
      CitizenSystemEvent(
        eventIndex: events.length,
        extrinsicIndex: 0,
        pallet: pallet,
        name: name,
        fields: fields,
      ),
    );
  }

  for (final note in ['合成备注', if (twice) '第二笔']) {
    add('Balances', 'Transfer', {'from': from, 'to': to, 'amount': '100'});
    add('Onchain', 'TransferWithRemark', {
      'from_account_id': from,
      'beneficiary_account_id': to,
      'amount': '100',
      'remark': utf8.encode(note).map((byte) => byte.toString()).toList(),
    });
  }
  if (feeAmount != null) {
    for (var i = 0; i < (duplicateFee ? 2 : 1); i++) {
      add('Onchain', 'FeePaid', {
        'account_id': from,
        'fee': feeAmount.toString(),
      });
    }
  }
  if (!omitOutcome) {
    add('System', failed ? 'ExtrinsicFailed' : 'ExtrinsicSuccess', null);
  }
  return events;
}

// 验证流水监听去抖、账户切换及数据库擦除时真实取消。 / Verify the real cancellation when monitoring and shaking, account switching and database erasing.

// 原生 watcher 通知通过真实事件循环推进，页面去抖通过 widget 时钟推进； / The native watcher notification is promoted through the real event cycle, and the page is pushed through the widget clock;
// 分别推进这两个阶段，验证账户切换、取消和迟到回执，不用单次固定延迟猜测通知。 / Promote these two stages separately to verify account switching, cancellation and late receipt, without a single fixed delay to guess the notification.
void suite33() {
  useIsolatedIsar();

  tearDown(() {
    LocalTxAccountChangeSubscription.debugCancelSubscription = null;
  });

  const fromAccountId =
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const fromAddress = 'from-wallet';
  const toAddress = 'to-wallet';

  const otherAccountId =
      '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  Future<void> settleLocal(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
  }

  Future<void> write(String account) => LocalTxStore.upsert(
    Entry()
      ..accountId = account
      ..entryKind = 'transfer'
      ..amountDelta = '100'
      ..transferAmount = '100'
      ..entryState = LocalTxStore.statusFinalized
      ..entrySource = 'chain_event'
      ..blockHash = '0x1111'
      ..blockNumber = 1
      ..eventIndex = 0
      ..createdAt = 1,
  );

  testWidgets('旧账户已排队的去抖回调不能重读新账户，新账户监听仍有效', (tester) async {
    final key = GlobalKey<_TxWatcherHostState>();
    await tester.pumpWidget(_TxWatcherHost(key: key, accountId: fromAccountId));
    await settleLocal(tester);
    await tester.runAsync(() => write(fromAccountId));
    await settleLocal(tester);
    expect(key.currentState!.reloads, isEmpty);
    await tester.pumpWidget(
      _TxWatcherHost(key: key, accountId: otherAccountId),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(key.currentState!.reloads, isEmpty);
    await settleLocal(tester);
    await tester.runAsync(() => write(otherAccountId));
    await settleLocal(tester);
    await tester.pump(const Duration(milliseconds: 250));
    expect(key.currentState!.reloads, [otherAccountId]);
    await tester.pumpWidget(const SizedBox());
    await settleLocal(tester);
  });

  testWidgets('主动刷新立即返回，网络尚未完成时页面可以切换账号', (tester) async {
    final held = Completer<CitizenBlockRef>();
    var reads = 0;
    final chain = _HistoryChain();
    final service = _service(
      chain,
      _HistoryWallet(),
      head: () {
        reads++;
        return held.future;
      },
    );
    final key = GlobalKey<_TxWatcherHostState>();
    Widget page(String account) => Provider.value(
      value: service,
      child: _TxWatcherHost(key: key, accountId: account),
    );
    await tester.runAsync(service.start);
    await tester.pumpWidget(page(fromAccountId));
    await key.currentState!.refreshTxHistory();
    await tester.pump();
    expect(reads, 1);
    await tester.pumpWidget(page(otherAccountId));
    await key.currentState!.refreshTxHistory();
    await tester.pump();
    expect(key.currentState!.reloads, isEmpty);
    held.complete(chain.block(110));
    await tester.pump();
    expect(reads, 1);
    await tester.runAsync(service.stop);
    await tester.pumpWidget(const SizedBox());
    await settleLocal(tester);
  });

  testWidgets('listenAccountChanges 在记录 pending→finalized 写库时发出事件', (
    tester,
  ) async {
    await tester.runAsync(() async {
      CitizenTransactionHistoryRecord record(
        CitizenTransactionHistoryStatus status,
      ) => CitizenTransactionHistoryRecord(
        executionId: 'execution-refresh',
        sourceAccountId: fromAccountId,
        callDataHash: '0x${'11' * 32}',
        transactionHash: '0xfeed',
        status: status,
        block: status == CitizenTransactionHistoryStatus.pending
            ? null
            : CitizenBlockRef(
                hash: '0x22',
                number: BigInt.from(9),
                finality: CitizenBlockFinality.finalized,
              ),
        execution: null,
        replacementHash: null,
        createdAtMillis: BigInt.one,
        updatedAtMillis: BigInt.from(2),
        poolRejectionReason: null,
      );
      await LocalTxStore.applyExecution(
        record(CitizenTransactionHistoryStatus.pending),
        amountFen: BigInt.from(100),
        fromAddress: fromAddress,
        toAddress: toAddress,
      );

      final seen = <void>[];
      final sub = LocalTxStore.listenAccountChanges(
        fromAccountId,
        () => seen.add(null),
      );
      await Future<void>.delayed(
        const Duration(milliseconds: 150),
      ); // 订阅生效 / The subscription takes effect

      // 模拟 SDK history 把记录投影为 finalized。 / Simulate SDK history to project the record as finalized.
      await LocalTxStore.applyExecution(
        record(CitizenTransactionHistoryStatus.finalizedSuccess),
      );
      await Future<void>.delayed(
        const Duration(milliseconds: 200),
      ); // 通知送达 / Notification delivery

      expect(seen, isNotEmpty, reason: 'finalized 写库应触发 watch 事件驱动 UI 重刷');
      await sub.cancel();
    });
  }, timeout: const Timeout(Duration(seconds: 40)));

  testWidgets('UserIsar 擦除会等待已登记 watcher 真实取消', (tester) async {
    await tester.runAsync(() async {
      final sub = LocalTxStore.listenAccountChanges(fromAccountId, () {});
      await Future<void>.delayed(const Duration(milliseconds: 100));

      await UserIsar.instance.closeAndDeleteFromDisk();

      // close 已取得同一个 single-flight 取消任务，调用方随后重复取消仍应幂等完成。 / close already holds the same single-flight cancellation task; subsequent repeated cancellation by the caller must still complete idempotently.
      await sub.cancel();
      expect(() => UserIsar.instance.db(), throwsA(isA<StateError>()));
    });
  }, timeout: const Timeout(Duration(seconds: 40)));

  testWidgets('关闭命中 watcher 启动窗口时不会晚到挂回数据库', (tester) async {
    await tester.runAsync(() async {
      final sub = LocalTxStore.listenAccountChanges(fromAccountId, () {});

      // 不等待 db() 和原生 subscription 建立，直接同步发出关闭意图。 / Without waiting for db() and native subscription to be established, the shutdown intention is sent directly synchronously.
      await UserIsar.instance.closeAndDeleteFromDisk();
      await sub.cancel();

      expect(UserIsar.instance.db, throwsA(isA<StateError>()));
    });
  }, timeout: const Timeout(Duration(seconds: 40)));

  testWidgets('Widget dispose 后全局擦除会确定性等待 fake-async watcher', (tester) async {
    await tester.pumpWidget(const _TxWatcherHost(accountId: fromAccountId));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    for (
      var attempt = 0;
      attempt < 20 && UserIsar.instance.hasActiveOperation;
      attempt++
    ) {
      // 原生 Future 先在真实事件循环前进，再回 widget fake-async Zone 收尾；打开、 / Let the native Future advance on the real event loop first, then return to the widget's fake-async Zone for completion; opening,
      // 查询是两个异步阶段，不能用一次固定延迟假定都已经完成。 / The query is two asynchronous stages, and it cannot be assumed that it has been completed with a fixed delay.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(UserIsar.instance.hasActiveOperation, isFalse);
    await tester.runAsync(UserIsar.instance.closeAndDeleteFromDisk);
  }, timeout: const Timeout(Duration(seconds: 40)));

  testWidgets('外部消费者取消失败会使擦除可见失败并允许重试', (tester) async {
    await tester.runAsync(() async {
      var shouldFail = true;
      late IsarConsumerLease lease;
      lease = UserIsar.instance.registerExternalConsumer(() async {
        if (shouldFail) {
          throw StateError('模拟 watcher 取消失败');
        }
        lease.release();
      });

      await expectLater(
        UserIsar.instance.closeAndDeleteFromDisk(),
        throwsA(
          isA<StateError>().having(
            (error) => error.toString(),
            'message',
            contains('取消 用户库外部消费者失败'),
          ),
        ),
      );
      expect(UserIsar.instance.db, throwsA(isA<StateError>()));

      shouldFail = false;
      await UserIsar.instance.closeAndDeleteFromDisk();
    });
  }, timeout: const Timeout(Duration(seconds: 40)));

  testWidgets('原生 watcher 取消失败由调用方观察且 root Zone 不泄漏', (tester) async {
    await tester.runAsync(() async {
      final uncaught = <Object>[];
      await runZonedGuarded(
        () async {
          final sub = LocalTxStore.listenAccountChanges(fromAccountId, () {});
          await Future<void>.delayed(const Duration(milliseconds: 100));

          var shouldFail = true;
          LocalTxAccountChangeSubscription.debugCancelSubscription =
              (subscription) async {
                if (shouldFail) throw StateError('模拟原生 watcher 取消失败');
                await subscription.cancel();
              };

          await expectLater(
            sub.cancel(),
            throwsA(
              isA<StateError>().having(
                (error) => error.toString(),
                'message',
                contains('模拟原生 watcher 取消失败'),
              ),
            ),
          );

          // 失败保留 lease/subscription；同一句柄可在原生边界恢复后重试并真实释放。 / Failed to keep lease/subscription; the same handle can be retried and released after the native boundary is restored.
          shouldFail = false;
          await sub.cancel();
          await UserIsar.instance.closeAndDeleteFromDisk();
        },
        (error, _) {
          uncaught.add(error);
        },
      );
      expect(uncaught, isEmpty);
    });
  }, timeout: const Timeout(Duration(seconds: 40)));
}

class _TxWatcherHost extends StatefulWidget {
  const _TxWatcherHost({super.key, required this.accountId});

  final String accountId;

  @override
  State<_TxWatcherHost> createState() => _TxWatcherHostState();
}

class _TxWatcherHostState extends State<_TxWatcherHost>
    with TxAutoRefreshMixin<_TxWatcherHost> {
  @override
  void initState() {
    super.initState();
    unawaited(LocalTxStore.queryRecentByAccountId(widget.accountId));
    startTxAutoRefresh(widget.accountId);
  }

  final reloads = <String>[];

  @override
  void didUpdateWidget(covariant _TxWatcherHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    startTxAutoRefresh(widget.accountId);
  }

  @override
  Future<void> onTxRecordsChanged() async {
    reloads.add(widget.accountId);
  }

  @override
  void dispose() {
    unawaited(stopTxAutoRefresh().catchError((Object _, StackTrace _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

// 验证本机流水分页、账户切换、充值回执及零远端读取。 / Verify the local flow paging, account switching, top-up receipt and zero remote reading.

wallet_store.Entry _record({String status = LocalTxStore.statusFinalized}) {
  return wallet_store.Entry()
    ..accountId = '0x${'aa' * 32}'
    ..entryKind = 'transfer'
    ..amountDelta = '120'
    ..transferAmount = '120'
    ..fromAddress = 'from_addr'
    ..toAddress = 'wallet_addr'
    ..entryState = status
    ..entrySource = 'chain_event'
    ..blockNumber = 10
    ..blockHash = '0xblock'
    ..eventIndex = 1
    ..createdAt = DateTime(2026, 5, 20, 12).millisecondsSinceEpoch
    ..confirmedAt = status == LocalTxStore.statusFinalized
        ? DateTime(2026, 5, 20, 12, 1).millisecondsSinceEpoch
        : null;
}

void _testHistoryPages() {
  useIsolatedIsar();
  testWidgets('奖励没有付款地址时只显示种类和真实记录事实', (tester) async {
    final row = _record()
      ..entryKind = 'reward'
      ..amountDelta = '999900'
      ..transferAmount = null
      ..fromAddress = null
      ..toAddress = null
      ..txHash = null;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.textContaining('链上发行'), findsNothing);
    expect(find.textContaining('来自：'), findsNothing);
    expect(find.textContaining('去向：'), findsNothing);
    expect(find.text('奖励'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('铸块奖励'), findsOneWidget);
    expect(find.text('链上发行'), findsNothing);
    expect(find.text('付款地址'), findsNothing);
    expect(find.text('转账金额'), findsNothing);
  });
  TopupRecord order() => TopupRecord.signed(
    TopupDraft.create(
      TopupSelection(
        token: 'USDC',
        package: TopupConfig.local().packageById('pkg_10'),
        network: TopupNetwork.ethereum,
      ),
      '0x${'04' * 32}',
    ),
    TopupWallet.id,
    '0x${'01' * 64}',
    now: 1000000,
  );

  const accountA =
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const accountB =
      '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  List<wallet_store.Entry> rows(
    String account, {
    int count = 1,
    int start = 0,
  }) => [
    for (var i = 0; i < count; i++)
      _record()
        ..rowId = start + i + 1
        ..accountId = account,
  ];
  Future<void> settleLocal(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  Future<void> closePage(WidgetTester tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox(),
      ),
    );
    await settleLocal(tester);
  }

  for (final failed in [false, true]) {
    testWidgets('切账户不等待旧首页，迟到${failed ? '错误' : '结果'}不覆盖新账户', (tester) async {
      final held = Completer<List<wallet_store.Entry>>();
      final reads = <String>[];
      Future<List<wallet_store.Entry>> query(
        String account, {
        required int limit,
        required int offset,
      }) {
        reads.add(account);
        return account == accountA ? held.future : Future.value(rows(accountB));
      }

      Widget page(String account) => TestLanguageApp(
        home: TransactionHistoryPage(
          key: const ValueKey('scope'),
          accountAddress: 'synthetic',
          accountId: account,
          queryRecords: query,
        ),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(accountA),
        ),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(accountB),
        ),
      );
      await settleLocal(tester);
      expect(
        tester
            .widget<LocalTxRecordTile>(find.byType(LocalTxRecordTile))
            .record
            .accountId,
        accountB,
      );
      if (failed) {
        held.completeError(StateError('old account failed'));
      } else {
        held.complete(rows(accountA));
      }
      await settleLocal(tester);
      expect(
        tester
            .widget<LocalTxRecordTile>(find.byType(LocalTxRecordTile))
            .record
            .accountId,
        accountB,
      );
      expect(find.textContaining('加载失败'), findsNothing);
      expect(reads, [accountA, accountB]);
      await closePage(tester);
    });
  }

  for (final paging in [false, true]) {
    testWidgets('旧账户${paging ? '分页' : '窗口刷新'}完成后不混入新账户', (tester) async {
      final held = Completer<List<wallet_store.Entry>>();
      var callsA = 0;
      Future<List<wallet_store.Entry>> query(
        String account, {
        required int limit,
        required int offset,
      }) {
        if (account == accountB) return Future.value(rows(accountB));
        callsA++;
        return callsA == 1
            ? Future.value(rows(accountA, count: paging ? 20 : 1))
            : held.future;
      }

      Widget page(String account) => TestLanguageApp(
        home: TransactionHistoryPage(
          key: const ValueKey('scope'),
          accountAddress: 'synthetic',
          accountId: account,
          queryRecords: query,
        ),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(accountA),
        ),
      );
      await settleLocal(tester);
      if (paging) {
        final list = tester.widget<ListView>(find.byType(ListView));
        list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
      } else {
        unawaited(
          (tester.state(find.byType(TransactionHistoryPage))
                  as TxAutoRefreshMixin)
              .onTxRecordsChanged(),
        );
      }
      await tester.pump();
      expect(callsA, 2);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(accountB),
        ),
      );
      await settleLocal(tester);
      held.complete(rows(accountA, start: 20));
      await settleLocal(tester);
      expect(
        tester
            .widget<LocalTxRecordTile>(find.byType(LocalTxRecordTile))
            .record
            .accountId,
        accountB,
      );
      await closePage(tester);
    });
  }

  testWidgets('读取窗口期间多次变更合并，后续读取取得最新状态', (tester) async {
    final held = Completer<List<wallet_store.Entry>>();
    var calls = 0;
    Future<List<wallet_store.Entry>> query(
      String account, {
      required int limit,
      required int offset,
    }) async {
      calls++;
      if (calls == 2) return held.future;
      return rows(accountA)
        ..single.entryState = calls > 2
            ? LocalTxStore.statusFailed
            : LocalTxStore.statusFinalized;
    }

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: TransactionHistoryPage(
            accountAddress: 'synthetic',
            accountId: accountA,
            queryRecords: query,
          ),
        ),
      ),
    );
    await settleLocal(tester);
    final state =
        tester.state(find.byType(TransactionHistoryPage)) as TxAutoRefreshMixin;
    final first = state.onTxRecordsChanged(),
        second = state.onTxRecordsChanged(),
        third = state.onTxRecordsChanged();
    expect(identical(first, second) && identical(second, third), isTrue);
    expect(calls, 2);
    held.complete(rows(accountA));
    await tester.pump();
    await settleLocal(tester);
    await first;
    expect(calls, 3);
    expect(
      tester
          .widget<LocalTxRecordTile>(find.byType(LocalTxRecordTile))
          .record
          .entryState,
      LocalTxStore.statusFailed,
    );
    await closePage(tester);
  });

  testWidgets('读取窗口期间的充值完整回执直接保留，不再读一次订单', (tester) async {
    final held = Completer<List<wallet_store.Entry>>();
    final value = order(),
        ledger = _record()
          ..rowId = 100
          ..accountId = value.payment.accountId;
    var calls = 0;
    Future<List<wallet_store.Entry>> query(
      String account, {
      required int limit,
      required int offset,
    }) async {
      calls++;
      return calls == 1 ? [ledger] : held.future;
    }

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: TransactionHistoryPage(
            accountAddress: 'synthetic',
            accountId: value.payment.accountId,
            queryRecords: query,
          ),
        ),
      ),
    );
    await settleLocal(tester);
    final refresh =
        (tester.state(find.byType(TransactionHistoryPage))
                as TxAutoRefreshMixin)
            .onTxRecordsChanged();
    await tester.runAsync(() => TopupStore().save(value));
    await tester.pump();
    held.complete([ledger]);
    await settleLocal(tester);
    await refresh;
    expect(find.text('充值 · USDC'), findsOneWidget);
    expect(find.byType(LocalTxRecordTile), findsNWidgets(2));
    expect(calls, 2);
    await closePage(tester);
  });

  testWidgets('本机充值记录浏览和详情零HTTP请求', (tester) async {
    final value = order();
    await tester.runAsync(() => TopupStore().save(value));
    var requests = 0;
    await HttpOverrides.runZoned(
      () async {
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: TestLanguageApp(
              home: TransactionHistoryPage(
                accountAddress: 'synthetic',
                accountId: value.payment.accountId,
              ),
            ),
          ),
        );
        for (
          var i = 0;
          i < 30 && find.text('充值 · USDC').evaluate().isEmpty;
          i++
        ) {
          await settleLocal(tester);
        }
        expect(find.text('充值 · USDC'), findsOneWidget);
        await tester.tap(find.text('充值 · USDC'));
        await tester.pumpAndSettle();
        expect(find.text('充值订单详情'), findsOneWidget);
        expect(requests, 0);
        await closePage(tester);
      },
      createHttpClient: (_) {
        requests++;
        throw StateError('本机展示不能联网');
      },
    );
  });

  testWidgets('充值详情复用本地快照，创建即显示待付款且不展示恢复秘密', (tester) async {
    final value = order();
    final row = TopupStore.toEntry(value);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('充值订单详情'), findsOneWidget);
    expect(find.text('待支付'), findsOneWidget);
    expect(find.text(value.payment.orderId), findsOneWidget);
    expect(find.text('预计公民币'), findsOneWidget);
    expect(find.text('recovery_token'), findsNothing);
    expect(find.text(value.accountSignature), findsNothing);
    expect(find.text('+0.00'), findsNothing);
    await tester.ensureVisible(find.text('付款人尚未确认'));
    expect(find.text('付款人尚未确认'), findsOneWidget);
  });

  testWidgets('付款验款通过显示已确认，金额不伪造为公民币收入', (tester) async {
    final value = order(),
        p = value.payment,
        payer = '0x${'01' * 20}',
        tx = '0x${'02' * 32}';
    final proof = TopupProof.fromJson({
      'network': p.network.wire,
      'payment_txid': tx,
      'payer_address': payer,
      'asset': p.asset,
      'recv_address': p.recvAddress,
      'pay_amount': p.payAmount,
      'binding_hash': value.binding,
      'block_hash': '0x${'03' * 32}',
      'block_number': 10,
      'block_at': 1000000,
      'transfer_index': 0,
      'checked_at': 1000000,
      'finalized': true,
      'succeeded': true,
    });
    final paid = value.update(
      progress: TopupProgress.paid,
      payer: payer,
      txid: tx,
      wire: 'synthetic original transaction',
      proof: proof,
      requestAt: 1000000,
    );
    // 仅验证展示已保存的结果，签名验真和实际到账由充值存储测试覆盖。
    final result = {
      'service_origin': value.origin,
      'order_id': p.orderId,
      'result_rev': 2,
      'account_id': p.accountId,
      'payment_txid': tx,
      'gmb_tx_hash': '0x${'09' * 32}',
      'coin_fen': p.coinFen,
      'order_state': 'paid',
      'chain_state': 'finalized_success',
      'exception_reason': null,
      'finished_at': 1001000,
    };
    final completed = paid.update(
      progress: TopupProgress.completed,
      receipt: TopupReceipt.fromJson({
        'is_ok': true,
        'order_id': p.orderId,
        'order_rev': 2,
        'order_state': 'paid',
        'payment_txid': tx,
        'gmb_tx_hash': result['gmb_tx_hash'],
        'coin_fen': p.coinFen,
        'exception_reason': null,
        'is_reused': false,
        'auto_final': true,
        'chain_state': 'finalized_success',
        'result_ack': 2,
        'result_publickey': '0x${'03' * 32}',
        'result': result,
        'result_signature': '0x${'00' * 64}',
      }),
    );
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      for (final (order, label, amountLabel) in [
        (paid, '已确认', '预计公民币'),
        (completed, '已完成', '到账公民币'),
      ]) {
        final row = TopupStore.toEntry(order);
        await tester.pumpWidget(
          TestLanguageApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(body: LocalTxRecordTile(record: row)),
          ),
        );
        final status = find.text(label);
        expect(tester.widget<Text>(status).style!.color, AppTheme.success);
        expect(find.text('已到账'), findsNothing);
        if (order == paid) expect(row.amountDelta, '0');
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: TestLanguageApp(
              theme: ThemeData(platform: platform),
              home: LocalTxRecordDetailPage(record: row),
            ),
          ),
        );
        expect(tester.widget<Text>(status).style!.color, AppTheme.success);
        expect(find.text(amountLabel), findsOneWidget);
        if (order == paid) expect(find.text('到账公民币'), findsNothing);
      }
    }
  });
  testWidgets('双端列表和详情区分明确取消、无哈希超时和其他失败', (tester) async {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      for (final code in [
        'payment_cancelled',
        'payment_unverified',
        'payment_failed',
        'wallet_unauthorized',
      ]) {
        final row = TopupStore.toEntry(order().update(failureCode: code));
        final label = switch (code) {
          'payment_cancelled' => '已取消',
          'payment_unverified' => '待核实',
          _ => '待支付',
        };
        await tester.pumpWidget(
          TestLanguageApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(body: LocalTxRecordTile(record: row)),
          ),
        );
        final status = find.text(label);
        expect(status, findsOneWidget);
        if (code == 'payment_unverified') {
          expect(tester.widget<Text>(status).style!.color, AppTheme.danger);
        }
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: TestLanguageApp(
              theme: ThemeData(platform: platform),
              home: LocalTxRecordDetailPage(record: row),
            ),
          ),
        );
        final reason = switch (code) {
          'payment_cancelled' => '本次付款已取消，未上传服务端',
          'payment_unverified' => '付款结果尚未核实，请保留原交易',
          'wallet_unauthorized' => '钱包授权已失效，请重新发起充值并完成 MetaMask 授权',
          _ => '付款链验证未通过，请核实原交易',
        };
        expect(status, findsOneWidget);
        if (code == 'payment_unverified') {
          expect(tester.widget<Text>(status).style!.color, AppTheme.danger);
        } else {
          expect(find.text('待核实'), findsNothing);
        }
        await tester.ensureVisible(find.text(reason));
        expect(find.text(reason), findsOneWidget);
      }
    }
  });
  testWidgets('充值明细损坏时列表和详情显示固定错误且仍有删除入口', (tester) async {
    final row = TopupStore.toEntry(order())..orderData = '{';
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.text('记录损坏'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('本地充值记录损坏，不能继续付款'), findsOneWidget);
    expect(find.byTooltip('删除本地记录'), findsOneWidget);
  });

  testWidgets('充值列表打开详情并删除，同一列表立即移除本地订单', (tester) async {
    final store = TopupStore(), value = order();
    await tester.runAsync(() => store.save(value));
    try {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: TransactionHistoryPage(
              accountAddress: 'synthetic',
              accountId: value.payment.accountId,
            ),
          ),
        ),
      );
      for (
        var i = 0;
        i < 40 && find.text('充值 · USDC').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.text('充值 · USDC'), findsOneWidget);
      await tester.tap(find.text('充值 · USDC'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('删除本地记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      for (var i = 0; i < 40 && find.text('暂无交易记录').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(find.text('暂无交易记录'), findsOneWidget);
    } finally {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }
  });

  testWidgets('原结果页仅展示本地详情，删除立即退出且不含恢复重付入口', (tester) async {
    final store = TopupStore(), value = order();
    await tester.runAsync(() => store.save(value));
    final rows = await tester.runAsync(
      () => LocalTxStore.queryByAccountId(value.payment.accountId),
    );
    final row = rows!.single;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => LocalTxRecordDetailPage(record: row),
                ),
              ),
              child: const Text('打开原订单'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开原订单'));
    await tester.pumpAndSettle();
    expect(find.text('待支付'), findsOneWidget);
    expect(find.text('重新付款'), findsNothing);
    await tester.runAsync(() => store.delete(row));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('打开原订单'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });

  testWidgets('u128真实费用逐分显示，最佳链与预估费用明确标注', (tester) async {
    final pending = _record(status: LocalTxStore.statusInBlock)
      ..entrySource = 'local_submit'
      ..eventIndex = null
      ..feeAmount = '10';
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: pending)),
      ),
    );
    expect(find.text('预估手续费'), findsOneWidget);
    expect(find.text('待链上核实'), findsOneWidget);
    expect(find.text('转账金额'), findsOneWidget);
    expect(find.text('最佳链已打包，等待最终确认'), findsOneWidget);
    final actual = _record()
      ..entrySource = 'sdk_finalized_event'
      ..feeAmount = '340282366920938463463374607431768211455';
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: actual)),
      ),
    );
    expect(find.text('真实手续费'), findsOneWidget);
    expect(
      find.text('3,402,823,669,209,384,634,633,746,074,317,682,114.55 元'),
      findsOneWidget,
    );
    expect(find.text('最终链已确认'), findsOneWidget);
  });

  testWidgets('实际收付款地址只展示一次，净额为负的收款仍标付款地址', (tester) async {
    final row = _record()..amountDelta = '-1';
    final own = citizenCc58FromAccountId(testCitizenNetwork, row.accountId);
    final payer = citizenCc58FromAccountId(
      testCitizenNetwork,
      '0x${'bb' * 32}',
    );
    row
      ..fromAddress = payer
      ..toAddress = own;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.textContaining('付款地址：'), findsOneWidget);
    expect(find.textContaining('收款地址：'), findsNothing);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('付款地址'), findsOneWidget);
    expect(find.text('收款地址'), findsOneWidget);
    expect(find.text(payer), findsOneWidget);
    expect(find.text(own), findsOneWidget);
    for (final label in ['来源地址', '去向地址', '对方地址']) {
      expect(find.text(label), findsNothing);
    }
    row
      ..fromAddress = own
      ..toAddress = payer;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.textContaining('收款地址：'), findsOneWidget);
  });

  testWidgets('没有实际付款地址的手续费不显示地址占位', (tester) async {
    final row = _record()
      ..entryKind = 'fee'
      ..fromAddress = null
      ..toAddress = null;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.text('手续费'), findsOneWidget);
    expect(find.textContaining('地址'), findsNothing);
    expect(find.textContaining('来自：'), findsNothing);
    expect(find.textContaining('去向：'), findsNothing);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('手续费'), findsOneWidget);
    expect(find.text('付款地址'), findsNothing);
    expect(find.text('收款地址'), findsNothing);
  });

  testWidgets('收到和发出记录共用条目，SDK业务事件显示中文来源', (tester) async {
    final income = _record()..entrySource = 'sdk_finalized_event';
    final expense = _record()..amountDelta = '-120';
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: Column(
              children: [
                LocalTxRecordTile(record: income),
                LocalTxRecordTile(record: expense),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.text('+1.20'), findsOneWidget);
    expect(find.text('-1.20'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: income)),
      ),
    );
    expect(find.text('链上事件'), findsOneWidget);
    expect(find.text('sdk_finalized_event'), findsNothing);
  });

  testWidgets('交易记录条目显示 finalized 状态标签', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: _record())),
        ),
      ),
    );

    expect(find.text('转账'), findsOneWidget);
    expect(find.text('已确认'), findsOneWidget);
    expect(find.text('+1.20'), findsOneWidget);
  });

  testWidgets('钱包详情最近记录可显示进入详情箭头', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: LocalTxRecordTile(record: _record(), showChevron: true),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
  });

  testWidgets('点击交易记录条目进入交易详情页', (tester) async {
    final record = _record(status: LocalTxStore.statusInBlock);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => LocalTxRecordTile(
                record: record,
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => LocalTxRecordDetailPage(record: record),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('转账'));
    await tester.pumpAndSettle();

    expect(find.text('交易详情'), findsOneWidget);
    expect(find.text('待确认'), findsOneWidget);
    expect(find.text('已出块'), findsNothing);
    expect(find.text('区块号'), findsOneWidget);
  });
}
